import Foundation

public struct UsagePace: Equatable, Sendable {
    public let expectedLeft: Double
    public let pointsAhead: Double
    public let projectedRunOut: Date?
    public let estimatedRunOut: Date?
    public let elapsedPercent: Double
    public let deltaPoints: Int
}

private enum UsagePresentationRegex {
    static let windowLength = try! NSRegularExpression(pattern: #"(\d+)-(hour|day|minute)"#, options: .caseInsensitive)
    static let relativeReset = try! NSRegularExpression(
        pattern: #"^in\s+(?:(\d{1,4})\s*d(?:ays?)?\s*)?(?:(\d{1,4})\s*h(?:rs?|ours?)?\s*)?(?:(\d{1,4})\s*m(?:in(?:utes?|s)?)?)?$"#,
        options: .caseInsensitive
    )
    static let weekdayReset = try! NSRegularExpression(
        pattern: #"^(sun(?:day)?|mon(?:day)?|tue(?:sday)?|wed(?:nesday)?|thu(?:rsday)?|fri(?:day)?|sat(?:urday)?),?\s+(?:at\s+)?(\d{1,2})(?::(\d{2}))?\s*(AM|PM)(?:\s+([PMCE][DS]T|UTC|GMT))?$"#,
        options: .caseInsensitive
    )
    static let timeOnlyReset = try! NSRegularExpression(
        pattern: #"^(?:at\s+)?(\d{1,2})(?::(\d{2}))?\s*(AM|PM)(?:\s+([PMCE][DS]T|UTC|GMT))?$"#,
        options: .caseInsensitive
    )
    static let resetPrefix = try! NSRegularExpression(pattern: #"^Resets?\s+"#, options: .caseInsensitive)
    static let bareHour = try! NSRegularExpression(pattern: #"\b([1-9]|1[0-2])\s*(AM|PM)\b"#, options: .caseInsensitive)
    static let explicitYear = try! NSRegularExpression(pattern: #"\b\d{4}\b"#)

    static func timeZone(for abbrev: String) -> TimeZone? {
        switch abbrev.uppercased() {
        case "UTC", "GMT": return TimeZone(secondsFromGMT: 0)
        case "EDT": return TimeZone(secondsFromGMT: -4 * 3600)
        case "EST", "CDT": return TimeZone(secondsFromGMT: -5 * 3600)
        case "CST", "MDT": return TimeZone(secondsFromGMT: -6 * 3600)
        case "MST", "PDT": return TimeZone(secondsFromGMT: -7 * 3600)
        case "PST": return TimeZone(secondsFromGMT: -8 * 3600)
        default: return nil
        }
    }
}

public extension UsageWindow {
    var windowLength: TimeInterval? {
        if isWeekly { return 7 * 86400 }
        guard let match = UsagePresentationRegex.windowLength.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)),
              let number = Range(match.range(at: 1), in: title), let unit = Range(match.range(at: 2), in: title),
              let count = Double(title[number]), count.isFinite else { return nil }
        return count * (title[unit].lowercased() == "day" ? 86400 : title[unit].lowercased() == "hour" ? 3600 : 60)
    }
    var isWeekly: Bool { title.localizedCaseInsensitiveContains("weekly") }

    /// Claude and Grok report relative durations, local weekdays, or month-day dates.
    /// Resolve against the reading date so an overdue reading never silently moves into next week.
    func resetDate(readAt date: Date, calendar: Calendar = .current) -> Date? {
        if let resetsAt { return resetsAt }
        guard let resetDescription else { return nil }
        let trimmed = resetDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = UsagePresentationRegex.resetPrefix
            .stringByReplacingMatches(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed), withTemplate: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let textRange = NSRange(text.startIndex..., in: text)

        if let match = UsagePresentationRegex.relativeReset.firstMatch(in: text, range: textRange) {
            let parts = (1...3).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
            if parts.contains(where: { !$0.isEmpty }) {
                let values = parts.map { $0.isEmpty ? 0.0 : (Double($0) ?? -1.0) }
                if values.allSatisfy({ $0 >= 0 && $0.isFinite }) {
                    let seconds = values[0] * 86400 + values[1] * 3600 + values[2] * 60
                    if seconds > 0, seconds <= 366 * 86400 { return date.addingTimeInterval(seconds) }
                }
            }
        }

        if let match = UsagePresentationRegex.timeOnlyReset.firstMatch(in: text, range: textRange),
           let hourRange = Range(match.range(at: 1), in: text),
           let ampmRange = Range(match.range(at: 3), in: text),
           let rawHour = Int(text[hourRange]), (1...12).contains(rawHour) {
            let minute = Range(match.range(at: 2), in: text).flatMap { Int(text[$0]) } ?? 0
            guard (0..<60).contains(minute) else { return nil }
            let hour = (rawHour % 12) + (text[ampmRange].uppercased() == "PM" ? 12 : 0)
            var cal = calendar
            if let tzRange = Range(match.range(at: 4), in: text),
               let tz = UsagePresentationRegex.timeZone(for: String(text[tzRange])) {
                cal.timeZone = tz
            }
            return cal.nextDate(after: date, matching: DateComponents(hour: hour, minute: minute), matchingPolicy: .nextTime)
        }

        if let match = UsagePresentationRegex.weekdayReset.firstMatch(in: text, range: textRange),
           let dayRange = Range(match.range(at: 1), in: text),
           let hourRange = Range(match.range(at: 2), in: text),
           let ampmRange = Range(match.range(at: 4), in: text),
           let rawHour = Int(text[hourRange]), (1...12).contains(rawHour) {
            let minute = Range(match.range(at: 3), in: text).flatMap { Int(text[$0]) } ?? 0
            guard (0..<60).contains(minute) else { return nil }
            let weekdayIndex: Int?
            switch text[dayRange].lowercased().prefix(3) {
            case "sun": weekdayIndex = 1
            case "mon": weekdayIndex = 2
            case "tue": weekdayIndex = 3
            case "wed": weekdayIndex = 4
            case "thu": weekdayIndex = 5
            case "fri": weekdayIndex = 6
            case "sat": weekdayIndex = 7
            default: weekdayIndex = nil
            }
            guard let weekday = weekdayIndex else { return nil }
            let hour = (rawHour % 12) + (text[ampmRange].uppercased() == "PM" ? 12 : 0)
            var cal = calendar
            if let tzRange = Range(match.range(at: 5), in: text),
               let tz = UsagePresentationRegex.timeZone(for: String(text[tzRange])) {
                cal.timeZone = tz
            }
            return cal.nextDate(after: date, matching: DateComponents(hour: hour, minute: minute, weekday: weekday), matchingPolicy: .nextTime)
        }

        let normalized = UsagePresentationRegex.bareHour
            .stringByReplacingMatches(in: text, range: textRange, withTemplate: "$1:00 $2")
            .replacingOccurrences(of: " at ", with: " ", options: .caseInsensitive)
            .replacingOccurrences(of: "Sept ", with: "Sep ")
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone

        if UsagePresentationRegex.explicitYear.firstMatch(in: normalized, range: NSRange(normalized.startIndex..., in: normalized)) != nil {
            for format in [
                "MMM d, yyyy h:mm a z", "MMMM d, yyyy h:mm a z",
                "MMM d, yyyy h:mm a", "MMMM d, yyyy h:mm a",
                "MMM d, yyyy, h:mm a", "MMMM d, yyyy, h:mm a",
                "EEE, MMM d, yyyy h:mm a", "EEE, MMMM d, yyyy h:mm a",
            ] {
                formatter.dateFormat = format
                if let parsed = formatter.date(from: normalized) { return parsed }
            }
        }

        let year = calendar.component(.year, from: date)
        for format in [
            "yyyy MMM d, h:mm a z", "yyyy MMMM d, h:mm a z",
            "yyyy MMM d h:mm a z", "yyyy MMMM d h:mm a z",
            "yyyy MMM d, h:mm a", "yyyy MMMM d, h:mm a",
            "yyyy MMM d h:mm a", "yyyy MMMM d h:mm a",
            "yyyy EEE, MMM d, h:mm a", "yyyy EEE, MMM d h:mm a",
            "yyyy EEE, MMMM d, h:mm a", "yyyy EEE, MMMM d h:mm a",
        ] {
            formatter.dateFormat = format
            if let parsed = formatter.date(from: "\(year) \(normalized)") {
                if parsed < date.addingTimeInterval(-86400),
                   let nextYear = formatter.date(from: "\(year + 1) \(normalized)") {
                    return nextYear
                }
                return parsed
            }
        }
        return nil
    }

    func pace(at date: Date, readAt reading: Date, calendar: Calendar = .current) -> UsagePace? {
        guard let length = windowLength, let reset = resetDate(readAt: reading, calendar: calendar) else { return nil }
        let start = reset.addingTimeInterval(-length)
        let elapsed = date.timeIntervalSince(start)
        guard elapsed >= 0, elapsed < length else { return nil }
        let expected = 1 - elapsed / length
        let ahead = expected * 100 - remainingPercent
        let used = usedPercent / 100
        let projection = used > 0 && elapsed > 0 ? start.addingTimeInterval(elapsed / used) : nil
        return UsagePace(expectedLeft: expected, pointsAhead: max(0, ahead),
                         projectedRunOut: ahead > 5 && projection.map({ $0 < reset }) == true ? projection : nil,
                         estimatedRunOut: projection, elapsedPercent: elapsed / length * 100,
                         deltaPoints: Int((usedPercent - elapsed / length * 100).rounded()))
    }
}

public extension ResetAvailability {
    var availabilityValue: String {
        switch self {
        case .unknown: return "Availability unknown"
        case .none: return "None available"
        case .available(let count, _, _): return count.map { "\($0) available" } ?? "Available"
        }
    }
}

public extension CreditSummary {
    var displayBalance: String {
        if id == "codex-credits", let range = balance.range(of: " credits remaining"),
           let value = Decimal(string: String(balance[..<range.lowerBound]), locale: Locale(identifier: "en_US_POSIX")) {
            return "\(NSDecimalNumber(decimal: value).stringValue) credits remaining"
        }
        return balance.hasSuffix(" left") ? String(balance.dropLast(5)) : balance
    }

    func expiryDate(readAt date: Date, calendar: Calendar = .current) -> Date? {
        guard let expiry else { return nil }
        let text = expiry.replacingOccurrences(of: "Expires ", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        if UsagePresentationRegex.explicitYear.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil {
            for format in [
                "h:mm a z, MMMM d, yyyy", "h:mm a z, MMM d, yyyy",
                "MMMM d, yyyy h:mm a z", "MMM d, yyyy h:mm a z",
                "MMMM d, yyyy h:mm a", "MMM d, yyyy h:mm a",
            ] {
                formatter.dateFormat = format
                if let parsed = formatter.date(from: text) { return parsed }
            }
        }
        let year = calendar.component(.year, from: date)
        for format in ["h:mm a z, MMMM d yyyy", "h:mm a z, MMM d yyyy", "MMM d, h:mm a z yyyy", "MMMM d, h:mm a yyyy", "MMM d, h:mm a yyyy"] {
            formatter.dateFormat = format
            if let parsed = formatter.date(from: "\(text) \(year)") {
                // Only roll to next year across a New Year boundary (> 60 days behind), not for recently expired credits.
                if parsed < date.addingTimeInterval(-60 * 86400),
                   let nextYear = formatter.date(from: "\(text) \(year + 1)") {
                    return nextYear
                }
                return parsed
            }
        }
        return nil
    }
}

public enum UsageCountdown {
    public static func label(until date: Date, at now: Date) -> String {
        let seconds = date.timeIntervalSince(now)
        guard seconds > 0 else { return "due now" }
        let minutes = max(1, Int(ceil(seconds / 60)))
        if minutes >= 1440 { return "in \(minutes / 1440)d \((minutes % 1440) / 60)h" }
        if minutes >= 60 { return "in \(minutes / 60)h \(minutes % 60)m" }
        return "in \(minutes)m"
    }

    public static func days(until date: Date, at now: Date) -> String {
        let days = Int(date.timeIntervalSince(now) / 86400)
        if date <= now { return "expired" }
        return days > 0 ? "in \(days) \(days == 1 ? "day" : "days")" : UsageCountdown.label(until: date, at: now)
    }
}

public enum UsageMeterDisplay: Sendable {
    case remaining, used

    public var label: String { self == .remaining ? "left" : "used" }
    public func percentage(for window: UsageWindow) -> Double {
        self == .remaining ? window.remainingPercent : window.usedPercent
    }
    public func pacePosition(expectedLeft: Double) -> Double {
        self == .remaining ? expectedLeft : 1 - expectedLeft
    }
}
