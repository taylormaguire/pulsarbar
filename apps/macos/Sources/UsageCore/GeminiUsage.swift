import Foundation

public struct GeminiQuotaGroup: Identifiable, Equatable, Sendable {
    public var id: String { name }
    public let name: String
    public let description: String?
    public let windows: [UsageWindow]
    public var isGemini: Bool { name.localizedCaseInsensitiveContains("gemini") }
    public var title: String { isGemini ? "Gemini models" : name }
}

public struct GeminiSnapshot: Equatable, Sendable {
    public let groups: [GeminiQuotaGroup]
    public let fetchedAt: Date
    public var usage: UsageSnapshot { UsageSnapshot(windows: groups.flatMap(\.windows), fetchedAt: fetchedAt) }
}

/// Reads Antigravity's read-only `agy usage --json` output. These are Google
/// allowances, distinct from subscriptions accessed directly through Claude/Codex.
public enum GeminiUsage {
    private struct Response: Decodable {
        let status: String
        let command: Command?
    }
    private struct Command: Decodable {
        let name: String
        let data: QuotaData?
    }
    private struct QuotaData: Decodable { let groups: [Group] }
    private struct Group: Decodable {
        let name: String
        let description: String?
        let buckets: [Bucket]
    }
    private struct Bucket: Decodable {
        let id: String
        let name: String
        let window: String
        let remaining_fraction: Double?
        let reset_time: String?
    }

    public static func decode(_ data: Data, at date: Date = Date()) throws -> GeminiSnapshot {
        let response = try JSONDecoder().decode(Response.self, from: data)
        guard response.status == "SUCCESS", let command = response.command, command.name == "usage", let quota = command.data else {
            throw UsageError.unavailable("Antigravity usage is unavailable. Sign in with agy, then refresh.")
        }
        var groups: [GeminiQuotaGroup] = []
        var ids = Set<String>()
        for group in quota.groups {
            var windows: [UsageWindow] = []
            for bucket in group.buckets {
                guard let remaining = bucket.remaining_fraction else { continue }
                guard remaining.isFinite, (0...1).contains(remaining) else {
                    throw UsageError.unavailable("Antigravity returned an invalid quota. No estimated usage was substituted.")
                }
                let id = "\(group.name.lowercased()).\(bucket.id)"
                guard ids.insert(id).inserted else { continue }
                let period: String
                switch bucket.window {
                case "weekly": period = "Weekly"
                case "5h": period = "5-hour session"
                default: period = bucket.name
                }
                let family = group.name.localizedCaseInsensitiveContains("gemini") ? "Gemini" : group.name.localizedCaseInsensitiveContains("claude") || group.name.localizedCaseInsensitiveContains("gpt") ? "Claude / GPT" : group.name
                var reset: Date?
                if let timestamp = bucket.reset_time {
                    let formatter = ISO8601DateFormatter()
                    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                    let parsed = formatter.date(from: timestamp) ?? ISO8601DateFormatter().date(from: timestamp)
                    // The API uses the Unix epoch for a quota with no scheduled reset.
                    reset = parsed.flatMap { $0.timeIntervalSince1970 > 86400 ? $0 : nil }
                }
                windows.append(UsageWindow(id: id, title: "\(family) · \(period)", usedPercent: (1 - remaining) * 100, resetsAt: reset))
            }
            groups.append(GeminiQuotaGroup(name: group.name, description: group.description, windows: windows))
        }
        guard groups.contains(where: { !$0.windows.isEmpty }) else {
            throw UsageError.unavailable("Antigravity did not report any model allowances. No quota was assumed.")
        }
        return GeminiSnapshot(groups: groups, fetchedAt: date)
    }
}
