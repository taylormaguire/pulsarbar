import Foundation
import Testing
@testable import UsageCore

@Test func insightThresholdsAndAccountsStayIndependent() throws {
    let now = Date(timeIntervalSince1970: 1_797_000_000)
    let reset = now.addingTimeInterval(7 * 86400 * 0.67)
    let work = TrackedAccount(service: .claude, email: "work@example.invalid")
    let personal = TrackedAccount(service: .claude, email: "personal@example.invalid")
    let snapshot = UsageSnapshot(windows: [UsageWindow(id: "fable", title: "Weekly · Fable", usedPercent: 52, resetsAt: reset)], fetchedAt: now)
    let readings = [AccountUsageReading(account: work, snapshot: snapshot), AccountUsageReading(account: personal, snapshot: snapshot)]
    let insights = AccountInsights.generate(readings, at: now)
    #expect(insights.count == 2)
    #expect(Set(insights.map(\.id)).count == 2)
    #expect(insights.allSatisfy { $0.delta == 19 && $0.category == .tooFast })
    #expect(insights.first { $0.accountID == work.id }?.detail.contains(work.identity) == true)
    #expect(AccountInsights.generate(readings, at: now, thresholds: .init(aheadPoints: 20)).isEmpty)
    #expect(AccountInsights.generate([.init(account: work, snapshot: snapshot, unavailable: true)], at: now).isEmpty)
    #expect(AccountInsights.generate(readings, at: now.addingTimeInterval(3601)).isEmpty)
}

@Test func unusedGuardAndUnknownResetAreSafe() {
    let now = Date()
    let account = TrackedAccount.primary(.gemini)
    let windows = [
        UsageWindow(id: "unused", title: "Weekly", usedPercent: 6, resetsAt: now.addingTimeInterval(7 * 86400 * 0.74)),
        UsageWindow(id: "fresh", title: "Weekly", usedPercent: 0, resetsAt: now.addingTimeInterval(7 * 86400 * 0.99)),
        UsageWindow(id: "unknown", title: "Weekly", usedPercent: 95)
    ]
    let result = AccountInsights.generate([.init(account: account, snapshot: UsageSnapshot(windows: windows, fetchedAt: now))], at: now)
    #expect(result.count == 1)
    #expect(result.first?.windowID == "unused")
    #expect(result.first?.delta == -20)
    #expect(windows[2].pace(at: now, readAt: now) == nil)
}

@Test func accountHistoryMigratesLegacyAndSeparatesIdenticalWindows() throws {
    let now = Date()
    var archive = UsageHistoryArchive()
    let primary = TrackedAccount.primary(.claude).id
    let extra = UUID()
    archive.record(provider: .claude, snapshot: UsageSnapshot(windows: [.init(id: "weekly", title: "Weekly", usedPercent: 80)], fetchedAt: now))
    archive.record(provider: .claude, snapshot: UsageSnapshot(windows: [.init(id: "weekly", title: "Weekly", usedPercent: 20)], fetchedAt: now), accountID: extra)
    let decoded = try JSONDecoder().decode(UsageHistoryArchive.self, from: JSONEncoder().encode(archive))
    #expect(decoded.observedWeeks(provider: .claude, windowID: "weekly", at: now, accountID: primary).first?.peakUsed == 80)
    #expect(decoded.observedWeeks(provider: .claude, windowID: "weekly", at: now, accountID: extra).first?.peakUsed == 20)
}

@Test func acceptanceInsightsShareTheExpectedThreeStates() {
    let now = Date()
    let claude = TrackedAccount(service: .claude, email: "work@example.invalid")
    let gemini = TrackedAccount(service: .gemini, email: "google@example.invalid")
    let codex = TrackedAccount(service: .codex, email: "work@example.invalid")
    let readings: [AccountUsageReading] = [
        .init(account: claude, snapshot: .init(windows: [
            .init(id: "all", title: "Weekly · all models", usedPercent: 29, resetsAt: now.addingTimeInterval(7 * 86400 * 0.67)),
            .init(id: "fable", title: "Weekly · Fable", usedPercent: 52, resetsAt: now.addingTimeInterval(7 * 86400 * 0.67))
        ], fetchedAt: now)),
        .init(account: gemini, snapshot: .init(windows: [.init(id: "gemini", title: "Weekly", usedPercent: 6, resetsAt: now.addingTimeInterval(7 * 86400 * 0.74))], fetchedAt: now)),
        .init(account: codex, snapshot: .init(windows: [.init(id: "codex", title: "Weekly", usedPercent: 0, resetsAt: now.addingTimeInterval(7 * 86400 * 0.99))], fetchedAt: now,
            manualResets: [.init(id: "first", title: "Full reset", expiresAt: now.addingTimeInterval(5 * 86400)), .init(id: "second", title: "Full reset", expiresAt: now.addingTimeInterval(18 * 86400))]))
    ]
    let result = AccountInsights.generate(readings, at: now)
    #expect(result.count == 3)
    #expect(result.filter { $0.category == .tooFast }.map(\.delta) == [19])
    #expect(result.contains { $0.windowID == "gemini" && $0.delta == -20 })
    #expect(result.contains { $0.windowID == nil && $0.accountID == codex.id })
}

@Test func ampWeeklyReportsStaySeparateForEachAccount() throws {
    let start = Date()
    var primary = AmpWeekReport(start: start, end: start.addingTimeInterval(3600), retrievedAt: start, recordedCostUSD: 12, tokens: nil, includedOrbHours: nil, orbRuntimeHours: nil)
    var extra = primary
    extra.accountID = UUID()
    var archive = UsageHistoryArchive()
    archive.record(report: primary)
    archive.record(report: extra)
    primary = AmpWeekReport(start: start, end: start.addingTimeInterval(7200), retrievedAt: start, recordedCostUSD: 15, tokens: nil, includedOrbHours: nil, orbRuntimeHours: nil)
    archive.record(report: primary)
    let copy = try JSONDecoder().decode(UsageHistoryArchive.self, from: JSONEncoder().encode(archive))
    #expect(copy.ampReports.count == 2)
    #expect(copy.ampReports.first { $0.accountID == nil }?.recordedCostUSD == 15)
    #expect(copy.ampReports.first { $0.accountID == extra.accountID }?.recordedCostUSD == 12)
}

@Test func claudePlanMetadataIsBoundToTheCorrectAccount() {
    let data = Data(#"{"loggedIn":true,"email":"work@example.invalid","subscriptionType":"max","planTier":"max_20x"}"#.utf8)
    #expect(ClaudeUsage.cliPlan(data, matching: "WORK@example.invalid") == "Max (20×)")
    #expect(ClaudeUsage.cliPlan(data, matching: "other@example.invalid") == nil)
    #expect(ClaudeUsage.accountPlan(labels: ["Upgrade to Pro", "Taylor · Ultra"]) == "Ultra")
    #expect(ClaudeUsage.accountPlan(labels: ["Upgrade to Pro", "Max (20x)"]) == nil)
}
