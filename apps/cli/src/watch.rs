//! Opt-in quota threshold monitor (`pulsarbar --watch`) with reset-cycle deduplication,
//! zero-shell local hook execution (`--on-warn`, `--on-crit`, `--on-reset`), and
//! strictly HTTPS `--webhook` delivery.

use crate::{
    data::{Dashboard, Provider, Time},
    source::Options,
};
use chrono::Utc;
use pulsarbar_providers::process;
use serde_json::{Value, json};
use std::{
    collections::{HashMap, HashSet, VecDeque},
    fs,
    io::{self, Write},
    path::Path,
    process::Stdio,
    time::Duration,
};
use tokio::{io::AsyncWriteExt, process::Command, time};

const MAX_NOTIFIED_KEYS: usize = 256;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum WatchKind {
    Warn,
    Crit,
    Reset,
}

impl WatchKind {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Warn => "warn",
            Self::Crit => "crit",
            Self::Reset => "reset",
        }
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct WatchEvent {
    pub kind: WatchKind,
    pub provider: &'static str,
    pub provider_name: &'static str,
    pub account: usize,
    pub window: String,
    pub used_percent: f64,
    pub remaining_percent: f64,
    pub resets_at: Option<String>,
}

impl WatchEvent {
    pub fn to_json(&self, now: Time) -> Value {
        json!({
            "event": self.kind.as_str(),
            "provider": self.provider,
            "providerName": self.provider_name,
            "account": self.account,
            "window": self.window,
            "usedPercent": (self.used_percent * 10.0).round() / 10.0,
            "remainingPercent": (self.remaining_percent * 10.0).round() / 10.0,
            "resetsAt": self.resets_at,
            "timestamp": now.to_rfc3339(),
        })
    }
}

#[derive(Default)]
pub struct WatchEvaluator {
    prior: HashMap<String, (f64, Option<i64>)>,
    notified: HashSet<String>,
    notified_order: VecDeque<String>,
}

impl WatchEvaluator {
    fn mark_notified(&mut self, key: String) -> bool {
        if !self.notified.insert(key.clone()) {
            return false;
        }
        self.notified_order.push_back(key);
        while self.notified_order.len() > MAX_NOTIFIED_KEYS {
            if let Some(old) = self.notified_order.pop_front() {
                self.notified.remove(&old);
            }
        }
        true
    }

    pub fn evaluate(
        &mut self,
        board: &Dashboard,
        warn_at: u8,
        crit_at: u8,
        now: Time,
    ) -> Vec<WatchEvent> {
        let mut emitted = Vec::new();
        let warn = f64::from(warn_at);
        let crit = f64::from(crit_at.max(warn_at));

        for a in &board.accounts {
            let r = &a.reading;
            if r.stale(now) {
                continue;
            }
            let pool: Vec<&crate::data::Limit> = if r.provider == Provider::Gemini {
                let g: Vec<&crate::data::Limit> = r
                    .limits
                    .iter()
                    .filter(|w| w.name.to_ascii_lowercase().contains("gemini"))
                    .collect();
                if g.is_empty() {
                    r.limits.iter().collect()
                } else {
                    g
                }
            } else {
                r.limits.iter().collect()
            };

            for w in pool {
                let win_key = format!("{}:{}:{}", r.provider.id(), r.account, w.name);
                let reset_bucket = w.reset.map(|t| (t.timestamp() / 300) * 300);
                let prev = self.prior.insert(win_key.clone(), (w.used, reset_bucket));
                let cycle = reset_bucket.map_or_else(|| "open".into(), |b| b.to_string());

                if let Some((prev_used, prev_reset)) = prev {
                    let was_high = prev_used >= 60.0;
                    let dropped = w.used <= 15.0 && (prev_used - w.used) >= 45.0;
                    let new_cycle = matches!((prev_reset, reset_bucket), (Some(p), Some(n)) if n > p + 300);
                    if was_high && (dropped || new_cycle) {
                        let key = format!("reset:{win_key}:{cycle}");
                        if self.mark_notified(key) {
                            emitted.push(WatchEvent {
                                kind: WatchKind::Reset,
                                provider: r.provider.id(),
                                provider_name: r.provider.name(),
                                account: r.account,
                                window: w.name.clone(),
                                used_percent: w.used,
                                remaining_percent: (100.0 - w.used).clamp(0.0, 100.0),
                                resets_at: w.reset.map(|t| t.to_rfc3339()),
                            });
                        }
                    }
                }

                if w.reset.is_some_and(|t| t <= now) {
                    continue;
                }

                if w.used >= crit {
                    let key = format!("crit:{win_key}:{cycle}:{crit_at}");
                    if self.mark_notified(key) {
                        emitted.push(WatchEvent {
                            kind: WatchKind::Crit,
                            provider: r.provider.id(),
                            provider_name: r.provider.name(),
                            account: r.account,
                            window: w.name.clone(),
                            used_percent: w.used,
                            remaining_percent: (100.0 - w.used).clamp(0.0, 100.0),
                            resets_at: w.reset.map(|t| t.to_rfc3339()),
                        });
                    }
                } else if w.used >= warn {
                    let key = format!("warn:{win_key}:{cycle}:{warn_at}");
                    if self.mark_notified(key) {
                        emitted.push(WatchEvent {
                            kind: WatchKind::Warn,
                            provider: r.provider.id(),
                            provider_name: r.provider.name(),
                            account: r.account,
                            window: w.name.clone(),
                            used_percent: w.used,
                            remaining_percent: (100.0 - w.used).clamp(0.0, 100.0),
                            resets_at: w.reset.map(|t| t.to_rfc3339()),
                        });
                    }
                }
            }
        }
        emitted
    }
}

/// Validates a local hook executable: absolute, non-symlink, regular file, executable,
/// owner-owned (or root), and not group/world-writable. Never runs through `/bin/sh`.
pub fn validate_hook_executable(path: &Path) -> Result<(), String> {
    if !path.is_absolute()
        || path
            .components()
            .any(|c| c == std::path::Component::ParentDir)
    {
        return Err("Hook executable must be an absolute path without '..'.".into());
    }
    let meta = fs::symlink_metadata(path).map_err(|_| "Hook executable not found.".to_string())?;
    if meta.file_type().is_symlink() || !meta.is_file() {
        return Err("Hook executable must be a regular non-symlink file.".into());
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        let mode = meta.mode();
        let uid = meta.uid();
        let euid = unsafe { libc::geteuid() };
        if uid != euid && uid != 0 {
            return Err("Hook executable must be owned by the current user or root.".into());
        }
        if mode & 0o022 != 0 {
            return Err("Hook executable must not be group- or world-writable.".into());
        }
        if mode & 0o111 == 0 {
            return Err("Hook executable must have execute permissions (+x).".into());
        }
    }
    Ok(())
}

/// Validates an opt-in HTTPS webhook URL (rejects plaintext HTTP, embedded credentials, and control chars).
pub fn validate_webhook_url(raw: &str) -> Result<(), String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() || trimmed.len() > 2048 {
        return Err("Webhook URL must be 1–2048 characters.".into());
    }
    if trimmed.chars().any(|c| c.is_control() || c.is_whitespace()) {
        return Err("Webhook URL must not contain whitespace or control characters.".into());
    }
    let rest = trimmed
        .strip_prefix("https://")
        .ok_or_else(|| "Webhook URL must start with https://.".to_string())?;
    let authority = rest.split(['/', '?', '#']).next().unwrap_or("");
    if authority.is_empty() || authority.contains('@') {
        return Err("Webhook URL must have a valid host and must not embed credentials.".into());
    }
    Ok(())
}

async fn run_hook(exec: &Path, ev: &WatchEvent) {
    let mut cmd = Command::new(exec);
    cmd.env_clear()
        .env("PATH", "/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin")
        .env("PULSARBAR_EVENT", ev.kind.as_str())
        .env("PULSARBAR_PROVIDER", ev.provider)
        .env("PULSARBAR_PROVIDER_NAME", ev.provider_name)
        .env("PULSARBAR_ACCOUNT", ev.account.to_string())
        .env("PULSARBAR_WINDOW", &ev.window)
        .env("PULSARBAR_USED", format!("{:.1}", ev.used_percent))
        .env("PULSARBAR_REMAINING", format!("{:.1}", ev.remaining_percent))
        .env("PULSARBAR_RESETS_AT", ev.resets_at.as_deref().unwrap_or(""))
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .kill_on_drop(true);
    if let Ok(mut child) = cmd.spawn() {
        let _ = time::timeout(Duration::from_secs(10), child.wait()).await;
    }
}

async fn post_webhook(url: &str, payload: &Value) {
    let Ok(curl) = process::system_executable("curl") else {
        return;
    };
    let body = payload.to_string();
    let mut cmd = Command::new(&curl);
    cmd.args([
        "-q",
        "--silent",
        "--show-error",
        "--proto",
        "=https",
        "--proto-redir",
        "=https",
        "--max-redirs",
        "0",
        "--max-time",
        "8",
        "-X",
        "POST",
        "-H",
        "Content-Type: application/json",
        "-H",
        "User-Agent: PULSARBAR-Watch",
        "--data-binary",
        "@-",
        "--",
        url,
    ])
    .stdin(Stdio::piped())
    .stdout(Stdio::null())
    .stderr(Stdio::null())
    .kill_on_drop(true);

    if let Ok(mut child) = cmd.spawn() {
        if let Some(mut stdin) = child.stdin.take() {
            let _ = stdin.write_all(body.as_bytes()).await;
            let _ = stdin.shutdown().await;
        }
        let _ = time::timeout(Duration::from_secs(10), child.wait()).await;
    }
}

pub async fn run_watch(opts: &Options) -> Result<(), String> {
    if let Some(ref p) = opts.on_warn {
        validate_hook_executable(p)?;
    }
    if let Some(ref p) = opts.on_crit {
        validate_hook_executable(p)?;
    }
    if let Some(ref p) = opts.on_reset {
        validate_hook_executable(p)?;
    }
    if let Some(ref u) = opts.webhook {
        validate_webhook_url(u)?;
    }

    let mut evaluator = WatchEvaluator::default();
    let sleep_dur = Duration::from_secs(u64::from(opts.interval));

    loop {
        let now = Utc::now();
        let board = opts.load_fast().await.unwrap_or_default();
        let events = evaluator.evaluate(&board, opts.warn_at, opts.crit_at, now);
        for ev in events {
            let payload = ev.to_json(now);
            let line = if opts.json {
                format!("{payload}\n")
            } else {
                format!(
                    "[{}] {} · {} · {} ({:.0}% used / {:.0}% left)\n",
                    ev.kind.as_str().to_uppercase(),
                    now.format("%H:%M:%S"),
                    ev.provider_name,
                    ev.window,
                    ev.used_percent,
                    ev.remaining_percent,
                )
            };
            let _ = io::stdout().lock().write_all(line.as_bytes());
            let _ = io::stdout().lock().flush();

            let hook = match ev.kind {
                WatchKind::Warn => opts.on_warn.as_deref(),
                WatchKind::Crit => opts.on_crit.as_deref(),
                WatchKind::Reset => opts.on_reset.as_deref(),
            };
            if let Some(exec) = hook {
                run_hook(exec, &ev).await;
            }
            if let Some(ref url) = opts.webhook {
                post_webhook(url, &payload).await;
            }
        }
        if opts.once {
            break;
        }
        time::sleep(sleep_dur).await;
    }
    Ok(())
}
