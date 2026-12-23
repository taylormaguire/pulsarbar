import Foundation

public enum ClaudeUsage {
    private static let accountPlanRegex = try! NSRegularExpression(
        pattern: #"^[^·\n]+[·\n]\s*(Free|Pro|Ultra|Max(?:\s*\((?:5|20)[x×]\))?|Team|Enterprise)\s*$"#,
        options: .caseInsensitive
    )
    private static let upsellRegex = try! NSRegularExpression(
        pattern: #"\b(?:upgrade|switch|try|choose|compare|explore|learn|buy|subscribe)\b"#,
        options: .caseInsensitive
    )
    private static let percentageRegex = try! NSRegularExpression(
        pattern: #"(\d+(?:\.\d+)?)\s*%\s*(used|remaining|left)"#,
        options: .caseInsensitive
    )
    private static let plainPercentageRegex = try! NSRegularExpression(
        pattern: #"^(\d+(?:\.\d+)?)\s*%(?:\s+of\s+(?:the\s+)?Fable\s+limit)?$"#,
        options: .caseInsensitive
    )
    private static let resetCountRegex = try! NSRegularExpression(
        pattern: #"\b(\d+)\s+(?:manual\s+|limit\s+)?resets?\s+available\b"#,
        options: .caseInsensitive
    )

    public static func isUsagePage(_ url: URL?) -> Bool {
        guard let url, ProviderSecurity.secureHost(url) == "claude.ai" else { return false }
        let trimmedPath = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return trimmedPath == "settings/usage"
            || (trimmedPath != "settings" && !url.path.hasPrefix("/settings/") && url.fragment?.trimmingCharacters(in: CharacterSet(charactersIn: "/")) == "settings/usage")
    }

    public static func accountPlan(labels: [String]) -> String? {
        for label in labels {
            guard let match = accountPlanRegex.firstMatch(in: label, range: NSRange(label.startIndex..., in: label)),
                  let range = Range(match.range(at: 1), in: label) else { continue }
            let owner = String(label[..<range.lowerBound])
            guard upsellRegex.firstMatch(in: owner, range: NSRange(owner.startIndex..., in: owner)) == nil else { continue }
            return String(label[range])
        }
        return nil
    }

    public static func cliPlan(_ data: Data, matching email: String) -> String? {
        guard let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              value["loggedIn"] as? Bool == true, let identity = value["email"] as? String,
              identity.caseInsensitiveCompare(email) == .orderedSame else { return nil }
        if let tier = value["planTier"] as? String {
            if tier == "max_20x" { return "Max (20×)" }
            if tier == "max_5x" { return "Max (5×)" }
        }
        guard let plan = value["subscriptionType"] as? String, ["free", "pro", "max", "ultra", "team", "enterprise"].contains(plan.lowercased()) else { return nil }
        return plan.prefix(1).uppercased() + plan.dropFirst()
    }

    // Keep only recognized date/time fragments. Never retain the remainder of a
    // web page line, which may include unrelated text or account information.
    private static let time = #"\d{1,2}:\d{2}\s*(?:AM|PM)(?:\s+(?:UTC|GMT|[A-Z]{1,3}[SD]T))?"#
    private static let day = #"(?:Mon(?:day)?|Tue(?:sday)?|Wed(?:nesday)?|Thu(?:rsday)?|Fri(?:day)?|Sat(?:urday)?|Sun(?:day)?)"#
    private static let date = #"(?:Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?|May|Jun(?:e)?|Jul(?:y)?|Aug(?:ust)?|Sep(?:tember)?|Oct(?:ober)?|Nov(?:ember)?|Dec(?:ember)?)\s+\d{1,2}(?:,?\s+\d{4})?"#
    private static let duration = #"in\s+\d{1,3}\s*(?:days?|d|hours?|hrs?|h|minutes?|mins?|m)(?:\s+\d{1,2}\s*(?:hours?|hrs?|h|minutes?|mins?|m)){0,2}"#
    private static let resetPattern = #"\bResets\s+(?:\#(duration)|(?:\#(day),?\s+)?(?:at\s+)?\#(time)|\#(date)(?:,?\s+(?:at\s+)?\#(time))?)\b"#
    private static let expiryPattern = #"\bExpires\s+(?:\#(duration)|\#(time),?\s+\#(date)|\#(date)(?:,?\s+(?:at\s+)?\#(time))?)\b"#
    private static func dateFragment(_ pattern: String, in line: String) -> String? {
        guard line.utf8.count <= 500, let range = line.range(of: pattern, options: [.regularExpression, .caseInsensitive]) else { return nil }
        return String(line[range])
    }

    /// Reads the visible English Usage page. Unknown layouts fail instead of estimating a quota.
    public static func parse(_ text: String, at date: Date = Date(), usageCreditsEnabled: Bool? = nil) throws -> UsageSnapshot {
        let lines = text.components(separatedBy: .newlines).map {
            $0.replacingOccurrences(of: "\u{00a0}", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty }
        let labels: [String: String] = [
            "current session": "Current session",
            "this week": "Weekly · all models",
            "fable this week": "Weekly · Fable",
            "sonnet this week": "Weekly · Sonnet",
            "opus this week": "Weekly · Opus",
            "all models": "Weekly · all models",
            "sonnet only": "Weekly · Sonnet",
            "opus only": "Weekly · Opus",
            "fable only": "Weekly · Fable",
            "fable": "Weekly · Fable",
            "fable usage": "Weekly · Fable",
            "fable weekly": "Weekly · Fable",
            "fable weekly limit": "Weekly · Fable",
            "fable (weekly)": "Weekly · Fable",
            "weekly · fable": "Weekly · Fable",
        ]
        var windows: [UsageWindow] = []
        for (index, line) in lines.enumerated() {
            guard let title = labels[line.lowercased()] else { continue }
            let nextHeading = lines.indices.dropFirst(index + 1).first {
                labels[lines[$0].lowercased()] != nil
                    || ["usage credits", "extra usage", "limit resets", "cloud session credits", "this week’s usage by product", "this week's usage by product", "claude code", "chats", "cowork"].contains(lines[$0].lowercased())
            } ?? lines.count
            let end = nextHeading
            let sectionLines = lines[(index + 1)..<end]
            let reading = sectionLines.compactMap { entry -> Double? in
                let range = NSRange(entry.startIndex..., in: entry)
                if let match = percentageRegex.firstMatch(in: entry, range: range),
                   let valueRange = Range(match.range(at: 1), in: entry),
                   let kindRange = Range(match.range(at: 2), in: entry),
                   let value = Double(entry[valueRange]), value.isFinite, (0...100).contains(value) {
                    return entry[kindRange].lowercased() == "used" ? value : 100 - value
                }
                guard let match = plainPercentageRegex.firstMatch(in: entry, range: range),
                      let valueRange = Range(match.range(at: 1), in: entry),
                      let value = Double(entry[valueRange]), value.isFinite, (0...100).contains(value) else { return nil }
                return value
            }.first
            guard let used = reading else { continue }
            let reset = sectionLines.lazy.compactMap { dateFragment(resetPattern, in: $0) }.first
            let id = title == "Weekly · Fable" ? "fable this week" : line.lowercased()
            if !windows.contains(where: { $0.id == id }) {
                windows.append(UsageWindow(id: id, title: title, usedPercent: used, resetDescription: reset))
            }
        }
        guard !windows.isEmpty else {
            throw UsageError.unavailable("Connect Claude and open Settings → Usage. If already signed in, reload the page. English usage labels are required.")
        }
        let plan: String?
        if let heading = lines.firstIndex(where: { $0.lowercased() == "your usage" }) {
            let end = lines.indices.dropFirst(heading + 1).first { labels[lines[$0].lowercased()] != nil } ?? lines.count
            let planPattern = #"^(Free|Pro|Ultra|Max(?:\s*\((?:5|20)[x×]\))?|Team|Enterprise)(?:\s+plan)?$"#
            plan = lines[(heading + 1)..<end].first {
                $0.range(of: planPattern, options: [.regularExpression, .caseInsensitive]) != nil
            }
        } else {
            plan = nil
        }
        return UsageSnapshot(windows: windows, plan: plan, fetchedAt: date, resets: resetAvailability(in: lines), credits: creditSummaries(in: lines, usageCreditsEnabled: usageCreditsEnabled))
    }

    private static func creditSummaries(in lines: [String], usageCreditsEnabled: Bool?) -> [CreditSummary] {
        let boundaries = ["limit resets", "cloud session credits", "usage credits", "monthly spend limit", "this week’s usage by product", "this week's usage by product"]
        func section(_ heading: String) -> [String]? {
            guard let start = lines.firstIndex(where: { $0.lowercased() == heading }) else { return nil }
            let end = lines.indices.dropFirst(start + 1).first { boundaries.contains(lines[$0].lowercased()) } ?? lines.count
            return Array(lines[(start + 1)..<end])
        }
        func match(_ pattern: String, in text: String) -> String? {
            guard let range = text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) else { return nil }
            return String(text[range])
        }
        let money = #"(?:[A-Z]{2,3})?[$€£]\s?\d[\d,]*(?:\.\d{1,2})?"#
        var credits: [CreditSummary] = []
        if let cloud = section("cloud session credits") {
            let text = cloud.joined(separator: " ")
            let balance = match("\(money)\\s+of\\s+\(money)\\s+left", in: text) ?? "Balance unavailable"
            let expiry = cloud.lazy.compactMap { dateFragment(expiryPattern, in: $0) }.first
            credits.append(CreditSummary(id: "cloud", title: "Cloud session credits", balance: balance, expiry: expiry))
        }
        if let usage = section("usage credits") {
            let text = usage.joined(separator: " ")
            let balance = match(money, in: text) ?? "Balance unavailable"
            let enabled = usageCreditsEnabled ?? (text.lowercased().contains("turn on usage credits") ? false : nil)
            let spend = section("monthly spend limit")?.joined(separator: " ")
            let detail = spend.flatMap { match("\(money)\\s+of\\s+\(money)\\s+this month", in: $0) }
            credits.append(CreditSummary(id: "usage", title: "Usage credits", balance: balance, enabled: enabled, detail: detail.map { "Monthly spend: \($0)" }))
        }
        return credits
    }

    private static func resetAvailability(in lines: [String]) -> ResetAvailability {
        guard let heading = lines.firstIndex(where: { ["limit resets", "resets"].contains($0.lowercased()) }) else { return .unknown }
        let boundaries = ["cloud session credits", "usage credits", "extra usage", "monthly spend limit", "this week’s usage by product", "this week's usage by product"]
        let end = lines.indices.dropFirst(heading + 1).first { boundaries.contains(lines[$0].lowercased()) } ?? lines.count
        let sectionLines = lines[(heading + 1)..<end]
        let section = sectionLines.joined(separator: " ").lowercased()
        if section.contains("no resets right now") || section.contains("no resets available") || section.contains("no manual resets available") {
            return .none
        }
        guard section.contains("reset for free") || section.contains("reset available") || section.contains("resets available") else { return .unknown }
        let match = resetCountRegex.firstMatch(in: section, range: NSRange(section.startIndex..., in: section))
        let count = match.flatMap { Range($0.range(at: 1), in: section) }.flatMap { Int(section[$0]) }
        if count == 0 { return .none }
        let expiry = sectionLines.lazy.compactMap { dateFragment(expiryPattern, in: $0) }.first
        return .available(count: count, nextExpiry: nil, expiryDescription: expiry)
    }
}

/// A usage page can hydrate limits and balances separately. Wait for Fable and
/// stable content, while allowing partial readings to be displayed immediately.
public struct ClaudeReadingState {
    public private(set) var latest: UsageSnapshot?
    public private(set) var stableReadings = 0
    public init() {}
    @discardableResult public mutating func observe(_ snapshot: UsageSnapshot) -> Bool {
        let same = latest.map {
            $0.windows == snapshot.windows && $0.plan == snapshot.plan && $0.credits == snapshot.credits
                && $0.resets == snapshot.resets && $0.manualResets == snapshot.manualResets
        } ?? false
        stableReadings = same ? stableReadings + 1 : 0
        if !same { latest = snapshot }
        return !same
    }
    public var isComplete: Bool {
        guard let latest else { return false }
        return stableReadings >= 2 && latest.windows.contains { $0.title == "Weekly · Fable" }
            && latest.credits.allSatisfy { $0.balance != "Balance unavailable" && ($0.id != "usage" || $0.enabled != nil) }
    }
}
