mod cosmos;
mod data;
mod mcp;
mod source;
mod status;
#[cfg(test)]
mod tests;
mod ui;
mod watch;

use chrono::Utc;
use clap::Parser;
use crossterm::event::{self, Event, KeyCode, KeyEvent, KeyEventKind, KeyModifiers};
use data::Dashboard;
use source::{Options, OutputFormat};
use std::{
    io::{self, IsTerminal, Read, Write},
    process::ExitCode,
    time::{Duration, Instant},
};
use ui::{Page, View};

enum Action {
    Quit,
    Refresh,
    Redraw,
}
fn handle(key: KeyEvent, v: &mut View, count: usize, step: usize) -> Action {
    use KeyCode::*;
    if key.kind == KeyEventKind::Release {
        return Action::Redraw;
    }
    match key.code {
        Char('q') => return Action::Quit,
        Char('c') if key.modifiers.contains(KeyModifiers::CONTROL) => return Action::Quit,
        Esc if v.page == Page::Usage => return Action::Quit,
        Char('r') => return Action::Refresh,
        Char('a') => v.paused = !v.paused,
        Char('w') => {
            v.history_weeks = match v.history_weeks {
                0..=8 => 12,
                9..=12 => 26,
                _ => 8,
            };
            v.page = Page::History;
            v.scroll = 0;
            v.follow = true;
        }
        Char('u') => {
            v.left = !v.left;
            v.page = Page::Usage;
            v.follow = true
        }
        Char('d') => {
            v.absolute = !v.absolute;
            v.page = Page::Usage;
            v.follow = true
        }
        Char('j') | Down => {
            v.selected = (v.selected + 1).min(count.saturating_sub(1));
            v.follow = true
        }
        Char('k') | Up => {
            v.selected = v.selected.saturating_sub(1);
            v.follow = true
        }
        PageDown => v.scroll = v.scroll.saturating_add(step),
        PageUp => v.scroll = v.scroll.saturating_sub(step),
        Home => {
            v.selected = 0;
            v.scroll = 0
        }
        End => {
            v.selected = count.saturating_sub(1);
            v.scroll = usize::MAX
        }
        code @ (Char('?') | Char('1'..='5') | Tab | BackTab | Right | Left | Esc) => {
            v.page = match code {
                Char('?') if v.page != Page::Help => Page::Help,
                Char('2') => Page::History,
                Char('3') => Page::Insights,
                Char('4') => Page::Agents,
                Char('5') => Page::Resets,
                Tab | Right => match v.page {
                    Page::Usage => Page::History,
                    Page::History => Page::Insights,
                    Page::Insights => Page::Agents,
                    Page::Agents => Page::Resets,
                    _ => Page::Usage,
                },
                BackTab | Left => match v.page {
                    Page::Usage => Page::Resets,
                    Page::Resets => Page::Agents,
                    Page::Agents => Page::Insights,
                    Page::Insights => Page::History,
                    _ => Page::Usage,
                },
                _ => Page::Usage,
            };
            v.scroll = 0;
            v.follow = true
        }
        _ => {}
    }
    Action::Redraw
}
async fn interactive(
    term: &mut ratatui::DefaultTerminal,
    opts: Options,
    mut v: View,
) -> io::Result<()> {
    let mut board = Dashboard::default();
    let mut fetch = None;
    let mut reload = Instant::now();
    let mut force_reload = true;
    let mut last_fingerprint: Option<(std::path::PathBuf, std::time::SystemTime, u64)> = None;
    let mut last_agents_refresh = Instant::now();
    let mut repaint = Instant::now();
    let mut last_tick = Instant::now();
    let mut dirty = true;
    loop {
        if Instant::now() >= reload && fetch.is_none() {
            let mut should_load = true;
            let agents_due =
                !opts.demo && opts.file.is_none() && last_agents_refresh.elapsed() >= Duration::from_secs(60);
            if !opts.live
                && !opts.demo
                && !force_reload
                && !agents_due
                && let Ok(path) = opts.path()
                && let Some((mtime, len)) = data::file_fingerprint(&path)
                && last_fingerprint
                    .as_ref()
                    .is_some_and(|(p, m, l)| p == &path && *m == mtime && *l == len)
            {
                should_load = false;
                reload = Instant::now() + Duration::from_secs(30);
            }
            if should_load {
                force_reload = false;
                last_agents_refresh = Instant::now();
                if !opts.live
                    && !opts.demo
                    && let Ok(path) = opts.path()
                {
                    last_fingerprint =
                        data::file_fingerprint(&path).map(|(m, l)| (path, m, l));
                }
                let next = opts.clone();
                fetch = Some(tokio::spawn(async move { next.load().await }));
                v.refreshing = true;
                dirty = true;
            }
        }
        if fetch
            .as_ref()
            .is_some_and(tokio::task::JoinHandle::is_finished)
        {
            let result = fetch
                .take()
                .unwrap()
                .await
                .unwrap_or(Err("Usage refresh failed."));
            match result {
                Ok(new) => {
                    board = new;
                    v.data_rev = v.data_rev.wrapping_add(1);
                }
                Err(msg) => board.notices = vec![msg.into()],
            }
            v.selected = v.selected.min(board.accounts.len().saturating_sub(1));
            v.refreshing = false;
            reload =
                Instant::now() + Duration::from_secs(if opts.live || opts.demo { 300 } else { 30 });
            dirty = true;
        }
        let now_instant = Instant::now();
        let animated = !v.mono && !v.paused;
        if animated {
            v.anim_ms = v
                .anim_ms
                .saturating_add(now_instant.saturating_duration_since(last_tick).as_millis() as u64);
        }
        last_tick = now_instant;
        if dirty || now_instant >= repaint {
            term.draw(|frame| ui::draw(frame, &board, &mut v, Utc::now()))?;
            dirty = false;
            repaint = now_instant
                + if animated {
                    Duration::from_millis(55)
                } else {
                    Duration::from_secs(10)
                };
        }
        // Keep provider tasks cancellable while the input loop owns the terminal.
        // Drain all queued input events before redrawing so rapid key repeats coalesce.
        let mut handled_event = false;
        while event::poll(Duration::ZERO)? {
            handled_event = true;
            match event::read()? {
                Event::Key(key) => match handle(
                    key,
                    &mut v,
                    board.accounts.len(),
                    (term.size()?.height as usize).saturating_sub(12).max(1),
                ) {
                    Action::Quit => {
                        if let Some(task) = fetch {
                            task.abort();
                            let _ = task.await;
                        }
                        return Ok(());
                    }
                    Action::Refresh => {
                        force_reload = true;
                        reload = Instant::now();
                    }
                    Action::Redraw => {}
                },
                Event::Resize(..) => v.follow = true,
                _ => {}
            }
            dirty = true;
        }
        if !handled_event {
            let max_sleep = Duration::from_millis(if animated { 18 } else { 50 });
            let next_deadline = repaint.min(reload);
            let wait = next_deadline
                .saturating_duration_since(Instant::now())
                .min(max_sleep);
            tokio::time::sleep(wait.max(Duration::from_millis(4))).await;
        }
    }
}

async fn run() -> Result<ExitCode, String> {
    let opts = Options::parse();
    if opts.mcp {
        mcp::run_stdio(&opts)?;
        return Ok(ExitCode::SUCCESS);
    }
    let v = View {
        left: opts.left,
        absolute: opts.absolute,
        live: opts.live,
        demo: opts.demo,
        mono: std::env::var_os("NO_COLOR").is_some_and(|s| !s.is_empty()),
        page: if opts.history {
            Page::History
        } else {
            Page::Usage
        },
        history_weeks: opts.weeks as usize,
        ..Default::default()
    };
    if opts.status {
        let items = status::check_all(opts.demo).await;
        let out = status::format_status_report(&items, opts.json, Utc::now());
        let _ = io::stdout().lock().write_all(out.as_bytes());
        return Ok(ExitCode::SUCCESS);
    }
    if opts.copilot {
        let now = Utc::now();
        let snap = if opts.demo {
            pulsarbar_providers::copilot::demo_snapshot(now)
        } else {
            pulsarbar_providers::copilot::fetch_via_gh(now).await?
        };
        let out = if opts.json {
            format!("{}\n", snap.to_json())
        } else {
            let mut s = format!(
                "PULSARBAR · GitHub Copilot ({})\n",
                snap.plan
            );
            if let Some(reset) = snap.resets_at {
                s.push_str(&format!(
                    "  Quota resets: {}\n",
                    ui::duration((reset - now).num_seconds())
                ));
            }
            s.push('\n');
            for b in &snap.buckets {
                if b.unlimited {
                    s.push_str(&format!("  {:<22} Unlimited\n", b.label));
                } else {
                    s.push_str(&format!(
                        "  {:<22} {:>5.1}% used  ({:.0} / {} remaining)\n",
                        b.label, b.used_percent, b.remaining, b.entitlement
                    ));
                }
            }
            s
        };
        let _ = io::stdout().lock().write_all(out.as_bytes());
        return Ok(ExitCode::SUCCESS);
    }
    if opts.watch {
        watch::run_watch(&opts).await?;
        return Ok(ExitCode::SUCCESS);
    }
    if opts.check {
        let board = opts.load_fast().await.unwrap_or_default();
        let (code, line) = ui::check_status(&board, &v, Utc::now(), opts.warn_at, opts.crit_at);
        let _ = io::stdout().lock().write_all(line.as_bytes());
        return Ok(ExitCode::from(code));
    }
    if opts.best {
        let board = opts.load_fast().await.unwrap_or_default();
        let (code, line) = ui::best_provider_output(&board, opts.json);
        let _ = io::stdout().lock().write_all(line.as_bytes());
        return Ok(ExitCode::from(code));
    }
    if opts.digest {
        let board = opts.load().await?;
        let md = ui::weekly_digest_markdown(&board, opts.weeks as usize, Utc::now());
        let _ = io::stdout().lock().write_all(md.as_bytes());
        return Ok(ExitCode::SUCCESS);
    }
    if opts.resets {
        let board = opts.load_fast().await.unwrap_or_default();
        let out = ui::upcoming_resets_report(&board, Utc::now(), opts.absolute, opts.json);
        let _ = io::stdout().lock().write_all(out.as_bytes());
        return Ok(ExitCode::SUCCESS);
    }
    if opts.ics {
        let board = opts.load_fast().await.unwrap_or_default();
        let out = ui::upcoming_resets_ics(&board, Utc::now());
        let _ = io::stdout().lock().write_all(out.as_bytes());
        return Ok(ExitCode::SUCCESS);
    }
    if let Some(agents_view) = opts.agents {
        let days = u32::from(opts.days);
        let analytics = tokio::task::spawn_blocking(move || {
            pulsarbar_providers::codex_local::LocalAgentAnalytics::scan_default(Utc::now(), days)
        })
        .await
        .map_err(|_| "Could not scan local coding agent telemetry.".to_string())?;
        let out = ui::agents_report(&analytics, agents_view, opts.json);
        let _ = io::stdout().lock().write_all(out.as_bytes());
        return Ok(ExitCode::SUCCESS);
    }
    let format = if opts.json {
        Some(OutputFormat::Json)
    } else {
        opts.format
    };
    if opts.once
        || format.is_some()
        || !io::stdout().is_terminal()
        || !io::stdin().is_terminal()
        || std::env::var("TERM").is_ok_and(|s| s == "dumb")
    {
        let is_fast_format = matches!(
            format,
            Some(
                OutputFormat::Waybar
                    | OutputFormat::Sketchybar
                    | OutputFormat::Tmux
                    | OutputFormat::Starship
                    | OutputFormat::Prompt
                    | OutputFormat::ClaudeStatusline
                    | OutputFormat::Prometheus
            )
        );
        let board = if is_fast_format {
            opts.load_fast().await.unwrap_or_default()
        } else {
            opts.load().await?
        };
        if board.accounts.is_empty() && !is_fast_format {
            return Err(board.notices.first().cloned().unwrap_or_else(|| {
                "No readings yet. Refresh the desktop app, use --live or try --demo.".into()
            }));
        }
        let now = Utc::now();
        let output = match format {
            Some(OutputFormat::Json) => {
                let mut object =
                    serde_json::to_value(&board).map_err(|_| "Unable to serialize usage")?;
                object["demo"] = opts.demo.into();
                if let Some(ref agents) = board.local_agents {
                    object["localAgents"] = agents.to_json();
                    if let Some(ref cc) = agents.claude_code
                        && cc.has_activity()
                    {
                        object["claudeCode"] = cc.to_json();
                    }
                }
                format!("{object}\n")
            }
            Some(OutputFormat::Waybar) => ui::waybar_json(&board, &v, now),
            Some(OutputFormat::Sketchybar) => ui::sketchybar_output(&board, &v, now),
            Some(OutputFormat::Tmux) => ui::tmux_output(&board, &v, now),
            Some(OutputFormat::Starship) => ui::starship_output(&board, &v, now),
            Some(OutputFormat::Prompt) => ui::prompt_output(&board, &v, now),
            Some(OutputFormat::ClaudeStatusline) => {
                let stdin_json = if !io::stdin().is_terminal() {
                    let mut buf = Vec::new();
                    let _ = io::stdin().lock().take(64 * 1024).read_to_end(&mut buf);
                    String::from_utf8(buf).ok()
                } else {
                    None
                };
                ui::claude_statusline_output(&board, stdin_json.as_deref(), &v, now)
            }
            Some(OutputFormat::Prometheus) => ui::prometheus_output(&board, now),
            Some(OutputFormat::Plain) | None => ui::report(&board, &v, now),
        };
        return match io::stdout().lock().write_all(output.as_bytes()) {
            Err(e) if e.kind() != io::ErrorKind::BrokenPipe => {
                Err("Could not write the report.".into())
            }
            _ => Ok(ExitCode::SUCCESS),
        };
    }
    let result = match ratatui::try_init() {
        Ok(mut term) => interactive(&mut term, opts, v).await,
        Err(e) => Err(e),
    };
    let restored = ratatui::try_restore();
    result
        .and(restored)
        .map(|()| ExitCode::SUCCESS)
        .map_err(|_| "Terminal unavailable. Use --once for plain text.".into())
}
#[tokio::main(flavor = "current_thread")]
async fn main() -> ExitCode {
    match run().await {
        Ok(code) => code,
        Err(msg) => {
            eprintln!("pulsarbar: {msg}");
            ExitCode::FAILURE
        }
    }
}
