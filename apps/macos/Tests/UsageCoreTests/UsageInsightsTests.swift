import Foundation
import Testing
@testable import UsageCore

@Test func insightsPrioritizeLowLimitsAndKeepSpendSeparateFromBalances() {
    let now = Date(timeIntervalSince1970: 1791230400)
    let claude = UsageSnapshot(windows: [UsageWindow(id: "weekly", title: "Weekly", usedPercent: 64, resetsAt: now.addingTimeInterval(5 * 86400))], fetchedAt: now,
        credits: [CreditSummary(id: "usage", title: "Usage credits", balance: "CA$42", enabled: false, detail: "Monthly spend: CA$10 of CA$149 this month")])
    let codex = UsageSnapshot(windows: [UsageWindow(id: "weekly", title: "Codex · Weekly", usedPercent: 95, resetsAt: now.addingTimeInterval(86400))], fetchedAt: now)
    let insights = UsageInsights.summarize(claude: claude, codex: codex, at: now)
    #expect(insights.usage == "Codex weekly has only 5% left.")
    #expect(insights.spend == "Reported Claude usage spend: CA$10 of CA$149 this month. Usage credits are off.")
    #expect(!insights.spend.contains("42"))
    #expect(UsageInsights.summarize(claude: claude, codex: nil, at: now).usage.contains("ahead of pace"))
}

@Test func insightsDoNotInventSpendingOrUseFailedExpiredReadings() {
    let now = Date()
    let snapshot = UsageSnapshot(windows: [UsageWindow(id: "limit", title: "Weekly", usedPercent: 99, resetsAt: now.addingTimeInterval(-1))], fetchedAt: now,
        credits: [CreditSummary(id: "usage", title: "Usage credits", balance: "CA$0", enabled: false)])
    let insights = UsageInsights.summarize(claude: snapshot, codex: nil, at: now)
    #expect(!insights.usage.contains("1%"))
    #expect(insights.spend == "Usage spend isn’t reported. Credit balances aren’t spending totals.")
    #expect(UsageInsights.summarize(claude: snapshot, codex: nil, at: now, claudeUnavailable: true).usage == "Refresh usage to get current insights.")
    #expect(UsageInsights.summarize(claude: snapshot, codex: nil, at: now.addingTimeInterval(7200)).usage == "Refresh usage to get current insights.")
}

@Test func insightsHighlightAnExpiringResetWhenLimitsAreHealthy() {
    let now = Date()
    let snapshot = UsageSnapshot(windows: [UsageWindow(id: "session", title: "Current session", usedPercent: 0)], fetchedAt: now,
        resets: .available(count: 1, nextExpiry: now.addingTimeInterval(86400), expiryDescription: nil),
        manualResets: [ManualReset(id: "reset", title: "Full reset", expiresAt: now.addingTimeInterval(86400))])
    #expect(UsageInsights.summarize(claude: nil, codex: snapshot, at: now).usage == "A Codex manual reset expires in 1 day.")
}
