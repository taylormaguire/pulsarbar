import Foundation
import SQLite3
import Testing
@testable import UsageCore

@Test func claudeCodeScannerDeduplicatesStreamingChunksAndRejectsSymlinks() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let projectDir = root.appendingPathComponent("demo-project", isDirectory: true)
    try fm.createDirectory(at: projectDir, withIntermediateDirectories: true)

    let now = Date()
    let iso = ISO8601DateFormatter()
    iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let recent = iso.string(from: now.addingTimeInterval(-3_600))
    let threeDaysAgo = iso.string(from: now.addingTimeInterval(-3 * 86_400))

    // Streaming duplicate for msg_1 (output_tokens grows 2 -> 420) plus a separate 3-day-old sonnet turn.
    let lines = [
        #"{"sessionId":"sess-a","timestamp":"\#(recent)","message":{"id":"msg_1","model":"claude-opus-4-8","usage":{"input_tokens":1000,"output_tokens":2,"cache_read_input_tokens":4000,"cache_creation_input_tokens":500}}}"#,
        #"{"sessionId":"sess-a","timestamp":"\#(recent)","message":{"id":"msg_1","model":"claude-opus-4-8","usage":{"input_tokens":1000,"output_tokens":420,"cache_read_input_tokens":4000,"cache_creation_input_tokens":500}}}"#,
        #"{"sessionId":"sess-b","timestamp":"\#(threeDaysAgo)","message":{"id":"msg_2","model":"claude-sonnet-4-5","usage":{"input_tokens":2000,"output_tokens":800,"cache_read_input_tokens":8000,"cache_creation_input_tokens":0}}}"#,
    ].joined(separator: "\n") + "\n"

    let jsonl = projectDir.appendingPathComponent("sess-a.jsonl")
    try Data(lines.utf8).write(to: jsonl)

    // Symlink pointing to the same file must be ignored so totals aren't doubled.
    let symlink = projectDir.appendingPathComponent("evil-link.jsonl")
    try fm.createSymbolicLink(at: symlink, withDestinationURL: jsonl)

    let scanner = ClaudeCodeTelemetryScanner()
    let summary = try #require(scanner.scan(projectsDirectory: root, at: now))
    #expect(summary.scannedFiles == 1)
    #expect(summary.last24h.sessions == 1)
    #expect(summary.last24h.messages == 1)
    #expect(summary.last24h.outputTokens == 420)
    #expect(summary.last24h.inputTokens == 1_000)
    #expect(summary.last7d.sessions == 2)
    #expect(summary.last7d.messages == 2)
    #expect(summary.last7d.outputTokens == 1_220)
    #expect(summary.last7d.models.count == 2)
    #expect((summary.last7d.cacheHitPercent ?? 0) > 70)
    #expect(summary.last7d.estimatedAPIEquivalentUSD > 0)
}

@Test func openRouterCreditsDecodesAndValidatesPayload() throws {
    let json = Data(#"{"data":{"label":"dev\nkey","limit":25.0,"limit_remaining":10.0,"usage":15.0,"usage_daily":1.25,"usage_weekly":6.5,"usage_monthly":15.0,"is_free_tier":false}}"#.utf8)
    let snap = try OpenRouterCredits.decode(json)
    #expect(snap.label == "devkey")
    #expect(snap.limitUSD == 25.0)
    #expect(snap.remainingUSD == 10.0)
    #expect(snap.usedPercent == 60.0)
    #expect(snap.usageWeeklyUSD == 6.5)

    let bad = Data(#"{"data":{"limit":-5,"usage":1}}"#.utf8)
    #expect(throws: UsageError.self) { try OpenRouterCredits.decode(bad) }
}

@Test func historyImportMergeDeduplicatesAndRejectsSymlinks() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    try fm.createDirectory(at: root, withIntermediateDirectories: true)

    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var local = UsageHistoryArchive()
    let snap1 = UsageSnapshot(windows: [UsageWindow(id: "weekly", title: "Weekly", usedPercent: 40)], fetchedAt: now.addingTimeInterval(-3_600))
    local.record(provider: .claude, snapshot: snap1)

    var remote = UsageHistoryArchive()
    remote.record(provider: .claude, snapshot: snap1) // duplicate
    let snap2 = UsageSnapshot(windows: [UsageWindow(id: "weekly", title: "Weekly", usedPercent: 65)], fetchedAt: now.addingTimeInterval(-1_800))
    remote.record(provider: .claude, snapshot: snap2)

    // Export sanitized JSON (ISO-8601 portable format) and decode via loadForImport.
    let exported = try remote.exportSanitizedJSON(at: now, count: 8)
    let importFile = root.appendingPathComponent("export.json")
    try exported.write(to: importFile)

    let decoded = try HistoryFile.loadForImport(from: importFile)
    let summary = local.mergeWithStats(from: decoded)
    #expect(summary.addedSamples == 1)
    #expect(summary.skippedSamples == 1)
    #expect(local.samples.count == 2)

    // Symlink import must be rejected.
    let link = root.appendingPathComponent("link.json")
    try fm.createSymbolicLink(at: link, withDestinationURL: importFile)
    #expect(throws: UsageError.self) { try HistoryFile.loadForImport(from: link) }
}

@Test func historyRightSizingSignalsAndBurnRhythmComputeFromRealSamples() {
    let cal = HistoryCalendar.calendar(timeZone: TimeZone(secondsFromGMT: 0)!)
    let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 15))!
    let weeks = HistoryCalendar.weeks(at: now, count: 6, calendar: cal)

    var archive = UsageHistoryArchive()
    var claudeAcct = TrackedAccount.primary(.claude)
    claudeAcct.monthlyCostUSD = 200
    var codexAcct = TrackedAccount.primary(.codex)
    codexAcct.monthlyCostUSD = 20

    // Claude: averaged ~22% across 5 weeks on $200/mo -> overProvisioned.
    // Codex: hit 100% in 4 of 5 weeks -> bottlenecked.
    for (idx, week) in weeks.prefix(5).enumerated() {
        let t1 = week.start.addingTimeInterval(36 * 3600) // Tuesday noon
        let t2 = t1.addingTimeInterval(1_800)
        archive.record(provider: .claude, snapshot: UsageSnapshot(
            windows: [UsageWindow(id: "weekly", title: "Weekly", usedPercent: Double(15 + idx))],
            fetchedAt: t1
        ), accountID: claudeAcct.id)
        archive.record(provider: .claude, snapshot: UsageSnapshot(
            windows: [UsageWindow(id: "weekly", title: "Weekly", usedPercent: Double(22 + idx))],
            fetchedAt: t2
        ), accountID: claudeAcct.id)

        archive.record(provider: .codex, snapshot: UsageSnapshot(
            windows: [UsageWindow(id: "weekly", title: "Weekly", usedPercent: 75)],
            fetchedAt: t1
        ), accountID: codexAcct.id)
        archive.record(provider: .codex, snapshot: UsageSnapshot(
            windows: [UsageWindow(id: "weekly", title: "Weekly", usedPercent: idx < 4 ? 100 : 88)],
            fetchedAt: t2
        ), accountID: codexAcct.id)
    }

    let signals = archive.rightSizingSignals(at: now, count: 8, accounts: [claudeAcct, codexAcct], providerOrder: [.claude, .codex], calendar: cal)
    #expect(signals.count == 2)
    #expect(signals.first(where: { $0.provider == .codex })?.kind == .bottlenecked)
    #expect(signals.first(where: { $0.provider == .claude })?.kind == .overProvisioned)

    let rhythm = archive.burnRhythm(at: now, count: 8, calendar: cal)
    #expect(rhythm != nil)
    #expect(rhythm?.peakDaysLabel.contains("Tue") == true)
    #expect(rhythm?.peakWindowLabel == "12pm–6pm")
}

@Test func menuBarReadoutAndAlertEvaluatorDeduplicateAndDetectResets() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let reset1 = now.addingTimeInterval(24 * 3600)
    let claude = TrackedAccount.primary(.claude)
    let codex = TrackedAccount.primary(.codex)

    let readingHigh = AccountUsageReading(
        account: codex,
        snapshot: UsageSnapshot(
            windows: [UsageWindow(id: "codex.weekly", title: "Weekly", usedPercent: 88, resetsAt: reset1)],
            fetchedAt: now,
            manualResets: [ManualReset(id: "r1", title: "Reset", expiresAt: now.addingTimeInterval(20 * 3600))]
        )
    )
    let readingLow = AccountUsageReading(
        account: claude,
        snapshot: UsageSnapshot(
            windows: [UsageWindow(id: "claude.weekly", title: "Weekly", usedPercent: 35, resetsAt: reset1)],
            fetchedAt: now
        )
    )

    #expect(MenuBarReadout.text(readings: [readingHigh, readingLow], mode: .iconOnly, pinnedProvider: .claude, showUsed: true, at: now) == nil)
    #expect(MenuBarReadout.text(readings: [readingHigh, readingLow], mode: .highestPressure, pinnedProvider: .claude, showUsed: true, at: now) == "CDX 88%")
    #expect(MenuBarReadout.text(readings: [readingHigh, readingLow], mode: .highestPressure, pinnedProvider: .claude, showUsed: false, at: now) == "CDX 12%")
    #expect(MenuBarReadout.text(readings: [readingHigh, readingLow], mode: .pinnedProvider, pinnedProvider: .claude, showUsed: true, at: now) == "35%")

    var evaluator = UsageAlertEvaluator()
    let settings = UsageAlertSettings(enabled: true, warnThresholdPercent: 85, notifyOnReset: true, notifyOnExpiringCredits: true)

    let first = evaluator.evaluate(readings: [readingHigh], settings: settings, at: now)
    #expect(first.contains(where: { $0.category == .threshold }))
    #expect(first.contains(where: { $0.category == .expiringCredit }))

    // Same cycle must not spam again.
    let second = evaluator.evaluate(readings: [readingHigh], settings: settings, at: now.addingTimeInterval(300))
    #expect(second.isEmpty)

    // When bucket drops from 88% to 0% in a new cycle, emit a reset notification!
    let readingReset = AccountUsageReading(
        account: codex,
        snapshot: UsageSnapshot(
            windows: [UsageWindow(id: "codex.weekly", title: "Weekly", usedPercent: 0, resetsAt: reset1.addingTimeInterval(7 * 86_400))],
            fetchedAt: now.addingTimeInterval(600)
        )
    )
    let third = evaluator.evaluate(readings: [readingReset], settings: settings, at: now.addingTimeInterval(600))
    #expect(third.contains(where: { $0.category == .limitReset }))
}

@Test func widgetSnapshotSeparatesGeminiFromPartnerBucketsAndFormatsBillions() throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let geminiAcct = TrackedAccount.primary(.gemini)
    let geminiGroup = GeminiQuotaGroup(
        name: "Gemini Models",
        description: nil,
        windows: [
            UsageWindow(id: "gemini.weekly", title: "Gemini · Weekly", usedPercent: 61, resetsAt: now.addingTimeInterval(3_600)),
            UsageWindow(id: "gemini.5h", title: "Gemini · 5-hour session", usedPercent: 30, resetsAt: now.addingTimeInterval(7_200)),
        ]
    )
    let partnerGroup = GeminiQuotaGroup(
        name: "Claude and GPT models",
        description: nil,
        windows: [
            UsageWindow(id: "partner.weekly", title: "Claude / GPT · Weekly", usedPercent: 50, resetsAt: now.addingTimeInterval(5 * 86_400)),
            UsageWindow(id: "partner.5h", title: "Claude / GPT · 5-hour session", usedPercent: 100, resetsAt: now.addingTimeInterval(4_500)),
        ]
    )
    let snap = GeminiSnapshot(groups: [geminiGroup, partnerGroup], fetchedAt: now)
    let reading = AccountUsageReading(account: geminiAcct, snapshot: snap.usage)

    let widget = WidgetSnapshot.build(
        readings: [reading],
        geminiGroupsByAccount: [geminiAcct.id: snap.groups],
        showUsed: true,
        at: now
    )
    #expect(widget.rows.count == 2)
    #expect(widget.rows[0].title == "Gemini")
    #expect(widget.rows[0].bucketLabel == "Weekly")
    #expect(widget.rows[0].usedPercent == 61)
    #expect(widget.rows[1].title == "AGY · Claude/GPT")
    #expect(widget.rows[1].bucketLabel == "5h")
    #expect(widget.rows[1].usedPercent == 100)

    #expect(WidgetSnapshot.formatTokens(2_241_600_000) == "2.24B")
    #expect(WidgetSnapshot.formatTokens(18_400_000) == "18.4M")

    // Opus 4.5+/5.x uses $5/$25 tier while legacy Opus 4.0 uses $15/$75.
    let newOpusCost = ClaudeCodeTelemetryScanner.estimateCostUSD(model: "claude-opus-5-5", input: 1_000_000, output: 0, cacheRead: 0, cacheCreate: 0)
    let oldOpusCost = ClaudeCodeTelemetryScanner.estimateCostUSD(model: "claude-opus-4-0", input: 1_000_000, output: 0, cacheRead: 0, cacheCreate: 0)
    #expect(newOpusCost == 5.0)
    #expect(oldOpusCost == 15.0)

    // WidgetSnapshotFile round-trip & symlink rejection.
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("widget-snapshot.json")
    WidgetSnapshotFile.save(widget, to: file)
    let loaded = try #require(WidgetSnapshotFile.load(from: file))
    #expect(loaded.rows.count == 2)
    let link = root.appendingPathComponent("link.json")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
    #expect(WidgetSnapshotFile.load(from: link) == nil)
}

@Test func codexLocalScannerReadsHeadAndTailWithRepoAttribution() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let now = Date()
    var utcCal = Calendar(identifier: .gregorian)
    utcCal.timeZone = TimeZone(secondsFromGMT: 0)!
    let comps = utcCal.dateComponents([.year, .month, .day], from: now)
    let relPath = String(format: "%04d/%02d/%02d", comps.year ?? 2026, comps.month ?? 12, comps.day ?? 12)
    let dayDir = root.appendingPathComponent(relPath, isDirectory: true)
    try fm.createDirectory(at: dayDir, withIntermediateDirectories: true)

    let iso = ISO8601DateFormatter()
    iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let ts = iso.string(from: now.addingTimeInterval(-1_800))

    let rollout = [
        #"{"timestamp":"\#(ts)","type":"session_meta","payload":{"id":"codex-sess-1","cwd":"/Users/dev/code/pulsarbar"}}"#,
        #"{"timestamp":"\#(ts)","type":"turn_context","payload":{"model":"gpt-6.3-astra","cwd":"/Users/dev/code/pulsarbar"}}"#,
        #"{"timestamp":"\#(ts)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":1000000,"cached_input_tokens":950000,"cache_write_input_tokens":0,"output_tokens":20000,"total_tokens":1020000}}}}"#,
    ].joined(separator: "\n") + "\n"

    let file = dayDir.appendingPathComponent("rollout-test.jsonl")
    try Data(rollout.utf8).write(to: file)
    let link = dayDir.appendingPathComponent("rollout-link.jsonl")
    try fm.createSymbolicLink(at: link, withDestinationURL: file)

    let scanner = CodexLocalTelemetryScanner()
    let summary = try #require(scanner.scan(sessionsDirectory: root, at: now))
    #expect(summary.scannedFiles == 1)
    #expect(summary.last24h.sessions == 1)
    #expect(summary.last24h.inputTokens == 50_000) // 1M - 950k cached
    #expect(summary.last24h.cacheReadTokens == 950_000)
    #expect(summary.last24h.outputTokens == 20_000)
    #expect(summary.last7d.repos.first?.name == "pulsarbar")
    #expect((summary.last7d.cacheHitPercent ?? 0) == 95.0)
}

@Test func resetTimelineICSBestHeadroomQuietHoursSnoozeDigestAndFolderSync() throws {
    let cal = Calendar(identifier: .gregorian)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var claude = TrackedAccount.primary(.claude)
    claude.monthlyCostUSD = 100
    claude.subscriptionRenewalDate = now.addingTimeInterval(5 * 86_400)
    let codex = TrackedAccount.primary(.codex)

    let claudeRead = AccountUsageReading(
        account: claude,
        snapshot: UsageSnapshot(
            windows: [UsageWindow(id: "w1", title: "Weekly", usedPercent: 86, resetsAt: now.addingTimeInterval(2 * 86_400))],
            fetchedAt: now
        )
    )
    let codexRead = AccountUsageReading(
        account: codex,
        snapshot: UsageSnapshot(
            windows: [UsageWindow(id: "w2", title: "Codex · Weekly", usedPercent: 18, resetsAt: now.addingTimeInterval(6 * 86_400))],
            fetchedAt: now,
            manualResets: [ManualReset(id: "r1", title: "Full reset", expiresAt: now.addingTimeInterval(3 * 86_400))]
        )
    )

    // Best headroom picks Codex (82% left vs Claude 14% left).
    let best = try #require(ResetTimeline.bestHeadroom(readings: [claudeRead, codexRead], at: now))
    #expect(best.provider == .codex)
    #expect(best.headroomPercent == 82)

    // Timeline + RFC 5545 .ics export.
    let events = ResetTimeline.upcoming(readings: [claudeRead, codexRead], accounts: [claude, codex], at: now, calendar: cal)
    #expect(events.count >= 4)
    let ics = ResetTimeline.exportICS(events: events, generatedAt: now)
    #expect(ics.contains("BEGIN:VCALENDAR"))
    #expect(ics.contains("BEGIN:VALARM"))
    #expect(ics.contains("END:VCALENDAR"))

    // Quiet hours + snooze suppress alerts cleanly.
    var quietCal = Calendar(identifier: .gregorian)
    quietCal.timeZone = TimeZone(secondsFromGMT: 0)!
    let lateNight = quietCal.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 23))!
    let noon = quietCal.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 12))!
    let quietSettings = UsageAlertSettings(enabled: true, warnThresholdPercent: 80, quietHoursEnabled: true, quietStartHour: 22, quietEndHour: 8)
    #expect(quietSettings.isQuiet(at: lateNight, calendar: quietCal))
    #expect(!quietSettings.isQuiet(at: noon, calendar: quietCal))

    var eval = UsageAlertEvaluator()
    let snoozedSettings = UsageAlertSettings(
        enabled: true,
        warnThresholdPercent: 80,
        snoozedUntil: ["\(claude.id.uuidString).w1": now.addingTimeInterval(3_600)]
    )
    #expect(eval.evaluate(readings: [claudeRead], settings: snoozedSettings, at: now, calendar: quietCal).isEmpty)

    // Weekly Markdown digest + Zero-Cloud Folder Sync.
    let fm = FileManager.default
    let syncDir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: syncDir) }
    try fm.createDirectory(at: syncDir, withIntermediateDirectories: true)

    var hostA = UsageHistoryArchive()
    hostA.record(provider: .claude, snapshot: claudeRead.snapshot!)
    let md = hostA.weeklyMarkdownDigest(at: now, count: 8, accounts: [claude, codex], providerOrder: [.claude, .codex])
    #expect(md.contains("# PULSARBAR Weekly Digest"))
    #expect(md.contains("Claude"))

    let resA = try HistoryFolderSync.sync(archive: &hostA, folderURL: syncDir, hostSlug: "mac-studio", at: now)
    #expect(resA.exportedFileName == "pulsarbar-mac-studio.json")
    #expect(resA.peersScanned == 0)

    var hostB = UsageHistoryArchive()
    hostB.record(provider: .codex, snapshot: codexRead.snapshot!)
    let resB = try HistoryFolderSync.sync(archive: &hostB, folderURL: syncDir, hostSlug: "linux-laptop", at: now)
    #expect(resB.peersScanned == 1)
    #expect(resB.mergeSummary.addedSamples == 1)
    #expect(hostB.samples.count == 2)
}

@Test func desktopCrossPlatformImportCsvNeutralizationIcsUidAndMenuBarGeminiFilterWork() throws {
    // Desktop JSON export uses `used`, `cost`, `orbHours`, and fractional RFC3339 timestamps.
    let desktopJSON = #"""
    {
      "exportedAt": "2026-12-12T18:00:00.123Z",
      "rangeWeeks": 26,
      "samples": [
        {
          "provider": "claude",
          "fetchedAt": "2026-12-12T17:30:00.456Z",
          "plan": "Max",
          "windows": [
            { "id": "=CMD|' /C calc'!A0", "title": "=HYPERLINK(\"evil\")", "used": 44.5, "resetsAt": "2026-12-19T17:30:00.000Z" }
          ]
        }
      ],
      "ampReports": [
        {
          "start": "2026-12-07T00:00:00.000Z",
          "end": "2026-12-14T00:00:00.000Z",
          "cost": 18.75,
          "tokens": 250000,
          "orbHours": 6.5
        }
      ]
    }
    """#
    let decoded = try HistoryFile.decodeImport(Data(desktopJSON.utf8))
    #expect(decoded.samples.count == 1)
    #expect(decoded.samples[0].snapshot.windows[0].usedPercent == 44.5)
    #expect(decoded.ampReports.count == 1)
    #expect(decoded.ampReports[0].recordedCostUSD == 18.75)
    #expect(decoded.ampReports[0].includedOrbHours == 6.5)

    // CSV export must neutralize spreadsheet formula prefixes (=, +, -, @).
    let csv = decoded.exportCSV(provider: .claude, accountID: nil, windowID: "=CMD|' /C calc'!A0", count: 8, at: Date(timeIntervalSince1970: 1_797_100_000))
    #expect(csv.contains("'=CMD"))

    // ICS export must not leak raw account UUIDs and must strip CR/LF from UIDs.
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let ics = ResetTimeline.exportICS(events: [
        UpcomingEvent(id: "bad\r\nUID:injected", provider: .claude, title: "Test", detail: "50%", date: now.addingTimeInterval(3600), kind: .weeklyReset)
    ], generatedAt: now)
    #expect(ics.contains("UID:badUIDinjected@pulsarbar.local"))
    #expect(!ics.contains("\r\nUID:injected"))

    // MenuBarReadout must not let Antigravity 3P partner bucket shadow native Gemini window.
    let gemAcct = TrackedAccount.primary(.gemini)
    let gemReading = AccountUsageReading(
        account: gemAcct,
        snapshot: UsageSnapshot(
            windows: [
                UsageWindow(id: "g", title: "Gemini · Weekly", usedPercent: 18, resetsAt: now.addingTimeInterval(86_400)),
                UsageWindow(id: "p", title: "Claude / GPT · Weekly", usedPercent: 98, resetsAt: now.addingTimeInterval(86_400)),
            ],
            fetchedAt: now
        )
    )
    let readout = MenuBarReadout.text(readings: [gemReading], mode: .highestPressure, pinnedProvider: .gemini, showUsed: true, at: now)
    #expect(readout == "GEM 18%")

    // ProviderSecurity restricts www.google.com subframe to /recaptcha/ only.
    #expect(ProviderSecurity.allowsSignIn(URL(string: "https://www.google.com/recaptcha/api2/anchor"), for: .claude, subframe: true))
    #expect(!ProviderSecurity.allowsSignIn(URL(string: "https://www.google.com/search?q=x"), for: .claude, subframe: true))
}

@Test func extraLocalAgentScannersDualBarsAndDisplayCurrencyWork() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }

    // 1. Gemini CLI (.json + symlink skip)
    let gemRoot = root.appendingPathComponent("gemini")
    let chats = gemRoot.appendingPathComponent("pulsarbar/chats")
    try fm.createDirectory(at: chats, withIntermediateDirectories: true)
    let now = Date()
    let recentISO = ISO8601DateFormatter().string(from: now.addingTimeInterval(-1800))
    let gemJSON = """
    {"sessionId":"g1","startTime":"\(recentISO)","cwd":"/Users/dev/pulsarbar","messages":[
      {"id":"u1","type":"user","timestamp":"\(recentISO)"},
      {"id":"a1","type":"gemini","timestamp":"\(recentISO)","model":"gemini-2.5-pro","tokens":{"input":8000,"output":1500,"cached":4000,"thoughts":500}},
      {"id":"a1","type":"gemini","timestamp":"\(recentISO)","model":"gemini-2.5-pro","tokens":{"input":8000,"output":1500,"cached":4000,"thoughts":500}}
    ]}
    """
    try gemJSON.write(to: chats.appendingPathComponent("session-1.json"), atomically: true, encoding: .utf8)
    let outside = root.appendingPathComponent("outside.json")
    try gemJSON.write(to: outside, atomically: true, encoding: .utf8)
    try fm.createSymbolicLink(at: chats.appendingPathComponent("session-link.json"), withDestinationURL: outside)

    let gemSummary = try #require(ExtraLocalAgentScanner.shared.scanGeminiCLI(root: gemRoot, now: now))
    #expect(gemSummary.last24h.sessions == 1)
    #expect(gemSummary.last24h.messages == 1)
    #expect(gemSummary.last24h.totalTokens == 10_000) // uncached 4000 + cached 4000 + output 2000

    // 2. OpenCode (.json)
    let ocRoot = root.appendingPathComponent("opencode/ses_1")
    try fm.createDirectory(at: ocRoot, withIntermediateDirectories: true)
    let createdMs = Int64(now.addingTimeInterval(-900).timeIntervalSince1970 * 1000)
    let ocJSON = """
    {"role":"assistant","sessionID":"ses_1","modelID":"claude-sonnet-4-5","time":{"created":\(createdMs)},"path":{"cwd":"/Users/dev/pulsarbar"},"cost":0.25,"tokens":{"input":3000,"output":1000,"reasoning":500,"cache":{"read":5000,"write":500}}}
    """
    try ocJSON.write(to: ocRoot.appendingPathComponent("msg_1.json"), atomically: true, encoding: .utf8)
    let ocSummary = try #require(ExtraLocalAgentScanner.shared.scanOpenCode(root: root.appendingPathComponent("opencode"), now: now))
    #expect(ocSummary.last24h.sessions == 1)
    #expect(ocSummary.last24h.totalTokens == 10_000)
    #expect(abs(ocSummary.last24h.estimatedAPIEquivalentUSD - 0.25) < 0.001)

    // 2b. OpenCode v2 SQLite (`opencode.db`) strictly read-only
    let ocDbDir = root.appendingPathComponent("opencode-sql")
    try fm.createDirectory(at: ocDbDir, withIntermediateDirectories: true)
    let ocDbURL = ocDbDir.appendingPathComponent("opencode.db")
    var db: OpaquePointer?
    #expect(sqlite3_open(ocDbURL.path, &db) == SQLITE_OK)
    let blob = "{\"role\":\"assistant\",\"modelID\":\"claude-opus-4-6\",\"cost\":1.25,\"tokens\":{\"input\":12000,\"output\":3000,\"reasoning\":0,\"cache\":{\"read\":5000,\"write\":0}}}"
    let initSQL = """
    CREATE TABLE session (id TEXT PRIMARY KEY, directory TEXT, time_created INTEGER);
    CREATE TABLE message (id TEXT PRIMARY KEY, session_id TEXT, time_created INTEGER, data TEXT);
    INSERT INTO session VALUES ('s_db', '/Users/dev/sql-repo', \(createdMs));
    INSERT INTO message VALUES ('m_db', 's_db', \(createdMs), '\(blob)');
    """
    #expect(sqlite3_exec(db, initSQL, nil, nil, nil) == SQLITE_OK)
    sqlite3_close(db)
    let sqlSummary = try #require(ExtraLocalAgentScanner.shared.scanOpenCode(root: ocDbDir, now: now))
    #expect(sqlSummary.last24h.sessions == 1)
    #expect(sqlSummary.last24h.totalTokens == 20_000)
    #expect(sqlSummary.last24h.repos.first?.name == "sql-repo")
    #expect(abs(sqlSummary.last24h.estimatedAPIEquivalentUSD - 1.25) < 0.001)

    let combined = LocalAgentTelemetrySummary.combine(claude: nil, codex: nil, geminiCLI: gemSummary, opencode: ocSummary, at: now)
    #expect(combined.hasActivity)
    #expect(combined.tokens24h == 20_000)
    #expect(combined.topRepos7d.first?.name == "pulsarbar")
    #expect(combined.topRepos7d.first?.totalTokens == 20_000)

    // 3. Dual-bar menu bar readout
    let claudeAcct = TrackedAccount.primary(.claude)
    let claudeReading = AccountUsageReading(
        account: claudeAcct,
        snapshot: UsageSnapshot(
            windows: [
                UsageWindow(id: "s5", title: "5-hour session", usedPercent: 60, resetsAt: now.addingTimeInterval(3600)),
                UsageWindow(id: "w7", title: "All models · Weekly", usedPercent: 30, resetsAt: now.addingTimeInterval(86_400 * 3)),
            ],
            fetchedAt: now
        )
    )
    let bars = try #require(MenuBarReadout.dualBars(readings: [claudeReading], pinnedProvider: .claude, showUsed: true, at: now))
    #expect(abs(bars.burstFraction - 0.60) < 0.001)
    #expect(abs(bars.weeklyFraction - 0.30) < 0.001)
    let barsLeft = try #require(MenuBarReadout.dualBars(readings: [claudeReading], pinnedProvider: .claude, showUsed: false, at: now))
    #expect(abs(barsLeft.burstFraction - 0.40) < 0.001)
    #expect(abs(barsLeft.weeklyFraction - 0.70) < 0.001)

    // 4. DisplayCurrency formatting
    #expect(DisplayCurrency.usd.format(usd: 100).contains("100"))
    #expect(DisplayCurrency.eur.format(usd: 100).contains("92"))
    #expect(DisplayCurrency.jpy.format(usd: 10).contains("1,520"))
}
