import Foundation
import Testing
@testable import UsageCore

let geminiFixture = #"{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","description":"Gemini-only model pool","buckets":[{"id":"gemini-weekly","name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":0.9369102716445923,"reset_time":"2026-12-12T21:51:25Z"},{"id":"gemini-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":1,"reset_time":"2026-12-07T22:00:22Z"}]},{"name":"Claude and GPT models","description":"Partner model pool","buckets":[{"id":"3p-weekly","name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z"},{"id":"3p-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z"}]}]}}}"#

@Test func antigravityKeepsGeminiAndPartnerAllowancesSeparate() throws {
    let snapshot = try GeminiUsage.decode(Data(geminiFixture.utf8))
    #expect(snapshot.groups.count == 2)
    #expect(abs(snapshot.groups[0].windows[0].remainingPercent - 93.69102716445923) < 0.000001)
    #expect(snapshot.groups[0].windows[0].resetsAt != nil)
    #expect(snapshot.groups[1].windows.allSatisfy { $0.remainingPercent == 100 && $0.resetsAt == nil })
    #expect(snapshot.usage.windows.count == 4)
    #expect(Set(snapshot.usage.windows.map(\.id)).count == 4)
    #expect(snapshot.usage.windows[0].title == "Gemini · Weekly")
    #expect(snapshot.usage.windows[2].title == "Claude / GPT · Weekly")
}

@Test func antigravityDoesNotInventMissingQuotaOrAcceptInvalidFractions() throws {
    #expect(throws: UsageError.self) { try GeminiUsage.decode(Data(#"{"status":"ERROR"}"#.utf8)) }
    #expect(throws: UsageError.self) { try GeminiUsage.decode(Data(geminiFixture.replacingOccurrences(of: "0.9369102716445923", with: "1.5").utf8)) }
    #expect(throws: UsageError.self) { try GeminiUsage.decode(Data(#"{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[]}}}"#.utf8)) }
    let snapshot = try GeminiUsage.decode(Data(geminiFixture.replacingOccurrences(of: "0.9369102716445923", with: "null").utf8))
    #expect(snapshot.groups[0].windows.count == 1)
    #expect(snapshot.usage.windows.count == 3)
}

@Test func claudeAcceptsSeparateFableLabelsWithoutBorrowingAnotherLimitsPercentage() throws {
    for heading in ["Fable", "Fable usage", "Fable only", "Fable this week", "Weekly · Fable", "Fable (weekly)"] {
        let snapshot = try ClaudeUsage.parse("Current session\n10% used\nAll models\n40% used\n\(heading)\nResets Saturday 3:00 AM\n7% used\nUsage credits\nCA$0")
        #expect(snapshot.windows.last?.title == "Weekly · Fable")
        #expect(snapshot.windows.last?.usedPercent == 7)
        #expect(snapshot.windows.last?.id == "fable this week")
    }
    let snapshot = try ClaudeUsage.parse("Current session\n10% used\nFable\nLoading\nSonnet only\n80% used")
    #expect(!snapshot.windows.contains { $0.title == "Weekly · Fable" })
}

@Test func claudeWaitsForLateFableAndStableHydratedBalances() throws {
    var state = ClaudeReadingState()
    let partial = try ClaudeUsage.parse("Current session\n10% used\nAll models\n40% used")
    let firstChanged = state.observe(partial)
    #expect(firstChanged)
    for _ in 0..<4 { state.observe(partial); #expect(!state.isComplete) }
    let complete = try ClaudeUsage.parse("Current session\n10% used\nAll models\n40% used\nFable\n7% used\nUsage credits\nCA$0", usageCreditsEnabled: false)
    let fableChanged = state.observe(complete)
    #expect(fableChanged)
    #expect(!state.isComplete)
    state.observe(complete)
    state.observe(complete)
    #expect(state.isComplete)
    #expect(state.latest?.windows.count == 3)
}
