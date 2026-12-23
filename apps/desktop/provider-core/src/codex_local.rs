//! O(1)-memory local scanner for Codex CLI / Codex Desktop rollout logs under `~/.codex/sessions`.
//! Prunes old `YYYY/MM/DD` date directories, reads only file head + tail backwards, enforces
//! `O_NOFOLLOW | O_NONBLOCK` + owner checks, and unifies 30-day daily/project/model analytics
//! across Claude Code and Codex CLI.

use crate::{
    claude_code::{
        self, clean_repo_name, ClaudeCodeSummary, DailyBucket, ModelStat, RepoStat, WindowStats,
    },
    extra_agents::{self, ExtraAgentSummary},
    process,
};
use chrono::{DateTime, Datelike, Local, NaiveDate, Utc};
use serde::Deserialize;
use serde_json::{json, Value};
use std::{
    collections::{BTreeMap, HashMap, HashSet},
    fs,
    io::{Read, Seek, SeekFrom},
    path::{Path, PathBuf},
    sync::{LazyLock, Mutex},
    time::UNIX_EPOCH,
};

const MAX_FILES_SCANNED: usize = 2_000;
const HEAD_BYTES: usize = 32 * 1024;
const TAIL_INITIAL_BYTES: usize = 256 * 1024;
const TAIL_FALLBACK_BYTES: usize = 2 * 1024 * 1024;

#[derive(Debug, Clone)]
struct SessionRecord {
    timestamp_secs: i64,
    repo_name: Option<String>,
    model: String,
    uncached_input_tokens: u64,
    cached_input_tokens: u64,
    cache_write_tokens: u64,
    output_tokens: u64,
}

#[derive(Debug, Clone)]
struct CachedSession {
    mtime_secs: i64,
    mtime_nanos: u32,
    size: u64,
    record: Option<SessionRecord>,
}

static CODEX_CACHE: LazyLock<Mutex<HashMap<PathBuf, CachedSession>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));

#[derive(Deserialize)]
struct RawMetaPayload<'a> {
    #[serde(default)]
    cwd: Option<&'a str>,
    #[serde(default)]
    model: Option<&'a str>,
}

#[derive(Deserialize)]
struct RawMetaLine<'a> {
    #[serde(rename = "type", default)]
    kind: Option<&'a str>,
    #[serde(default)]
    payload: Option<RawMetaPayload<'a>>,
}

#[derive(Deserialize)]
struct RawTokenTotals {
    #[serde(default)]
    input_tokens: u64,
    #[serde(default)]
    cached_input_tokens: u64,
    #[serde(default)]
    cache_write_input_tokens: u64,
    #[serde(default)]
    output_tokens: u64,
}

#[derive(Deserialize)]
struct RawTokenInfo {
    #[serde(default)]
    total_token_usage: Option<RawTokenTotals>,
}

#[derive(Deserialize)]
struct RawTokenPayload<'a> {
    #[serde(rename = "type", default)]
    kind: Option<&'a str>,
    #[serde(default)]
    info: Option<RawTokenInfo>,
}

#[derive(Deserialize)]
struct RawTokenLine<'a> {
    #[serde(default)]
    timestamp: Option<&'a str>,
    #[serde(default)]
    payload: Option<RawTokenPayload<'a>>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct CodexLocalSummary {
    pub last_24h: WindowStats,
    pub last_7d: WindowStats,
    pub scanned_files: usize,
    pub scanned_at: DateTime<Utc>,
}

impl CodexLocalSummary {
    pub fn has_activity(&self) -> bool {
        self.last_7d.sessions > 0 && self.last_7d.total_tokens() > 0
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
pub struct LocalAgentSummary {
    pub claude_code: Option<ClaudeCodeSummary>,
    pub codex: Option<CodexLocalSummary>,
    pub gemini_cli: Option<ExtraAgentSummary>,
    pub opencode: Option<ExtraAgentSummary>,
    pub top_repos_7d: Vec<RepoStat>,
    pub updated_at: DateTime<Utc>,
}

impl LocalAgentSummary {
    pub fn has_activity(&self) -> bool {
        self.claude_code.as_ref().is_some_and(|c| c.has_activity())
            || self.codex.as_ref().is_some_and(|c| c.has_activity())
            || self.gemini_cli.as_ref().is_some_and(|c| c.has_activity())
            || self.opencode.as_ref().is_some_and(|c| c.has_activity())
    }

    pub fn sessions_24h(&self) -> usize {
        self.claude_code.as_ref().map_or(0, |c| c.last_24h.sessions)
            + self.codex.as_ref().map_or(0, |c| c.last_24h.sessions)
            + self.gemini_cli.as_ref().map_or(0, |c| c.last_24h.sessions)
            + self.opencode.as_ref().map_or(0, |c| c.last_24h.sessions)
    }

    pub fn sessions_7d(&self) -> usize {
        self.claude_code.as_ref().map_or(0, |c| c.last_7d.sessions)
            + self.codex.as_ref().map_or(0, |c| c.last_7d.sessions)
            + self.gemini_cli.as_ref().map_or(0, |c| c.last_7d.sessions)
            + self.opencode.as_ref().map_or(0, |c| c.last_7d.sessions)
    }

    pub fn tokens_24h(&self) -> u64 {
        self.claude_code
            .as_ref()
            .map_or(0, |c| c.last_24h.total_tokens())
            .saturating_add(self.codex.as_ref().map_or(0, |c| c.last_24h.total_tokens()))
            .saturating_add(
                self.gemini_cli
                    .as_ref()
                    .map_or(0, |c| c.last_24h.total_tokens()),
            )
            .saturating_add(
                self.opencode
                    .as_ref()
                    .map_or(0, |c| c.last_24h.total_tokens()),
            )
    }

    pub fn tokens_7d(&self) -> u64 {
        self.claude_code
            .as_ref()
            .map_or(0, |c| c.last_7d.total_tokens())
            .saturating_add(self.codex.as_ref().map_or(0, |c| c.last_7d.total_tokens()))
            .saturating_add(
                self.gemini_cli
                    .as_ref()
                    .map_or(0, |c| c.last_7d.total_tokens()),
            )
            .saturating_add(
                self.opencode
                    .as_ref()
                    .map_or(0, |c| c.last_7d.total_tokens()),
            )
    }

    pub fn estimated_api_usd_7d(&self) -> f64 {
        self.claude_code
            .as_ref()
            .map_or(0.0, |c| c.last_7d.estimated_api_usd)
            + self
                .codex
                .as_ref()
                .map_or(0.0, |c| c.last_7d.estimated_api_usd)
            + self
                .gemini_cli
                .as_ref()
                .map_or(0.0, |c| c.last_7d.estimated_api_usd)
            + self
                .opencode
                .as_ref()
                .map_or(0.0, |c| c.last_7d.estimated_api_usd)
    }

    pub fn cache_hit_percent_7d(&self) -> Option<f64> {
        let windows: [Option<&WindowStats>; 4] = [
            self.claude_code.as_ref().map(|c| &c.last_7d),
            self.codex.as_ref().map(|c| &c.last_7d),
            self.gemini_cli.as_ref().map(|c| &c.last_7d),
            self.opencode.as_ref().map(|c| &c.last_7d),
        ];
        let mut read = 0u64;
        let mut total_in = 0u64;
        for w in windows.into_iter().flatten() {
            read = read.saturating_add(w.cache_read_tokens);
            total_in = total_in
                .saturating_add(w.input_tokens)
                .saturating_add(w.cache_read_tokens)
                .saturating_add(w.cache_creation_tokens);
        }
        if total_in == 0 {
            None
        } else {
            Some((read as f64 / total_in as f64) * 100.0)
        }
    }

    pub fn combine(
        claude: Option<ClaudeCodeSummary>,
        codex: Option<CodexLocalSummary>,
        now: DateTime<Utc>,
    ) -> Self {
        Self::combine_all(claude, codex, None, None, now)
    }

    pub fn combine_all(
        claude: Option<ClaudeCodeSummary>,
        codex: Option<CodexLocalSummary>,
        gemini_cli: Option<ExtraAgentSummary>,
        opencode: Option<ExtraAgentSummary>,
        now: DateTime<Utc>,
    ) -> Self {
        let repos = merge_repo_slices(
            &[
                claude.as_ref().map(|c| c.last_7d.repos.as_slice()),
                codex.as_ref().map(|c| c.last_7d.repos.as_slice()),
                gemini_cli.as_ref().map(|c| c.last_7d.repos.as_slice()),
                opencode.as_ref().map(|c| c.last_7d.repos.as_slice()),
            ],
            10,
        );
        Self {
            claude_code: claude,
            codex,
            gemini_cli,
            opencode,
            top_repos_7d: repos,
            updated_at: now,
        }
    }

    pub fn scan_default(now: DateTime<Utc>) -> Self {
        let cc = claude_code::scan_default(now);
        let cx = scan_default(now);
        let gc = extra_agents::scan_gemini_cli_default(now);
        let oc = extra_agents::scan_opencode_default(now);
        Self::combine_all(cc, cx, gc, oc, now)
    }

    pub fn to_json(&self) -> Value {
        self.to_json_with_repos(true)
    }

    pub fn to_json_with_repos(&self, include_repos: bool) -> Value {
        let mut obj = json!({
            "hasActivity": self.has_activity(),
            "sessions24h": self.sessions_24h(),
            "sessions7d": self.sessions_7d(),
            "tokens24h": self.tokens_24h(),
            "tokens7d": self.tokens_7d(),
            "cacheHitPercent7d": self.cache_hit_percent_7d().map(|v| (v * 10.0).round() / 10.0),
            "estimatedApiEquivalent7dUsd": (self.estimated_api_usd_7d() * 100.0).round() / 100.0,
            "claudeCode": self.claude_code.as_ref().map(|c| c.to_json_with_repos(include_repos)),
            "codex": self.codex.as_ref().map(|c| c.to_json_with_repos(include_repos)),
            "geminiCli": self.gemini_cli.as_ref().map(|c| c.to_json_with_repos(include_repos)),
            "opencode": self.opencode.as_ref().map(|c| c.to_json_with_repos(include_repos)),
            "updatedAt": self.updated_at.to_rfc3339()
        });
        if include_repos {
            obj["topRepos7d"] = json!(self
                .top_repos_7d
                .iter()
                .map(RepoStat::to_json)
                .collect::<Vec<_>>());
        }
        obj
    }
}

/// Unified daily row across Claude Code, Codex CLI, Gemini CLI & OpenCode (up to 30 days).
#[derive(Debug, Clone, PartialEq)]
pub struct DailyAgentStat {
    pub date: String,
    pub sessions: usize,
    pub claude_tokens: u64,
    pub codex_tokens: u64,
    pub gemini_cli_tokens: u64,
    pub opencode_tokens: u64,
    pub input_tokens: u64,
    pub output_tokens: u64,
    pub cache_read_tokens: u64,
    pub cache_creation_tokens: u64,
    pub estimated_api_usd: f64,
}

impl DailyAgentStat {
    pub fn total_tokens(&self) -> u64 {
        self.claude_tokens
            .saturating_add(self.codex_tokens)
            .saturating_add(self.gemini_cli_tokens)
            .saturating_add(self.opencode_tokens)
    }

    pub fn cache_hit_percent(&self) -> Option<f64> {
        let total_in = self
            .input_tokens
            .saturating_add(self.cache_read_tokens)
            .saturating_add(self.cache_creation_tokens);
        if total_in == 0 {
            None
        } else {
            Some((self.cache_read_tokens as f64 / total_in as f64) * 100.0)
        }
    }

    pub fn to_json(&self) -> Value {
        json!({
            "date": self.date,
            "sessions": self.sessions,
            "claudeTokens": self.claude_tokens,
            "codexTokens": self.codex_tokens,
            "geminiCliTokens": self.gemini_cli_tokens,
            "opencodeTokens": self.opencode_tokens,
            "totalTokens": self.total_tokens(),
            "inputTokens": self.input_tokens,
            "outputTokens": self.output_tokens,
            "cacheReadTokens": self.cache_read_tokens,
            "cacheCreationTokens": self.cache_creation_tokens,
            "cacheHitPercent": self.cache_hit_percent().map(|v| (v * 10.0).round() / 10.0),
            "estimatedApiEquivalentUsd": (self.estimated_api_usd * 100.0).round() / 100.0,
        })
    }
}

/// Unified multi-day local coding agent analytics (`ccusage`-class daily / project / model report).
#[derive(Debug, Clone, PartialEq)]
pub struct LocalAgentAnalytics {
    pub days: u32,
    pub total_sessions: usize,
    pub total_tokens: u64,
    pub claude_tokens: u64,
    pub codex_tokens: u64,
    pub gemini_cli_tokens: u64,
    pub opencode_tokens: u64,
    pub cache_hit_percent: Option<f64>,
    pub estimated_api_usd: f64,
    pub daily: Vec<DailyAgentStat>,
    pub models: Vec<ModelStat>,
    pub projects: Vec<RepoStat>,
    pub updated_at: DateTime<Utc>,
}

impl LocalAgentAnalytics {
    pub fn scan_default(now: DateTime<Utc>, days: u32) -> Self {
        let clamped = days.clamp(1, 30);
        let cc = claude_code::default_projects_dir()
            .and_then(|d| claude_code::scan_period(&d, now, clamped));
        let cx = default_sessions_dir().and_then(|d| scan_period(&d, now, clamped));
        let gc = extra_agents::default_gemini_cli_dir()
            .and_then(|d| extra_agents::scan_gemini_cli_period(&d, now, clamped));
        let oc = extra_agents::default_opencode_dir()
            .and_then(|d| extra_agents::scan_opencode_period(&d, now, clamped));
        Self::combine_all(cc, cx, gc, oc, clamped, now)
    }

    pub fn combine(
        claude: Option<(WindowStats, Vec<DailyBucket>, usize)>,
        codex: Option<(WindowStats, Vec<DailyBucket>, usize)>,
        days: u32,
        now: DateTime<Utc>,
    ) -> Self {
        Self::combine_all(claude, codex, None, None, days, now)
    }

    pub fn combine_all(
        claude: Option<(WindowStats, Vec<DailyBucket>, usize)>,
        codex: Option<(WindowStats, Vec<DailyBucket>, usize)>,
        gemini_cli: Option<(WindowStats, Vec<DailyBucket>, usize)>,
        opencode: Option<(WindowStats, Vec<DailyBucket>, usize)>,
        days: u32,
        now: DateTime<Utc>,
    ) -> Self {
        let mut by_day: BTreeMap<String, DailyAgentStat> = BTreeMap::new();
        let mut fold_buckets = |src: Option<&Vec<DailyBucket>>, kind: u8| {
            let Some(buckets) = src else { return };
            for b in buckets {
                let entry = by_day.entry(b.date.clone()).or_insert(DailyAgentStat {
                    date: b.date.clone(),
                    sessions: 0,
                    claude_tokens: 0,
                    codex_tokens: 0,
                    gemini_cli_tokens: 0,
                    opencode_tokens: 0,
                    input_tokens: 0,
                    output_tokens: 0,
                    cache_read_tokens: 0,
                    cache_creation_tokens: 0,
                    estimated_api_usd: 0.0,
                });
                entry.sessions += b.sessions;
                let tok = b.total_tokens();
                match kind {
                    0 => entry.claude_tokens = entry.claude_tokens.saturating_add(tok),
                    1 => entry.codex_tokens = entry.codex_tokens.saturating_add(tok),
                    2 => entry.gemini_cli_tokens = entry.gemini_cli_tokens.saturating_add(tok),
                    _ => entry.opencode_tokens = entry.opencode_tokens.saturating_add(tok),
                }
                entry.input_tokens = entry.input_tokens.saturating_add(b.input_tokens);
                entry.output_tokens = entry.output_tokens.saturating_add(b.output_tokens);
                entry.cache_read_tokens =
                    entry.cache_read_tokens.saturating_add(b.cache_read_tokens);
                entry.cache_creation_tokens = entry
                    .cache_creation_tokens
                    .saturating_add(b.cache_creation_tokens);
                entry.estimated_api_usd += b.estimated_api_usd;
            }
        };
        fold_buckets(claude.as_ref().map(|(_, b, _)| b), 0);
        fold_buckets(codex.as_ref().map(|(_, b, _)| b), 1);
        fold_buckets(gemini_cli.as_ref().map(|(_, b, _)| b), 2);
        fold_buckets(opencode.as_ref().map(|(_, b, _)| b), 3);

        let cc_stats = claude.as_ref().map(|(s, _, _)| s);
        let cx_stats = codex.as_ref().map(|(s, _, _)| s);
        let gc_stats = gemini_cli.as_ref().map(|(s, _, _)| s);
        let oc_stats = opencode.as_ref().map(|(s, _, _)| s);
        let all_stats = [cc_stats, cx_stats, gc_stats, oc_stats];

        let projects = merge_repo_slices(
            &[
                cc_stats.map(|s| s.repos.as_slice()),
                cx_stats.map(|s| s.repos.as_slice()),
                gc_stats.map(|s| s.repos.as_slice()),
                oc_stats.map(|s| s.repos.as_slice()),
            ],
            20,
        );
        let mut by_model: HashMap<String, ModelStat> = HashMap::new();
        for stats in all_stats.into_iter().flatten() {
            for m in &stats.models {
                by_model
                    .entry(m.model.clone())
                    .and_modify(|e| {
                        e.messages += m.messages;
                        e.input_tokens = e.input_tokens.saturating_add(m.input_tokens);
                        e.output_tokens = e.output_tokens.saturating_add(m.output_tokens);
                        e.cache_read_tokens =
                            e.cache_read_tokens.saturating_add(m.cache_read_tokens);
                        e.cache_creation_tokens = e
                            .cache_creation_tokens
                            .saturating_add(m.cache_creation_tokens);
                        e.estimated_api_usd += m.estimated_api_usd;
                    })
                    .or_insert_with(|| m.clone());
            }
        }
        let mut models: Vec<ModelStat> = by_model.into_values().collect();
        models.sort_by(|a, b| {
            b.estimated_api_usd
                .total_cmp(&a.estimated_api_usd)
                .then_with(|| b.total_tokens().cmp(&a.total_tokens()))
        });

        let claude_tokens = cc_stats.map_or(0, WindowStats::total_tokens);
        let codex_tokens = cx_stats.map_or(0, WindowStats::total_tokens);
        let gemini_cli_tokens = gc_stats.map_or(0, WindowStats::total_tokens);
        let opencode_tokens = oc_stats.map_or(0, WindowStats::total_tokens);
        let total_sessions: usize = all_stats.into_iter().flatten().map(|s| s.sessions).sum();
        let estimated_api_usd: f64 = all_stats
            .into_iter()
            .flatten()
            .map(|s| s.estimated_api_usd)
            .sum();

        let mut read = 0u64;
        let mut total_in = 0u64;
        for s in all_stats.into_iter().flatten() {
            read = read.saturating_add(s.cache_read_tokens);
            total_in = total_in
                .saturating_add(s.input_tokens)
                .saturating_add(s.cache_read_tokens)
                .saturating_add(s.cache_creation_tokens);
        }
        let cache_hit_percent = (total_in > 0).then(|| (read as f64 / total_in as f64) * 100.0);

        let daily: Vec<DailyAgentStat> = by_day.into_values().rev().collect();

        Self {
            days,
            total_sessions,
            total_tokens: claude_tokens
                .saturating_add(codex_tokens)
                .saturating_add(gemini_cli_tokens)
                .saturating_add(opencode_tokens),
            claude_tokens,
            codex_tokens,
            gemini_cli_tokens,
            opencode_tokens,
            cache_hit_percent,
            estimated_api_usd,
            daily,
            models,
            projects,
            updated_at: now,
        }
    }

    pub fn to_json(&self, include_projects: bool) -> Value {
        let mut obj = json!({
            "days": self.days,
            "hasActivity": self.total_tokens > 0 || self.total_sessions > 0,
            "totalSessions": self.total_sessions,
            "totalTokens": self.total_tokens,
            "claudeTokens": self.claude_tokens,
            "codexTokens": self.codex_tokens,
            "geminiCliTokens": self.gemini_cli_tokens,
            "opencodeTokens": self.opencode_tokens,
            "cacheHitPercent": self.cache_hit_percent.map(|v| (v * 10.0).round() / 10.0),
            "estimatedApiEquivalentUsd": (self.estimated_api_usd * 100.0).round() / 100.0,
            "daily": self.daily.iter().map(DailyAgentStat::to_json).collect::<Vec<_>>(),
            "models": self.models.iter().map(ModelStat::to_json).collect::<Vec<_>>(),
            "updatedAt": self.updated_at.to_rfc3339(),
        });
        if include_projects {
            obj["projects"] = json!(self
                .projects
                .iter()
                .map(RepoStat::to_json)
                .collect::<Vec<_>>());
        }
        obj
    }
}

fn merge_repo_slices(slices: &[Option<&[RepoStat]>], limit: usize) -> Vec<RepoStat> {
    let mut by_repo: HashMap<String, RepoStat> = HashMap::new();
    for list in slices.iter().flatten() {
        for r in *list {
            by_repo
                .entry(r.name.clone())
                .and_modify(|e| {
                    e.claude_tokens = e.claude_tokens.saturating_add(r.claude_tokens);
                    e.codex_tokens = e.codex_tokens.saturating_add(r.codex_tokens);
                    e.other_tokens = e.other_tokens.saturating_add(r.other_tokens);
                    e.sessions += r.sessions;
                    e.estimated_api_usd += r.estimated_api_usd;
                })
                .or_insert_with(|| r.clone());
        }
    }
    let mut repos: Vec<RepoStat> = by_repo.into_values().collect();
    repos.sort_by(|a, b| {
        b.total_tokens()
            .cmp(&a.total_tokens())
            .then_with(|| a.name.cmp(&b.name))
    });
    repos.truncate(limit);
    repos
}

pub fn default_sessions_dir() -> Option<PathBuf> {
    Some(dirs::home_dir()?.join(".codex").join("sessions"))
}

pub fn scan_default(now: DateTime<Utc>) -> Option<CodexLocalSummary> {
    let dir = default_sessions_dir()?;
    scan_directory(&dir, now)
}

pub fn scan_directory(root: &Path, now: DateTime<Utc>) -> Option<CodexLocalSummary> {
    let (records, scanned_files) = scan_records(root, now, 7)?;
    let cutoff_24h = now.timestamp() - 86_400;
    let recs_24h: Vec<&SessionRecord> = records
        .iter()
        .filter(|r| r.timestamp_secs >= cutoff_24h)
        .collect();
    let recs_7d_ref: Vec<&SessionRecord> = records.iter().collect();

    Some(CodexLocalSummary {
        last_24h: aggregate(&recs_24h),
        last_7d: aggregate(&recs_7d_ref),
        scanned_files,
        scanned_at: now,
    })
}

pub fn scan_period(
    root: &Path,
    now: DateTime<Utc>,
    days: u32,
) -> Option<(WindowStats, Vec<DailyBucket>, usize)> {
    let clamped = days.clamp(1, 30);
    let (records, scanned_files) = scan_records(root, now, clamped)?;
    let refs: Vec<&SessionRecord> = records.iter().collect();
    let stats = aggregate(&refs);

    let mut by_day: BTreeMap<String, (usize, u64, u64, u64, u64, f64)> = BTreeMap::new();
    for r in &records {
        let Some(dt) = DateTime::<Utc>::from_timestamp(r.timestamp_secs, 0) else {
            continue;
        };
        let day = dt.with_timezone(&Local).format("%Y-%m-%d").to_string();
        let cost = estimate_cost_usd(
            &r.model,
            r.uncached_input_tokens,
            r.output_tokens,
            r.cached_input_tokens,
        );
        let e = by_day.entry(day).or_insert((0, 0, 0, 0, 0, 0.0));
        e.0 += 1;
        e.1 = e.1.saturating_add(r.uncached_input_tokens);
        e.2 = e.2.saturating_add(r.output_tokens);
        e.3 = e.3.saturating_add(r.cached_input_tokens);
        e.4 = e.4.saturating_add(r.cache_write_tokens);
        e.5 += cost;
    }

    let daily = by_day
        .into_iter()
        .map(|(date, (sess, i, o, cr, cc, usd))| DailyBucket {
            date,
            sessions: sess,
            input_tokens: i,
            output_tokens: o,
            cache_read_tokens: cr,
            cache_creation_tokens: cc,
            estimated_api_usd: usd,
        })
        .collect();

    Some((stats, daily, scanned_files))
}

fn scan_records(root: &Path, now: DateTime<Utc>, days: u32) -> Option<(Vec<SessionRecord>, usize)> {
    let meta = fs::symlink_metadata(root).ok()?;
    if meta.file_type().is_symlink() || !meta.is_dir() {
        return None;
    }

    let cutoff = now.timestamp() - i64::from(days) * 86_400;
    let cutoff_date = (now - chrono::Duration::days(i64::from(days) + 1)).date_naive();
    let mut candidates: Vec<(PathBuf, i64, u32, u64)> = Vec::new();
    collect_jsonl(root, cutoff - 3600, cutoff_date, &mut candidates, 0, None, None);

    if candidates.is_empty() {
        return Some((Vec::new(), 0));
    }

    let mut active_paths: HashSet<PathBuf> = HashSet::with_capacity(candidates.len());
    let mut records: Vec<SessionRecord> = Vec::new();
    for (path, mtime_secs, mtime_nanos, size) in &candidates {
        active_paths.insert(path.clone());
        if let Some(rec) = record_for_file(path, *mtime_secs, *mtime_nanos, *size) {
            if rec.timestamp_secs >= cutoff && rec.timestamp_secs <= now.timestamp() + 300 {
                records.push(rec);
            }
        }
    }

    if let Ok(mut guard) = CODEX_CACHE.lock() {
        if guard.len() > active_paths.len() + 256 {
            guard.retain(|k, _| active_paths.contains(k));
        }
    }

    Some((records, candidates.len()))
}

/// Walks `~/.codex/sessions` pruning `YYYY`, `YYYY/MM`, and `YYYY/MM/DD` directories older than `cutoff_date`.
fn collect_jsonl(
    dir: &Path,
    min_mtime_secs: i64,
    cutoff_date: NaiveDate,
    out: &mut Vec<(PathBuf, i64, u32, u64)>,
    depth: usize,
    year_ctx: Option<i32>,
    month_ctx: Option<u32>,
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
            let name = entry.file_name();
            let name_str = name.to_string_lossy();
            let (next_year, next_month) = match depth {
                0 => {
                    if name_str.len() == 4 {
                        if let Ok(y) = name_str.parse::<i32>() {
                            if y < cutoff_date.year() {
                                continue;
                            }
                            (Some(y), None)
                        } else {
                            (None, None)
                        }
                    } else {
                        (None, None)
                    }
                }
                1 => {
                    if let (Some(y), true) = (year_ctx, name_str.len() == 2) {
                        if let Ok(m) = name_str.parse::<u32>() {
                            if (1..=12).contains(&m) {
                                if y == cutoff_date.year() && m < cutoff_date.month() {
                                    continue;
                                }
                                (Some(y), Some(m))
                            } else {
                                (Some(y), None)
                            }
                        } else {
                            (Some(y), None)
                        }
                    } else {
                        (year_ctx, None)
                    }
                }
                2 => {
                    if let (Some(y), Some(m), true) = (year_ctx, month_ctx, name_str.len() == 2) {
                        if let Ok(d) = name_str.parse::<u32>() {
                            if let Some(dir_date) = NaiveDate::from_ymd_opt(y, m, d) {
                                if dir_date < cutoff_date {
                                    continue;
                                }
                            }
                        }
                    }
                    (year_ctx, month_ctx)
                }
                _ => (year_ctx, month_ctx),
            };
            collect_jsonl(
                &path,
                min_mtime_secs,
                cutoff_date,
                out,
                depth + 1,
                next_year,
                next_month,
            );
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

fn record_for_file(
    path: &Path,
    mtime_secs: i64,
    mtime_nanos: u32,
    size: u64,
) -> Option<SessionRecord> {
    if let Ok(guard) = CODEX_CACHE.lock() {
        if let Some(hit) = guard.get(path) {
            if hit.mtime_secs == mtime_secs && hit.mtime_nanos == mtime_nanos && hit.size == size {
                return hit.record.clone();
            }
        }
    }
    let parsed = parse_rollout(path, mtime_secs);
    if let Ok(mut guard) = CODEX_CACHE.lock() {
        guard.insert(
            path.to_path_buf(),
            CachedSession {
                mtime_secs,
                mtime_nanos,
                size,
                record: parsed.clone(),
            },
        );
    }
    parsed
}

fn read_slice(file: &mut fs::File, offset: u64, len: usize) -> Vec<u8> {
    if file.seek(SeekFrom::Start(offset)).is_err() {
        return Vec::new();
    }
    let mut buf = Vec::with_capacity(len.min(TAIL_FALLBACK_BYTES));
    let _ = file.take(len as u64).read_to_end(&mut buf);
    buf
}

fn parse_rollout(path: &Path, fallback_ts: i64) -> Option<SessionRecord> {
    let (mut file, file_size) = process::safe_open_readonly(path, None)?;
    let head_len = usize::try_from(file_size.min(HEAD_BYTES as u64)).unwrap_or(HEAD_BYTES);
    let head = read_slice(&mut file, 0, head_len);
    let head_text = String::from_utf8_lossy(&head);

    let mut repo_name: Option<String> = None;
    let mut model = "codex".to_string();

    for line in head_text.lines() {
        if line.len() <= 16
            || (!line.contains("\"session_meta\"") && !line.contains("\"turn_context\""))
        {
            continue;
        }
        let Ok(obj) = serde_json::from_str::<RawMetaLine>(line) else {
            continue;
        };
        let (Some(kind), Some(payload)) = (obj.kind, obj.payload) else {
            continue;
        };
        if kind == "session_meta" {
            if repo_name.is_none() {
                repo_name = clean_repo_name(payload.cwd);
            }
        } else if kind == "turn_context" {
            if let Some(m) = payload.model.filter(|s| !s.is_empty()) {
                model = m.to_string();
            }
            if repo_name.is_none() {
                repo_name = clean_repo_name(payload.cwd);
            }
        }
    }

    let scan_tail = |file: &mut fs::File,
                     window: usize,
                     repo_out: &mut Option<String>|
     -> Option<(i64, u64, u64, u64, u64, Option<String>)> {
        let len = usize::try_from(file_size.min(window as u64)).unwrap_or(window);
        let offset = file_size.saturating_sub(len as u64);
        let owned_bytes;
        let bytes: &[u8] = if offset == 0 && len == head_len {
            &head
        } else {
            owned_bytes = read_slice(file, offset, len);
            &owned_bytes
        };
        let text = String::from_utf8_lossy(bytes);
        let mut lines: Vec<&str> = text.lines().collect();
        if offset > 0 && !lines.is_empty() {
            lines.remove(0); // Skip partial leading line after seek.
        }

        // Scan backwards so the final cumulative `total_token_usage` record is found immediately.
        let mut found_idx: Option<usize> = None;
        let mut found: Option<(i64, u64, u64, u64, u64)> = None;
        for (idx, line) in lines.iter().enumerate().rev() {
            if line.len() <= 20 || !line.contains("\"token_count\"") {
                continue;
            }
            let Ok(obj) = serde_json::from_str::<RawTokenLine>(line) else {
                continue;
            };
            let Some(payload) = obj.payload else {
                continue;
            };
            if payload.kind != Some("token_count") {
                continue;
            }
            let Some(totals) = payload.info.and_then(|i| i.total_token_usage) else {
                continue;
            };
            let uncached = totals.input_tokens.saturating_sub(totals.cached_input_tokens);
            let total = uncached
                .saturating_add(totals.cached_input_tokens)
                .saturating_add(totals.cache_write_input_tokens)
                .saturating_add(totals.output_tokens);
            if total == 0 {
                continue;
            }
            let ts = obj
                .timestamp
                .and_then(|s| DateTime::parse_from_rfc3339(s).ok())
                .map(|d| d.timestamp())
                .unwrap_or(fallback_ts);
            found = Some((
                ts,
                uncached,
                totals.cached_input_tokens,
                totals.cache_write_input_tokens,
                totals.output_tokens,
            ));
            found_idx = Some(idx);
            break;
        }
        let hit = found?;

        // Grab the closest preceding turn_context model/cwd in the tail if present.
        let mut tail_model: Option<String> = None;
        if let Some(end_idx) = found_idx {
            for line in lines[..end_idx].iter().rev() {
                if line.len() >= 4096 || !line.contains("\"turn_context\"") {
                    continue;
                }
                if let Ok(obj) = serde_json::from_str::<RawMetaLine>(line) {
                    if let Some(payload) = obj.payload {
                        if let Some(m) = payload.model.filter(|s| !s.is_empty()) {
                            tail_model = Some(m.to_string());
                        }
                        if repo_out.is_none() {
                            *repo_out = clean_repo_name(payload.cwd);
                        }
                        if tail_model.is_some() && repo_out.is_some() {
                            break;
                        }
                    }
                }
            }
        }
        Some((hit.0, hit.1, hit.2, hit.3, hit.4, tail_model))
    };

    let hit = scan_tail(&mut file, TAIL_INITIAL_BYTES, &mut repo_name).or_else(|| {
        if file_size > TAIL_INITIAL_BYTES as u64 {
            scan_tail(&mut file, TAIL_FALLBACK_BYTES, &mut repo_name)
        } else {
            None
        }
    })?;

    Some(SessionRecord {
        timestamp_secs: hit.0,
        repo_name,
        model: hit.5.unwrap_or(model),
        uncached_input_tokens: hit.1,
        cached_input_tokens: hit.2,
        cache_write_tokens: hit.3,
        output_tokens: hit.4,
    })
}

fn aggregate(records: &[&SessionRecord]) -> WindowStats {
    if records.is_empty() {
        return WindowStats::empty();
    }
    let mut total_in = 0u64;
    let mut total_out = 0u64;
    let mut total_read = 0u64;
    let mut total_create = 0u64;
    let mut total_cost = 0.0f64;
    let mut by_model: HashMap<String, ModelStat> = HashMap::new();
    let mut by_repo: HashMap<&str, (usize, u64, f64)> = HashMap::new();

    for r in records {
        total_in = total_in.saturating_add(r.uncached_input_tokens);
        total_out = total_out.saturating_add(r.output_tokens);
        total_read = total_read.saturating_add(r.cached_input_tokens);
        total_create = total_create.saturating_add(r.cache_write_tokens);
        let cost = estimate_cost_usd(
            &r.model,
            r.uncached_input_tokens,
            r.output_tokens,
            r.cached_input_tokens,
        );
        total_cost += cost;

        let key = r.model.to_ascii_lowercase();
        let entry = by_model.entry(key.clone()).or_insert_with(|| ModelStat {
            model: key,
            display_name: r.model.clone(),
            messages: 0,
            input_tokens: 0,
            output_tokens: 0,
            cache_read_tokens: 0,
            cache_creation_tokens: 0,
            estimated_api_usd: 0.0,
        });
        entry.messages += 1;
        entry.input_tokens = entry.input_tokens.saturating_add(r.uncached_input_tokens);
        entry.output_tokens = entry.output_tokens.saturating_add(r.output_tokens);
        entry.cache_read_tokens = entry.cache_read_tokens.saturating_add(r.cached_input_tokens);
        entry.cache_creation_tokens = entry
            .cache_creation_tokens
            .saturating_add(r.cache_write_tokens);
        entry.estimated_api_usd += cost;

        if let Some(repo) = r.repo_name.as_deref() {
            let tok = r
                .uncached_input_tokens
                .saturating_add(r.cached_input_tokens)
                .saturating_add(r.cache_write_tokens)
                .saturating_add(r.output_tokens);
            let e = by_repo.entry(repo).or_insert((0, 0, 0.0));
            e.0 += 1;
            e.1 = e.1.saturating_add(tok);
            e.2 += cost;
        }
    }

    let mut models: Vec<ModelStat> = by_model.into_values().collect();
    models.sort_by_key(|a| std::cmp::Reverse(a.total_tokens()));

    let mut repos: Vec<RepoStat> = by_repo
        .into_iter()
        .map(|(name, (sess, tok, cost))| RepoStat {
            name: name.to_string(),
            claude_tokens: 0,
            codex_tokens: tok,
            other_tokens: 0,
            sessions: sess,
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
        sessions: records.len(),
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

pub fn estimate_cost_usd(
    model: &str,
    uncached_input: u64,
    output: u64,
    cached_input: u64,
) -> f64 {
    let lower = model.to_ascii_lowercase();
    let (in_rate, out_rate, cached_rate) = if lower.contains("mini") || lower.contains("nano") {
        (0.40, 1.60, 0.10)
    } else if lower.contains("pro") {
        (15.0, 60.0, 1.50)
    } else {
        (2.50, 10.0, 0.25)
    };
    (uncached_input as f64 * in_rate + output as f64 * out_rate + cached_input as f64 * cached_rate)
        / 1_000_000.0
}

#[cfg(test)]
mod tests {
    use super::*;
    use chrono::Duration;

    #[test]
    fn scans_codex_rollout_head_and_tail_prunes_old_dates_and_builds_analytics() {
        let root = std::env::temp_dir().join(format!(
            "pulsarbar-codex-local-{}-{}",
            std::process::id(),
            Utc::now().timestamp_nanos_opt().unwrap_or(0)
        ));
        let now = Utc::now();
        let day_path = format!(
            "{:04}/{:02}/{:02}",
            now.year(),
            now.month(),
            now.day()
        );
        let day = root.join(day_path);
        fs::create_dir_all(&day).unwrap();
        let ancient = root.join("2020/01/01");
        fs::create_dir_all(&ancient).unwrap();
        let ts = (now - Duration::minutes(30)).to_rfc3339();
        let content = format!(
            "{{\"timestamp\":\"{ts}\",\"type\":\"session_meta\",\"payload\":{{\"id\":\"s1\",\"cwd\":\"/Users/dev/code/cleaner\"}}}}\n\
             {{\"timestamp\":\"{ts}\",\"type\":\"turn_context\",\"payload\":{{\"model\":\"gpt-6.3-astra\",\"cwd\":\"/Users/dev/code/cleaner\"}}}}\n\
             {{\"timestamp\":\"{ts}\",\"type\":\"event_msg\",\"payload\":{{\"type\":\"token_count\",\"info\":{{\"total_token_usage\":{{\"input_tokens\":1000000,\"cached_input_tokens\":950000,\"cache_write_input_tokens\":0,\"output_tokens\":20000,\"total_tokens\":1020000}}}}}}}}\n"
        );
        let file = day.join("rollout-1.jsonl");
        fs::write(&file, &content).unwrap();
        fs::write(ancient.join("old.jsonl"), &content).unwrap();
        #[cfg(unix)]
        std::os::unix::fs::symlink(&file, day.join("link.jsonl")).unwrap();

        let summary = scan_directory(&root, now).unwrap();
        assert_eq!(summary.scanned_files, 1);
        assert_eq!(summary.last_24h.sessions, 1);
        assert_eq!(summary.last_24h.input_tokens, 50_000);
        assert_eq!(summary.last_24h.cache_read_tokens, 950_000);
        assert_eq!(summary.last_7d.repos[0].name, "cleaner");

        let period = scan_period(&root, now, 14).unwrap();
        assert_eq!(period.0.sessions, 1);
        assert_eq!(period.1.len(), 1);
        let analytics = LocalAgentAnalytics::combine(None, Some(period), 14, now);
        assert_eq!(analytics.total_sessions, 1);
        assert_eq!(analytics.codex_tokens, 1_020_000);
        assert!(analytics.to_json(false).get("projects").is_none());
        assert!(analytics.to_json(true)["projects"].as_array().unwrap().len() == 1);

        let _ = fs::remove_dir_all(&root);
    }
}
