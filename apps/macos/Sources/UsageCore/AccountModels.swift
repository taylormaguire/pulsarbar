import Foundation

public struct TrackedAccount: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let service: HistoryProvider
    public var email: String?
    public let isPrimary: Bool
    public var profilePath: String?
    public var observedEmail: String?
    public var planLabel: String?
    public var monthlyCostUSD: Double?
    public var subscriptionRenewalDate: Date?
    public var reportedSubscriptionRenewalDate: Date?
    public func renewalDate(at now: Date, calendar: Calendar = .current) -> Date? {
        if let reportedSubscriptionRenewalDate, calendar.startOfDay(for: reportedSubscriptionRenewalDate) >= calendar.startOfDay(for: now) { return reportedSubscriptionRenewalDate }
        return subscriptionRenewalDate.flatMap { SubscriptionRenewal.monthlyDate(anchor: $0, at: now, calendar: calendar) }
    }
    public init(id: UUID = UUID(), service: HistoryProvider, email: String? = nil, isPrimary: Bool = false, profilePath: String? = nil) {
        self.id = id; self.service = service; self.email = email; self.isPrimary = isPrimary; self.profilePath = profilePath
    }
    public var identity: String { observedEmail ?? email ?? "Account email unavailable" }
    public static func primary(_ service: HistoryProvider) -> Self {
        let index = HistoryProvider.allCases.firstIndex(of: service)! + 1
        return Self(id: UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", index))!, service: service, isPrimary: true)
    }
    public static var defaults: [Self] { HistoryProvider.allCases.map(primary) }
}

public struct InsightThresholds: Codable, Equatable, Sendable {
    public var aheadPoints: Int
    public var behindPoints: Int
    public var minimumElapsedPercent: Int
    public init(aheadPoints: Int = 10, behindPoints: Int = 15, minimumElapsedPercent: Int = 20) {
        self.aheadPoints = min(100, max(1, aheadPoints)); self.behindPoints = min(100, max(1, behindPoints))
        self.minimumElapsedPercent = min(100, max(1, minimumElapsedPercent))
    }
}

public enum UsageInsightCategory: String, Codable, Sendable { case tooFast, goingUnused }
public struct AccountInsight: Identifiable, Equatable, Sendable {
    public let id: String
    public let accountID: UUID
    public let service: HistoryProvider
    public let category: UsageInsightCategory
    public let title: String
    public let detail: String
    public let urgency: Date
    public let windowID: String?
    public let delta: Int?
}

public struct AccountUsageReading: Sendable {
    public let account: TrackedAccount
    public let snapshot: UsageSnapshot?
    public let unavailable: Bool
    public init(account: TrackedAccount, snapshot: UsageSnapshot?, unavailable: Bool = false) {
        self.account = account; self.snapshot = snapshot; self.unavailable = unavailable
    }
}

public enum AccountInsights {
    public static func generate(_ readings: [AccountUsageReading], at now: Date, thresholds: InsightThresholds = .init()) -> [AccountInsight] {
        var insights: [AccountInsight] = []
        for reading in readings {
            guard !reading.unavailable, let snapshot = reading.snapshot, now.timeIntervalSince(snapshot.fetchedAt) <= 3600 else { continue }
            let account = reading.account
            for window in snapshot.windows {
                guard let pace = window.pace(at: now, readAt: snapshot.fetchedAt), let reset = window.resetDate(readAt: snapshot.fetchedAt), reset > now else { continue }
                let delta = pace.deltaPoints
                let name = window.title.replacingOccurrences(of: "Weekly · ", with: "").replacingOccurrences(of: " · Weekly", with: "").replacingOccurrences(of: "Codex · ", with: "")
                let serviceName = account.service == .gemini ? "Gemini" : account.service == .codex ? "Codex" : account.service.name
                let label: String
                if account.service == .gemini { label = window.title.replacingOccurrences(of: " · ", with: " ").replacingOccurrences(of: "Weekly", with: "weekly") }
                else if account.service == .codex { label = "Codex " + (window.isWeekly ? "weekly" : name) }
                else { label = serviceName + " · " + name }
                let key = "\(account.id).\(window.id).\(Int(reset.timeIntervalSince1970))"
                if window.usedPercent >= 100 {
                    insights.append(AccountInsight(id: key + ".fast", accountID: account.id, service: account.service, category: .tooFast,
                        title: "\(label) limit reached",
                        detail: "\(account.identity) · 100% used, resets \(UsageCountdown.label(until: reset, at: now))",
                        urgency: now, windowID: window.id, delta: delta))
                } else if delta >= thresholds.aheadPoints, let runOut = pace.estimatedRunOut, runOut < reset {
                    insights.append(AccountInsight(id: key + ".fast", accountID: account.id, service: account.service, category: .tooFast,
                        title: "\(label) is \(delta) pts ahead of pace",
                        detail: "\(account.identity) · runs out ~\(UsageDateText.dayTime(runOut)), \(UsageCountdown.label(until: reset, at: runOut).replacingOccurrences(of: "in ", with: "")) early",
                        urgency: runOut, windowID: window.id, delta: delta))
                } else if delta <= -thresholds.behindPoints, pace.elapsedPercent >= Double(thresholds.minimumElapsedPercent) {
                    insights.append(AccountInsight(id: key + ".unused", accountID: account.id, service: account.service, category: .goingUnused,
                        title: "\(label) is \(-delta) pts behind pace",
                        detail: "\(account.identity) · \(Int(window.usedPercent.rounded()))% used with \(UsageCountdown.label(until: reset, at: now).replacingOccurrences(of: "in ", with: "")) left",
                        urgency: reset, windowID: window.id, delta: delta))
                }
            }
            for (index, reset) in snapshot.manualResets.enumerated() {
                guard let expiry = reset.expiresAt, expiry > now, expiry.timeIntervalSince(now) <= 7 * 86400 else { continue }
                let remaining = UsageCountdown.days(until: expiry, at: now).replacingOccurrences(of: "in ", with: "")
                insights.append(AccountInsight(id: "\(account.id).\(reset.id).\(Int(expiry.timeIntervalSince1970)).unused", accountID: account.id, service: account.service, category: .goingUnused,
                    title: "\(account.service.name) \(reset.title) \(index + 1) expires \(UsageDateText.monthDay(expiry))",
                    detail: "\(account.identity) · still unused, \(remaining) left",
                    urgency: expiry, windowID: nil, delta: nil))
            }
        }
        return insights.sorted { $0.urgency == $1.urgency ? $0.id < $1.id : $0.urgency < $1.urgency }
    }
}

public enum UsageDateText {
    public static func timeLeft(_ date: Date, at now: Date) -> String {
        let seconds = date.timeIntervalSince(now)
        guard seconds > 0 else { return "Due now" }
        let (amount, unit): (Int, String) = seconds >= 86400 ? (Int(ceil(seconds / 86400)), "day") : seconds >= 3600 ? (Int(ceil(seconds / 3600)), "hour") : (max(1, Int(ceil(seconds / 60))), "minute")
        return "\(amount) \(unit)\(amount == 1 ? "" : "s") left"
    }

    private static func format(_ date: Date, _ pattern: String) -> String {
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = pattern
        return formatter.string(from: date)
    }
    public static func dayTime(_ date: Date) -> String { format(date, "EEE h:mm a") }
    public static func fullReset(_ date: Date) -> String { format(date, "EEE, MMM d · h:mm a") }
    public static func monthDay(_ date: Date) -> String { format(date, "MMM d") }
}

public enum ReleaseCheckResult: Equatable, Sendable {
    case upToDate(current: String)
    case updateAvailable(version: String, url: URL)
    case unconfigured(current: String)
    case unavailable(String)
}

public enum ReleaseUpdateChecker {
    private static let slugChars = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")

    public static func validSlug(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 100,
              value.unicodeScalars.allSatisfy({ slugChars.contains($0) }),
              let first = value.first, first.isLetter || first.isNumber,
              !value.contains("..") else { return false }
        return true
    }

    public static func parseSemver(_ tag: String) -> (Int, Int, Int)? {
        let stripped = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let parts = stripped.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
              let major = Int(parts[0]), let minor = Int(parts[1]), let patch = Int(parts[2]) else { return nil }
        return (major, minor, patch)
    }

    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        guard let a = parseSemver(candidate), let b = parseSemver(current) else { return false }
        return a > b
    }

    public static func validateRelease(data: Data, owner: String, repo: String, currentVersion: String) -> ReleaseCheckResult {
        guard validSlug(owner), validSlug(repo) else { return .unconfigured(current: currentVersion) }
        struct Asset: Decodable {
            let name: String?
            let state: String?
            let digest: String?
            let size: Int?
        }
        struct Payload: Decodable {
            let tag_name: String?
            let draft: Bool?
            let prerelease: Bool?
            let html_url: String?
            let assets: [Asset]?
        }
        guard data.count <= 512 * 1024,
              let payload = try? JSONDecoder().decode(Payload.self, from: data) else {
            return .unavailable("Release metadata could not be verified.")
        }
        guard payload.draft == false, payload.prerelease == false,
              let tag = payload.tag_name, parseSemver(tag) != nil,
              let urlString = payload.html_url,
              let url = URL(string: urlString),
              urlString == "https://github.com/\(owner)/\(repo)/releases/tag/\(tag)" else {
            return .unavailable("Latest release metadata is incomplete or untrusted.")
        }
        let hasChecksums = (payload.assets ?? []).contains { asset in
            guard asset.name == "SHA256SUMS",
                  asset.state == "uploaded",
                  (asset.size ?? 0) > 0,
                  let digest = asset.digest,
                  digest.hasPrefix("sha256:"),
                  digest.count == 71 else { return false }
            return digest.dropFirst(7).allSatisfy { $0.isASCII && $0.isHexDigit }
        }
        guard hasChecksums else {
            return .unavailable("Latest release is missing verified SHA256SUMS.")
        }
        let cleanVersion = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        if isNewer(cleanVersion, than: currentVersion) {
            return .updateAvailable(version: cleanVersion, url: url)
        }
        return .upToDate(current: currentVersion)
    }
}
