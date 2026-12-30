use super::*;
use mosh_rs::{Base64Key, MoshSession};

pub(super) async fn run(
    host: &str,
    token: &str,
    cols: u32,
    rows: u32,
    mut input: mpsc::Receiver<Action>,
    output: Output,
) -> Result<(), i32> {
    let (port, key) = token.split_once(' ').ok_or(-10)?;
    let key = Base64Key::from_printable(key).map_err(|_| -10)?;
    let mut session = MoshSession::connect_with_size(
        host,
        port.parse().map_err(|_| -10)?,
        &key,
        cols as u16,
        rows as u16,
    )
    .map_err(|_| -20)?;
    let start = std::time::Instant::now();
    let mut mouse = Mouse::default();
    let mut ready = false;
    let mut dirty = true;
    let mut waiting = false;
    loop {
        let changes = session
            .pump_ready()
            .map_err(|_| if ready { -21 } else { -20 })?;
        if !ready && !changes.is_empty() {
            ready = true;
            output.send((5, b"Mosh".to_vec())).await.map_err(|_| -7)?;
        }
        if !ready && start.elapsed() > Duration::from_secs(20) {
            return Err(-12);
        }
        if ready {
            let stale = session.link_health().since_heard_ms > 8000;
            if stale != waiting {
                waiting = stale;
                output
                    .send((if stale { 7 } else { 8 }, b"Mosh".to_vec()))
                    .await
                    .map_err(|_| -7)?;
            }
        }
        if ready && (dirty || !changes.is_empty() || session.prediction_wait_ms().is_some()) {
            let mut frame = session.render();
            mouse.update(session.displayed().inner(), &mut frame, false);
            display(&output, &frame).await?;
            dirty = false;
        }
        if session.finished() {
            return Ok(());
        }
        let delay = session.wait_time_ms().clamp(2, 24);
        tokio::select! {
            _=tokio::time::sleep(Duration::from_millis(delay))=>{},
            action=next_live(&mut input)=> {
                dirty=true;
                match action{
                    Some(Action::Input(data))=>session.send_input(&data),
                    Some(Action::Resize(w,h,..))=>session.send_resize(w as i32,h as i32),
                    Some(Action::Resume)=>{
                        session.roam_now();
                        let mut frame = session.repaint();
                        mouse.update(session.displayed().inner(), &mut frame, true);
                        display(&output,&frame).await?;
                    }
                    Some(Action::Rekey)=>{},
                    None=>{session.shutdown();let _=session.pump_ready();return Ok(())}
                }
            }
        }
    }
}

// mosh-rs renders cell differences only. Track the final screen's mouse
// state, never raw host diffs, which can arrive out of order or repeat.
#[derive(Default, PartialEq)]
struct Mouse {
    tracking: Option<u16>,
    encoding: Option<u16>,
}

impl Mouse {
    fn update(&mut self, screen: &vt100::Screen, frame: &mut Vec<u8>, repaint: bool) {
        use std::io::Write;
        use vt100::{MouseProtocolEncoding as Encoding, MouseProtocolMode as Mode};
        let next = Self {
            tracking: match screen.mouse_protocol_mode() {
                Mode::None => None,
                Mode::Press => Some(9),
                Mode::PressRelease => Some(1000),
                Mode::ButtonMotion => Some(1002),
                Mode::AnyMotion => Some(1003),
            },
            encoding: match screen.mouse_protocol_encoding() {
                Encoding::Default => None,
                Encoding::Utf8 => Some(1005),
                Encoding::Sgr => Some(1006),
            },
        };
        if !repaint && *self == next {
            return;
        }
        // Resetting the coordinate format can also turn off tracking.
        // Set the desired tracking mode last, including after a resume.
        for mode in [self.tracking, self.encoding].into_iter().flatten() {
            write!(frame, "\x1b[?{mode}l").unwrap();
        }
        for mode in [next.encoding, next.tracking].into_iter().flatten() {
            write!(frame, "\x1b[?{mode}h").unwrap();
        }
        *self = next;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use mosh_rs::{DiffScreen, Screen, screen::Vt100Screen};

    #[test]
    fn mouse_modes_follow_render_resume_and_exit() {
        let mut mouse = Mouse::default();
        let mut screen = Vt100Screen::new(24, 80);
        let mut local = vt100::Parser::new(24, 80, 0);
        for change in [
            "\x1b[?1000h\x1b[?1006hhtop",
            "\x1b[?1002h",
            "\x1b[?1006l",
            "\x1b[?1003h\x1b[?1005h",
            "\x1b[?1005l\x1b[?1003l",
        ] {
            let previous = screen.clone();
            screen.feed(change.as_bytes());
            let mut frame = screen.diff_from(&previous);
            mouse.update(screen.inner(), &mut frame, false);
            local.process(&frame);
            let mut duplicate = Vec::new();
            mouse.update(screen.inner(), &mut duplicate, false);
            assert!(duplicate.is_empty());
            let mut repaint = screen.repaint();
            mouse.update(screen.inner(), &mut repaint, true);
            let mut resumed = vt100::Parser::new(24, 80, 0);
            resumed.process(&repaint);
            for terminal in [&local, &resumed] {
                assert_eq!(
                    terminal.screen().mouse_protocol_mode(),
                    screen.inner().mouse_protocol_mode()
                );
                assert_eq!(
                    terminal.screen().mouse_protocol_encoding(),
                    screen.inner().mouse_protocol_encoding()
                );
            }
        }
        assert!(mouse == Mouse::default());
    }
}
