use chrono::{DateTime, Datelike, Local, NaiveDate, Utc};
use clap::ValueEnum;
use pulsarbar_providers::providers;
use serde::{Deserialize, Serialize};
use serde_json::{Value, value::RawValue};
use std::{
    collections::BTreeMap,
    fs,
    io::Read,
    path::{Path, PathBuf},
};

pub type Time = DateTime<Utc>;
pub type Result<T> = std::result::Result<T, &'static str>;

#[derive(Debug, Clone, Copy, Deserialize, Serialize, ValueEnum, PartialEq, Eq, PartialOrd, Ord)]
#[serde(rename_all = "lowercase")]
pub enum Provider {
    Claude,
    Codex,
    Gemini,
    Amp,
    Grok,
}

impl Provider {
    pub fn name(self) -> &'static str {
        match self {
            Self::Claude => "Claude",
            Self::Codex => "ChatGPT / Codex",
            Self::Gemini => "Gemini / Antigravity",
            Self::Amp => "AMP Code",
            Self::Grok => "Grok",
        }
    }
    pub fn id(self) -> &'static str {
        match self {
            Self::Claude => "claude",
            Self::Codex => "codex",
            Self::Gemini => "gemini",
            Self::Amp => "amp",
            Self::Grok => "grok",
        }
    }

    // Native Swift archives used nil before multiple accounts were introduced.
    fn key(self, raw: Option<&str>) -> String {
        let index = match self {
            Self::Claude => 1,
            Self::Codex => 2,
            Self::Amp => 3,
            Self::Gemini => 4,
            Self::Grok => 5,
        };
        match raw {
            Some(s)
                if !s.is_empty()
                    && s != self.id()
                    && s != format!("00000000-0000-4000-8000-{index:012}") =>
            {
                s.to_owned()
            }
            _ => String::new(),
        }
    }
}

#[derive(Debug, Clone, Serialize)]
pub struct Limit {
    pub name: String,
    pub used: f64,
    pub reset: Option<Time>,
    pub window_seconds: Option<i64>,
    pub reset_label: Option<String>,
}
impl Limit {
    pub fn percent(&self, left: bool) -> f64 {
        if left { 100.0 - self.used } else { self.used }
    }
    pub fn expected(&self, now: Time) -> Option<f64> {
        let len = self.window_seconds?;
        let remaining = (self.reset? - now).num_seconds();
        (remaining > 0 && remaining < len).then(|| 100.0 * (1.0 - remaining as f64 / len as f64))
    }
    pub fn pace(&self, now: Time) -> Option<String> {
        let expected = self.expected(now)?;
        let delta = (self.used - expected).round() as i64;
        if self.used >= 100.0 {
            return Some("Limit reached".into());
        }
        if delta >= 10 {
            let seconds = ((100.0 - self.used) / self.used * expected / 100.0
                * self.window_seconds? as f64)
                .round() as i64;
            let projected = (now + chrono::Duration::seconds(seconds)).with_timezone(&Local);
            Some(format!(
                "{delta} pts ahead · runs out ~{}",
                projected.format("%a %-I:%M %p")
            ))
        } else if delta <= -15 && expected >= 20.0 {
            Some(format!("{} pts behind pace", -delta))
        } else {
            None
        }
    }
}

#[derive(Debug, Clone, Serialize)]
pub struct Credit {
    pub name: String,
    pub value: String,
    pub detail: Option<String>,
}
#[derive(Debug, Clone, Serialize)]
pub struct Reset {
    pub name: String,
    pub expires: Option<Time>,
}

#[derive(Debug, Clone, Serialize)]
pub struct Reading {
    pub provider: Provider,
    pub account: usize,
    pub plan: Option<String>,
    pub fetched_at: Time,
    pub limits: Vec<Limit>,
    pub credits: Vec<Credit>,
    pub reset_count: Option<u64>,
    pub resets: Vec<Reset>,
    pub live: bool,
}
impl Reading {
    pub fn title(&self) -> String {
        if self.account <= 1 {
            self.provider.name().into()
        } else {
            format!("{} · {}", self.provider.name(), self.account)
        }
    }
    pub fn stale(&self, now: Time) -> bool {
        (now - self.fetched_at).num_minutes() >= 60
    }
}

#[derive(Clone, Default, Debug, Serialize)]
pub struct Week {
    pub peaks: BTreeMap<String, f64>,
    pub cost: Option<f64>,
    pub tokens: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub orb_hours: Option<f64>,
    #[serde(default)]
    pub samples: u32,
}

#[derive(Clone, Debug, Serialize)]
pub struct Account {
    #[serde(flatten)]
    pub reading: Reading,
    pub weeks: BTreeMap<NaiveDate, Week>,
}

#[derive(Default, Clone, Debug, Serialize)]
pub struct Dashboard {
    pub accounts: Vec<Account>,
    pub notices: Vec<String>,
    #[serde(skip)]
    pub local_agents: Option<pulsarbar_providers::codex_local::LocalAgentSummary>,
}
impl Dashboard {
    pub fn set_live(&mut self, reading: Reading) {
        if let Some(old) = self
            .accounts
            .iter_mut()
            .find(|a| a.reading.provider == reading.provider && a.reading.account == 1)
        {
            old.reading = reading;
        } else {
            self.accounts.push(Account {
                reading,
                weeks: BTreeMap::new(),
            });
            self.accounts
                .sort_by_key(|a| (a.reading.provider, a.reading.account));
        }
    }
}

// Only a small, typed projection of history is eligible for output. Never print
// raw pages, account identifiers, access tokens, or arbitrary CLI error strings.
#[derive(Deserialize)]
struct Archive<'a> {
    version: u32,
    #[serde(borrow)]
    samples: Vec<&'a RawValue>,
    #[serde(borrow, rename = "ampReports", default)]
    reports: Vec<&'a RawValue>,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Sample {
    #[serde(default)]
    provider: Option<Provider>,
    #[serde(rename = "accountID", default)]
    account: Option<String>,
    #[serde(default)]
    id: Option<String>,
    #[serde(default)]
    snapshot: Option<Snapshot>,
    #[serde(default)]
    fetched_at: Value,
    #[serde(default)]
    plan: Option<String>,
    #[serde(default)]
    windows: Vec<Window>,
    #[serde(default)]
    credits: Vec<Balance>,
    #[serde(default)]
    reset_count: Option<u64>,
    #[serde(default)]
    resets: Value,
    #[serde(default)]
    manual_resets: Vec<Expiry>,
}
#[derive(Default, Deserialize)]
#[serde(rename_all = "camelCase", default)]
struct Snapshot {
    fetched_at: Value,
    plan: Option<String>,
    windows: Vec<Window>,
    credits: Vec<Balance>,
    reset_count: Option<u64>,
    resets: Value,
    manual_resets: Vec<Expiry>,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Window {
    #[serde(default)]
    title: String,
    id: Option<String>,
    #[serde(alias = "usedPercent")]
    used: f64,
    #[serde(default)]
    resets_at: Value,
    reset_description: Option<String>,
    window_ms: Option<i64>,
}
#[derive(Deserialize)]
struct Balance {
    title: String,
    #[serde(alias = "balance")]
    value: String,
    enabled: Option<bool>,
    detail: Option<String>,
    expiry: Option<String>,
    id: Option<String>,
}
#[derive(Deserialize)]
struct Expiry {
    title: String,
    #[serde(rename = "expiresAt", default)]
    expires_at: Value,
}
#[derive(Deserialize)]
struct Report {
    #[serde(alias = "accountID")]
    id: Option<String>,
    start: Value,
    #[serde(alias = "recordedCostUSD")]
    cost: Option<f64>,
    tokens: Option<u64>,
    #[serde(alias = "orbHours", alias = "includedOrbHours")]
    orb_hours: Option<f64>,
}

pub fn clean(s: &str) -> String {
    // Strip ANSI CSI (\x1b[...final) and OSC (\x1b]...BEL/ST) sequences, plus control & bidi chars.
    let mut out = String::with_capacity(s.len().min(120));
    let mut chars = s.chars().peekable();
    while let Some(c) = chars.next() {
        if c == '\x1b' {
            match chars.peek().copied() {
                Some('[') => {
                    chars.next();
                    for next in chars.by_ref() {
                        if ('@'..='~').contains(&next) {
                            break;
                        }
                    }
                }
                Some(']') => {
                    chars.next();
                    while let Some(next) = chars.next() {
                        if next == '\x07' {
                            break;
                        }
                        if next == '\x1b' && chars.peek() == Some(&'\\') {
                            chars.next();
                            break;
                        }
                    }
                }
                _ => {}
            }
            continue;
        }
        if c.is_control()
            || matches!(
                c,
                '\u{061c}' | '\u{200b}'..='\u{200f}' | '\u{2028}'..='\u{202e}'
                | '\u{2066}'..='\u{2069}' | '\u{feff}'
            )
        {
            continue;
        }
        out.push(c);
        if out.chars().count() >= 120 {
            break;
        }
    }
    out.trim().to_owned()
}
fn opt(s: Option<String>) -> Option<String> {
    s.map(|v| clean(&v)).filter(|s| !s.is_empty())
}

fn date(v: &Value) -> Option<Time> {
    // JSONEncoder defaults to seconds since Jan 1 2001. Tauri writes RFC 3339.
    let t = if let Some(n) = v.as_f64() {
        Time::from_timestamp_millis(((n + 978_307_200.0) * 1000.0).round() as i64)?
    } else {
        v.as_str()?.parse::<Time>().ok()?
    };
    (2001..=2200).contains(&t.year()).then_some(t)
}
pub fn monday(at: Time) -> NaiveDate {
    let day = at.with_timezone(&Local).date_naive();
    day - chrono::Duration::days(day.weekday().num_days_from_monday().into())
}
fn credit(c: Balance) -> Credit {
    let mut value = clean(&c.value);
    if let Some(enabled) = c.enabled {
        value += if enabled { " · On" } else { " · Off" };
    }
    let name = if matches!(c.id.as_deref(), Some("individual" | "personal")) {
        "Personal credits".into()
    } else {
        clean(&c.title)
    };
    if value.starts_with("0E-")
        && value
            .split_whitespace()
            .next()
            .and_then(|s| s.parse::<f64>().ok())
            == Some(0.0)
    {
        value = format!("0{}", value.find(' ').map(|i| &value[i..]).unwrap_or(""));
    }
    Credit {
        name,
        value,
        detail: opt(c.expiry.or_else(|| {
            c.detail
                .filter(|d| d.starts_with("Monthly spend") || d.starts_with("Expires"))
        })),
    }
}
fn reading(p: Provider, s: Snapshot, fetched: Time) -> Reading {
    let limits = s
        .windows
        .into_iter()
        .map(|w| {
            let name = clean(&w.title);
            let label = opt(w.reset_description);
            let reset = date(&w.resets_at).or_else(|| {
                let text = label.as_deref()?;
                let lower = text.to_ascii_lowercase();
                let cleaned = if lower.starts_with("next reset") || lower.starts_with("reset date") {
                    text.split_once(':')
                        .map(|(_, rest)| rest.trim())
                        .unwrap_or(text)
                } else if lower.starts_with("resets ") || lower.starts_with("reset ") {
                    text
                } else {
                    return None;
                };
                let parsed = providers::claude_reset(cleaned, fetched)?;
                date(&Value::String(parsed))
            });
            let hint = name.to_lowercase();
            let window_seconds = w
                .window_ms
                .map(|n| n / 1000)
                .filter(|n| (1..=366 * 86400).contains(n))
                .or_else(|| {
                    if hint.contains("weekly") {
                        Some(604800)
                    } else if hint.contains("5-hour") {
                        Some(18000)
                    } else {
                        None
                    }
                });
            Limit {
                name,
                used: w.used,
                reset,
                window_seconds,
                reset_label: label,
            }
        })
        .collect();
    let resets = if s.resets.is_array() {
        serde_json::from_value::<Vec<Expiry>>(s.resets.clone()).unwrap_or_default()
    } else {
        s.manual_resets
    };
    let resets: Vec<_> = resets
        .into_iter()
        .map(|e| Reset {
            name: clean(&e.title),
            expires: date(&e.expires_at),
        })
        .collect();
    let reset_count = s
        .reset_count
        .or_else(|| s.resets["available"]["count"].as_u64())
        .or_else(|| s.resets.get("none").map(|_| 0))
        .or_else(|| (!resets.is_empty()).then_some(resets.len() as u64));
    Reading {
        provider: p,
        account: 1,
        plan: opt(s.plan),
        fetched_at: fetched,
        limits,
        credits: s.credits.into_iter().map(credit).collect(),
        reset_count,
        resets,
        live: false,
    }
}
fn valid(s: &Snapshot) -> bool {
    s.windows.len() <= 128
        && s.credits.len() <= 128
        && s.manual_resets.len() <= 128
        && s.resets.as_array().is_none_or(|a| a.len() <= 128)
        && s.windows.iter().all(|w| (0.0..=100.0).contains(&w.used))
}
pub fn live(p: Provider, raw: Value) -> Result<Reading> {
    let s: Snapshot = serde_json::from_value(raw).map_err(|_| "Unexpected provider response")?;
    if !valid(&s) || (s.windows.is_empty() && s.credits.is_empty()) {
        return Err("Invalid quota");
    }
    let mut r = reading(p, s, Utc::now());
    r.live = true;
    Ok(r)
}
fn record<T: serde::de::DeserializeOwned>(raw: &RawValue) -> Option<T> {
    if raw.get().len() > 1024 * 1024 {
        return None;
    }
    serde_json::from_str(raw.get()).ok()
}

pub fn decode(bytes: &[u8], now: Time, only: Option<Provider>) -> Result<Dashboard> {
    let archive: Archive = serde_json::from_slice(bytes)
        .map_err(|_| "Cannot read usage history. Refresh PULSARBAR or check the selected file.")?;
    if archive.version != 1 {
        return Err("Unsupported history version. Update the CLI.");
    }
    let earliest = monday(now) - chrono::Duration::weeks(25);
    let mut latest = BTreeMap::new();
    let mut history = BTreeMap::<_, BTreeMap<NaiveDate, Week>>::new();
    let mut skipped = 0;
    for raw in archive.samples {
        let Some(sample) = record::<Sample>(raw) else {
            skipped += 1;
            continue;
        };
        // Early desktop samples stored the primary provider in id alone.
        let Some(p) = sample.provider.or_else(|| {
            let id = sample.id.as_deref()?;
            Provider::value_variants()
                .iter()
                .copied()
                .find(|p| p.id() == id)
        }) else {
            skipped += 1;
            continue;
        };
        if only.is_some_and(|v| v != p) {
            continue;
        }
        let (id, mut s) = match sample.snapshot {
            Some(s) => (p.key(sample.account.as_deref()), s),
            None => (
                p.key(sample.id.as_deref()),
                Snapshot {
                    fetched_at: sample.fetched_at,
                    plan: sample.plan,
                    windows: sample.windows,
                    credits: sample.credits,
                    reset_count: sample.reset_count,
                    resets: sample.resets,
                    manual_resets: sample.manual_resets,
                },
            ),
        };
        let Some(t) = date(&s.fetched_at).filter(|t| *t <= now + chrono::Duration::minutes(5))
        else {
            skipped += 1;
            continue;
        };
        if !valid(&s) || id.len() > 128 || (s.windows.is_empty() && s.credits.is_empty()) {
            skipped += 1;
            continue;
        }
        for window in &mut s.windows {
            if window.title.trim().is_empty() {
                window.title = match window.id.as_deref() {
                    Some("weekly") => "Weekly",
                    Some("session") => "Current session",
                    Some("fable") => "Fable · Weekly",
                    _ => "Limit",
                }
                .to_owned();
            }
        }
        let key = (p, id);
        if latest.len() >= 256 && !latest.contains_key(&key) {
            return Err("Too many accounts in this history file.");
        }
        let start = monday(t);
        if start >= earliest {
            let week = history
                .entry(key.clone())
                .or_default()
                .entry(start)
                .or_default();
            week.samples = week.samples.saturating_add(1);
            for w in &s.windows {
                let title = clean(&w.title);
                if week.peaks.len() >= 128 && !week.peaks.contains_key(&title) {
                    continue;
                }
                let peak = week.peaks.entry(title).or_default();
                *peak = peak.max(w.used);
            }
        }
        if latest.get(&key).is_none_or(|(prev, _)| *prev <= t) {
            latest.insert(key, (t, s));
        }
    }
    for raw in archive.reports {
        let Some(report) = record::<Report>(raw) else {
            skipped += 1;
            continue;
        };
        let key = (Provider::Amp, Provider::Amp.key(report.id.as_deref()));
        if !latest.contains_key(&key) {
            continue;
        }
        if let Some(t) = date(&report.start).filter(|t| *t <= now && monday(*t) >= earliest) {
            let entry = history
                .entry(key)
                .or_default()
                .entry(monday(t))
                .or_default();
            entry.cost = report.cost.filter(|v| v.is_finite() && *v >= 0.0);
            entry.tokens = report.tokens;
            entry.orb_hours = report.orb_hours.filter(|v| v.is_finite() && *v >= 0.0);
        }
    }
    let mut result = Dashboard::default();
    let mut extras = BTreeMap::<Provider, usize>::new();
    for (key, (fetched, s)) in latest {
        let mut r = reading(key.0, s, fetched);
        if !key.1.is_empty() {
            let n = extras.entry(key.0).or_insert(1);
            *n += 1;
            r.account = *n;
        }
        result.accounts.push(Account {
            reading: r,
            weeks: history.remove(&key).unwrap_or_default(),
        });
    }
    if skipped > 0 {
        result
            .notices
            .push(format!("Skipped {skipped} invalid readings."))
    }
    Ok(result)
}

pub fn default_path() -> Result<PathBuf> {
    let root = dirs::data_dir().ok_or("Cannot find the application data folder. Use --file.")?;
    if cfg!(target_os = "macos") {
        let primary = root.join("AI Bar").join("usage-history.json");
        if matches!(
            primary.symlink_metadata(),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound
        ) {
            let desktop = root
                .join("com.taylor.aibar.desktop")
                .join("usage-history.json");
            if desktop.symlink_metadata().is_ok() {
                return Ok(desktop);
            }
        }
        return Ok(primary);
    }
    Ok(root
        .join("com.taylor.aibar.desktop")
        .join("usage-history.json"))
}
pub fn fast_snapshot_candidates() -> Vec<PathBuf> {
    let mut out = Vec::new();
    if cfg!(target_os = "macos")
        && let Some(home) = dirs::home_dir()
    {
        out.push(
            home.join("Library")
                .join("Containers")
                .join("com.taylor.aibar.widget")
                .join("Data")
                .join("Library")
                .join("Application Support")
                .join("PULSARBAR")
                .join("widget-snapshot.json"),
        );
    }
    if let Some(root) = dirs::data_dir() {
        out.push(
            root.join("com.taylor.aibar.desktop")
                .join("latest-snapshot.json"),
        );
    }
    out
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct FastWidgetRow {
    provider: Provider,
    #[serde(default)]
    title: String,
    #[serde(default)]
    bucket_label: String,
    used_percent: f64,
    #[serde(default)]
    resets_at: Value,
    #[serde(default)]
    window_ms: Option<i64>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct FastWidgetSnapshot {
    #[serde(default)]
    rows: Vec<FastWidgetRow>,
    #[serde(default)]
    updated_at: Value,
}

/// Fast <2ms reader for tiny `widget-snapshot.json` / `latest-snapshot.json` files (~1-2 KB),
/// avoiding deserializing multi-MB 26-week archives for status bars, `--check`, and `--best`.
pub fn read_fast_snapshot(only: Option<Provider>, now: Time) -> Option<Dashboard> {
    const MAX_FAST_BYTES: u64 = 256 * 1024;
    let mut best_snap: Option<(Time, FastWidgetSnapshot)> = None;
    for candidate in fast_snapshot_candidates() {
        let Some((file, len)) =
            pulsarbar_providers::process::safe_open_readonly(&candidate, Some(MAX_FAST_BYTES))
        else {
            continue;
        };
        let mut bytes = Vec::with_capacity(len as usize);
        if file
            .take(MAX_FAST_BYTES + 1)
            .read_to_end(&mut bytes)
            .is_err()
            || bytes.len() as u64 > MAX_FAST_BYTES
        {
            continue;
        }
        let Ok(parsed) = serde_json::from_slice::<FastWidgetSnapshot>(&bytes) else {
            continue;
        };
        let Some(updated_at) = date(&parsed.updated_at) else {
            continue;
        };
        // Only trust fast snapshot if fresh enough relative to history; otherwise fall back to full archive.
        if (now - updated_at).num_minutes() > 120 || parsed.rows.is_empty() {
            continue;
        }
        if best_snap.as_ref().is_none_or(|(t, _)| updated_at > *t) {
            best_snap = Some((updated_at, parsed));
        }
    }
    let (updated_at, snap) = best_snap?;
    let mut by_provider: BTreeMap<Provider, Vec<Limit>> = BTreeMap::new();
    for row in snap.rows.into_iter().take(64) {
        if only.is_some_and(|p| p != row.provider) {
            continue;
        }
        if !row.used_percent.is_finite() || !(0.0..=100.0).contains(&row.used_percent) {
            continue;
        }
        let title = clean(&row.title);
        let bucket = clean(&row.bucket_label);
        let name = if row.provider == Provider::Gemini
            && !title.to_ascii_lowercase().contains("gemini")
        {
            format!("Claude / GPT · {}", if bucket.is_empty() { "Quota" } else { &bucket })
        } else if bucket.is_empty() {
            if title.is_empty() { "Limit".into() } else { title }
        } else if title.is_empty() {
            bucket
        } else {
            format!("{title} · {bucket}")
        };
        let lower = name.to_ascii_lowercase();
        let window_seconds = row
            .window_ms
            .map(|ms| ms / 1000)
            .filter(|s| (1..=366 * 86_400).contains(s))
            .or_else(|| {
                if lower.contains("weekly") {
                    Some(604_800)
                } else if lower.contains("5h") || lower.contains("5-hour") || lower.contains("session") {
                    Some(18_000)
                } else {
                    None
                }
            });
        by_provider.entry(row.provider).or_default().push(Limit {
            name,
            used: row.used_percent,
            reset: date(&row.resets_at),
            window_seconds,
            reset_label: None,
        });
    }
    if by_provider.is_empty() {
        return None;
    }
    let mut dash = Dashboard::default();
    for (provider, limits) in by_provider {
        dash.accounts.push(Account {
            reading: Reading {
                provider,
                account: 1,
                plan: None,
                fetched_at: updated_at,
                limits,
                credits: Vec::new(),
                reset_count: None,
                resets: Vec::new(),
                live: false,
            },
            weeks: BTreeMap::new(),
        });
    }
    Some(dash)
}

pub fn file_fingerprint(path: &Path) -> Option<(std::time::SystemTime, u64)> {
    let meta = fs::symlink_metadata(path).ok()?;
    if !meta.is_file() {
        return None;
    }
    Some((meta.modified().ok()?, meta.len()))
}

pub fn read(path: &Path, only: Option<Provider>) -> Result<Dashboard> {
    const MAX: u64 = 128 * 1024 * 1024;
    let meta = fs::symlink_metadata(path)
        .map_err(|_| "Usage history unavailable. Refresh the desktop app or use --live.")?;
    if !meta.is_file() || meta.len() > MAX {
        return Err("Select a regular usage-history.json under 128 MiB.");
    }
    let mut opts = fs::OpenOptions::new();
    opts.read(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        opts.custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK | libc::O_NOCTTY);
    }
    #[cfg(windows)]
    {
        use std::os::windows::fs::{MetadataExt, OpenOptionsExt};
        opts.custom_flags(0x0020_0000); // FILE_FLAG_OPEN_REPARSE_POINT
        if meta.file_attributes() & 0x400 != 0 {
            return Err("Cannot load a linked history file.");
        }
    }
    let file = opts
        .open(path)
        .map_err(|_| "Cannot open local usage history.")?;
    let opened = file.metadata().map_err(|_| "Cannot check usage history.")?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        if opened.nlink() != 1 || opened.uid() != unsafe { libc::geteuid() } {
            return Err("Unsafe history file owner or link count.");
        }
    }
    #[cfg(windows)]
    {
        use std::os::windows::fs::MetadataExt;
        if opened.file_attributes() & 0x400 != 0 {
            return Err("Cannot load a linked history file.");
        }
    }
    if !opened.is_file() || opened.len() > MAX {
        return Err("Expected a history file.");
    }
    let mut bytes = Vec::with_capacity((opened.len().min(MAX)) as usize);
    file.take(MAX + 1)
        .read_to_end(&mut bytes)
        .map_err(|_| "Cannot read usage history.")?;
    if bytes.len() as u64 > MAX {
        return Err("History exceeds the 128 MiB limit.");
    }
    decode(&bytes, Utc::now(), only)
}
