//! Zero-dependency, symlink-safe local scanners for Gemini CLI (`~/.gemini/tmp/*/chats/session-*.json[l]`)
//! and OpenCode (`~/.local/share/opencode/storage/message/**/*.json`).
//! Enforces `O_NOFOLLOW | O_NONBLOCK` + owner checks, strict file/line size bounds, `(mtime, size)` caching,
//! saturating token arithmetic, and zero conversation/prompt retention.

use crate::{
    claude_code::{clean_repo_name, DailyBucket, ModelStat, RepoStat, WindowStats},
    process,
};
use chrono::{DateTime, Local, Utc};
use serde::Deserialize;
use serde_json::{json, Value};
use std::{
    collections::{BTreeMap, HashMap, HashSet},
    fs,
    io::{BufRead, BufReader, Read},
    path::{Path, PathBuf},
    sync::{Arc, LazyLock, Mutex},
    time::UNIX_EPOCH,
};

const MAX_GEMINI_FILES: usize = 2_000;
const MAX_OPENCODE_FILES: usize = 4_000;
const MAX_GEMINI_JSON_BYTES: u64 = 16 * 1024 * 1024;
const MAX_OPENCODE_JSON_BYTES: u64 = 2 * 1024 * 1024;
const MAX_OPENCODE_DB_BYTES: u64 = 512 * 1024 * 1024;
const MAX_SQLITE_STDOUT_BYTES: usize = 4 * 1024 * 1024;
const MAX_LINE_BYTES: usize = 256 * 1024;

#[derive(Debug, Clone)]
struct TurnRecord {
    timestamp_secs: i64,
    session_id: String,
    repo_name: Option<String>,
    model: String,
    input_tokens: u64,
    output_tokens: u64,
    cache_read_tokens: u64,
    cache_creation_tokens: u64,
    explicit_cost_usd: Option<f64>,
}

#[derive(Debug, Clone)]
struct CachedTurns {
    mtime_secs: i64,
    mtime_nanos: u32,
    size: u64,
    records: Arc<Vec<TurnRecord>>,
}

static GEMINI_CACHE: LazyLock<Mutex<HashMap<PathBuf, CachedTurns>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));
static OPENCODE_CACHE: LazyLock<Mutex<HashMap<PathBuf, CachedTurns>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));

#[derive(Debug, Clone, PartialEq)]
pub struct ExtraAgentSummary {
    pub agent: &'static str,
    pub last_24h: WindowStats,
    pub last_7d: WindowStats,
    pub scanned_files: usize,
    pub scanned_at: DateTime<Utc>,
}

impl ExtraAgentSummary {
    pub fn has_activity(&self) -> bool {
        self.last_7d.messages > 0 && self.last_7d.total_tokens() > 0
    }

    pub fn to_json(&self) -> Value {
        self.to_json_with_repos(true)
    }

    pub fn to_json_with_repos(&self, include_repos: bool) -> Value {
        json!({
            "agent": self.agent,
            "hasActivity": self.has_activity(),
            "last24h": self.last_24h.to_json_with_repos(include_repos),
            "last7d": self.last_7d.to_json_with_repos(include_repos),
            "scannedFiles": self.scanned_files,
            "scannedAt": self.scanned_at.to_rfc3339()
        })
    }
}

// ---------------------------------------------------------------------------
// Gemini CLI (~/.gemini/tmp/<project>/chats/session-*.json[l])
// ---------------------------------------------------------------------------

#[derive(Deserialize)]
struct RawGeminiTokens {
    #[serde(default)]
    input: u64,
    #[serde(default)]
    output: u64,
    #[serde(default)]
    cached: u64,
    #[serde(rename = "cacheRead", default)]
    cache_read: u64,
    #[serde(default)]
    thoughts: u64,
    #[serde(default)]
    thought: u64,
}

#[derive(Deserialize)]
struct RawGeminiMessage<'a> {
    #[serde(default)]
    id: Option<&'a str>,
    #[serde(rename = "type", default)]
    kind: Option<&'a str>,
    #[serde(default)]
    role: Option<&'a str>,
    #[serde(default)]
    timestamp: Option<&'a str>,
    #[serde(default)]
    model: Option<&'a str>,
    #[serde(default)]
    tokens: Option<RawGeminiTokens>,
    #[serde(rename = "sessionId", default)]
    session_id: Option<&'a str>,
    #[serde(default)]
    cwd: Option<&'a str>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct RawGeminiSessionFile<'a> {
    #[serde(default)]
    session_id: Option<&'a str>,
    #[serde(default)]
    start_time: Option<&'a str>,
    #[serde(default)]
    cwd: Option<&'a str>,
    #[serde(default)]
    project_root: Option<&'a str>,
    #[serde(borrow, default)]
    messages: Vec<RawGeminiMessage<'a>>,
}

pub fn default_gemini_cli_dir() -> Option<PathBuf> {
    Some(dirs::home_dir()?.join(".gemini").join("tmp"))
}

pub fn scan_gemini_cli_default(now: DateTime<Utc>) -> Option<ExtraAgentSummary> {
    let dir = default_gemini_cli_dir()?;
    scan_gemini_cli_directory(&dir, now)
}

pub fn scan_gemini_cli_directory(root: &Path, now: DateTime<Utc>) -> Option<ExtraAgentSummary> {
    let (records, scanned_files) = scan_gemini_records(root, now, 7)?;
    let cutoff_24h = now.timestamp() - 86_400;
    let recs_24h: Vec<&TurnRecord> = records
        .iter()
        .filter(|r| r.timestamp_secs >= cutoff_24h)
        .collect();
    let recs_7d: Vec<&TurnRecord> = records.iter().collect();
    Some(ExtraAgentSummary {
        agent: "gemini-cli",
        last_24h: aggregate(&recs_24h, AgentPricing::Gemini),
        last_7d: aggregate(&recs_7d, AgentPricing::Gemini),
        scanned_files,
        scanned_at: now,
    })
}

pub fn scan_gemini_cli_period(
    root: &Path,
    now: DateTime<Utc>,
    days: u32,
) -> Option<(WindowStats, Vec<DailyBucket>, usize)> {
    let clamped = days.clamp(1, 30);
    let (records, scanned_files) = scan_gemini_records(root, now, clamped)?;
    let refs: Vec<&TurnRecord> = records.iter().collect();
    let stats = aggregate(&refs, AgentPricing::Gemini);
    let daily = build_daily_buckets(&records, AgentPricing::Gemini);
    Some((stats, daily, scanned_files))
}

fn scan_gemini_records(
    root: &Path,
    now: DateTime<Utc>,
    days: u32,
) -> Option<(Vec<TurnRecord>, usize)> {
    let meta = fs::symlink_metadata(root).ok()?;
    if meta.file_type().is_symlink() || !meta.is_dir() {
        return None;
    }
    let cutoff = now.timestamp() - i64::from(days) * 86_400;
    let mut candidates: Vec<(PathBuf, i64, u32, u64)> = Vec::new();
    collect_gemini_files(root, cutoff - 3600, &mut candidates, 0);
    if candidates.is_empty() {
        return Some((Vec::new(), 0));
    }

    let mut active: HashSet<PathBuf> = HashSet::with_capacity(candidates.len());
    let mut records: Vec<TurnRecord> = Vec::new();
    for (path, mtime_secs, mtime_nanos, size) in &candidates {
        active.insert(path.clone());
        let file_recs = gemini_records_for_file(path, *mtime_secs, *mtime_nanos, *size);
        for r in file_recs.iter() {
            if r.timestamp_secs >= cutoff && r.timestamp_secs <= now.timestamp() + 300 {
                records.push(r.clone());
            }
        }
    }

    if let Ok(mut guard) = GEMINI_CACHE.lock() {
        if guard.len() > active.len() + 256 {
            guard.retain(|k, _| active.contains(k));
        }
    }
    Some((records, candidates.len()))
}

fn collect_gemini_files(
    dir: &Path,
    min_mtime_secs: i64,
    out: &mut Vec<(PathBuf, i64, u32, u64)>,
    depth: usize,
) {
    if depth > 4 || out.len() >= MAX_GEMINI_FILES {
        return;
    }
    let Ok(entries) = fs::read_dir(dir) else {
        return;
    };
    for entry in entries.flatten() {
        if out.len() >= MAX_GEMINI_FILES {
            break;
        }
        let path = entry.path();
        let Ok(meta) = fs::symlink_metadata(&path) else {
            continue;
        };
        if meta.file_type().is_symlink() {
            continue;
        }
        if meta.is_dir() {
            collect_gemini_files(&path, min_mtime_secs, out, depth + 1);
            continue;
        }
        if !meta.is_file() {
            continue;
        }
        let Some(fname) = path.file_name().and_then(|s| s.to_str()) else {
            continue;
        };
        let is_session = fname.starts_with("session-")
            && (fname.ends_with(".json") || fname.ends_with(".jsonl"));
        if !is_session {
            continue;
        }
        let in_chats = path
            .parent()
            .and_then(|p| p.file_name())
            .and_then(|n| n.to_str())
            == Some("chats");
        if !in_chats {
            continue;
        }
        let Ok(modified) = meta.modified() else {
            continue;
        };
        let Ok(dur) = modified.duration_since(UNIX_EPOCH) else {
            continue;
        };
        let mtime_secs = dur.as_secs() as i64;
        if mtime_secs < min_mtime_secs {
            continue;
        }
        out.push((path, mtime_secs, dur.subsec_nanos(), meta.len()));
    }
}

fn gemini_records_for_file(
    path: &Path,
    mtime_secs: i64,
    mtime_nanos: u32,
    size: u64,
) -> Arc<Vec<TurnRecord>> {
    if let Ok(guard) = GEMINI_CACHE.lock() {
        if let Some(hit) = guard.get(path) {
            if hit.mtime_secs == mtime_secs && hit.mtime_nanos == mtime_nanos && hit.size == size {
                return Arc::clone(&hit.records);
            }
        }
    }
    let parsed = Arc::new(parse_gemini_file(path, mtime_secs));
    if let Ok(mut guard) = GEMINI_CACHE.lock() {
        guard.insert(
            path.to_path_buf(),
            CachedTurns {
                mtime_secs,
                mtime_nanos,
                size,
                records: Arc::clone(&parsed),
            },
        );
    }
    parsed
}

fn is_hex_hash(name: &str) -> bool {
    name.len() >= 16 && name.bytes().all(|b| b.is_ascii_hexdigit())
}

fn gemini_fallback_repo(path: &Path) -> Option<String> {
    // ~/.gemini/tmp/<project>/chats/session-*.json
    let parent = path.parent()?.parent()?.file_name()?.to_str()?;
    if is_hex_hash(parent) {
        None
    } else {
        clean_repo_name(Some(parent))
    }
}

fn parse_gemini_file(path: &Path, fallback_ts: i64) -> Vec<TurnRecord> {
    let is_jsonl = path
        .extension()
        .and_then(|s| s.to_str())
        .is_some_and(|e| e.eq_ignore_ascii_case("jsonl"));
    let limit = if is_jsonl {
        None
    } else {
        Some(MAX_GEMINI_JSON_BYTES)
    };
    let Some((file, file_size)) = process::safe_open_readonly(path, limit) else {
        return Vec::new();
    };
    let default_sid = path
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("gemini-session")
        .to_string();
    let fallback_repo = gemini_fallback_repo(path);

    if is_jsonl {
        let mut reader = BufReader::with_capacity(32 * 1024, file);
        let mut buf = Vec::with_capacity(4096);
        let mut seen_ids: HashSet<String> = HashSet::new();
        let mut out = Vec::new();
        let mut session_id = default_sid;
        let mut repo = fallback_repo;
        loop {
            buf.clear();
            let mut total = 0usize;
            loop {
                let avail = match reader.fill_buf() {
                    Ok([]) => break,
                    Ok(a) => a,
                    Err(_) => return out,
                };
                if let Some(pos) = avail.iter().position(|&b| b == b'\n') {
                    let take = (pos + 1).min(MAX_LINE_BYTES.saturating_sub(buf.len()));
                    buf.extend_from_slice(&avail[..take]);
                    let consumed = pos + 1;
                    total += consumed;
                    reader.consume(consumed);
                    break;
                }
                let take = avail.len().min(MAX_LINE_BYTES.saturating_sub(buf.len()));
                buf.extend_from_slice(&avail[..take]);
                let consumed = avail.len();
                total += consumed;
                reader.consume(consumed);
            }
            if total == 0 {
                break;
            }
            if total > MAX_LINE_BYTES || buf.len() < 16 {
                continue;
            }
            let Ok(line) = std::str::from_utf8(&buf) else {
                continue;
            };
            if !line.contains("tokens") && !line.contains("sessionId") && !line.contains("cwd") {
                continue;
            }
            let Ok(msg) = serde_json::from_str::<RawGeminiMessage>(line) else {
                continue;
            };
            if let Some(sid) = msg.session_id.filter(|s| !s.is_empty()) {
                session_id = sid.to_string();
            }
            if let Some(r) = clean_repo_name(msg.cwd) {
                repo = Some(r);
            }
            if let Some(rec) = gemini_msg_to_record(
                &msg,
                &session_id,
                repo.as_deref(),
                fallback_ts,
                &mut seen_ids,
            ) {
                out.push(rec);
            }
        }
        return out;
    }

    if file_size == 0 || file_size > MAX_GEMINI_JSON_BYTES {
        return Vec::new();
    }
    let mut raw = String::with_capacity(file_size.min(1024 * 1024) as usize);
    if file.take(MAX_GEMINI_JSON_BYTES).read_to_string(&mut raw).is_err() {
        return Vec::new();
    }
    let Ok(parsed) = serde_json::from_str::<RawGeminiSessionFile>(&raw) else {
        return Vec::new();
    };
    let sid = parsed
        .session_id
        .filter(|s| !s.is_empty())
        .map(str::to_string)
        .unwrap_or(default_sid);
    let session_ts = parsed
        .start_time
        .and_then(|s| DateTime::parse_from_rfc3339(s).ok())
        .map(|d| d.timestamp())
        .unwrap_or(fallback_ts);
    let repo = clean_repo_name(parsed.cwd.or(parsed.project_root)).or(fallback_repo);
    let mut seen_ids = HashSet::new();
    let mut out = Vec::new();
    for msg in &parsed.messages {
        if let Some(rec) =
            gemini_msg_to_record(msg, &sid, repo.as_deref(), session_ts, &mut seen_ids)
        {
            out.push(rec);
        }
    }
    out
}

fn gemini_msg_to_record(
    msg: &RawGeminiMessage<'_>,
    session_id: &str,
    repo_name: Option<&str>,
    fallback_ts: i64,
    seen_ids: &mut HashSet<String>,
) -> Option<TurnRecord> {
    if let Some(kind) = msg.kind.or(msg.role) {
        if kind.eq_ignore_ascii_case("user") || kind.eq_ignore_ascii_case("system") {
            return None;
        }
    }
    let tok = msg.tokens.as_ref()?;
    let cached = tok.cached.max(tok.cache_read);
    let uncached_input = tok.input.saturating_sub(cached);
    let thoughts = tok.thoughts.max(tok.thought);
    let output = tok.output.saturating_add(thoughts);
    if uncached_input
        .saturating_add(cached)
        .saturating_add(output)
        == 0
    {
        return None;
    }
    if let Some(id) = msg.id.filter(|s| !s.is_empty()) {
        if !seen_ids.insert(id.to_string()) {
            return None;
        }
    }
    let ts = msg
        .timestamp
        .and_then(|s| DateTime::parse_from_rfc3339(s).ok())
        .map(|d| d.timestamp())
        .unwrap_or(fallback_ts);
    let model = msg
        .model
        .filter(|s| !s.is_empty())
        .unwrap_or("gemini-2.5-pro")
        .to_string();
    Some(TurnRecord {
        timestamp_secs: ts,
        session_id: session_id.to_string(),
        repo_name: clean_repo_name(msg.cwd).or_else(|| repo_name.map(str::to_string)),
        model,
        input_tokens: uncached_input,
        output_tokens: output,
        cache_read_tokens: cached,
        cache_creation_tokens: 0,
        explicit_cost_usd: None,
    })
}

// ---------------------------------------------------------------------------
// OpenCode (~/.local/share/opencode/storage/message/**/*.json)
// ---------------------------------------------------------------------------

#[derive(Deserialize)]
struct RawOpenCodeCache {
    #[serde(default)]
    read: u64,
    #[serde(default)]
    write: u64,
}

#[derive(Deserialize)]
struct RawOpenCodeTokens {
    #[serde(default)]
    input: u64,
    #[serde(default)]
    output: u64,
    #[serde(default)]
    reasoning: u64,
    #[serde(default)]
    cache: Option<RawOpenCodeCache>,
}

#[derive(Deserialize)]
struct RawOpenCodeTime {
    #[serde(default)]
    created: Option<Value>,
    #[serde(default)]
    completed: Option<Value>,
}

#[derive(Deserialize)]
struct RawOpenCodePath<'a> {
    #[serde(default)]
    cwd: Option<&'a str>,
    #[serde(default)]
    root: Option<&'a str>,
}

#[derive(Deserialize)]
struct RawOpenCodeMessage<'a> {
    #[serde(default)]
    role: Option<&'a str>,
    #[serde(rename = "sessionID", alias = "sessionId", default)]
    session_id: Option<&'a str>,
    #[serde(rename = "modelID", alias = "model", default)]
    model_id: Option<&'a str>,
    #[serde(default)]
    tokens: Option<RawOpenCodeTokens>,
    #[serde(default)]
    cost: Option<f64>,
    #[serde(default)]
    time: Option<RawOpenCodeTime>,
    #[serde(borrow, default)]
    path: Option<RawOpenCodePath<'a>>,
}

pub fn default_opencode_dir() -> Option<PathBuf> {
    let mut candidates = Vec::new();
    if let Some(xdg) = std::env::var_os("XDG_DATA_HOME").filter(|s| !s.is_empty()) {
        candidates.push(PathBuf::from(xdg).join("opencode"));
    }
    if let Some(home) = dirs::home_dir() {
        candidates.push(home.join(".local").join("share").join("opencode"));
    }
    if let Some(local) = dirs::data_local_dir() {
        candidates.push(local.join("opencode"));
    }
    for base in &candidates {
        if base.join("opencode.db").is_file() || base.join("storage").join("message").is_dir() {
            return Some(base.clone());
        }
    }
    candidates.into_iter().next()
}

pub fn scan_opencode_default(now: DateTime<Utc>) -> Option<ExtraAgentSummary> {
    let dir = default_opencode_dir()?;
    scan_opencode_directory(&dir, now)
}

pub fn scan_opencode_directory(root: &Path, now: DateTime<Utc>) -> Option<ExtraAgentSummary> {
    let (records, scanned_files) = scan_opencode_records(root, now, 7)?;
    let cutoff_24h = now.timestamp() - 86_400;
    let recs_24h: Vec<&TurnRecord> = records
        .iter()
        .filter(|r| r.timestamp_secs >= cutoff_24h)
        .collect();
    let recs_7d: Vec<&TurnRecord> = records.iter().collect();
    Some(ExtraAgentSummary {
        agent: "opencode",
        last_24h: aggregate(&recs_24h, AgentPricing::Generic),
        last_7d: aggregate(&recs_7d, AgentPricing::Generic),
        scanned_files,
        scanned_at: now,
    })
}

pub fn scan_opencode_period(
    root: &Path,
    now: DateTime<Utc>,
    days: u32,
) -> Option<(WindowStats, Vec<DailyBucket>, usize)> {
    let clamped = days.clamp(1, 30);
    let (records, scanned_files) = scan_opencode_records(root, now, clamped)?;
    let refs: Vec<&TurnRecord> = records.iter().collect();
    let stats = aggregate(&refs, AgentPricing::Generic);
    let daily = build_daily_buckets(&records, AgentPricing::Generic);
    Some((stats, daily, scanned_files))
}

fn scan_opencode_records(
    root: &Path,
    now: DateTime<Utc>,
    days: u32,
) -> Option<(Vec<TurnRecord>, usize)> {
    let meta = fs::symlink_metadata(root).ok()?;
    if meta.file_type().is_symlink() || !meta.is_dir() {
        return None;
    }
    let cutoff = now.timestamp() - i64::from(days) * 86_400;
    let mut records: Vec<TurnRecord> = Vec::new();
    let mut scanned_count = 0usize;

    // 1. OpenCode v2 SQLite database (`opencode.db`) if present under `root` (or grandparent when `root` is `storage/message`).
    let db_path = if root.join("opencode.db").exists() {
        Some(root.join("opencode.db"))
    } else if root.file_name().and_then(|s| s.to_str()) == Some("message") {
        root.parent()
            .and_then(|p| p.parent())
            .map(|p| p.join("opencode.db"))
            .filter(|p| p.exists())
    } else {
        None
    };
    if let Some(db) = db_path {
        let db_recs = scan_opencode_sqlite(&db, cutoff, now.timestamp() + 300);
        if !db_recs.is_empty() {
            scanned_count += 1;
            records.extend(db_recs);
        }
    }

    // 2. OpenCode legacy/JSON message storage (`storage/message/**/*.json` or directly under `root`).
    let msg_root = if root.join("storage").join("message").is_dir() {
        root.join("storage").join("message")
    } else {
        root.to_path_buf()
    };
    let mut candidates: Vec<(PathBuf, i64, u32, u64)> = Vec::new();
    collect_opencode_files(&msg_root, cutoff - 3600, &mut candidates, 0);

    if !candidates.is_empty() {
        scanned_count += candidates.len();
        let mut active: HashSet<PathBuf> = HashSet::with_capacity(candidates.len());
        for (path, mtime_secs, mtime_nanos, size) in &candidates {
            active.insert(path.clone());
            let file_recs = opencode_records_for_file(path, *mtime_secs, *mtime_nanos, *size);
            for r in file_recs.iter() {
                if r.timestamp_secs >= cutoff && r.timestamp_secs <= now.timestamp() + 300 {
                    records.push(r.clone());
                }
            }
        }
        if let Ok(mut guard) = OPENCODE_CACHE.lock() {
            if guard.len() > active.len() + 256 {
                guard.retain(|k, _| active.contains(k));
            }
        }
    }
    Some((records, scanned_count))
}

#[derive(Deserialize)]
struct RawSqliteRow {
    #[serde(default)]
    session_id: Option<String>,
    #[serde(default)]
    time_created: Option<Value>,
    #[serde(default)]
    data: Option<String>,
    #[serde(default)]
    directory: Option<String>,
}

fn file_mtime_size(path: &Path) -> Option<(i64, u32, u64)> {
    let meta = fs::symlink_metadata(path).ok()?;
    if meta.file_type().is_symlink() || !meta.is_file() {
        return None;
    }
    let dur = meta.modified().ok()?.duration_since(UNIX_EPOCH).ok()?;
    Some((dur.as_secs() as i64, dur.subsec_nanos(), meta.len()))
}

fn scan_opencode_sqlite(db_path: &Path, cutoff_secs: i64, max_secs: i64) -> Vec<TurnRecord> {
    // Reject symlinks, FIFOs, foreign-owned files, or oversized DBs before touching sqlite3.
    let Some((_file, db_size)) = process::safe_open_readonly(db_path, Some(MAX_OPENCODE_DB_BYTES))
    else {
        return Vec::new();
    };
    let Some((db_mtime, db_nanos, _)) = file_mtime_size(db_path) else {
        return Vec::new();
    };
    let wal_path = PathBuf::from(format!("{}-wal", db_path.display()));
    let (wal_mtime, wal_size) = file_mtime_size(&wal_path)
        .map(|(m, _, s)| (m, s))
        .unwrap_or((0, 0));
    let cache_mtime = db_mtime.max(wal_mtime);
    let cache_size = db_size.saturating_add(wal_size);

    if let Ok(guard) = OPENCODE_CACHE.lock() {
        if let Some(hit) = guard.get(db_path) {
            if hit.mtime_secs == cache_mtime
                && hit.mtime_nanos == db_nanos
                && hit.size == cache_size
            {
                return hit
                    .records
                    .iter()
                    .filter(|r| r.timestamp_secs >= cutoff_secs && r.timestamp_secs <= max_secs)
                    .cloned()
                    .collect();
            }
        }
    }

    let Ok(sqlite3) = process::system_executable("sqlite3") else {
        return Vec::new();
    };
    let Some(db_str) = db_path.to_str() else {
        return Vec::new();
    };
    // Always query the trailing 30d window so cache stays valid across 7d and 30d callers.
    let query_cutoff_ms = (max_secs.saturating_sub(31 * 86_400)).max(0).saturating_mul(1000);
    let sql = format!(
        "SELECT m.session_id, m.time_created, m.data, COALESCE(s.directory, '') AS directory \
         FROM message m LEFT JOIN session s ON s.id = m.session_id \
         WHERE m.time_created >= {query_cutoff_ms} \
         ORDER BY m.time_created DESC LIMIT 20000;"
    );
    let mut child = match std::process::Command::new(&sqlite3)
        .args(["-readonly", "-json", "-cmd", ".timeout 1000", db_str, &sql])
        .stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::piped())
        .stderr(std::process::Stdio::null())
        .spawn()
    {
        Ok(c) => c,
        Err(_) => return Vec::new(),
    };
    let mut stdout_buf = Vec::new();
    if let Some(stdout) = child.stdout.take() {
        let _ = stdout
            .take(MAX_SQLITE_STDOUT_BYTES as u64 + 1)
            .read_to_end(&mut stdout_buf);
    }
    let _ = child.wait();
    if stdout_buf.is_empty() || stdout_buf.len() > MAX_SQLITE_STDOUT_BYTES {
        return Vec::new();
    }
    let Ok(rows) = serde_json::from_slice::<Vec<RawSqliteRow>>(&stdout_buf) else {
        return Vec::new();
    };
    let mut all_recs = Vec::new();
    for row in rows {
        let Some(ref blob) = row.data else { continue };
        let fallback_ts = parse_flexible_timestamp(row.time_created.as_ref()).unwrap_or(cache_mtime);
        if let Some(rec) = parse_opencode_json_blob(
            blob,
            row.session_id.as_deref(),
            row.directory.as_deref(),
            fallback_ts,
        ) {
            all_recs.push(rec);
        }
    }
    let arc = Arc::new(all_recs);
    if let Ok(mut guard) = OPENCODE_CACHE.lock() {
        guard.insert(
            db_path.to_path_buf(),
            CachedTurns {
                mtime_secs: cache_mtime,
                mtime_nanos: db_nanos,
                size: cache_size,
                records: Arc::clone(&arc),
            },
        );
    }
    arc.iter()
        .filter(|r| r.timestamp_secs >= cutoff_secs && r.timestamp_secs <= max_secs)
        .cloned()
        .collect()
}

fn collect_opencode_files(
    dir: &Path,
    min_mtime_secs: i64,
    out: &mut Vec<(PathBuf, i64, u32, u64)>,
    depth: usize,
) {
    if depth > 4 || out.len() >= MAX_OPENCODE_FILES {
        return;
    }
    let Ok(entries) = fs::read_dir(dir) else {
        return;
    };
    for entry in entries.flatten() {
        if out.len() >= MAX_OPENCODE_FILES {
            break;
        }
        let path = entry.path();
        let Ok(meta) = fs::symlink_metadata(&path) else {
            continue;
        };
        if meta.file_type().is_symlink() {
            continue;
        }
        if meta.is_dir() {
            collect_opencode_files(&path, min_mtime_secs, out, depth + 1);
            continue;
        }
        if !meta.is_file() {
            continue;
        }
        let is_json = path
            .extension()
            .and_then(|s| s.to_str())
            .is_some_and(|e| e.eq_ignore_ascii_case("json"));
        if !is_json {
            continue;
        }
        let Ok(modified) = meta.modified() else {
            continue;
        };
        let Ok(dur) = modified.duration_since(UNIX_EPOCH) else {
            continue;
        };
        let mtime_secs = dur.as_secs() as i64;
        if mtime_secs < min_mtime_secs {
            continue;
        }
        out.push((path, mtime_secs, dur.subsec_nanos(), meta.len()));
    }
}

fn opencode_records_for_file(
    path: &Path,
    mtime_secs: i64,
    mtime_nanos: u32,
    size: u64,
) -> Arc<Vec<TurnRecord>> {
    if let Ok(guard) = OPENCODE_CACHE.lock() {
        if let Some(hit) = guard.get(path) {
            if hit.mtime_secs == mtime_secs && hit.mtime_nanos == mtime_nanos && hit.size == size {
                return Arc::clone(&hit.records);
            }
        }
    }
    let parsed = Arc::new(parse_opencode_file(path, mtime_secs));
    if let Ok(mut guard) = OPENCODE_CACHE.lock() {
        guard.insert(
            path.to_path_buf(),
            CachedTurns {
                mtime_secs,
                mtime_nanos,
                size,
                records: Arc::clone(&parsed),
            },
        );
    }
    parsed
}

fn parse_flexible_timestamp(val: Option<&Value>) -> Option<i64> {
    match val? {
        Value::Number(n) => {
            let v = n.as_i64().or_else(|| n.as_f64().map(|f| f as i64))?;
            if v > 10_000_000_000 {
                Some(v / 1000)
            } else if v > 0 {
                Some(v)
            } else {
                None
            }
        }
        Value::String(s) => DateTime::parse_from_rfc3339(s).ok().map(|d| d.timestamp()),
        _ => None,
    }
}

fn parse_opencode_json_blob(
    raw: &str,
    fallback_sid: Option<&str>,
    fallback_cwd: Option<&str>,
    fallback_ts: i64,
) -> Option<TurnRecord> {
    if !raw.contains("\"tokens\"") {
        return None;
    }
    let msg = serde_json::from_str::<RawOpenCodeMessage>(raw).ok()?;
    if let Some(role) = msg.role {
        if !role.eq_ignore_ascii_case("assistant") {
            return None;
        }
    }
    let tok = msg.tokens?;
    let cache_read = tok.cache.as_ref().map_or(0, |c| c.read);
    let cache_write = tok.cache.as_ref().map_or(0, |c| c.write);
    let output = tok.output.saturating_add(tok.reasoning);
    let total = tok
        .input
        .saturating_add(output)
        .saturating_add(cache_read)
        .saturating_add(cache_write);
    if total == 0 {
        return None;
    }
    let ts = msg
        .time
        .as_ref()
        .and_then(|t| {
            parse_flexible_timestamp(t.completed.as_ref())
                .or_else(|| parse_flexible_timestamp(t.created.as_ref()))
        })
        .unwrap_or(fallback_ts);
    let sid = msg
        .session_id
        .filter(|s| !s.is_empty())
        .or_else(|| fallback_sid.filter(|s| !s.is_empty()))
        .unwrap_or("opencode")
        .to_string();
    let repo = msg
        .path
        .as_ref()
        .and_then(|p| clean_repo_name(p.cwd.or(p.root)))
        .or_else(|| clean_repo_name(fallback_cwd));
    let model = msg
        .model_id
        .filter(|s| !s.is_empty())
        .unwrap_or("opencode")
        .to_string();
    let explicit_cost = msg
        .cost
        .filter(|c| c.is_finite() && *c >= 0.0 && *c <= 10_000.0);
    Some(TurnRecord {
        timestamp_secs: ts,
        session_id: sid,
        repo_name: repo,
        model,
        input_tokens: tok.input,
        output_tokens: output,
        cache_read_tokens: cache_read,
        cache_creation_tokens: cache_write,
        explicit_cost_usd: explicit_cost,
    })
}

fn parse_opencode_file(path: &Path, fallback_ts: i64) -> Vec<TurnRecord> {
    let Some((file, file_size)) =
        process::safe_open_readonly(path, Some(MAX_OPENCODE_JSON_BYTES))
    else {
        return Vec::new();
    };
    if file_size == 0 || file_size > MAX_OPENCODE_JSON_BYTES {
        return Vec::new();
    }
    let mut raw = String::with_capacity(file_size.min(64 * 1024) as usize);
    if file
        .take(MAX_OPENCODE_JSON_BYTES)
        .read_to_string(&mut raw)
        .is_err()
    {
        return Vec::new();
    }
    let parent_sid = path.parent().and_then(|p| p.file_name()).and_then(|s| s.to_str());
    parse_opencode_json_blob(&raw, parent_sid, None, fallback_ts)
        .into_iter()
        .collect()
}

// ---------------------------------------------------------------------------
// Shared Aggregation & Pricing
// ---------------------------------------------------------------------------

#[derive(Clone, Copy)]
enum AgentPricing {
    Gemini,
    Generic,
}

fn estimate_cost(rec: &TurnRecord, pricing: AgentPricing) -> f64 {
    if let Some(c) = rec.explicit_cost_usd {
        return c;
    }
    let m = rec.model.to_lowercase();
    let (in_rate, out_rate, cache_read_rate, cache_write_rate) = match pricing {
        AgentPricing::Gemini => {
            if m.contains("flash-lite") {
                (0.075, 0.30, 0.02, 0.075)
            } else if m.contains("flash") {
                (0.15, 0.60, 0.0375, 0.15)
            } else if m.contains("3.") || m.contains("gemini-3") {
                (2.00, 12.00, 0.50, 2.00)
            } else {
                // Gemini 2.5 Pro default
                (1.25, 10.00, 0.31, 1.25)
            }
        }
        AgentPricing::Generic => {
            if m.contains("opus") {
                (5.00, 25.00, 0.50, 6.25)
            } else if m.contains("sonnet") {
                (3.00, 15.00, 0.30, 3.75)
            } else if m.contains("haiku") {
                (1.00, 5.00, 0.10, 1.25)
            } else if m.contains("flash") {
                (0.15, 0.60, 0.0375, 0.15)
            } else if m.contains("gemini") {
                (1.25, 10.00, 0.31, 1.25)
            } else if m.contains("mini") || m.contains("nano") {
                (0.40, 1.60, 0.10, 0.40)
            } else {
                (2.50, 10.00, 0.25, 2.50)
            }
        }
    };
    (rec.input_tokens as f64 * in_rate
        + rec.output_tokens as f64 * out_rate
        + rec.cache_read_tokens as f64 * cache_read_rate
        + rec.cache_creation_tokens as f64 * cache_write_rate)
        / 1_000_000.0
}

fn short_model_name(raw: &str) -> String {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return "Unknown".into();
    }
    let clean: String = trimmed
        .chars()
        .filter(|c| !c.is_control())
        .take(40)
        .collect();
    if clean.starts_with("gemini-") {
        clean
            .split('-')
            .take(3)
            .map(|part| {
                let mut chs = part.chars();
                match chs.next() {
                    Some(c) => format!("{}{}", c.to_uppercase(), chs.as_str()),
                    None => String::new(),
                }
            })
            .collect::<Vec<_>>()
            .join(" ")
    } else {
        clean
    }
}

fn aggregate(records: &[&TurnRecord], pricing: AgentPricing) -> WindowStats {
    if records.is_empty() {
        return WindowStats::empty();
    }
    let mut sessions: HashSet<&str> = HashSet::new();
    let mut total_in = 0u64;
    let mut total_out = 0u64;
    let mut total_read = 0u64;
    let mut total_create = 0u64;
    let mut total_cost = 0.0;
    let mut by_model: HashMap<&str, ModelStat> = HashMap::new();
    let mut by_repo: HashMap<&str, (HashSet<&str>, u64, f64)> = HashMap::new();

    for r in records {
        sessions.insert(&r.session_id);
        total_in = total_in.saturating_add(r.input_tokens);
        total_out = total_out.saturating_add(r.output_tokens);
        total_read = total_read.saturating_add(r.cache_read_tokens);
        total_create = total_create.saturating_add(r.cache_creation_tokens);
        let cost = estimate_cost(r, pricing);
        total_cost += cost;

        let entry = by_model.entry(&r.model).or_insert_with(|| ModelStat {
            model: r.model.clone(),
            display_name: short_model_name(&r.model),
            messages: 0,
            input_tokens: 0,
            output_tokens: 0,
            cache_read_tokens: 0,
            cache_creation_tokens: 0,
            estimated_api_usd: 0.0,
        });
        entry.messages += 1;
        entry.input_tokens = entry.input_tokens.saturating_add(r.input_tokens);
        entry.output_tokens = entry.output_tokens.saturating_add(r.output_tokens);
        entry.cache_read_tokens = entry.cache_read_tokens.saturating_add(r.cache_read_tokens);
        entry.cache_creation_tokens = entry
            .cache_creation_tokens
            .saturating_add(r.cache_creation_tokens);
        entry.estimated_api_usd += cost;

        if let Some(ref repo) = r.repo_name {
            let tok = r
                .input_tokens
                .saturating_add(r.output_tokens)
                .saturating_add(r.cache_read_tokens)
                .saturating_add(r.cache_creation_tokens);
            let e = by_repo
                .entry(repo.as_str())
                .or_insert_with(|| (HashSet::new(), 0, 0.0));
            e.0.insert(&r.session_id);
            e.1 = e.1.saturating_add(tok);
            e.2 += cost;
        }
    }

    let mut models: Vec<ModelStat> = by_model.into_values().collect();
    models.sort_by(|a, b| {
        b.estimated_api_usd
            .total_cmp(&a.estimated_api_usd)
            .then_with(|| b.total_tokens().cmp(&a.total_tokens()))
    });

    let mut repos: Vec<RepoStat> = by_repo
        .into_iter()
        .map(|(name, (sess, tok, cost))| RepoStat {
            name: name.to_string(),
            claude_tokens: 0,
            codex_tokens: 0,
            other_tokens: tok,
            sessions: sess.len(),
            estimated_api_usd: cost,
        })
        .collect();
    repos.sort_by(|a, b| {
        b.total_tokens()
            .cmp(&a.total_tokens())
            .then_with(|| a.name.cmp(&b.name))
    });
    repos.truncate(12);

    WindowStats {
        sessions: sessions.len(),
        messages: records.len(),
        input_tokens: total_in,
        output_tokens: total_out,
        cache_read_tokens: total_read,
        cache_creation_tokens: total_create,
        estimated_api_usd: total_cost,
        models,
        repos,
    }
}

fn build_daily_buckets(records: &[TurnRecord], pricing: AgentPricing) -> Vec<DailyBucket> {
    type DayAcc<'a> = (HashSet<&'a str>, u64, u64, u64, u64, f64);
    let mut by_day: BTreeMap<String, DayAcc<'_>> = BTreeMap::new();
    for r in records {
        let Some(dt) = DateTime::<Utc>::from_timestamp(r.timestamp_secs, 0) else {
            continue;
        };
        let day = dt.with_timezone(&Local).format("%Y-%m-%d").to_string();
        let cost = estimate_cost(r, pricing);
        let e = by_day
            .entry(day)
            .or_insert_with(|| (HashSet::new(), 0, 0, 0, 0, 0.0));
        e.0.insert(&r.session_id);
        e.1 = e.1.saturating_add(r.input_tokens);
        e.2 = e.2.saturating_add(r.output_tokens);
        e.3 = e.3.saturating_add(r.cache_read_tokens);
        e.4 = e.4.saturating_add(r.cache_creation_tokens);
        e.5 += cost;
    }
    by_day
        .into_iter()
        .map(|(date, (sess, i, o, cr, cc, usd))| DailyBucket {
            date,
            sessions: sess.len(),
            input_tokens: i,
            output_tokens: o,
            cache_read_tokens: cr,
            cache_creation_tokens: cc,
            estimated_api_usd: usd,
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::codex_local::LocalAgentAnalytics;

    #[test]
    fn gemini_cli_scanner_parses_json_jsonl_thoughts_and_rejects_symlinks() {
        let root = std::env::temp_dir().join(format!("pb-gemini-test-{}", std::process::id()));
        let _ = fs::remove_dir_all(&root);
        let chats = root.join("pulsarbar").join("chats");
        fs::create_dir_all(&chats).unwrap();

        let now = Utc::now();
        let recent = (now - chrono::Duration::hours(2)).to_rfc3339();
        let session_json = json!({
            "sessionId": "gem-s1",
            "startTime": recent,
            "cwd": "/Users/dev/pulsarbar",
            "messages": [
                { "id": "m0", "type": "user", "timestamp": recent },
                {
                    "id": "m1",
                    "type": "gemini",
                    "timestamp": recent,
                    "model": "gemini-2.5-pro",
                    "tokens": { "input": 10_000, "output": 2_000, "cached": 6_000, "thoughts": 500 }
                },
                {
                    "id": "m1",
                    "type": "gemini",
                    "timestamp": recent,
                    "model": "gemini-2.5-pro",
                    "tokens": { "input": 10_000, "output": 2_000, "cached": 6_000, "thoughts": 500 }
                }
            ]
        });
        fs::write(chats.join("session-1.json"), session_json.to_string()).unwrap();

        let jsonl = format!(
            "{{\"sessionId\":\"gem-s2\",\"id\":\"j1\",\"type\":\"gemini\",\"timestamp\":\"{recent}\",\"model\":\"gemini-2.5-flash\",\"tokens\":{{\"input\":4000,\"output\":1000,\"cached\":1000}}}}\n"
        );
        fs::write(chats.join("session-2.jsonl"), jsonl).unwrap();

        #[cfg(unix)]
        {
            let target = root.join("outside.json");
            fs::write(&target, session_json.to_string()).unwrap();
            let _ = std::os::unix::fs::symlink(&target, chats.join("session-symlink.json"));
        }

        let summary = scan_gemini_cli_directory(&root, now).expect("gemini summary");
        assert_eq!(summary.last_24h.sessions, 2);
        assert_eq!(summary.last_24h.messages, 2); // duplicate m1 deduplicated; symlink ignored
        // session-1: uncached 4_000 + cached 6_000 + output (2_000+500) = 12_500
        // session-2: uncached 3_000 + cached 1_000 + output 1_000 = 5_000
        assert_eq!(summary.last_24h.total_tokens(), 17_500);
        assert_eq!(summary.last_24h.repos[0].name, "pulsarbar");

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn opencode_scanner_parses_messages_and_combines_analytics() {
        let root = std::env::temp_dir().join(format!("pb-opencode-test-{}", std::process::id()));
        let _ = fs::remove_dir_all(&root);
        let sess_dir = root.join("ses_alpha");
        fs::create_dir_all(&sess_dir).unwrap();

        let now = Utc::now();
        let created_ms = (now - chrono::Duration::hours(1)).timestamp_millis();
        let assistant_msg = json!({
            "role": "assistant",
            "sessionID": "ses_alpha",
            "modelID": "claude-sonnet-4-5",
            "time": { "created": created_ms },
            "path": { "cwd": "/Users/dev/edge-router" },
            "cost": 0.42,
            "tokens": {
                "input": 5000,
                "output": 1500,
                "reasoning": 500,
                "cache": { "read": 10000, "write": 1000 }
            }
        });
        let user_msg = json!({
            "role": "user",
            "sessionID": "ses_alpha",
            "tokens": { "input": 99999, "output": 0 }
        });
        fs::write(sess_dir.join("msg_1.json"), assistant_msg.to_string()).unwrap();
        fs::write(sess_dir.join("msg_0.json"), user_msg.to_string()).unwrap();

        let summary = scan_opencode_directory(&root, now).expect("opencode summary");
        assert_eq!(summary.last_24h.sessions, 1);
        assert_eq!(summary.last_24h.messages, 1);
        assert_eq!(summary.last_24h.total_tokens(), 18_000);
        assert!((summary.last_24h.estimated_api_usd - 0.42).abs() < 1e-6);
        assert_eq!(summary.last_24h.repos[0].name, "edge-router");

        let period = scan_opencode_period(&root, now, 7);
        let analytics = LocalAgentAnalytics::combine_all(None, None, None, period, 7, now);
        assert_eq!(analytics.opencode_tokens, 18_000);
        assert_eq!(analytics.total_tokens, 18_000);
        assert_eq!(analytics.projects[0].name, "edge-router");

        // Also test OpenCode v2 SQLite (`opencode.db`) when system sqlite3 is available.
        if let Ok(sqlite3) = process::system_executable("sqlite3") {
            let db_dir = std::env::temp_dir().join(format!("pb-opencode-db-{}", std::process::id()));
            let _ = fs::remove_dir_all(&db_dir);
            fs::create_dir_all(&db_dir).unwrap();
            let db_path = db_dir.join("opencode.db");
            let data_json = json!({
                "role": "assistant",
                "modelID": "claude-opus-4-6",
                "cost": 1.10,
                "tokens": { "input": 10000, "output": 2000, "reasoning": 0, "cache": { "read": 8000, "write": 0 } }
            })
            .to_string()
            .replace('\'', "''");
            let init_sql = format!(
                "CREATE TABLE session (id TEXT PRIMARY KEY, directory TEXT, time_created INTEGER); \
                 CREATE TABLE message (id TEXT PRIMARY KEY, session_id TEXT, time_created INTEGER, data TEXT); \
                 INSERT INTO session VALUES ('s_sql', '/Users/dev/sqlite-proj', {created_ms}); \
                 INSERT INTO message VALUES ('m_sql', 's_sql', {created_ms}, '{data_json}');"
            );
            let status = std::process::Command::new(&sqlite3)
                .args([db_path.to_str().unwrap(), &init_sql])
                .status()
                .unwrap();
            assert!(status.success());
            let sql_summary = scan_opencode_directory(&db_dir, now).expect("sqlite opencode summary");
            assert_eq!(sql_summary.last_24h.sessions, 1);
            assert_eq!(sql_summary.last_24h.total_tokens(), 20_000);
            assert_eq!(sql_summary.last_24h.repos[0].name, "sqlite-proj");
            assert!((sql_summary.last_24h.estimated_api_usd - 1.10).abs() < 1e-6);
            let _ = fs::remove_dir_all(&db_dir);
        }

        let _ = fs::remove_dir_all(&root);
    }
}
