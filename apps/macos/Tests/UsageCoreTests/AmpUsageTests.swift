import Foundation
import Testing
@testable import UsageCore

let ampFixture = """
Signed in as test@example.invalid
**Amp Megawatt Tier:** agent usage $0.14 of $20 remaining (0.7%), orb usage 528.6h of 750h a1.small orb hours remaining (70%) - period 2026-10-22 to 2026-11-22, resets upon renewal in 23 days
**Individual credits:** $0.48 remaining (set up auto-reload to avoid running out) - https://ampcode.com/settings
**Workspace example:** $0 remaining - https://ampcode.com/workspaces/example
"""

@Test func ampParsesActualAllowancesSeparatelyFromBalances() throws {
    let snapshot = try AmpUsage.parse(ampFixture)
    #expect(snapshot.plan == "Megawatt")
    #expect(snapshot.allowances.count == 2)
    #expect(abs(snapshot.allowances[0].usedPercent - 99.3) < 0.00001)
    #expect(snapshot.allowances[1].remaining == 528.6)
    #expect(snapshot.balances.map(\.amountUSD) == [0.48, 0])
    #expect(snapshot.renewalLabel == "Renews Nov 22 · date only")
    #expect(snapshot.usage.windows.allSatisfy { $0.resetsAt == nil })
    #expect(snapshot.usage.credits.count == 2)
}

@Test func ampAllowsPayAsYouGoAndDoesNotInventMissingBalances() throws {
    let snapshot = try AmpUsage.parse("Individual credits: $1,234.50 remaining")
    #expect(snapshot.allowances.isEmpty)
    #expect(snapshot.balances[0].amountUSD == 1234.5)
    #expect(snapshot.periodEnd == nil)
    #expect(throws: UsageError.self) { try AmpUsage.parse("Please sign in") }
    #expect(throws: UsageError.self) { try AmpUsage.parse("Amp Test Tier: agent usage $10 of $0 remaining") }
    #expect(throws: UsageError.self) { try AmpUsage.parse("Amp Test Tier: agent usage $21 of $20 remaining") }
    let free = try AmpUsage.parse("Amp Free: $17.59/$20 remaining (+$0.83/hour)")
    #expect(free.allowances[0].id == "free")
    #expect(free.allowances[0].remaining == 17.59)
}

@Test func ampWeekReportChecksRangeAndUsesRecordedCostNotTokenEquivalents() throws {
    let start = Date(timeIntervalSince1970: 1792393200)
    let end = start.addingTimeInterval(7 * 86400)
    let iso = ISO8601DateFormatter()
    let text = """
    Range: \(iso.string(from: start)) to \(iso.string(from: end)) (end exclusive)
    Total Orb runtime: 54h56m54.623s (197,814,623 ms)
    Total tokens: 4,868,150,699
    Total recorded cost: $7.01 (excludes included orb hours)
    Included orb hours used: 75.6h of a1.small orbs
    | Sensitive thread title | 999 | $999 |
    """
    let report = try AmpUsage.parseWeek(text, start: start, end: end)
    #expect(report.recordedCostUSD == 7.01)
    #expect(report.tokens == 4_868_150_699)
    #expect(report.includedOrbHours == 75.6)
    #expect(abs((report.orbRuntimeHours ?? 0) - 54.9485) < 0.001)
    #expect(throws: UsageError.self) { try AmpUsage.parseWeek(text, start: start.addingTimeInterval(86400), end: end) }
    let data = try JSONEncoder().encode(report)
    #expect(!String(decoding: data, as: UTF8.self).contains("Sensitive"))
}

@Test func ampNamesPersonalAndCompanyCreditsWithoutDroppingEither() throws {
    let snapshot = try AmpUsage.parse(ampFixture)
    #expect(snapshot.balances.map(\.scopeName) == ["Personal", "example"])
    #expect(snapshot.balances.map(\.creditTitle) == ["Personal credits", "Workspace credits"])
    #expect(snapshot.balances.first?.amountUSD == 0.48)
    let workspaceOnly = try AmpUsage.parse("Workspace example: $2 remaining")
    #expect(workspaceOnly.balances.count == 1)
    #expect(!workspaceOnly.balances[0].isPersonal)
}
