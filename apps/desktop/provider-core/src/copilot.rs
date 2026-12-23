//! Read-only GitHub Copilot quota adapter via the user's already-authenticated `gh` CLI
//! (`gh api /copilot_internal/user`). PulsarBar never stores, reads, or logs GitHub tokens.

use crate::process;
use chrono::{DateTime, Duration, Utc};
use serde_json::{json, Value};
use std::{
    collections::HashMap,
    io::Read,
    process::{Command as StdCommand, Stdio},
};

const MAX_COPILOT_BYTES: usize = 256 * 1024;

#[derive(Debug, Clone, PartialEq)]
pub struct CopilotQuotaBucket {
    pub id: &'static str,
    pub label: &'static str,
    pub entitlement: u64,
    pub remaining: f64,
    pub percent_remaining: f64,
    pub used_percent: f64,
    pub unlimited: bool,
    pub overage_permitted: bool,
}

impl CopilotQuotaBucket {
    pub fn to_json(&self) -> Value {
        json!({
            "id": self.id,
            "label": self.label,
            "entitlement": self.entitlement,
            "remaining": (self.remaining * 10.0).round() / 10.0,
            "percentRemaining": (self.percent_remaining * 10.0).round() / 10.0,
            "usedPercent": (self.used_percent * 10.0).round() / 10.0,
            "unlimited": self.unlimited,
            "overagePermitted": self.overage_permitted,
        })
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct CopilotQuotaSnapshot {
    pub plan: String,
    pub sku: Option<String>,
    pub resets_at: Option<DateTime<Utc>>,
    pub buckets: Vec<CopilotQuotaBucket>,
    pub fetched_at: DateTime<Utc>,
}

impl CopilotQuotaSnapshot {
    pub fn to_json(&self) -> Value {
        json!({
            "provider": "copilot",
            "providerName": "GitHub Copilot",
            "plan": self.plan,
            "sku": self.sku,
            "resetsAt": self.resets_at.map(|d| d.to_rfc3339()),
            "buckets": self.buckets.iter().map(CopilotQuotaBucket::to_json).collect::<Vec<_>>(),
            "fetchedAt": self.fetched_at.to_rfc3339(),
        })
    }
}

fn sanitize(raw: &str, max_len: usize) -> String {
    raw.chars()
        .filter(|c| !c.is_control())
        .take(max_len)
        .collect::<String>()
        .trim()
        .to_string()
}

fn parse_bucket(obj: &Value, id: &'static str, label: &'static str) -> Option<CopilotQuotaBucket> {
    if !obj.is_object() {
        return None;
    }
    let unlimited = obj["unlimited"].as_bool().unwrap_or(false);
    let entitlement = obj["entitlement"].as_u64().unwrap_or(0);
    let remaining = obj["quota_remaining"]
        .as_f64()
        .or_else(|| obj["remaining"].as_f64())
        .filter(|v| v.is_finite() && *v >= 0.0)
        .unwrap_or(0.0);
    let percent_remaining = if unlimited {
        100.0
    } else if let Some(p) = obj["percent_remaining"].as_f64().filter(|v| v.is_finite()) {
        p.clamp(0.0, 100.0)
    } else if entitlement > 0 {
        ((remaining / entitlement as f64) * 100.0).clamp(0.0, 100.0)
    } else {
        100.0
    };
    let used_percent = (100.0 - percent_remaining).clamp(0.0, 100.0);
    let overage_permitted = obj["overage_permitted"].as_bool().unwrap_or(false);
    Some(CopilotQuotaBucket {
        id,
        label,
        entitlement,
        remaining,
        percent_remaining,
        used_percent,
        unlimited,
        overage_permitted,
    })
}

pub fn parse_copilot_user_json(raw: &str, now: DateTime<Utc>) -> Result<CopilotQuotaSnapshot, String> {
    if raw.len() > MAX_COPILOT_BYTES {
        return Err("Copilot quota response exceeded 256 KB limit.".into());
    }
    let v: Value =
        serde_json::from_str(raw).map_err(|_| "Invalid GitHub Copilot quota response.".to_string())?;
    let snapshots = v
        .get("quota_snapshots")
        .filter(|s| s.is_object())
        .ok_or_else(|| "GitHub Copilot response did not include quota_snapshots.".to_string())?;

    let mut buckets = Vec::new();
    for (key, id, label) in [
        ("premium_interactions", "premium_interactions", "Premium requests"),
        ("chat", "chat", "Copilot Chat"),
        ("completions", "completions", "Inline completions"),
    ] {
        if let Some(b) = snapshots.get(key).and_then(|o| parse_bucket(o, id, label)) {
            buckets.push(b);
        }
    }
    if buckets.is_empty() {
        return Err("No Copilot quota buckets found in response.".into());
    }

    let plan = v["copilot_plan"]
        .as_str()
        .map(|s| sanitize(s, 32))
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| "Copilot".into());
    let sku = v["access_type_sku"]
        .as_str()
        .map(|s| sanitize(s, 48))
        .filter(|s| !s.is_empty());
    let resets_at = v["quota_reset_date_utc"]
        .as_str()
        .or_else(|| v["quota_reset_date"].as_str())
        .and_then(|s| DateTime::parse_from_rfc3339(s).ok())
        .map(|d| d.with_timezone(&Utc));

    Ok(CopilotQuotaSnapshot {
        plan,
        sku,
        resets_at,
        buckets,
        fetched_at: now,
    })
}

pub async fn fetch_via_gh(now: DateTime<Utc>) -> Result<CopilotQuotaSnapshot, String> {
    let gh = tokio::task::spawn_blocking(|| process::executable("gh", None))
        .await
        .map_err(|_| "Could not locate gh CLI.".to_string())?
        .map_err(|_| "Install and sign in to GitHub CLI (`gh auth login`) to read Copilot quota.".to_string())?;
    let args = vec![
        "api".to_string(),
        "-H".to_string(),
        "Accept: application/vnd.github+json".to_string(),
        "/copilot_internal/user".to_string(),
    ];
    let text = process::run(&gh, &args, &HashMap::new())
        .await
        .map_err(|_| "Could not query GitHub Copilot quota via `gh api /copilot_internal/user`.".to_string())?;
    parse_copilot_user_json(&text, now)
}

pub fn fetch_via_gh_blocking(now: DateTime<Utc>) -> Result<CopilotQuotaSnapshot, String> {
    let gh = process::executable("gh", None)
        .map_err(|_| "Install and sign in to GitHub CLI (`gh auth login`) to read Copilot quota.".to_string())?;
    let mut child = StdCommand::new(&gh)
        .args([
            "api",
            "-H",
            "Accept: application/vnd.github+json",
            "/copilot_internal/user",
        ])
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .map_err(|_| "Could not run gh CLI.".to_string())?;
    let mut buf = Vec::new();
    if let Some(stdout) = child.stdout.take() {
        let _ = stdout
            .take(MAX_COPILOT_BYTES as u64 + 1)
            .read_to_end(&mut buf);
    }
    let status = child
        .wait()
        .map_err(|_| "gh CLI exited unexpectedly.".to_string())?;
    if !status.success() || buf.is_empty() || buf.len() > MAX_COPILOT_BYTES {
        return Err("Could not query GitHub Copilot quota via `gh api /copilot_internal/user`.".into());
    }
    let raw = String::from_utf8(buf).map_err(|_| "Invalid UTF-8 response from gh CLI.".to_string())?;
    parse_copilot_user_json(&raw, now)
}

pub fn demo_snapshot(now: DateTime<Utc>) -> CopilotQuotaSnapshot {
    CopilotQuotaSnapshot {
        plan: "pro".into(),
        sku: Some("copilot_for_individuals".into()),
        resets_at: Some(now + Duration::days(12)),
        buckets: vec![
            CopilotQuotaBucket {
                id: "premium_interactions",
                label: "Premium requests",
                entitlement: 300,
                remaining: 93.0,
                percent_remaining: 31.0,
                used_percent: 69.0,
                unlimited: false,
                overage_permitted: true,
            },
            CopilotQuotaBucket {
                id: "chat",
                label: "Copilot Chat",
                entitlement: 0,
                remaining: 0.0,
                percent_remaining: 100.0,
                used_percent: 0.0,
                unlimited: true,
                overage_permitted: false,
            },
            CopilotQuotaBucket {
                id: "completions",
                label: "Inline completions",
                entitlement: 0,
                remaining: 0.0,
                percent_remaining: 100.0,
                used_percent: 0.0,
                unlimited: true,
                overage_permitted: false,
            },
        ],
        fetched_at: now,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_copilot_user_quota_snapshots_and_rejects_malformed() {
        let now = Utc::now();
        let payload = r#"{
            "copilot_plan": "business",
            "access_type_sku": "copilot_standalone_seat_quota",
            "quota_reset_date_utc": "2027-01-01T00:00:00.000Z",
            "quota_snapshots": {
                "chat": { "entitlement": 0, "remaining": 0, "unlimited": true, "percent_remaining": 100.0 },
                "completions": { "entitlement": 0, "remaining": 0, "unlimited": true, "percent_remaining": 100.0 },
                "premium_interactions": {
                    "entitlement": 300,
                    "remaining": 93,
                    "quota_remaining": 93.5,
                    "percent_remaining": 31.1,
                    "unlimited": false,
                    "overage_permitted": true
                }
            }
        }"#;
        let snap = parse_copilot_user_json(payload, now).unwrap();
        assert_eq!(snap.plan, "business");
        assert_eq!(snap.buckets.len(), 3);
        assert_eq!(snap.buckets[0].id, "premium_interactions");
        assert_eq!(snap.buckets[0].entitlement, 300);
        assert!((snap.buckets[0].used_percent - 68.9).abs() < 0.01);
        assert!(snap.buckets[1].unlimited);
        assert!(snap.resets_at.is_some());

        assert!(parse_copilot_user_json("{}", now).is_err());
        assert!(parse_copilot_user_json("not json", now).is_err());
    }
}
