//! Opt-in OpenRouter API Credit Watch parser and hardened HTTPS fetcher.
//! Never passes API keys on argv (uses curl `--config -` via stdin) and zeroizes secret buffers.

use crate::process;
use chrono::{DateTime, Utc};
use serde_json::{json, Value};
use std::{process::Stdio, time::Duration};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    process::Command,
};

const ENDPOINT: &str = "https://openrouter.ai/api/v1/auth/key";
const MAX_RESPONSE_BYTES: usize = 256 * 1024;

pub fn decode_openrouter_credits(body: &[u8], now: DateTime<Utc>) -> Result<Value, String> {
    if body.len() > MAX_RESPONSE_BYTES {
        return Err("OpenRouter returned an unexpectedly large response.".into());
    }
    let root: Value =
        serde_json::from_slice(body).map_err(|_| "OpenRouter returned unreadable JSON.")?;
    let data = root
        .get("data")
        .and_then(Value::as_object)
        .ok_or("OpenRouter response missing data field.")?;

    let clean_num = |key: &str| -> Result<Option<f64>, String> {
        let Some(val) = data.get(key) else {
            return Ok(None);
        };
        if val.is_null() {
            return Ok(None);
        }
        let n = val
            .as_f64()
            .ok_or("OpenRouter returned invalid numeric credit data.")?;
        if !n.is_finite() || n < 0.0 || n > 10_000_000.0 {
            return Err("OpenRouter returned out-of-range credit values.".into());
        }
        Ok(Some(n))
    };

    let limit = clean_num("limit")?;
    let remaining = clean_num("limit_remaining")?;
    let usage = clean_num("usage")?.unwrap_or(0.0);
    let daily = clean_num("usage_daily")?;
    let weekly = clean_num("usage_weekly")?;
    let monthly = clean_num("usage_monthly")?;
    let is_free_tier = data
        .get("is_free_tier")
        .and_then(Value::as_bool)
        .unwrap_or(false);

    let label = data
        .get("label")
        .and_then(Value::as_str)
        .map(|s| {
            s.trim()
                .chars()
                .filter(|c| !c.is_control())
                .take(48)
                .collect::<String>()
        })
        .filter(|s| !s.is_empty());

    let used_percent = limit.and_then(|lim| {
        if lim <= 0.0 {
            return None;
        }
        let used = remaining
            .map(|rem| (lim - rem).max(0.0))
            .unwrap_or(usage.max(0.0));
        Some(((used / lim) * 100.0).clamp(0.0, 100.0))
    });

    Ok(json!({
        "label": label,
        "limitUsd": limit,
        "remainingUsd": remaining,
        "usageTotalUsd": usage,
        "usageDailyUsd": daily,
        "usageWeeklyUsd": weekly,
        "usageMonthlyUsd": monthly,
        "usedPercent": used_percent,
        "isFreeTier": is_free_tier,
        "fetchedAt": now.to_rfc3339()
    }))
}

pub async fn fetch_openrouter_credits(api_key: &str) -> Result<Value, String> {
    let trimmed = api_key.trim();
    if trimmed.is_empty()
        || trimmed.len() > 4096
        || trimmed.chars().any(|c| c.is_control() || c == '"' || c == '\\')
    {
        return Err("Enter a valid OpenRouter API key.".into());
    }

    let curl = tokio::task::spawn_blocking(|| process::system_executable("curl"))
        .await
        .map_err(|_| "HTTPS client unavailable.")?
        .map_err(|_| "Trusted system HTTPS client (curl) was not found.")?;

    let mut cmd = Command::new(&curl);
    cmd.env_clear()
        .envs(process::child_environment())
        // `-q` MUST be the very first argument so ~/.curlrc / _curlrc is never parsed.
        .args([
            "-q",
            "--silent",
            "--show-error",
            "--fail-with-body",
            "--proto",
            "=https",
            "--tlsv1.2",
            "--max-redirs",
            "0",
            "--connect-timeout",
            "8",
            "--max-time",
            "12",
            "--config",
            "-",
            ENDPOINT,
        ])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .kill_on_drop(true);

    if let Some(home) = dirs::home_dir() {
        cmd.current_dir(home);
    }

    #[cfg(windows)]
    {
        cmd.creation_flags(0x0800_0000);
    }

    let mut child = cmd
        .spawn()
        .map_err(|_| "Could not start HTTPS request for OpenRouter.")?;

    // Deliver the Authorization header over stdin so the key never appears in process argv.
    let mut cfg = format!(
        "header = \"Authorization: Bearer {trimmed}\"\nheader = \"Accept: application/json\"\nheader = \"User-Agent: PULSARBAR\"\n"
    )
    .into_bytes();

    if let Some(mut stdin) = child.stdin.take() {
        let _ = stdin.write_all(&cfg).await;
        let _ = stdin.shutdown().await;
    }
    // Zeroize config bytes containing the secret key.
    for b in &mut cfg {
        // SAFETY: volatile write prevents dead-store elimination of key scrubbing.
        unsafe { std::ptr::write_volatile(b, 0) };
    }
    std::sync::atomic::compiler_fence(std::sync::atomic::Ordering::SeqCst);

    let stdout = child
        .stdout
        .take()
        .ok_or("Could not read OpenRouter response.")?;
    let read_fut = async {
        let mut buf = Vec::new();
        {
            let mut limited = stdout.take((MAX_RESPONSE_BYTES + 1) as u64);
            limited
                .read_to_end(&mut buf)
                .await
                .map_err(|_| "Failed reading OpenRouter response.".to_string())?;
        }
        if buf.len() > MAX_RESPONSE_BYTES {
            let _ = child.kill().await;
            return Err("OpenRouter returned an unexpectedly large response.".to_string());
        }
        let status = child
            .wait()
            .await
            .map_err(|_| "OpenRouter request did not finish cleanly.".to_string())?;
        Ok::<(Vec<u8>, std::process::ExitStatus), String>((buf, status))
    };

    let (buf, status) = match tokio::time::timeout(Duration::from_secs(15), read_fut).await {
        Ok(res) => res?,
        Err(_) => {
            let _ = child.kill().await;
            return Err("OpenRouter timed out. Try refreshing.".into());
        }
    };

    if !status.success() {
        return Err("OpenRouter rejected the saved API key or was unreachable.".into());
    }
    decode_openrouter_credits(&buf, Utc::now())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn decodes_and_validates_openrouter_response() {
        let raw = br#"{"data":{"label":"prod\nkey","limit":50.0,"limit_remaining":15.0,"usage":35.0,"usage_daily":2.5,"usage_weekly":12.0,"usage_monthly":35.0,"is_free_tier":false}}"#;
        let parsed = decode_openrouter_credits(raw, Utc::now()).unwrap();
        assert_eq!(parsed["label"], "prodkey");
        assert_eq!(parsed["limitUsd"], 50.0);
        assert_eq!(parsed["remainingUsd"], 15.0);
        assert_eq!(parsed["usedPercent"], 70.0);

        let bad = br#"{"data":{"limit":-1,"usage":0}}"#;
        assert!(decode_openrouter_credits(bad, Utc::now()).is_err());
    }
}
