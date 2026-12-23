import Foundation
import Testing
@testable import UsageCore

private func date(_ string: String) -> Date { ISO8601DateFormatter().date(from: string)! }
private func snapshot(_ when: Date, used: Double, reset: Date? = nil) -> UsageSnapshot {
    UsageSnapshot(windows: [UsageWindow(id: "weekly", title: "Weekly", usedPercent: used, resetsAt: reset)], plan: "plus", fetchedAt: when,
                  resets: .available(count: 2, nextExpiry: when.addingTimeInterval(86400), expiryDescription: nil),
                  credits: [CreditSummary(id: "usage", title: "Usage credits", balance: "CA$12", enabled: false)])
}

@Test func historyRoundTripsEverySnapshotFieldAndDoesNotInventPastWeeks() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("history.json")
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let file = HistoryFile(url: url)
    #expect(try file.load().samples.isEmpty)
    var archive = UsageHistoryArchive()
    let reading = snapshot(date("2026-10-29T18:00:00Z"), used: 64)
    archive.record(provider: .claude, snapshot: reading)
    try file.save(archive)
    #expect(try file.load() == archive)
    #expect(try file.load().samples.first?.snapshot == reading)
    #expect((try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    let weeks = archive.observedWeeks(provider: .claude, windowID: "weekly", at: reading.fetchedAt)
    #expect(weeks.count == 1)
    #expect(weeks[0].peakUsed == 64)
    #expect(archive.observedWeeks(provider: .codex, windowID: "weekly", at: reading.fetchedAt).isEmpty)
}

@Test func historySamplingPreservesDropsAndDoesNotAddRepeatedReads() {
    let when = date("2026-10-29T18:00:00Z")
    var archive = UsageHistoryArchive()
    archive.record(provider: .codex, snapshot: snapshot(when, used: 70))
    archive.record(provider: .codex, snapshot: snapshot(when.addingTimeInterval(60), used: 80))
    archive.record(provider: .codex, snapshot: snapshot(when.addingTimeInterval(60), used: 80))
    #expect(archive.samples.count == 1)
    archive.record(provider: .codex, snapshot: snapshot(when.addingTimeInterval(120), used: 0))
    #expect(archive.samples.count == 2)
    let weeks = archive.observedWeeks(provider: .codex, windowID: "weekly", at: when.addingTimeInterval(120))
    #expect(weeks.first?.peakUsed == 80)
    archive.record(provider: .claude, snapshot: snapshot(when.addingTimeInterval(180), used: 90))
    #expect(archive.samples.count == 3)
}

@Test func historyWeeksHonorMondayBoundariesAndDaylightSaving() {
    let calendar = HistoryCalendar.calendar(timeZone: TimeZone(identifier: "America/New_York")!)
    let weeks = HistoryCalendar.weeks(at: date("2026-11-01T18:00:00Z"), count: 2, calendar: calendar)
    #expect(weeks[0].start == date("2026-10-26T04:00:00Z"))
    #expect(weeks[0].end == date("2026-11-02T05:00:00Z"))
    #expect(weeks[0].end.timeIntervalSince(weeks[0].start) == 7 * 86400 + 3600)
    var archive = UsageHistoryArchive()
    archive.record(provider: .claude, snapshot: snapshot(weeks[0].start.addingTimeInterval(-1), used: 20))
    archive.record(provider: .claude, snapshot: snapshot(weeks[0].start, used: 30))
    let summaries = archive.observedWeeks(provider: .claude, windowID: "weekly", at: date("2026-11-01T18:00:00Z"), calendar: calendar)
    #expect(summaries.map(\.peakUsed) == [30, 20])
}

@Test func ampHistoryUpdatesPartialWeeksWithoutDoubleCounting() {
    let start = date("2026-10-26T04:00:00Z")
    var archive = UsageHistoryArchive()
    archive.record(report: AmpWeekReport(start: start, end: start.addingTimeInterval(86400), retrievedAt: start, recordedCostUSD: 1, tokens: 2, includedOrbHours: nil, orbRuntimeHours: nil))
    archive.record(report: AmpWeekReport(start: start, end: start.addingTimeInterval(2 * 86400), retrievedAt: start, recordedCostUSD: 3, tokens: 5, includedOrbHours: nil, orbRuntimeHours: nil))
    #expect(archive.ampReports.count == 1)
    #expect(archive.ampReports.first?.recordedCostUSD == 3)
    #expect(archive.ampReports.first?.tokens == 5)
}

@Test func historyRetentionExpiresOldSnapshotsAndCorruptFilesAreRejected() throws {
    let now = date("2026-10-29T18:00:00Z")
    var archive = UsageHistoryArchive()
    archive.record(provider: .claude, snapshot: snapshot(now.addingTimeInterval(-27 * 7 * 86400), used: 30))
    archive.record(provider: .claude, snapshot: snapshot(now, used: 60))
    #expect(archive.samples.count == 1)
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try Data("not json".utf8).write(to: url)
    #expect(throws: (any Error).self) { try HistoryFile(url: url).load() }
}

@Test func historySupports26WeeksBurnCurvesHeatmapAndSanitizedExports() throws {
    let calendar = HistoryCalendar.calendar(timeZone: TimeZone(identifier: "UTC")!)
    let now = date("2026-10-29T18:00:00Z")
    let weeks26 = HistoryCalendar.weeks(at: now, count: 26, calendar: calendar)
    #expect(weeks26.count == 26)
    var archive = UsageHistoryArchive()
    // Record current week (0), last full week (1), prior full week (2), and 15 weeks ago (15) with a reset drop in week 0.
    archive.record(provider: .claude, snapshot: snapshot(weeks26[15].start.addingTimeInterval(3600), used: 55))
    archive.record(provider: .claude, snapshot: snapshot(weeks26[2].start.addingTimeInterval(3600), used: 60))
    archive.record(provider: .claude, snapshot: snapshot(weeks26[1].start.addingTimeInterval(3600), used: 92))
    archive.record(provider: .claude, snapshot: snapshot(weeks26[0].start.addingTimeInterval(3600), used: 80))
    archive.record(provider: .claude, snapshot: snapshot(weeks26[0].start.addingTimeInterval(7200), used: 10))
    archive.record(provider: .claude, snapshot: snapshot(weeks26[0].start.addingTimeInterval(10800), used: 45))

    let observed26 = archive.observedWeeks(provider: .claude, windowID: "weekly", at: now, count: 26, calendar: calendar)
    #expect(observed26.count == 4)
    #expect(observed26.first?.peakUsed == 80)
    #expect(observed26.first?.resetDrops == 1)

    let metrics = archive.observedMetrics(observed: observed26, weeks: weeks26)
    #expect(metrics.wowDelta == 32)
    #expect(metrics.highPressureWeeks == 1)
    #expect(metrics.totalResets == 1)

    let curve = archive.intraWeekSeries(provider: .claude, windowID: "weekly", week: weeks26[0])
    #expect(curve.count == 3)
    #expect(curve.filter(\.isResetDrop).count == 1)

    let overview = archive.providerOverview(at: now, count: 12, accounts: TrackedAccount.defaults, calendar: calendar)
    let claudeRow = try #require(overview.first(where: { $0.provider == .claude }))
    #expect(claudeRow.cells.count == 12)
    #expect(claudeRow.cells.filter { $0.intensity == nil }.count == 9)

    let csv = archive.exportCSV(provider: .claude, accountID: nil, windowID: "weekly", count: 12, at: now, calendar: calendar)
    #expect(csv.contains("provider,window,week_start,peak_used_percent"))
    #expect(csv.contains("92.0"))

    let json = try String(decoding: archive.exportSanitizedJSON(at: now, count: 26, calendar: calendar), as: UTF8.self)
    #expect(json.contains("\"rangeWeeks\" : 26"))
    #expect(!json.contains("accountID"))
}

@Test func releaseUpdateCheckerRequiresVerifiedReleaseAndChecksums() throws {
    let sha = String(repeating: "a", count: 64)
    let validJSON = """
    {"tag_name":"v0.5.0","draft":false,"prerelease":false,"html_url":"https://github.com/sample-org/pulsarbar/releases/tag/v0.5.0","assets":[{"name":"SHA256SUMS","state":"uploaded","size":128,"digest":"sha256:\(sha)"}]}
    """
    let res = ReleaseUpdateChecker.validateRelease(data: Data(validJSON.utf8), owner: "sample-org", repo: "pulsarbar", currentVersion: "0.4.0")
    #expect(res == .updateAvailable(version: "0.5.0", url: URL(string: "https://github.com/sample-org/pulsarbar/releases/tag/v0.5.0")!))
    let same = ReleaseUpdateChecker.validateRelease(data: Data(validJSON.utf8), owner: "sample-org", repo: "pulsarbar", currentVersion: "0.5.0")
    #expect(same == .upToDate(current: "0.5.0"))
    let noChecksums = """
    {"tag_name":"v0.5.0","draft":false,"prerelease":false,"html_url":"https://github.com/sample-org/pulsarbar/releases/tag/v0.5.0","assets":[]}
    """
    if case .unavailable = ReleaseUpdateChecker.validateRelease(data: Data(noChecksums.utf8), owner: "sample-org", repo: "pulsarbar", currentVersion: "0.4.0") {
        // expected
    } else {
        Issue.record("Missing SHA256SUMS must be rejected")
    }
    var acct = TrackedAccount.primary(.claude)
    acct.monthlyCostUSD = 100
    let decoded = try JSONDecoder().decode(TrackedAccount.self, from: JSONEncoder().encode(acct))
    #expect(decoded.monthlyCostUSD == 100)
}
