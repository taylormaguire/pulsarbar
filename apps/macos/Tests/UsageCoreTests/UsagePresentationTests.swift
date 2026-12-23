import Foundation
import Testing
@testable import UsageCore

private func utcCalendar() -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar
}

@Test func weeklyPaceProjectsOnlyWhenMoreThanFivePointsAhead() {
    let reset = Date(timeIntervalSince1970: 2_000_000_000)
    let now = reset.addingTimeInterval(-5 * 86400)
    let reading = now.addingTimeInterval(-30)
    let ahead = UsageWindow(id: "weekly", title: "Weekly", usedPercent: 64, resetsAt: reset)
    let pace = ahead.pace(at: now, readAt: reading)
    #expect(abs((pace?.expectedLeft ?? 0) - 5.0 / 7) < 0.0001)
    #expect(abs((pace?.pointsAhead ?? 0) - (100 * 5.0 / 7 - 36)) < 0.0001)
    #expect(pace?.projectedRunOut.map { $0 > now && $0 < reset } == true)
    #expect(UsageWindow(id: "steady", title: "Weekly", usedPercent: 30, resetsAt: reset).pace(at: now, readAt: reading)?.projectedRunOut == nil)
    #expect(UsageWindow(id: "unused", title: "Weekly", usedPercent: 0, resetsAt: reset).pace(at: now, readAt: reading)?.projectedRunOut == nil)
    #expect(ahead.pace(at: reset, readAt: reading) == nil)
    #expect(ahead.pace(at: reset.addingTimeInterval(-8 * 86400), readAt: reading) == nil)
    #expect(UsageWindow(id: "session", title: "Current session", usedPercent: 90, resetsAt: reset).pace(at: now, readAt: reading) == nil)
}

@Test func claudeTextResetUsesReadingDateAndDoesNotRollForwardOnRefresh() {
    let formatter = ISO8601DateFormatter()
    let reading = formatter.date(from: "2026-10-05T12:00:00Z")!
    let expected = formatter.date(from: "2026-10-10T03:00:00Z")!
    let window = UsageWindow(id: "weekly", title: "Weekly", usedPercent: 64, resetDescription: "Resets Saturday 3:00 AM")
    #expect(window.resetDate(readAt: reading, calendar: utcCalendar()) == expected)
    #expect(UsageWindow(id: "session", title: "Current session", usedPercent: 0, resetDescription: "Resets at 11:50 PM").resetDate(readAt: reading, calendar: utcCalendar()) == formatter.date(from: "2026-10-05T23:50:00Z"))
    #expect(window.pace(at: expected.addingTimeInterval(1), readAt: reading, calendar: utcCalendar()) == nil)
    #expect(UsageWindow(id: "nil", title: "Weekly", usedPercent: 0).resetDate(readAt: reading) == nil)
    #expect(UsageWindow(id: "bad", title: "Weekly", usedPercent: 0, resetDescription: "Resets someday").resetDate(readAt: reading) == nil)
}

@Test func creditExpiryAndCountdownPreserveMoneyAndTimezone() {
    let formatter = ISO8601DateFormatter()
    let reading = formatter.date(from: "2026-10-05T12:00:00Z")!
    let credit = CreditSummary(id: "cloud", title: "Cloud session credits", balance: "$250 of $250 left", expiry: "Expires 12:59 AM PDT, November 5")
    #expect(credit.displayBalance == "$250 of $250")
    #expect(credit.expiryDate(readAt: reading, calendar: utcCalendar()) == formatter.date(from: "2026-11-05T07:59:00Z")!)
    #expect(UsageCountdown.label(until: reading.addingTimeInterval(3 * 86400 + 17 * 3600), at: reading) == "in 3d 17h")
    #expect(UsageCountdown.days(until: reading.addingTimeInterval(16 * 86400), at: reading) == "in 16 days")
    #expect(UsageCountdown.label(until: reading, at: reading) == "due now")
}

@Test func meterDisplayInvertsValuesAndPaceWithoutChangingQuota() {
    let window = UsageWindow(id: "weekly", title: "Weekly", usedPercent: 64)
    #expect(UsageMeterDisplay.remaining.percentage(for: window) == 36)
    #expect(UsageMeterDisplay.used.percentage(for: window) == 64)
    #expect(UsageMeterDisplay.remaining.label == "left")
    #expect(UsageMeterDisplay.used.label == "used")
    #expect(UsageMeterDisplay.remaining.pacePosition(expectedLeft: 0.75) == 0.75)
    #expect(UsageMeterDisplay.used.pacePosition(expectedLeft: 0.75) == 0.25)
    #expect(window.remainingPercent == 36)
}

@Test func codexBalancesUsePlainNumbersAndKeepCurrenciesSeparate() {
    let zero = CreditSummary(id: "codex-credits", title: "Codex usage credits", balance: "0E-10 credits remaining")
    #expect(zero.displayBalance == "0 credits remaining")
    #expect(zero.balanceLabel == "0 credits remaining")
    #expect(CreditSummary(id: "codex-credits", title: "Credits", balance: "1.2500E+1 credits remaining").displayBalance == "12.5 credits remaining")
    #expect(CreditSummary(id: "usage", title: "Usage credits", balance: "CA$0", enabled: false).balanceLabel == "CA$0 · Off")
}

@Test func claudeResetDatesSupportRelativeAbbreviatedWeekdayAndYearRollover() {
    let formatter = ISO8601DateFormatter()
    let dec = formatter.date(from: "2026-12-28T18:00:00Z")!
    let rel = UsageWindow(id: "s", title: "5-hour session", usedPercent: 20, resetDescription: "Resets in 3 hr 15 min")
    #expect(rel.resetDate(readAt: dec, calendar: utcCalendar()) == dec.addingTimeInterval(3 * 3600 + 15 * 60))

    let abbr = UsageWindow(id: "w", title: "Weekly", usedPercent: 20, resetDescription: "Resets Fri 2:00 PM")
    #expect(abbr.resetDate(readAt: dec, calendar: utcCalendar()) == formatter.date(from: "2027-01-01T14:00:00Z")!)

    let jan = UsageWindow(id: "m", title: "Weekly", usedPercent: 20, resetDescription: "Resets Jan 3 at 3:00 AM")
    #expect(jan.resetDate(readAt: dec, calendar: utcCalendar()) == formatter.date(from: "2027-01-03T03:00:00Z")!)
}
