import Foundation

public struct UsageWindow: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let usedPercent: Double
    public let resetsAt: Date?
    public let resetDescription: String?

    public init(id: String, title: String, usedPercent: Double, resetsAt: Date? = nil, resetDescription: String? = nil) {
        self.id = id
        self.title = title
        self.usedPercent = min(100, max(0, usedPercent.isFinite ? usedPercent : 0))
        self.resetsAt = resetsAt
        self.resetDescription = resetDescription
    }

    public var remainingPercent: Double { 100 - usedPercent }
    public func hasReset(at date: Date) -> Bool { resetsAt.map { $0 <= date } ?? false }

    public func resetLabel(at date: Date) -> String {
        guard let resetsAt else { return resetDescription ?? "Reset time unavailable" }
        let seconds = resetsAt.timeIntervalSince(date)
        guard seconds > 0 else { return "Reset due · refresh to update" }
        let minutes = max(1, Int(ceil(seconds / 60)))
        if minutes >= 1440 { return "Resets in \(minutes / 1440)d \((minutes % 1440) / 60)h" }
        if minutes >= 60 { return "Resets in \(minutes / 60)h \(minutes % 60)m" }
        return "Resets in \(minutes)m"
    }
}

public enum ResetAvailability: Codable, Equatable, Sendable {
    case unknown
    case none
    case available(count: Int?, nextExpiry: Date?, expiryDescription: String?)

    public var label: String {
        switch self {
        case .unknown: return "Reset availability unknown"
        case .none: return "No manual resets available"
        case .available(let count, _, _):
            guard let count else { return "Manual reset available" }
            return "\(count) manual \(count == 1 ? "reset" : "resets") available"
        }
    }

    public var expiryLabel: String? {
        switch self {
        case .available(_, let expiry?, _):
            return "Next expires \(expiry.formatted(.dateTime.month(.abbreviated).day()))"
        case .available(_, nil, let description): return description
        default: return nil
        }
    }

    public var isAvailable: Bool {
        if case .available = self { return true }
        return false
    }
}

public struct CreditSummary: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let balance: String
    public let expiry: String?
    public let enabled: Bool?
    public let detail: String?

    public init(id: String, title: String, balance: String, expiry: String? = nil, enabled: Bool? = nil, detail: String? = nil) {
        self.id = id
        self.title = title
        self.balance = balance
        self.expiry = expiry
        self.enabled = enabled
        self.detail = detail
    }

    public var balanceLabel: String {
        guard id == "usage" else { return displayBalance }
        guard let enabled else { return "\(balance) · Status unknown" }
        return "\(balance) · \(enabled ? "On" : "Off")"
    }
}

public struct ManualReset: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let expiresAt: Date?
    public let detail: String?

    public init(id: String, title: String, expiresAt: Date? = nil, detail: String? = nil) {
        self.id = id
        self.title = title
        self.expiresAt = expiresAt
        self.detail = detail
    }
}

public struct UsageSnapshot: Codable, Equatable, Sendable {
    public let windows: [UsageWindow]
    public let plan: String?
    public let fetchedAt: Date
    public let resets: ResetAvailability
    public let credits: [CreditSummary]
    public let manualResets: [ManualReset]

    public init(windows: [UsageWindow], plan: String? = nil, fetchedAt: Date = Date(), resets: ResetAvailability = .unknown, credits: [CreditSummary] = [], manualResets: [ManualReset] = []) {
        self.windows = windows
        self.plan = plan
        self.fetchedAt = fetchedAt
        self.resets = resets
        self.credits = credits
        self.manualResets = manualResets
    }
}

public enum UsageError: LocalizedError {
    case unavailable(String)
    public var errorDescription: String? {
        switch self { case .unavailable(let message): return message }
    }
}
