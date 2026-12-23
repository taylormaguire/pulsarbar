import Foundation

public struct OpenRouterCreditSnapshot: Codable, Equatable, Sendable {
    public let label: String?
    public let limitUSD: Double?
    public let remainingUSD: Double?
    public let usageTotalUSD: Double
    public let usageDailyUSD: Double?
    public let usageWeeklyUSD: Double?
    public let usageMonthlyUSD: Double?
    public let isFreeTier: Bool
    public let fetchedAt: Date

    public var usedPercent: Double? {
        guard let limitUSD, limitUSD > 0 else { return nil }
        let used: Double
        if let remainingUSD {
            used = max(0, limitUSD - remainingUSD)
        } else {
            used = max(0, usageTotalUSD)
        }
        return min(100, max(0, (used / limitUSD) * 100.0))
    }

    public init(label: String? = nil, limitUSD: Double? = nil, remainingUSD: Double? = nil,
                usageTotalUSD: Double, usageDailyUSD: Double? = nil, usageWeeklyUSD: Double? = nil,
                usageMonthlyUSD: Double? = nil, isFreeTier: Bool = false, fetchedAt: Date = Date()) {
        self.label = label
        self.limitUSD = limitUSD
        self.remainingUSD = remainingUSD
        self.usageTotalUSD = usageTotalUSD
        self.usageDailyUSD = usageDailyUSD
        self.usageWeeklyUSD = usageWeeklyUSD
        self.usageMonthlyUSD = usageMonthlyUSD
        self.isFreeTier = isFreeTier
        self.fetchedAt = fetchedAt
    }
}

public enum OpenRouterCredits {
    public static let endpoint = URL(string: "https://openrouter.ai/api/v1/auth/key")!
    public static let maxResponseBytes = 256 * 1024

    private struct Envelope: Decodable {
        struct Payload: Decodable {
            let label: String?
            let limit: Double?
            let limitRemaining: Double?
            let usage: Double?
            let usageDaily: Double?
            let usageWeekly: Double?
            let usageMonthly: Double?
            let isFreeTier: Bool?

            enum CodingKeys: String, CodingKey {
                case label, limit, usage
                case limitRemaining = "limit_remaining"
                case usageDaily = "usage_daily"
                case usageWeekly = "usage_weekly"
                case usageMonthly = "usage_monthly"
                case isFreeTier = "is_free_tier"
            }
        }
        let data: Payload
    }

    public static func decode(_ data: Data, at now: Date = Date()) throws -> OpenRouterCreditSnapshot {
        guard data.count <= maxResponseBytes else {
            throw UsageError.unavailable("OpenRouter returned an unexpectedly large response.")
        }
        let decoded = try JSONDecoder().decode(Envelope.self, from: data).data
        func clean(_ value: Double?) throws -> Double? {
            guard let value else { return nil }
            guard value.isFinite, value >= 0, value <= 10_000_000 else {
                throw UsageError.unavailable("OpenRouter returned invalid numeric credit data.")
            }
            return value
        }
        let limit = try clean(decoded.limit)
        let remaining = try clean(decoded.limitRemaining)
        let usage = try clean(decoded.usage) ?? 0
        let daily = try clean(decoded.usageDaily)
        let weekly = try clean(decoded.usageWeekly)
        let monthly = try clean(decoded.usageMonthly)
        let safeLabel = decoded.label?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .unicodeScalars.filter { $0.value >= 32 && $0.value != 127 }
            .prefix(48)
        let label = safeLabel.flatMap { $0.isEmpty ? nil : String(String.UnicodeScalarView($0)) }
        return OpenRouterCreditSnapshot(
            label: label,
            limitUSD: limit,
            remainingUSD: remaining,
            usageTotalUSD: usage,
            usageDailyUSD: daily,
            usageWeeklyUSD: weekly,
            usageMonthlyUSD: monthly,
            isFreeTier: decoded.isFreeTier ?? false,
            fetchedAt: now
        )
    }
}
