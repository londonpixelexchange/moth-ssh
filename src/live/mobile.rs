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
            display(&output, &session.render()).await?;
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
                    Some(Action::Resize(w,h))=>session.send_resize(w as i32,h as i32),
                    Some(Action::Resume)=>{session.roam_now();display(&output,&session.repaint()).await?;}
                    Some(Action::Rekey)=>{},
                    None=>{session.shutdown();let _=session.pump_ready();return Ok(())}
                }
            }
        }
    }
}
