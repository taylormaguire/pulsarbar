use super::*;
use crate::data::{Provider, decode};
use chrono::Duration as Days;
use ratatui::{Terminal, backend::TestBackend};
use serde_json::{Value, json};

fn at() -> data::Time {
    "2026-12-10T12:00:00Z".parse().unwrap()
}
fn archive(samples: Value) -> Vec<u8> {
    serde_json::to_vec(&json!({"version":1,"samples":samples})).unwrap()
}

#[test]
fn both_formats_without_credentials_or_terminal_controls() {
    let t = at().timestamp() - 978307200;
    let bytes = archive(json!([
        {"provider":"claude","id":"old-sample","snapshot":{"fetchedAt":t-60,"windows":[{"title":"Weekly","usedPercent":81}]}},
        {"provider":"claude","id":"new-sample","accountID":"00000000-0000-4000-8000-000000000001","snapshot":{
            "fetchedAt":t,"plan":"Ultra","windows":[{"title":"Weekly","usedPercent":14,"resetDescription":"Resets Saturday 3:00 AM"}],
            "resets":{"none":{}},"credits":[{"title":"Usage credits","balance":"CA$0","enabled":false}]}},
        {"provider":"codex","id":"codex","email":"leak@example.invalid","token":"never-print","fetchedAt":at(),"windows":[
            {"title":"A\u{1b}]52;\u{7}\nB\u{202e}","used":35,"windowMs":604800000,"resetsAt":at()+Days::days(3)}],
            "resetCount":1,"resets":[{"title":"Full reset","expiresAt":at()+Days::days(1),"id":"never-print"}]}
    ]));
    let b = decode(&bytes, at(), None).unwrap();
    assert_eq!(b.accounts.len(), 2);
    let c = &b.accounts[0];
    assert_eq!(c.reading.limits[0].used, 14.);
    assert_eq!(c.reading.fetched_at, at());
    assert!(c.reading.limits[0].reset.unwrap() > at());
    assert_eq!(c.reading.reset_count, Some(0));
    assert_eq!(c.weeks[&data::monday(at())].peaks["Weekly"], 81.);
    assert_eq!(b.accounts[1].reading.resets.len(), 1);
    let encoded = serde_json::to_string(&b).unwrap();
    for forbidden in [
        "never-print",
        "old-sample",
        "00000000-",
        "@example",
        "\\u001b",
        "\\u0007",
        "\u{202e}",
    ] {
        assert!(!encoded.contains(forbidden));
    }
    assert!(
        !b.accounts[1].reading.limits[0]
            .name
            .contains(char::is_control)
    );
}

#[test]
fn separates_accounts_filters_providers_and_preserves_missing_weeks() {
    let bytes = archive(json!([
        {"provider":"gemini","id":"gemini","fetchedAt":at(),"windows":[{"title":"Gemini · Weekly","used":0},{"title":"Claude / GPT · Weekly","used":66}]},
        {"provider":"gemini","id":"second","fetchedAt":at()-Days::weeks(2),"windows":[{"title":"Gemini · Weekly","used":89}]},
        {"provider":"gemini","id":"gemini","fetchedAt":at()-Days::days(12),"windows":[{"title":"Gemini · Weekly","used":95}]},
        {"provider":"amp","id":"amp","fetchedAt":at(),"credits":[{"title":"Workspace","value":"$19"}]}
    ]));
    let b = decode(&bytes, at(), Some(Provider::Gemini)).unwrap();
    assert_eq!(b.accounts.len(), 2);
    assert_eq!(b.accounts[0].reading.limits.len(), 2);
    assert_eq!(b.accounts[0].reading.limits[0].used, 0.);
    assert_eq!(b.accounts[1].reading.account, 2);
    assert!(b.accounts[1].reading.stale(at()));
    assert_eq!(b.accounts[1].weeks.len(), 1);
    assert!(!b.accounts[1].weeks.contains_key(&data::monday(at())));
}
#[test]
fn bad_input_never_becomes_a_valid_zero() {
    assert!(decode(b"{}", at(), None).is_err());
    assert!(decode(br#"{"version":99,"samples":[]}"#, at(), None).is_err());
    let bytes = archive(json!([
        {"provider":"claude","fetchedAt":at(),"windows":[{"title":"Weekly","used":101}]},
        {"provider":"codex","fetchedAt":at()+Days::days(8),"windows":[{"title":"Weekly","used":8}]}
    ]));
    let b = decode(&bytes, at(), None).unwrap();
    assert!(b.accounts.is_empty());
    assert_eq!(b.notices.len(), 1);
}
#[cfg(unix)]
#[test]
fn symlinked_history_rejected() {
    let path = std::env::temp_dir().join(format!("pb-history-link-{}", std::process::id()));
    std::os::unix::fs::symlink(std::env::current_exe().unwrap(), &path).unwrap();
    let result = data::read(&path, None);
    std::fs::remove_file(path).unwrap();
    assert!(result.unwrap_err().contains("regular"));
}
#[test]
fn pace_and_inversion() {
    let mut w = data::Limit {
        name: "Test".into(),
        used: 80.,
        reset: Some(at() + Days::hours(84)),
        window_seconds: Some(604800),
        reset_label: None,
    };
    assert_eq!(w.expected(at()), Some(50.));
    assert!(w.pace(at()).unwrap().contains("30 pts ahead"));
    assert_eq!(w.percent(true), 20.);
    w.used = 5.;
    assert!(w.pace(at()).unwrap().contains("45 pts behind"));
    assert!(w.pace(at() + Days::days(5)).is_none());
    w.reset = None;
    assert!(w.expected(at()).is_none());
}
#[test]
fn standalone_data_does_not_replace_secondary_accounts() {
    let mut b = source::demo(Some(Provider::Amp)).unwrap();
    let mut extra = b.accounts[0].clone();
    extra.reading.account = 2;
    b.accounts.push(extra);
    let raw = json!({"credits":[{"title":"Personal","value":"$12"}],"plan":null,"email":"hidden@example.invalid"});
    b.set_live(data::live(Provider::Amp, raw).unwrap());
    assert_eq!(b.accounts.len(), 2);
    assert!(b.accounts[0].reading.live);
    assert_eq!(b.accounts[0].weeks.len(), 25);
    assert!(!b.accounts[1].reading.live);
    assert!(
        !serde_json::to_string(&b)
            .unwrap()
            .contains("hidden@example.invalid")
    );
}
fn render(width: u16, height: u16, v: &mut View) -> String {
    let mut terminal = Terminal::new(TestBackend::new(width, height)).unwrap();
    let data = source::demo(None).unwrap();
    terminal
        .draw(|frame| ui::draw(frame, &data, v, Utc::now()))
        .unwrap();
    let buffer = terminal.backend().buffer();
    buffer
        .content
        .chunks(width as usize)
        .map(|row| {
            row.iter()
                .map(|c| c.symbol())
                .collect::<String>()
                .trim_end()
                .to_string()
        })
        .collect::<Vec<_>>()
        .join("\n")
}
#[test]
fn keyboard_pages_draw_on_small_and_wide_terminals() {
    let mut v = View {
        demo: true,
        ..Default::default()
    };
    let first = render(116, 54, &mut v);
    assert!(first.contains("Fable") && first.contains("67%") && first.contains("Personal credits"));
    assert!(first.contains("━━━") && first.contains("───") && !first.contains('█'));
    // Standard 104x28 viewport shows top providers with generous spacing and scrolls to AMP.
    let mid = render(104, 28, &mut v);
    assert!(mid.contains("Fable") && mid.contains("67%"));
    for _ in 0..3 {
        handle(KeyEvent::new(KeyCode::Down, KeyModifiers::NONE), &mut v, 5, 6);
    }
    assert!(render(104, 28, &mut v).contains("Personal credits"));
    handle(KeyEvent::new(KeyCode::Home, KeyModifiers::NONE), &mut v, 5, 6);
    for &(key, expected) in &[
        (KeyCode::Char('u'), "33%"),
        (KeyCode::Tab, "WEEKLY PEAKS"),
        (KeyCode::Tab, "pts ahead"),
        (KeyCode::Char('?'), "KEYBOARD SHORTCUTS"),
    ] {
        handle(KeyEvent::new(key, KeyModifiers::NONE), &mut v, 5, 6);
        assert!(render(96, 26, &mut v).contains(expected));
    }
    for width in [1, 20, 44, 64, 80, 135] {
        for height in [1, 10, 24, 35] {
            for page in [Page::Usage, Page::History, Page::Insights, Page::Help] {
                v.page = page;
                v.scroll = usize::MAX;
                let _ = render(width, height, &mut v);
            }
        }
    }
    assert!(matches!(
        handle(
            KeyEvent::new(KeyCode::Char('q'), KeyModifiers::NONE),
            &mut v,
            5,
            3
        ),
        Action::Quit
    ));
}

#[test]
fn cosmic_pulsar_animation_and_vertical_spacing() {
    let mut v = View {
        demo: true,
        anim_ms: 0,
        ..Default::default()
    };
    let f0 = render(112, 34, &mut v);
    v.anim_ms = 900;
    let f1 = render(112, 34, &mut v);
    // Animated Braille Pulsar emblem updates smoothly over time.
    assert_ne!(f0, f1);
    assert!(f0.chars().any(|c| ('\u{2801}'..='\u{28ff}').contains(&c)));
    assert!(f1.chars().any(|c| ('\u{2801}'..='\u{28ff}').contains(&c)));
    // Vertical breathing room between consecutive limits inside Claude's card.
    let lines: Vec<&str> = f0.lines().collect();
    let all_idx = lines.iter().position(|l| l.contains("All models")).unwrap();
    let fable_idx = lines.iter().position(|l| l.contains("Fable")).unwrap();
    assert!(
        fable_idx >= all_idx + 2,
        "expected blank vertical spacer between limit rows"
    );
    // Pause toggle flips cleanly.
    assert!(!v.paused);
    handle(
        KeyEvent::new(KeyCode::Char('a'), KeyModifiers::NONE),
        &mut v,
        5,
        6,
    );
    assert!(v.paused);
    assert!(render(112, 34, &mut v).contains("PAUSED"));
}
#[test]
fn demo_never_invokes_live_and_plain_output_has_no_escapes() {
    assert!(Options::try_parse_from(["pulsarbar", "--live", "--demo"]).is_err());
    assert!(Options::try_parse_from(["pulsarbar", "--file", "x", "--live"]).is_err());
    let board = source::demo(None).unwrap();
    let output = ui::report(
        &board,
        &View {
            demo: true,
            ..Default::default()
        },
        Utc::now(),
    );
    assert!(output.contains("DEMO DATA") && !output.contains('\x1b'));
    assert!(output.contains("Manual resets  2") && output.contains("Full reset 2"));
}

#[test]
fn malformed_entries_do_not_mask_legacy_readings() {
    let bytes = archive(json!([
        null,
        {"id":"unknown", "windows":[]},
        {"id":"claude","fetchedAt":at(),"windows":[{"id":"weekly","used":30}]},
        {"provider":"claude","fetchedAt":at(),"windows":[{"title":"Weekly","used":"unknown"}]}
    ]));
    let data = decode(&bytes, at(), None).unwrap();
    assert_eq!(data.accounts.len(), 1);
    assert_eq!(data.accounts[0].reading.limits[0].name, "Weekly");
    assert_eq!(data.accounts[0].reading.limits[0].used, 30.);
    assert_eq!(data.notices, ["Skipped 3 invalid readings."]);
    assert!(data::live(Provider::Amp, json!({})).is_err());
}

#[test]
fn monochrome_compact_tabs_and_fast_scroll() {
    let mut v = View {
        mono: true,
        ..Default::default()
    };
    assert!(render(44, 13, &mut v).contains("[Usage]"));
    handle(
        KeyEvent::new(KeyCode::End, KeyModifiers::NONE),
        &mut v,
        5,
        8,
    );
    v.follow = true;
    assert!(render(44, 13, &mut v).contains("Grok"));
    v.page = Page::Insights;
    assert!(render(44, 13, &mut v).contains("[Insights]"));
    v.demo = true;
    v.scroll = 0;
    let compact = render(44, 14, &mut v);
    assert!(compact.contains("DEMO"));
    let readable = compact.split_whitespace().collect::<Vec<_>>().join(" ");
    assert!(readable.contains("runs out ~"), "{readable}");
}

#[test]
fn history_range_toggle_renders_26_week_heatmap_and_fingerprint_tracks_changes() {
    let mut v = View {
        demo: true,
        page: Page::History,
        history_weeks: 8,
        ..Default::default()
    };
    let s8 = render(110, 34, &mut v);
    assert!(s8.contains("8-WEEK PEAK INTENSITY"));
    assert!(s8.contains("8W"));

    handle(KeyEvent::new(KeyCode::Char('w'), KeyModifiers::NONE), &mut v, 5, 6);
    assert_eq!(v.history_weeks, 12);
    let s12 = render(110, 34, &mut v);
    assert!(s12.contains("12-WEEK PEAK INTENSITY"));

    handle(KeyEvent::new(KeyCode::Char('w'), KeyModifiers::NONE), &mut v, 5, 6);
    assert_eq!(v.history_weeks, 26);
    let s26 = render(110, 34, &mut v);
    assert!(s26.contains("26-WEEK PEAK INTENSITY"));
    let report = ui::report(&source::demo(None).unwrap(), &v, Utc::now());
    assert!(report.contains("Orb hrs") && report.contains("26W total"));

    handle(KeyEvent::new(KeyCode::Char('w'), KeyModifiers::NONE), &mut v, 5, 6);
    assert_eq!(v.history_weeks, 8);

    let dir = std::env::temp_dir().join(format!("pulsarbar-fp-{}", std::process::id()));
    let _ = std::fs::create_dir_all(&dir);
    let path = dir.join("history.json");
    std::fs::write(&path, b"{}").unwrap();
    let fp1 = data::file_fingerprint(&path);
    assert!(fp1.is_some());
    std::fs::write(&path, b"{\"version\":1}").unwrap();
    let fp2 = data::file_fingerprint(&path);
    assert_ne!(fp1, fp2);
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn status_bar_formats_emit_valid_waybar_json_and_clean_sketchybar_output() {
    let board = source::demo(None).unwrap();
    let v = View {
        demo: true,
        ..Default::default()
    };
    let wb = ui::waybar_json(&board, &v, Utc::now());
    let parsed: serde_json::Value = serde_json::from_str(&wb).unwrap();
    assert!(parsed["text"].as_str().unwrap().contains('%'));
    assert!(parsed["tooltip"].as_str().unwrap().contains("PULSARBAR"));
    assert!(parsed["class"].as_array().unwrap()[0].is_string());
    assert!(parsed["percentage"].as_u64().unwrap() <= 100);

    let sb = ui::sketchybar_output(&board, &v, Utc::now());
    assert!(sb.starts_with("icon="));
    assert!(sb.contains("label=\"") && sb.contains("status="));
    assert!(!sb.trim_end().contains('\n'));
    assert!(!sb.contains('\x1b'));
}

#[test]
fn reset_labels_parse_singular_and_grok_prefixes_and_narrow_banner_does_not_overlap() {
    let bytes = archive(json!([
        {"provider":"grok","id":"grok","fetchedAt":at(),"windows":[{"title":"Grok · Weekly","used":30,"resetDescription":"Next reset: in 4h 30m"}]},
        {"provider":"claude","id":"claude","fetchedAt":at(),"windows":[{"title":"Weekly","used":20,"resetDescription":"Reset Fri 2:00 PM"}]}
    ]));
    let b = decode(&bytes, at(), None).unwrap();
    assert!(b.accounts.iter().all(|a| a.reading.limits[0].reset.is_some()));

    let mut v = View {
        demo: true,
        paused: true,
        ..Default::default()
    };
    let narrow = render(60, 22, &mut v);
    assert!(narrow.contains("PULSARBAR"));
}

#[test]
fn prompt_formats_and_check_exit_codes_work() {
    let board = source::demo(None).unwrap();
    let v = View {
        demo: true,
        ..Default::default()
    };
    let now = Utc::now();

    let tmux = ui::tmux_output(&board, &v, now);
    assert!(tmux.starts_with("#[fg=") && tmux.contains("#[default]"));
    assert!(tmux.contains('%'));

    let starship = ui::starship_output(&board, &v, now);
    assert!(starship.contains('%'));
    assert!(!starship.contains("#[fg="));

    // Demo peak is 82% (Grok · Weekly)
    let (ok_code, ok_msg) = ui::check_status(&board, &v, now, 90, 95);
    assert_eq!(ok_code, 0);
    assert!(ok_msg.starts_with("OK:"));

    let (warn_code, warn_msg) = ui::check_status(&board, &v, now, 80, 95);
    assert_eq!(warn_code, 1);
    assert!(warn_msg.starts_with("WARNING:"));

    let (crit_code, crit_msg) = ui::check_status(&board, &v, now, 70, 80);
    assert_eq!(crit_code, 2);
    assert!(crit_msg.starts_with("CRITICAL:"));

    let (empty_code, empty_msg) = ui::check_status(&Dashboard::default(), &v, now, 80, 95);
    assert_eq!(empty_code, 3);
    assert!(empty_msg.starts_with("UNKNOWN:"));
}

#[test]
fn mcp_server_handles_initialize_tools_list_and_readonly_calls() {
    let opts = source::Options {
        once: false,
        json: false,
        format: None,
        check: false,
        warn_at: 80,
        crit_at: 95,
        mcp: true,
        best: false,
        digest: false,
        resets: false,
        ics: false,
        agents: None,
        status: false,
        copilot: false,
        watch: false,
        interval: 60,
        on_warn: None,
        on_crit: None,
        on_reset: None,
        webhook: None,
        days: 7,
        live: false,
        file: None,
        demo: true,
        provider: None,
        left: false,
        absolute: false,
        history: false,
        weeks: 12,
    };

    let init = crate::mcp::handle_message(r#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#, &opts).unwrap();
    assert_eq!(init["result"]["serverInfo"]["name"], "pulsarbar");

    // Notification produces no reply.
    assert!(crate::mcp::handle_message(r#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#, &opts).is_none());

    let list = crate::mcp::handle_message(r#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#, &opts).unwrap();
    let tools = list["result"]["tools"].as_array().unwrap();
    assert_eq!(tools.len(), 8);

    let best = crate::mcp::handle_message(
        r#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"pulsarbar_best_provider","arguments":{"exclude":["grok"]}}}"#,
        &opts,
    )
    .unwrap();
    let text = best["result"]["content"][0]["text"].as_str().unwrap();
    let parsed: serde_json::Value = serde_json::from_str(text).unwrap();
    // Codex (26% used => 74% headroom) beats Claude (67% used) and Gemini (54% used).
    assert_eq!(parsed["recommended"]["provider"], "codex");

    let hist = crate::mcp::handle_message(
        r#"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"pulsarbar_history_overview","arguments":{"weeks":8}}}"#,
        &opts,
    )
    .unwrap();
    assert_eq!(hist["result"]["isError"], false);

    let upcoming = crate::mcp::handle_message(
        r#"{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"pulsarbar_upcoming_resets","arguments":{"limit":5}}}"#,
        &opts,
    )
    .unwrap();
    assert_eq!(upcoming["result"]["isError"], false);

    let daily = crate::mcp::handle_message(
        r#"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"pulsarbar_agents_daily","arguments":{"days":14}}}"#,
        &opts,
    )
    .unwrap();
    assert_eq!(daily["result"]["isError"], false);
    let daily_json: serde_json::Value =
        serde_json::from_str(daily["result"]["content"][0]["text"].as_str().unwrap()).unwrap();
    assert_eq!(daily_json["days"], 14);
    assert!(daily_json.get("projects").is_none());

    let copilot = crate::mcp::handle_message(
        r#"{"jsonrpc":"2.0","id":8,"method":"tools/call","params":{"name":"pulsarbar_copilot_quota","arguments":{}}}"#,
        &opts,
    )
    .unwrap();
    assert_eq!(copilot["result"]["isError"], false);
    let copilot_json: serde_json::Value =
        serde_json::from_str(copilot["result"]["content"][0]["text"].as_str().unwrap()).unwrap();
    assert_eq!(copilot_json["provider"], "copilot");
    assert_eq!(copilot_json["plan"], "pro");

    let unknown = crate::mcp::handle_message(r#"{"jsonrpc":"2.0","id":5,"method":"tools/delete"}"#, &opts).unwrap();
    assert_eq!(unknown["error"]["code"], -32601);
}

#[test]
fn mcp_bounded_line_reader_rejects_oversized_without_unbounded_allocation() {
    let mut payload = vec![b'a'; 128];
    payload.push(b'\n');
    payload.extend_from_slice(b"{\"ok\":true}\n");
    let mut reader = std::io::BufReader::with_capacity(16, &payload[..]);
    let mut buf = Vec::new();
    let first = crate::mcp::read_bounded_line(&mut reader, &mut buf, 64).unwrap();
    assert_eq!(first, Some(true));
    assert!(buf.is_empty());

    let second = crate::mcp::read_bounded_line(&mut reader, &mut buf, 64).unwrap();
    assert_eq!(second, Some(false));
    assert_eq!(String::from_utf8(buf.clone()).unwrap(), "{\"ok\":true}\n");

    let eof = crate::mcp::read_bounded_line(&mut reader, &mut buf, 64).unwrap();
    assert_eq!(eof, None);
}

#[test]
fn best_provider_and_weekly_digest_work() {
    let board = source::demo(None).unwrap();
    let (code, plain) = ui::best_provider_output(&board, false);
    assert_eq!(code, 0);
    assert_eq!(plain.trim(), "codex");

    let (jcode, js) = ui::best_provider_output(&board, true);
    assert_eq!(jcode, 0);
    let parsed: serde_json::Value = serde_json::from_str(&js).unwrap();
    assert_eq!(parsed["recommended"]["provider"], "codex");

    let md = ui::weekly_digest_markdown(&board, 12, Utc::now());
    assert!(md.contains("# PULSARBAR Weekly Digest"));
    assert!(md.contains("Provider Pressure (12W)"));
}

#[test]
fn claude_statusline_resets_ics_agents_and_sanitization_work() {
    let board = source::demo(None).unwrap();
    let v = View {
        demo: true,
        ..Default::default()
    };
    let now = Utc::now();

    // Check status must not double-prefix "Grok · Grok · Weekly".
    let (warn_code, warn_msg) = ui::check_status(&board, &v, now, 80, 95);
    assert_eq!(warn_code, 1);
    assert!(!warn_msg.contains("Grok · Grok"), "{warn_msg}");

    // Claude Code statusLine merges piped JSON and strips ANSI/control chars.
    let piped = r#"{"model":{"display_name":"Opus\u001b[31m 4.6"},"context_window":{"used_percentage":42.4},"cost":{"total_cost_usd":1.25}}"#;
    let sl = ui::claude_statusline_output(&board, Some(piped), &v, now);
    assert!(sl.contains("Opus 4.6") && sl.contains("ctx 42%") && sl.contains("$1.25"));
    assert!(sl.contains("7d 42%"));
    assert!(!sl.contains('\x1b'));

    // Upcoming resets report & sanitized RFC 5545 .ics export.
    let resets_txt = ui::upcoming_resets_report(&board, now, false, false);
    assert!(resets_txt.contains("PULSARBAR · Upcoming Resets"));
    let resets_json = ui::upcoming_resets_report(&board, now, false, true);
    let parsed_resets: serde_json::Value = serde_json::from_str(&resets_json).unwrap();
    assert!(parsed_resets["count"].as_u64().unwrap() >= 3);

    let ics = ui::upcoming_resets_ics(&board, now);
    assert!(ics.starts_with("BEGIN:VCALENDAR\r\n"));
    assert!(ics.contains("UID:win-"));
    assert!(ics.contains("BEGIN:VALARM\r\n"));
    assert!(ics.ends_with("END:VCALENDAR\r\n"));

    // SketchyBar output strips shell metacharacters ($ and backticks).
    let injected = archive(json!([
        {"provider":"claude","id":"claude","fetchedAt":now,"windows":[{"title":"$(rm -rf /) `id` Weekly","used":88}]}
    ]));
    let inj_board = decode(&injected, now, None).unwrap();
    let sb = ui::sketchybar_output(&inj_board, &v, now);
    assert!(!sb.contains('$') && !sb.contains('`'), "{sb}");

    // Gemini 3P partner buckets do not shadow native Gemini windows in best/status-bar.
    let gem_bytes = archive(json!([
        {"provider":"gemini","id":"gemini","fetchedAt":now,"windows":[
            {"title":"Gemini · Weekly","used":12},
            {"title":"Claude / GPT · Weekly","used":97}
        ]}
    ]));
    let gem_board = decode(&gem_bytes, now, None).unwrap();
    let (_, gem_best_json) = ui::best_provider_output(&gem_board, true);
    let gem_best: serde_json::Value = serde_json::from_str(&gem_best_json).unwrap();
    assert_eq!(gem_best["recommended"]["peakUsedPercent"], 12.0);
    let (gem_code, _) = ui::check_status(&gem_board, &v, now, 80, 95);
    assert_eq!(gem_code, 0);

    // Agents report renders Daily, Projects, Models, and JSON.
    let analytics = pulsarbar_providers::codex_local::LocalAgentAnalytics::combine(None, None, 7, now);
    assert!(ui::agents_report(&analytics, source::AgentsView::Daily, false).contains("Local Coding Agents"));
    assert!(ui::agents_report(&analytics, source::AgentsView::Projects, false).contains("No per-project"));
    assert!(ui::agents_report(&analytics, source::AgentsView::Models, false).contains("No model usage"));
    let aj: serde_json::Value =
        serde_json::from_str(&ui::agents_report(&analytics, source::AgentsView::Daily, true)).unwrap();
    assert_eq!(aj["totalSessions"], 0);
}

#[test]
fn prometheus_export_agents_resets_tui_pages_and_demo_status_work() {
    let board = source::demo(None).unwrap();
    let now = Utc::now();

    // 1. Prometheus text exposition format (escaped labels, zero emails/account IDs).
    let prom = ui::prometheus_output(&board, now);
    assert!(prom.contains("# TYPE pulsarbar_limit_used_percent gauge"));
    assert!(prom.contains("pulsarbar_limit_used_percent{provider=\"claude\",account=\"1\",window=\"All models · Weekly\"} 42.00"));
    assert!(prom.contains("pulsarbar_best_headroom_percent{provider=\"codex\"} 74.00"));
    assert!(prom.contains("pulsarbar_scrape_timestamp_seconds "));

    // Escapes quotes, backslashes, and newlines in Prometheus label values.
    let nasty = archive(json!([
        {"provider":"claude","id":"secret@example.com","fetchedAt":now,"windows":[{"title":"Bad \"Quote\" \\ \n Window","used":55}]}
    ]));
    let nasty_board = decode(&nasty, now, None).unwrap();
    let nasty_prom = ui::prometheus_output(&nasty_board, now);
    assert!(!nasty_prom.contains("secret@example.com"));
    assert!(nasty_prom.contains(r#"window="Bad \"Quote\" \\  Window""#));

    // 2. Interactive TUI Agents and Resets pages render cleanly in wide & compact buffers.
    for page in [Page::Agents, Page::Resets] {
        let mut v = View {
            demo: true,
            page,
            ..Default::default()
        };
        let wide = render(100, 28, &mut v);
        assert!(!wide.trim().is_empty());
        let compact = render(48, 14, &mut v);
        assert!(!compact.trim().is_empty());
    }

    // 3. Statuspage JSON parser & demo status report (offline, zero network).
    let degraded = crate::status::parse_statuspage_json(
        "claude",
        "Claude (Anthropic)",
        "https://status.claude.com",
        r#"{"status":{"indicator":"minor","description":"Elevated API errors"}}"#,
    );
    assert_eq!(degraded.state, "degraded");
    assert_eq!(degraded.summary, "Elevated API errors");

    let rt = tokio::runtime::Builder::new_current_thread().build().unwrap();
    let demo_items = rt.block_on(crate::status::check_all(true));
    assert_eq!(demo_items.len(), 5);
    let txt = crate::status::format_status_report(&demo_items, false, now);
    assert!(txt.contains("Live Provider Status") && txt.contains("All Systems Operational"));
    let js = crate::status::format_status_report(&demo_items, true, now);
    let parsed: serde_json::Value = serde_json::from_str(&js).unwrap();
    assert_eq!(parsed["providers"].as_array().unwrap().len(), 5);
}

#[test]
fn watch_evaluator_deduplicates_thresholds_detects_resets_and_validates_hooks() {
    let now = at();
    let mut eval = crate::watch::WatchEvaluator::default();

    // 1. Cross warn threshold (82% >= 80%) emits one Warn event.
    let warn_bytes = archive(json!([
        {"provider":"claude","id":"claude","fetchedAt":now,"windows":[
            {"title":"Weekly","used":82,"resetsAt":now + Days::days(2)}
        ]}
    ]));
    let warn_board = decode(&warn_bytes, now, None).unwrap();
    let ev1 = eval.evaluate(&warn_board, 80, 95, now);
    assert_eq!(ev1.len(), 1);
    assert_eq!(ev1[0].kind, crate::watch::WatchKind::Warn);

    // 2. Repeated poll in same cycle deduplicates (zero duplicate spam).
    let ev2 = eval.evaluate(&warn_board, 80, 95, now);
    assert!(ev2.is_empty());

    // 3. Climbing to 96% emits Crit.
    let crit_bytes = archive(json!([
        {"provider":"claude","id":"claude","fetchedAt":now,"windows":[
            {"title":"Weekly","used":96,"resetsAt":now + Days::days(2)}
        ]}
    ]));
    let crit_board = decode(&crit_bytes, now, None).unwrap();
    let ev3 = eval.evaluate(&crit_board, 80, 95, now);
    assert_eq!(ev3.len(), 1);
    assert_eq!(ev3[0].kind, crate::watch::WatchKind::Crit);

    // 4. Quota resets back to 4% in next reset cycle -> emits Reset.
    let reset_bytes = archive(json!([
        {"provider":"claude","id":"claude","fetchedAt":now,"windows":[
            {"title":"Weekly","used":4,"resetsAt":now + Days::days(9)}
        ]}
    ]));
    let reset_board = decode(&reset_bytes, now, None).unwrap();
    let ev4 = eval.evaluate(&reset_board, 80, 95, now);
    assert_eq!(ev4.len(), 1);
    assert_eq!(ev4[0].kind, crate::watch::WatchKind::Reset);

    // 5. Webhook URL validation enforces HTTPS, no credentials, no whitespace/control chars.
    assert!(crate::watch::validate_webhook_url("https://ntfy.sh/pulsarbar-alerts").is_ok());
    assert!(crate::watch::validate_webhook_url("http://ntfy.sh/insecure").is_err());
    assert!(crate::watch::validate_webhook_url("https://user:pass@ntfy.sh/topic").is_err());
    assert!(crate::watch::validate_webhook_url("https://ntfy.sh/bad\nline").is_err());

    // 6. Hook executable validation rejects relative paths, symlinks, and group-writable files.
    assert!(crate::watch::validate_hook_executable(std::path::Path::new("relative/hook.sh")).is_err());
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let dir = std::env::temp_dir().join(format!("pb-watch-hook-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();

        let good = dir.join("ok-hook.sh");
        std::fs::write(&good, "#!/bin/sh\nexit 0\n").unwrap();
        std::fs::set_permissions(&good, std::fs::Permissions::from_mode(0o700)).unwrap();
        assert!(crate::watch::validate_hook_executable(&good).is_ok());

        let writable = dir.join("bad-perms.sh");
        std::fs::write(&writable, "#!/bin/sh\nexit 0\n").unwrap();
        std::fs::set_permissions(&writable, std::fs::Permissions::from_mode(0o775)).unwrap();
        assert!(crate::watch::validate_hook_executable(&writable).is_err());

        let link = dir.join("link-hook.sh");
        std::os::unix::fs::symlink(&good, &link).unwrap();
        assert!(crate::watch::validate_hook_executable(&link).is_err());

        let _ = std::fs::remove_dir_all(&dir);
    }
}
