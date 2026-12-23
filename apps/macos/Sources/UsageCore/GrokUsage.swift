import Foundation

/// Reads reported dashboard quotas only. Product breakdowns share the weekly pool.
public enum GrokUsage {
    private static let prefixRegex = try! NSRegularExpression(
        pattern: #"^(?:Next reset|Resets?|Reset date)\s*:?\s*"#,
        options: .caseInsensitive
    )
    private static let relativeRegex = try! NSRegularExpression(
        pattern: #"^in\s+(?:(\d{1,4})\s*d(?:ays?)?\s*)?(?:(\d{1,4})\s*h(?:rs?|ours?)?\s*)?(?:(\d{1,4})\s*m(?:in(?:utes?|s)?)?)?$"#,
        options: .caseInsensitive
    )
    private static let percentRegex = try! NSRegularExpression(
        pattern: #"^(\d+(?:\.\d+)?)\s*%\s*(used|remaining|left)?$"#,
        options: .caseInsensitive
    )
    private static let moneyRegex = try! NSRegularExpression(
        pattern: #"^(?:US\$|CA\$|\$)[\d,.]+(?:\s+(?:remaining|left))?$"#,
        options: .caseInsensitive
    )
    private static let resetLabelRegex: NSRegularExpression = {
        let iso = #"\d{4}-\d{2}-\d{2}(?:[T ]\d{2}:\d{2}(?::\d{2}(?:\.\d+)?)?(?:Z|[+-]\d{2}:?\d{2})?)?"#
        let time = #"(?:[1-9]|1[0-2])(?::[0-5]\d)?\s*(?:AM|PM)(?:\s+(?:[PMCE][DS]T|UTC|GMT))?"#
        let day = #"(?:Mon(?:day)?|Tue(?:sday)?|Wed(?:nesday)?|Thu(?:rsday)?|Fri(?:day)?|Sat(?:urday)?|Sun(?:day)?)"#
        let date = #"(?:Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?|May|Jun(?:e)?|Jul(?:y)?|Aug(?:ust)?|Sep(?:t(?:ember)?)?|Oct(?:ober)?|Nov(?:ember)?|Dec(?:ember)?)\s+(?:[1-9]|[12]\d|3[01])(?:,\s+\d{4})?"#
        let rel = #"in\s+\d{1,4}\s*(?:d(?:ays?)?|h(?:rs?|ours?)?|m(?:in(?:utes?|s)?)?)(?:\s+\d{1,3}\s*(?:h(?:rs?|ours?)?|m(?:in(?:utes?|s)?)?)){0,2}"#
        let stamp = "(?:\(iso)|\(rel)|\(time)(?:,\\s+\(date))?|(?:\(day),?\\s+)?\(date)(?:(?:,|\\s+at)?\\s+\(time))?|\(day),?(?:\\s+at)?\\s+\(time))"
        return try! NSRegularExpression(
            pattern: #"^(?:Next reset|Resets?|Reset date)\s*:?\s*(?:at\s+)?\#(stamp)$"#,
            options: .caseInsensitive
        )
    }()
    private static let planRegex = try! NSRegularExpression(
        pattern: #"^(Free|Basic|SuperGrok(?:\s+(?:Heavy|Pro))?|Grok(?:\s+(?:Free|Pro|Heavy|Business|Enterprise))?|X\s+Premium\+?|Premium\+?|Business|Enterprise)(?:\s+plan)?$"#,
        options: .caseInsensitive
    )

    private static func captures(_ regex: NSRegularExpression, in value: String) -> [String]? {
        let range = NSRange(value.startIndex..., in: value)
        guard let result = regex.firstMatch(in: value, range: range) else { return nil }
        return (1..<result.numberOfRanges).map {
            Range(result.range(at: $0), in: value).map { String(value[$0]) } ?? ""
        }
    }

    private static func matches(_ regex: NSRegularExpression, in value: String) -> Bool {
        let range = NSRange(value.startIndex..., in: value)
        return regex.firstMatch(in: value, range: range) != nil
    }

    public static func isUsagePage(_ url: URL?) -> Bool {
        guard let url, ProviderSecurity.secureHost(url) == "grok.com" else { return false }
        return url.path == "/dashboard/usage" || url.path == "/dashboard/usage/"
    }

    public static func resetDate(_ label: String, at now: Date) -> Date? {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let full = NSRange(trimmed.startIndex..., in: trimmed)
        let stripped = prefixRegex.stringByReplacingMatches(in: trimmed, range: full, withTemplate: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let clean = stripped.replacingOccurrences(of: " at ", with: " ", options: .caseInsensitive)
        if let iso = ISO8601DateFormatter().date(from: stripped) { return iso }
        if let match = captures(relativeRegex, in: clean), match.contains(where: { !$0.isEmpty }) {
            let amounts = (0..<3).map { match[$0].isEmpty ? 0.0 : (Double(match[$0]) ?? -1.0) }
            if amounts.allSatisfy({ $0 >= 0 && $0.isFinite }) {
                let seconds = amounts[0] * 86400 + amounts[1] * 3600 + amounts[2] * 60
                if seconds > 0, seconds <= 366 * 86400 { return now.addingTimeInterval(seconds) }
            }
        }
        for pattern in ["MMM d, yyyy h:mm a z", "MMM d, yyyy h:mm a", "MMMM d, yyyy h:mm a", "EEE, MMM d, yyyy h:mm a"] {
            let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = pattern
            if let date = formatter.date(from: clean) { return date }
        }
        return UsageWindow(id: "reset", title: "Weekly", usedPercent: 0, resetDescription: "Resets " + stripped).resetDate(readAt: now)
    }

    public static func parse(_ text: String, plan: String? = nil, now: Date = Date()) throws -> UsageSnapshot {
        let lines = text.components(separatedBy: .newlines).map {
            $0.replacingOccurrences(of: "\u{00a0}", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty }
        let headings = ["Weekly SuperGrok Limit", "Weekly usage", "Weekly limit", "Weekly allowance", "Grok Build Models", "Other Models", "Think limit", "Heavy limit", "DeepSearch limit"]
        var windows: [UsageWindow] = []
        var credits: [CreditSummary] = []
        for (index, line) in lines.enumerated() {
            if headings.contains(where: { line.caseInsensitiveCompare($0) == .orderedSame }) {
                let tailStart = index + 1
                let tailIndices = lines.indices.dropFirst(tailStart).prefix(6).prefix { pos in
                    let candidate = lines[pos]
                    return !headings.contains(where: { candidate.caseInsensitiveCompare($0) == .orderedSame })
                        && !["Chat", "Build", "API", "Imagine", "Voice"].contains(where: { candidate.caseInsensitiveCompare($0) == .orderedSame })
                        && !candidate.localizedCaseInsensitiveContains("credits")
                }
                guard let percentage = tailIndices.compactMap({ pos -> (Double, Bool)? in
                    guard let m = captures(percentRegex, in: lines[pos]), let number = Double(m[0]),
                          number.isFinite, (0...100).contains(number) else { return nil }
                    return (number, m[1].lowercased() == "remaining" || m[1].lowercased() == "left")
                }).first else { continue }
                let weekly = line.lowercased().contains("weekly")
                let id = weekly ? "grok-weekly" : "grok-" + line.lowercased().replacingOccurrences(of: " ", with: "-")
                guard !windows.contains(where: { $0.id == id }) else { continue }
                var candidateReset: String?
                for pos in tailIndices {
                    let entry = lines[pos]
                    let lower = entry.lowercased()
                    if lower.hasPrefix("reset") || lower.hasPrefix("next reset") {
                        if entry.hasSuffix(":"), lines.indices.contains(pos + 1) {
                            candidateReset = entry + " " + lines[pos + 1]
                        } else {
                            candidateReset = entry
                        }
                        break
                    }
                }
                let reset = candidateReset.flatMap { $0.utf8.count <= 80 && matches(resetLabelRegex, in: $0) ? $0 : nil }
                windows.append(UsageWindow(id: id, title: weekly ? "Grok · Weekly" : line, usedPercent: percentage.1 ? 100 - percentage.0 : percentage.0, resetsAt: reset.flatMap { resetDate($0, at: now) }, resetDescription: reset))
            }
            if ["Extra Usage Credits", "Additional usage credits", "Prepaid credit"].contains(where: { line.caseInsensitiveCompare($0) == .orderedSame }),
               let balance = lines.dropFirst(index + 1).prefix(3).first(where: { matches(moneyRegex, in: $0) }) {
                if credits.isEmpty { credits.append(CreditSummary(id: "grok-credits", title: line, balance: balance)) }
            }
        }
        guard !windows.isEmpty || !credits.isEmpty else { throw UsageError.unavailable("Open Connect Grok and sign in, then open the English Usage dashboard. No usage has been reported yet.") }
        let reportedPlan = plan.flatMap { value -> String? in
            let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, clean.utf8.count <= 48, matches(planRegex, in: clean) else { return nil }
            return clean
        }
        return UsageSnapshot(windows: windows, plan: reportedPlan, fetchedAt: now, credits: credits)
    }
}
