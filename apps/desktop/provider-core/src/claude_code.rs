//! Local-only, read-only streaming scanner for Claude Code JSONL transcripts under `~/.claude/projects`.
//! Streams line-by-line in O(1) RAM (handling 150 MB+ sessions), uses typed serde deserialization to skip
//! conversation/tool payloads with zero AST allocation, and enforces O_NOFOLLOW + O_NONBLOCK + owner checks.

use crate::process;
use chrono::{DateTime, Local, Utc};
use serde::Deserialize;
use serde_json::{json, Value};
use std::{
    collections::{BTreeMap, HashMap, HashSet},
    fs,
    io::{BufRead, BufReader},
    path::{Path, PathBuf},
    sync::{Arc, LazyLock, Mutex},
    time::UNIX_EPOCH,
};

const MAX_FILES_SCANNED: usize = 4_000;
const MAX_LINE_BYTES: usize = 256 * 1024;
const OVERSIZED_HEAD_BYTES: usize = 4 * 1024;
const OVERSIZED_TAIL_BYTES: usize = 16 * 1024;
const MAX_CACHED_RECORDS: usize = 250_000;

#[derive(Debug, Clone)]
pub(crate) struct MessageRecord {
    pub timestamp_secs: i64,
    pub session_id: String,
    pub repo_name: Option<String>,
    pub model: String,
    pub input_tokens: u64,
    pub output_tokens: u64,
    pub cache_read_tokens: u64,
    pub cache_creation_tokens: u64,
}

#[derive(Debug, Clone)]
struct CachedFile {
    mtime_secs: i64,
    mtime_nanos: u32,
    size: u64,
    records: Arc<Vec<MessageRecord>>,
}

static FILE_CACHE: LazyLock<Mutex<HashMap<PathBuf, CachedFile>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));

#[derive(Deserialize)]
struct RawUsage {
    #[serde(default)]
    input_tokens: u64,
    #[serde(default)]
    output_tokens: u64,
    #[serde(default)]
    cache_read_input_tokens: u64,
    #[serde(default)]
    cache_creation_input_tokens: u64,
}

#[derive(Deserialize)]
struct RawMessage<'a> {
    #[serde(default)]
    id: Option<&'a str>,
    #[serde(default)]
    model: Option<&'a str>,
    #[serde(default)]
    usage: Option<RawUsage>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct RawTranscriptLine<'a> {
    #[serde(default)]
    timestamp: Option<&'a str>,
    #[serde(default)]
    session_id: Option<&'a str>,
    #[serde(default)]
    cwd: Option<&'a str>,
    #[serde(default)]
    request_id: Option<&'a str>,
    #[serde(default)]
    message: Option<RawMessage<'a>>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct RepoStat {
    pub name: String,
    pub claude_tokens: u64,
    pub codex_tokens: u64,
    pub other_tokens: u64,
    pub sessions: usize,
    pub estimated_api_usd: f64,
}

impl RepoStat {
    pub fn total_tokens(&self) -> u64 {
        self.claude_tokens
            .saturating_add(self.codex_tokens)
            .saturating_add(self.other_tokens)
    }

    pub fn to_json(&self) -> Value {
        let mut obj = json!({
            "name": self.name,
            "claudeTokens": self.claude_tokens,
            "codexTokens": self.codex_tokens,
            "totalTokens": self.total_tokens(),
            "sessions": self.sessions,
            "estimatedApiEquivalentUsd": (self.estimated_api_usd * 100.0).round() / 100.0
        });
        if self.other_tokens > 0 {
            obj["otherTokens"] = json!(self.other_tokens);
        }
        obj
    }
}

pub fn clean_repo_name(raw: Option<&str>) -> Option<String> {
    let trimmed = raw?.trim();
    if trimmed.is_empty() || trimmed == "/" {
        return None;
    }
    let base = Path::new(trimmed).file_name()?.to_str()?;
    let clean: String = base
        .chars()
        .filter(|c| {
            !c.is_control()
                && !matches!(
                    *c,
                    '/' | '\\'
                        | '\u{061c}'
                        | '\u{200b}'..='\u{200f}'
                        | '\u{2028}'..='\u{202e}'
                        | '\u{2066}'..='\u{2069}'
                        | '\u{feff}'
                )
        })
        .take(40)
        .collect();
    if clean.is_empty() || matches!(clean.as_str(), "." | ".." | "Users" | "home") {
        None
    } else {
        Some(clean)
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct ModelStat {
    pub model: String,
    pub display_name: String,
    pub messages: usize,
    pub input_tokens: u64,
    pub output_tokens: u64,
    pub cache_read_tokens: u64,
    pub cache_creation_tokens: u64,
    pub estimated_api_usd: f64,
}

impl ModelStat {
    pub fn total_tokens(&self) -> u64 {
        self.input_tokens
            .saturating_add(self.output_tokens)
            .saturating_add(self.cache_read_tokens)
            .saturating_add(self.cache_creation_tokens)
    }

    pub fn to_json(&self) -> Value {
        json!({
            "model": self.model,
            "displayName": self.display_name,
            "messages": self.messages,
            "inputTokens": self.input_tokens,
            "outputTokens": self.output_tokens,
            "cacheReadTokens": self.cache_read_tokens,
            "cacheCreationTokens": self.cache_creation_tokens,
            "totalTokens": self.total_tokens(),
            "estimatedApiEquivalentUsd": (self.estimated_api_usd * 100.0).round() / 100.0
        })
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct WindowStats {
    pub sessions: usize,
    pub messages: usize,
    pub input_tokens: u64,
    pub output_tokens: u64,
    pub cache_read_tokens: u64,
    pub cache_creation_tokens: u64,
    pub estimated_api_usd: f64,
    pub models: Vec<ModelStat>,
    pub repos: Vec<RepoStat>,
}

impl WindowStats {
    pub fn empty() -> Self {
        Self {
            sessions: 0,
            messages: 0,
            input_tokens: 0,
            output_tokens: 0,
            cache_read_tokens: 0,
            cache_creation_tokens: 0,
            estimated_api_usd: 0.0,
            models: Vec::new(),
            repos: Vec::new(),
        }
    }

    pub fn total_tokens(&self) -> u64 {
        self.input_tokens
            .saturating_add(self.output_tokens)
            .saturating_add(self.cache_read_tokens)
            .saturating_add(self.cache_creation_tokens)
    }

    pub fn cache_hit_percent(&self) -> Option<f64> {
        let total_input = self
            .input_tokens
            .saturating_add(self.cache_read_tokens)
            .saturating_add(self.cache_creation_tokens);
        if total_input == 0 {
            return None;
        }
        Some((self.cache_read_tokens as f64 / total_input as f64) * 100.0)
    }

    pub fn to_json(&self) -> Value {
        self.to_json_with_repos(true)
    }

    pub fn to_json_with_repos(&self, include_repos: bool) -> Value {
        let mut obj = json!({
            "sessions": self.sessions,
            "messages": self.messages,
            "inputTokens": self.input_tokens,
            "outputTokens": self.output_tokens,
            "cacheReadTokens": self.cache_read_tokens,
            "cacheCreationTokens": self.cache_creation_tokens,
            "totalTokens": self.total_tokens(),
            "cacheHitPercent": self.cache_hit_percent().map(|v| (v * 10.0).round() / 10.0),
            "estimatedApiEquivalentUsd": (self.estimated_api_usd * 100.0).round() / 100.0,
            "models": self.models.iter().map(ModelStat::to_json).collect::<Vec<_>>(),
        });
        if include_repos {
            obj["repos"] = json!(self.repos.iter().map(RepoStat::to_json).collect::<Vec<_>>());
        }
        obj
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct ClaudeCodeSummary {
    pub last_24h: WindowStats,
    pub last_7d: WindowStats,
    pub scanned_files: usize,
    pub scanned_at: DateTime<Utc>,
}

impl ClaudeCodeSummary {
    pub fn has_activity(&self) -> bool {
        self.last_7d.messages > 0
    }

    pub fn to_json(&self) -> Value {
        self.to_json_with_repos(true)
    }

    pub fn to_json_with_repos(&self, include_repos: bool) -> Value {
        json!({
            "hasActivity": self.has_activity(),
            "last24h": self.last_24h.to_json_with_repos(include_repos),
            "last7d": self.last_7d.to_json_with_repos(include_repos),
            "scannedFiles": self.scanned_files,
            "scannedAt": self.scanned_at.to_rfc3339()
        })
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct DailyBucket {
    pub date: String,
    pub sessions: usize,
    pub input_tokens: u64,
    pub output_tokens: u64,
    pub cache_read_tokens: u64,
    pub cache_creation_tokens: u64,
    pub estimated_api_usd: f64,
}

impl DailyBucket {
    pub fn total_tokens(&self) -> u64 {
        self.input_tokens
            .saturating_add(self.output_tokens)
            .saturating_add(self.cache_read_tokens)
            .saturating_add(self.cache_creation_tokens)
    }
}

pub fn default_projects_dir() -> Option<PathBuf> {
    Some(dirs::home_dir()?.join(".claude").join("projects"))
}

pub fn scan_default(now: DateTime<Utc>) -> Option<ClaudeCodeSummary> {
    let dir = default_projects_dir()?;
    scan_directory(&dir, now)
}

pub fn scan_directory(root: &Path, now: DateTime<Utc>) -> Option<ClaudeCodeSummary> {
    let (records, scanned_files) = scan_records(root, now, 7)?;
    let cutoff_24h = now.timestamp() - 86_400;
    let all_24h: Vec<&MessageRecord> = records
        .iter()
        .filter(|r| r.timestamp_secs >= cutoff_24h)
        .collect();
    let all_7d_refs: Vec<&MessageRecord> = records.iter().collect();

    Some(ClaudeCodeSummary {
        last_24h: aggregate(&all_24h),
        last_7d: aggregate(&all_7d_refs),
        scanned_files,
        scanned_at: now,
    })
}

/// Scan up to `days` (1..=30) of Claude Code JSONL transcripts returning aggregate stats + daily breakdown.
pub fn scan_period(
    root: &Path,
    now: DateTime<Utc>,
    days: u32,
) -> Option<(WindowStats, Vec<DailyBucket>, usize)> {
    let clamped = days.clamp(1, 30);
    let (records, scanned_files) = scan_records(root, now, clamped)?;
    let refs: Vec<&MessageRecord> = records.iter().collect();
    let stats = aggregate(&refs);

    type DayAcc<'a> = (HashSet<&'a str>, u64, u64, u64, u64, f64);
    let mut by_day: BTreeMap<String, DayAcc<'_>> = BTreeMap::new();
    for r in &records {
        let Some(dt) = DateTime::<Utc>::from_timestamp(r.timestamp_secs, 0) else {
            continue;
        };
        let day = dt.with_timezone(&Local).format("%Y-%m-%d").to_string();
        let cost = estimate_cost_usd(
            &r.model,
            r.input_tokens,
            r.output_tokens,
            r.cache_read_tokens,
            r.cache_creation_tokens,
        );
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

    let daily = by_day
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
        .collect();

    Some((stats, daily, scanned_files))
}

fn scan_records(root: &Path, now: DateTime<Utc>, days: u32) -> Option<(Vec<MessageRecord>, usize)> {
    let meta = fs::symlink_metadata(root).ok()?;
    if meta.file_type().is_symlink() || !meta.is_dir() {
        return None;
    }

    let cutoff = now.timestamp() - i64::from(days) * 86_400;
    let mut candidates: Vec<(PathBuf, i64, u32, u64)> = Vec::new();
    collect_jsonl(root, cutoff - 3600, &mut candidates, 0);

    if candidates.is_empty() {
        return Some((Vec::new(), 0));
    }

    let mut out: Vec<MessageRecord> = Vec::new();
    let mut active_paths: HashSet<PathBuf> = HashSet::with_capacity(candidates.len());

    for (path, mtime_secs, mtime_nanos, size) in &candidates {
        active_paths.insert(path.clone());
        let records = records_for_file(path, *mtime_secs, *mtime_nanos, *size);
        for record in records.iter() {
            if record.timestamp_secs >= cutoff && record.timestamp_secs <= now.timestamp() + 300 {
                out.push(record.clone());
            }
        }
    }

    if let Ok(mut guard) = FILE_CACHE.lock() {
        let total_records: usize = guard.values().map(|v| v.records.len()).sum();
        if guard.len() > active_paths.len() + 256 || total_records > MAX_CACHED_RECORDS {
            guard.retain(|k, _| active_paths.contains(k));
        }
    }

    Some((out, candidates.len()))
}

fn collect_jsonl(
    dir: &Path,
    min_mtime_secs: i64,
    out: &mut Vec<(PathBuf, i64, u32, u64)>,
    depth: usize,
) {
    if depth > 6 || out.len() >= MAX_FILES_SCANNED {
        return;
    }
    let Ok(entries) = fs::read_dir(dir) else {
        return;
    };
    for entry in entries.flatten() {
        if out.len() >= MAX_FILES_SCANNED {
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
            collect_jsonl(&path, min_mtime_secs, out, depth + 1);
        } else if meta.is_file()
            && path.extension().and_then(|e| e.to_str()) == Some("jsonl")
            && meta.len() > 0
        {
            let (secs, nanos) = meta
                .modified()
                .ok()
                .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
                .map(|d| (d.as_secs() as i64, d.subsec_nanos()))
                .unwrap_or((0, 0));
            if secs > 0 && secs < min_mtime_secs {
                continue;
            }
            out.push((path, secs, nanos, meta.len()));
        }
    }
}

fn records_for_file(
    path: &Path,
    mtime_secs: i64,
    mtime_nanos: u32,
    size: u64,
) -> Arc<Vec<MessageRecord>> {
    if let Ok(guard) = FILE_CACHE.lock() {
        if let Some(hit) = guard.get(path) {
            if hit.mtime_secs == mtime_secs && hit.mtime_nanos == mtime_nanos && hit.size == size {
                return Arc::clone(&hit.records);
            }
        }
    }
    let parsed = Arc::new(parse_file(path));
    if let Ok(mut guard) = FILE_CACHE.lock() {
        let total_records: usize = guard.values().map(|v| v.records.len()).sum();
        if total_records.saturating_add(parsed.len()) <= MAX_CACHED_RECORDS {
            guard.insert(
                path.to_path_buf(),
                CachedFile {
                    mtime_secs,
                    mtime_nanos,
                    size,
                    records: Arc::clone(&parsed),
                },
            );
        }
    }
    parsed
}

fn extract_str_field<'a>(haystack: &'a str, key: &str) -> Option<&'a str> {
    let needle = format!("\"{key}\"");
    let pos = haystack.find(&needle)?;
    let rest = &haystack[pos + needle.len()..];
    let colon = rest.find(':')?;
    let after = rest[colon + 1..].trim_start();
    let body = after.strip_prefix('"')?;
    let end = body.find('"')?;
    let val = &body[..end];
    (!val.is_empty()).then_some(val)
}

fn extract_oversized_line(
    head: &[u8],
    tail: &[u8],
    fallback_session: &str,
    fallback_repo: &mut Option<String>,
    anon_counter: &mut usize,
) -> Option<(String, MessageRecord)> {
    let head_str = String::from_utf8_lossy(head);
    let tail_str = String::from_utf8_lossy(tail);
    if fallback_repo.is_none() {
        *fallback_repo = clean_repo_name(extract_str_field(&head_str, "cwd"));
    }
    let usage_src = if let Some(idx) = tail_str.rfind("\"usage\"") {
        &tail_str[idx..]
    } else {
        let idx = head_str.rfind("\"usage\"")?;
        &head_str[idx..]
    };
    let brace_start = usage_src.find('{')?;
    let mut depth = 0i32;
    let mut brace_end = None;
    for (i, ch) in usage_src[brace_start..].char_indices() {
        match ch {
            '{' => depth += 1,
            '}' => {
                depth -= 1;
                if depth == 0 {
                    brace_end = Some(brace_start + i);
                    break;
                }
            }
            _ => {}
        }
    }
    let brace_end = brace_end?;
    let usage: RawUsage = serde_json::from_str(&usage_src[brace_start..=brace_end]).ok()?;
    let total = usage
        .input_tokens
        .saturating_add(usage.output_tokens)
        .saturating_add(usage.cache_read_input_tokens)
        .saturating_add(usage.cache_creation_input_tokens);
    if total == 0 {
        return None;
    }
    let ts_str = extract_str_field(&tail_str, "timestamp")
        .or_else(|| extract_str_field(&head_str, "timestamp"))?;
    let ts = DateTime::parse_from_rfc3339(ts_str).ok()?;
    let session_id = extract_str_field(&head_str, "sessionId")
        .or_else(|| extract_str_field(&tail_str, "sessionId"))
        .unwrap_or(fallback_session)
        .to_string();
    let model = extract_str_field(&tail_str, "model")
        .or_else(|| extract_str_field(&head_str, "model"))
        .unwrap_or("claude")
        .to_string();
    let repo_name = clean_repo_name(
        extract_str_field(&head_str, "cwd").or_else(|| extract_str_field(&tail_str, "cwd")),
    )
    .or_else(|| fallback_repo.clone());
    let dedup_key = extract_str_field(&head_str, "id")
        .filter(|s| s.starts_with("msg_"))
        .or_else(|| extract_str_field(&tail_str, "id").filter(|s| s.starts_with("msg_")))
        .or_else(|| extract_str_field(&head_str, "requestId"))
        .or_else(|| extract_str_field(&tail_str, "requestId"))
        .map(str::to_string)
        .unwrap_or_else(|| {
            *anon_counter += 1;
            format!("anon-{}", *anon_counter)
        });
    Some((
        dedup_key,
        MessageRecord {
            timestamp_secs: ts.timestamp(),
            session_id,
            repo_name,
            model,
            input_tokens: usage.input_tokens,
            output_tokens: usage.output_tokens,
            cache_read_tokens: usage.cache_read_input_tokens,
            cache_creation_tokens: usage.cache_creation_input_tokens,
        },
    ))
}

fn upsert_record(by_id: &mut HashMap<String, MessageRecord>, dedup_key: String, rec: MessageRecord) {
    by_id
        .entry(dedup_key)
        .and_modify(|existing| {
            existing.timestamp_secs = existing.timestamp_secs.max(rec.timestamp_secs);
            if existing.repo_name.is_none() {
                existing.repo_name = rec.repo_name.clone();
            }
            existing.model = rec.model.clone();
            existing.input_tokens = existing.input_tokens.max(rec.input_tokens);
            existing.output_tokens = existing.output_tokens.max(rec.output_tokens);
            existing.cache_read_tokens = existing.cache_read_tokens.max(rec.cache_read_tokens);
            existing.cache_creation_tokens =
                existing.cache_creation_tokens.max(rec.cache_creation_tokens);
        })
        .or_insert(rec);
}

fn parse_file(path: &Path) -> Vec<MessageRecord> {
    let Some((file, _)) = process::safe_open_readonly(path, None) else {
        return Vec::new();
    };
    let mut reader = BufReader::with_capacity(64 * 1024, file);
    let fallback_session = path
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("session")
        .to_string();

    let mut by_id: HashMap<String, MessageRecord> = HashMap::new();
    let mut anon_counter: usize = 0;
    let mut fallback_repo: Option<String> = None;

    let mut line_buf: Vec<u8> = Vec::with_capacity(8 * 1024);
    let mut oversized = false;
    let mut large_head: Vec<u8> = Vec::new();
    let mut large_tail: Vec<u8> = Vec::new();

    let mut process_line = |line_buf: &mut Vec<u8>,
                            oversized: &mut bool,
                            large_head: &mut Vec<u8>,
                            large_tail: &mut Vec<u8>| {
        if *oversized {
            if let Some((key, rec)) = extract_oversized_line(
                large_head,
                large_tail,
                &fallback_session,
                &mut fallback_repo,
                &mut anon_counter,
            ) {
                upsert_record(&mut by_id, key, rec);
            }
        } else if line_buf.len() > 20 {
            let line = String::from_utf8_lossy(line_buf);
            let has_usage = line.contains("\"usage\"");
            let need_cwd = fallback_repo.is_none() && line.contains("\"cwd\"");
            if has_usage || need_cwd {
                if let Ok(parsed) = serde_json::from_str::<RawTranscriptLine>(&line) {
                    if fallback_repo.is_none() {
                        fallback_repo = clean_repo_name(parsed.cwd);
                    }
                    if let Some(msg) = parsed.message {
                        if let Some(usage) = msg.usage {
                            let total = usage
                                .input_tokens
                                .saturating_add(usage.output_tokens)
                                .saturating_add(usage.cache_read_input_tokens)
                                .saturating_add(usage.cache_creation_input_tokens);
                            if total > 0 {
                                if let Some(ts) = parsed
                                    .timestamp
                                    .and_then(|s| DateTime::parse_from_rfc3339(s).ok())
                                {
                                    let model = msg
                                        .model
                                        .filter(|s| !s.is_empty())
                                        .unwrap_or("claude")
                                        .to_string();
                                    let session_id = parsed
                                        .session_id
                                        .filter(|s| !s.is_empty())
                                        .map(str::to_string)
                                        .unwrap_or_else(|| fallback_session.clone());
                                    let repo_name = clean_repo_name(parsed.cwd)
                                        .or_else(|| fallback_repo.clone());
                                    let dedup_key = msg
                                        .id
                                        .filter(|s| !s.is_empty())
                                        .or_else(|| parsed.request_id.filter(|s| !s.is_empty()))
                                        .map(str::to_string)
                                        .unwrap_or_else(|| {
                                            anon_counter += 1;
                                            format!("anon-{anon_counter}")
                                        });
                                    upsert_record(
                                        &mut by_id,
                                        dedup_key,
                                        MessageRecord {
                                            timestamp_secs: ts.timestamp(),
                                            session_id,
                                            repo_name,
                                            model,
                                            input_tokens: usage.input_tokens,
                                            output_tokens: usage.output_tokens,
                                            cache_read_tokens: usage.cache_read_input_tokens,
                                            cache_creation_tokens: usage
                                                .cache_creation_input_tokens,
                                        },
                                    );
                                }
                            }
                        }
                    }
                }
            }
        }
        line_buf.clear();
        *oversized = false;
        large_head.clear();
        large_tail.clear();
    };

    loop {
        let available = match reader.fill_buf() {
            Ok([]) => break,
            Ok(b) => b,
            Err(_) => break,
        };
        let mut pos = 0usize;
        while pos < available.len() {
            let slice = &available[pos..];
            let nl_pos = slice.iter().position(|&b| b == b'\n');
            let seg = match nl_pos {
                Some(i) => &slice[..i],
                None => slice,
            };

            if oversized {
                if large_head.len() < OVERSIZED_HEAD_BYTES {
                    let take = (OVERSIZED_HEAD_BYTES - large_head.len()).min(seg.len());
                    large_head.extend_from_slice(&seg[..take]);
                }
                if seg.len() >= OVERSIZED_TAIL_BYTES {
                    large_tail.clear();
                    large_tail.extend_from_slice(&seg[seg.len() - OVERSIZED_TAIL_BYTES..]);
                } else if !seg.is_empty() {
                    let combined = large_tail.len() + seg.len();
                    if combined > OVERSIZED_TAIL_BYTES {
                        let drop_n = combined - OVERSIZED_TAIL_BYTES;
                        large_tail.drain(..drop_n);
                    }
                    large_tail.extend_from_slice(seg);
                }
            } else if line_buf.len() + seg.len() > MAX_LINE_BYTES {
                oversized = true;
                large_head.clear();
                let from_buf = line_buf.len().min(OVERSIZED_HEAD_BYTES);
                large_head.extend_from_slice(&line_buf[..from_buf]);
                if large_head.len() < OVERSIZED_HEAD_BYTES {
                    let take = (OVERSIZED_HEAD_BYTES - large_head.len()).min(seg.len());
                    large_head.extend_from_slice(&seg[..take]);
                }
                large_tail.clear();
                if seg.len() >= OVERSIZED_TAIL_BYTES {
                    large_tail.extend_from_slice(&seg[seg.len() - OVERSIZED_TAIL_BYTES..]);
                } else {
                    let need_from_buf = OVERSIZED_TAIL_BYTES - seg.len();
                    let start = line_buf.len().saturating_sub(need_from_buf);
                    large_tail.extend_from_slice(&line_buf[start..]);
                    large_tail.extend_from_slice(seg);
                }
                line_buf.clear();
            } else {
                line_buf.extend_from_slice(seg);
            }

            if let Some(i) = nl_pos {
                process_line(&mut line_buf, &mut oversized, &mut large_head, &mut large_tail);
                pos += i + 1;
            } else {
                pos = available.len();
            }
        }
        let consumed = available.len();
        reader.consume(consumed);
    }

    if !line_buf.is_empty() || oversized {
        process_line(&mut line_buf, &mut oversized, &mut large_head, &mut large_tail);
    }

    by_id.into_values().collect()
}

fn aggregate(records: &[&MessageRecord]) -> WindowStats {
    if records.is_empty() {
        return WindowStats::empty();
    }
    let mut sessions: HashSet<&str> = HashSet::new();
    let mut total_in = 0u64;
    let mut total_out = 0u64;
    let mut total_read = 0u64;
    let mut total_create = 0u64;
    let mut total_cost = 0.0f64;
    let mut by_model: HashMap<String, ModelStat> = HashMap::new();
    let mut by_repo: HashMap<&str, (HashSet<&str>, u64, f64)> = HashMap::new();

    for r in records {
        sessions.insert(&r.session_id);
        total_in = total_in.saturating_add(r.input_tokens);
        total_out = total_out.saturating_add(r.output_tokens);
        total_read = total_read.saturating_add(r.cache_read_tokens);
        total_create = total_create.saturating_add(r.cache_creation_tokens);
        let lower = r.model.to_ascii_lowercase();
        let canonical = canonical_model_key_from_lower(&lower);
        let cost = estimate_cost_from_parts(
            &lower,
            canonical,
            r.input_tokens,
            r.output_tokens,
            r.cache_read_tokens,
            r.cache_creation_tokens,
        );
        total_cost += cost;

        if let Some(repo) = r.repo_name.as_deref() {
            let tok = r
                .input_tokens
                .saturating_add(r.output_tokens)
                .saturating_add(r.cache_read_tokens)
                .saturating_add(r.cache_creation_tokens);
            let entry = by_repo
                .entry(repo)
                .or_insert_with(|| (HashSet::new(), 0, 0.0));
            entry.0.insert(&r.session_id);
            entry.1 = entry.1.saturating_add(tok);
            entry.2 += cost;
        }

        let canonical_owned = canonical.to_string();
        let entry = by_model.entry(canonical_owned.clone()).or_insert_with(|| ModelStat {
            display_name: display_name(canonical),
            model: canonical_owned,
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
            claude_tokens: tok,
            codex_tokens: 0,
            other_tokens: 0,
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

fn canonical_model_key_from_lower(lower: &str) -> &str {
    if lower.contains("opus") {
        "claude-opus"
    } else if lower.contains("fable") {
        "claude-fable"
    } else if lower.contains("sonnet") {
        "claude-sonnet"
    } else if lower.contains("haiku") {
        "claude-haiku"
    } else {
        lower
    }
}

pub fn canonical_model_key(raw: &str) -> String {
    let lower = raw.to_ascii_lowercase();
    canonical_model_key_from_lower(&lower).to_string()
}

pub fn display_name(canonical: &str) -> String {
    match canonical {
        "claude-opus" => "Claude Opus".into(),
        "claude-fable" => "Claude Fable".into(),
        "claude-sonnet" => "Claude Sonnet".into(),
        "claude-haiku" => "Claude Haiku".into(),
        other => other.to_string(),
    }
}

fn estimate_cost_from_parts(
    lower: &str,
    canonical: &str,
    input: u64,
    output: u64,
    cache_read: u64,
    cache_create: u64,
) -> f64 {
    let (in_rate, out_rate, read_rate, create_rate) = match canonical {
        "claude-opus" => {
            let legacy = lower.contains("opus-4-0")
                || lower.contains("opus-4-1")
                || lower.contains("opus-4-2025")
                || lower.contains("opus-20250514");
            if legacy {
                (15.0, 75.0, 1.50, 18.75)
            } else {
                (5.0, 25.0, 0.50, 6.25)
            }
        }
        "claude-fable" => (5.0, 25.0, 0.50, 6.25),
        "claude-haiku" => (1.0, 5.0, 0.10, 1.25),
        _ => (3.0, 15.0, 0.30, 3.75),
    };
    (input as f64 * in_rate
        + output as f64 * out_rate
        + cache_read as f64 * read_rate
        + cache_create as f64 * create_rate)
        / 1_000_000.0
}

pub fn estimate_cost_usd(
    model: &str,
    input: u64,
    output: u64,
    cache_read: u64,
    cache_create: u64,
) -> f64 {
    let lower = model.to_ascii_lowercase();
    let canonical = canonical_model_key_from_lower(&lower);
    estimate_cost_from_parts(&lower, canonical, input, output, cache_read, cache_create)
}

#[cfg(test)]
mod tests {
    use super::*;
    use chrono::Duration;

    #[test]
    fn deduplicates_streaming_chunks_handles_oversized_lines_and_skips_symlinks() {
        let root = std::env::temp_dir().join(format!(
            "pulsarbar-cc-test-{}-{}",
            std::process::id(),
            Utc::now().timestamp_nanos_opt().unwrap_or(0)
        ));
        let proj = root.join("demo");
        fs::create_dir_all(&proj).unwrap();
        let now = Utc::now();
        let recent = (now - Duration::hours(1)).to_rfc3339();
        let old = (now - Duration::days(3)).to_rfc3339();
        let huge_blob = "x".repeat(300 * 1024);
        let content = format!(
            "{{\"sessionId\":\"s1\",\"cwd\":\"/Users/dev/app\",\"timestamp\":\"{recent}\",\"message\":{{\"id\":\"m1\",\"model\":\"claude-opus-4-8\",\"usage\":{{\"input_tokens\":1000,\"output_tokens\":2,\"cache_read_input_tokens\":4000,\"cache_creation_input_tokens\":500}}}}}}\n\
             {{\"sessionId\":\"s1\",\"cwd\":\"/Users/dev/app\",\"timestamp\":\"{recent}\",\"message\":{{\"id\":\"m1\",\"model\":\"claude-opus-4-8\",\"usage\":{{\"input_tokens\":1000,\"output_tokens\":420,\"cache_read_input_tokens\":4000,\"cache_creation_input_tokens\":500}}}}}}\n\
             {{\"sessionId\":\"s2\",\"cwd\":\"/Users/dev/app\",\"timestamp\":\"{old}\",\"message\":{{\"id\":\"m2\",\"model\":\"claude-sonnet-4-5\",\"usage\":{{\"input_tokens\":2000,\"output_tokens\":800,\"cache_read_input_tokens\":8000,\"cache_creation_input_tokens\":0}}}}}}\n\
             {{\"sessionId\":\"s3\",\"cwd\":\"/Users/dev/big\",\"timestamp\":\"{recent}\",\"content\":\"{huge_blob}\",\"message\":{{\"id\":\"msg_big\",\"model\":\"claude-haiku-4-5\",\"usage\":{{\"input_tokens\":500,\"output_tokens\":100,\"cache_read_input_tokens\":0,\"cache_creation_input_tokens\":0}}}}}}\n"
        );
        let file = proj.join("s1.jsonl");
        fs::write(&file, content).unwrap();
        #[cfg(unix)]
        std::os::unix::fs::symlink(&file, proj.join("link.jsonl")).unwrap();

        let summary = scan_directory(&root, now).unwrap();
        assert_eq!(summary.scanned_files, 1);
        assert_eq!(summary.last_24h.sessions, 2);
        assert_eq!(summary.last_24h.messages, 2);
        assert_eq!(summary.last_24h.output_tokens, 520);
        assert_eq!(summary.last_7d.sessions, 3);
        assert_eq!(summary.last_7d.messages, 3);
        assert_eq!(summary.last_7d.output_tokens, 1320);
        assert_eq!(summary.last_7d.models.len(), 3);

        // Verify daily period scan works and omits repos when requested.
        let (stats, daily, files) = scan_period(&root, now, 14).unwrap();
        assert_eq!(files, 1);
        assert_eq!(stats.messages, 3);
        assert!(!daily.is_empty());
        assert!(summary.to_json_with_repos(false)["last7d"].get("repos").is_none());

        let _ = fs::remove_dir_all(&root);
    }
}
