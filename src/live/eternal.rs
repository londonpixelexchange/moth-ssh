//! Eternal Terminal protocol 6 with the challenge handshake from ET 7.1.1.
//! No legacy fallback, forwarding, or unauthenticated reset.
use super::*;
use blake2::{
    Blake2bMac,
    digest::{Mac, consts::U32},
};
use crypto_secretbox::{
    Nonce, XSalsa20Poly1305,
    aead::{Aead, KeyInit},
};
use prost::Message;
use std::collections::VecDeque;
use tokio::{
    io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt},
    net::TcpStream,
    time::{Instant, timeout},
};

#[derive(Message)]
struct Connect {
    #[prost(string, tag = "1")]
    id: String,
    #[prost(int32, tag = "2")]
    version: i32,
    #[prost(bool, tag = "4")]
    challenge: bool,
}
#[derive(Message)]
struct Response {
    #[prost(int32, tag = "1")]
    status: i32,
    #[prost(bytes, tag = "3")]
    challenge: Vec<u8>,
    #[prost(bool, tag = "4")]
    reset: bool,
    #[prost(bytes, tag = "5")]
    proof: Vec<u8>,
    #[prost(bytes, tag = "6")]
    salt: Vec<u8>,
}
#[derive(Message)]
struct Payload {
    #[prost(bytes, tag = "1")]
    data: Vec<u8>,
}
#[derive(Message)]
struct Window {
    #[prost(int32, tag = "2")]
    rows: i32,
    #[prost(int32, tag = "3")]
    cols: i32,
}
#[derive(Message)]
struct Sequence {
    #[prost(int32, optional, tag = "1")]
    count: Option<i32>,
    #[prost(bool, tag = "2")]
    reset: bool,
}
#[derive(Message)]
struct History {
    #[prost(bytes, repeated, tag = "1")]
    frames: Vec<Vec<u8>>,
}

pub(super) fn bootstrap() -> Result<Vec<u8>, i32> {
    // The XXX prefix requests fresh server-generated credentials.
    let mut bytes = [0; 48];
    getrandom::fill(&mut bytes).map_err(|_| -10)?;
    for b in &mut bytes {
        *b = b"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"[*b as usize % 62]
    }
    let mut line = b"XXX".to_vec();
    line.extend(&bytes[3..16]);
    line.push(b'/');
    line.extend(&bytes[16..]);
    line.extend(b"_xterm-256color\n");
    Ok(line)
}

async fn write_proto(io: &mut TcpStream, m: impl Message) -> Result<(), i32> {
    let bytes = m.encode_to_vec();
    io.write_u64_le(bytes.len() as u64).await.map_err(|_| -7)?;
    io.write_all(&bytes).await.map_err(|_| -7)
}
async fn read_proto<T: Message + Default>(io: &mut TcpStream, max: u64) -> Result<T, i32> {
    let n = io.read_u64_le().await.map_err(|_| -7)?;
    if n > max {
        return Err(-13);
    }
    let mut data = vec![0; n as usize];
    io.read_exact(&mut data).await.map_err(|_| -7)?;
    T::decode(&data[..]).map_err(|_| -13)
}

async fn handshake(io: &mut TcpStream, id: &str, key: &[u8], returning: bool) -> Result<(), i32> {
    write_proto(
        io,
        Connect {
            id: id.into(),
            version: 6,
            challenge: true,
        },
    )
    .await?;
    let reply: Response = read_proto(io, 4096).await?;
    let challenge = reply.challenge;
    if challenge.len() != 32 {
        return Err(if reply.status == 5 { -7 } else { -13 });
    }
    let mac = || <Blake2bMac<U32> as Mac>::new_from_slice(key).map_err(|_| -13);
    let mut proof = mac()?;
    proof.update(
        format!(
            "EternalTerminal connect auth v2\0{}\0{}\0{id}\0{}\0",
            6,
            id.len(),
            challenge.len()
        )
        .as_bytes(),
    );
    proof.update(&challenge);
    proof.update(b"\x000");
    write_proto(
        io,
        Payload {
            data: proof.finalize().into_bytes().to_vec(),
        },
    )
    .await?;
    let result: Response = read_proto(io, 4096).await?;
    if result.status == 5 {
        return Err(-7);
    }
    if result.status != if returning { 2 } else { 1 } || result.reset || !result.salt.is_empty() {
        return Err(-13);
    }
    let mut server = mac()?;
    server.update(
        format!(
            "EternalTerminal reset decision v3\0{}\0{id}\0{}\0",
            6,
            challenge.len()
        )
        .as_bytes(),
    );
    server.update(&challenge);
    server.update(format!("\0{}\0{}\0{}\0", result.status, 0, 0).as_bytes());
    server.verify_slice(&result.proof).map_err(|_| -13)
}

struct Session {
    cipher: XSalsa20Poly1305,
    sent: i32,
    received: i32,
    bytes: usize,
    history: VecDeque<Vec<u8>>,
}
fn nonce(number: i32, direction: u8) -> Nonce {
    let mut n = Nonce::default();
    n[..4].copy_from_slice(&number.to_le_bytes());
    n[23] = direction;
    n
}
async fn read_packet(io: &mut (impl AsyncRead + Unpin)) -> Result<Vec<u8>, i32> {
    let n = io.read_u32().await.map_err(|_| -7)?;
    if !(18..=4_194_304).contains(&n) {
        return Err(-13);
    }
    let mut data = vec![0; n as usize];
    io.read_exact(&mut data).await.map_err(|_| -7)?;
    Ok(data)
}
impl Session {
    async fn send(
        &mut self,
        io: &mut (impl AsyncWrite + Unpin),
        kind: u8,
        body: Vec<u8>,
    ) -> Result<(), i32> {
        self.sent = self.sent.checked_add(1).ok_or(-13)?;
        let mut packet = vec![1, kind];
        packet.extend(
            self.cipher
                .encrypt(&nonce(self.sent, 0), body.as_slice())
                .map_err(|_| -13)?,
        );
        self.bytes += packet.len();
        self.history.push_back(packet);
        while self.bytes > 4_194_304 || self.history.len() > 32768 {
            self.bytes -= self.history.pop_front().ok_or(-13)?.len()
        }
        let frame = self.history.back().ok_or(-13)?;
        io.write_u32(frame.len() as u32).await.map_err(|_| -7)?;
        io.write_all(frame).await.map_err(|_| -7)
    }
    fn decode(&mut self, packet: &[u8]) -> Result<(u8, Vec<u8>), i32> {
        if packet.len() < 18 || packet[0] != 1 {
            return Err(-13);
        }
        let next = self.received.checked_add(1).ok_or(-13)?;
        let clear = self
            .cipher
            .decrypt(&nonce(next, 1), &packet[2..])
            .map_err(|_| -13)?;
        self.received = next;
        Ok((packet[1], clear))
    }
    async fn receive(&mut self, frame: &[u8], output: &Output) -> Result<(), i32> {
        let (kind, data) = self.decode(frame)?;
        match kind {
            0 | 254 => Ok(()),
            1 => display(output, &Payload::decode(&data[..]).map_err(|_| -13)?.data).await,
            11 | 12 => Err(-8),
            _ => Err(-13),
        }
    }
    async fn recover(&mut self, io: &mut TcpStream, output: &Output) -> Result<(), i32> {
        write_proto(
            io,
            Sequence {
                count: Some(self.received),
                reset: false,
            },
        )
        .await?;
        let peer: Sequence = read_proto(io, 4096).await?;
        let count = peer.count.ok_or(-13)?;
        if peer.reset
            || count < 0
            || count > self.sent
            || (self.sent - count) as usize > self.history.len()
        {
            return Err(-13);
        }
        let pending = self
            .history
            .iter()
            .skip(self.history.len() - (self.sent - count) as usize)
            .cloned()
            .collect();
        let missed: History = read_proto(io, 8_388_608).await?;
        write_proto(io, History { frames: pending }).await?;
        for packet in missed.frames {
            self.receive(&packet, output).await?
        }
        Ok(())
    }

    async fn drive(
        &mut self,
        io: &mut TcpStream,
        input: &mut mpsc::Receiver<Action>,
        output: &Output,
    ) -> Result<(), i32> {
        let (mut rx, mut tx) = io.split();
        let mut timer = tokio::time::interval(Duration::from_secs(8));
        timer.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
        let mut heard = Instant::now();
        loop {
            let packet = read_packet(&mut rx);
            tokio::pin!(packet);
            loop {
                let (kind, data) = tokio::select! {
                    frame=&mut packet=>{self.receive(&frame?,output).await?;heard=Instant::now();break;}
                    _=timer.tick()=>{
                        if heard.elapsed()>Duration::from_secs(24){return Err(-7)}
                        (0,vec![])
                    }
                    action=next_live(input)=>match action{
                        None=>return self.send(&mut tx,11,Vec::new()).await,
                        Some(Action::Resume)=>(0,vec![]),
                        Some(Action::Input(data))=>(1,Payload{data}.encode_to_vec()),
                        Some(Action::Resize(w,h,..))=>(2,Window{rows:h as i32,cols:w as i32}.encode_to_vec()),
                        Some(Action::Rekey)=>continue,
                    }
                };
                timeout(Duration::from_secs(8), self.send(&mut tx, kind, data))
                    .await
                    .map_err(|_| -7)??;
            }
        }
    }
}
pub(super) async fn run(
    host: &str,
    port: u16,
    token: &str,
    mut input: mpsc::Receiver<Action>,
    output: Output,
) -> Result<(), i32> {
    let (id, key) = token.split_once('/').ok_or(-10)?;
    if id.len() != 16
        || key.len() != 32
        || !id
            .bytes()
            .chain(key.bytes())
            .all(|b| b.is_ascii_alphanumeric())
    {
        return Err(-10);
    }
    let mut state = Session {
        cipher: XSalsa20Poly1305::new_from_slice(key.as_bytes()).map_err(|_| -13)?,
        sent: 0,
        received: 0,
        bytes: 0,
        history: VecDeque::new(),
    };
    let mut returning = false;
    let mut attempts = 0;
    loop {
        if input.is_closed() {
            return Ok(());
        }
        let setup = async {
            let mut socket = TcpStream::connect((host, port)).await.map_err(|_| -7)?;
            socket.set_nodelay(true).map_err(|_| -7)?;
            handshake(&mut socket, id, key.as_bytes(), returning).await?;
            if returning {
                state.recover(&mut socket, &output).await?;
            } else {
                state.send(&mut socket, 253, vec![48, 1]).await?;
                let (kind, body) = state.decode(&read_packet(&mut socket).await?)?;
                if kind != 252 || !Payload::decode(&body[..]).map_err(|_| -13)?.data.is_empty() {
                    return Err(-13);
                }
            }
            Ok(socket)
        };
        let result = timeout(Duration::from_secs(15), setup)
            .await
            .unwrap_or(Err(-7));
        match result {
            Ok(mut socket) => {
                attempts = 0;
                output
                    .send((if returning { 8 } else { 5 }, b"Eternal Terminal".to_vec()))
                    .await
                    .map_err(|_| -7)?;
                returning = true;
                match state.drive(&mut socket, &mut input, &output).await {
                    Err(-7) => {
                        output.send((7, vec![])).await.map_err(|_| -7)?;
                    }
                    other => return other,
                }
            }
            Err(-7) if returning && attempts < 20 => {}
            Err(-7) => return Err(-14),
            Err(code) => return Err(code),
        }
        attempts += 1;
        tokio::time::sleep(Duration::from_secs(attempts.min(5))).await;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    async fn connection() -> (TcpStream, TcpStream) {
        let listener = tokio::net::TcpListener::bind(("127.0.0.1", 0))
            .await
            .unwrap();
        let (client, peer) = tokio::join!(
            TcpStream::connect(listener.local_addr().unwrap()),
            listener.accept()
        );
        (client.unwrap(), peer.unwrap().0)
    }

    async fn pending() -> Session {
        let mut state = Session {
            cipher: XSalsa20Poly1305::new_from_slice(&[7; 32]).unwrap(),
            sent: 0,
            received: 0,
            bytes: 0,
            history: VecDeque::new(),
        };
        for byte in b"abc" {
            state
                .send(
                    &mut tokio::io::sink(),
                    1,
                    Payload { data: vec![*byte] }.encode_to_vec(),
                )
                .await
                .unwrap();
        }
        state
    }

    #[tokio::test]
    async fn reconnect_replays_only_unacknowledged_frames() {
        let mut state = pending().await;
        let (output, mut events) = mpsc::channel(4);
        let mut frame = vec![1, 1];
        let payload = Payload {
            data: b"complete".to_vec(),
        }
        .encode_to_vec();
        frame.extend(
            state
                .cipher
                .encrypt(&nonce(1, 1), payload.as_slice())
                .unwrap(),
        );
        for (received, ack, frames) in [(0, 1, vec![frame]), (1, 3, vec![])] {
            let (mut client, mut peer) = connection().await;
            let server = async {
                let cursor: Sequence = read_proto(&mut peer, 4096).await.unwrap();
                assert_eq!(cursor.count, Some(received));
                assert!(!cursor.reset);
                write_proto(
                    &mut peer,
                    Sequence {
                        count: Some(ack),
                        reset: false,
                    },
                )
                .await
                .unwrap();
                write_proto(&mut peer, History { frames }).await.unwrap();
                read_proto::<History>(&mut peer, 4096).await.unwrap()
            };
            let (result, replay) = timeout(Duration::from_secs(5), async {
                tokio::join!(state.recover(&mut client, &output), server)
            })
            .await
            .unwrap();
            assert_eq!(result, Ok(()));
            assert_eq!(
                replay.frames,
                state
                    .history
                    .iter()
                    .skip(ack as usize)
                    .cloned()
                    .collect::<Vec<_>>()
            );
            assert_eq!((state.sent, state.received), (3, 1));
        }
        assert_eq!(events.try_recv().unwrap(), (1, b"complete".to_vec()));
        assert!(events.try_recv().is_err());
    }

    #[tokio::test]
    async fn unavailable_history_never_replays_input() {
        let mut state = pending().await;
        state.bytes -= state.history.pop_front().unwrap().len();
        let (output, mut events) = mpsc::channel(4);
        for (count, reset) in [
            (None, false),
            (Some(-1), false),
            (Some(0), false),
            (Some(4), false),
            (Some(1), true),
        ] {
            let (mut client, mut peer) = connection().await;
            write_proto(&mut peer, Sequence { count, reset })
                .await
                .unwrap();
            peer.shutdown().await.unwrap();
            assert_eq!(
                timeout(Duration::from_secs(5), state.recover(&mut client, &output))
                    .await
                    .unwrap(),
                Err(-13)
            );
            drop(client);
            let cursor: Sequence = read_proto(&mut peer, 4096).await.unwrap();
            assert_eq!(cursor.count, Some(0));
            assert_eq!(
                peer.read_u8().await.unwrap_err().kind(),
                std::io::ErrorKind::UnexpectedEof
            );
        }
        assert!(events.try_recv().is_err());
        assert_eq!((state.sent, state.received), (3, 0));
    }
}
