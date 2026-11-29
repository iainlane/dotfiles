use std::{
    future::Future,
    io::{self, Write},
    time::Duration,
};

use anyhow::{Context, Result, bail, ensure};
use crossterm::{
    cursor::MoveToColumn,
    event::{Event, EventStream, KeyCode, KeyEvent, KeyModifiers},
    queue,
    style::{Print, PrintStyledContent, Stylize},
    terminal::{self, Clear, ClearType},
};
use futures_util::StreamExt;
use tokio::{
    sync::oneshot,
    time::{Instant, MissedTickBehavior, interval_at, timeout_at},
};

use crate::rendezvous::{CODE_LIFETIME, VERIFY_TIMEOUT};

const TICK: Duration = Duration::from_secs(1);

pub(crate) struct Prompt<'a, W: Write> {
    output: &'a mut W,
    events: Option<EventStream>,
    status_visible: bool,
}

impl<'a, W: Write> Prompt<'a, W> {
    pub(crate) fn new(output: &'a mut W, interactive: bool) -> Result<Self> {
        let events = if interactive {
            terminal::enable_raw_mode().context("Set up terminal input")?;
            Some(EventStream::new())
        } else {
            None
        };
        Ok(Self {
            output,
            events,
            status_visible: false,
        })
    }

    pub(crate) fn show_code(&mut self, code: &str) -> Result<()> {
        if self.events.is_some() {
            write!(self.output, "Rendezvous code {}\r\n", code.bold())?;
        } else {
            writeln!(
                self.output,
                "Rendezvous code {code} (expires in five minutes)"
            )?;
        }
        Ok(self.output.flush()?)
    }

    pub(crate) async fn wait_for_agent(
        &mut self,
        fingerprint: impl Future<Output = Result<String>>,
    ) -> Result<String> {
        let Some(events) = &mut self.events else {
            return fingerprint.await;
        };
        let start = Instant::now();
        let deadline = start + CODE_LIFETIME;
        let mut tick = interval_at(start + TICK, TICK);
        tick.set_missed_tick_behavior(MissedTickBehavior::Skip);
        tokio::pin!(fingerprint);
        self.status_visible = true;
        let result = loop {
            draw_status(self.output, deadline, "Waiting for the agent")?;
            tokio::select! {
                result = &mut fingerprint => break result,
                event = events.next() => {
                    check_cancel(event.context("Terminal input closed")??)?;
                }
                _ = tick.tick() => (),
            }
        };
        self.clear_status()?;
        result
    }

    pub(crate) async fn confirm(&mut self, local: &str, peer: &str) -> Result<String> {
        let deadline = Instant::now() + VERIFY_TIMEOUT;
        let result = timeout_at(deadline, self.read_fingerprint(deadline, local, peer)).await;
        self.clear_status()?;
        result.context("Fingerprint confirmation expired. Request a new rendezvous code")?
    }

    async fn read_fingerprint(
        &mut self,
        deadline: Instant,
        local: &str,
        peer: &str,
    ) -> Result<String> {
        let Some(events) = &mut self.events else {
            writeln!(self.output, "Local handshake fingerprint {local}")?;
            write!(
                self.output,
                "Enter the fingerprint reported by the {peer} (60 seconds): "
            )?;
            self.output.flush()?;
            return read_line().await;
        };
        write!(
            self.output,
            "Local handshake fingerprint {}\r\nCompare both displays and enter the fingerprint reported by the {peer}.\r\n",
            local.bold()
        )?;
        let mut input = String::new();
        let mut tick = interval_at(Instant::now() + TICK, TICK);
        tick.set_missed_tick_behavior(MissedTickBehavior::Skip);
        self.status_visible = true;
        loop {
            draw_status(self.output, deadline, &format!("Fingerprint: {input}"))?;
            tokio::select! {
                event = events.next() => {
                    let Some(key) = check_cancel(event.context("Terminal input closed")??)? else {
                        continue;
                    };
                    match key.code {
                        KeyCode::Char(ch) if ch.is_ascii_hexdigit() && input.len() < 6 => input.push(ch),
                        KeyCode::Backspace => { input.pop(); }
                        KeyCode::Enter if input.len() == 6 => return Ok(input),
                        _ => (),
                    }
                }
                _ = tick.tick() => (),
            }
        }
    }

    fn clear_status(&mut self) -> io::Result<()> {
        if self.status_visible {
            queue!(self.output, MoveToColumn(0), Clear(ClearType::CurrentLine))?;
            self.output.flush()?;
            self.status_visible = false;
        }
        Ok(())
    }
}

impl<W: Write> Drop for Prompt<'_, W> {
    fn drop(&mut self) {
        if let Some(events) = self.events.take() {
            let _ = self.clear_status();
            drop(events);
            let _ = terminal::disable_raw_mode();
        }
    }
}

fn draw_status(output: &mut impl Write, deadline: Instant, status: &str) -> Result<()> {
    let (columns, _) = terminal::size()?;
    let remaining = deadline.saturating_duration_since(Instant::now());
    let seconds = remaining.as_secs() + u64::from(remaining.subsec_nanos() != 0);
    let clock = format!("[{:02}:{:02}]", seconds / 60, seconds % 60);
    let mut line = format!("{clock} {status}");
    line.truncate(usize::from(columns.saturating_sub(1)));
    let (clock, status) = line.split_at(line.len().min(clock.len()));
    queue!(
        output,
        MoveToColumn(0),
        PrintStyledContent(clock.dark_cyan().bold()),
        Print(status),
        Clear(ClearType::UntilNewLine)
    )?;
    Ok(output.flush()?)
}

fn check_cancel(event: Event) -> Result<Option<KeyEvent>> {
    let Event::Key(key) = event else {
        return Ok(None);
    };
    let control = key.modifiers.contains(KeyModifiers::CONTROL);
    if key.code == KeyCode::Esc || control && matches!(key.code, KeyCode::Char('c' | 'd')) {
        bail!("Pairing cancelled");
    }
    Ok(Some(key))
}

async fn read_line() -> Result<String> {
    let (send, receive) = oneshot::channel();
    // Tokio waits for its blocking tasks at shutdown. An open stdin pipe can
    // block indefinitely after the pairing has ended.
    std::thread::Builder::new().spawn(move || {
        let mut input = String::new();
        let result = io::stdin().read_line(&mut input).map(|_| input);
        let _ = send.send(result);
    })?;
    let input = receive.await??;
    let fingerprint = input.trim();
    ensure!(
        !fingerprint.is_empty(),
        "No handshake fingerprint was entered"
    );
    Ok(fingerprint.to_owned())
}
