//! One bounded SFTP v3 operation per subsystem. No shell interpolation.
use super::*;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use tokio::io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt};
type Bytes = Zeroizing<Vec<u8>>;
const LIMIT: usize = 8 * 1024 * 1024;
const CHUNK: usize = 32768;
const MAX_ROWS: usize = 4096;

pub(super) struct Request {
    path: String,
    pub(super) operation: u8,
    input: Bytes,
    reply: oneshot::Sender<Bytes>,
    progress: Arc<Progress>,
}
#[derive(Default)]
struct Progress {
    completed: AtomicUsize,
    total: AtomicUsize,
    cancelled: AtomicBool,
}
pub struct Job(oneshot::Receiver<Bytes>, Arc<Progress>);

impl Drop for Job {
    fn drop(&mut self) {
        self.1.cancelled.store(true, Ordering::Release);
    }
}

fn hardlink_supported(mut data: &[u8]) -> Option<bool> {
    let mut found = false;
    while !data.is_empty() {
        let name = string(&mut data)?;
        let version = string(&mut data)?;
        found |= name == b"hardlink@openssh.com" && version == b"1";
    }
    Some(found)
}

fn field(v: &mut Vec<u8>, b: &[u8]) {
    v.extend((b.len() as u32).to_be_bytes());
    v.extend(b);
}
fn number(b: &mut &[u8]) -> Option<u32> {
    Some(u32::from_be_bytes(b.split_off(..4)?.try_into().ok()?))
}
fn string<'a>(b: &mut &'a [u8]) -> Option<&'a [u8]> {
    let size = number(b)? as usize;
    b.split_off(..size)
}
fn attributes(b: &mut &[u8]) -> Option<(u32, Option<u64>, Option<u32>)> {
    let flags = number(b)?;
    if flags & !0x8000000f != 0 {
        return None;
    }
    let size = if flags & 1 != 0 {
        Some(u64::from_be_bytes(b.split_off(..8)?.try_into().ok()?))
    } else {
        None
    };
    if flags & 2 != 0 {
        b.split_off(..8)?;
    }
    let mode = if flags & 4 != 0 { number(b)? } else { 0 };
    let modified = if flags & 8 != 0 {
        number(b)?;
        Some(number(b)?)
    } else {
        None
    };
    if flags >> 31 != 0 {
        for _ in 0..number(b)? {
            string(b)?;
            string(b)?;
        }
    }
    Some((mode & 0o170000, size, modified))
}

struct Client<S> {
    stream: S,
    id: u32,
}
impl<S: AsyncRead + AsyncWrite + Unpin> Client<S> {
    async fn exchange(&mut self, op: u8, data: &[u8]) -> Option<(u8, Bytes)> {
        self.id += 1;
        let id = if op == 1 { 3 } else { self.id };
        let mut packet = Zeroizing::new(Vec::with_capacity(data.len() + 9));
        packet.extend((5 + data.len() as u32).to_be_bytes());
        packet.push(op);
        packet.extend(id.to_be_bytes());
        packet.extend(data);
        self.stream.write_all(&packet).await.ok()?;
        self.stream.flush().await.ok()?;
        let size = self.stream.read_u32().await.ok()?;
        if !(5..=262144).contains(&size) {
            return None;
        }
        let kind = self.stream.read_u8().await.ok()?;
        if self.stream.read_u32().await.ok()? != id {
            return None;
        }
        let mut body = Zeroizing::new(vec![0; size as usize - 5]);
        self.stream.read_exact(&mut body).await.ok()?;
        Some((kind, body))
    }
    async fn okay(&mut self, op: u8, data: &[u8]) -> Option<()> {
        let (kind, body) = self.exchange(op, data).await?;
        (kind == 101 && number(&mut &body[..])? == 0).then_some(())
    }
    async fn upload(
        &mut self,
        path: &str,
        input: &[u8],
        stage: bool,
        progress: &Progress,
    ) -> Option<Bytes> {
        let mut destination = vec![];
        field(&mut destination, path.as_bytes());
        let mut name = vec![];
        if stage {
            // Check early to avoid transferring a duplicate. Only the exclusive
            // hard link below decides success if another writer races us.
            let (kind, status) = self.exchange(7, &destination).await?;
            if kind != 101 || number(&mut &status[..])? != 2 {
                return None;
            }
            let mut nonce = [0u8; 16];
            getrandom::fill(&mut nonce).ok()?;
            let parent = &path[..path.rfind('/').map_or(0, |i| i + 1)];
            field(
                &mut name,
                format!("{parent}.moth-{:032x}.part", u128::from_be_bytes(nonce)).as_bytes(),
            );
        } else {
            name.clone_from(&destination);
        }
        let mut open = name.clone();
        for word in [0x2au32, 4, 0o600] {
            open.extend(word.to_be_bytes())
        }
        let cancelled = || progress.cancelled.load(Ordering::Acquire);
        if cancelled() {
            return None;
        }
        let (kind, body) = self.exchange(3, &open).await?;
        if kind != 102 {
            return None;
        }
        let mut handle = &body[..];
        let token = string(&mut handle)?;
        if token.len() > 256 || !handle.is_empty() {
            return None;
        }
        progress.total.store(input.len(), Ordering::Relaxed);
        let result = async {
            for (index, chunk) in input.chunks(CHUNK).enumerate() {
                if cancelled() {
                    return None;
                }
                let mut data = Zeroizing::new(body.to_vec());
                data.extend(((index * CHUNK) as u64).to_be_bytes());
                field(&mut data, chunk);
                self.okay(6, &data).await?;
                progress
                    .completed
                    .store(index * CHUNK + chunk.len(), Ordering::Relaxed);
            }
            self.okay(4, &body).await?;
            if stage {
                if cancelled() {
                    return None;
                }
                let mut link = vec![];
                field(&mut link, b"hardlink@openssh.com");
                link.extend(&name);
                link.extend(destination);
                self.okay(200, &link).await?;
            }
            Some(Zeroizing::new(vec![]))
        }
        .await;
        if stage {
            // Only remove a staging name we exclusively created. A lost
            // cleanup reply cannot invalidate a confirmed publication.
            let _ = tokio::time::timeout(Duration::from_secs(2), self.okay(13, &name)).await;
        }
        result
    }
    #[cfg(test)]
    async fn perform(&mut self, path: &str, op: u8, input: &[u8]) -> Option<Bytes> {
        self.transfer(path, op, input, &Progress::default()).await
    }
    async fn transfer(
        &mut self,
        path: &str,
        op: u8,
        input: &[u8],
        progress: &Progress,
    ) -> Option<Bytes> {
        let (kind, extensions) = self.exchange(1, &[]).await?;
        if kind != 2 || op > 4 {
            return None;
        }
        let stage = hardlink_supported(&extensions)?;
        if op == 2 {
            return self.upload(path, input, stage, progress).await;
        }
        let mut args = vec![];
        field(&mut args, path.as_bytes());
        if op == 4 {
            args.extend(4u32.to_be_bytes());
            args.extend(0o700u32.to_be_bytes());
            self.okay(14, &args).await?;
            return Some(Zeroizing::new(vec![]));
        }
        let listing = matches!(op, 0 | 3);
        let mut expected_size = None;
        let mut expected_modified = None;
        if op == 1 {
            let (kind, attrs) = self.exchange(7, &args).await?;
            let mut fields = &attrs[..];
            let (mode, size, modified) = attributes(&mut fields)?;
            if kind != 105 || mode != 0o100000 || !fields.is_empty() {
                return None;
            }
            expected_size = size;
            expected_modified = modified;
            if size.is_some_and(|n| n > LIMIT as u64) {
                return None;
            }
            args.extend(1u32.to_be_bytes());
            args.extend(0u32.to_be_bytes());
            progress
                .total
                .store(size.unwrap_or(0) as usize, Ordering::Relaxed);
        }
        let (kind, body) = self.exchange(if listing { 11 } else { 3 }, &args).await?;
        if kind != 102 {
            return None;
        }
        let token = string(&mut &body[..])?;
        if token.len() > 256 {
            return None;
        }
        let mut handle = vec![];
        field(&mut handle, token);
        let mut result = Zeroizing::new(vec![]);
        {
            let mut rows = 0;
            loop {
                if self.id > 8192 {
                    return None;
                }
                let mut data = handle.clone();
                if op == 1 {
                    data.extend((result.len() as u64).to_be_bytes());
                    data.extend((CHUNK as u32).to_be_bytes());
                }
                let (kind, body) = self.exchange(if listing { 12 } else { 5 }, &data).await?;
                let mut b = &body[..];
                match kind {
                    101 if number(&mut b)? == 1 => break,
                    103 if op == 1 => {
                        let chunk = string(&mut b)?;
                        if chunk.is_empty()
                            || chunk.len() > CHUNK
                            || result.len() + chunk.len() > LIMIT
                            || !b.is_empty()
                        {
                            return None;
                        }
                        result.extend(chunk);
                        progress.completed.store(result.len(), Ordering::Relaxed);
                    }
                    104 if listing => {
                        let count = number(&mut b)? as usize;
                        if count == 0 || count > MAX_ROWS - rows {
                            return None;
                        }
                        rows += count;
                        for _ in 0..count {
                            let name = string(&mut b)?;
                            string(&mut b)?;
                            let (mode, size, modified) = attributes(&mut b)?;
                            if name.is_empty()
                                || name.len() > 255
                                || name == b"."
                                || name == b".."
                                || name.contains(&b'/')
                                || name.contains(&0)
                                || std::str::from_utf8(name).is_err()
                            {
                                continue;
                            }
                            match mode {
                                0o040000 => result.push(b'd'),
                                0o100000 => result.push(b'f'),
                                _ => continue,
                            }
                            if op == 3 {
                                result.extend(size.unwrap_or(u64::MAX).to_be_bytes());
                                result.extend(modified.unwrap_or(0).to_be_bytes());
                            }
                            result.extend(name);
                            result.push(0);
                        }
                        if !b.is_empty() {
                            return None;
                        }
                    }
                    _ => return None,
                }
            }
        }
        // Compare the open file, even if its path was replaced during the read.
        // Servers without FSTAT still get the original length check.
        let unchanged = if let Some(before) = expected_modified {
            let (kind, reply) = self.exchange(8, &handle).await?;
            let mut fields = &reply[..];
            match kind {
                105 => {
                    let (mode, size, modified) = attributes(&mut fields)?;
                    fields.is_empty()
                        && matches!(mode, 0 | 0o100000)
                        && size.is_none_or(|n| n == result.len() as u64)
                        && modified.is_none_or(|after| after == before)
                }
                101 => number(&mut fields)? == 8,
                _ => false,
            }
        } else {
            true
        };
        self.okay(4, &handle).await?;
        // A valid EOF can also mean the file was truncated during transfer.
        // Do not export a partial or growing file as a successful download.
        if !unchanged || expected_size.is_some_and(|n| n != result.len() as u64) {
            return None;
        }
        Some(result)
    }
}

pub(super) async fn run<H: client::Handler>(ssh: &client::Handle<H>, mut request: Request) {
    if request.reply.is_closed() {
        return;
    }
    let Ok(Ok(mut channel)) =
        tokio::time::timeout(Duration::from_secs(10), ssh.channel_open_session()).await
    else {
        return;
    };
    let action = async {
        channel.request_subsystem(true, "sftp").await.ok()?;
        loop {
            match channel.wait().await? {
                ChannelMsg::Success => break,
                ChannelMsg::WindowAdjusted { .. } => continue,
                _ => return None,
            }
        }
        Client {
            stream: {
                let writer = channel.make_writer();
                tokio::io::join(channel.make_reader(), writer)
            },
            id: 0,
        }
        .transfer(
            &request.path,
            request.operation,
            &request.input,
            &request.progress,
        )
        .await
    };
    {
        tokio::pin!(action);
        tokio::select! {
            biased;
            _=request.reply.closed()=>{
                if request.operation==2 {
                    let _=tokio::time::timeout(Duration::from_secs(2), &mut action).await;
                }
            },
            result=tokio::time::timeout(Duration::from_secs(90),&mut action)=>{if let Ok(Some(data))=result{let _=request.reply.send(data);}}
        }
    }
    let _ = tokio::time::timeout(Duration::from_secs(1), channel.close()).await;
}

/// # Safety
/// The session must be live and both slices readable for their specified lengths.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn moth_sftp_start(
    handle: &Live,
    operation: u8,
    path: *const u8,
    n: usize,
    input: *const u8,
    size: usize,
) -> *mut Job {
    let Some(tx) = &handle.auxiliary else {
        return std::ptr::null_mut();
    };
    if path.is_null()
        || !(1..=4096).contains(&n)
        || operation > 4
        || size > LIMIT
        || (size != 0 && (input.is_null() || operation != 2))
    {
        return std::ptr::null_mut();
    }
    let Ok(path) = std::str::from_utf8(unsafe { std::slice::from_raw_parts(path, n) }) else {
        return std::ptr::null_mut();
    };
    if path.chars().any(char::is_control) || path.split('/').any(|c| c == "..") {
        return std::ptr::null_mut();
    }
    let input = Zeroizing::new(if size == 0 {
        vec![]
    } else {
        unsafe { std::slice::from_raw_parts(input, size) }.to_vec()
    });
    let (reply, rx) = oneshot::channel();
    let progress = Arc::new(Progress::default());
    if tx
        .try_send(Auxiliary::File(Request {
            path: path.to_owned(),
            operation,
            input,
            progress: progress.clone(),
            reply,
        }))
        .is_err()
    {
        return std::ptr::null_mut();
    }
    Box::into_raw(Box::new(Job(rx, progress)))
}

/// # Safety
/// Both job and total must remain valid for this call. A zero total is indeterminate.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn moth_sftp_progress(job: &Job, total: &mut usize) -> usize {
    *total = job.1.total.load(Ordering::Relaxed);
    job.1.completed.load(Ordering::Relaxed)
}

/// # Safety
/// Job and output must be exclusively borrowed and valid for this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn moth_sftp_poll(job: &mut Job, output: *mut u8, capacity: usize) -> i32 {
    match job.0.try_recv() {
        Ok(data) if data.len() <= capacity => {
            if !data.is_empty() {
                unsafe { std::ptr::copy_nonoverlapping(data.as_ptr(), output, data.len()) }
            }
            data.len() as i32
        }
        Err(oneshot::error::TryRecvError::Empty) => -1,
        _ => -2,
    }
}
/// # Safety
/// Pass a live job exactly once after polling has stopped.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn moth_sftp_free(job: *mut Job) {
    if !job.is_null() {
        drop(unsafe { Box::from_raw(job) })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn malformed_fields() {
        assert_eq!(number(&mut &[1, 2, 3][..]), None);
        assert_eq!(string(&mut &[255, 255, 255, 255][..]), None);
        assert_eq!(
            attributes(&mut &[128, 0, 0, 0, 255, 255, 255, 255][..]),
            None
        );
        assert_eq!(attributes(&mut &[0, 0, 0, 16][..]), None);
    }

    #[tokio::test(flavor = "current_thread")]
    async fn refuse_wrong_version_and_unbounded_frames() {
        for bytes in [
            &[0, 0, 0, 5, 2, 0, 0, 0, 4][..],
            &[255, 255, 255, 255],
            &[0, 0, 0, 4],
        ] {
            let (stream, mut peer) = tokio::io::duplex(256);
            peer.write_all(bytes).await.unwrap();
            peer.shutdown().await.unwrap();
            assert!(
                Client { stream, id: 0 }
                    .perform(".", 0, &[])
                    .await
                    .is_none()
            );
        }
    }

    #[tokio::test(flavor = "current_thread")]
    async fn download_checks_size_when_supplied() {
        for declared in [None, Some(0u64), Some(2), Some(3), Some(4), Some(u64::MAX)] {
            let (stream, mut peer) = tokio::io::duplex(512);
            let mut attrs = vec![];
            attrs.extend(if declared.is_some() { 5u32 } else { 4u32 }.to_be_bytes());
            if let Some(size) = declared {
                attrs.extend(size.to_be_bytes());
            }
            attrs.extend(0o100600u32.to_be_bytes());
            let mut handle = vec![];
            field(&mut handle, b"h");
            let mut data = vec![];
            field(&mut data, b"abc");
            for (kind, id, body) in [
                (2, 3, vec![]),
                (105, 2, attrs),
                (102, 3, handle),
                (103, 4, data),
                (101, 5, 1u32.to_be_bytes().to_vec()),
                (101, 6, 0u32.to_be_bytes().to_vec()),
            ] {
                peer.write_u32(5 + body.len() as u32).await.unwrap();
                peer.write_u8(kind).await.unwrap();
                peer.write_u32(id).await.unwrap();
                peer.write_all(&body).await.unwrap();
            }
            peer.shutdown().await.unwrap();
            let result = Client { stream, id: 0 }.perform("test", 1, &[]).await;
            assert_eq!(result.is_some(), matches!(declared, None | Some(3)));
        }
    }

    #[tokio::test(flavor = "current_thread")]
    async fn download_rechecks_open_file() {
        fn attrs(size: u64, modified: u32) -> Vec<u8> {
            let mut data = 13u32.to_be_bytes().to_vec();
            data.extend(size.to_be_bytes());
            data.extend(0o100600u32.to_be_bytes());
            data.extend(0u32.to_be_bytes());
            data.extend(modified.to_be_bytes());
            data
        }
        for (kind, final_attrs, ok) in [
            (105, attrs(3, 100), true),
            (105, attrs(3, 101), false),
            (105, attrs(4, 100), false),
            (101, 8u32.to_be_bytes().to_vec(), true),
            (101, 4u32.to_be_bytes().to_vec(), false),
        ] {
            let (stream, mut peer) = tokio::io::duplex(512);
            let mut handle = vec![];
            field(&mut handle, b"open");
            let mut data = vec![];
            field(&mut data, b"abc");
            for (reply, id, body) in [
                (2, 3, vec![]),
                (105, 2, attrs(3, 100)),
                (102, 3, handle.clone()),
                (103, 4, data),
                (101, 5, 1u32.to_be_bytes().to_vec()),
                (kind, 6, final_attrs),
                (101, 7, 0u32.to_be_bytes().to_vec()),
            ] {
                peer.write_u32(5 + body.len() as u32).await.unwrap();
                peer.write_u8(reply).await.unwrap();
                peer.write_u32(id).await.unwrap();
                peer.write_all(&body).await.unwrap();
            }
            peer.shutdown().await.unwrap();
            let result = Client { stream, id: 0 }.perform("test", 1, &[]).await;
            assert_eq!(result.is_some(), ok);
            for op in [1, 7, 3, 5, 5, 8, 4] {
                let len = peer.read_u32().await.unwrap();
                assert_eq!(peer.read_u8().await.unwrap(), op);
                let mut packet = vec![0; len as usize - 1];
                peer.read_exact(&mut packet).await.unwrap();
                if op == 8 || op == 4 {
                    assert_eq!(packet[4..], handle);
                }
            }
        }
    }

    #[tokio::test(flavor = "current_thread")]
    async fn upload_cleanup() {
        assert_eq!(hardlink_supported(&[0, 0, 0, 1]), None);
        for failure in [0, 6, 4, 200] {
            let progress = Progress::default();
            let (stream, mut peer) = tokio::io::duplex(1024);
            let mut client = Client { stream, id: 0 };
            let server = async {
                let mut temp = vec![];
                let mut steps = vec![];
                loop {
                    let length = peer.read_u32().await.unwrap();
                    let op = peer.read_u8().await.unwrap();
                    let id = peer.read_u32().await.unwrap();
                    let mut data = vec![0; (length - 5) as usize];
                    peer.read_exact(&mut data).await.unwrap();
                    let mut cursor = data.as_slice();
                    steps.push(op);
                    match op {
                        7 => assert_eq!(string(&mut cursor).unwrap(), b"folder/out"),
                        3 => {
                            temp = string(&mut cursor).unwrap().to_vec();
                            assert!(temp.starts_with(b"folder/.moth-") && temp.ends_with(b".part"));
                            assert_eq!(number(&mut cursor), Some(0x2a));
                        }
                        6 => {
                            if failure == 0 {
                                progress.cancelled.store(true, Ordering::Release)
                            }
                        }
                        4 => {}
                        200 => {
                            assert_eq!(string(&mut cursor).unwrap(), b"hardlink@openssh.com");
                            assert_eq!(string(&mut cursor).unwrap(), temp);
                            assert_eq!(string(&mut cursor).unwrap(), b"folder/out");
                        }
                        13 => assert_eq!(string(&mut cursor).unwrap(), temp),
                        _ => panic!(),
                    }
                    let status: u32 = if op == 7 {
                        2
                    } else if op == failure {
                        4
                    } else {
                        0
                    };
                    peer.write_u32(if op == 3 { 10 } else { 9 }).await.unwrap();
                    peer.write_u8(if op == 3 { 102 } else { 101 })
                        .await
                        .unwrap();
                    peer.write_u32(id).await.unwrap();
                    if op == 3 {
                        peer.write_all(&[0, 0, 0, 1, 42]).await.unwrap()
                    } else {
                        peer.write_u32(status).await.unwrap()
                    }
                    if op == 13 {
                        break;
                    }
                }
                steps
            };
            let (result, steps) = tokio::time::timeout(Duration::from_secs(5), async {
                tokio::join!(
                    client.upload("folder/out", b"data", true, &progress),
                    server
                )
            })
            .await
            .unwrap();
            assert!(result.is_none());
            assert_eq!(steps.contains(&200), failure == 200);
            assert_eq!(
                progress.completed.load(Ordering::Relaxed),
                if failure == 6 { 0 } else { 4 }
            );
        }
    }

    #[cfg(target_os = "macos")]
    #[tokio::test(flavor = "current_thread")]
    async fn openssh_round_trip() {
        use std::{fs, os::fd::OwnedFd, os::unix::net::UnixStream, process::Command};
        struct Fixture(std::path::PathBuf);
        impl Drop for Fixture {
            fn drop(&mut self) {
                let _ = fs::remove_dir_all(&self.0);
            }
        }
        let dir = std::env::temp_dir().join(format!(
            "sftp-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        fs::create_dir(&dir).unwrap();
        let root = Fixture(dir);
        let run = |path: &'static str, op: u8, input: Vec<u8>| {
            let (a, b) = UnixStream::pair().unwrap();
            a.set_nonblocking(true).unwrap();
            let mut child = Command::new("/usr/libexec/sftp-server")
                .current_dir(&root.0)
                .stdin(OwnedFd::from(b.try_clone().unwrap()))
                .stdout(OwnedFd::from(b))
                .spawn()
                .unwrap();
            async move {
                let mut client = Client {
                    stream: tokio::net::UnixStream::from_std(a).unwrap(),
                    id: 0,
                };
                let result =
                    tokio::time::timeout(Duration::from_secs(5), client.perform(path, op, &input))
                        .await;
                drop(client);
                let _ = child.kill();
                child.wait().unwrap();
                result.unwrap()
            }
        };
        let binary: Vec<u8> = (0..100000).map(|i| i as u8).collect();
        let name = "space ' ; $ 音";
        assert!(run(name, 2, binary.clone()).await.is_some());
        assert!(run(name, 2, vec![1]).await.is_none());
        assert_eq!(run(name, 1, vec![]).await.unwrap().as_slice(), binary);
        let largest = vec![0xa5; LIMIT];
        assert!(run("largest", 2, largest.clone()).await.is_some());
        assert_eq!(run("largest", 1, vec![]).await.unwrap().as_slice(), largest);
        let oversized = fs::File::create(root.0.join("oversized")).unwrap();
        oversized.set_len(LIMIT as u64 + 1).unwrap();
        assert!(run("oversized", 1, vec![]).await.is_none());
        assert!(run("empty", 2, vec![]).await.is_some());
        assert!(run("empty", 1, vec![]).await.unwrap().is_empty());
        std::os::unix::fs::symlink(name, root.0.join("link")).unwrap();
        assert!(run("link", 1, vec![]).await.is_none());
        assert!(run("folder", 4, vec![]).await.is_some());
        assert!(run("folder", 4, vec![]).await.is_none());
        let details = run(".", 3, vec![]).await.unwrap();
        let offset = details
            .windows(name.len())
            .position(|v| v == name.as_bytes())
            .unwrap();
        assert_eq!(
            &details[offset - 13..offset - 4],
            &[b'f', 0, 0, 0, 0, 0, 1, 134, 160]
        );
        assert!(
            fs::read_dir(&root.0).unwrap().all(|e| !e
                .unwrap()
                .file_name()
                .to_string_lossy()
                .ends_with(".part"))
        );
        let list = String::from_utf8(run(".", 0, vec![]).await.unwrap().to_vec()).unwrap();
        assert!(
            list.contains("dfolder\0")
                && list.contains(&format!("f{name}\0"))
                && !list.contains("link")
        );
    }
}
