//! Streaming Telnet negotiation. No credentials are supplied by the SSH layer.
use super::*;
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    net::TcpStream,
};
const IAC: u8 = 255;
const WILL: u8 = 251;
const WONT: u8 = 252;
const DO: u8 = 253;
const DONT: u8 = 254;
const SB: u8 = 250;
const SE: u8 = 240;
const NAWS: u8 = 31;
const TTYPE: u8 = 24;

fn escaped(out: &mut Vec<u8>, bytes: &[u8]) {
    for &b in bytes {
        out.push(b);
        if b == IAC {
            out.push(b)
        }
    }
}
#[derive(Default)]
struct Codec {
    state: u8,
    sub: Vec<u8>,
    local: [bool; 32],
    remote: [bool; 32],
    cols: u32,
    rows: u32,
    cr: bool,
}
impl Codec {
    fn size(&self, out: &mut Vec<u8>) {
        if self.local[NAWS as usize] {
            out.extend([IAC, SB, NAWS]);
            for n in [self.cols, self.rows] {
                escaped(out, &(n as u16).to_be_bytes())
            }
            out.extend([IAC, SE]);
        }
    }
    fn feed(&mut self, bytes: &[u8]) -> (Vec<u8>, Vec<u8>) {
        let mut data = vec![];
        let mut reply = vec![];
        for &b in bytes {
            let i = b as usize;
            match self.state {
                0 if b == IAC => self.state = IAC,
                0 => {
                    if !(self.cr && b == 0 && !self.remote[0]) {
                        data.push(b)
                    }
                    self.cr = b == 13;
                }
                IAC => {
                    self.state = match b {
                        IAC => {
                            data.push(IAC);
                            0
                        }
                        SB => {
                            self.sub.clear();
                            SB
                        }
                        WILL | WONT | DO | DONT => b,
                        _ => 0,
                    }
                }
                SB if b == IAC => self.state = SE,
                SB => {
                    if self.sub.len() < 256 {
                        self.sub.push(b)
                    }
                }
                SE => {
                    if b == SE && self.sub == [TTYPE, 1] && self.local[TTYPE as usize] {
                        reply.extend([IAC, SB, TTYPE, 0]);
                        reply.extend(b"xterm-256color");
                        reply.extend([IAC, SE]);
                    }
                    self.state = if b == IAC {
                        if self.sub.len() < 256 {
                            self.sub.push(b)
                        }
                        SB
                    } else {
                        0
                    }
                }
                op => {
                    self.state = 0;
                    let (flags, yes, no, allowed) = if matches!(op, DO | DONT) {
                        (
                            &mut self.local,
                            WILL,
                            WONT,
                            matches!(b, 0 | 3 | NAWS | TTYPE),
                        )
                    } else {
                        (&mut self.remote, DO, DONT, matches!(b, 0 | 1 | 3))
                    };
                    if matches!(op, DO | WILL) {
                        if !allowed {
                            reply.extend([IAC, no, b])
                        } else if !flags[i] {
                            flags[i] = true;
                            reply.extend([IAC, yes, b]);
                            if b == NAWS {
                                self.size(&mut reply)
                            }
                        }
                    } else if allowed && flags[i] {
                        flags[i] = false;
                        reply.extend([IAC, no, b])
                    }
                }
            }
        }
        (data, reply)
    }
}
pub(super) async fn run(
    host: &str,
    port: u16,
    cols: u32,
    rows: u32,
    mut input: mpsc::Receiver<Action>,
    output: Output,
) -> Result<(), i32> {
    let mut socket =
        tokio::time::timeout(Duration::from_secs(15), TcpStream::connect((host, port)))
            .await
            .map_err(|_| -1)?
            .map_err(|_| -11)?;
    let mut codec = Codec {
        cols,
        rows,
        ..Default::default()
    };
    let mut buf = [0; 16384];
    output.send((5, b"Telnet".to_vec())).await.map_err(|_| -7)?;
    loop {
        let mut out = vec![];
        tokio::select! {
            incoming=socket.read(&mut buf)=>{
                let n=incoming.map_err(|_|-7)?;
                if n==0{return Ok(())}
                let (data,reply)=codec.feed(&buf[..n]);
                display(&output,&data).await?;
                out=reply;
            }
            action=next_live(&mut input)=>match action{
                Some(Action::Input(data))=>{
                    for (i,b) in data.iter().enumerate(){
                        escaped(&mut out,&[*b]);
                        if *b==13 && !codec.local[0] && data.get(i+1)!=Some(&10){out.push(10)}
                    }
                }
                Some(Action::Resize(w,h,..))=>{codec.cols=w;codec.rows=h;codec.size(&mut out)}
                Some(Action::Resume)=>out.extend([IAC,241]),
                Some(Action::Rekey)=>continue,
                None=>return Ok(())
            }
        }
        socket.write_all(&out).await.map_err(|_| -7)?;
    }
}
