import Foundation

public enum CodexUsage {
    private struct Response: Decodable {
        let rateLimits: Bucket?
        let rateLimitsByLimitId: [String: Bucket]?
        let rateLimitResetCredits: ResetCredits?
    }
    private struct ResetCredits: Decodable {
        let availableCount: Int?
        let credits: [ResetCredit]?
    }
    private struct ResetCredit: Decodable {
        let id: String?
        let title: String?
        let description: String?
        let status: String?
        let expiresAt: Double?
    }
    private struct Bucket: Decodable {
        let limitId: String?
        let limitName: String?
        let primary: Window?
        let secondary: Window?
        let planType: String?
        let credits: Credits?
    }
    private struct Credits: Decodable {
        let unlimited: Bool?
        let balance: String?
    }
    private struct Window: Decodable {
        let usedPercent: Double
        let windowDurationMins: Int?
        let resetsAt: Double?
    }

    public static func decode(_ data: Data, at date: Date = Date()) throws -> UsageSnapshot {
        let response = try JSONDecoder().decode(Response.self, from: data)
        func validTimestamp(_ time: Double?) -> Bool {
            guard let time else { return true }
            return (Date.distantPast.timeIntervalSince1970...Date.distantFuture.timeIntervalSince1970).contains(time)
        }
        guard response.rateLimitResetCredits?.credits?.allSatisfy({ validTimestamp($0.expiresAt) }) != false else {
            throw UsageError.unavailable("Codex returned an invalid reset expiry date.")
        }
        var buckets = response.rateLimitsByLimitId ?? [:]
        if buckets.isEmpty, let bucket = response.rateLimits {
            buckets[bucket.limitId ?? "codex"] = bucket
        }
        var windows: [UsageWindow] = []
        let keys = buckets.keys.sorted { lhs, rhs in
            if lhs == "codex" { return rhs != "codex" }
            if rhs == "codex" { return false }
            return lhs < rhs
        }
        for key in keys {
            guard let bucket = buckets[key] else { continue }
            for (suffix, window) in [("primary", bucket.primary), ("secondary", bucket.secondary)] {
                guard let window else { continue }
                guard window.usedPercent.isFinite, (0...100).contains(window.usedPercent) else {
                    throw UsageError.unavailable("Codex returned an invalid quota percentage.")
                }
                guard validTimestamp(window.resetsAt) else {
                    throw UsageError.unavailable("Codex returned an invalid quota reset date.")
                }
                let period: String
                switch window.windowDurationMins {
                case 300: period = "5-hour session"
                case 10080: period = "Weekly"
                case .some(let minutes) where minutes > 0 && minutes % 1440 == 0: period = "\(minutes / 1440)-day limit"
                case .some(let minutes) where minutes > 0 && minutes % 60 == 0: period = "\(minutes / 60)-hour limit"
                case .some(let minutes) where minutes > 0: period = "\(minutes)-minute limit"
                default: period = suffix == "primary" ? "Current limit" : "Additional limit"
                }
                let name = bucket.limitName == "gpt-reserve" ? "GPT reserve" : bucket.limitName ?? key
                let title = key == "codex" ? "Codex · \(period)" : "\(name) · \(period)"
                windows.append(UsageWindow(
                    id: "\(key).\(suffix)", title: title, usedPercent: window.usedPercent,
                    resetsAt: window.resetsAt.map { Date(timeIntervalSince1970: $0) }
                ))
            }
        }
        guard !windows.isEmpty else {
            throw UsageError.unavailable("No subscription limits returned. Sign in to Codex with your ChatGPT account.")
        }
        let resets: ResetAvailability
        if let count = response.rateLimitResetCredits?.availableCount, count >= 0 {
            let nextExpiry = response.rateLimitResetCredits?.credits?
                .filter { $0.status == "available" }
                .compactMap(\.expiresAt)
                .filter { $0 > date.timeIntervalSince1970 }
                .min().map { Date(timeIntervalSince1970: $0) }
            resets = count == 0 ? .none : .available(count: count, nextExpiry: nextExpiry, expiryDescription: nil)
        } else {
            resets = .unknown
        }
        let manualResets: [ManualReset]
        if resets.isAvailable {
            manualResets = (response.rateLimitResetCredits?.credits ?? [])
                .enumerated()
                .filter { _, credit in
                    credit.status == "available" && (credit.expiresAt.map { $0 > date.timeIntervalSince1970 } ?? true)
                }
                .map { index, credit in
                    ManualReset(id: credit.id ?? "reset-\(index)", title: credit.title ?? "Limit reset",
                                expiresAt: credit.expiresAt.map { Date(timeIntervalSince1970: $0) }, detail: credit.description)
                }
                .sorted { ($0.expiresAt ?? .distantFuture) < ($1.expiresAt ?? .distantFuture) }
        } else {
            manualResets = []
        }
        let creditBalance = buckets["codex"]?.credits ?? response.rateLimits?.credits
        let credits = [CreditSummary(
            id: "codex-credits", title: "Codex usage credits",
            balance: creditBalance?.unlimited == true ? "Unlimited" : creditBalance?.balance.map { "\($0) credits remaining" } ?? "Balance unavailable",
            detail: "Additional usage credits reported by Codex, separate from your included plan limits and manual limit resets."
        )]
        return UsageSnapshot(windows: windows, plan: buckets["codex"]?.planType ?? response.rateLimits?.planType, fetchedAt: date, resets: resets, credits: credits, manualResets: manualResets)
    }
}
