import Foundation
import Testing
@testable import UsageCore

@Test func codexPrefersMultipleBucketsAndUsesActualWindowLengths() throws {
    let data = Data(#"{"rateLimits":{"primary":{"usedPercent":99}},"rateLimitsByLimitId":{"codex":{"primary":{"usedPercent":7,"windowDurationMins":10080,"resetsAt":2000000000},"planType":"plus"},"base_model_inference":{"limitName":"gpt-reserve","primary":{"usedPercent":0,"windowDurationMins":10080}}}}"#.utf8)
    let snapshot = try CodexUsage.decode(data)
    #expect(snapshot.windows.count == 2)
    #expect(snapshot.windows[0].title == "Codex · Weekly")
    #expect(snapshot.windows[0].remainingPercent == 93)
    #expect(snapshot.windows[0].resetsAt == Date(timeIntervalSince1970: 2000000000))
    #expect(snapshot.windows[1].title == "GPT reserve · Weekly")
    #expect(snapshot.windows[1].resetsAt == nil)
    #expect(snapshot.plan == "plus")
}

@Test func codexSupportsLegacyAndNullOptionalFields() throws {
    let data = Data(#"{"rateLimits":{"limitId":"codex","primary":{"usedPercent":12,"windowDurationMins":300},"secondary":{"usedPercent":43,"windowDurationMins":10080},"planType":null},"rateLimitsByLimitId":null}"#.utf8)
    let snapshot = try CodexUsage.decode(data)
    #expect(snapshot.windows.map(\.title) == ["Codex · 5-hour session", "Codex · Weekly"])
    #expect(snapshot.windows.map(\.remainingPercent) == [88, 57])
}

@Test func missingUsageIsAnErrorRatherThanZeroUsage() {
    #expect(throws: (any Error).self) { try CodexUsage.decode(Data(#"{"rateLimits":null}"#.utf8)) }
    #expect(throws: (any Error).self) { try ClaudeUsage.parse("Sign in to Claude\nEmail\nPassword") }
}

@Test func claudeReadsSessionWeeklyAndModelWindows() throws {
    let page = """
    Settings
    Usage
    Current session
    Resets in 3 hr 15 min
    21% used
    Weekly limits
    All models
    Resets Fri 2:00 PM
    38% used
    Sonnet only
    Resets Fri 2:00 PM
    9% used
    Extra usage
    80% used
    """
    let windows = try ClaudeUsage.parse(page).windows
    #expect(windows.map(\.remainingPercent) == [79, 62, 91])
    #expect(windows.map(\.title) == ["Current session", "Weekly · all models", "Weekly · Sonnet"])
    #expect(windows[0].resetDescription == "Resets in 3 hr 15 min")
}

@Test func claudeDoesNotBorrowPercentageFromAnotherWindow() throws {
    let windows = try ClaudeUsage.parse("Current session\nLoading\nAll models\n52% used\nExtra usage\n90% used").windows
    #expect(windows.count == 1)
    #expect(windows[0].id == "all models")
    #expect(windows[0].usedPercent == 52)
}

@Test func claudeHandlesRemainingAndRejectsInvalidPercentages() throws {
    let snapshot = try ClaudeUsage.parse("Current session\n75.5% remaining\nAll models\n123% used")
    #expect(snapshot.windows.count == 1)
    #expect(snapshot.windows[0].usedPercent == 24.5)
}

@Test func boundsAndResetBoundaryAreSafe() {
    let date = Date(timeIntervalSince1970: 1000)
    #expect(UsageWindow(id: "a", title: "A", usedPercent: 110).remainingPercent == 0)
    #expect(UsageWindow(id: "a", title: "A", usedPercent: -5).remainingPercent == 100)
    let window = UsageWindow(id: "a", title: "A", usedPercent: 90, resetsAt: date.addingTimeInterval(3660))
    #expect(window.resetLabel(at: date) == "Resets in 1h 1m")
    #expect(window.hasReset(at: date.addingTimeInterval(3660)))
    #expect(window.resetLabel(at: date.addingTimeInterval(4000)) == "Reset due · refresh to update")
    #expect(window.remainingPercent == 10)
}

@Test func claudeRecognizesUsagePageAfterSettingsRedirect() {
    #expect(ClaudeUsage.isUsagePage(URL(string: "https://claude.ai/new#settings/usage")))
    #expect(ClaudeUsage.isUsagePage(URL(string: "https://claude.ai/settings/usage/")))
    #expect(!ClaudeUsage.isUsagePage(URL(string: "https://claude.ai/new#settings/billing")))
    #expect(!ClaudeUsage.isUsagePage(URL(string: "https://example.com/new#settings/usage")))
    #expect(!ClaudeUsage.isUsagePage(URL(string: "https://claude.ai/login?returnTo=/settings/usage")))
}

@Test func claudeReadsConnectedUsagePageWithCurrentLabels() throws {
    let page = """
    Your usage
    Max (20x)
    Current session
    Starts with your first message
    0% used
    This week
    Resets Saturday 3:00 AM
    64% used
    Fable this week
    Separate weekly limit for Fable · Resets Saturday 3:00 AM
    2% used
    Limit resets
    No resets right now
    Cloud session credits
    Included credit
    $250 of $250 left
    Usage credits
    This week’s usage by product
    Claude Code
    99%
    Chats
    0%
    """
    let windows = try ClaudeUsage.parse(page).windows
    #expect(windows.map(\.remainingPercent) == [100, 36, 98])
    #expect(windows.map(\.title) == ["Current session", "Weekly · all models", "Weekly · Fable"])
    #expect(windows[2].resetDescription == "Resets Saturday 3:00 AM")
    #expect(try ClaudeUsage.parse(page).resets == .none)
    #expect(try ClaudeUsage.parse(page).plan == "Max (20x)")
}

@Test(arguments: ["Free", "Pro", "Max (5x)", "Max (20x)", "Team", "Enterprise"])
func claudeReadsPlanFromUsageHeading(plan: String) throws {
    #expect(try ClaudeUsage.parse("Your usage\n\(plan)\nCurrent session\n5% used").plan == plan)
}

@Test func claudeDoesNotInferPlanFromUpsellCopy() throws {
    #expect(try ClaudeUsage.parse("Your usage\nCurrent session\n5% used\nUpgrade\nPro\nMax (20x)").plan == nil)
    #expect(try ClaudeUsage.parse("Pro\nCurrent session\n5% used").plan == nil)
}

@Test func claudeReadsCloudAndUsageCreditsWithoutMixingCurrencyOrSpendLimits() throws {
    let page = """
    Current session
    0% used
    Cloud session credits
    Applies automatically to cloud sessions. After it’s used or expires, your plan’s regular usage applies.
    Included credit
    Expires 12:59 AM PDT, November 5
    $250 of $250 left
    Usage credits
    Available for any task.
    CA$0
    Turn on usage credits to keep using Claude if you hit a plan limit.
    Buy more usage
    Monthly spend limit
    CA$0.00 of CA$149 this month
    Auto-reload off
    This week’s usage by product
    Claude Code
    99%
    """
    let credits = try ClaudeUsage.parse(page).credits
    #expect(credits.count == 2)
    #expect(credits[0].balance == "$250 of $250 left")
    #expect(credits[0].expiry == "Expires 12:59 AM PDT, November 5")
    #expect(credits[1].balanceLabel == "CA$0 · Off")
    #expect(credits[1].detail == "Monthly spend: CA$0.00 of CA$149 this month")
}

@Test func claudeUsesConfirmedSwitchStateForUsageCredits() throws {
    let page = "Current session\n0% used\nUsage credits\nCA$42.50\nMonthly spend limit\nCA$10 of CA$149 this month"
    #expect(try ClaudeUsage.parse(page, usageCreditsEnabled: true).credits[0].balanceLabel == "CA$42.50 · On")
    #expect(try ClaudeUsage.parse(page).credits[0].enabled == nil)
}

@Test func missingCreditsAreNotInventedOrReadFromOtherSections() throws {
    #expect(try ClaudeUsage.parse("Current session\n0% used").credits.isEmpty)
    let page = "Current session\n0% used\nCloud session credits\nLoading\nUsage credits\nLoading\nMonthly spend limit\nCA$25 of CA$149 this month"
    let credits = try ClaudeUsage.parse(page).credits
    #expect(credits.map(\.balance) == ["Balance unavailable", "Balance unavailable"])
    #expect(credits[1].enabled == nil)
}

@Test func codexUsesAuthoritativeResetCountAndEarliestAvailableExpiry() throws {
    let data = Data(#"{"rateLimits":{"primary":{"usedPercent":12}},"rateLimitResetCredits":{"availableCount":2,"credits":[{"status":"available","expiresAt":2000000000},{"status":"available","expiresAt":1900000000},{"status":"used","expiresAt":1800000000}]}}"#.utf8)
    let snapshot = try CodexUsage.decode(data, at: Date(timeIntervalSince1970: 1700000000))
    #expect(snapshot.resets == .available(count: 2, nextExpiry: Date(timeIntervalSince1970: 1900000000), expiryDescription: nil))
    #expect(snapshot.resets.label == "2 manual resets available")
}

@Test func codexDistinguishesNoResetsFromUnreportedResets() throws {
    let base = #"{"rateLimits":{"primary":{"usedPercent":12}}"#
    #expect(try CodexUsage.decode(Data((base + #", "rateLimitResetCredits":{"availableCount":0,"credits":[]}}"#).utf8)).resets == .none)
    #expect(try CodexUsage.decode(Data((base + #", "rateLimitResetCredits":null}"#).utf8)).resets == .unknown)
    #expect(try CodexUsage.decode(Data((base + "}").utf8)).resets == .unknown)
    #expect(try CodexUsage.decode(Data((base + #", "rateLimitResetCredits":{"availableCount":2,"credits":null}}"#).utf8)).resets == .available(count: 2, nextExpiry: nil, expiryDescription: nil))
}

@Test func claudeReadsConfirmedResetOfferAndExpiry() throws {
    let text = "Current session\n10% used\nLimit resets\n1 reset available\nExpires October 22, 3:00 AM\nReset for free\nUsage credits\nCA$0"
    let snapshot = try ClaudeUsage.parse(text)
    #expect(snapshot.resets == .available(count: 1, nextExpiry: nil, expiryDescription: "Expires October 22, 3:00 AM"))
    #expect(snapshot.resets.label == "1 manual reset available")
}

@Test func claudeDoesNotInventResetAvailabilityFromOtherSections() throws {
    let base = "Current session\n10% used\n"
    #expect(try ClaudeUsage.parse(base).resets == .unknown)
    #expect(try ClaudeUsage.parse(base + "Limit resets\nLoading\nUsage credits\nReset for free").resets == .unknown)
    #expect(try ClaudeUsage.parse(base + "Limit resets\nNo resets right now\nWhen you get one, it shows up here with its expiry date.").resets == .none)
}

@Test func codexUsageCreditsAreSeparateFromManualResets() throws {
    let snapshot = try CodexUsage.decode(Data(#"{"rateLimits":{"primary":{"usedPercent":5},"credits":{"hasCredits":false,"unlimited":false,"balance":"0"}},"rateLimitResetCredits":{"availableCount":2}}"#.utf8))
    #expect(snapshot.credits.first?.balance == "0 credits remaining")
    #expect(snapshot.resets.label == "2 manual resets available")
    let unlimited = try CodexUsage.decode(Data(#"{"rateLimits":{"primary":{"usedPercent":5},"credits":{"unlimited":true}}}"#.utf8))
    #expect(unlimited.credits.first?.balance == "Unlimited")
    let unknown = try CodexUsage.decode(Data(#"{"rateLimits":{"primary":{"usedPercent":5}}}"#.utf8))
    #expect(unknown.credits.first?.balance == "Balance unavailable")
}

@Test func codexListsEachAvailableResetInExpiryOrder() throws {
    let data = Data(#"{"rateLimits":{"primary":{"usedPercent":12}},"rateLimitResetCredits":{"availableCount":2,"credits":[{"id":"later","title":"Full reset","description":"Free reset","status":"available","expiresAt":2000000000},{"id":"earlier","status":"available","expiresAt":1900000000},{"id":"used","status":"used","expiresAt":1950000000},{"id":"expired","status":"available","expiresAt":1600000000}]}}"#.utf8)
    let snapshot = try CodexUsage.decode(data, at: Date(timeIntervalSince1970: 1700000000))
    #expect(snapshot.manualResets.map(\.id) == ["earlier", "later"])
    #expect(snapshot.manualResets.map(\.title) == ["Limit reset", "Full reset"])
    #expect(snapshot.manualResets[1].detail == "Free reset")
    #expect(snapshot.manualResets[0].expiresAt == Date(timeIntervalSince1970: 1900000000))
    let none = try CodexUsage.decode(Data(#"{"rateLimits":{"primary":{"usedPercent":12}},"rateLimitResetCredits":{"availableCount":0,"credits":[{"status":"available"}]}}"#.utf8))
    #expect(none.manualResets.isEmpty)
}

@Test func claudeReadsPlainPercentagesFromTheNewUsagePage() throws {
    let snapshot = try ClaudeUsage.parse("""
    Your usage
    Ultra
    On track. You should reach Saturday’s reset with room to spare.
    This week
    Resets Saturday 3:00 AM
    40%
    Claude Code
    9%
    Chats
    2%
    Cowork
    29%
    Fable
    Up to 50% of your weekly limit
    Resets Saturday 3:00 AM
    74% of Fable limit
    Limit resets
    No resets right now
    Usage credits
    CA$0
    Available for any task.
    Turn on usage credits to keep using Claude if you hit a plan limit.
    Monthly spend limit
    CA$0 of CA$149 this month
    """)
    #expect(snapshot.windows.map(\.title) == ["Weekly · all models", "Weekly · Fable"])
    #expect(snapshot.windows.map(\.usedPercent) == [40, 74])
    #expect(snapshot.windows.allSatisfy { $0.resetDescription == "Resets Saturday 3:00 AM" })
    #expect(snapshot.plan == "Ultra")
    #expect(snapshot.resets == .none)
    #expect(snapshot.credits.first(where: { $0.id == "usage" })?.balance == "CA$0")
}

@Test func claudeDoesNotUseProductContributionsOrFableAllowanceAsQuotaUsage() throws {
    let snapshot = try ClaudeUsage.parse("This week\nLoading\nClaude Code\n9%\nChats\n2%\nFable\nUp to 50% of your weekly limit\nLoading\nCurrent session\n10% used")
    #expect(snapshot.windows.map(\.title) == ["Current session"])
}
