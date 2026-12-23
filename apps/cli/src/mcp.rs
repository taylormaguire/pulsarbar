//! Strictly read-only, zero-telemetry Model Context Protocol (MCP) server over stdio.
//! Exposes sanitized local usage headroom, history summaries, and local coding agent telemetry
//! so AI coding agents can check quota capacity without ever accessing credentials, emails,
//! or private repository names (unless explicitly opted in).

use crate::{
    data::{self, Dashboard, Provider},
    source::Options,
};
use chrono::Utc;
use pulsarbar_providers::{claude_code, codex_local, copilot};
use serde_json::{Value, json};
use std::{
    io::{self, BufRead, Write},
    path::PathBuf,
    sync::Mutex,
    time::SystemTime,
};

const MAX_LINE_BYTES: usize = 256 * 1024;
const PROTOCOL_VERSION: &str = "2024-11-05";

struct CachedBoard {
    path: PathBuf,
    mtime: SystemTime,
    len: u64,
    provider: Option<Provider>,
    board: Dashboard,
}

static MCP_BOARD_CACHE: Mutex<Option<CachedBoard>> = Mutex::new(None);

fn load_cached_board(opts: &Options) -> Dashboard {
    if opts.demo {
        return opts.cached().unwrap_or_default();
    }
    let Ok(path) = opts.path() else {
        return Dashboard::default();
    };
    let fp = data::file_fingerprint(&path);
    if let Some((mtime, len)) = fp
        && let Ok(guard) = MCP_BOARD_CACHE.lock()
        && let Some(ref hit) = *guard
        && hit.path == path
        && hit.mtime == mtime
        && hit.len == len
        && hit.provider == opts.provider
    {
        return hit.board.clone();
    }
    let board = opts.cached().unwrap_or_default();
    if let Some((mtime, len)) = fp
        && let Ok(mut guard) = MCP_BOARD_CACHE.lock()
    {
        *guard = Some(CachedBoard {
            path,
            mtime,
            len,
            provider: opts.provider,
            board: board.clone(),
        });
    }
    board
}

/// Strictly bounded line reader using `fill_buf()` / `consume()` so an adversarial sender
/// omitting `\n` can never exhaust heap memory (fixes unbounded `read_line` OOM DoS).
pub(crate) fn read_bounded_line<R: BufRead>(
    reader: &mut R,
    out: &mut Vec<u8>,
    max_bytes: usize,
) -> io::Result<Option<bool>> {
    out.clear();
    let mut oversized = false;
    let mut saw_any = false;
    loop {
        let buf = reader.fill_buf()?;
        if buf.is_empty() {
            return Ok(saw_any.then_some(oversized));
        }
        saw_any = true;
        let nl = buf.iter().position(|&b| b == b'\n');
        let take = nl.map_or(buf.len(), |i| i + 1);
        if !oversized {
            if out.len() + take > max_bytes {
                oversized = true;
                out.clear();
            } else {
                out.extend_from_slice(&buf[..take]);
            }
        }
        reader.consume(take);
        if nl.is_some() {
            return Ok(Some(oversized));
        }
    }
}

pub fn run_stdio(opts: &Options) -> Result<(), String> {
    let stdin = io::stdin();
    let stdout = io::stdout();
    let mut reader = io::BufReader::new(stdin.lock());
    let mut writer = stdout.lock();
    let mut line_bytes = Vec::with_capacity(4096);

    loop {
        let status = read_bounded_line(&mut reader, &mut line_bytes, MAX_LINE_BYTES)
            .map_err(|_| "MCP stdin closed unexpectedly.".to_string())?;
        let Some(oversized) = status else {
            break;
        };
        if oversized {
            let err = json!({
                "jsonrpc": "2.0",
                "id": Value::Null,
                "error": {"code": -32600, "message": "Request exceeded 256 KB limit."}
            });
            if writeln!(writer, "{err}").is_err() || writer.flush().is_err() {
                break;
            }
            continue;
        }
        let Ok(line) = std::str::from_utf8(&line_bytes) else {
            let err = json!({
                "jsonrpc": "2.0",
                "id": Value::Null,
                "error": {"code": -32700, "message": "Invalid UTF-8 input"}
            });
            if writeln!(writer, "{err}").is_err() || writer.flush().is_err() {
                break;
            }
            continue;
        };
        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }
        if let Some(response) = handle_message(trimmed, opts)
            && (writeln!(writer, "{response}").is_err() || writer.flush().is_err())
        {
            break;
        }
    }
    Ok(())
}

pub fn handle_message(line: &str, opts: &Options) -> Option<Value> {
    let req: Value = match serde_json::from_str(line) {
        Ok(v) => v,
        Err(_) => {
            return Some(json!({
                "jsonrpc": "2.0",
                "id": Value::Null,
                "error": {"code": -32700, "message": "Parse error"}
            }));
        }
    };
    let id = req.get("id").cloned();
    let method = req.get("method").and_then(Value::as_str).unwrap_or("");
    let params = req.get("params").cloned().unwrap_or_else(|| json!({}));

    // Notifications carry no `id` and expect no reply.
    let id = id?;

    let result = match method {
        "initialize" => Ok(json!({
            "protocolVersion": PROTOCOL_VERSION,
            "capabilities": { "tools": {} },
            "serverInfo": {
                "name": "pulsarbar",
                "version": env!("CARGO_PKG_VERSION")
            },
            "instructions": "Read-only local PULSARBAR telemetry. Never contains credentials, account emails, or private repo names unless explicitly requested."
        })),
        "ping" => Ok(json!({})),
        "tools/list" => Ok(json!({ "tools": tool_definitions() })),
        "tools/call" => call_tool(&params, opts),
        _ => Err((-32601, format!("Method not found: {method}"))),
    };

    Some(match result {
        Ok(res) => json!({ "jsonrpc": "2.0", "id": id, "result": res }),
        Err((code, message)) => json!({
            "jsonrpc": "2.0",
            "id": id,
            "error": { "code": code, "message": message }
        }),
    })
}

fn tool_definitions() -> Value {
    json!([
        {
            "name": "pulsarbar_usage_summary",
            "description": "Read current local AI quota usage percentages, pace status, and reset countdowns across connected providers (no emails, tokens, or account IDs).",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "provider": {
                        "type": "string",
                        "enum": ["claude", "codex", "gemini", "amp", "grok"],
                        "description": "Optional filter for a single provider."
                    }
                },
                "additionalProperties": false
            }
        },
        {
            "name": "pulsarbar_best_provider",
            "description": "Rank connected AI subscriptions by highest remaining quota headroom (excluding stale readings and expired windows) so an agent knows which provider has the most capacity right now.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "exclude": {
                        "type": "array",
                        "items": { "type": "string" },
                        "description": "Optional provider IDs to exclude (e.g. [\"grok\"])."
                    }
                },
                "additionalProperties": false
            }
        },
        {
            "name": "pulsarbar_history_overview",
            "description": "Summarize multi-week peak usage pressure and AMP spend from PULSARBAR's local 26-week archive.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "weeks": {
                        "type": "integer",
                        "minimum": 1,
                        "maximum": 26,
                        "description": "Number of recent calendar weeks to summarize (default 12)."
                    }
                },
                "additionalProperties": false
            }
        },
        {
            "name": "pulsarbar_claude_code_stats",
            "description": "Read local 24-hour and 7-day Claude Code session counts, token totals, cache hit rate, model breakdown, and estimated API equivalent directly from ~/.claude/projects (repo folder names omitted by default).",
            "inputSchema": {
                "type": "object",
                "properties": {},
                "additionalProperties": false
            }
        },
        {
            "name": "pulsarbar_local_agent_stats",
            "description": "Read combined local 24-hour and 7-day Claude Code + Codex CLI session telemetry, cache hit rate, and estimated API equivalent (set includeRepos: true to include local repository folder names).",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "includeRepos": {
                        "type": "boolean",
                        "description": "Optional opt-in to include top repository folder names (default false)."
                    }
                },
                "additionalProperties": false
            }
        },
        {
            "name": "pulsarbar_agents_daily",
            "description": "Read unified daily and per-model token & estimated API-equivalent cost analytics across Claude Code and Codex CLI for up to 30 days.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "days": {
                        "type": "integer",
                        "minimum": 1,
                        "maximum": 30,
                        "description": "Number of trailing days to include (default 7, max 30)."
                    },
                    "includeProjects": {
                        "type": "boolean",
                        "description": "Optional opt-in to include per-project folder names (default false)."
                    }
                },
                "additionalProperties": false
            }
        },
        {
            "name": "pulsarbar_upcoming_resets",
            "description": "List upcoming 5-hour resets, weekly quota resets, and expiring manual reset vouchers in chronological order.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "limit": {
                        "type": "integer",
                        "minimum": 1,
                        "maximum": 30,
                        "description": "Maximum upcoming events to return (default 10)."
                    }
                },
                "additionalProperties": false
            }
        },
        {
            "name": "pulsarbar_copilot_quota",
            "description": "Query GitHub Copilot premium-request, chat, and inline completion quota via the local signed-in `gh` CLI (read-only, zero credentials exposed).",
            "inputSchema": {
                "type": "object",
                "properties": {},
                "additionalProperties": false
            }
        }
    ])
}

fn call_tool(params: &Value, opts: &Options) -> Result<Value, (i32, String)> {
    let name = params
        .get("name")
        .and_then(Value::as_str)
        .ok_or((-32602, "Missing tool name.".to_string()))?;
    let args = params
        .get("arguments")
        .cloned()
        .unwrap_or_else(|| json!({}));

    let payload = match name {
        "pulsarbar_usage_summary" => {
            let mut local_opts = opts.clone();
            if let Some(p) = args.get("provider").and_then(Value::as_str) {
                local_opts.provider = parse_provider(p);
            }
            let board = load_cached_board(&local_opts);
            usage_summary_json(&board)
        }
        "pulsarbar_best_provider" => {
            let board = load_cached_board(opts);
            let excluded: Vec<String> = args
                .get("exclude")
                .and_then(Value::as_array)
                .into_iter()
                .flatten()
                .filter_map(Value::as_str)
                .map(|s| s.to_ascii_lowercase())
                .collect();
            best_provider_json(&board, &excluded)
        }
        "pulsarbar_history_overview" => {
            let weeks = args
                .get("weeks")
                .and_then(Value::as_u64)
                .unwrap_or(12)
                .clamp(1, 26) as usize;
            let board = load_cached_board(opts);
            history_overview_json(&board, weeks)
        }
        "pulsarbar_claude_code_stats" => {
            if opts.demo {
                json!({
                    "hasActivity": false,
                    "demo": true,
                    "message": "Demo mode does not read local ~/.claude/projects transcripts."
                })
            } else {
                match claude_code::scan_default(Utc::now()) {
                    Some(summary) => summary.to_json_with_repos(false),
                    None => json!({
                        "hasActivity": false,
                        "message": "No local ~/.claude/projects transcripts found."
                    }),
                }
            }
        }
        "pulsarbar_local_agent_stats" => {
            let include_repos = args
                .get("includeRepos")
                .and_then(Value::as_bool)
                .unwrap_or(false);
            if opts.demo {
                codex_local::LocalAgentSummary::combine(None, None, Utc::now())
                    .to_json_with_repos(include_repos)
            } else {
                codex_local::LocalAgentSummary::scan_default(Utc::now())
                    .to_json_with_repos(include_repos)
            }
        }
        "pulsarbar_agents_daily" => {
            let days = args
                .get("days")
                .and_then(Value::as_u64)
                .unwrap_or(7)
                .clamp(1, 30) as u32;
            let include_projects = args
                .get("includeProjects")
                .and_then(Value::as_bool)
                .unwrap_or(false);
            if opts.demo {
                codex_local::LocalAgentAnalytics::combine(None, None, days, Utc::now())
                    .to_json(include_projects)
            } else {
                codex_local::LocalAgentAnalytics::scan_default(Utc::now(), days)
                    .to_json(include_projects)
            }
        }
        "pulsarbar_upcoming_resets" => {
            let limit = args
                .get("limit")
                .and_then(Value::as_u64)
                .unwrap_or(10)
                .clamp(1, 30) as usize;
            let board = load_cached_board(opts);
            upcoming_resets_json(&board, limit)
        }
        "pulsarbar_copilot_quota" => {
            let now = Utc::now();
            if opts.demo {
                copilot::demo_snapshot(now).to_json()
            } else {
                match copilot::fetch_via_gh_blocking(now) {
                    Ok(snap) => snap.to_json(),
                    Err(msg) => json!({
                        "provider": "copilot",
                        "available": false,
                        "message": msg,
                    }),
                }
            }
        }
        _ => return Err((-32602, format!("Unknown tool: {name}"))),
    };

    let text = serde_json::to_string_pretty(&payload)
        .map_err(|_| (-32603, "Failed to serialize tool response.".to_string()))?;
    Ok(json!({
        "content": [{ "type": "text", "text": text }],
        "isError": false
    }))
}

fn parse_provider(s: &str) -> Option<Provider> {
    match s.to_ascii_lowercase().as_str() {
        "claude" => Some(Provider::Claude),
        "codex" => Some(Provider::Codex),
        "gemini" => Some(Provider::Gemini),
        "amp" => Some(Provider::Amp),
        "grok" => Some(Provider::Grok),
        _ => None,
    }
}

fn usage_summary_json(board: &Dashboard) -> Value {
    let now = Utc::now();
    let providers: Vec<Value> = board
        .accounts
        .iter()
        .map(|a| {
            let r = &a.reading;
            let limits: Vec<Value> = r
                .limits
                .iter()
                .map(|w| {
                    json!({
                        "window": w.name,
                        "usedPercent": (w.used * 10.0).round() / 10.0,
                        "remainingPercent": ((100.0 - w.used).clamp(0.0, 100.0) * 10.0).round() / 10.0,
                        "resetsAt": w.reset.map(|d| d.to_rfc3339()),
                        "pace": w.pace(now),
                    })
                })
                .collect();
            json!({
                "provider": r.provider.id(),
                "providerName": r.provider.name(),
                "accountIndex": r.account,
                "plan": r.plan,
                "fetchedAt": r.fetched_at.to_rfc3339(),
                "limits": limits,
                "manualResetsAvailable": r.reset_count,
            })
        })
        .collect();
    json!({
        "generatedAt": now.to_rfc3339(),
        "count": providers.len(),
        "providers": providers,
    })
}

fn best_provider_json(board: &Dashboard, excluded: &[String]) -> Value {
    let now = Utc::now();
    let has_fresh = board.accounts.iter().any(|a| !a.reading.stale(now));
    let mut ranked: Vec<(f64, i64, Value)> = Vec::new();
    for a in &board.accounts {
        let r = &a.reading;
        let id = r.provider.id().to_string();
        if excluded.contains(&id) || r.limits.is_empty() {
            continue;
        }
        if has_fresh && r.stale(now) {
            continue;
        }
        let live: Vec<&crate::data::Limit> = r
            .limits
            .iter()
            .filter(|w| w.reset.is_none_or(|t| t > now))
            .collect();
        let active: Vec<&crate::data::Limit> = if live.is_empty() {
            r.limits.iter().collect()
        } else {
            live
        };
        let pool: Vec<&crate::data::Limit> = if r.provider == Provider::Gemini {
            let g: Vec<&crate::data::Limit> = active
                .iter()
                .copied()
                .filter(|w| w.name.to_ascii_lowercase().contains("gemini"))
                .collect();
            if g.is_empty() { active } else { g }
        } else {
            active
        };
        let Some(tightest) = pool.into_iter().max_by(|x, y| x.used.total_cmp(&y.used)) else {
            continue;
        };
        let peak_used = tightest.used;
        let headroom = (100.0 - peak_used).clamp(0.0, 100.0);
        let reset_ts = tightest.reset.map(|d| d.timestamp()).unwrap_or(i64::MAX);
        ranked.push((
            headroom,
            reset_ts,
            json!({
                "provider": id,
                "providerName": r.provider.name(),
                "accountIndex": r.account,
                "plan": r.plan,
                "headroomPercent": (headroom * 10.0).round() / 10.0,
                "peakUsedPercent": (peak_used * 10.0).round() / 10.0,
                "tightestWindow": tightest.name,
                "resetsAt": tightest.reset.map(|d| d.to_rfc3339()),
                "manualResetsAvailable": r.reset_count,
            }),
        ));
    }
    ranked.sort_by(|a, b| b.0.total_cmp(&a.0).then_with(|| a.1.cmp(&b.1)));
    let items: Vec<Value> = ranked.into_iter().map(|(_, _, v)| v).collect();
    let recommended = items.first().cloned();
    json!({
        "recommended": recommended,
        "ranked": items,
    })
}

fn history_overview_json(board: &Dashboard, weeks: usize) -> Value {
    let series: Vec<Value> = board
        .accounts
        .iter()
        .map(|a| {
            let r = &a.reading;
            let recent_weeks: Vec<&crate::data::Week> = a.weeks.values().rev().take(weeks).collect();
            let peaks: Vec<f64> = recent_weeks
                .iter()
                .filter_map(|w| w.peaks.values().copied().reduce(f64::max))
                .collect();
            let avg = if peaks.is_empty() {
                None
            } else {
                Some((peaks.iter().sum::<f64>() / peaks.len() as f64 * 10.0).round() / 10.0)
            };
            let peak = peaks.iter().copied().reduce(f64::max);
            let high_pressure = peaks.iter().filter(|p| **p >= 90.0).count();
            let limit_hits = peaks.iter().filter(|p| **p >= 100.0).count();
            let amp_spend: f64 = recent_weeks.iter().filter_map(|w| w.cost).sum();
            json!({
                "provider": r.provider.id(),
                "providerName": r.provider.name(),
                "accountIndex": r.account,
                "recordedWeeks": peaks.len(),
                "averagePeakPercent": avg,
                "maxPeakPercent": peak,
                "highPressureWeeks": high_pressure,
                "limitHitWeeks": limit_hits,
                "ampSpendUsd": if amp_spend > 0.0 { Some((amp_spend * 100.0).round() / 100.0) } else { None },
            })
        })
        .collect();
    json!({
        "rangeWeeks": weeks,
        "series": series,
    })
}

fn upcoming_resets_json(board: &Dashboard, limit: usize) -> Value {
    let now = Utc::now();
    let mut events: Vec<(i64, Value)> = Vec::new();
    for a in &board.accounts {
        let r = &a.reading;
        for w in &r.limits {
            if let Some(reset) = w.reset
                && reset > now
            {
                events.push((
                    reset.timestamp(),
                    json!({
                        "provider": r.provider.id(),
                        "providerName": r.provider.name(),
                        "kind": "quotaReset",
                        "window": w.name,
                        "usedPercent": (w.used * 10.0).round() / 10.0,
                        "resetsAt": reset.to_rfc3339(),
                    }),
                ));
            }
        }
        for mr in &r.resets {
            if let Some(exp) = mr.expires
                && exp > now
            {
                events.push((
                    exp.timestamp(),
                    json!({
                        "provider": r.provider.id(),
                        "providerName": r.provider.name(),
                        "kind": "manualResetExpiry",
                        "title": mr.name,
                        "expiresAt": exp.to_rfc3339(),
                    }),
                ));
            }
        }
    }
    events.sort_by_key(|(ts, _)| *ts);
    let list: Vec<Value> = events.into_iter().take(limit).map(|(_, v)| v).collect();
    json!({
        "generatedAt": now.to_rfc3339(),
        "count": list.len(),
        "events": list,
    })
}
