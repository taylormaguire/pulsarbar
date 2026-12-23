use chrono::{DateTime, Datelike, Duration, FixedOffset, Local, TimeZone, Utc};
use regex::Regex;
use serde_json::{json, Value};
use std::sync::LazyLock;

const TIME_PATTERN: &str =
    r"(?:[1-9]|1[0-2])(?::[0-5]\d)?\s*(?:AM|PM)(?:\s+(?:[PMCE][DS]T|UTC|GMT))?";
const DAY_PATTERN: &str =
    r"(?:Mon(?:day)?|Tue(?:sday)?|Wed(?:nesday)?|Thu(?:rsday)?|Fri(?:day)?|Sat(?:urday)?|Sun(?:day)?)";
const DATE_PATTERN: &str = r"(?:Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?|May|Jun(?:e)?|Jul(?:y)?|Aug(?:ust)?|Sep(?:t(?:ember)?)?|Oct(?:ober)?|Nov(?:ember)?|Dec(?:ember)?)\s+(?:[1-9]|[12]\d|3[01])(?:,\s+\d{4})?";
const RELATIVE_PATTERN: &str = r"in\s+\d{1,4}\s*(?:d(?:ays?)?|h(?:rs?|ours?)?|m(?:in(?:utes?|s)?)?)(?:\s+\d{1,3}\s*(?:h(?:rs?|ours?)?|m(?:in(?:utes?|s)?)?)){0,2}";

static ANSI_RE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"\x1b\[[0-9;]*[A-Za-z]").unwrap());
static AMP_PERSONAL_RE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)^Individual credits:\s*\$([\d,]+(?:\.\d+)?) remaining").unwrap());
static AMP_WORKSPACE_RE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)^Workspace (.+?):\s*\$([\d,]+(?:\.\d+)?) remaining").unwrap());
static AMP_AGENT_RE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"(?i)agent usage \$([\d,]+(?:\.\d+)?) of \$([\d,]+(?:\.\d+)?) remaining").unwrap()
});
static AMP_ORB_RE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"(?i)orb usage ([\d,]+(?:\.\d+)?)h of ([\d,]+(?:\.\d+)?)h").unwrap()
});
static AMP_FREE_RE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(
        r"(?im)^(?:Amp )?Free:\s*\$([\d,]+(?:\.\d+)?)(?:\s*/\s*\$|\s+of\s+\$)([\d,]+(?:\.\d+)?) remaining",
    )
    .unwrap()
});
static AMP_PLAN_RE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?im)^Amp (.+?) Tier:").unwrap());
static AMP_EMAIL_RE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?m)^Signed in as ([^\s]+@[^\s]+)").unwrap());

static PLAN_LABEL_RE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(
        r"(?i)^[^·\n]+[·\n]\s*(Free|Pro|Ultra|Max(?:\s*\((?:5|20)[x×]\))?|Team|Enterprise)\s*$",
    )
    .unwrap()
});
static PLAN_UPSELL_RE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"(?i)\b(upgrade|switch|try|choose|compare|explore|learn|buy|subscribe)\b").unwrap()
});

static CLAUDE_REL_RE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(
        r"(?i)\bin\s+(?:(\d{1,4})\s*d(?:ays?)?\s*)?(?:(\d{1,4})\s*h(?:rs?|ours?)?\s*)?(?:(\d{1,4})\s*m(?:in(?:utes?|s)?)?)?",
    )
    .unwrap()
});
static CLAUDE_WEEKDAY_RE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(
        r"(?i)\b(sun(?:day)?|mon(?:day)?|tue(?:sday)?|wed(?:nesday)?|thu(?:rsday)?|fri(?:day)?|sat(?:urday)?),?\s+(?:at\s+)?(\d{1,2})(?::(\d{2}))?\s*(AM|PM)(?:\s+([PMCE][DS]T|UTC|GMT))?\b",
    )
    .unwrap()
});
static CLAUDE_TIME_ONLY_RE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(
        r"(?i)^(?:Resets?\s+)?(?:at\s+)?(\d{1,2})(?::(\d{2}))?\s*(AM|PM)(?:\s+([PMCE][DS]T|UTC|GMT))?$",
    )
    .unwrap()
});
static CLAUDE_TZ_SUFFIX_RE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)\s+([PMCE][DS]T|UTC|GMT)$").unwrap());
static CLAUDE_PREFIX_RE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)^Resets?\s+").unwrap());
static CLAUDE_BARE_HOUR_RE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)\b([1-9]|1[0-2])\s*(AM|PM)\b").unwrap());
static CLAUDE_EXPLICIT_YEAR_RE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"\b\d{4}\b").unwrap());

static CLAUDE_FRACTION_RE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)^(\d+(?:\.\d+)?)\s*%\s*(used|left|remaining)$").unwrap());
static CLAUDE_PLAIN_RE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"(?i)^(\d+(?:\.\d+)?)\s*%(?:\s+of\s+(?:the\s+)?Fable\s+limit)?$").unwrap()
});
static CLAUDE_RESET_LABEL_RE: LazyLock<Regex> = LazyLock::new(|| {
    let stamp = format!(
        r"(?:{RELATIVE_PATTERN}|{TIME_PATTERN}(?:,\s+{DATE_PATTERN})?|(?:{DAY_PATTERN},?\s+)?{DATE_PATTERN}(?:(?:,|\s+at)?\s+{TIME_PATTERN})?|{DAY_PATTERN},?(?:\s+at)?\s+{TIME_PATTERN})"
    );
    Regex::new(&format!(r"(?i)^Resets?\s+(?:at\s+)?{stamp}$")).unwrap()
});
static CLAUDE_EXPIRY_RE: LazyLock<Regex> = LazyLock::new(|| {
    let stamp = format!(
        r"(?:{RELATIVE_PATTERN}|{TIME_PATTERN}(?:,\s+{DATE_PATTERN})?|(?:{DAY_PATTERN},?\s+)?{DATE_PATTERN}(?:(?:,|\s+at)?\s+{TIME_PATTERN})?|{DAY_PATTERN},?(?:\s+at)?\s+{TIME_PATTERN})"
    );
    Regex::new(&format!(r"(?i)^Expires?\s+{stamp}$")).unwrap()
});
static CLAUDE_MONEY_RE: LazyLock<Regex> = LazyLock::new(|| {
    let amount = r"(?:CA|US)?\$\s?(?:\d{1,3}(?:,\d{3})+|\d{1,12})(?:\.\d{1,2})?";
    Regex::new(&format!(
        r"(?i)^{amount}(?:\s+of\s+{amount})?(?:\s+(?:left|remaining))?$"
    ))
    .unwrap()
});
static CLAUDE_PLAN_RE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(
        r"(?i)^(Free|Pro|Ultra|Max(?:\s*\((?:5|20)[x×]\))?|Team|Enterprise)(?:\s+plan)?$",
    )
    .unwrap()
});
static CLAUDE_NO_RESET_RE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)no (?:manual |limit )?resets? (?:available|right now)").unwrap());
static CLAUDE_RESET_COUNT_RE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)(\d+)\s+(?:manual |limit )?resets? available").unwrap());

static AMP_WEEK_RANGE_RE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?m)^Range: (\S+) to (\S+) \(end exclusive\)").unwrap());
static AMP_WEEK_COST_RE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?m)^Total recorded cost:\s*\$([\d,.]+)").unwrap());
static AMP_WEEK_TOKENS_RE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?m)^Total tokens:\s*([\d,]+)").unwrap());
static AMP_WEEK_HOURS_RE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?m)^Included orb hours used:\s*([\d,.]+)h").unwrap());

static GROK_PREFIX_RE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)^(?:Next reset|Resets?|Reset date)\s*:?\s*").unwrap());
static GROK_PERCENT_RE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)^(\d+(?:\.\d+)?)\s*%\s*(used|remaining|left)?$").unwrap());
static GROK_MONEY_RE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"^(?:US\$|CA\$|\$)[\d,.]+(?:\s+(?:remaining|left))?$").unwrap());
static GROK_RESET_LABEL_RE: LazyLock<Regex> = LazyLock::new(|| {
    let iso = r"\d{4}-\d{2}-\d{2}(?:[T ]\d{2}:\d{2}(?::\d{2}(?:\.\d+)?)?(?:Z|[+-]\d{2}:?\d{2})?)?";
    let stamp = format!(
        r"(?:{iso}|{RELATIVE_PATTERN}|{TIME_PATTERN}(?:,\s+{DATE_PATTERN})?|(?:{DAY_PATTERN},?\s+)?{DATE_PATTERN}(?:(?:,|\s+at)?\s+{TIME_PATTERN})?|{DAY_PATTERN},?(?:\s+at)?\s+{TIME_PATTERN})"
    );
    Regex::new(&format!(
        r"(?i)^(?:Next reset|Resets?|Reset date)\s*:?\s*(?:at\s+)?{stamp}$"
    ))
    .unwrap()
});
static GROK_PLAN_RE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(
        r"(?i)^(Free|Basic|SuperGrok(?:\s+(?:Heavy|Pro))?|Grok(?:\s+(?:Free|Pro|Heavy|Business|Enterprise))?|X\s+Premium\+?|Premium\+?|Business|Enterprise)(?:\s+plan)?$",
    )
    .unwrap()
});

fn captures_vec(regex: &Regex, text: &str) -> Option<Vec<String>> {
    let result = regex.captures(text)?;
    Some(
        result
            .iter()
            .skip(1)
            .map(|v| v.map(|m| m.as_str()).unwrap_or("").to_string())
            .collect(),
    )
}

fn local_from_naive(naive: chrono::NaiveDateTime) -> Option<DateTime<Local>> {
    Local
        .from_local_datetime(&naive)
        .earliest()
        .or_else(|| {
            // During a DST spring-forward gap, resolve to the post-transition local instant.
            naive
                .checked_add_signed(Duration::hours(1))
                .and_then(|shifted| Local.from_local_datetime(&shifted).earliest())
        })
}

fn tz_offset(abbrev: &str) -> Option<FixedOffset> {
    let hours = match abbrev.to_ascii_uppercase().as_str() {
        "UTC" | "GMT" => 0,
        "EDT" => -4,
        "EST" | "CDT" => -5,
        "CST" | "MDT" => -6,
        "MST" | "PDT" => -7,
        "PST" => -8,
        _ => return None,
    };
    FixedOffset::east_opt(hours * 3600)
}

fn format_naive_with_tz(naive: chrono::NaiveDateTime, tz: Option<&str>) -> Option<String> {
    if let Some(offset) = tz.and_then(tz_offset) {
        return offset
            .from_local_datetime(&naive)
            .single()
            .map(|d| d.to_rfc3339());
    }
    local_from_naive(naive).map(|d| d.to_rfc3339())
}

fn number(text: &str) -> Option<f64> {
    text.replace(',', "")
        .parse::<f64>()
        .ok()
        .filter(|n| n.is_finite())
}
fn percent(value: f64) -> Result<f64, String> {
    if value.is_finite() && (0.0..=100.0).contains(&value) {
        Ok(value)
    } else {
        Err("Provider returned an invalid percentage.".into())
    }
}
fn epoch(value: &Value) -> Value {
    value
        .as_f64()
        .filter(|v| v.is_finite())
        .and_then(|v| DateTime::<Utc>::from_timestamp_millis((v * 1000.) as i64))
        .map(|d| json!(d.to_rfc3339()))
        .unwrap_or(Value::Null)
}
fn base(windows: Vec<Value>, credits: Vec<Value>, plan: Value, now: DateTime<Utc>) -> Value {
    json!({"windows":windows,"credits":credits,"plan":plan,"resetCount":null,"resets":[],"fetchedAt":now.to_rfc3339()})
}
pub fn codex(value: &Value, now: DateTime<Utc>) -> Result<Value, String> {
    let mut buckets = value["rateLimitsByLimitId"]
        .as_object()
        .cloned()
        .unwrap_or_default();
    if buckets.is_empty() && value["rateLimits"].is_object() {
        buckets.insert(
            value["rateLimits"]["limitId"]
                .as_str()
                .unwrap_or("codex")
                .into(),
            value["rateLimits"].clone(),
        );
    }
    let mut keys = buckets.keys().cloned().collect::<Vec<_>>();
    keys.sort_by_key(|k| (k != "codex", k.clone()));
    let mut windows = vec![];
    for key in keys {
        let bucket = &buckets[&key];
        for suffix in ["primary", "secondary"] {
            let w = &bucket[suffix];
            if !w.is_object() {
                continue;
            }
            let used = percent(
                w["usedPercent"]
                    .as_f64()
                    .ok_or("Missing quota percentage")?,
            )?;
            let minutes = w["windowDurationMins"].as_i64().filter(|m| *m > 0);
            let period = match minutes {
                Some(10080) => "Weekly".into(),
                Some(300) => "5-hour session".into(),
                Some(m) if m % 1440 == 0 => format!("{}-day limit", m / 1440),
                Some(m) if m % 60 == 0 => format!("{}-hour limit", m / 60),
                Some(m) => format!("{m}-minute limit"),
                _ => "Current limit".into(),
            };
            let name = if key == "codex" {
                "Codex"
            } else {
                bucket["limitName"].as_str().unwrap_or(&key)
            };
            windows.push(json!({"id":format!("{key}.{suffix}"),"title":format!("{name} · {period}"),"used":used,"resetsAt":epoch(&w["resetsAt"]),"windowMs":minutes.and_then(|m|m.checked_mul(60000))}));
        }
    }
    if windows.is_empty() {
        return Err(
            "No subscription limits returned. Connect Codex using your ChatGPT account.".into(),
        );
    }
    let bucket = buckets
        .get("codex")
        .or_else(|| value.get("rateLimits"))
        .or_else(|| buckets.values().next())
        .ok_or("Missing Codex account")?;
    let raw = bucket["credits"]["balance"].as_str();
    let balance = if bucket["credits"]["unlimited"] == true {
        "Unlimited".into()
    } else if let Some(value) = raw {
        format!(
            "{} remaining",
            number(value)
                .map(|n| n.to_string())
                .unwrap_or_else(|| value.into())
        )
    } else {
        "Not reported".into()
    };
    let mut result = base(
        windows,
        vec![json!({"id":"codex","title":"Codex usage credits","value":balance})],
        json!(bucket["planType"].as_str()),
        now,
    );
    result["resetCount"] = value["rateLimitResetCredits"]["availableCount"]
        .as_i64()
        .filter(|n| *n >= 0)
        .map(|n| json!(n))
        .unwrap_or(Value::Null);
    result["resets"] = json!(value["rateLimitResetCredits"]["credits"].as_array().into_iter().flatten().enumerate().filter(|(_,r)| r["status"]=="available" && r["expiresAt"].as_f64().map(|s| s > now.timestamp_millis() as f64/1000.).unwrap_or(true)).map(|(i,r)| json!({"id":r["id"].as_str().map(str::to_string).unwrap_or_else(||i.to_string()),"title":r["title"].as_str().unwrap_or("Full reset"),"expiresAt":epoch(&r["expiresAt"])})).collect::<Vec<_>>());
    Ok(result)
}
pub fn gemini(value: &Value, now: DateTime<Utc>) -> Result<Value, String> {
    if value["status"] != "SUCCESS" || value["command"]["name"] != "usage" {
        return Err("Sign in to Antigravity CLI (agy) first.".into());
    }
    let mut windows = vec![];
    for group in value["command"]["data"]["groups"]
        .as_array()
        .into_iter()
        .flatten()
    {
        let name = group["name"].as_str().unwrap_or("Models");
        let family = if name.to_lowercase().contains("gemini") {
            "Gemini"
        } else {
            "Claude / GPT"
        };
        for bucket in group["buckets"].as_array().into_iter().flatten() {
            if bucket["remaining_fraction"].is_null() {
                continue;
            }
            let remaining = bucket["remaining_fraction"]
                .as_f64()
                .ok_or("Invalid Antigravity quota")?;
            let used = percent((1. - remaining) * 100.)?;
            let (period, length) = match bucket["window"].as_str() {
                Some("weekly") => ("Weekly", Some(604800000_i64)),
                Some("5h") => ("5-hour session", Some(18000000)),
                _ => (bucket["name"].as_str().unwrap_or("Limit"), None),
            };
            let reset = bucket["reset_time"]
                .as_str()
                .and_then(|s| DateTime::parse_from_rfc3339(s).ok())
                .filter(|d| d.timestamp_millis() > 86400000)
                .map(|d| d.to_rfc3339());
            windows.push(json!({"id":format!("{}.{}",name,bucket["id"].as_str().unwrap_or(period)),"title":format!("{family} · {period}"),"group":family,"used":used,"resetsAt":reset,"windowMs":length}));
        }
    }
    if windows.is_empty() {
        return Err("No Antigravity allowances reported.".into());
    }
    Ok(base(
        windows,
        vec![],
        value["command"]["data"]
            .get("plan")
            .or_else(|| value["command"]["data"].get("tier"))
            .and_then(Value::as_str)
            .map(Value::from)
            .unwrap_or(Value::Null),
        now,
    ))
}
pub fn amp(text: &str, now: DateTime<Utc>) -> Result<Value, String> {
    let text = ANSI_RE.replace_all(text, "").replace("**", "");
    let mut credits = vec![];
    let mut windows = vec![];
    for line in text.lines() {
        if let Some(m) = AMP_PERSONAL_RE.captures(line) {
            let amount = number(&m[1]).ok_or("Invalid personal credit balance")?;
            credits.push(json!({"id":"personal","title":"Personal credits","value":format!("{}{:0.2}", '$', amount)}));
        } else if let Some(m) = AMP_WORKSPACE_RE.captures(line) {
            let amount = number(&m[2]).ok_or("Invalid workspace credit balance")?;
            credits.push(json!({"id":format!("workspace-{}", &m[1]),"title":format!("Workspace · {}", &m[1]),"value":format!("{}{:0.2}", '$', amount)}));
        }
    }
    for (id, regex, unit) in [
        ("Agent usage", &*AMP_AGENT_RE, "USD"),
        ("Orb hours", &*AMP_ORB_RE, "h"),
        ("Free allowance", &*AMP_FREE_RE, "USD"),
    ] {
        if let Some(m) = captures_vec(regex, &text) {
            let (remaining, total) = (
                number(&m[0]).ok_or("Invalid AMP allowance")?,
                number(&m[1]).ok_or("Invalid AMP allowance")?,
            );
            if total <= 0. {
                return Err("Invalid AMP allowance.".into());
            }
            windows.push(json!({"id":id,"title":id,"used":percent((1.-remaining/total)*100.)?,"resetsAt":null,"windowMs":null}));
            credits.push(json!({"id":format!("{id}-balance"),"title":id,"value":format!("{} of {} {unit}",m[0],m[1])}));
        }
    }
    if credits.is_empty() && windows.is_empty() {
        return Err("AMP usage unavailable. Run amp login first.".into());
    }
    let plan = captures_vec(&AMP_PLAN_RE, &text).map(|m| m[0].clone());
    let mut result = base(windows, credits, json!(plan), now);
    result["email"] = json!(captures_vec(&AMP_EMAIL_RE, &text).map(|m| m[0].clone()));
    Ok(result)
}
pub fn plan_from_labels(labels: &[Value]) -> Option<String> {
    labels.iter().filter_map(Value::as_str).find_map(|label| {
        let label = label.trim();
        let captures = PLAN_LABEL_RE.captures(label)?;
        let plan = captures.get(1)?;
        if PLAN_UPSELL_RE.is_match(&label[..plan.start()]) {
            None
        } else {
            Some(plan.as_str().into())
        }
    })
}
pub fn claude_reset(label: &str, now: DateTime<Utc>) -> Option<String> {
    let trimmed = label.trim();
    if let Some(m) = captures_vec(&CLAUDE_REL_RE, trimmed) {
        if m.iter().any(|s| !s.is_empty()) {
            let n = |i: usize| {
                if m[i].is_empty() {
                    Some(0)
                } else {
                    m[i].parse::<i64>().ok()
                }
            };
            let seconds = n(0)?
                .checked_mul(86400)?
                .checked_add(n(1)?.checked_mul(3600)?)?
                .checked_add(n(2)?.checked_mul(60)?)?;
            return now
                .checked_add_signed(Duration::try_seconds(seconds)?)
                .map(|v| v.to_rfc3339());
        }
    }
    let local = now.with_timezone(&Local);
    if let Some(m) = captures_vec(&CLAUDE_WEEKDAY_RE, trimmed) {
        let prefix = m[0].to_ascii_lowercase();
        let day: i64 = match &prefix[..3] {
            "sun" => 0,
            "mon" => 1,
            "tue" => 2,
            "wed" => 3,
            "thu" => 4,
            "fri" => 5,
            "sat" => 6,
            _ => return None,
        };
        let hour = m[1].parse::<u32>().ok().filter(|h| (1..=12).contains(h))? % 12
            + if m[3].eq_ignore_ascii_case("PM") {
                12
            } else {
                0
            };
        let minute = m[2].parse::<u32>().unwrap_or(0);
        if minute >= 60 {
            return None;
        }
        let tz = (!m[4].is_empty()).then_some(m[4].as_str());
        if let Some(offset) = tz.and_then(tz_offset) {
            let now_tz = now.with_timezone(&offset);
            let date = now_tz.date_naive().checked_add_signed(Duration::days(
                (day - now_tz.weekday().num_days_from_sunday() as i64 + 7) % 7,
            ))?;
            let mut reset = offset
                .from_local_datetime(&date.and_hms_opt(hour, minute, 0)?)
                .single()?;
            if reset <= now_tz {
                reset = reset.checked_add_signed(Duration::weeks(1))?;
            }
            return Some(reset.to_rfc3339());
        }
        let date = local.date_naive().checked_add_signed(Duration::days(
            (day - local.weekday().num_days_from_sunday() as i64 + 7) % 7,
        ))?;
        let mut reset = local_from_naive(date.and_hms_opt(hour, minute, 0)?)?;
        if reset <= local {
            reset = reset.checked_add_signed(Duration::weeks(1))?;
        }
        return Some(reset.to_rfc3339());
    }
    if let Some(m) = captures_vec(&CLAUDE_TIME_ONLY_RE, trimmed) {
        let hour = m[0].parse::<u32>().ok().filter(|h| (1..=12).contains(h))? % 12
            + if m[2].eq_ignore_ascii_case("PM") {
                12
            } else {
                0
            };
        let minute = m[1].parse::<u32>().unwrap_or(0);
        if minute >= 60 {
            return None;
        }
        let tz = (!m[3].is_empty()).then_some(m[3].as_str());
        if let Some(offset) = tz.and_then(tz_offset) {
            let now_tz = now.with_timezone(&offset);
            let mut reset = offset
                .from_local_datetime(&now_tz.date_naive().and_hms_opt(hour, minute, 0)?)
                .single()?;
            if reset <= now_tz {
                reset = reset.checked_add_signed(Duration::days(1))?;
            }
            return Some(reset.to_rfc3339());
        }
        let mut reset = local_from_naive(local.date_naive().and_hms_opt(hour, minute, 0)?)?;
        if reset <= local {
            reset = reset.checked_add_signed(Duration::days(1))?;
        }
        return Some(reset.to_rfc3339());
    }

    let tz = CLAUDE_TZ_SUFFIX_RE
        .captures(trimmed)
        .and_then(|c| c.get(1))
        .map(|m| m.as_str().to_string());
    let without_tz = CLAUDE_TZ_SUFFIX_RE.replace(trimmed, "");
    let without_prefix = CLAUDE_PREFIX_RE.replace(&without_tz, "");
    let normalized_time = CLAUDE_BARE_HOUR_RE.replace(&without_prefix, "$1:00 $2");
    let clean = normalized_time
        .replace(" at ", " ")
        .replace(" AT ", " ")
        .replace("Sept ", "Sep ");
    let clean = clean.trim();

    if CLAUDE_EXPLICIT_YEAR_RE.is_match(clean) {
        for pattern in [
            "%b %e, %Y %I:%M %p",
            "%B %e, %Y %I:%M %p",
            "%a, %b %e, %Y %I:%M %p",
            "%a, %B %e, %Y %I:%M %p",
            "%b %e, %Y, %I:%M %p",
            "%B %e, %Y, %I:%M %p",
        ] {
            if let Ok(parsed) = chrono::NaiveDateTime::parse_from_str(clean, pattern) {
                if let Some(formatted) = format_naive_with_tz(parsed, tz.as_deref()) {
                    return Some(formatted);
                }
            }
        }
    }

    let base_year = local.year();
    for pattern in [
        "%Y %a, %b %e %I:%M %p",
        "%Y %a, %B %e %I:%M %p",
        "%Y %a, %b %e, %I:%M %p",
        "%Y %a, %B %e, %I:%M %p",
        "%Y %B %e %I:%M %p",
        "%Y %b %e %I:%M %p",
        "%Y %B %e, %I:%M %p",
        "%Y %b %e, %I:%M %p",
    ] {
        if let Ok(parsed) =
            chrono::NaiveDateTime::parse_from_str(&format!("{base_year} {clean}"), pattern)
        {
            if let Some(date_str) = format_naive_with_tz(parsed, tz.as_deref()) {
                if let Ok(dt) = DateTime::parse_from_rfc3339(&date_str) {
                    if dt.with_timezone(&Utc) < now - Duration::days(1) {
                        if let Ok(next_year) = chrono::NaiveDateTime::parse_from_str(
                            &format!("{} {clean}", base_year + 1),
                            pattern,
                        ) {
                            if let Some(next_str) = format_naive_with_tz(next_year, tz.as_deref()) {
                                return Some(next_str);
                            }
                        }
                    }
                    return Some(date_str);
                }
            }
        }
    }
    None
}
pub fn claude(page: &Value, now: DateTime<Utc>) -> Result<Value, String> {
    let text = page["text"]
        .as_str()
        .ok_or("No Claude usage page text")?
        .replace('\u{a0}', " ");
    let lines = text
        .lines()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .collect::<Vec<_>>();
    let labels = |s: &str| -> Option<&'static str> {
        match s.to_lowercase().as_str() {
            "current session" => Some("Current session"),
            "this week" | "all models" => Some("All models · Weekly"),
            "fable this week" | "fable only" | "fable" => Some("Fable · Weekly"),
            "sonnet only" | "sonnet this week" => Some("Sonnet · Weekly"),
            "opus only" | "opus this week" => Some("Opus · Weekly"),
            _ => None,
        }
    };
    let mut windows = vec![];
    for (i, line) in lines.iter().enumerate() {
        let Some(title) = labels(line) else {
            continue;
        };
        let mut used = None;
        let mut reset = None;
        for next in lines.iter().skip(i + 1) {
            if labels(next).is_some()
                || [
                    "claude code",
                    "chats",
                    "cowork",
                    "usage credits",
                    "extra usage",
                    "limit resets",
                    "cloud session credits",
                    "monthly spend limit",
                    "this week’s usage by product",
                    "this week's usage by product",
                ]
                .contains(&next.to_lowercase().as_str())
            {
                break;
            }
            if used.is_none() {
                if let Some(m) = CLAUDE_FRACTION_RE.captures(next) {
                    let value = number(&m[1]).ok_or("Invalid Claude quota")?;
                    used = Some(percent(if m[2].eq_ignore_ascii_case("used") {
                        value
                    } else {
                        100. - value
                    })?);
                } else if let Some(m) = CLAUDE_PLAIN_RE.captures(next) {
                    used = Some(percent(number(&m[1]).ok_or("Invalid Claude quota")?)?);
                }
            }
            if CLAUDE_RESET_LABEL_RE.is_match(next) {
                reset = Some(*next);
            }
        }
        if let Some(used) = used {
            if !windows.iter().any(|w: &Value| w["id"] == title) {
                windows.push(json!({"id":title,"title":title,"used":used,"resetsAt":reset.and_then(|s|claude_reset(s,now)),"resetDescription":reset,"windowMs":if title.contains("Weekly"){604800000}else{18000000}}));
            }
        }
    }
    if windows.is_empty() {
        return Err("Open the English Claude Usage page, then refresh.".into());
    }
    let mut credits = vec![];
    for (title, id) in [
        ("Cloud session credits", "cloud"),
        ("Usage credits", "usage"),
    ] {
        if let Some(index) = lines.iter().position(|s| s.eq_ignore_ascii_case(title)) {
            let section = lines
                .iter()
                .skip(index + 1)
                .take_while(|s| {
                    !matches!(
                        s.to_lowercase().as_str(),
                        "usage credits"
                            | "cloud session credits"
                            | "monthly spend limit"
                            | "limit resets"
                            | "extra usage"
                    )
                })
                .take(6)
                .copied()
                .collect::<Vec<_>>();
            if let Some(value) = section.iter().find(|s| CLAUDE_MONEY_RE.is_match(s)) {
                credits.push(json!({"id":id,"title":title,"value":value,"detail":section.iter().find(|s|CLAUDE_EXPIRY_RE.is_match(s)),"enabled":if id=="usage"{json!(page["usageCreditsEnabled"].as_bool())}else{Value::Null}}));
            }
        }
    }
    let labels = page["accountLabels"]
        .as_array()
        .cloned()
        .unwrap_or_default();
    let mut result = base(
        windows,
        credits,
        json!(plan_from_labels(&labels)
            .or_else(|| page["plan"]
                .as_str()
                .filter(|s| CLAUDE_PLAN_RE.is_match(s))
                .map(str::to_string))
            .or_else(|| {
                let start = lines
                    .iter()
                    .position(|line| line.eq_ignore_ascii_case("your usage"))?;
                lines
                    .iter()
                    .skip(start + 1)
                    .take_while(|line| {
                        !matches!(
                            line.to_lowercase().as_str(),
                            "this week" | "current session" | "all models"
                        )
                    })
                    .find(|line| CLAUDE_PLAN_RE.is_match(line))
                    .map(|line| line.to_string())
            })),
        now,
    );
    result["email"] = json!(page["email"].as_str());
    if CLAUDE_NO_RESET_RE.is_match(&text) {
        result["resetCount"] = json!(0);
    }
    if let Some(m) = captures_vec(&CLAUDE_RESET_COUNT_RE, &text) {
        result["resetCount"] = json!(m[0].parse::<u64>().ok());
    }
    Ok(result)
}
pub fn amp_week(
    text: &str,
    start: DateTime<Utc>,
    end: DateTime<Utc>,
    id: &str,
) -> Result<Value, String> {
    let range = captures_vec(&AMP_WEEK_RANGE_RE, text)
        .ok_or("AMP did not confirm the history date range.")?;
    let timestamp = |s: &str| {
        DateTime::parse_from_rfc3339(s)
            .map(|d| d.timestamp_millis())
            .ok()
    };
    if timestamp(&range[0]) != Some(start.timestamp_millis())
        || timestamp(&range[1]) != Some(end.timestamp_millis())
    {
        return Err("AMP returned a different history range.".into());
    }
    let cost = captures_vec(&AMP_WEEK_COST_RE, text).and_then(|m| number(&m[0]));
    let tokens = captures_vec(&AMP_WEEK_TOKENS_RE, text)
        .and_then(|m| m[0].replace(',', "").parse::<u64>().ok());
    let hours = captures_vec(&AMP_WEEK_HOURS_RE, text).and_then(|m| number(&m[0]));
    if cost.is_none() && tokens.is_none() {
        return Err("AMP returned no history totals.".into());
    }
    Ok(
        json!({"id":id,"start":start.to_rfc3339_opts(chrono::SecondsFormat::Millis,true),"end":end.to_rfc3339_opts(chrono::SecondsFormat::Millis,true),"retrievedAt":Utc::now().to_rfc3339(),"cost":cost,"tokens":tokens,"orbHours":hours}),
    )
}

fn grok_reset(label: &str, now: DateTime<Utc>) -> Option<String> {
    let clean = GROK_PREFIX_RE.replace(label.trim(), "");
    let clean = clean.trim();
    if let Ok(date) = DateTime::parse_from_rfc3339(clean) {
        return Some(date.to_rfc3339());
    }
    let normalized = clean.replace(" at ", " ").replace(" AT ", " ");
    for pattern in [
        "%b %e, %Y %I:%M %p",
        "%B %e, %Y %I:%M %p",
        "%a, %b %e, %Y %I:%M %p",
        "%a, %B %e, %Y %I:%M %p",
    ] {
        if let Ok(parsed) = chrono::NaiveDateTime::parse_from_str(&normalized, pattern) {
            return local_from_naive(parsed).map(|d| d.to_rfc3339());
        }
    }
    claude_reset(clean, now)
}

pub fn grok(page: &Value, now: DateTime<Utc>) -> Result<Value, String> {
    let text = page["text"]
        .as_str()
        .unwrap_or("")
        .replace('\u{a0}', " ");
    let lines: Vec<&str> = text
        .lines()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .collect();
    let headings = [
        "Weekly SuperGrok Limit",
        "Weekly usage",
        "Weekly limit",
        "Weekly allowance",
        "Grok Build Models",
        "Other Models",
        "Think limit",
        "Heavy limit",
        "DeepSearch limit",
    ];
    let breakdowns = ["Chat", "Build", "API", "Imagine", "Voice"];
    let mut windows = vec![];
    let mut credits = vec![];
    for (index, label) in lines.iter().enumerate() {
        if headings.iter().any(|s| s.eq_ignore_ascii_case(label)) {
            let tail: Vec<_> = lines
                .iter()
                .skip(index + 1)
                .take(6)
                .take_while(|s| {
                    !headings
                        .iter()
                        .chain(breakdowns.iter())
                        .any(|h| h.eq_ignore_ascii_case(s))
                        && !s.to_lowercase().contains("credits")
                })
                .collect();
            if let Some((value, remaining)) = tail.iter().find_map(|s| {
                let cap = GROK_PERCENT_RE.captures(s)?;
                let value: f64 = cap[1].parse().ok()?;
                if !(0.0..=100.0).contains(&value) {
                    return None;
                }
                Some((
                    value,
                    cap.get(2)
                        .map(|m| {
                            m.as_str().eq_ignore_ascii_case("remaining")
                                || m.as_str().eq_ignore_ascii_case("left")
                        })
                        .unwrap_or(false),
                ))
            }) {
                let weekly = label.to_lowercase().contains("weekly");
                let id = if weekly {
                    "grok-weekly".to_string()
                } else {
                    format!("grok-{}", label.to_lowercase().replace(' ', "-"))
                };
                if windows.iter().any(|w: &Value| w["id"] == id) {
                    continue;
                }
                let reset = tail
                    .iter()
                    .find(|s| s.len() <= 80 && GROK_RESET_LABEL_RE.is_match(s))
                    .map(|s| s.to_string());
                windows.push(json!({"id":id,"title":if weekly{"Grok · Weekly"}else{label},"used":if remaining{100.0-value}else{value},"resetsAt":reset.as_deref().and_then(|s|grok_reset(s,now)),"resetDescription":reset,"windowMs":if weekly{json!(604800000)}else{Value::Null}}));
            }
        }
        if [
            "Extra Usage Credits",
            "Additional usage credits",
            "Prepaid credit",
        ]
        .iter()
        .any(|s| s.eq_ignore_ascii_case(label))
            && credits.is_empty()
        {
            if let Some(balance) = lines
                .iter()
                .skip(index + 1)
                .take(3)
                .find(|s| GROK_MONEY_RE.is_match(s))
            {
                credits.push(json!({"id":"grok-credits","title":label,"value":balance}));
            }
        }
    }
    if windows.is_empty() && credits.is_empty() {
        return Err("Open Connect Grok, sign in, and open the English Usage dashboard. No usage has been reported yet.".into());
    }
    let plan = page["plan"]
        .as_str()
        .map(str::trim)
        .filter(|s| s.len() <= 48 && GROK_PLAN_RE.is_match(s));
    let mut result = base(windows, credits, json!(plan), now);
    result["email"] = json!(page["email"].as_str());
    Ok(result)
}
