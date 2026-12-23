import Foundation

public struct AmpAllowance: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let remaining: Double
    public let total: Double
    public let unit: String
    public var usedPercent: Double { min(100, max(0, (1 - remaining / total) * 100)) }
    public var balance: String { "\(format(remaining)) of \(format(total))" }
    private func format(_ value: Double) -> String {
        unit == "USD" ? value.formatted(.currency(code: "USD").locale(Locale(identifier: "en_US"))) : "\(value.formatted(.number.precision(.fractionLength(0...1))))h"
    }
}

public struct AmpBalance: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let amountUSD: Double
    public var isPersonal: Bool { id == "individual" }
    public var scopeName: String { isPersonal ? "Personal" : title.replacingOccurrences(of: "Workspace · ", with: "") }
    public var creditTitle: String { isPersonal ? "Personal credits" : "Workspace credits" }
    public var formatted: String { amountUSD.formatted(.currency(code: "USD").locale(Locale(identifier: "en_US"))) }
}

public struct AmpSnapshot: Codable, Equatable, Sendable {
    public let email: String?
    public let plan: String?
    public let fetchedAt: Date
    public let allowances: [AmpAllowance]
    public let balances: [AmpBalance]
    public let periodStart: Date?
    public let periodEnd: Date?
    public var renewalLabel: String? {
        guard let periodEnd else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "MMM d"
        return "Renews \(formatter.string(from: periodEnd)) · date only"
    }
    public var usage: UsageSnapshot {
        UsageSnapshot(windows: allowances.map {
            UsageWindow(id: $0.id, title: $0.title, usedPercent: $0.usedPercent,
                        resetDescription: renewalLabel)
        }, plan: plan, fetchedAt: fetchedAt, credits: balances.map {
            CreditSummary(id: $0.id, title: $0.title, balance: $0.formatted)
        })
    }
}

public struct AmpWeekReport: Identifiable, Codable, Equatable, Sendable {
    public var id: String { "\(accountID?.uuidString ?? "primary").\(start.timeIntervalSince1970)" }
    public var accountID: UUID?
    public let start: Date
    public let end: Date
    public let retrievedAt: Date
    public let recordedCostUSD: Double?
    public let tokens: Int64?
    public let includedOrbHours: Double?
    public let orbRuntimeHours: Double?
    public init(start: Date, end: Date, retrievedAt: Date, recordedCostUSD: Double?, tokens: Int64?,
                includedOrbHours: Double?, orbRuntimeHours: Double?) {
        self.start = start
        self.end = end
        self.retrievedAt = retrievedAt
        self.recordedCostUSD = recordedCostUSD
        self.tokens = tokens
        self.includedOrbHours = includedOrbHours
        self.orbRuntimeHours = orbRuntimeHours
    }
}

public enum AmpUsage {
    private static let number = #"([0-9][0-9,]*(?:\.[0-9]+)?)"#
    private static let ansiRegex = try! NSRegularExpression(pattern: #"\x1B\[[0-9;]*[A-Za-z]"#)
    private static let agentRegex = try! NSRegularExpression(pattern: "agent usage \\$\(number) of \\$\(number) remaining", options: [.caseInsensitive, .anchorsMatchLines])
    private static let orbRegex = try! NSRegularExpression(pattern: "orb usage \(number)h of \(number)h", options: [.caseInsensitive, .anchorsMatchLines])
    private static let freeRegex = try! NSRegularExpression(pattern: "^(?:Amp )?Free:\\s*\\$\(number)(?:\\s*/\\s*\\$|\\s+of\\s+\\$)\(number) remaining", options: [.caseInsensitive, .anchorsMatchLines])
    private static let personalRegex = try! NSRegularExpression(pattern: "^Individual credits:\\s*\\$\(number) remaining", options: [.caseInsensitive, .anchorsMatchLines])
    private static let workspaceRegex = try! NSRegularExpression(pattern: "^Workspace (.+?):\\s*\\$\(number) remaining", options: [.caseInsensitive, .anchorsMatchLines])
    private static let planRegex = try! NSRegularExpression(pattern: "^Amp (.+?) Tier:", options: [.caseInsensitive, .anchorsMatchLines])
    private static let periodRegex = try! NSRegularExpression(pattern: #"period (\d{4}-\d{2}-\d{2}) to (\d{4}-\d{2}-\d{2})"#, options: [.caseInsensitive, .anchorsMatchLines])
    private static let emailRegex = try! NSRegularExpression(pattern: #"^Signed in as ([^\s]+@[^\s]+)"#, options: [.caseInsensitive, .anchorsMatchLines])
    private static let rangeRegex = try! NSRegularExpression(pattern: #"^Range: (\S+) to (\S+) \(end exclusive\)"#, options: [.caseInsensitive, .anchorsMatchLines])
    private static let costRegex = try! NSRegularExpression(pattern: "^Total recorded cost:\\s*\\$\(number)", options: [.caseInsensitive, .anchorsMatchLines])
    private static let tokensRegex = try! NSRegularExpression(pattern: #"^Total tokens:\s*([0-9,]+)"#, options: [.caseInsensitive, .anchorsMatchLines])
    private static let hoursRegex = try! NSRegularExpression(pattern: "^Included orb hours used:\\s*\(number)h", options: [.caseInsensitive, .anchorsMatchLines])
    private static let runtimeRegex = try! NSRegularExpression(pattern: #"^Total Orb runtime:.*\(([0-9,]+) ms\)"#, options: [.caseInsensitive, .anchorsMatchLines])

    private static func captures(_ regex: NSRegularExpression, in text: String) -> [String]? {
        guard let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
        }
    }
    private static func numeric(_ text: String) -> Double? {
        guard let value = Double(text.replacingOccurrences(of: ",", with: "")), value.isFinite else { return nil }
        return value
    }
    private static func clean(_ text: String) -> String {
        let range = NSRange(text.startIndex..., in: text)
        return ansiRegex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
            .replacingOccurrences(of: "**", with: "")
    }

    public static func parse(_ output: String, at date: Date = Date()) throws -> AmpSnapshot {
        let text = clean(output)
        var allowances: [AmpAllowance] = []
        func add(_ id: String, _ title: String, _ unit: String, _ matches: [String]?) throws {
            guard let matches else { return }
            guard let remaining = numeric(matches[0]), let total = numeric(matches[1]),
                  total > 0, remaining >= 0, remaining <= total else {
                throw UsageError.unavailable("AMP returned an invalid allowance. Open AMP usage and refresh.")
            }
            allowances.append(AmpAllowance(id: id, title: title, remaining: remaining, total: total, unit: unit))
        }
        try add("agent", "Agent usage", "USD", captures(agentRegex, in: text))
        try add("orbs", "Orb hours", "hours", captures(orbRegex, in: text))
        try add("free", "Free allowance", "USD", captures(freeRegex, in: text))
        var balances: [AmpBalance] = []
        for line in text.components(separatedBy: .newlines) {
            if let match = captures(personalRegex, in: line), let amount = numeric(match[0]) {
                balances.append(AmpBalance(id: "individual", title: "Individual credits", amountUSD: amount))
            } else if let match = captures(workspaceRegex, in: line), let amount = numeric(match[1]) {
                balances.append(AmpBalance(id: "workspace-\(match[0])", title: "Workspace · \(match[0])", amountUSD: amount))
            }
        }
        guard !allowances.isEmpty || !balances.isEmpty else {
            throw UsageError.unavailable("AMP usage is unavailable. Run amp login, then refresh. No recognized allowance or credit balance was returned.")
        }
        let plan = captures(planRegex, in: text)?.first
        let period = captures(periodRegex, in: text)
        func dateOnly(_ value: String) -> Date? { ISO8601DateFormatter().date(from: value + "T00:00:00Z") }
        return AmpSnapshot(email: captures(emailRegex, in: text)?.first, plan: plan, fetchedAt: date, allowances: allowances, balances: balances,
                           periodStart: period.flatMap { dateOnly($0[0]) }, periodEnd: period.flatMap { dateOnly($0[1]) })
    }

    public static func parseWeek(_ output: String, start: Date, end: Date, at date: Date = Date()) throws -> AmpWeekReport {
        let text = clean(output)
        guard let range = captures(rangeRegex, in: text) else {
            throw UsageError.unavailable("AMP did not confirm the requested history date range.")
        }
        func timestamp(_ value: String) -> Date? {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return formatter.date(from: value) ?? ISO8601DateFormatter().date(from: value)
        }
        guard let actualStart = timestamp(range[0]), let actualEnd = timestamp(range[1]),
              abs(actualStart.timeIntervalSince(start)) < 1, abs(actualEnd.timeIntervalSince(end)) < 1 else {
            throw UsageError.unavailable("AMP returned a different date range. History was not saved.")
        }
        let cost = captures(costRegex, in: text).flatMap { numeric($0[0]) }
        let tokens = captures(tokensRegex, in: text).flatMap { Int64($0[0].replacingOccurrences(of: ",", with: "")) }
        let hours = captures(hoursRegex, in: text).flatMap { numeric($0[0]) }
        let runtime = captures(runtimeRegex, in: text).flatMap { numeric($0[0]) }.map { $0 / 3_600_000 }
        guard cost != nil || tokens != nil else { throw UsageError.unavailable("AMP history did not contain recorded cost or tokens.") }
        return AmpWeekReport(start: start, end: end, retrievedAt: date, recordedCostUSD: cost, tokens: tokens,
                             includedOrbHours: hours, orbRuntimeHours: runtime)
    }
}
