//! The UI owns one handle. A worker owns its runtime, network and credentials.
use super::*;
use tokio::sync::{mpsc, oneshot};
use zeroize::Zeroizing;

type Output = mpsc::Sender<(i32, Vec<u8>)>;
mod eternal;
#[cfg(any(feature = "mosh", feature = "upstream-mosh"))]
#[cfg_attr(feature = "upstream-mosh", path = "live/upstream.rs")]
mod mobile;
mod telnet;

#[repr(C)]
pub struct Options {
    keepalive: u32,
    et_port: u16,
    transport: u8,
    tmux_mode: u8,
}

enum Action {
    Resume,
    Input(Vec<u8>),
    Resize(u32, u32),
    Rekey,
}
pub struct Live {
    tx: mpsc::Sender<Action>,
    installer: Option<mpsc::Sender<String>>,
    rx: mpsc::Receiver<(i32, Vec<u8>)>,
    _stop: oneshot::Sender<()>,
}

struct Pin {
    expected: String,
    events: Output,
    policy: Policy,
    destination: bool,
}

impl client::Handler for Pin {
    type Error = russh::Error;
    async fn check_server_key(
        &mut self,
        presented: &PublicKeyOrCertificate,
    ) -> Result<bool, Self::Error> {
        let PublicKeyOrCertificate::PublicKey { key, .. } = presented else {
            return Ok(false);
        };
        let actual = key.fingerprint(HashAlg::Sha256).to_string();
        if actual != self.expected {
            let _ = self
                .events
                .send((
                    if self.expected.is_empty() { 2 } else { 3 },
                    actual.into_bytes(),
                ))
                .await;
            return Ok(false);
        }
        Ok(self.policy.permits(key.algorithm()))
    }
    async fn kex_done(
        &mut self,
        _: Option<&[u8]>,
        names: &Names,
        _: &mut client::Session,
    ) -> Result<(), Self::Error> {
        if !(names.kex == kex::MLKEM768X25519_SHA256
            || (self.policy == Policy::Automatic && names.kex == kex::CURVE25519))
            || !self.policy.permits(names.key.clone())
        {
            return Err(russh::Error::UnknownKey);
        }
        if !self.destination {
            return Ok(());
        }
        let detail = format!(
            "{}\n{}\n{} / {}",
            names.kex.as_ref(),
            names.key,
            names.client_cipher.as_ref(),
            names.server_cipher.as_ref()
        );
        self.events
            .send((4, detail.into_bytes()))
            .await
            .map_err(|_| russh::Error::Disconnect)
    }
}

struct Request {
    host: String,
    port: u16,
    user: String,
    pin: String,
    policy: Policy,
    password: Zeroizing<String>,
    identity: Zeroizing<String>,
}

async fn authenticate(ssh: &mut client::Handle<Pin>, req: Request) -> Result<String, i32> {
    let (auth, method) = if req.identity.is_empty() {
        if req.policy == Policy::Composite {
            return Err(-4);
        }
        (
            ssh.authenticate_password(req.user, req.password.as_str())
                .await,
            "Password".to_string(),
        )
    } else {
        let pass = (!req.password.is_empty()).then_some(req.password.as_str());
        let private = decode_secret_key(&req.identity, pass).map_err(|_| -3)?;
        if !req.policy.permits_identity(private.algorithm()) {
            return Err(-4);
        }
        let rsa = matches!(private.algorithm(), Algorithm::Rsa { .. });
        let name = if rsa {
            "rsa-sha2-512".to_string()
        } else {
            private.algorithm().to_string()
        };
        (
            ssh.authenticate_publickey_direct(
                req.user,
                PrivateKeyWithHashAlg::new(Arc::new(private), rsa.then_some(HashAlg::Sha512)),
            )
            .await,
            name,
        )
    };
    drop(req.password);
    drop(req.identity);
    if !auth.map_err(|_| -5)?.success() {
        return Err(-5);
    }
    Ok(method)
}

// Only resolve the first hop here. Later names belong to the jump host's network.
async fn connect_first_hop(host: &str, port: u16) -> Result<tokio::net::TcpStream, i32> {
    use std::io::ErrorKind;
    let addresses: Vec<_> = tokio::net::lookup_host((host, port))
        .await
        .map_err(|_| -16)?
        .collect();
    if addresses.is_empty() {
        return Err(-16);
    }
    tokio::net::TcpStream::connect(addresses.as_slice())
        .await
        .map_err(|error| match error.kind() {
            ErrorKind::ConnectionRefused => -17,
            ErrorKind::TimedOut => -1,
            ErrorKind::NetworkUnreachable | ErrorKind::HostUnreachable => -18,
            _ => -19,
        })
}

async fn run(
    route: Vec<Request>,
    options: Options,
    session_name: String,
    size: (u32, u32),
    mut installs: mpsc::Receiver<String>,
    mut input: mpsc::Receiver<Action>,
    output: Output,
) -> Result<(), i32> {
    let (cols, rows) = size;
    let count = route.len();
    let target = route.last().ok_or(-2)?.host.clone();
    if options.transport == 1 {
        let req = route.last().ok_or(-2)?;
        return telnet::run(&target, req.port, cols, rows, input, output).await;
    }
    #[cfg(feature = "upstream-mosh")]
    let mut peer = None;
    let establish = async {
        let mut tunnels: Vec<client::Handle<Pin>> = Vec::new();
        let mut method = String::new();
        for (index, req) in route.into_iter().enumerate() {
            output
                .send((6, index.to_string().into_bytes()))
                .await
                .map_err(|_| -7)?;
            let handler = Pin {
                expected: req.pin.clone(),
                events: output.clone(),
                policy: req.policy,
                destination: index + 1 == count,
            };
            let mut config = req.policy.config();
            if options.keepalive > 0 {
                config.keepalive_interval = Some(Duration::from_secs(options.keepalive.into()));
                config.keepalive_max = 3;
            }
            let config = Arc::new(config);
            // Only the outermost host is reached via a local TCP socket.
            let mut ssh = if let Some(previous) = tunnels.last() {
                let stream = previous
                    .channel_open_direct_tcpip(&req.host, u32::from(req.port), "127.0.0.1", 0)
                    .await
                    .map_err(|_| -9)?
                    .into_stream();
                client::connect_stream(config, stream, handler).await
            } else {
                let stream = connect_first_hop(&req.host, req.port).await?;
                // Mosh uses the exact address authenticated over SSH, even with round-robin DNS.
                #[cfg(feature = "upstream-mosh")]
                if options.transport == 2 {
                    peer = Some(stream.peer_addr().map_err(|_| -20)?.ip().to_string());
                }
                let _ = stream.set_nodelay(true);
                if options.keepalive > 0 {
                    // Kernel keepalives can still operate when application timers pause.
                    // Retain the OS retransmission budget during a transient outage.
                    let tcp = socket2::TcpKeepalive::new()
                        .with_time(Duration::from_secs(options.keepalive.into()));
                    let _ = socket2::SockRef::from(&stream).set_tcp_keepalive(&tcp);
                }
                client::connect_stream(config, stream, handler).await
            }
            .map_err(|_| -2)?;
            method = authenticate(&mut ssh, req).await?;
            tunnels.push(ssh);
        }
        let ssh = tunnels.pop().ok_or(-2)?;
        let mut channel = ssh.channel_open_session().await.map_err(|_| -6)?;
        if options.transport >= 2 {
            let command = match options.transport {
                2 => "mosh-server new -s -c 256 -l LANG=en_US.UTF-8",
                3 => "etterminal",
                _ => return Err(-10),
            };
            channel.exec(true, command).await.map_err(|_| -10)?;
            if options.transport == 3 {
                channel
                    .data_bytes(eternal::bootstrap()?)
                    .await
                    .map_err(|_| -10)?;
                channel.eof().await.map_err(|_| -10)?;
            }
            let mut reply = Zeroizing::new(Vec::new());
            while let Some(packet) = channel.wait().await {
                match packet {
                    ChannelMsg::Data { data } => {
                        if reply.len() + data.len() > 65536 {
                            return Err(-10);
                        }
                        reply.extend_from_slice(&data);
                    }
                    ChannelMsg::Failure => return Err(-10),
                    ChannelMsg::Eof | ChannelMsg::Close => break,
                    _ => {}
                }
            }
            let prefix = if options.transport == 2 {
                "MOSH CONNECT "
            } else {
                "IDPASSKEY:"
            };
            let value = std::str::from_utf8(&reply)
                .map_err(|_| -10)?
                .lines()
                .find_map(|line| line.strip_prefix(prefix))
                .ok_or(-10)?;
            return Ok((
                ssh,
                channel,
                tunnels,
                Some(Zeroizing::new(value.to_string())),
            ));
        }
        channel
            .request_pty(true, "xterm-256color", cols, rows, 0, 0, &[])
            .await
            .map_err(|_| -6)?;
        for shell in [false, true] {
            if shell {
                if options.tmux_mode == 0 {
                    channel.request_shell(true).await.map_err(|_| -6)?;
                } else {
                    let action = match options.tmux_mode {
                        3 => format!("attach-session -t ={session_name}"),
                        2 => format!("new-session -A -s {session_name}"),
                        _ => format!("new-session -s {session_name}"),
                    };
                    channel.exec(true, format!("sh -c 'PATH=$PATH:/opt/homebrew/bin:/usr/local/bin; exec tmux -u {action}'")).await.map_err(|_| -6)?;
                }
            }
            loop {
                match channel.wait().await {
                    Some(ChannelMsg::WindowAdjusted { .. }) => continue,
                    Some(ChannelMsg::Success) => break,
                    _ => return Err(-6),
                }
            }
        }
        output
            .send((5, method.into_bytes()))
            .await
            .map_err(|_| -7)?;
        Ok((ssh, channel, tunnels, None))
    };
    let (ssh, channel, _tunnels, bootstrap) =
        tokio::time::timeout(Duration::from_secs(25 * count as u64), establish)
            .await
            .map_err(|_| -1)??;
    if let Some(token) = bootstrap {
        drop(channel);
        drop(ssh);
        drop(_tunnels);
        #[cfg(feature = "upstream-mosh")]
        let target = peer.unwrap_or(target);
        return match options.transport {
            #[cfg(any(feature = "mosh", feature = "upstream-mosh"))]
            2 => mobile::run(&target, &token, cols, rows, input, output).await,
            3 => eternal::run(&target, options.et_port, &token, input, output).await,
            _ => Err(-10),
        };
    }
    let (mut reader, writer) = channel.split();
    let send = async {
        while let Some(action) = input.recv().await {
            match action {
                Action::Input(data) => writer.data_bytes(data).await.map_err(|_| -7)?,
                Action::Resize(w, h) => writer.window_change(w, h, 0, 0).await.map_err(|_| -7)?,
                // A late reply after suspension is not proof of disconnection.
                // Keep reading and writing while normal keepalive policy decides.
                Action::Resume => ssh.send_keepalive(true).await.map_err(|_| -7)?,
                Action::Rekey => ssh.rekey_soon().await.map_err(|_| -7)?,
            }
        }
        Ok(())
    };
    let receive = async {
        while let Some(message) = reader.wait().await {
            match message {
                ChannelMsg::Data { data } | ChannelMsg::ExtendedData { data, .. } => {
                    for chunk in data.chunks(16384) {
                        output.send((1, chunk.to_vec())).await.map_err(|_| -7)?;
                    }
                }
                ChannelMsg::ExitStatus { exit_status }
                    if options.tmux_mode != 0 && exit_status != 0 =>
                {
                    return Err(if options.tmux_mode == 3 { -15 } else { -10 });
                }
                ChannelMsg::Eof if options.tmux_mode != 0 => continue,
                ChannelMsg::Close | ChannelMsg::Eof => return Ok(()),
                _ => {}
            }
        }
        Err(-7)
    };
    let install = async {
        while let Some(line) = installs.recv().await {
            let event =
                tokio::time::timeout(Duration::from_secs(20), install_public_key(&ssh, &line))
                    .await
                    .ok()
                    .flatten()
                    .unwrap_or(12);
            output.send((event, vec![])).await.map_err(|_| -7)?;
        }
        Ok(())
    };
    tokio::select! {r=send=>r,r=receive=>r,r=install=>r}
}

#[repr(C)]
pub struct Endpoint {
    host: *const c_char,
    user: *const c_char,
    pin: *const c_char,
    password: *const c_char,
    identity: *const c_char,
    port: u16,
    policy: u8,
}

/// # Safety
/// The array and all its NUL-terminated UTF-8 strings are borrowed until return.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn moth_open_route(
    endpoints: *const Endpoint,
    count: usize,
    options: Options,
    session: *const c_char,
    cols: u32,
    rows: u32,
) -> *mut Live {
    let start = || {
        let read = |p: *const c_char| {
            if p.is_null() {
                None
            } else {
                unsafe { CStr::from_ptr(p) }
                    .to_str()
                    .ok()
                    .map(str::to_owned)
            }
        };
        if endpoints.is_null() || !(1..=5).contains(&count) {
            return None;
        }
        if options.transport > 3
            || (options.transport != 0 && count != 1)
            || (options.transport == 3 && options.et_port == 0)
            || (options.transport == 2 && !cfg!(any(feature = "mosh", feature = "upstream-mosh")))
        {
            return None;
        }
        let name = read(session)?;
        if options.tmux_mode > 3
            || (options.tmux_mode != 0
                && (options.transport != 0
                    || name.is_empty()
                    || name.len() > 64
                    || name.starts_with('-')
                    || !name
                        .bytes()
                        .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'-' | b'_'))))
        {
            return None;
        }
        let mut route = Vec::with_capacity(count);
        for endpoint in unsafe { std::slice::from_raw_parts(endpoints, count) } {
            let policy = match endpoint.policy {
                0 => Policy::Automatic,
                1 => Policy::Hybrid,
                2 => Policy::Composite,
                _ => return None,
            };
            let req = Request {
                host: read(endpoint.host)?,
                port: endpoint.port,
                user: read(endpoint.user)?,
                pin: read(endpoint.pin)?,
                password: Zeroizing::new(read(endpoint.password)?),
                identity: Zeroizing::new(read(endpoint.identity)?),
                policy,
            };
            if req.host.is_empty() || req.user.is_empty() || req.port == 0 {
                return None;
            }
            route.push(req);
        }
        let (tx, input) = mpsc::channel(64);
        let (install_tx, installs) = mpsc::channel(1);
        let installer = (options.transport == 0).then_some(install_tx);
        let (output, rx) = mpsc::channel(16);
        let (stop, cancel) = oneshot::channel();
        std::thread::Builder::new()
            .stack_size(8 * 1024 * 1024)
            .spawn(move || {
                if let Ok(runtime) = tokio::runtime::Builder::new_current_thread()
                    .enable_all()
                    .build()
                {
                    runtime.block_on(async {
                        let session = run(route, options, name, (cols,rows), installs, input, output.clone());
                        tokio::pin!(session);
                        tokio::select! {
                            _=cancel=>{
                                // A closed input channel gives roaming clients a short
                                // opportunity to tell the peer to end its session.
                                let _ = tokio::time::timeout(Duration::from_millis(400), session).await;
                            },
                            result=&mut session=>{
                                let _=output.send((result.err().unwrap_or(-8),vec![])).await;
                            }
                        }
                    })
                }
            })
            .ok()?;
        Some(Box::into_raw(Box::new(Live {
            tx,
            installer,
            rx,
            _stop: stop,
        })))
    };
    std::panic::catch_unwind(start)
        .ok()
        .flatten()
        .unwrap_or(std::ptr::null_mut())
}

/// # Safety
/// Serial use of a live handle. Data must be readable for len bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn moth_write(
    handle: &Live,
    data: *const u8,
    len: usize,
    cols: u32,
    rows: u32,
) -> bool {
    let action = if len > 0 {
        if data.is_null() || len > 65536 {
            return false;
        }
        Action::Input(unsafe { std::slice::from_raw_parts(data, len) }.to_vec())
    } else if cols > 0 && rows > 0 {
        Action::Resize(cols, rows)
    } else {
        Action::Rekey
    };
    handle.tx.try_send(action).is_ok()
}

/// # Safety
/// Serial use of a live handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn moth_input_closed(handle: &Live) -> bool {
    handle.tx.is_closed()
}

#[cfg(test)]
#[test]
fn input_pressure_and_disconnect_are_distinct() {
    let (tx, input) = mpsc::channel(1);
    let (output, rx) = mpsc::channel(1);
    let (_stop, _cancel) = oneshot::channel();
    let mut live = Live { tx, installer: None, rx, _stop };
    let write = || unsafe { moth_write(&live, b"a".as_ptr(), 1, 0, 0) };
    assert!(write());
    assert!(!write());
    assert!(!unsafe { moth_input_closed(&live) });
    drop(input);
    output.try_send((-7, vec![])).unwrap();
    assert!(!write());
    assert!(unsafe { moth_input_closed(&live) });
    let mut bytes = [0; 16384];
    let mut len = 0;
    assert_eq!(unsafe { moth_poll(&mut live, bytes.as_mut_ptr(), &mut len) }, -7);
}

/// # Safety
/// Exclusive handle, disjoint writable 16384-byte buffer and length.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn moth_poll(handle: &mut Live, buf: *mut u8, len: &mut usize) -> i32 {
    *len = 0;
    match handle.rx.try_recv() {
        Ok((kind, bytes)) => {
            if bytes.len() > 16384 || buf.is_null() {
                return -7;
            }
            unsafe { buf.copy_from_nonoverlapping(bytes.as_ptr(), bytes.len()) }
            *len = bytes.len();
            kind
        }
        Err(mpsc::error::TryRecvError::Empty) => 0,
        Err(_) => -7,
    }
}

/// # Safety
/// Release once, with no concurrent calls.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn moth_close(ptr: *mut Live) {
    if !ptr.is_null() {
        drop(unsafe { Box::from_raw(ptr) })
    }
}

/// # Safety
/// Requires exclusive access to an open live handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn moth_resume(handle: &mut Live) -> bool {
    handle.tx.try_send(Action::Resume).is_ok()
}

async fn display(output: &Output, bytes: &[u8]) -> Result<(), i32> {
    for chunk in bytes.chunks(16384) {
        output.send((1, chunk.to_vec())).await.map_err(|_| -7)?;
    }
    Ok(())
}

// Use the final authenticated server, independent of the terminal.
async fn install_public_key(ssh: &client::Handle<Pin>, line: &str) -> Option<i32> {
    let mut channel = ssh.channel_open_session().await.ok()?;
    let script = include_str!("live/install.sh").replace('\'', "'\\''");
    channel.exec(true, format!("sh -c '{script}'")).await.ok()?;
    loop {
        match channel.wait().await? {
            ChannelMsg::Success => break,
            ChannelMsg::WindowAdjusted { .. } => continue,
            _ => return None,
        }
    }
    channel
        .data_bytes(format!("{line}\n").into_bytes())
        .await
        .ok()?;
    channel.eof().await.ok()?;
    let mut response = Vec::new();
    loop {
        match channel.wait().await? {
            ChannelMsg::Data { data } if response.len() + data.len() <= 4096 => {
                response.extend_from_slice(&data)
            }
            ChannelMsg::ExitStatus { exit_status: 0 } => {
                return match response.as_slice() {
                    b"MOTH-ADDED\n" => Some(10),
                    b"MOTH-PRESENT\n" => Some(11),
                    _ => None,
                };
            }
            ChannelMsg::WindowAdjusted { .. } | ChannelMsg::Eof => {}
            _ => return None,
        }
    }
}

/// # Safety
/// Requires a live handle and two borrowed NUL-terminated strings.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn moth_install_public_key(
    handle: &Live,
    line: *const c_char,
    fingerprint: *const c_char,
) -> bool {
    let Some(tx) = &handle.installer else {
        return false;
    };
    if line.is_null() || fingerprint.is_null() {
        return false;
    }
    let Ok(text) = unsafe { CStr::from_ptr(line) }.to_str() else {
        return false;
    };
    if text.len() > 16384 || text.contains(['\r', '\n']) {
        return false;
    }
    let Ok(key) = ssh_key::PublicKey::from_openssh(text) else {
        return false;
    };
    if !key.comment().is_empty()
        || key.fingerprint(HashAlg::Sha256).to_string().as_bytes()
            != unsafe { CStr::from_ptr(fingerprint) }.to_bytes()
    {
        return false;
    }
    let Ok(canonical) = key.to_openssh() else {
        return false;
    };
    tx.try_send(canonical).is_ok()
}
