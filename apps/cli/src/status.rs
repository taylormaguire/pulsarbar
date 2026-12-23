//! Strictly on-demand provider incident status checker (`pulsarbar --status`).
//! Never runs in the background; queries official public status feeds over HTTPS with
//! `curl -q --proto =https --max-time 6 --max-filesize 262144` when explicitly invoked.

use chrono::{DateTime, Utc};
use pulsarbar_providers::process;
use serde_json::{json, Value};
use std::process::Stdio;
use tokio::{io::AsyncReadExt, process::Command, time};

const MAX_STATUS_BYTES: usize = 262_144;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ProviderHealth {
    pub provider: &'static str,
    pub name: &'static str,
    /// One of: "operational", "degraded", "outage", "unknown"
    pub state: &'static str,
    pub summary: String,
    pub url: &'static str,
}

pub async fn check_all(demo: bool) -> Vec<ProviderHealth> {
    if demo {
        return vec![
            ProviderHealth {
                provider: "claude",
                name: "Claude (Anthropic)",
                state: "operational",
                summary: "All Systems Operational".into(),
                url: "https://status.claude.com",
            },
            ProviderHealth {
                provider: "codex",
                name: "ChatGPT / Codex (OpenAI)",
                state: "operational",
                summary: "All Systems Operational".into(),
                url: "https://status.openai.com",
            },
            ProviderHealth {
                provider: "gemini",
                name: "Gemini / Antigravity (Google)",
                state: "operational",
                summary: "No active Gemini / Vertex AI incidents".into(),
                url: "https://status.cloud.google.com",
            },
            ProviderHealth {
                provider: "grok",
                name: "Grok (xAI)",
                state: "operational",
                summary: "Operational".into(),
                url: "https://status.x.ai",
            },
            ProviderHealth {
                provider: "amp",
                name: "AMP Code (Sourcegraph)",
                state: "operational",
                summary: "All Systems Operational".into(),
                url: "https://www.sourcegraphstatus.com",
            },
        ];
    }

    let (claude, codex, gemini, grok, amp) = tokio::join!(
        check_statuspage("claude", "Claude (Anthropic)", "https://status.claude.com/api/v2/status.json", "https://status.claude.com"),
        check_statuspage("codex", "ChatGPT / Codex (OpenAI)", "https://status.openai.com/api/v2/status.json", "https://status.openai.com"),
        check_gcp_gemini(),
        check_xai_feed(),
        check_statuspage("amp", "AMP Code (Sourcegraph)", "https://www.sourcegraphstatus.com/api/v2/status.json", "https://www.sourcegraphstatus.com"),
    );
    vec![claude, codex, gemini, grok, amp]
}

async fn fetch_https(url: &str) -> Result<String, String> {
    let curl = process::system_executable("curl")?;
    let mut cmd = Command::new(&curl);
    cmd.args([
        "-q",
        "--silent",
        "--show-error",
        "--fail",
        "--proto",
        "=https",
        "--max-time",
        "6",
        "--max-filesize",
        "262144",
        "--header",
        "Accept: application/json, application/xml, text/xml;q=0.9",
        "--user-agent",
        "PULSARBAR-CLI",
        "--",
        url,
    ])
    .stdin(Stdio::null())
    .stdout(Stdio::piped())
    .stderr(Stdio::null())
    .kill_on_drop(true);

    let mut child = cmd.spawn().map_err(|_| "Could not launch curl.".to_string())?;
    let mut stdout = child
        .stdout
        .take()
        .ok_or_else(|| "Missing stdout pipe.".to_string())?;
    let mut buf = Vec::with_capacity(4096);
    let read_res = time::timeout(std::time::Duration::from_secs(7), async {
        let mut limited = (&mut stdout).take(MAX_STATUS_BYTES as u64 + 1);
        limited.read_to_end(&mut buf).await
    })
    .await;
    let _ = child.wait().await;
    match read_res {
        Ok(Ok(_)) if buf.len() <= MAX_STATUS_BYTES => {
            String::from_utf8(buf).map_err(|_| "Invalid UTF-8 status response.".into())
        }
        Ok(Ok(_)) => Err("Status response exceeded 256 KB safety limit.".into()),
        _ => Err("Status check timed out or failed.".into()),
    }
}

fn sanitize_text(s: &str) -> String {
    s.chars()
        .filter(|c| !c.is_control())
        .take(120)
        .collect::<String>()
        .trim()
        .to_string()
}

pub(crate) fn parse_statuspage_json(
    provider: &'static str,
    name: &'static str,
    page_url: &'static str,
    body: &str,
) -> ProviderHealth {
    let Ok(v) = serde_json::from_str::<Value>(body) else {
        return ProviderHealth {
            provider,
            name,
            state: "unknown",
            summary: "Unrecognized status payload".into(),
            url: page_url,
        };
    };
    let indicator = v["status"]["indicator"].as_str().unwrap_or("unknown");
    let desc = v["status"]["description"]
        .as_str()
        .map(sanitize_text)
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| "Status unavailable".into());
    let state = match indicator {
        "none" => "operational",
        "minor" | "maintenance" => "degraded",
        "major" | "critical" => "outage",
        _ => "unknown",
    };
    ProviderHealth {
        provider,
        name,
        state,
        summary: desc,
        url: page_url,
    }
}

async fn check_statuspage(
    provider: &'static str,
    name: &'static str,
    api_url: &str,
    page_url: &'static str,
) -> ProviderHealth {
    match fetch_https(api_url).await {
        Ok(body) => parse_statuspage_json(provider, name, page_url, &body),
        Err(_) => ProviderHealth {
            provider,
            name,
            state: "unknown",
            summary: "Unreachable (check status page)".into(),
            url: page_url,
        },
    }
}

async fn check_gcp_gemini() -> ProviderHealth {
    const PAGE: &str = "https://status.cloud.google.com";
    let Ok(body) = fetch_https("https://status.cloud.google.com/incidents.json").await else {
        return ProviderHealth {
            provider: "gemini",
            name: "Gemini / Antigravity (Google)",
            state: "unknown",
            summary: "Unreachable (check status page)".into(),
            url: PAGE,
        };
    };
    let Ok(Value::Array(items)) = serde_json::from_str::<Value>(&body) else {
        return ProviderHealth {
            provider: "gemini",
            name: "Gemini / Antigravity (Google)",
            state: "unknown",
            summary: "Unrecognized incident feed".into(),
            url: PAGE,
        };
    };
    for inc in items.iter().take(40) {
        if !inc["end"].is_null() {
            continue;
        }
        let service = inc["service_name"].as_str().unwrap_or("");
        let desc = inc["external_desc"].as_str().unwrap_or("");
        let lower = format!("{service} {desc}").to_ascii_lowercase();
        if lower.contains("gemini") || lower.contains("vertex") || lower.contains("generative") {
            let sev = inc["severity"].as_str().unwrap_or("medium");
            let state = if sev.eq_ignore_ascii_case("high") {
                "outage"
            } else {
                "degraded"
            };
            return ProviderHealth {
                provider: "gemini",
                name: "Gemini / Antigravity (Google)",
                state,
                summary: sanitize_text(if !desc.is_empty() { desc } else { service }),
                url: PAGE,
            };
        }
    }
    ProviderHealth {
        provider: "gemini",
        name: "Gemini / Antigravity (Google)",
        state: "operational",
        summary: "No active Gemini / Vertex AI incidents".into(),
        url: PAGE,
    }
}

async fn check_xai_feed() -> ProviderHealth {
    const PAGE: &str = "https://status.x.ai";
    let Ok(body) = fetch_https("https://status.x.ai/feed.xml").await else {
        return ProviderHealth {
            provider: "grok",
            name: "Grok (xAI)",
            state: "unknown",
            summary: "Unreachable (check status page)".into(),
            url: PAGE,
        };
    };
    // Check if the most recent RSS <item> reports an ongoing/unresolved incident.
    if let Some(start) = body.find("<item>") {
        let slice = &body[start..body.len().min(start + 2048)];
        let lower = slice.to_ascii_lowercase();
        let active = (lower.contains("investigating")
            || lower.contains("identified")
            || lower.contains("degraded")
            || lower.contains("outage"))
            && !lower.contains("resolved");
        if active {
            let title = extract_xml_tag(slice, "title")
                .map(|s| sanitize_text(&s))
                .filter(|s| !s.is_empty())
                .unwrap_or_else(|| "Active incident reported".into());
            return ProviderHealth {
                provider: "grok",
                name: "Grok (xAI)",
                state: if lower.contains("outage") {
                    "outage"
                } else {
                    "degraded"
                },
                summary: title,
                url: PAGE,
            };
        }
    }
    ProviderHealth {
        provider: "grok",
        name: "Grok (xAI)",
        state: "operational",
        summary: "No active incidents in status feed".into(),
        url: PAGE,
    }
}

fn extract_xml_tag(xml: &str, tag: &str) -> Option<String> {
    let open = format!("<{tag}>");
    let close = format!("</{tag}>");
    let s = xml.find(&open)? + open.len();
    let e = xml[s..].find(&close)?;
    let raw = xml[s..s + e].trim();
    let stripped = raw
        .strip_prefix("<![CDATA[")
        .and_then(|v| v.strip_suffix("]]>"))
        .unwrap_or(raw);
    Some(stripped.to_string())
}

pub fn format_status_report(items: &[ProviderHealth], as_json: bool, now: DateTime<Utc>) -> String {
    if as_json {
        let rows: Vec<Value> = items
            .iter()
            .map(|h| {
                json!({
                    "provider": h.provider,
                    "name": h.name,
                    "state": h.state,
                    "summary": h.summary,
                    "url": h.url,
                })
            })
            .collect();
        return format!(
            "{}\n",
            json!({
                "checkedAt": now.to_rfc3339(),
                "providers": rows,
            })
        );
    }
    let mut out = String::from("PULSARBAR · Live Provider Status (On-Demand)\n\n");
    for h in items {
        let badge = match h.state {
            "operational" => "OK      ",
            "degraded" => "DEGRADED",
            "outage" => "OUTAGE  ",
            _ => "UNKNOWN ",
        };
        out.push_str(&format!("  {badge}  {:<30} {}\n", h.name, h.summary));
    }
    out
}
