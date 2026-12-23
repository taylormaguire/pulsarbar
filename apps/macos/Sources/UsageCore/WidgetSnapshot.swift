import Darwin
import Foundation

public struct WidgetMeterRow: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let provider: HistoryProvider
    public let title: String
    public let bucketLabel: String
    public let usedPercent: Double
    public let resetsAt: Date?

    public var remainingPercent: Double { max(0, min(100, 100 - usedPercent)) }

    public init(id: String, provider: HistoryProvider, title: String, bucketLabel: String,
                usedPercent: Double, resetsAt: Date? = nil) {
        self.id = id
        self.provider = provider
        self.title = title
        self.bucketLabel = bucketLabel
        self.usedPercent = max(0, min(100, usedPercent))
        self.resetsAt = resetsAt
    }
}

public struct WidgetSnapshot: Codable, Equatable, Sendable {
    public let rows: [WidgetMeterRow]
    public let showUsed: Bool
    public let claudeCode24hSessions: Int
    public let claudeCode24hTokens: Int64
    public let localAgents24hSessions: Int?
    public let localAgents24hTokens: Int64?
    public let localAgents24hUSD: Double?
    public let bestHeadroomProvider: String?
    public let bestHeadroomPercent: Double?
    public let updatedAt: Date

    public var effectiveAgents24hSessions: Int { localAgents24hSessions ?? claudeCode24hSessions }
    public var effectiveAgents24hTokens: Int64 { localAgents24hTokens ?? claudeCode24hTokens }

    public init(rows: [WidgetMeterRow], showUsed: Bool, claudeCode24hSessions: Int = 0,
                claudeCode24hTokens: Int64 = 0, localAgents24hSessions: Int? = nil,
                localAgents24hTokens: Int64? = nil, localAgents24hUSD: Double? = nil,
                bestHeadroomProvider: String? = nil, bestHeadroomPercent: Double? = nil,
                updatedAt: Date = Date()) {
        self.rows = rows
        self.showUsed = showUsed
        self.claudeCode24hSessions = claudeCode24hSessions
        self.claudeCode24hTokens = claudeCode24hTokens
        self.localAgents24hSessions = localAgents24hSessions
        self.localAgents24hTokens = localAgents24hTokens
        self.localAgents24hUSD = localAgents24hUSD
        self.bestHeadroomProvider = bestHeadroomProvider
        self.bestHeadroomPercent = bestHeadroomPercent
        self.updatedAt = updatedAt
    }

    /// Compares all visible widget content ignoring `updatedAt` so WidgetKit reloads only when visible state changes.
    public func hasSameContent(as other: WidgetSnapshot) -> Bool {
        rows == other.rows
            && showUsed == other.showUsed
            && claudeCode24hSessions == other.claudeCode24hSessions
            && claudeCode24hTokens == other.claudeCode24hTokens
            && localAgents24hSessions == other.localAgents24hSessions
            && localAgents24hTokens == other.localAgents24hTokens
            && bestHeadroomProvider == other.bestHeadroomProvider
            && bestHeadroomPercent == other.bestHeadroomPercent
    }

    public static func shortBucketLabel(from title: String) -> String {
        let lower = title.lowercased()
        if lower.contains("5-hour") || lower.contains("5h") || lower.contains("session") { return "5h" }
        if lower.contains("weekly") || lower.contains("7-day") { return "Weekly" }
        if lower.contains("daily") || lower.contains("24h") { return "Daily" }
        if lower.contains("monthly") { return "Monthly" }
        if lower.contains("fable") { return "Fable" }
        if lower.contains("sonnet") { return "Sonnet" }
        if lower.contains("opus") { return "Opus" }
        let tail = title.components(separatedBy: " · ").last ?? title
        return String(tail.prefix(12))
    }

    public static func build(
        readings: [AccountUsageReading],
        geminiGroupsByAccount: [UUID: [GeminiQuotaGroup]] = [:],
        showUsed: Bool,
        claudeCode: ClaudeCodeSummary? = nil,
        localAgents: LocalAgentTelemetrySummary? = nil,
        at now: Date = Date()
    ) -> WidgetSnapshot {
        var rows: [WidgetMeterRow] = []

        func activeBest(_ windows: [UsageWindow], fetchedAt: Date) -> UsageWindow? {
            let live = windows.filter { w in
                w.resetDate(readAt: fetchedAt).map { $0 > now } ?? true
            }
            let pool = live.isEmpty ? windows : live
            return pool.max(by: { $0.usedPercent < $1.usedPercent })
        }

        for (acctIdx, reading) in readings.enumerated() {
            guard !reading.unavailable, let snapshot = reading.snapshot else { continue }
            let account = reading.account

            if account.service == .gemini {
                if let groups = geminiGroupsByAccount[account.id], !groups.isEmpty {
                    for (groupIdx, group) in groups.enumerated() {
                        guard let best = activeBest(group.windows, fetchedAt: snapshot.fetchedAt) else { continue }
                        let displayTitle = group.isGemini ? "Gemini" : "AGY · Claude/GPT"
                        rows.append(WidgetMeterRow(
                            id: "gemini-\(acctIdx)-\(groupIdx)",
                            provider: .gemini,
                            title: displayTitle,
                            bucketLabel: shortBucketLabel(from: best.title),
                            usedPercent: best.usedPercent,
                            resetsAt: best.resetDate(readAt: snapshot.fetchedAt)
                        ))
                    }
                    continue
                }
                // Fallback split when only flat windows are present so Gemini & partner buckets never mix.
                let geminiOnly = snapshot.windows.filter { $0.title.localizedCaseInsensitiveContains("gemini") }
                let partnerOnly = snapshot.windows.filter { !$0.title.localizedCaseInsensitiveContains("gemini") }
                if let best = activeBest(geminiOnly, fetchedAt: snapshot.fetchedAt) {
                    rows.append(WidgetMeterRow(
                        id: "gemini-\(acctIdx)-native",
                        provider: .gemini,
                        title: "Gemini",
                        bucketLabel: shortBucketLabel(from: best.title),
                        usedPercent: best.usedPercent,
                        resetsAt: best.resetDate(readAt: snapshot.fetchedAt)
                    ))
                }
                if let best = activeBest(partnerOnly, fetchedAt: snapshot.fetchedAt) {
                    rows.append(WidgetMeterRow(
                        id: "gemini-\(acctIdx)-partner",
                        provider: .gemini,
                        title: "AGY · Claude/GPT",
                        bucketLabel: shortBucketLabel(from: best.title),
                        usedPercent: best.usedPercent,
                        resetsAt: best.resetDate(readAt: snapshot.fetchedAt)
                    ))
                }
                continue
            }

            guard let best = activeBest(snapshot.windows, fetchedAt: snapshot.fetchedAt) else { continue }
            let baseName: String
            switch account.service {
            case .claude: baseName = "Claude"
            case .codex: baseName = "ChatGPT / Codex"
            case .amp: baseName = "AMP Code"
            case .gemini: baseName = "Gemini"
            case .grok: baseName = "Grok"
            }
            rows.append(WidgetMeterRow(
                id: "\(account.service.rawValue)-\(acctIdx)",
                provider: account.service,
                title: baseName,
                bucketLabel: shortBucketLabel(from: best.title),
                usedPercent: best.usedPercent,
                resetsAt: best.resetDate(readAt: snapshot.fetchedAt)
            ))
        }

        let pick = ResetTimeline.bestHeadroom(readings: readings, at: now)
        let agentsSessions = localAgents?.sessions24h ?? (claudeCode?.last24h.sessions ?? 0)
        let agentsTokens = localAgents?.tokens24h ?? (claudeCode?.last24h.totalTokens ?? 0)
        let agentsUSD = localAgents?.estimatedAPIEquivalent24hUSD ?? claudeCode?.last24h.estimatedAPIEquivalentUSD

        return WidgetSnapshot(
            rows: Array(rows.prefix(6)),
            showUsed: showUsed,
            claudeCode24hSessions: claudeCode?.last24h.sessions ?? 0,
            claudeCode24hTokens: claudeCode?.last24h.totalTokens ?? 0,
            localAgents24hSessions: agentsSessions,
            localAgents24hTokens: agentsTokens,
            localAgents24hUSD: agentsUSD,
            bestHeadroomProvider: pick?.providerName,
            bestHeadroomPercent: pick?.headroomPercent,
            updatedAt: now
        )
    }

    public static func formatTokens(_ count: Int64) -> String {
        if count >= 1_000_000_000 { return String(format: "%.2fB", Double(count) / 1_000_000_000) }
        if count >= 1_000_000 { return String(format: "%.1fM", Double(count) / 1_000_000) }
        if count >= 1_000 { return String(format: "%.1fK", Double(count) / 1_000) }
        return "\(count)"
    }
}

/// Shared zero-PII widget snapshot storage readable by the sandboxed macOS WidgetKit extension
/// without requiring an Apple Developer App Group provisioning profile.
public enum WidgetSnapshotFile {
    public static let widgetBundleID = "com.taylor.aibar.widget"
    private static let maxSize = 256 * 1024

    /// Path inside the sandboxed WidgetKit extension's own container (written by the main app).
    public static var containerURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Containers/\(widgetBundleID)/Data/Library/Application Support/PULSARBAR", isDirectory: true)
            .appendingPathComponent("widget-snapshot.json")
    }

    /// Path resolved automatically inside the sandboxed widget extension process.
    public static var extensionLocalURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PULSARBAR", isDirectory: true)
            .appendingPathComponent("widget-snapshot.json")
    }

    public static func save(_ snapshot: WidgetSnapshot, to url: URL = containerURL) {
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(snapshot), data.count <= maxSize else { return }
        let temp = dir.appendingPathComponent(".\(UUID().uuidString).tmp")
        let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return }
        let written = data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            var total = 0
            while total < raw.count {
                let n = Darwin.write(fd, base.advanced(by: total), raw.count - total)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                total += n
            }
            return true
        }
        _ = fsync(fd)
        close(fd)
        guard written else {
            unlink(temp.path)
            return
        }
        var destStat = stat()
        if lstat(url.path, &destStat) == 0 && (destStat.st_mode & S_IFMT) == S_IFLNK {
            unlink(temp.path)
            return
        }
        if rename(temp.path, url.path) != 0 {
            unlink(temp.path)
        }
    }

    public static func load(from url: URL = extensionLocalURL) -> WidgetSnapshot? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG,
              st.st_uid == geteuid(),
              st.st_size > 0, Int(st.st_size) <= maxSize else { return nil }
        let size = Int(st.st_size)
        var data = Data(count: size)
        var offset = 0
        while offset < size {
            let n = data.withUnsafeMutableBytes { raw -> ssize_t in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.read(fd, base.advanced(by: offset), size - offset)
            }
            if n < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if n == 0 { break }
            offset += n
        }
        if offset < size { data.count = offset }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(WidgetSnapshot.self, from: data)
    }
}
