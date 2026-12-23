use crate::data::{self, Dashboard, Provider, Reading};
use chrono::{Duration, Utc};
use clap::{Parser, ValueEnum};
use pulsarbar_providers::{process, providers};
use serde_json::{Value, json};
use std::{collections::HashMap, path::PathBuf};

#[derive(Debug, Clone, Copy, ValueEnum, PartialEq, Eq)]
pub enum OutputFormat {
    Plain,
    Json,
    Waybar,
    Sketchybar,
    Tmux,
    Starship,
    Prompt,
    #[value(name = "claude-statusline")]
    ClaudeStatusline,
    Prometheus,
}

#[derive(Debug, Clone, Copy, ValueEnum, PartialEq, Eq)]
pub enum AgentsView {
    Daily,
    Projects,
    Models,
}

#[derive(Debug, Parser, Clone)]
#[command(
    version,
    about = "AI limits, reset times, local coding agents, and credits in your terminal",
    after_help = "By default, reads local PULSARBAR history without contacting providers.\nClaude and Grok require the desktop app. Press ? in the dashboard for keys."
)]
pub struct Options {
    /// Print a single, plain-text report (or single pass in --watch; automatic when piped)
    #[arg(long)]
    pub once: bool,
    /// Emit structured usage and weekly history, with no account IDs
    #[arg(long, conflicts_with = "format")]
    pub json: bool,
    /// Single-shot output format for scripts, status bars and prompts (plain, json, waybar, sketchybar, tmux, starship, prompt, claude-statusline, prometheus)
    #[arg(long, value_enum)]
    pub format: Option<OutputFormat>,
    /// Evaluate current peak quota against warn/crit thresholds and return POSIX exit code (0 OK, 1 warn, 2 crit, 3 no data)
    #[arg(long, conflicts_with_all = ["json", "format", "history", "mcp", "resets", "ics", "agents", "status", "copilot", "watch"])]
    pub check: bool,
    /// Warning threshold percent for --check (default 80)
    #[arg(long, default_value_t = 80, value_parser = clap::value_parser!(u8).range(1..=100))]
    pub warn_at: u8,
    /// Critical threshold percent for --check (default 95)
    #[arg(long, default_value_t = 95, value_parser = clap::value_parser!(u8).range(1..=100))]
    pub crit_at: u8,
    /// Run a strictly read-only local MCP (Model Context Protocol) JSON-RPC server over stdio
    #[arg(long, conflicts_with_all = ["once", "json", "format", "history", "check", "best", "digest", "resets", "ics", "agents", "status", "copilot", "watch"])]
    pub mcp: bool,
    /// Print the provider ID with the highest remaining quota headroom (ideal for shell aliases & scripts)
    #[arg(long, conflicts_with_all = ["format", "history", "check", "mcp", "digest", "resets", "ics", "agents", "status", "copilot", "watch"])]
    pub best: bool,
    /// Print a clean Weekly Markdown Digest of peaks, spend, and local coding agents
    #[arg(long, conflicts_with_all = ["json", "format", "check", "mcp", "best", "resets", "ics", "agents", "status", "copilot", "watch"])]
    pub digest: bool,
    /// List upcoming 5-hour/weekly quota resets and expiring manual reset vouchers chronologically
    #[arg(long, conflicts_with_all = ["format", "history", "check", "mcp", "best", "digest", "ics", "agents", "status", "copilot", "watch"])]
    pub resets: bool,
    /// Emit an RFC 5545 calendar (.ics) of upcoming resets and voucher expiries to stdout (zero account IDs)
    #[arg(long, conflicts_with_all = ["json", "format", "history", "check", "mcp", "best", "digest", "resets", "agents", "status", "copilot", "watch"])]
    pub ics: bool,
    /// Print local Claude Code, Codex CLI, Gemini CLI & OpenCode analytics (daily, projects, or models)
    #[arg(long, value_enum, num_args = 0..=1, default_missing_value = "daily", conflicts_with_all = ["format", "history", "check", "mcp", "best", "digest", "resets", "ics", "status", "copilot", "watch"])]
    pub agents: Option<AgentsView>,
    /// On-demand check of official AI provider incident status pages over HTTPS (never runs automatically)
    #[arg(long, conflicts_with_all = ["once", "format", "history", "check", "mcp", "best", "digest", "resets", "ics", "agents", "copilot", "watch"])]
    pub status: bool,
    /// Query GitHub Copilot premium-request & chat quota via local signed-in `gh` CLI (zero tokens stored)
    #[arg(long, conflicts_with_all = ["once", "format", "history", "check", "mcp", "best", "digest", "resets", "ics", "agents", "status", "watch"])]
    pub copilot: bool,
    /// Continuously watch local quota snapshots and fire opt-in local executable hooks or HTTPS webhooks on warn/crit/reset
    #[arg(long, conflicts_with_all = ["format", "history", "check", "mcp", "best", "digest", "resets", "ics", "agents", "status", "copilot"])]
    pub watch: bool,
    /// Polling interval in seconds for --watch (5–3600, default 60)
    #[arg(long, default_value_t = 60, value_parser = clap::value_parser!(u16).range(5..=3600))]
    pub interval: u16,
    /// Absolute path to a local executable hook run when a quota crosses --warn-at (never invoked via shell)
    #[arg(long, value_name = "EXEC")]
    pub on_warn: Option<PathBuf>,
    /// Absolute path to a local executable hook run when a quota crosses --crit-at (never invoked via shell)
    #[arg(long, value_name = "EXEC")]
    pub on_crit: Option<PathBuf>,
    /// Absolute path to a local executable hook run when a depleted quota resets (never invoked via shell)
    #[arg(long, value_name = "EXEC")]
    pub on_reset: Option<PathBuf>,
    /// Opt-in HTTPS webhook URL receiving sanitized JSON events from --watch (no emails or tokens)
    #[arg(long, value_name = "HTTPS_URL")]
    pub webhook: Option<String>,
    /// Trailing days included in --agents analytics (1–30, default 7)
    #[arg(long, default_value_t = 7, value_parser = clap::value_parser!(u8).range(1..=30))]
    pub days: u8,
    /// Ask installed, signed-in Codex, Antigravity and AMP tools for their primary account
    #[arg(long,conflicts_with_all=["file","demo"])]
    pub live: bool,
    /// Read a specific desktop usage-history.json
    #[arg(long, value_name = "HISTORY", conflicts_with = "demo")]
    pub file: Option<PathBuf>,
    /// Try the interface with illustrative readings, offline
    #[arg(long)]
    pub demo: bool,
    /// Show one service only
    #[arg(long, short, value_enum)]
    pub provider: Option<Provider>,
    /// Start with remaining percentages
    #[arg(long)]
    pub left: bool,
    /// Show the local date and time of resets
    #[arg(long)]
    pub absolute: bool,
    /// Open on the History page with observed peaks, heatmap and AMP costs
    #[arg(long, conflicts_with = "json")]
    pub history: bool,
    /// Number of weeks shown on the History page (1–26)
    #[arg(long, default_value_t = 8, value_parser = clap::value_parser!(u8).range(1..=26))]
    pub weeks: u8,
}

impl Options {
    pub fn path(&self) -> data::Result<PathBuf> {
        self.file.clone().map_or_else(data::default_path, Ok)
    }
    pub fn cached(&self) -> data::Result<Dashboard> {
        if self.demo {
            return demo(self.provider);
        }
        let path = self.path()?;
        if self.live
            && matches!(
                path.symlink_metadata(),
                Err(e) if e.kind() == std::io::ErrorKind::NotFound
            )
        {
            return Ok(Dashboard::default());
        }
        data::read(&path, self.provider)
    }

    /// Ultra-fast loader for status bars, prompts, `--check`, and `--best`:
    /// tries tiny `widget-snapshot.json` / `latest-snapshot.json` (~1-2 KB) first and skips
    /// local JSONL agent scanning completely so shell prompts finish in <2ms.
    pub async fn load_fast(&self) -> data::Result<Dashboard> {
        if self.demo {
            return demo(self.provider);
        }
        if !self.live && self.file.is_none() {
            let provider = self.provider;
            if let Ok(Some(fast)) = tokio::task::spawn_blocking(move || {
                data::read_fast_snapshot(provider, Utc::now())
            })
            .await
            {
                return Ok(fast);
            }
        }
        self.load_inner(false).await
    }

    pub async fn load(&self) -> data::Result<Dashboard> {
        // When --file is explicitly supplied, do not scan unrelated ~/.claude or ~/.codex dirs.
        let include_local_agents = !self.demo && self.file.is_none();
        self.load_inner(include_local_agents).await
    }

    async fn load_inner(&self, include_local_agents: bool) -> data::Result<Dashboard> {
        let source = self.clone();
        let cached_handle = tokio::task::spawn_blocking(move || source.cached());
        let agents_handle = if include_local_agents {
            Some(tokio::task::spawn_blocking(|| {
                pulsarbar_providers::codex_local::LocalAgentSummary::scan_default(Utc::now())
            }))
        } else {
            None
        };
        let cached = cached_handle
            .await
            .unwrap_or(Err("Could not load usage history."));
        if !self.live {
            let mut board = cached?;
            if let Some(h) = agents_handle
                && let Ok(a) = h.await
                && a.has_activity()
            {
                board.local_agents = Some(a);
            }
            return Ok(board);
        }
        let mut board = cached.unwrap_or_else(|msg| Dashboard {
            notices: vec![msg.into()],
            ..Default::default()
        });
        if let Some(h) = agents_handle
            && let Ok(a) = h.await
            && a.has_activity()
        {
            board.local_agents = Some(a);
        }
        if let Some(p @ (Provider::Claude | Provider::Grok)) = self.provider {
            board.notices.push(format!(
                "{} live refresh requires the desktop app.",
                p.name()
            ));
            return Ok(board);
        }
        let mut tasks = tokio::task::JoinSet::new();
        for p in [Provider::Codex, Provider::Gemini, Provider::Amp] {
            if self.provider.is_none_or(|v| v == p) {
                tasks.spawn(async move { (p, query(p).await) });
            }
        }
        while let Some(result) = tasks.join_next().await {
            match result {
                Ok((_, Ok(reading))) => board.set_live(reading),
                Ok((p, Err(_))) => {
                    let fallback = if board
                        .accounts
                        .iter()
                        .any(|a| a.reading.provider == p && a.reading.account == 1)
                    {
                        "using saved data"
                    } else {
                        "check CLI sign-in"
                    };
                    board
                        .notices
                        .push(format!("{} unavailable · {fallback}", p.name()))
                }
                Err(_) => board
                    .notices
                    .push("A provider command stopped unexpectedly.".into()),
            }
        }
        Ok(board)
    }
}

async fn query(p: Provider) -> Result<Reading, String> {
    let service = if p == Provider::Gemini { "agy" } else { p.id() };
    let program = tokio::task::spawn_blocking(move || process::executable(service, None))
        .await
        .map_err(|_| "Provider discovery failed.")??;
    let result = match p {
        Provider::Codex => {
            let mut rpc = process::Rpc::start(&program, None).await?;
            let result = rpc.call("account/rateLimits/read", json!({})).await;
            rpc.stop().await;
            providers::codex(&result?, Utc::now())?
        }
        Provider::Gemini | Provider::Amp => {
            let args = [
                "usage".into(),
                if p == Provider::Gemini {
                    "--json"
                } else {
                    "--no-color"
                }
                .into(),
            ];
            let text = process::run(&program, &args, &HashMap::new()).await?;
            if p == Provider::Gemini {
                let raw: Value =
                    serde_json::from_str(&text).map_err(|_| "Invalid usage response")?;
                providers::gemini(&raw, Utc::now())?
            } else {
                providers::amp(&text, Utc::now())?
            }
        }
        _ => return Err("Connect this account in the desktop app.".into()),
    };
    data::live(p, result).map_err(|s| s.to_owned())
}

pub fn demo(only: Option<Provider>) -> data::Result<Dashboard> {
    let now = Utc::now();
    let window = |title: &str, used: i32, hours: i64| json!({"title":title,"used":used,"resetsAt":now+Duration::hours(hours)});
    let mut samples = vec![
        json!({"provider":"claude","id":"claude","plan":"Ultra","fetchedAt":now,"windows":[window("All models · Weekly",42,85),window("Fable · Weekly",67,85)],"credits":[{"title":"Usage credits","value":"CA$18.50","enabled":true}],"resetCount":0}),
        json!({"provider":"codex","id":"codex","plan":"Plus","fetchedAt":now,"windows":[window("Codex · Weekly",26,64)],"resetCount":2,"resets":[{"title":"Full reset","expiresAt":now+Duration::days(3)},{"title":"Full reset","expiresAt":now+Duration::days(12)}],"credits":[{"title":"Codex credits","value":"120 remaining"}]}),
        json!({"provider":"gemini","id":"gemini","fetchedAt":now,"windows":[window("Gemini · Weekly",54,74),window("Gemini · 5-hour session",32,3),window("Claude / GPT · Weekly",8,41),window("Claude / GPT · 5-hour session",2,4)]}),
        json!({"provider":"amp","id":"amp","fetchedAt":now,"credits":[{"title":"Personal credits","value":"$24.80"},{"title":"Workspace · Studio","value":"$104.50"}]}),
        json!({"provider":"grok","id":"grok","plan":"SuperGrok","fetchedAt":now,"windows":[window("Grok · Weekly",82,34)]}),
    ];
    for i in 1..=25 {
        // Leave week 10 intentionally blank to illustrate honest offline gaps.
        if i == 10 {
            continue;
        }
        for j in 0..5 {
            let mut point = samples[j].clone();
            point["fetchedAt"] = json!(now - Duration::weeks(i));
            if let Some(wins) = point.get_mut("windows").and_then(Value::as_array_mut) {
                for (index, w) in wins.iter_mut().enumerate() {
                    w["used"] = json!(20 + (i * 17 + index as i64 * 37 + j as i64 * 21) % 78);
                }
            }
            samples.push(point)
        }
    }
    let reports: Vec<_> = (0..26)
        .filter(|i| *i != 10)
        .map(|i| {
            json!({
                "id": "amp",
                "start": now - Duration::weeks(i),
                "cost": (12 + (i * 7) % 58) as f64 + 0.45,
                "tokens": 165_432 + (i * 42_654) % 820_000,
                "orbHours": (14 + (i * 5) % 44) as f64 + 0.5,
            })
        })
        .collect();
    data::decode(
        &serde_json::to_vec(&json!({"version":1,"samples":samples,"ampReports":reports})).unwrap(),
        now,
        only,
    )
}
