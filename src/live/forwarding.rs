//! Local forwarding is opt-in, loopback only and scoped to one authenticated
//! connection. The owner dropping its handle cancels all channels in the group.
use super::*;
use std::net::Ipv4Addr;
use std::sync::atomic::{AtomicU16, Ordering};
use std::{
    pin::Pin,
    sync::atomic::AtomicU64,
    task::{Context, Poll},
};
use tokio::io::{AsyncRead, AsyncWrite, ReadBuf};
use tokio::net::TcpListener;
use tokio::task::JoinSet;

#[derive(Default)]
struct Traffic {
    sent: AtomicU64,
    received: AtomicU64,
    active: AtomicU16,
}
struct Metered {
    socket: tokio::net::TcpStream,
    traffic: Arc<Traffic>,
}
impl Drop for Metered {
    fn drop(&mut self) {
        self.traffic.active.fetch_sub(1, Ordering::Relaxed);
    }
}
impl AsyncRead for Metered {
    fn poll_read(
        mut self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &mut ReadBuf<'_>,
    ) -> Poll<std::io::Result<()>> {
        let before = buf.filled().len();
        let result = Pin::new(&mut self.socket).poll_read(cx, buf);
        self.traffic
            .sent
            .fetch_add((buf.filled().len() - before) as u64, Ordering::Relaxed);
        result
    }
}
impl AsyncWrite for Metered {
    fn poll_write(
        mut self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &[u8],
    ) -> Poll<std::io::Result<usize>> {
        let result = Pin::new(&mut self.socket).poll_write(cx, buf);
        if let Poll::Ready(Ok(n)) = result {
            self.traffic.received.fetch_add(n as u64, Ordering::Relaxed);
        }
        result
    }
    fn poll_flush(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<std::io::Result<()>> {
        Pin::new(&mut self.socket).poll_flush(cx)
    }
    fn poll_shutdown(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<std::io::Result<()>> {
        Pin::new(&mut self.socket).poll_shutdown(cx)
    }
}

pub(super) struct Request {
    port: u16,
    requested: u16,
    local: Arc<AtomicU16>,
    traffic: Arc<Traffic>,
    stop: oneshot::Receiver<()>,
}
pub struct Forward {
    local: Arc<AtomicU16>,
    traffic: Arc<Traffic>,
    stop: oneshot::Sender<()>,
}

fn pair(port: u16, requested: u16) -> (Request, Forward) {
    let traffic = Arc::new(Traffic::default());
    let local = Arc::new(AtomicU16::new(0));
    let (tx, rx) = oneshot::channel();
    (
        Request {
            port,
            requested,
            traffic: traffic.clone(),
            local: local.clone(),
            stop: rx,
        },
        Forward {
            local,
            traffic,
            stop: tx,
        },
    )
}

pub(super) async fn listen<H: client::Handler + Send + Sync + 'static>(
    ssh: Arc<client::Handle<H>>,
    mut request: Request,
) {
    let Ok(listener) = TcpListener::bind((Ipv4Addr::LOCALHOST, request.requested)).await else {
        return;
    };
    let Ok(bound) = listener.local_addr() else {
        return;
    };
    request.local.store(bound.port(), Ordering::Release);
    let port = u32::from(request.port);
    let mut clients = JoinSet::new();
    loop {
        tokio::select! {
            biased;
            _ = &mut request.stop => break,
            result = clients.join_next(), if !clients.is_empty() => {
                if !matches!(result,Some(Ok(true))) { break; }
            }
            incoming = listener.accept() => {
                let Ok((socket,peer)) = incoming else { break };
                if !peer.ip().is_loopback() || clients.len() >= 8 { continue; }
                let ssh = ssh.clone();
                let traffic=request.traffic.clone();
                clients.spawn(async move {
                    let open = ssh.channel_open_direct_tcpip("127.0.0.1",port,"127.0.0.1",u32::from(peer.port()));
                    let Ok(Ok(channel)) = tokio::time::timeout(Duration::from_secs(10),open).await else { return false };
                    traffic.active.fetch_add(1,Ordering::Relaxed);
                    let mut socket=Metered{socket,traffic};
                    let mut remote = channel.into_stream();
                    let _ = tokio::io::copy_bidirectional(&mut socket,&mut remote).await;
                    true
                });
            }
        }
    }
}

/// # Safety
/// Borrow a live SSH session for the call. Free the returned handle once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn moth_forward_start(handle: &Live, port: u16) -> *mut Forward {
    unsafe { moth_forward_bind(handle, port, 0) }
}

/// # Safety
/// Borrow a live session. Zero requests an automatically assigned port.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn moth_forward_bind(
    handle: &Live,
    port: u16,
    requested: u16,
) -> *mut Forward {
    let Some(tx) = &handle.auxiliary else {
        return std::ptr::null_mut();
    };
    if port == 0 || (1..1024).contains(&requested) {
        return std::ptr::null_mut();
    }
    let (request, forward) = pair(port, requested);
    if tx.try_send(Auxiliary::Forward(request)).is_err() {
        return std::ptr::null_mut();
    }
    Box::into_raw(Box::new(forward))
}

/// # Safety
/// Borrow a live forwarding handle and two distinct output counters.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn moth_forward_stats(
    handle: &Forward,
    sent: &mut u64,
    received: &mut u64,
) -> u16 {
    *sent = handle.traffic.sent.load(Ordering::Relaxed);
    *received = handle.traffic.received.load(Ordering::Relaxed);
    handle.traffic.active.load(Ordering::Relaxed)
}

/// # Safety
/// Borrow an owned forwarding handle. Zero means starting, negative means stopped.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn moth_forward_port(handle: &Forward) -> i32 {
    if handle.stop.is_closed() {
        -1
    } else {
        i32::from(handle.local.load(Ordering::Acquire))
    }
}

/// # Safety
/// Release an owned forwarding handle at most once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn moth_forward_stop(handle: *mut Forward) {
    if !handle.is_null() {
        drop(unsafe { Box::from_raw(handle) });
    }
}

#[cfg(test)]
#[tokio::test]
async fn loopback_forward_and_cancel() {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpStream;
    let (ssh, _shell, _) = crate::demo::connect().await.unwrap();
    let (request, handle) = pair(8080, 0);
    let job = tokio::spawn(listen(Arc::new(ssh), request));
    tokio::time::timeout(Duration::from_secs(5), async {
        let port = loop {
            let value = unsafe { moth_forward_port(&handle) };
            assert!(value >= 0);
            if value > 0 {
                break value as u16;
            }
            tokio::task::yield_now().await;
        };
        let endpoint = (Ipv4Addr::LOCALHOST, port);
        let mut socket = TcpStream::connect(endpoint).await.unwrap();
        socket.write_all(b"whoami\0").await.unwrap();
        let mut result = [0; 5];
        socket.read_exact(&mut result).await.unwrap();
        assert_eq!(&result, b"demo\0");
        let (mut sent, mut received) = (0, 0);
        assert_eq!(
            unsafe { moth_forward_stats(&handle, &mut sent, &mut received) },
            1
        );
        assert_eq!((sent, received), (7, 5));
        let mut peers = Vec::new();
        for _ in 1..8 {
            let mut peer = TcpStream::connect(endpoint).await.unwrap();
            peer.write_all(b"whoami\0").await.unwrap();
            peer.read_exact(&mut result).await.unwrap();
            assert_eq!(&result, b"demo\0");
            peers.push(peer);
        }
        let mut excess = TcpStream::connect(endpoint).await.unwrap();
        assert_eq!(excess.read(&mut result).await.unwrap(), 0);
        socket.write_all(b"whoami\0").await.unwrap();
        socket.read_exact(&mut result).await.unwrap();
        assert_eq!(&result, b"demo\0");
        assert_eq!(
            unsafe { moth_forward_stats(&handle, &mut sent, &mut received) },
            8
        );
        assert_eq!((sent, received), (63, 45));
        unsafe { moth_forward_stop(Box::into_raw(Box::new(handle))) };
        job.await.unwrap();
        assert_eq!(socket.read(&mut result).await.unwrap(), 0);
        for mut peer in peers {
            assert_eq!(peer.read(&mut result).await.unwrap(), 0);
        }
        assert!(TcpStream::connect(endpoint).await.is_err());
    })
    .await
    .unwrap();
}

#[cfg(test)]
#[tokio::test]
async fn fixed_loopback_port_conflict() {
    let (ssh, _shell, _) = crate::demo::connect().await.unwrap();
    let ssh = Arc::new(ssh);
    let reserved = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).await.unwrap();
    let port = reserved.local_addr().unwrap().port();
    let (request, failed) = pair(8080, port);
    tokio::time::timeout(Duration::from_secs(2), listen(ssh.clone(), request))
        .await
        .unwrap();
    assert_eq!(unsafe { moth_forward_port(&failed) }, -1);
    drop(reserved);
    let (request, handle) = pair(8080, port);
    let task = tokio::spawn(listen(ssh, request));
    tokio::time::timeout(Duration::from_secs(2), async {
        while unsafe { moth_forward_port(&handle) } == 0 {
            tokio::task::yield_now().await;
        }
        assert_eq!(unsafe { moth_forward_port(&handle) }, i32::from(port));
        drop(handle);
        task.await.unwrap();
    })
    .await
    .unwrap();
}
