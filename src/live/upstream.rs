use super::*;
use std::ffi::{CString, c_char, c_void};
use std::time::Instant;

unsafe extern "C" {
    fn moth_mosh_new(
        host: *const c_char,
        port: *const c_char,
        key: *const c_char,
        w: i32,
        h: i32,
    ) -> *mut c_void;
    fn moth_mosh_free(client: *mut c_void);
    fn moth_mosh_pump(
        client: *mut c_void,
        data: *const u8,
        count: usize,
        w: i32,
        h: i32,
        repaint: bool,
        close: bool,
        bytes: *mut *const u8,
        length: *mut usize,
        delay: *mut i32,
    ) -> i32;
}

struct Client(*mut c_void);
impl Drop for Client {
    fn drop(&mut self) {
        // The session stays on the same worker thread for its entire lifetime.
        unsafe { moth_mosh_free(self.0) }
    }
}

fn dimensions(w: u32, h: u32) -> Result<(i32, i32), i32> {
    if w == 0 || h == 0 || w > 4096 || h > 4096 || w * h > 1_048_576 {
        return Err(-10);
    }
    Ok((w as i32, h as i32))
}

pub(super) async fn run(
    host: &str,
    token: &str,
    cols: u32,
    rows: u32,
    mut input: mpsc::Receiver<Action>,
    output: Output,
) -> Result<(), i32> {
    let (port, key) = token.split_once(' ').ok_or(-10)?;
    if key.len() != 22 || key.contains('\0') {
        return Err(-10);
    }
    let port = port.parse::<u16>().ok().filter(|p| *p != 0).ok_or(-10)?;
    let ip = CString::new(host).map_err(|_| -20)?;
    let port = CString::new(port.to_string()).map_err(|_| -10)?;
    let (w, h) = dimensions(cols, rows)?;
    let raw = {
        let mut secret = Zeroizing::new([0u8; 23]);
        secret[..22].copy_from_slice(key.as_bytes());
        // The constructor consumes the strings synchronously.
        unsafe { moth_mosh_new(ip.as_ptr(), port.as_ptr(), secret.as_ptr().cast(), w, h) }
    };
    if raw.is_null() {
        return Err(-20);
    }
    let client = Client(raw);
    let result = tokio::select! {
        biased;
        _ = output.closed() => Err(-7),
        result = connected(&client, &mut input, &output) => result,
    };
    if result == Err(-7) || result == Err(-12) {
        // The outer worker grants 400 ms on cancellation. Leave headroom for teardown.
        let _ = tokio::time::timeout(Duration::from_millis(350), shutdown(&client)).await;
    }
    result
}

async fn shutdown(client: &Client) -> bool {
    loop {
        let mut bytes = std::ptr::null();
        let mut len = 0;
        let mut delay = 0;
        // No frames or input after closing. Upstream schedules the first close
        // and retransmissions on ticks, even if the UI has already gone away.
        let status = unsafe {
            moth_mosh_pump(
                client.0,
                std::ptr::null(),
                0,
                0,
                0,
                false,
                true,
                &mut bytes,
                &mut len,
                &mut delay,
            )
        };
        if status < 0 || status == 3 {
            return status == 3;
        }
        tokio::time::sleep(Duration::from_millis(delay.clamp(2, 24) as u64)).await;
    }
}

async fn connected(
    client: &Client,
    input: &mut mpsc::Receiver<Action>,
    output: &Output,
) -> Result<(), i32> {
    let start = Instant::now();
    let mut ready = false;
    let mut waiting = false;
    let mut action = None;
    loop {
        // recv() otherwise drains queued actions even after the last sender drops.
        if input.is_closed() {
            return Err(-7);
        }
        let mut data = &[][..];
        let mut size = (0, 0);
        match &action {
            Some(Action::Input(d)) => data = d.as_slice(),
            Some(Action::Resize(w, h, ..)) => size = dimensions(*w, *h)?,
            _ => {}
        }
        let mut bytes = std::ptr::null();
        let mut len = 0;
        let mut delay = 0;
        // Only this loop calls pump. Consume its borrowed frame before the next call.
        let status = unsafe {
            moth_mosh_pump(
                client.0,
                data.as_ptr(),
                data.len(),
                size.0,
                size.1,
                matches!(action, Some(Action::Resume)),
                false,
                &mut bytes,
                &mut len,
                &mut delay,
            )
        };
        if status < 0 {
            return Err(if ready { -21 } else { -20 });
        }
        if !ready && matches!(status, 1 | 2) {
            output.send((5, b"Mosh".to_vec())).await.map_err(|_| -7)?;
            ready = true;
        }
        if !ready && start.elapsed() > Duration::from_secs(20) {
            return Err(-12);
        }
        if ready && status != 3 && waiting != (status == 2) {
            waiting = status == 2;
            output
                .send((if waiting { 7 } else { 8 }, b"Mosh".to_vec()))
                .await
                .map_err(|_| -7)?;
        }
        if len > 0 {
            display(output, unsafe { std::slice::from_raw_parts(bytes, len) }).await?;
        }
        if status == 3 {
            return Ok(());
        }
        action = tokio::select! {
            _=tokio::time::sleep(Duration::from_millis(delay.clamp(2,24) as u64))=>None,
            next=input.recv()=>next
        };
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn local_server(fixture: &str) -> (std::net::SocketAddr, Zeroizing<String>) {
        let output = std::process::Command::new("mosh-server")
            .env("LANG", "en_US.UTF-8")
            .env("MOSH_SERVER_NETWORK_TMOUT", "20")
            .args([
                "new",
                "-i",
                "127.0.0.1",
                "-c",
                "256",
                "--",
                "/bin/sh",
                "-c",
                fixture,
            ])
            .output()
            .unwrap();
        assert!(output.status.success());
        let response = Zeroizing::new(String::from_utf8(output.stdout).unwrap());
        let token = response
            .lines()
            .find_map(|line| line.strip_prefix("MOSH CONNECT "))
            .unwrap();
        let (port, key) = token.split_once(' ').unwrap();
        let remote: std::net::SocketAddr = format!("127.0.0.1:{port}").parse().unwrap();
        (remote, Zeroizing::new(key.to_owned()))
    }

    #[test]
    #[ignore = "requires local mosh-server"]
    fn close_retries_without_a_view() {
        use tokio::{net::UdpSocket, time::timeout};
        let (remote, key) = local_server("printf 'ready>'; sleep 6");
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        rt.block_on(async {
            let relay = UdpSocket::bind("127.0.0.1:0").await.unwrap();
            let token = Zeroizing::new(format!("{} {}", relay.local_addr().unwrap().port(), key.as_str()));
            let (tx, input) = mpsc::channel(8);
            let (output, mut rx) = mpsc::channel(32);
            let session = run("127.0.0.1", &token, 80, 24, input, output);
            let drive = async {
                let mut buf = vec![0; 65536];
                let mut peer = None;
                loop {
                    tokio::select! {
                        packet = relay.recv_from(&mut buf) => {
                            let (n, addr) = packet.unwrap();
                            if addr == remote {
                                relay.send_to(&buf[..n], peer.unwrap()).await.unwrap();
                            } else {
                                peer = Some(addr);
                                relay.send_to(&buf[..n], remote).await.unwrap();
                            }
                        }
                        event = rx.recv() => {
                            let (kind, chunk) = event.unwrap();
                            if kind == 1 && String::from_utf8_lossy(&chunk).contains("ready>") { break; }
                        }
                    }
                }
                tx.try_send(Action::Resize(90, 30, 0, 0)).unwrap();
                drop(tx);
                drop(rx);
                // Lose the first datagram after close. The worker must keep ticking
                // with no UI receiver, and stop even when the route stays down.
                let start = Instant::now();
                let mut packets = 0;
                while packets < 2 {
                    let (_, addr) = relay.recv_from(&mut buf).await.unwrap();
                    if Some(addr) == peer { packets += 1; }
                }
                start
            };
            let (result, start) = timeout(Duration::from_secs(4), async { tokio::join!(session, drive) }).await.unwrap();
            assert_eq!(result, Err(-7));
            assert!(start.elapsed() < Duration::from_millis(600));
        });
    }

    #[test]
    #[ignore = "requires local mosh-server"]
    fn resume_after_route_loss() {
        use tokio::{net::UdpSocket, time::timeout};
        let (remote, key) = local_server(
            "stty -echo; printf 'ready>'; read line; printf 'got-%s' \"$line\"; sleep 1",
        );
        tokio::runtime::Builder::new_current_thread().enable_all().build().unwrap().block_on(async {
            let relay = UdpSocket::bind("127.0.0.1:0").await.unwrap();
            let token = Zeroizing::new(format!("{} {}", relay.local_addr().unwrap().port(), key.as_str()));
            let (tx, input) = mpsc::channel(8);
            let (output, mut rx) = mpsc::channel(32);
            let session = run("127.0.0.1", &token, 80, 24, input, output);
            let drive = async {
                let mut buf = vec![0; 65536];
                let mut peer = None;
                let mut blocked = None;
                let mut resumed = None;
                let mut events = Vec::new();
                let mut text = String::new();
                loop {
                    tokio::select! {
                        packet = relay.recv_from(&mut buf) => {
                            let (n, addr) = packet.unwrap();
                            if addr == remote {
                                if peer != blocked {
                                    relay.send_to(&buf[..n], peer.unwrap()).await.unwrap();
                                }
                            } else if Some(addr) != blocked {
                                peer = Some(addr);
                                relay.send_to(&buf[..n], remote).await.unwrap();
                            }
                        }
                        event = rx.recv() => {
                            let Some((kind, chunk)) = event else { break };
                            if kind == 1 {
                                text.push_str(&String::from_utf8_lossy(&chunk));
                                if blocked.is_none() && text.contains("ready>") {
                                    blocked = Some(peer.unwrap());
                                    tx.send(Action::Input(b"once\r".to_vec())).await.unwrap();
                                }
                            } else {
                                events.push(kind);
                                if kind == 7 {
                                    assert_eq!(peer, blocked);
                                    resumed = Some(Instant::now());
                                    tx.send(Action::Resume).await.unwrap();
                                } else if kind == 8 {
                                    assert_ne!(peer, blocked);
                                    assert!(resumed.unwrap().elapsed() < Duration::from_secs(2));
                                }
                            }
                        }
                    }
                }
                assert_eq!(events, [5, 7, 8]);
                assert!(text.contains("got-once"), "{text:?}");
            };
            let (result, ()) = timeout(Duration::from_secs(15), async { tokio::join!(session, drive) }).await.unwrap();
            result.unwrap();
        });
    }

    #[test]
    #[ignore = "requires local mosh-server"]
    fn adaptive_echo() {
        use std::net::SocketAddr;
        use tokio::{
            net::UdpSocket,
            time::{sleep, timeout},
        };

        // Echo the first character, replace the second, then read a hidden line.
        let fixture = r#"stty -echo -icanon min 1 time 0
printf 'ready>'
one() { dd bs=1 count=1 2>/dev/null; }
test "$(one)" = a || exit 1
printf a
test "$(one)" = Z || exit 2
printf X
one >/dev/null
printf '\r\nhidden>'
read line
test "$line" = Q || exit 3
printf 'done'
sleep 1"#;
        let (remote, key) = local_server(fixture);
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        rt.block_on(async {
            let relay = std::sync::Arc::new(UdpSocket::bind("127.0.0.1:0").await.unwrap());
            let token = Zeroizing::new(format!(
                "{} {}",
                relay.local_addr().unwrap().port(),
                key.as_str()
            ));
            // Hold every reply long enough to distinguish a local frame from a real echo.
            let forward = tokio::spawn(async move {
                let mut buf = [0u8; 65536];
                let mut peer = None;
                loop {
                    let (n, addr) = relay.recv_from(&mut buf).await.unwrap();
                    if addr == remote {
                        let socket = relay.clone();
                        let dest: SocketAddr = peer.unwrap();
                        let packet = buf[..n].to_vec();
                        tokio::spawn(async move {
                            sleep(Duration::from_millis(300)).await;
                            socket.send_to(&packet, dest).await.unwrap();
                        });
                    } else {
                        peer = Some(addr);
                        relay.send_to(&buf[..n], remote).await.unwrap();
                    }
                }
            });
            let (tx, input) = mpsc::channel(8);
            let (output, mut rx) = mpsc::channel(32);
            let session = run("127.0.0.1", &token, 80, 24, input, output);
            let drive = async {
                let mut step = 0;
                let mut sent = Instant::now();
                while let Some((event, chunk)) = rx.recv().await {
                    if event != 1 {
                        continue;
                    }
                    let text = String::from_utf8_lossy(&chunk);
                    let key = match step {
                        0 if text.contains("ready>") => b'a',
                        1 if text.contains('a') => {
                            // Let the server's late echo acknowledgement reach the transport.
                            sleep(Duration::from_millis(800)).await;
                            b'Z'
                        }
                        2 if text.contains('Z') => {
                            assert!(sent.elapsed() < Duration::from_millis(250), "late echo");
                            step = 3;
                            continue;
                        }
                        3 if text.contains('X') => b'\r',
                        4 if text.contains("hidden>") => b'Q',
                        5.. => {
                            assert!(!text.contains('Q'), "hidden input was displayed");
                            if text.contains("done") {
                                step = 6;
                            }
                            continue;
                        }
                        _ => continue,
                    };
                    step += 1;
                    sent = Instant::now();
                    tx.send(Action::Input(vec![key])).await.unwrap();
                    if step == 5 {
                        sleep(Duration::from_millis(450)).await;
                        tx.send(Action::Input(vec![b'\r'])).await.unwrap();
                    }
                }
                assert_eq!(step, 6);
            };
            let (result, ()) = timeout(Duration::from_secs(12), async {
                tokio::join!(session, drive)
            })
            .await
            .unwrap();
            forward.abort();
            result.unwrap();
        });
    }

    #[test]
    fn interrupted_startup() {
        use tokio::{net::UdpSocket, time::timeout};
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        runtime.block_on(async {
            for pass in 0..8 {
                // A silent UDP endpoint holds the client in its startup phase.
                // Wait for a real first packet before dropping either channel.
                let sink = UdpSocket::bind("127.0.0.1:0").await.unwrap();
                let port = sink.local_addr().unwrap().port();
                let token = format!("{port} AAAAAAAAAAAAAAAAAAAAAA");
                let (tx, input) = mpsc::channel(8);
                let (output, mut rx) = mpsc::channel(8);
                let session = run("127.0.0.1", &token, 80, 24, input, output);
                tokio::pin!(session);
                let mut packet = [0; 2048];
                tokio::select! {
                    result = &mut session => panic!("Startup ended early: {result:?}"),
                    received = timeout(Duration::from_secs(3), sink.recv_from(&mut packet)) => {
                        assert!(received.unwrap().unwrap().0 > 0);
                    }
                }
                assert!(rx.is_empty());
                tx.try_send(Action::Resize(100, 32, 0, 0)).unwrap();
                tx.try_send(Action::Resume).unwrap();
                let deadline = Duration::from_secs(2);
                if pass % 2 == 0 {
                    drop(tx);
                    assert_eq!(timeout(deadline, session).await.unwrap(), Err(-7));
                    assert!(rx.recv().await.is_none());
                } else {
                    drop(rx);
                    assert_eq!(timeout(deadline, session).await.unwrap(), Err(-7));
                    assert!(tx.is_closed());
                }
            }
        });
    }

    #[test]
    #[ignore = "waits for the real Mosh startup timeout"]
    fn silent_startup_times_out() {
        let sink = std::net::UdpSocket::bind("127.0.0.1:0").unwrap();
        let port = sink.local_addr().unwrap().port();
        let token = format!("{port} AAAAAAAAAAAAAAAAAAAAAA");
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        runtime.block_on(async {
            let (_tx, input) = mpsc::channel(8);
            let (output, mut rx) = mpsc::channel(8);
            let start = Instant::now();
            let session = run("127.0.0.1", &token, 80, 24, input, output);
            let result = tokio::time::timeout(Duration::from_secs(25), session).await;
            assert_eq!(result.unwrap(), Err(-12));
            assert!(start.elapsed() >= Duration::from_secs(20));
            assert!(rx.recv().await.is_none());
        });
    }

    #[test]
    fn validates_grid() {
        assert_eq!(dimensions(80, 24), Ok((80, 24)));
        for (w, h) in [(0, 24), (80, 0), (u32::MAX, 1), (4096, 4096)] {
            assert!(dimensions(w, h).is_err());
        }
    }

    #[test]
    #[ignore = "requires local mosh-server"]
    fn concurrent_loopback() {
        std::thread::scope(|scope| {
            for (own, other) in [("north", "south"), ("south", "north")] {
                std::thread::Builder::new().stack_size(8*1024*1024).spawn_scoped(scope,move || {
                    let output=std::process::Command::new("mosh-server")
                        .env("LANG","en_US.UTF-8").env("MOSH_SERVER_NETWORK_TMOUT","12")
                        .args(["new","-i","127.0.0.1","-c","256","--","/bin/sh","-c",
                        "printf 'ready\\n'; read line; printf '%s %s ' \"$1\" \"$line\"; stty size; sleep 1","fixture",own])
                        .output().unwrap();
                    assert!(output.status.success());
                    let response=Zeroizing::new(String::from_utf8(output.stdout).unwrap());
                    let token=response.lines().find_map(|line|line.strip_prefix("MOSH CONNECT ")).unwrap();
                    let runtime=tokio::runtime::Builder::new_current_thread().enable_all().build().unwrap();
                    runtime.block_on(async {
                        let (tx,input)=mpsc::channel(8);
                        let (output,mut rx)=mpsc::channel(32);
                        let session=run("127.0.0.1",token,80,24,input,output);
                        let drive=async {
                            let mut text=String::new();
                            let mut sent=false;
                            while let Some((event,chunk))=rx.recv().await {
                                if event==1 {
                                    text.push_str(&String::from_utf8_lossy(&chunk));
                                    assert!(!text.contains(other));
                                    if !sent && text.contains("ready") {
                                        sent=true;
                                        tx.send(Action::Resize(92,30, 0, 0)).await.unwrap();
                                        tx.send(Action::Resume).await.unwrap();
                                        tx.send(Action::Input("café\r".as_bytes().to_vec())).await.unwrap();
                                    }
                                }
                            }
                            assert!(text.contains(&format!("{own} café 30 92")), "{text:?}");
                        };
                        let (result,())=tokio::time::timeout(Duration::from_secs(10),async{tokio::join!(session,drive)}).await.unwrap();
                        result.unwrap();
                    });
                }).unwrap();
            }
        });
    }
}
