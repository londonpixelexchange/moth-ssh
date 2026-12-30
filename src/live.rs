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

// Tokio drains queued values after the sender is dropped. A closed tab
// invalidates pending input and key installation requests immediately.
async fn next_live<T>(receiver: &mut mpsc::Receiver<T>) -> Option<T> {
    let value = receiver.recv().await?;
    (!receiver.is_closed()).then_some(value)
}

enum Action {
    Resume,
    Input(Vec<u8>),
    Resize(u32, u32, u32, u32),
    Rekey,
}
mod command;
mod forwarding;
mod sftp;

enum Auxiliary {
    File(sftp::Request),
    Install(String),
    Forward(forwarding::Request),
    Command(Zeroizing<String>, oneshot::Sender<command::ResultData>),
}

pub struct Live {
    tx: mpsc::Sender<Action>,
    auxiliary: Option<mpsc::Sender<Auxiliary>>,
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

// The Files extension opens a pinned SFTP connection with one explicit credential.
fn files_login_allowed(req: &Request) -> bool {
    !req.pin.is_empty()
        && if req.identity.is_empty() {
            !req.password.is_empty() && req.policy != Policy::Composite
        } else {
            req.password.is_empty() && req.identity.len() < 65536
        }
}

#[test]
fn files_requires_pin_and_one_credential() {
    let mut req = Request {
        host: "example.invalid".into(),
        user: "sample".into(),
        port: 22,
        pin: String::new(),
        policy: Policy::Automatic,
        password: Zeroizing::new(String::new()),
        identity: Zeroizing::new("key".into()),
    };
    assert!(!files_login_allowed(&req));
    req.pin = "pin".into();
    assert!(files_login_allowed(&req));
    req.password.push_str("password");
    assert!(!files_login_allowed(&req));
    req.identity.clear();
    assert!(files_login_allowed(&req));
    req.policy = Policy::Composite;
    assert!(!files_login_allowed(&req));
    req.password.clear();
    assert!(!files_login_allowed(&req));
    req.identity.push_str("key");
    assert!(files_login_allowed(&req));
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

// Give the preferred address family a head start without letting a stalled
// route consume the SSH handshake deadline. Dropping the losing future closes
// its socket. Only the winning stream proceeds to host key verification.
async fn first_connected<T>(
    preferred: impl std::future::Future<Output = std::io::Result<T>>,
    alternate: impl std::future::Future<Output = std::io::Result<T>>,
) -> std::io::Result<T> {
    tokio::pin!(preferred, alternate);
    tokio::select! {
        biased;
        result = &mut preferred => return match result {
            Ok(stream) => Ok(stream),
            Err(_) => alternate.await,
        },
        _ = tokio::time::sleep(Duration::from_millis(250)) => {}
    }
    tokio::select! {
        result = &mut preferred => match result {
            Ok(stream) => Ok(stream),
            Err(_) => alternate.await,
        },
        result = &mut alternate => match result {
            Ok(stream) => Ok(stream),
            Err(_) => preferred.await,
        },
    }
}

// Only resolve the first hop here. Later names belong to the jump host's network.
async fn connect_first_hop(host: &str, port: u16) -> Result<tokio::net::TcpStream, i32> {
    use std::io::ErrorKind;
    use tokio::net::TcpStream;
    let mut addresses = tokio::net::lookup_host((host, port))
        .await
        .map_err(|_| -16)?
        .peekable();
    let prefer_v6 = addresses.peek().ok_or(-16)?.is_ipv6();
    let (preferred, alternate): (Vec<_>, Vec<_>) =
        addresses.partition(|addr| addr.is_ipv6() == prefer_v6);
    let connect = TcpStream::connect(preferred.as_slice());
    let result = if alternate.is_empty() {
        connect.await
    } else {
        first_connected(connect, TcpStream::connect(alternate.as_slice())).await
    };
    result.map_err(|error| match error.kind() {
        ErrorKind::ConnectionRefused => -17,
        ErrorKind::TimedOut => -1,
        ErrorKind::NetworkUnreachable | ErrorKind::HostUnreachable => -18,
        _ => -19,
    })
}

#[cfg(test)]
#[tokio::test(flavor = "current_thread")]
async fn connect_uses_first_working_family() {
    use std::io::{Error, ErrorKind};
    let refused = || async { Err(Error::from(ErrorKind::ConnectionRefused)) };
    let preferred = async { Ok(1) };
    assert_eq!(
        first_connected(preferred, async { panic!("unnecessary fallback") })
            .await
            .unwrap(),
        1
    );
    assert_eq!(
        first_connected(refused(), async { Ok(2) }).await.unwrap(),
        2
    );
    let stalled = std::future::pending();
    let fallback = first_connected(stalled, async { Ok(3) });
    assert_eq!(
        tokio::time::timeout(Duration::from_secs(2), fallback)
            .await
            .unwrap()
            .unwrap(),
        3
    );
    let slow = async {
        tokio::time::sleep(Duration::from_millis(350)).await;
        Ok(4)
    };
    assert_eq!(first_connected(slow, refused()).await.unwrap(), 4);
}

async fn run(
    route: Vec<Request>,
    options: Options,
    session_name: String,
    size: (u32, u32, u32, u32),
    mut requests: mpsc::Receiver<Auxiliary>,
    mut input: mpsc::Receiver<Action>,
    output: Output,
) -> Result<(), i32> {
    let (cols, rows, pixels_x, pixels_y) = size;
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
        // Files opens only the SFTP subsystem, never a shell or a PTY.
        if options.transport == 4 {
            output
                .send((5, method.into_bytes()))
                .await
                .map_err(|_| -7)?;
            return Ok((ssh, None, tunnels, None));
        }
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
                Some(channel),
                tunnels,
                Some(Zeroizing::new(value.to_string())),
            ));
        }
        channel
            .request_pty(true, "xterm-256color", cols, rows, pixels_x, pixels_y, &[(russh::Pty::IUTF8, 1)])
            .await
            .map_err(|_| -6)?;
        for shell in [false, true] {
            if shell {
                // Servers may ignore environment requests. Only wait for the shell or exec reply.
                channel
                    .set_env(false, "COLORTERM", "truecolor")
                    .await
                    .map_err(|_| -6)?;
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
        Ok((ssh, Some(channel), tunnels, None))
    };
    let (ssh, channel, _tunnels, bootstrap) = tokio::select! {
        biased;
        _ = output.closed() => return Err(-7),
        result = tokio::time::timeout(Duration::from_secs(25 * count as u64), establish) => {
            result.map_err(|_| -1)??
        }
    };
    let Some(channel) = channel else {
        while let Some(Auxiliary::File(request)) = next_live(&mut requests).await {
            if !matches!(request.operation, 1 | 3) {
                return Err(-6);
            }
            sftp::run(&ssh, request).await;
        }
        return Ok(());
    };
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
    let ssh = Arc::new(ssh);
    let (mut reader, writer) = channel.split();
    let send = async {
        while let Some(action) = next_live(&mut input).await {
            match action {
                Action::Input(data) => writer.data_bytes(data).await.map_err(|_| -7)?,
                Action::Resize(w, h, x, y) => writer.window_change(w, h, x, y).await.map_err(|_| -7)?,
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
    let auxiliary = async {
        let mut forwards = tokio::task::JoinSet::new();
        while let Some(request) = next_live(&mut requests).await {
            let line = match request {
                Auxiliary::File(request) => {
                    sftp::run(&ssh, request).await;
                    continue;
                }
                Auxiliary::Install(line) => line,
                Auxiliary::Forward(request) => {
                    while forwards.try_join_next().is_some() {}
                    if forwards.len() < 4 {
                        forwards.spawn(forwarding::listen(ssh.clone(), request));
                    }
                    continue;
                }
                Auxiliary::Command(text, reply) => {
                    command::run(&ssh, text, reply).await;
                    continue;
                }
            };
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
    tokio::select! {r=send=>r,r=receive=>r,r=auxiliary=>r}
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
    unsafe { moth_open_route_pixels(endpoints, count, options, session, cols, rows, 0, 0) }
}

/// # Safety
/// Same borrowed route and string requirements as moth_open_route.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn moth_open_route_pixels(
    endpoints: *const Endpoint,
    count: usize,
    options: Options,
    session: *const c_char,
    cols: u32,
    rows: u32,
    pixels_x: u32,
    pixels_y: u32,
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
        if options.transport > 4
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
            if options.transport == 4 && !files_login_allowed(&req) {
                return None;
            }
            route.push(req);
        }
        let (tx, input) = mpsc::channel(64);
        let (request_tx, requests) = mpsc::channel(1);
        let auxiliary = matches!(options.transport, 0 | 4).then_some(request_tx);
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
                        let roaming = matches!(options.transport, 2 | 3);
                        let session = run(route, options, name, (cols,rows,pixels_x,pixels_y), requests, input, output.clone());
                        tokio::pin!(session);
                        tokio::select! {
                            biased;
                            _ = cancel => {
                                // Only roaming transports need time for a shutdown packet.
                                if roaming {
                                    let _ = tokio::time::timeout(Duration::from_millis(400), session).await;
                                }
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
            auxiliary,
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
/// Serial use of a live handle.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn moth_resize(
    handle: &Live, cols: u32, rows: u32, pixels_x: u32, pixels_y: u32,
) -> bool {
    cols > 0 && rows > 0 && handle.tx.try_send(Action::Resize(cols, rows, pixels_x, pixels_y)).is_ok()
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
        Action::Resize(cols, rows, 0, 0)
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
fn close_discards_buffered_actions_and_installations() {
    tokio::runtime::Builder::new_current_thread()
        .build()
        .unwrap()
        .block_on(async {
            let (tx, mut input) = mpsc::channel(64);
            let (auxiliary, mut requests) = mpsc::channel(1);
            let (_output, rx) = mpsc::channel(1);
            let (_stop, cancel) = oneshot::channel();
            let live = Box::new(Live {
                tx,
                auxiliary: Some(auxiliary),
                rx,
                _stop,
            });
            live.tx.try_send(Action::Resume).unwrap();
            assert!(matches!(next_live(&mut input).await, Some(Action::Resume)));
            for _ in 0..64 {
                live.tx.try_send(Action::Input(vec![1])).unwrap();
            }
            live.auxiliary
                .as_ref()
                .unwrap()
                .try_send(Auxiliary::Install("fixture".into()))
                .unwrap();
            unsafe { moth_close(Box::into_raw(live)) };
            assert!(cancel.await.is_err());
            assert!(next_live(&mut input).await.is_none());
            assert!(next_live(&mut requests).await.is_none());
        });
}

#[cfg(test)]
#[test]
fn close_releases_stalled_greeting_and_full_output_queue() {
    use std::io::{BufRead, BufReader, Read};
    use std::net::TcpListener;
    use std::time::Instant;

    let server = TcpListener::bind(("127.0.0.1", 0)).unwrap();
    server.set_nonblocking(true).unwrap();
    let endpoint = Endpoint {
        host: c"127.0.0.1".as_ptr(),
        user: c"fixture".as_ptr(),
        pin: c"".as_ptr(),
        password: c"".as_ptr(),
        identity: c"".as_ptr(),
        port: server.local_addr().unwrap().port(),
        policy: 0,
    };
    for transport in [0, 1].into_iter().cycle().take(16) {
        let options = Options {
            keepalive: 0,
            et_port: 0,
            transport,
            tmux_mode: 0,
        };
        let ptr = unsafe { moth_open_route(&endpoint, 1, options, c"".as_ptr(), 80, 24) };
        assert!(!ptr.is_null());
        let live = unsafe { Box::from_raw(ptr) };
        let deadline = Instant::now() + Duration::from_secs(5);
        let socket = loop {
            match server.accept() {
                Ok((socket, _)) => break socket,
                Err(e)
                    if e.kind() == std::io::ErrorKind::WouldBlock && Instant::now() < deadline =>
                {
                    std::thread::sleep(Duration::from_millis(2));
                }
                Err(e) => panic!("waiting for local connection: {e}"),
            }
        };
        socket.set_nonblocking(false).unwrap();
        socket
            .set_read_timeout(Some(Duration::from_secs(3)))
            .unwrap();
        let mut stream = BufReader::new(socket);
        if transport == 0 {
            let mut greeting = String::new();
            stream.read_line(&mut greeting).unwrap();
            assert!(greeting.starts_with("SSH-2.0-"));
            live.tx.try_send(Action::Resume).unwrap();
            live.tx.try_send(Action::Resize(90, 30, 0, 0)).unwrap();
        } else {
            // Stop polling the display until the worker stalls on output.
            use std::io::Write;
            let socket = stream.get_mut();
            socket
                .set_write_timeout(Some(Duration::from_secs(3)))
                .unwrap();
            socket.write_all(&vec![b'a'; 17 * 16384]).unwrap();
            while live.rx.len() < live.rx.max_capacity() {
                assert!(
                    Instant::now() < deadline,
                    "worker did not fill output queue"
                );
                std::thread::sleep(Duration::from_millis(2));
            }
        }
        unsafe { moth_close(Box::into_raw(live)) };
        match stream.read(&mut [0; 1]) {
            Ok(0) => (),
            Err(e) if transport == 1 && e.kind() == std::io::ErrorKind::ConnectionReset => (),
            other => panic!("local socket remained open or sent unexpected data: {other:?}"),
        }
    }
}

#[cfg(test)]
#[test]
fn input_pressure_and_disconnect_are_distinct() {
    let (tx, input) = mpsc::channel(1);
    let (output, rx) = mpsc::channel(1);
    let (_stop, _cancel) = oneshot::channel();
    let mut live = Live {
        tx,
        auxiliary: None,
        rx,
        _stop,
    };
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
    assert_eq!(
        unsafe { moth_poll(&mut live, bytes.as_mut_ptr(), &mut len) },
        -7
    );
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
    let Some(tx) = &handle.auxiliary else {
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
    tx.try_send(Auxiliary::Install(canonical)).is_ok()
}

#[cfg(all(test, any(feature = "mosh", feature = "upstream-mosh")))]
#[test]
#[ignore = "requires local mosh-server"]
fn mosh_mouse_round_trip() {
    let server = std::process::Command::new("mosh-server")
        .env("LANG", "en_US.UTF-8")
        .env("MOSH_SERVER_NETWORK_TMOUT", "15")
        .args([
            "new",
            "-i",
            "127.0.0.1",
            "-c",
            "256",
            "--",
            "/bin/sh",
            "-c",
            r#"stty raw -echo
printf '\033[?1000h\033[?1006hready'
got=$(dd bs=1 count=18 2>/dev/null)
test "$got" = "$(printf '\033[<0;5;3M\033[<0;5;3m')" || exit 1
printf '\033[?1000l\033[?1006lclicked'
sleep 1"#,
        ])
        .output()
        .unwrap();
    assert!(server.status.success());
    let response = Zeroizing::new(String::from_utf8(server.stdout).unwrap());
    let token = response
        .lines()
        .find_map(|s| s.strip_prefix("MOSH CONNECT "))
        .unwrap();
    let rt = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();
    rt.block_on(async {
        let (tx, input) = mpsc::channel(8);
        let (output, mut rx) = mpsc::channel(32);
        let session = mobile::run("127.0.0.1", token, 80, 24, input, output);
        let drive = async {
            let mut seen = String::new();
            let mut sent = false;
            while let Some((event, chunk)) = rx.recv().await {
                if event != 1 {
                    continue;
                }
                seen.push_str(&String::from_utf8_lossy(&chunk));
                if !sent
                    && seen.contains("ready")
                    && seen.contains("\x1b[?1000h")
                    && seen.contains("\x1b[?1006h")
                {
                    sent = true;
                    seen.clear();
                    tx.send(Action::Input(b"\x1b[<0;5;3M\x1b[<0;5;3m".to_vec()))
                        .await
                        .unwrap();
                }
            }
            assert!(sent, "missing tracking or SGR encoding");
            assert!(
                seen.contains("clicked"),
                "server did not receive press and release"
            );
            assert!(seen.contains("\x1b[?1000l") && seen.contains("\x1b[?1006l"));
        };
        let (result, ()) = tokio::time::timeout(Duration::from_secs(10), async {
            tokio::join!(session, drive)
        })
        .await
        .unwrap();
        result.unwrap();
    });
}
