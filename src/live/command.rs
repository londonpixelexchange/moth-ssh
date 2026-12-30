//! A separate exec channel on the authenticated SSH connection. Terminal
//! bytes, escape sequences and shell prompts never determine the result.
use super::*;

const LIMIT: usize = 65536;

#[derive(Default)]
pub(super) struct ResultData {
    stdout: Zeroizing<Vec<u8>>,
    stderr: Zeroizing<Vec<u8>>,
    status: u32,
}

pub(super) async fn run<H: client::Handler>(
    ssh: &client::Handle<H>,
    text: Zeroizing<String>,
    mut reply: oneshot::Sender<ResultData>,
) {
    let deadline = tokio::time::Instant::now() + Duration::from_secs(20);
    let Ok(Ok(mut channel)) = tokio::time::timeout_at(deadline, ssh.channel_open_session()).await
    else {
        return;
    };
    let result = tokio::select! {
        biased;
        _ = reply.closed() => None,
        _ = tokio::time::sleep_until(deadline) => None,
        result = execute(&mut channel, &text) => result,
    };
    if let Some(result) = result {
        let _ = reply.send(result);
    }
    let _ = tokio::time::timeout(Duration::from_secs(1), channel.close()).await;
}

async fn execute(channel: &mut russh::Channel<client::Msg>, text: &str) -> Option<ResultData> {
    channel.exec(true, text.as_bytes()).await.ok()?;
    let mut result = ResultData::default();
    let mut accepted = false;
    let mut status = None;
    loop {
        let message = channel.wait().await?;
        let remaining = LIMIT - result.stdout.len() - result.stderr.len();
        match message {
            ChannelMsg::Success if !accepted => {
                accepted = true;
                channel.eof().await.ok()?;
            }
            ChannelMsg::WindowAdjusted { .. } => {}
            ChannelMsg::Data { data } if accepted && data.len() <= remaining => {
                result.stdout.extend_from_slice(&data);
            }
            ChannelMsg::ExtendedData { data, ext: 1 } if accepted && data.len() <= remaining => {
                result.stderr.extend_from_slice(&data);
            }
            ChannelMsg::ExitStatus { exit_status } if accepted && status.is_none() => {
                status = Some(exit_status);
            }
            ChannelMsg::Eof if accepted => {}
            ChannelMsg::Close => {
                result.status = status?;
                return Some(result);
            }
            _ => return None,
        }
    }
}

pub struct Job(oneshot::Receiver<ResultData>);

/// # Safety
/// The command must contain len readable bytes. The handle must remain live
/// until return. The caller owns the returned job independently of the tab.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn moth_command_start(
    handle: &Live,
    bytes: *const u8,
    len: usize,
) -> *mut Job {
    let Some(tx) = &handle.auxiliary else {
        return std::ptr::null_mut();
    };
    if bytes.is_null() || !(1..=4096).contains(&len) {
        return std::ptr::null_mut();
    }
    let Ok(text) = std::str::from_utf8(unsafe { std::slice::from_raw_parts(bytes, len) }) else {
        return std::ptr::null_mut();
    };
    if text.trim().is_empty() || text.chars().any(char::is_control) {
        return std::ptr::null_mut();
    }
    let (reply, receiver) = oneshot::channel();
    if tx
        .try_send(Auxiliary::Command(Zeroizing::new(text.to_owned()), reply))
        .is_err()
    {
        return std::ptr::null_mut();
    }
    Box::into_raw(Box::new(Job(receiver)))
}

/// # Safety
/// The job, a 65536-byte output buffer and three scalars must be valid,
/// writable, disjoint and exclusively borrowed for the duration of this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn moth_command_poll(
    job: &mut Job,
    buffer: *mut u8,
    out: &mut usize,
    err: &mut usize,
    status: &mut u32,
) -> i32 {
    match job.0.try_recv() {
        Ok(result) => {
            *out = result.stdout.len();
            *err = result.stderr.len();
            *status = result.status;
            unsafe {
                std::ptr::copy_nonoverlapping(result.stdout.as_ptr(), buffer, *out);
                std::ptr::copy_nonoverlapping(result.stderr.as_ptr(), buffer.add(*out), *err);
            }
            1
        }
        Err(oneshot::error::TryRecvError::Empty) => 0,
        Err(oneshot::error::TryRecvError::Closed) => -1,
    }
}

/// # Safety
/// Pass the owned pointer returned by moth_command_start exactly once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn moth_command_free(job: *mut Job) {
    if !job.is_null() {
        drop(unsafe { Box::from_raw(job) });
    }
}

#[cfg(test)]
#[tokio::test]
async fn separate_channel_and_status() {
    let (session, mut shell, _) = crate::demo::connect().await.unwrap();
    for text in ["missing", "oversized", "reject", "fixture"] {
        let (reply, receiver) = oneshot::channel();
        run(&session, Zeroizing::new(text.to_owned()), reply).await;
        if text == "fixture" {
            let mut job = Job(receiver);
            let mut buffer = vec![0; LIMIT];
            let (mut out, mut err, mut status) = (0, 0, 0);
            let result = unsafe {
                moth_command_poll(
                    &mut job,
                    buffer.as_mut_ptr(),
                    &mut out,
                    &mut err,
                    &mut status,
                )
            };
            assert_eq!((result, out, err, status), (1, 3, 4, 17));
            assert_eq!(&buffer[..7], b"outwarn");
        } else {
            assert!(receiver.await.is_err());
        }
    }
    shell.data_bytes(b"whoami\0".to_vec()).await.unwrap();
    while let Some(message) = shell.wait().await {
        if let ChannelMsg::Data { data } = message {
            assert_eq!(&data[..], b"demo\0");
            return;
        }
    }
    panic!("interactive session closed");
}
