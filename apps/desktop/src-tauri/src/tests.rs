use super::{
    backend,
    model::{self, Account, Data},
    process, providers,
};
use chrono::{Duration, Utc};
use serde_json::json;
#[cfg(unix)]
use std::collections::HashMap;
use std::{fs, path::PathBuf};
fn temp() -> PathBuf {
    let p = std::env::temp_dir().join(format!("ai-bar-test-{}", uuid::Uuid::new_v4()));
    fs::create_dir_all(&p).unwrap();
    p
}
#[test]
fn provider_order_is_normalized_and_saved() {
    let root = temp();
    let mut d = Data::load_with_legacy(root.clone(), None);
    d.update_settings(json!({"order":["amp","unknown","amp"],"theme":"providerColorsGlass","ahead":999,"plans":{"claude":"  Ultra  "}})).unwrap();
    assert_eq!(
        d.saved.settings["order"],
        json!(["amp", "claude", "codex", "gemini", "grok"])
    );
    assert_eq!(d.saved.settings["ahead"], 100);
    let restored = Data::load_with_legacy(root.clone(), None);
    assert_eq!(restored.saved.settings, d.saved.settings);
    fs::remove_dir_all(root).unwrap();
}
#[test]
fn corrupt_registry_is_preserved() {
    let root = temp();
    let file = root.join("accounts.json");
    fs::write(&file, "invalid").unwrap();
    let d = Data::load_with_legacy(root.clone(), None);
    assert!(d.save().is_err());
    assert_eq!(fs::read_to_string(file).unwrap(), "invalid");
    fs::remove_dir_all(root).unwrap();
}
#[test]
fn electron_settings_and_history_migrate_without_copying_encrypted_tokens() {
    let legacy = temp();
    let root = temp();
    let profiles = legacy.join("profiles").join("extra");
    fs::create_dir_all(&profiles).unwrap();
    fs::write(legacy.join("accounts.json"),json!({"version":1,"accounts":[{"id":"claude","provider":"claude","primary":true},{"id":"extra","provider":"codex","primary":false,"email":"extra@example.invalid","sealedToken":"legacy-encrypted-blob"}],"settings":{"theme":"flat","order":["codex","claude"]}}).to_string()).unwrap();
    fs::write(legacy.join("usage-history.json"),json!({"version":1,"samples":[{"id":"claude","fetchedAt":Utc::now().to_rfc3339(),"windows":[{"id":"weekly","used":30}]}],"ampReports":[]}).to_string()).unwrap();
    let d = Data::load_with_legacy(root.clone(), Some(legacy.clone()));
    assert_eq!(d.saved.accounts[1].profile_path, Some(profiles));
    assert_eq!(d.samples.len(), 1);
    d.save().unwrap();
    assert!(!fs::read_to_string(root.join("accounts.json"))
        .unwrap()
        .contains("sealedToken"));
    assert!(legacy.join("accounts.json").exists());
    fs::remove_dir_all(root).unwrap();
    fs::remove_dir_all(legacy).unwrap();
}
#[test]
fn plan_is_from_account_label_not_an_upsell() {
    assert_eq!(
        providers::plan_from_labels(&[json!("Upgrade to Pro"), json!("Taylor · Ultra")]),
        Some("Ultra".into())
    );
    assert_eq!(
        providers::plan_from_labels(&[json!("Upgrade · Pro"), json!("Max (20x)")]),
        None
    );
}
#[test]
fn claude_keeps_fable_and_balances_separate() {
    let result=providers::claude(&json!({"text":"Usage limits\nCurrent session\n12% used\nResets in 2h 0m\nWeekly limits\nAll models\n29% used\nResets Saturday 3:00 AM\nFable\n52% used\nResets Saturday 3:00 AM\nUsage credits\nCA$0\nNo manual resets available","accountLabels":["Taylor · Ultra"],"usageCreditsEnabled":false}),Utc::now()).unwrap();
    assert_eq!(result["plan"], "Ultra");
    assert_eq!(result["windows"].as_array().unwrap().len(), 3);
    assert_eq!(result["windows"][2]["used"], 52.);
    assert_eq!(result["credits"][0]["enabled"], false);
    assert_eq!(result["resetCount"], 0);
    assert!(providers::claude(&json!({"text":"Sign in"}), Utc::now()).is_err());
}
#[test]
fn codex_uses_reported_durations_reset_count_and_plain_credit_numbers() {
    let now = Utc::now();
    let result=providers::codex(&json!({"rateLimits":{"planType":"prolite","primary":{"usedPercent":20,"windowDurationMins":10080,"resetsAt":(now+Duration::days(5)).timestamp()},"credits":{"balance":"0E-10"}},"rateLimitResetCredits":{"availableCount":2,"credits":[{"id":"first","status":"available","expiresAt":(now+Duration::days(1)).timestamp()},{"id":"used","status":"used"}]}}),now).unwrap();
    assert_eq!(result["windows"][0]["windowMs"], 604800000_i64);
    assert_eq!(result["resetCount"], 2);
    assert_eq!(result["resets"].as_array().unwrap().len(), 1);
    assert_eq!(result["credits"][0]["value"], "0 remaining");
    assert!(providers::codex(&json!({"rateLimits":{"primary":{"usedPercent":101}}}), now).is_err());
}
#[test]
fn gemini_and_partner_quotas_are_not_merged() {
    let now = Utc::now();
    let mut raw = json!({"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"Gemini models","buckets":[{"id":"weekly","window":"weekly","remaining_fraction":0.94,"reset_time":(now+Duration::days(5)).to_rfc3339()}]},{"name":"Claude and GPT models","buckets":[{"id":"weekly","window":"weekly","remaining_fraction":1.0,"reset_time":"1970-01-01T00:00:00Z"}]}]}}});
    let result = providers::gemini(&raw, now).unwrap();
    assert_eq!(result["windows"][0]["group"], "Gemini");
    assert_eq!(result["windows"][1]["group"], "Claude / GPT");
    assert!(result["windows"][1]["resetsAt"].is_null());
    assert!(result["plan"].is_null());
    raw["command"]["data"]["groups"][0]["buckets"][0]["remaining_fraction"] = json!(2);
    assert!(providers::gemini(&raw, now).is_err());
}
#[test]
fn amp_personal_and_workspace_balances_are_distinct() {
    let result=providers::amp("Signed in as test@example.invalid\n**Individual credits:** $0.17 remaining\n**Workspace company:** $0.00 remaining",Utc::now()).unwrap();
    assert_eq!(result["email"], "test@example.invalid");
    assert_eq!(result["credits"][0]["title"], "Personal credits");
    assert_eq!(result["credits"][1]["title"], "Workspace · company");
    assert_eq!(result["credits"][0]["value"], "$0.17");
    assert!(result["plan"].is_null());
    assert!(providers::amp("Please sign in", Utc::now()).is_err());
}
#[test]
fn amp_history_confirms_range_and_stores_only_totals() {
    let start = Utc::now().with_timezone(&Utc);
    let end = start + Duration::days(7);
    let text=format!("Range: {} to {} (end exclusive)\nTotal recorded cost: $7.01\nTotal tokens: 12,345\nIncluded orb hours used: 75.6h\nSensitive thread name",start.to_rfc3339(),end.to_rfc3339());
    let value = providers::amp_week(&text, start, end, "amp").unwrap();
    assert_eq!(value["cost"], 7.01);
    assert_eq!(value["tokens"], 12345);
    assert_eq!(value["orbHours"], 75.6);
    assert!(!value.to_string().contains("Sensitive"));
    assert!(providers::amp_week(&text, start + Duration::hours(1), end, "amp").is_err());
}
#[test]
fn history_keeps_accounts_separate_and_preserves_resets() {
    let now = Utc::now();
    let mut samples = vec![];
    let reading = json!({"id":"work","provider":"claude","fetchedAt":now.to_rfc3339(),"windows":[{"id":"weekly","used":80,"resetsAt":null}],"credits":[]});
    model::record_sample(&mut samples, &reading);
    model::record_sample(&mut samples, &reading);
    assert_eq!(samples.len(), 1);
    let mut other = reading.clone();
    other["id"] = json!("personal");
    other["windows"][0]["used"] = json!(10);
    model::record_sample(&mut samples, &other);
    let mut reset = reading;
    reset["fetchedAt"] = json!((now + Duration::seconds(1)).to_rfc3339());
    reset["windows"][0]["used"] = json!(0);
    model::record_sample(&mut samples, &reset);
    assert_eq!(samples.len(), 3);
}
#[test]
fn badge_matches_the_10_15_20_thresholds() {
    let now = Utc::now();
    let week = 604800000_i64;
    let readings = vec![
        json!({"fetchedAt":now.to_rfc3339(),"error":null,"windows":[{"used":52,"windowMs":week,"resetsAt":(now+Duration::milliseconds(week*67/100)).to_rfc3339()},{"used":29,"windowMs":week,"resetsAt":(now+Duration::milliseconds(week*67/100)).to_rfc3339()},{"used":6,"windowMs":week,"resetsAt":(now+Duration::milliseconds(week*74/100)).to_rfc3339()},{"used":0,"windowMs":week,"resetsAt":(now+Duration::milliseconds(week*99/100)).to_rfc3339()}]}),
    ];
    assert_eq!(
        model::badge_count(
            &readings,
            &json!({"badge":true,"ahead":10,"behind":15,"minimumElapsed":20})
        ),
        2
    );
}
#[test]
fn account_ids_and_login_urls_reject_untrusted_paths_and_hosts() {
    assert!(!Account {
        id: "../../elsewhere".into(),
        provider: "claude".into(),
        primary: false,
        email: None,
        profile_path: None
    }
    .valid());
    assert!(backend::auth_url_allowed(
        "https://auth.openai.com/oauth/authorize?x=1"
    ));
    assert!(!backend::auth_url_allowed(
        "https://auth.openai.com.evil.invalid/login"
    ));
    assert!(!backend::auth_url_allowed("file:///tmp/test"));
}
#[tokio::test]
async fn executable_runner_does_not_expand_a_shell() {
    #[cfg(unix)]
    {
        let value = process::run(
            &PathBuf::from("/usr/bin/printf"),
            &["%s".into(), "literal $HOME; $(echo unsafe)".into()],
            &HashMap::new(),
        )
        .await
        .unwrap();
        assert_eq!(value, "literal $HOME; $(echo unsafe)");
        assert!(process::run(
            &PathBuf::from("/bin/sh"),
            &["-c".into(), "echo secret >&2; exit 1".into()],
            &HashMap::new()
        )
        .await
        .unwrap_err()
        .find("secret")
        .is_none());
    }
}

#[test]
fn grok_only_reads_reported_pools_and_keeps_breakdowns_out_of_limits() {
    let now = Utc::now();
    let reading=providers::grok(&json!({"text":"Weekly SuperGrok Limit\n38% used\nResets Dec 12, 2026 at 3:00 PM\nChat\n20%\nBuild\n18%\nExtra Usage Credits\n$24.50","plan":"SuperGrok","email":"test@example.invalid"}),now).unwrap();
    assert_eq!(reading["windows"].as_array().unwrap().len(), 1);
    assert_eq!(reading["windows"][0]["used"], 38.0);
    assert_eq!(reading["credits"][0]["value"], "$24.50");
    assert_eq!(reading["plan"], "SuperGrok");
    assert!(reading["windows"][0]["resetsAt"].is_string());
    assert!(providers::grok(
        &json!({"text":"Weekly limit\nChat\n38%\nUpgrade to SuperGrok"}),
        now
    )
    .is_err());
    let remaining = providers::grok(
        &json!({"text":"Weekly limit\n62% remaining","plan":"Upgrade to SuperGrok"}),
        now,
    )
    .unwrap();
    assert_eq!(remaining["windows"][0]["used"], 38.0);
    assert!(remaining["plan"].is_null());
}
#[test]
fn pulsar_theme_survives_restart() {
    let root = temp();
    let mut data = Data::load_with_legacy(root.clone(), None);
    data.update_settings(json!({"theme":"pulsarProviderColors"}))
        .unwrap();
    let loaded = Data::load_with_legacy(root.clone(), None);
    assert_eq!(loaded.saved.settings["theme"], "pulsarProviderColors");
    assert!(loaded.saved.accounts.iter().any(|a| a.provider == "grok"));
    fs::remove_dir_all(root).unwrap();
}

#[test]
fn dashboard_visibility_and_position_persist_without_disabling_badges() {
    let root = temp();
    let mut data = Data::load_with_legacy(root.clone(), None);
    assert_eq!(data.saved.settings["showInsights"], true);
    assert_eq!(data.saved.settings["insightsPlacement"], "top");
    assert_eq!(data.saved.settings["activeProviders"], json!([]));
    data.update_settings(json!({"showInsights":false,"insightsPlacement":"bottom"}))
        .unwrap();
    let mut loaded = Data::load_with_legacy(root.clone(), None);
    assert_eq!(loaded.saved.settings["showInsights"], false);
    assert_eq!(loaded.saved.settings["insightsPlacement"], "bottom");

    assert_eq!(loaded.saved.settings["badge"], true);
    loaded
        .update_settings(json!({"insightsPlacement":"invalid","showInsights":"false"}))
        .unwrap();
    assert_eq!(loaded.saved.settings["insightsPlacement"], "bottom");
    assert_eq!(loaded.saved.settings["showInsights"], false);
    fs::remove_dir_all(root).unwrap();
}

#[test]
fn provider_specific_visibility_filters_unknowns_and_survives_restart() {
    let root = temp();
    let mut data = Data::load_with_legacy(root.clone(), None);
    data.update_settings(json!({"activeProviders":["grok","unknown","grok"]}))
        .unwrap();
    let mut loaded = Data::load_with_legacy(root.clone(), None);
    assert_eq!(loaded.saved.settings["activeProviders"], json!(["grok"]));

    loaded
        .update_settings(json!({"activeProviders":[]}))
        .unwrap();
    assert_eq!(loaded.saved.settings["activeProviders"], json!([]));
    fs::remove_dir_all(root).unwrap();
}

#[test]
fn obsolete_visibility_preferences_do_not_activate_unused_providers() {
    let root = temp();
    let data = Data::load_with_legacy(root.clone(), None);
    let mut old = serde_json::to_value(&data.saved).unwrap();
    old["settings"]
        .as_object_mut()
        .unwrap()
        .remove("activeProviders");
    old["settings"]["hideUnconnectedProviders"] = json!(false);
    fs::write(
        root.join("accounts.json"),
        serde_json::to_vec(&old).unwrap(),
    )
    .unwrap();
    let loaded = Data::load_with_legacy(root.clone(), None);
    assert_eq!(loaded.saved.settings["activeProviders"], json!([]));
    fs::remove_dir_all(root).unwrap();
}

#[test]
fn omarchy_palette_accepts_only_hex_colors() {
    let palette = crate::backend::parse_omarchy_palette(
        r##"background = "#1a1b26"
foreground = '#c0caf5'
accent = "invalid"
unknown = "#ffffff""##,
    );
    assert_eq!(palette["background"], "#1a1b26");
    assert_eq!(palette["foreground"], "#c0caf5");
    assert!(palette.get("accent").is_none());
    assert!(palette.get("unknown").is_none());
}

#[test]
fn presentation_preferences_persist_without_changing_accounts() {
    let root = temp();
    let mut data = Data::load_with_legacy(root.clone(), None);
    let accounts = data.saved.accounts.len();
    assert_eq!(data.saved.settings["showProviderDetails"], true);
    assert_eq!(data.saved.settings["relativeDates"], false);
    data.update_settings(
        json!({"theme":"omarchy","showProviderDetails":false,"relativeDates":true}),
    )
    .unwrap();
    let reopened = Data::load_with_legacy(root.clone(), None);
    assert_eq!(reopened.saved.settings["theme"], "omarchy");
    assert_eq!(reopened.saved.settings["showProviderDetails"], false);
    assert_eq!(reopened.saved.settings["relativeDates"], true);
    assert_eq!(reopened.saved.accounts.len(), accounts);
    fs::remove_dir_all(root).unwrap();
}

#[test]
fn renewal_dates_validate_and_persist_per_account() {
    let root = temp();
    let mut data = Data::load_with_legacy(root.clone(), None);
    data.update_settings(
        json!({"renewalDates":{"claude":"2027-01-12","codex":"2027-02-30","unknown":"2027-01-01"}}),
    )
    .unwrap();
    let restored = Data::load_with_legacy(root.clone(), None);
    assert_eq!(
        restored.saved.settings["renewalDates"],
        json!({"claude":"2027-01-12"})
    );
    data.update_settings(json!({"renewalDates":{"claude":""}}))
        .unwrap();
    assert_eq!(data.saved.settings["renewalDates"], json!({}));
    fs::remove_dir_all(root).unwrap();
}

#[test]
fn supplied_orbital_tray_mark_decodes_with_and_without_insight_badge() {
    let plain = crate::tray_icon(false);
    let badged = crate::tray_icon(true);
    assert_eq!(plain.width(), 32);
    assert_eq!(plain.height(), 32);
    assert_eq!(plain.rgba().len(), 32 * 32 * 4);
    assert!(plain.rgba().chunks(4).any(|pixel| pixel[3] == 0));
    assert!(plain.rgba().chunks(4).any(|pixel| pixel[3] > 0));
    assert_ne!(plain.rgba(), badged.rgba());
}

#[test]
fn service_renewals_persist_and_cannot_be_overwritten_by_manual_settings() {
    let root = temp();
    let mut data = Data::load_with_legacy(root.clone(), None);
    let future = (chrono::Local::now().date_naive() + Duration::days(20)).to_string();
    assert!(data.record_renewal("claude", &future).unwrap());
    assert!(!data.record_renewal("codex", &future).unwrap());
    assert!(!data.record_renewal("unknown", &future).unwrap());
    assert!(!data.record_renewal("claude", "2027-02-30").unwrap());
    assert!(!data.record_renewal("claude", "2000-01-01").unwrap());
    data.update_settings(json!({"reportedRenewalDates":{"claude":"2099-01-01"}}))
        .unwrap();
    let restored = Data::load_with_legacy(root.clone(), None);
    assert_eq!(
        restored.saved.settings["reportedRenewalDates"]["claude"],
        future
    );
    fs::remove_dir_all(root).unwrap();
}

#[test]
fn claude_reads_the_new_plain_percentage_layout_without_using_contributions() {
    let page = json!({"text":"Your usage\nUltra\nThis week\nResets Saturday 3:00 AM\n40%\nClaude Code\n9%\nChats\n2%\nCowork\n29%\nFable\nUp to 50% of your weekly limit\nResets Saturday 3:00 AM\n74% of Fable limit\nLimit resets\nNo resets right now\nUsage credits\nCA$0","usageCreditsEnabled":false});
    let snapshot = providers::claude(&page, Utc::now()).unwrap();
    assert_eq!(snapshot["windows"].as_array().unwrap().len(), 2);
    assert_eq!(snapshot["windows"][0]["used"].as_f64(), Some(40.0));
    assert_eq!(snapshot["windows"][1]["used"].as_f64(), Some(74.0));
    assert_eq!(snapshot["plan"], "Ultra");
    assert_eq!(snapshot["resetCount"], 0);
    assert!(snapshot["windows"][1]["resetsAt"].is_string());
}

#[test]
fn dashboard_and_provider_navigation_have_separate_origin_lists() {
    let url = |text: &str| tauri::Url::parse(text).unwrap();
    let dashboard = if cfg!(windows) {
        "http://tauri.localhost/"
    } else {
        "tauri://localhost/"
    };
    assert!(backend::dashboard_url(&url(dashboard)));
    assert!(backend::dashboard_url(&url(&format!(
        "{dashboard}index.html"
    ))));
    assert!(!backend::dashboard_url(&url(&format!("{dashboard}app.js"))));
    assert!(!backend::dashboard_url(&url(
        "https://grok.com/dashboard/usage"
    )));
    for address in [
        "http://claude.ai/settings/usage",
        "https://claude.ai.evil.invalid/settings/usage",
        "https://another@claude.ai/settings/usage",
        "https://claude.ai:8443/settings/usage",
        "aibar-claude://report?data=not-an-internal-callback",
        "file:///etc/hosts",
        dashboard,
    ] {
        assert!(!backend::provider_url(&url(address), false));
        assert!(!backend::provider_url(&url(address), true));
    }
    assert!(backend::provider_url(
        &url("https://accounts.google.com/login"),
        false
    ));
    assert!(backend::provider_url(
        &url("https://claude.ai/settings/usage"),
        false
    ));
    assert!(!backend::provider_url(
        &url("https://claude.ai/settings/usage"),
        true
    ));
    assert!(backend::provider_url(
        &url("https://grok.com/dashboard/usage"),
        true
    ));
    assert!(!backend::provider_url(
        &url("https://grok.com/dashboard/usage"),
        false
    ));
    assert!(!backend::auth_url_allowed(
        "https://someone@auth.openai.com/oauth/authorize"
    ));
    assert!(!backend::auth_url_allowed(
        "https://auth.openai.com:4443/oauth/authorize"
    ));
}

#[test]
fn external_storage_paths_and_untrusted_settings_do_not_survive_loading() {
    let root = temp();
    let mut original = serde_json::to_value(model::Saved::default()).unwrap();
    original["accounts"][0]["profilePath"] = json!(root.parent().unwrap());
    original["settings"]["interval"] = json!(u64::MAX);
    original["settings"]["ahead"] = json!("\" autofocus");
    original["settings"]["privateToken"] = json!("test-marker");
    original["settings"]["commands"] = json!({"claude":"/bin/false"});
    fs::write(root.join("accounts.json"), original.to_string()).unwrap();
    let data = Data::load_with_legacy(root.clone(), None);
    assert_eq!(data.saved.settings["interval"], 30);
    assert_eq!(data.saved.settings["ahead"], 10);
    assert_eq!(data.saved.settings["commands"], json!({}));
    assert!(data.saved.settings.get("privateToken").is_none());
    assert_eq!(
        data.profile(&data.saved.accounts[0]).unwrap(),
        root.join("profiles/claude")
    );
    let mut forged = data.saved.accounts[0].clone();
    forged.profile_path = Some(root.join("profiles/grok"));
    assert!(data.profile(&forged).is_err());
    fs::remove_dir_all(root).unwrap();
}

#[test]
fn failed_writes_do_not_leave_new_account_or_settings_in_memory() {
    let root = temp();
    fs::write(root.join("accounts.json"), "corrupt").unwrap();
    let mut data = Data::load_with_legacy(root.clone(), None);
    let before = serde_json::to_value(&data.saved).unwrap();
    assert!(data
        .add_account(Account {
            id: "test".into(),
            provider: "amp".into(),
            primary: false,
            email: None,
            profile_path: None
        })
        .is_err());
    assert!(data.update_settings(json!({"theme":"pulsar"})).is_err());
    assert_eq!(serde_json::to_value(&data.saved).unwrap(), before);
    fs::remove_dir_all(root).unwrap();
}

#[cfg(unix)]
#[test]
fn symlinks_cannot_redirect_settings_or_expose_profile_data() {
    use std::os::unix::fs::{symlink, PermissionsExt};
    let root = temp();
    let other = temp();
    let data = Data::load_with_legacy(root.clone(), None);
    let original = other.join("innocent");
    fs::write(&original, "do not touch").unwrap();
    symlink(&original, root.join("accounts.tmp")).unwrap();
    data.save().unwrap();
    assert_eq!(fs::read_to_string(&original).unwrap(), "do not touch");
    assert_eq!(root.metadata().unwrap().permissions().mode() & 0o777, 0o700);
    let file = root.join("accounts.json");
    assert_eq!(file.metadata().unwrap().permissions().mode() & 0o777, 0o600);
    fs::remove_file(&file).unwrap();
    symlink(&original, &file).unwrap();
    assert!(data.save().is_err());
    assert!(model::read_file(&file, 1024).is_err());
    assert!(model::read_file(&original, 5).is_err());
    symlink(&other, root.join("profiles")).unwrap();
    assert!(data.profile(&data.saved.accounts[0]).is_err());
    assert!(!other.join("claude").exists());
    fs::remove_dir_all(root).unwrap();
    fs::remove_dir_all(other).unwrap();
}

#[test]
fn command_discovery_does_not_fallback_from_invalid_or_mismatched_paths() {
    assert!(process::executable("amp", Some("amp")).is_err());
    assert!(process::executable("amp", Some("/usr/bin/printf")).is_err());
    assert!(process::executable("amp", Some("/missing/amp")).is_err());
    assert!(process::executable("../amp", None).is_err());
    let environment = process::child_environment();
    assert!(environment.iter().all(|(key, _)| ![
        "AMP_API_KEY",
        "OPENAI_API_KEY",
        "ANTHROPIC_API_KEY",
        "NODE_OPTIONS",
        "LD_PRELOAD",
        "DYLD_INSERT_LIBRARIES",
        "BASH_ENV"
    ]
    .iter()
    .any(|danger| key == danger)));
    if let Some((_, path)) = environment.iter().find(|(k, _)| k == "PATH") {
        assert!(std::env::split_paths(path).all(|p| p.is_absolute()));
    }
}

#[test]
fn mismatched_signins_do_not_leak_another_accounts_metadata() {
    let root = temp();
    let mut data = Data::load_with_legacy(root.clone(), None);
    let account = Account {
        id: "extra".into(),
        provider: "claude".into(),
        primary: false,
        email: Some("intended@example.invalid".into()),
        profile_path: None,
    };
    let pending =
        json!({"fetchedAt":Utc::now().to_rfc3339(),"plan":"PrivatePlan","windows":[],"credits":[]});
    data.set_reading(&account, Ok(pending));
    assert!(data.readings[0]["error"].is_string());
    assert!(data.readings[0]["plan"].is_null());
    assert!(data.samples.is_empty());
    let other = json!({"email":"other@example.invalid","fetchedAt":Utc::now().to_rfc3339(),"plan":"PrivatePlan","windows":[],"credits":[],"resetCount":3,"resets":[{"title":"PrivateReset"}]});
    data.set_reading(&account, Ok(other));
    let output = &data.readings[0];
    assert!(output["error"].is_string());
    assert_eq!(output["email"], "intended@example.invalid");
    assert!(output["plan"].is_null());
    assert!(output["resetCount"].is_null());
    assert_eq!(output["resets"], json!([]));
    assert!(data.samples.is_empty());
    fs::remove_dir_all(root).unwrap();
}

#[test]
fn history_contains_summary_fields_without_identity_or_reset_identifiers() {
    let mut samples = vec![];
    let reading = json!({"id":"codex","provider":"codex","email":"private@example.invalid","plan":"Plus","fetchedAt":Utc::now().to_rfc3339(),"resetCount":2,"resets":[{"title":"Full reset","expiresAt":"2027-01-01T00:00:00Z","id":"opaque-provider-id"}],"windows":[],"credits":[]});
    model::record_sample(&mut samples, &reading);
    assert_eq!(samples[0]["plan"], "Plus");
    assert_eq!(samples[0]["resetCount"], 2);
    assert_eq!(samples[0]["resets"][0]["title"], "Full reset");
    assert!(samples[0].get("email").is_none());
    assert!(samples[0]["resets"][0].get("id").is_none());
}

#[test]
fn out_of_range_provider_times_do_not_overflow() {
    let now = Utc::now();
    assert!(providers::claude_reset("Resets in 9223372036854775807d", now).is_none());
    assert!(providers::claude_reset("Saturday 99:99 AM", now).is_none());
    assert!(providers::claude_reset("Saturday 00:15 PM", now).is_none());
    let quota = providers::codex(
        &json!({"rateLimits":{"primary":{"usedPercent":5,"windowDurationMins":i64::MAX}}}),
        now,
    )
    .unwrap();
    assert!(quota["windows"][0]["windowMs"].is_null());
}

#[test]
fn reserved_account_names_and_case_aliases_cannot_share_profiles() {
    let mut account = Account {
        id: "legacy-personal_3".into(),
        provider: "claude".into(),
        primary: false,
        email: None,
        profile_path: None,
    };
    assert!(account.valid());
    for invalid in [
        "__proto__",
        "constructor",
        "toString",
        "AUX",
        "con",
        "COM2",
        "lPt9",
        "NUL",
        "Claude",
        "grok",
        "AMP",
    ] {
        account.id = invalid.into();
        assert!(!account.valid(), "{invalid}");
    }
    account.primary = true;
    account.id = "codex".into();
    assert!(!account.valid());
    account.id = "claude".into();
    assert!(account.valid());
    let root = temp();
    let registry = root.join("accounts.json");
    for invalid in ["Work", "WORK", "grok", "__proto__"] {
        let stored=json!({"version":1,"accounts":[{"id":"Work","provider":"claude","primary":false},{"id":invalid,"provider":"amp","primary":false}],"settings":{}}).to_string();
        fs::write(&registry, &stored).unwrap();
        let data = Data::load_with_legacy(root.clone(), None);
        assert!(data.error.is_some());
        assert!(data.save().is_err());
        assert!(data.save_history().is_err());
        assert_eq!(fs::read_to_string(&registry).unwrap(), stored);
    }
    fs::remove_dir_all(root).unwrap();
}

#[test]
fn bounded_handle_reads_accept_only_regular_files_within_the_limit() {
    let root = temp();
    let path = root.join("source");
    fs::write(&path, b"summary").unwrap();
    assert_eq!(model::read_file(&path, 7).unwrap(), b"summary");
    assert_eq!(model::read_file(&path, u64::MAX).unwrap(), b"summary");
    assert!(model::read_file(&path, 6).is_err());
    assert!(model::read_file(&root, 1024).is_err());
    fs::remove_dir_all(root).unwrap();
}

#[cfg(unix)]
#[test]
fn a_fifo_or_broken_registry_link_cannot_block_or_trigger_legacy_migration() {
    use std::os::unix::fs::symlink;
    let root = temp();
    let legacy = temp();
    let pipe = root.join("pipe");
    assert!(std::process::Command::new("/usr/bin/mkfifo")
        .arg(&pipe)
        .status()
        .unwrap()
        .success());
    assert!(model::read_file(&pipe, 1024).is_err());
    assert!(model::read_file(std::path::Path::new("/dev/null"), 1024).is_err());
    let registry = root.join("accounts.json");
    symlink(root.join("absent"), &registry).unwrap();
    let mut old = Data::load_with_legacy(legacy.clone(), None);
    old.update_settings(json!({"theme":"pulsar"})).unwrap();
    let data = Data::load_with_legacy(root.clone(), Some(legacy.clone()));
    assert!(data.error.is_some());
    assert_ne!(data.saved.settings["theme"], "pulsar");
    assert!(data.save_history().is_err());
    assert!(registry.is_symlink());
    fs::remove_dir_all(root).unwrap();
    fs::remove_dir_all(legacy).unwrap();
}

#[test]
fn claude_only_persists_strict_usage_fields() {
    let page = json!({
        "text":"Your usage\nThis week\n32%\nResets Saturday 3:00 AM secret\nCloud session credits\n$250 of $250 left\nExpires 12:59 AM PDT, November 5\nUsage credits\nCA$0 private\nMonthly spend limit\nCA$120",
        "plan":"Ultra secret"
    });
    let result = providers::claude(&page, Utc::now()).unwrap();
    assert!(result["windows"][0]["resetDescription"].is_null());
    assert!(result["plan"].is_null());
    assert_eq!(result["credits"].as_array().unwrap().len(), 1);
    assert_eq!(result["credits"][0]["value"], "$250 of $250 left");
    assert_eq!(
        result["credits"][0]["detail"],
        "Expires 12:59 AM PDT, November 5"
    );
    assert!(!result.to_string().contains("secret"));
}

#[test]
fn secondary_billing_requires_a_matching_identity_from_the_billing_page() {
    let mut account = Account {
        id: "work".into(),
        provider: "claude".into(),
        primary: false,
        email: Some("work@example.invalid".into()),
        profile_path: None,
    };
    let date = json!({"date":"2030-03-12"});
    for provider in ["claude", "grok"] {
        account.provider = provider.into();
        assert_eq!(backend::verified_renewal(&account, &date), None);
        assert_eq!(
            backend::verified_renewal(
                &account,
                &json!({"date":"2030-03-12","email":"other@example.invalid"})
            ),
            None
        );
        assert_eq!(
            backend::verified_renewal(
                &account,
                &json!({"date":"2030-03-12","email":"Work@Example.invalid"})
            ),
            Some("2030-03-12")
        );
    }
    account.primary = true;
    assert_eq!(
        backend::verified_renewal(&account, &date),
        Some("2030-03-12")
    );
}

#[test]
fn provider_urls_support_expected_sso_hosts_and_reject_cross_provider_hosts() {
    let url = |text: &str| tauri::Url::parse(text).unwrap();
    for claude_only in [
        "https://auth.anthropic.com/authorize",
        "https://sso.claude.com/sso/start",
        "https://api.workos.com/sso/authorize",
        "https://auth.workos.com/sso/saml/acs/conn_123",
    ] {
        assert!(backend::provider_url(&url(claude_only), false));
        assert!(!backend::provider_url(&url(claude_only), true));
    }
    for shared_sso in [
        "https://account.apple.com/auth/authorize",
        "https://login.microsoftonline.com/common/oauth2",
        "https://device.login.microsoftonline.com/common/oauth2/deviceauth",
        "https://certauth.login.microsoftonline.com/common/oauth2",
        "https://login.microsoft.com/common/oauth2",
        "https://login.live.com/oauth20_authorize.srf",
        "https://login.windows.net/tenant/saml2",
        "https://sts.windows.net/tenant/",
        "https://autologon.microsoftazuread-sso.com/tenant/winauth/sso",
        "https://enterpriseregistration.windows.net/enrollmentserver",
        "https://login.microsoftonline.us/common/oauth2",
        "https://login-us.microsoftonline.com/common/oauth2",
        "https://login.partner.microsoftonline.cn/common/oauth2",
        "https://login.chinacloudapi.cn/common/oauth2",
    ] {
        assert!(backend::provider_url(&url(shared_sso), false));
        assert!(backend::provider_url(&url(shared_sso), true));
    }
    for impostor in [
        "http://sso.claude.com/sso/start",
        "https://sso.claude.com.evil.invalid/sso/start",
        "https://api.workos.com.evil.invalid/sso/authorize",
        "https://api.workos.com:8443/sso/authorize",
        "https://user@login.microsoft.com/common/oauth2",
    ] {
        assert!(!backend::provider_url(&url(impostor), false));
        assert!(!backend::provider_url(&url(impostor), true));
    }
    assert!(backend::provider_url(&url("https://api.x.com/2/users"), true));
    assert!(!backend::provider_url(&url("https://api.x.com/2/users"), false));
}

#[cfg(unix)]
#[test]
fn executable_discovery_rejects_group_writable_binaries_and_symlink_dirs() {
    use std::os::unix::fs::{symlink, MetadataExt, PermissionsExt};
    // Place test fixture under $HOME (not /tmp, which is world-writable 01777 on Linux
    // and intentionally rejected by trusted_directory's ancestor check).
    let base = dirs::home_dir()
        .filter(|p| {
            p.ancestors().all(|a| {
                a.metadata()
                    .map(|m| m.mode() & 0o022 == 0)
                    .unwrap_or(false)
            })
        })
        .unwrap_or_else(std::env::temp_dir);
    let root = base.join(format!(".pulsarbar-exec-test-{}", uuid::Uuid::new_v4()));
    struct Cleanup(PathBuf);
    impl Drop for Cleanup {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }
    let _cleanup = Cleanup(root.clone());

    let dir = root.join("bin");
    fs::create_dir_all(&dir).unwrap();
    fs::set_permissions(&root, fs::Permissions::from_mode(0o700)).unwrap();
    fs::set_permissions(&dir, fs::Permissions::from_mode(0o700)).unwrap();
    let bin = dir.join("amp");
    fs::write(&bin, "#!/bin/sh\nexit 0\n").unwrap();
    fs::set_permissions(&bin, fs::Permissions::from_mode(0o700)).unwrap();
    assert!(process::executable("amp", Some(bin.to_str().unwrap())).is_ok());

    fs::set_permissions(&bin, fs::Permissions::from_mode(0o720)).unwrap();
    assert!(process::executable("amp", Some(bin.to_str().unwrap())).is_err());

    fs::set_permissions(&bin, fs::Permissions::from_mode(0o700)).unwrap();
    let linked_dir = root.join("linked");
    symlink(&dir, &linked_dir).unwrap();
    assert!(model::private_directory(&linked_dir).is_err());
}

#[test]
fn history_load_drops_invalid_numeric_fields_and_remove_account_preserves_primary() {
    let root = temp();
    let mut data = Data::load_with_legacy(root.clone(), None);
    let extra = Account {
        id: "work".into(),
        provider: "amp".into(),
        primary: false,
        email: Some("work@example.invalid".into()),
        profile_path: None,
    };
    data.add_account(extra).unwrap();
    assert!(data.remove_account("amp").is_ok());
    assert!(data.saved.accounts.iter().any(|a| a.id == "amp"));
    data.remove_account("work").unwrap();
    assert!(!data.saved.accounts.iter().any(|a| a.id == "work"));

    let now = Utc::now().to_rfc3339();
    let poisoned = json!({
        "version": 1,
        "samples": [
            {"id":"codex","provider":"codex","fetchedAt":now,"windows":[{"id":"w","used":42.0}]},
            {"id":"codex","provider":"codex","fetchedAt":now,"windows":[{"id":"w","used":"0%;background:url(evil)"}]},
            {"id":"codex","provider":"codex","fetchedAt":"not-a-date","windows":[{"id":"w","used":10.0}]}
        ],
        "ampReports": [
            {"id":"amp","start":now,"cost":12.5,"orbHours":2.0},
            {"id":"amp","start":now,"cost":"0px;background:red","orbHours":2.0},
            {"id":"amp","start":now,"cost":-5.0}
        ]
    });
    fs::write(root.join("usage-history.json"), poisoned.to_string()).unwrap();
    let loaded = Data::load_with_legacy(root.clone(), None);
    assert_eq!(loaded.samples.len(), 1);
    assert_eq!(loaded.amp_reports.len(), 1);
    fs::remove_dir_all(root).unwrap();
}

#[test]
fn grok_only_persists_strict_reset_and_plan_fields() {
    let now = Utc::now();
    let page = json!({
        "text": "Weekly SuperGrok Limit\n28% used\nReset secret private note from page\nExtra Usage Credits\n$15.00",
        "plan": "SuperGrok secret leaked string",
        "email": "test@example.invalid"
    });
    let result = providers::grok(&page, now).unwrap();
    assert!(result["windows"][0]["resetDescription"].is_null());
    assert!(result["plan"].is_null());
    assert!(!result.to_string().contains("secret"));

    let valid = providers::grok(
        &json!({
            "text": "Weekly SuperGrok Limit\n28% used\nNext reset: in 2h 30m",
            "plan": "SuperGrok Heavy"
        }),
        now,
    )
    .unwrap();
    assert_eq!(
        valid["windows"][0]["resetDescription"],
        "Next reset: in 2h 30m"
    );
    assert!(valid["windows"][0]["resetsAt"].is_string());
    assert_eq!(valid["plan"], "SuperGrok Heavy");
}

#[test]
fn claude_reset_handles_year_rollover_abbreviations_and_relative_units() {
    use chrono::TimeZone;
    let dec = Utc.with_ymd_and_hms(2026, 12, 28, 18, 0, 0).unwrap();
    let rolled = providers::claude_reset("Resets Jan 3 at 3:00 AM", dec).unwrap();
    let rolled_dt = chrono::DateTime::parse_from_rfc3339(&rolled).unwrap();
    assert_eq!(rolled_dt.format("%Y-%m-%d").to_string(), "2027-01-03");

    let rel = providers::claude_reset("Resets in 3 hr 15 min", dec).unwrap();
    let rel_dt = chrono::DateTime::parse_from_rfc3339(&rel).unwrap();
    assert_eq!(
        rel_dt.signed_duration_since(dec),
        Duration::minutes(3 * 60 + 15)
    );

    assert!(providers::claude_reset("Resets Fri 2:00 PM", dec).is_some());
    assert!(providers::claude_reset("Resets 3:00 PM", dec).is_some());
    assert!(providers::claude_reset("Reset Saturday 3:00 AM PDT", dec).is_some());
}

#[test]
fn history_deduplicates_jittery_relative_resets_and_preserves_partial_peaks() {
    use chrono::TimeZone;
    let base = Utc.with_ymd_and_hms(2026, 6, 10, 12, 1, 0).unwrap();
    let mut samples = vec![];
    let first = json!({
        "id": "claude",
        "provider": "claude",
        "fetchedAt": base.to_rfc3339(),
        "windows": [
            {"id": "Current session", "used": 20.0, "resetsAt": (base + Duration::hours(3)).to_rfc3339()},
            {"id": "Fable · Weekly", "used": 40.0, "resetsAt": (base + Duration::days(4)).to_rfc3339()}
        ],
        "credits": []
    });
    let second = json!({
        "id": "claude",
        "provider": "claude",
        "fetchedAt": (base + Duration::seconds(45)).to_rfc3339(),
        "windows": [
            {"id": "Current session", "used": 25.0, "resetsAt": (base + Duration::hours(3) + Duration::seconds(45)).to_rfc3339()},
            {"id": "Fable · Weekly", "used": 40.0, "resetsAt": (base + Duration::days(4)).to_rfc3339()}
        ],
        "credits": []
    });
    model::record_sample(&mut samples, &first);
    model::record_sample(&mut samples, &second);
    assert_eq!(samples.len(), 1);
    assert_eq!(samples[0]["windows"][0]["used"], 25.0);

    // A partial read missing Fable must not erase the earlier complete sample.
    let partial = json!({
        "id": "claude",
        "provider": "claude",
        "fetchedAt": (base + Duration::seconds(90)).to_rfc3339(),
        "windows": [
            {"id": "Current session", "used": 26.0, "resetsAt": (base + Duration::hours(3) + Duration::seconds(45)).to_rfc3339()}
        ],
        "credits": []
    });
    model::record_sample(&mut samples, &partial);
    assert_eq!(samples.len(), 2);
}

#[test]
fn badge_counts_100_percent_limit_reached_and_private_directory_rejects_parent_dir() {
    let now = Utc::now();
    let week = 604800000_i64;
    let readings = vec![json!({
        "fetchedAt": now.to_rfc3339(),
        "error": null,
        "windows": [{
            "used": 100.0,
            "windowMs": week,
            "resetsAt": (now + Duration::milliseconds(week * 5 / 100)).to_rfc3339()
        }]
    })];
    assert_eq!(
        model::badge_count(
            &readings,
            &json!({"badge":true,"ahead":10,"behind":15,"minimumElapsed":20})
        ),
        1
    );
    assert!(model::private_directory(std::path::Path::new("/tmp/a/../b")).is_err());
}

#[test]
fn history_overview_detail_burn_curve_and_exports_work_without_live_readings() {
    let dir = std::env::temp_dir().join(format!("pulsarbar-hist-{}", uuid::Uuid::new_v4()));
    let _ = fs::create_dir_all(&dir);
    let mut data = Data::load_with_legacy(dir.clone(), None);
    let weeks = model::weeks_count(12);
    let w0 = weeks[0].0;
    let w1 = weeks[1].0;
    let w2 = weeks[2].0;
    let claude = data
        .saved
        .accounts
        .iter()
        .find(|a| a.id == "claude")
        .unwrap()
        .clone();

    let mk = |t: chrono::DateTime<Utc>, used: f64, reset_at: chrono::DateTime<Utc>| {
        json!({
            "fetchedAt": t.to_rfc3339(),
            "windows": [{"id": "weekly", "title": "All models · Weekly", "used": used, "resetsAt": reset_at.to_rfc3339()}],
            "credits": [{"id": "usage", "title": "Usage credits", "value": "$12.00"}],
            "resets": []
        })
    };
    data.set_reading(&claude, Ok(mk(w2 + Duration::hours(2), 50.0, w2 + Duration::days(7))));
    data.set_reading(&claude, Ok(mk(w1 + Duration::hours(2), 94.0, w1 + Duration::days(7))));
    data.set_reading(&claude, Ok(mk(w0 + Duration::hours(2), 82.0, w0 + Duration::hours(3))));
    data.set_reading(&claude, Ok(mk(w0 + Duration::hours(4), 10.0, w0 + Duration::days(7))));
    data.set_reading(&claude, Ok(mk(w0 + Duration::hours(6), 44.0, w0 + Duration::days(7))));
    assert!(data.history_dirty);

    // Clear live readings to prove archive-backed windows and history detail still work offline.
    data.readings.clear();
    let overview = data.history_overview(12);
    assert_eq!(overview["rangeWeeks"], 12);
    let claude_row = overview["rows"]
        .as_array()
        .unwrap()
        .iter()
        .find(|r| r["provider"] == "claude")
        .unwrap();
    assert_eq!(claude_row["peakLabel"], "94%");
    assert_eq!(claude_row["recordedWeeks"], 3);
    let empty_cells = claude_row["cells"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|c| c["intensity"].is_null())
        .count();
    assert_eq!(empty_cells, 9);

    let detail = data.history_detail("claude", None, 12, None);
    assert_eq!(detail["windows"].as_array().unwrap().len(), 1);
    assert_eq!(detail["metrics"]["wowDelta"], 44.0);
    assert_eq!(detail["metrics"]["highPressureWeeks"], 1);
    assert_eq!(detail["metrics"]["totalResets"], 1);
    let pts = detail["burnCurve"]["points"].as_array().unwrap();
    assert_eq!(pts.len(), 3);
    assert_eq!(pts.iter().filter(|p| p["isResetDrop"] == true).count(), 1);

    let csv = data.export_history_csv(Some("claude"), Some("weekly"), 12);
    assert!(csv.contains("provider,window,week_start,peak_used_percent"));
    assert!(csv.contains("94.0"));
    let exported_json = data.export_history_json(26);
    assert_eq!(exported_json["rangeWeeks"], 26);
    assert!(exported_json["samples"].as_array().unwrap().len() >= 3);

    let rt = tokio::runtime::Runtime::new().unwrap();
    let backend = backend::Backend::new(dir.clone());
    let snap = rt.block_on(backend.snapshot());
    assert!(snap.get("history").is_none());
    assert!(snap["recordedAccounts"].is_array());
    assert!(snap["historyMeta"]["samples"].is_u64());

    // Monthly plan cost rollup and verified release checker validation.
    data.update_settings(json!({"monthlyCosts": {"claude": 100.0, "codex": -5.0}}))
        .unwrap();
    let overview_with_cost = data.history_overview(12);
    assert_eq!(overview_with_cost["summary"]["subscriptionMonthly"], 100.0);
    assert_eq!(overview_with_cost["summary"]["estimatedMonthlySpend"], 100.0);

    let sha = "a".repeat(64);
    let release_json = json!({
        "tag_name": "v0.5.0",
        "draft": false,
        "prerelease": false,
        "html_url": "https://github.com/sample-org/pulsarbar/releases/tag/v0.5.0",
        "assets": [{"name": "SHA256SUMS", "state": "uploaded", "size": 256, "digest": format!("sha256:{sha}")}]
    })
    .to_string();
    let upd = model::validate_release_response(release_json.as_bytes(), "sample-org", "pulsarbar", "0.4.0");
    assert_eq!(upd["status"], "updateAvailable");
    assert_eq!(upd["latest"], "0.5.0");
    let up_to_date = model::validate_release_response(release_json.as_bytes(), "sample-org", "pulsarbar", "0.5.0");
    assert_eq!(up_to_date["status"], "upToDate");
    let unconf = model::validate_release_response(release_json.as_bytes(), "", "pulsarbar", "0.4.0");
    assert_eq!(unconf["status"], "unconfigured");

    let _ = fs::remove_dir_all(dir);
}

#[test]
fn desktop_import_merge_right_sizing_rhythm_and_alerts_work() {
    let dir = std::env::temp_dir().join(format!("pulsarbar-v05-{}", uuid::Uuid::new_v4()));
    let _ = fs::create_dir_all(&dir);
    let mut data = Data::load_with_legacy(dir.clone(), None);
    let weeks = model::weeks_count(8);
    let claude = data
        .saved
        .accounts
        .iter()
        .find(|a| a.id == "claude")
        .unwrap()
        .clone();
    let codex = data
        .saved
        .accounts
        .iter()
        .find(|a| a.id == "codex")
        .unwrap()
        .clone();

    data.saved.settings["monthlyCosts"] = json!({"claude": 200.0, "codex": 20.0});
    for (idx, (start, _)) in weeks.iter().take(5).enumerate() {
        let t1 = *start + Duration::hours(36);
        let t2 = t1 + Duration::minutes(30);
        data.set_reading(
            &claude,
            Ok(json!({
                "fetchedAt": t1.to_rfc3339(),
                "windows": [{"id": "weekly", "title": "Weekly", "used": 14.0 + idx as f64}],
                "credits": [], "resets": []
            })),
        );
        data.set_reading(
            &claude,
            Ok(json!({
                "fetchedAt": t2.to_rfc3339(),
                "windows": [{"id": "weekly", "title": "Weekly", "used": 22.0 + idx as f64}],
                "credits": [], "resets": []
            })),
        );
        data.set_reading(
            &codex,
            Ok(json!({
                "fetchedAt": t1.to_rfc3339(),
                "windows": [{"id": "weekly", "title": "Weekly", "used": 75.0}],
                "credits": [], "resets": []
            })),
        );
        data.set_reading(
            &codex,
            Ok(json!({
                "fetchedAt": t2.to_rfc3339(),
                "windows": [{"id": "weekly", "title": "Weekly", "used": if idx < 4 { 100.0 } else { 90.0 }}],
                "credits": [], "resets": []
            })),
        );
    }

    let overview = data.history_overview(8);
    let signals = overview["rightSizing"].as_array().unwrap();
    assert!(signals
        .iter()
        .any(|s| s["provider"] == "codex" && s["kind"] == "bottlenecked"));
    assert!(signals
        .iter()
        .any(|s| s["provider"] == "claude" && s["kind"] == "overProvisioned"));
    assert!(overview["burnRhythm"]["sampleIntervals"].as_u64().unwrap() >= 4);

    // Import cross-platform sanitized export (macOS `usedPercent` key) and verify dedup.
    let now = Utc::now();
    let portable = json!({
        "samples": [
            {
                "provider": "gemini",
                "fetchedAt": (now - Duration::hours(2)).to_rfc3339(),
                "windows": [{"id": "pro", "title": "Gemini Pro", "usedPercent": 42.0}]
            }
        ],
        "ampReports": []
    });
    let bytes = serde_json::to_vec(&portable).unwrap();
    let res1 = data.import_history_bytes(&bytes).unwrap();
    assert_eq!(res1["addedSamples"], 1);
    let res2 = data.import_history_bytes(&bytes).unwrap();
    assert_eq!(res2["addedSamples"], 0);
    assert_eq!(res2["skippedSamples"], 1);

    // Alert evaluator: threshold dedup + reset detection.
    let mut eval = model::AlertEvaluator::default();
    let settings = json!({
        "alertsEnabled": true,
        "alertsWarnThreshold": 85,
        "alertsNotifyOnReset": true,
        "alertsNotifyOnExpiring": true,
        "showUsed": true
    });
    let reset1 = now + Duration::hours(24);
    let high = vec![json!({
        "id": "codex",
        "provider": "codex",
        "fetchedAt": now.to_rfc3339(),
        "windows": [{"id": "weekly", "title": "Weekly", "used": 88.0, "resetsAt": reset1.to_rfc3339()}],
        "resets": [{"id": "r1", "expiresAt": (now + Duration::hours(12)).to_rfc3339()}]
    })];
    let first = eval.evaluate(&high, &settings, now);
    assert_eq!(first.len(), 2);
    assert!(eval.evaluate(&high, &settings, now + Duration::minutes(5)).is_empty());
    let after_reset = vec![json!({
        "id": "codex",
        "provider": "codex",
        "fetchedAt": (now + Duration::minutes(10)).to_rfc3339(),
        "windows": [{"id": "weekly", "title": "Weekly", "used": 0.0, "resetsAt": (reset1 + Duration::days(7)).to_rfc3339()}],
        "resets": []
    })];
    let third = eval.evaluate(&after_reset, &settings, now + Duration::minutes(10));
    assert_eq!(third.len(), 1);
    assert!(third[0].title.contains("limit reset"));
    assert_eq!(
        model::highest_pressure_label(&high, &settings, now).as_deref(),
        Some("ChatGPT / Codex 88% used")
    );

    let _ = fs::remove_dir_all(&dir);
}

#[test]
fn desktop_v06_timeline_ics_headroom_digest_quiet_hours_and_folder_sync_work() {
    let dir = std::env::temp_dir().join(format!("pulsarbar-v06-{}", uuid::Uuid::new_v4()));
    let sync_dir = std::env::temp_dir().join(format!("pulsarbar-sync-{}", uuid::Uuid::new_v4()));
    let _ = fs::create_dir_all(&dir);
    let _ = fs::create_dir_all(&sync_dir);

    let now = Utc::now();
    let mut data = Data::load_with_legacy(dir.clone(), None);
    let claude = data.saved.accounts.iter().find(|a| a.id == "claude").unwrap().clone();
    let codex = data.saved.accounts.iter().find(|a| a.id == "codex").unwrap().clone();
    data.saved.settings["monthlyCosts"] = json!({"claude": 100.0});
    data.saved.settings["renewalDates"] = json!({"claude": "2026-12-20"});
    data.set_reading(
        &claude,
        Ok(json!({
            "fetchedAt": now.to_rfc3339(),
            "windows": [{"id": "weekly", "title": "Weekly", "used": 86.0, "resetsAt": (now + Duration::days(2)).to_rfc3339()}],
            "credits": [], "resets": []
        })),
    );
    data.set_reading(
        &codex,
        Ok(json!({
            "fetchedAt": now.to_rfc3339(),
            "windows": [{"id": "weekly", "title": "Codex · Weekly", "used": 18.0, "resetsAt": (now + Duration::days(6)).to_rfc3339()}],
            "credits": [], "resets": [{"id": "r1", "expiresAt": (now + Duration::days(3)).to_rfc3339()}]
        })),
    );

    let best = model::best_headroom(&data.readings, now);
    assert_eq!(best["provider"], "codex");
    assert_eq!(best["headroomPercent"], 82.0);

    let events = model::upcoming_events(&data, now, 10);
    assert!(events.len() >= 3);
    let ics = model::export_calendar_ics(&events, now);
    assert!(ics.contains("BEGIN:VCALENDAR") && ics.contains("BEGIN:VALARM"));

    let md = model::weekly_markdown_digest(&data, 8, None);
    assert!(md.contains("# PULSARBAR Weekly Digest"));
    assert!(md.contains("Claude"));

    // Quiet hours wrap across midnight.
    let q = json!({"alertsQuietEnabled": true, "alertsQuietStart": 22, "alertsQuietEnd": 8});
    assert!(model::is_quiet_hour(&q, 23));
    assert!(model::is_quiet_hour(&q, 3));
    assert!(!model::is_quiet_hour(&q, 14));

    // Zero-cloud folder sync merges peer host into local data.
    let peer = json!({
        "samples": [{
            "provider": "gemini",
            "fetchedAt": (now - Duration::hours(1)).to_rfc3339(),
            "windows": [{"id": "w", "title": "Gemini · Weekly", "usedPercent": 33.0}]
        }],
        "ampReports": []
    });
    fs::write(sync_dir.join("pulsarbar-peer-linux.json"), serde_json::to_vec(&peer).unwrap()).unwrap();
    let res = model::sync_history_with_folder(&mut data, &sync_dir, "work-mac").unwrap();
    assert_eq!(res["peersScanned"], 1);
    assert_eq!(res["addedSamples"], 1);
    assert!(sync_dir.join("pulsarbar-work-mac.json").is_file());

    let _ = fs::remove_dir_all(&dir);
    let _ = fs::remove_dir_all(&sync_dir);
}

#[test]
fn desktop_security_hardening_csv_ics_digest_and_fast_snapshot_work() {
    let dir = std::env::temp_dir().join(format!("pulsarbar-sec-{}", uuid::Uuid::new_v4()));
    let _ = fs::create_dir_all(&dir);
    let now = Utc::now();
    let mut data = Data::load_with_legacy(dir.clone(), None);
    let claude = data.saved.accounts.iter().find(|a| a.id == "claude").unwrap().clone();
    data.set_reading(
        &claude,
        Ok(json!({
            "fetchedAt": now.to_rfc3339(),
            "windows": [{"id": "=CMD|' /C calc'!A0", "title": "=HYPERLINK(\"evil\")|Weekly", "used": 77.0, "resetsAt": (now + Duration::hours(12)).to_rfc3339()}],
            "credits": [], "resets": []
        })),
    );
    let csv = data.export_history_csv(Some("claude"), None, 8);
    assert!(csv.contains("'=CMD"), "{csv}");

    let md = model::weekly_markdown_digest(
        &data,
        8,
        Some(&json!({
            "hasActivity": true,
            "sessions7d": 5,
            "tokens7d": 120_000,
            "estimatedApiEquivalent7dUsd": 1.5,
            "topRepos7d": [{"name": "top-secret-client-repo", "totalTokens": 120_000}]
        })),
    );
    assert!(!md.contains("top-secret-client-repo"));

    // Gemini 3P bucket must not shadow native Gemini window in highest_pressure_label.
    let gem = vec![json!({
        "id": "gemini",
        "provider": "gemini",
        "fetchedAt": now.to_rfc3339(),
        "windows": [
            {"id": "g", "title": "Gemini · Weekly", "used": 14.0, "resetsAt": (now + Duration::days(3)).to_rfc3339()},
            {"id": "p", "title": "Claude / GPT · Weekly", "used": 96.0, "resetsAt": (now + Duration::days(3)).to_rfc3339()}
        ]
    })];
    let label = model::highest_pressure_label(&gem, &json!({"showUsed": true}), now).unwrap();
    assert!(label.contains("14%"), "{label}");

    // ICS UID sanitization strips CR/LF and non-ASCII/special chars.
    let ics = model::export_calendar_ics(
        &[json!({
            "id": "bad\r\nINJECT:val/id",
            "title": "Test\r\nSUMMARY:Injected",
            "detail": "ok",
            "date": (now + Duration::hours(4)).to_rfc3339(),
            "kind": "weeklyReset"
        })],
        now,
    );
    assert!(ics.contains("UID:badINJECTvalid@pulsarbar.local"), "{ics}");
    assert!(!ics.contains("\r\nINJECT:"));

    // Fast snapshot writes compact rows for CLI/Raycast.
    let fast = model::build_fast_snapshot(&data, None, now);
    assert_eq!(fast["version"], 1);
    assert_eq!(fast["rows"].as_array().unwrap().len(), 1);

    let _ = fs::remove_dir_all(&dir);
}
