//! A self-contained SSH peer for exercising the client without credentials.
use super::*;
use russh::{
    Channel, ChannelId, Error, Pty,
    server::{self, Session},
};
use tokio::runtime::Runtime;

struct Peer {
    allowed: PublicKey,
    size: (u32, u32),
    pending: Vec<u8>,
}

impl server::Handler for Peer {
    type Error = Error;
    async fn auth_publickey(
        &mut self,
        user: &str,
        key: server::VerifiedPublicKey<'_>,
    ) -> Result<server::Auth, Error> {
        if user == "demo"
            && *key.algorithm == Algorithm::MlDsa44Ed25519
            && key.public_key.key_data() == self.allowed.key_data()
        {
            Ok(server::Auth::Accept)
        } else {
            Err(Error::Disconnect)
        }
    }
    async fn channel_open_session(
        &mut self,
        _: Channel<server::Msg>,
        reply: server::ChannelOpenHandle,
        _: &mut Session,
    ) -> Result<(), Error> {
        reply.accept().await;
        Ok(())
    }
    async fn pty_request(
        &mut self,
        id: ChannelId,
        _: &str,
        cols: u32,
        rows: u32,
        _: u32,
        _: u32,
        _: &[(Pty, u32)],
        s: &mut Session,
    ) -> Result<(), Error> {
        self.size = (cols, rows);
        s.channel_success(id)
    }
    #[cfg(test)]
    async fn channel_open_direct_tcpip(
        &mut self,
        _: Channel<server::Msg>,
        host: &str,
        port: u32,
        origin: &str,
        origin_port: u32,
        reply: server::ChannelOpenHandle,
        _: &mut Session,
    ) -> Result<(), Error> {
        assert_eq!((host, port, origin), ("127.0.0.1", 8080, "127.0.0.1"));
        assert!(origin_port > 0);
        reply.accept().await;
        Ok(())
    }
    #[cfg(test)]
    async fn exec_request(
        &mut self,
        id: ChannelId,
        data: &[u8],
        s: &mut Session,
    ) -> Result<(), Error> {
        if data == b"reject" {
            return s.channel_failure(id);
        }
        s.channel_success(id)?;
        if data == b"oversized" {
            s.data(id, vec![0; 65537])?;
        } else {
            s.data(id, b"out".to_vec())?;
            s.extended_data(id, 1, b"warn".to_vec())?;
        }
        s.eof(id)?;
        if data != b"missing" {
            s.exit_status_request(id, 17)?;
        }
        s.close(id)
    }
    async fn shell_request(&mut self, id: ChannelId, s: &mut Session) -> Result<(), Error> {
        s.channel_success(id)
    }
    async fn data(&mut self, id: ChannelId, data: &[u8], s: &mut Session) -> Result<(), Error> {
        if self.pending.len() + data.len() > 1024 {
            return Err(Error::Disconnect);
        }
        self.pending.extend_from_slice(data);
        if self.pending.last() != Some(&0) {
            return Ok(());
        }
        self.pending.pop();
        let cmd = std::str::from_utf8(&self.pending).map_err(|_| Error::Disconnect)?;
        let output=match cmd {
            "help" => "echo <text>   send a message\nwhoami        signed-in user\nsize          terminal columns × rows\ntime          Unix time in seconds\nrekey         renew session keys".to_owned(),
            "whoami" => "demo".into(),
            "size" => format!("{} × {}", self.size.0,self.size.1),
            "time" => std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap_or_default().as_secs().to_string(),
            "rekey" => "Session keys renewed".into(),
            _ => cmd.strip_prefix("echo ").unwrap_or("Unknown command. Try help.").to_owned(),
        };
        self.pending.clear();
        s.data(id, format!("{output}\0").into_bytes())
    }
}

pub struct Demo {
    runtime: Runtime,
    session: client::Handle<Verifier>,
    channel: Channel<client::Msg>,
    report: Arc<Mutex<Report>>,
}

pub(super) async fn connect() -> Result<
    (
        client::Handle<Verifier>,
        Channel<client::Msg>,
        Arc<Mutex<Report>>,
    ),
    Error,
> {
    let generate = || {
        PrivateKey::random(&mut key::safe_rng(), Algorithm::MlDsa44Ed25519)
            .map_err(|_| Error::Disconnect)
    };
    let host = generate()?;
    let user = generate()?;
    let report = Arc::new(Mutex::new(Report::default()));
    let handler = Verifier {
        pin: host.public_key().clone(),
        policy: Policy::Composite,
        report: report.clone(),
    };
    let peer = Peer {
        allowed: user.public_key().clone(),
        size: (0, 0),
        pending: Vec::new(),
    };
    let mut config = server::Config::default();
    config.keys = vec![host];
    config.preferred.key = vec![Algorithm::MlDsa44Ed25519].into();
    let (local, remote) = tokio::io::duplex(65536);
    tokio::spawn(async move {
        if let Ok(server) = server::run_stream(Arc::new(config), remote, peer).await {
            let _ = server.await;
        }
    });
    let mut session =
        client::connect_stream(Arc::new(Policy::Composite.config()), local, handler).await?;
    let identity = PrivateKeyWithHashAlg::new(Arc::new(user), None);
    if !session
        .authenticate_publickey_direct("demo", identity)
        .await?
        .success()
    {
        return Err(Error::Disconnect);
    }
    report.lock().unwrap().composite_user = 1;
    let mut channel = session.channel_open_session().await?;
    channel
        .request_pty(true, "vt100", 40, 24, 0, 0, &[])
        .await?;
    for request in 0..2 {
        if request == 1 {
            channel.request_shell(true).await?;
        }
        loop {
            match channel.wait().await {
                Some(ChannelMsg::Success) => break,
                Some(ChannelMsg::WindowAdjusted { .. }) => continue,
                _ => return Err(Error::Disconnect),
            }
        }
    }
    Ok((session, channel, report))
}

#[unsafe(no_mangle)]
pub extern "C" fn moth_demo_open() -> *mut Demo {
    std::panic::catch_unwind(|| {
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .ok()?;
        let (session, channel, report) = runtime
            .block_on(async { tokio::time::timeout(Duration::from_secs(10), connect()).await })
            .ok()?
            .ok()?;
        Some(Box::into_raw(Box::new(Demo {
            runtime,
            session,
            channel,
            report,
        })))
    })
    .ok()
    .flatten()
    .unwrap_or(std::ptr::null_mut())
}

/// # Safety
/// Exclusive live handle, borrowed C string, writable disjoint 2048-byte output
/// and report. Discard the session after any failure.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn moth_demo_send(
    ptr: *mut Demo,
    input: *const c_char,
    output: *mut u8,
    result: *mut Report,
) -> i32 {
    if ptr.is_null() || input.is_null() || output.is_null() || result.is_null() {
        return -1;
    }
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        let Demo {
            runtime,
            session,
            channel,
            report,
        } = unsafe { &mut *ptr };
        let bytes = unsafe { CStr::from_ptr(input) }.to_bytes_with_nul();
        if bytes.len() > 1024 {
            return -1;
        }
        let exchange = async {
            if bytes == b"rekey\0" {
                let before = report.lock().unwrap().exchanges;
                session.rekey_soon().await.ok()?;
                while report.lock().unwrap().exchanges == before {
                    tokio::time::sleep(Duration::from_millis(5)).await;
                }
            }
            channel.data(bytes).await.ok()?;
            let mut reply = Vec::new();
            loop {
                match channel.wait().await? {
                    ChannelMsg::Data { data } => {
                        if reply.len() + data.len() > 2048 {
                            return None;
                        }
                        reply.extend_from_slice(&data);
                        if reply.last() == Some(&0) {
                            return Some(reply);
                        }
                    }
                    ChannelMsg::WindowAdjusted { .. } => continue,
                    _ => return None,
                }
            }
        };
        let Ok(Some(reply)) = runtime
            .block_on(async { tokio::time::timeout(Duration::from_secs(10), exchange).await })
        else {
            return -1;
        };
        unsafe {
            output.copy_from_nonoverlapping(reply.as_ptr(), reply.len());
            result.write(*report.lock().unwrap());
        }
        (reply.len() - 1) as i32
    }))
    .unwrap_or(-1)
}

/// # Safety
/// Release an exclusively owned handle exactly once after the last call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn moth_demo_close(ptr: *mut Demo) {
    if !ptr.is_null() {
        drop(unsafe { Box::from_raw(ptr) });
    }
}
