import Foundation
import Testing
import UsageCore

@Test func grokReadsSharedWeeklyPoolWithoutInventingProductLimits() throws {
    let snapshot = try GrokUsage.parse("""
    Weekly SuperGrok Limit
    38% used
    Resets Dec 12, 2026 at 3:00 PM
    Chat
    20%
    Build
    18%
    Extra Usage Credits
    $24.50
    """, plan: "SuperGrok")
    #expect(snapshot.windows.count == 1)
    #expect(snapshot.windows[0].usedPercent == 38)
    #expect(snapshot.windows[0].resetsAt != nil)
    #expect(snapshot.plan == "SuperGrok")
    #expect(snapshot.credits.first?.balance == "$24.50")
    #expect(snapshot.resets == .unknown)
}
@Test func grokDoesNotTreatMissingDataOrUpsellsAsUsage() throws {
    #expect(throws: UsageError.self) { try GrokUsage.parse("Sign in\nUpgrade to SuperGrok\nChat\n38%") }
    let snapshot = try GrokUsage.parse("Weekly limit\n62% remaining", plan: "Upgrade to SuperGrok")
    #expect(snapshot.windows.first?.usedPercent == 38)
    #expect(snapshot.plan == nil)
    #expect(!GrokUsage.isUsagePage(URL(string: "https://grok.com.evil.test/dashboard/usage")))
    #expect(GrokUsage.isUsagePage(URL(string: "https://grok.com/dashboard/usage")))
}
@Test func grokPrimaryAccountDoesNotChangeExistingAccountIDs() {
    #expect(TrackedAccount.primary(.claude).id.uuidString == "00000000-0000-4000-8000-000000000001")
    #expect(TrackedAccount.primary(.gemini).id.uuidString == "00000000-0000-4000-8000-000000000004")
    #expect(TrackedAccount.primary(.grok).id.uuidString == "00000000-0000-4000-8000-000000000005")
}

@Test func grokResetDatesAreReportedRatherThanGuessed() {
    let now = Date(timeIntervalSince1970: 1800000000)
    #expect(GrokUsage.resetDate("Resets in 3d 2h", at: now) == now.addingTimeInterval(3 * 86400 + 7200))
    #expect(GrokUsage.resetDate("Reset date: unavailable", at: now) == nil)
    #expect(GrokUsage.resetDate("Resets Dec 12, 2026 at 3:00 PM", at: now) != nil)
}
