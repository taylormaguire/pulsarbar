import Darwin
import Foundation

private func satAdd64(_ a: Int64, _ b: Int64) -> Int64 {
    let (res, overflow) = a.addingReportingOverflow(b)
    return overflow ? (b >= 0 ? Int64.max : Int64.min) : res
}

public struct LocalRepoStat: Identifiable, Codable, Equatable, Sendable {
    public var id: String { name }
    public let name: String
    public let claudeTokens: Int64
    public let codexTokens: Int64
    public let otherTokens: Int64
    public let sessions: Int
    public let estimatedAPIEquivalentUSD: Double
    public var totalTokens: Int64 { satAdd64(satAdd64(claudeTokens, codexTokens), otherTokens) }

    public init(name: String, claudeTokens: Int64 = 0, codexTokens: Int64 = 0, otherTokens: Int64 = 0,
                sessions: Int = 0, estimatedAPIEquivalentUSD: Double = 0) {
        self.name = name
        self.claudeTokens = claudeTokens
        self.codexTokens = codexTokens
        self.otherTokens = otherTokens
        self.sessions = sessions
        self.estimatedAPIEquivalentUSD = estimatedAPIEquivalentUSD
    }
}

public struct ClaudeCodeModelStat: Identifiable, Codable, Equatable, Sendable {
    public var id: String { model }
    public let model: String
    public let displayName: String
    public let messages: Int
    public let inputTokens: Int64
    public let outputTokens: Int64
    public let cacheReadTokens: Int64
    public let cacheCreationTokens: Int64
    public let estimatedAPIEquivalentUSD: Double
    public var totalTokens: Int64 { satAdd64(satAdd64(inputTokens, outputTokens), satAdd64(cacheReadTokens, cacheCreationTokens)) }
}

public struct ClaudeCodeWindowStats: Codable, Equatable, Sendable {
    public let sessions: Int
    public let messages: Int
    public let inputTokens: Int64
    public let outputTokens: Int64
    public let cacheReadTokens: Int64
    public let cacheCreationTokens: Int64
    public let estimatedAPIEquivalentUSD: Double
    public let models: [ClaudeCodeModelStat]
    public let repos: [LocalRepoStat]

    public var totalTokens: Int64 { satAdd64(satAdd64(inputTokens, outputTokens), satAdd64(cacheReadTokens, cacheCreationTokens)) }
    public var cacheHitPercent: Double? {
        let totalInput = satAdd64(inputTokens, satAdd64(cacheReadTokens, cacheCreationTokens))
        guard totalInput > 0 else { return nil }
        return Double(cacheReadTokens) / Double(totalInput) * 100.0
    }

    public static let empty = ClaudeCodeWindowStats(
        sessions: 0, messages: 0, inputTokens: 0, outputTokens: 0,
        cacheReadTokens: 0, cacheCreationTokens: 0, estimatedAPIEquivalentUSD: 0, models: [], repos: []
    )
}

public struct ClaudeCodeSummary: Codable, Equatable, Sendable {
    public let last24h: ClaudeCodeWindowStats
    public let last7d: ClaudeCodeWindowStats
    public let scannedFiles: Int
    public let scannedAt: Date
    public var hasActivity: Bool { last7d.messages > 0 }
}

/// Local-only, read-only scanner for Claude Code JSONL transcripts under `~/.claude/projects`.
/// Never reads or stores conversation text; only aggregates message timestamps, models, and token counts.
public final class ClaudeCodeTelemetryScanner: @unchecked Sendable {
    public static let shared = ClaudeCodeTelemetryScanner()
    private static let maxFilesScanned = 4_000
    private static let maxLineBytes = 256 * 1024
    private static let largeEdgeBytes = 16 * 1024
    private static let usageNeedle = Data("\"usage\"".utf8)
    private static let cwdNeedle = Data("\"cwd\"".utf8)

    private struct MessageRecord: Sendable {
        let timestamp: TimeInterval
        let sessionID: String
        let repoName: String?
        let model: String
        let inputTokens: Int64
        let outputTokens: Int64
        let cacheReadTokens: Int64
        let cacheCreationTokens: Int64
    }

    private struct CachedFile: Sendable {
        let mtime: TimeInterval
        let size: UInt64
        let records: [MessageRecord]
    }

    private let lock = NSLock()
    private var cache: [String: CachedFile] = [:]

    public init() {}

    public static var defaultProjectsDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude", isDirectory: true)
            .appendingPathComponent("projects", isDirectory: true)
    }

    public func scan(projectsDirectory: URL = defaultProjectsDirectory, at now: Date = Date()) -> ClaudeCodeSummary? {
        var rootStat = stat()
        guard lstat(projectsDirectory.path, &rootStat) == 0,
              (rootStat.st_mode & S_IFMT) == S_IFDIR else {
            return nil
        }

        let cutoff7d = now.timeIntervalSince1970 - 7 * 86_400
        let cutoff24h = now.timeIntervalSince1970 - 86_400
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: projectsDirectory,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey, .contentModificationDateKey, .fileSizeKey],
            options: [.skipsPackageDescendants]
        ) else {
            return nil
        }

        var candidateFiles: [(url: URL, mtime: TimeInterval, size: UInt64)] = []
        while let item = enumerator.nextObject() as? URL {
            if candidateFiles.count >= Self.maxFilesScanned { break }
            guard let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey, .contentModificationDateKey, .fileSizeKey]) else {
                continue
            }
            if values.isSymbolicLink == true {
                if values.isDirectory == true { enumerator.skipDescendants() }
                continue
            }
            guard values.isRegularFile == true, item.pathExtension == "jsonl" else { continue }
            let size = UInt64(max(0, values.fileSize ?? 0))
            guard size > 0 else { continue }
            let mtime = values.contentModificationDate?.timeIntervalSince1970 ?? 0
            // Skip files untouched before the 7-day window.
            if mtime > 0, mtime < cutoff7d - 3600 { continue }
            candidateFiles.append((item, mtime, size))
        }

        guard !candidateFiles.isEmpty else {
            return ClaudeCodeSummary(last24h: .empty, last7d: .empty, scannedFiles: 0, scannedAt: now)
        }

        let isoFrac = ISO8601DateFormatter()
        isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoPlain = ISO8601DateFormatter()
        isoPlain.formatOptions = [.withInternetDateTime]

        var all7d: [MessageRecord] = []
        var activePaths: Set<String> = []
        activePaths.reserveCapacity(candidateFiles.count)

        for entry in candidateFiles {
            let path = entry.url.path
            activePaths.insert(path)
            let records = recordsForFile(url: entry.url, mtime: entry.mtime, size: entry.size, isoFrac: isoFrac, isoPlain: isoPlain)
            for record in records where record.timestamp >= cutoff7d && record.timestamp <= now.timeIntervalSince1970 + 300 {
                all7d.append(record)
            }
        }

        lock.withLock {
            if cache.count > activePaths.count + 256 {
                cache = cache.filter { activePaths.contains($0.key) }
            }
        }

        let all24h = all7d.filter { $0.timestamp >= cutoff24h }
        return ClaudeCodeSummary(
            last24h: aggregate(all24h),
            last7d: aggregate(all7d),
            scannedFiles: candidateFiles.count,
            scannedAt: now
        )
    }

    private func recordsForFile(url: URL, mtime: TimeInterval, size: UInt64,
                                isoFrac: ISO8601DateFormatter, isoPlain: ISO8601DateFormatter) -> [MessageRecord] {
        let path = url.path
        if let cached = lock.withLock({ cache[path] }), cached.mtime == mtime, cached.size == size {
            return cached.records
        }
        let parsed = autoreleasepool {
            parseFile(at: url, isoFrac: isoFrac, isoPlain: isoPlain)
        }
        lock.withLock {
            cache[path] = CachedFile(mtime: mtime, size: size, records: parsed)
        }
        return parsed
    }

    private func extractStringField(_ haystack: String, key: String) -> String? {
        let needle = "\"\(key)\""
        guard let keyRange = haystack.range(of: needle) else { return nil }
        let afterKey = haystack[keyRange.upperBound...]
        guard let colon = afterKey.firstIndex(of: ":") else { return nil }
        var rest = afterKey[afterKey.index(after: colon)...]
        while let first = rest.first, first == " " || first == "\t" { rest = rest.dropFirst() }
        guard rest.first == "\"" else { return nil }
        let body = rest.dropFirst()
        guard let endQuote = body.firstIndex(of: "\"") else { return nil }
        let val = String(body[..<endQuote])
        return val.isEmpty ? nil : val
    }

    private func parseOversizedLine(
        head: Data, tail: Data, fallbackSession: String, fallbackRepo: inout String?,
        anonCounter: inout Int, isoFrac: ISO8601DateFormatter, isoPlain: ISO8601DateFormatter
    ) -> (String, MessageRecord)? {
        let headStr = String(decoding: head, as: UTF8.self)
        let tailStr = String(decoding: tail, as: UTF8.self)
        if fallbackRepo == nil {
            fallbackRepo = Self.cleanRepoName(fromCwd: extractStringField(headStr, key: "cwd"))
        }
        let usageSrc: Substring
        if let idx = tailStr.range(of: "\"usage\"", options: .backwards) {
            usageSrc = tailStr[idx.lowerBound...]
        } else if let idx = headStr.range(of: "\"usage\"", options: .backwards) {
            usageSrc = headStr[idx.lowerBound...]
        } else {
            return nil
        }
        guard let openBrace = usageSrc.firstIndex(of: "{") else { return nil }
        var depth = 0
        var closeBrace: Substring.Index?
        var cur = openBrace
        while cur < usageSrc.endIndex {
            let ch = usageSrc[cur]
            if ch == "{" { depth += 1 }
            else if ch == "}" {
                depth -= 1
                if depth == 0 { closeBrace = cur; break }
            }
            cur = usageSrc.index(after: cur)
        }
        guard let closeBrace,
              let usageData = String(usageSrc[openBrace...closeBrace]).data(using: .utf8),
              let usage = try? JSONSerialization.jsonObject(with: usageData) as? [String: Any] else {
            return nil
        }
        let input = int64(usage["input_tokens"])
        let output = int64(usage["output_tokens"])
        let cacheRead = int64(usage["cache_read_input_tokens"])
        let cacheCreate = int64(usage["cache_creation_input_tokens"])
        guard satAdd64(satAdd64(input, output), satAdd64(cacheRead, cacheCreate)) > 0 else { return nil }
        guard let tsStr = extractStringField(tailStr, key: "timestamp") ?? extractStringField(headStr, key: "timestamp"),
              let date = isoFrac.date(from: tsStr) ?? isoPlain.date(from: tsStr) else { return nil }
        let sessionID = extractStringField(headStr, key: "sessionId") ?? extractStringField(tailStr, key: "sessionId") ?? fallbackSession
        let model = extractStringField(tailStr, key: "model") ?? extractStringField(headStr, key: "model") ?? "claude"
        let repoName = Self.cleanRepoName(fromCwd: extractStringField(headStr, key: "cwd") ?? extractStringField(tailStr, key: "cwd")) ?? fallbackRepo
        let dedupKey: String
        if let mid = extractStringField(headStr, key: "id"), mid.hasPrefix("msg_") {
            dedupKey = mid
        } else if let mid = extractStringField(tailStr, key: "id"), mid.hasPrefix("msg_") {
            dedupKey = mid
        } else if let req = extractStringField(headStr, key: "requestId") ?? extractStringField(tailStr, key: "requestId") {
            dedupKey = req
        } else {
            anonCounter += 1
            dedupKey = "anon-\(anonCounter)"
        }
        return (dedupKey, MessageRecord(
            timestamp: date.timeIntervalSince1970, sessionID: sessionID, repoName: repoName,
            model: model, inputTokens: input, outputTokens: output,
            cacheReadTokens: cacheRead, cacheCreationTokens: cacheCreate
        ))
    }

    /// Streams line-by-line in 64 KB chunks (O(1) RAM even on 150 MB+ transcripts).
    private func parseFile(at url: URL, isoFrac: ISO8601DateFormatter, isoPlain: ISO8601DateFormatter) -> [MessageRecord] {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return [] }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG,
              st.st_uid == geteuid(), st.st_size > 0 else {
            return []
        }

        let fallbackSession = url.deletingPathExtension().lastPathComponent
        var byID: [String: MessageRecord] = [:]
        var anonCounter = 0
        var fallbackRepo: String?

        func upsert(_ dedupKey: String, _ candidate: MessageRecord) {
            if let existing = byID[dedupKey] {
                byID[dedupKey] = MessageRecord(
                    timestamp: max(existing.timestamp, candidate.timestamp),
                    sessionID: existing.sessionID,
                    repoName: candidate.repoName ?? existing.repoName,
                    model: candidate.model,
                    inputTokens: max(existing.inputTokens, candidate.inputTokens),
                    outputTokens: max(existing.outputTokens, candidate.outputTokens),
                    cacheReadTokens: max(existing.cacheReadTokens, candidate.cacheReadTokens),
                    cacheCreationTokens: max(existing.cacheCreationTokens, candidate.cacheCreationTokens)
                )
            } else {
                byID[dedupKey] = candidate
            }
        }

        var lineBuf = Data()
        lineBuf.reserveCapacity(8192)
        var oversized = false
        var largeHead = Data()
        var largeTail = Data()

        func flushLine() {
            defer {
                lineBuf.removeAll(keepingCapacity: true)
                oversized = false
                largeHead.removeAll(keepingCapacity: true)
                largeTail.removeAll(keepingCapacity: true)
            }
            if oversized {
                if let (key, rec) = parseOversizedLine(
                    head: largeHead, tail: largeTail, fallbackSession: fallbackSession,
                    fallbackRepo: &fallbackRepo, anonCounter: &anonCounter, isoFrac: isoFrac, isoPlain: isoPlain
                ) {
                    upsert(key, rec)
                }
                return
            }
            guard lineBuf.count > 20 else { return }
            let hasUsage = lineBuf.range(of: Self.usageNeedle) != nil
            let needCwd = fallbackRepo == nil && lineBuf.range(of: Self.cwdNeedle) != nil
            guard hasUsage || needCwd else { return }
            guard let json = try? JSONSerialization.jsonObject(with: lineBuf) as? [String: Any] else { return }
            if fallbackRepo == nil {
                fallbackRepo = Self.cleanRepoName(fromCwd: json["cwd"] as? String)
            }
            guard hasUsage,
                  let message = json["message"] as? [String: Any],
                  let usage = message["usage"] as? [String: Any],
                  let tsString = json["timestamp"] as? String,
                  let date = isoFrac.date(from: tsString) ?? isoPlain.date(from: tsString) else { return }
            let input = int64(usage["input_tokens"])
            let output = int64(usage["output_tokens"])
            let cacheRead = int64(usage["cache_read_input_tokens"])
            let cacheCreate = int64(usage["cache_creation_input_tokens"])
            guard satAdd64(satAdd64(input, output), satAdd64(cacheRead, cacheCreate)) > 0 else { return }
            let model = (message["model"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "claude"
            let sessionID = (json["sessionId"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? fallbackSession
            let repoName = Self.cleanRepoName(fromCwd: json["cwd"] as? String) ?? fallbackRepo
            let dedupKey: String
            if let mid = message["id"] as? String, !mid.isEmpty {
                dedupKey = mid
            } else if let req = json["requestId"] as? String, !req.isEmpty {
                dedupKey = req
            } else {
                anonCounter += 1
                dedupKey = "anon-\(anonCounter)"
            }
            upsert(dedupKey, MessageRecord(
                timestamp: date.timeIntervalSince1970,
                sessionID: sessionID,
                repoName: repoName,
                model: model,
                inputTokens: input,
                outputTokens: output,
                cacheReadTokens: cacheRead,
                cacheCreationTokens: cacheCreate
            ))
        }

        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let n = chunk.withUnsafeMutableBytes { buf -> ssize_t in
                guard let base = buf.baseAddress else { return -1 }
                return Darwin.read(fd, base, buf.count)
            }
            if n < 0 {
                if errno == EINTR { continue }
                break
            }
            if n == 0 {
                if !lineBuf.isEmpty || oversized { flushLine() }
                break
            }
            var idx = 0
            while idx < n {
                var nl = idx
                while nl < n && chunk[nl] != 10 { nl += 1 }
                let segLen = nl - idx
                if segLen > 0 {
                    if !oversized {
                        if lineBuf.count + segLen > Self.maxLineBytes {
                            oversized = true
                            let headCount = min(lineBuf.count, Self.largeEdgeBytes)
                            largeHead.append(lineBuf.prefix(headCount))
                            if largeHead.count < Self.largeEdgeBytes {
                                let need = min(segLen, Self.largeEdgeBytes - largeHead.count)
                                chunk.withUnsafeBytes { ptr in
                                    largeHead.append(contentsOf: ptr[idx..<(idx + need)])
                                }
                            }
                            let keep = min(segLen, Self.largeEdgeBytes)
                            chunk.withUnsafeBytes { ptr in
                                largeTail.append(contentsOf: ptr[(idx + segLen - keep)..<(idx + segLen)])
                            }
                            lineBuf.removeAll(keepingCapacity: true)
                        } else {
                            chunk.withUnsafeBytes { ptr in
                                lineBuf.append(contentsOf: ptr[idx..<(idx + segLen)])
                            }
                        }
                    } else {
                        if largeHead.count < Self.largeEdgeBytes {
                            let need = min(segLen, Self.largeEdgeBytes - largeHead.count)
                            chunk.withUnsafeBytes { ptr in
                                largeHead.append(contentsOf: ptr[idx..<(idx + need)])
                            }
                        }
                        if segLen >= Self.largeEdgeBytes {
                            largeTail.removeAll(keepingCapacity: true)
                            chunk.withUnsafeBytes { ptr in
                                largeTail.append(contentsOf: ptr[(idx + segLen - Self.largeEdgeBytes)..<(idx + segLen)])
                            }
                        } else {
                            chunk.withUnsafeBytes { ptr in
                                largeTail.append(contentsOf: ptr[idx..<(idx + segLen)])
                            }
                            if largeTail.count > Self.largeEdgeBytes {
                                largeTail.removeFirst(largeTail.count - Self.largeEdgeBytes)
                            }
                        }
                    }
                }
                if nl < n {
                    flushLine()
                    idx = nl + 1
                } else {
                    break
                }
            }
        }
        return Array(byID.values)
    }

    private func int64(_ value: Any?) -> Int64 {
        if let n = value as? NSNumber { return max(0, n.int64Value) }
        return 0
    }

    private func aggregate(_ records: [MessageRecord]) -> ClaudeCodeWindowStats {
        guard !records.isEmpty else { return .empty }
        var sessions: Set<String> = []
        var totalIn: Int64 = 0
        var totalOut: Int64 = 0
        var totalRead: Int64 = 0
        var totalCreate: Int64 = 0
        var totalCost = 0.0

        struct ModelAcc {
            var displayName: String
            var messages = 0
            var input: Int64 = 0
            var output: Int64 = 0
            var cacheRead: Int64 = 0
            var cacheCreate: Int64 = 0
            var cost = 0.0
        }
        struct RepoAcc {
            var sessions: Set<String> = []
            var tokens: Int64 = 0
            var cost = 0.0
        }
        var byModel: [String: ModelAcc] = [:]
        var byRepo: [String: RepoAcc] = [:]

        for r in records {
            sessions.insert(r.sessionID)
            totalIn = satAdd64(totalIn, r.inputTokens)
            totalOut = satAdd64(totalOut, r.outputTokens)
            totalRead = satAdd64(totalRead, r.cacheReadTokens)
            totalCreate = satAdd64(totalCreate, r.cacheCreationTokens)
            let cost = Self.estimateCostUSD(model: r.model, input: r.inputTokens, output: r.outputTokens,
                                            cacheRead: r.cacheReadTokens, cacheCreate: r.cacheCreationTokens)
            totalCost += cost

            if let repo = r.repoName {
                var racc = byRepo[repo] ?? RepoAcc()
                racc.sessions.insert(r.sessionID)
                racc.tokens = satAdd64(racc.tokens, satAdd64(satAdd64(r.inputTokens, r.outputTokens), satAdd64(r.cacheReadTokens, r.cacheCreationTokens)))
                racc.cost += cost
                byRepo[repo] = racc
            }

            let normalized = Self.canonicalModelKey(r.model)
            var acc = byModel[normalized] ?? ModelAcc(displayName: Self.displayName(for: normalized))
            acc.messages += 1
            acc.input = satAdd64(acc.input, r.inputTokens)
            acc.output = satAdd64(acc.output, r.outputTokens)
            acc.cacheRead = satAdd64(acc.cacheRead, r.cacheReadTokens)
            acc.cacheCreate = satAdd64(acc.cacheCreate, r.cacheCreationTokens)
            acc.cost += cost
            byModel[normalized] = acc
        }

        let models = byModel.map { key, acc in
            ClaudeCodeModelStat(
                model: key,
                displayName: acc.displayName,
                messages: acc.messages,
                inputTokens: acc.input,
                outputTokens: acc.output,
                cacheReadTokens: acc.cacheRead,
                cacheCreationTokens: acc.cacheCreate,
                estimatedAPIEquivalentUSD: acc.cost
            )
        }.sorted { lhs, rhs in
            if lhs.estimatedAPIEquivalentUSD != rhs.estimatedAPIEquivalentUSD {
                return lhs.estimatedAPIEquivalentUSD > rhs.estimatedAPIEquivalentUSD
            }
            return lhs.totalTokens > rhs.totalTokens
        }

        let repos = byRepo.map { name, acc in
            LocalRepoStat(
                name: name,
                claudeTokens: acc.tokens,
                codexTokens: 0,
                sessions: acc.sessions.count,
                estimatedAPIEquivalentUSD: acc.cost
            )
        }.sorted { lhs, rhs in
            if lhs.totalTokens != rhs.totalTokens { return lhs.totalTokens > rhs.totalTokens }
            return lhs.name < rhs.name
        }

        return ClaudeCodeWindowStats(
            sessions: sessions.count,
            messages: records.count,
            inputTokens: totalIn,
            outputTokens: totalOut,
            cacheReadTokens: totalRead,
            cacheCreationTokens: totalCreate,
            estimatedAPIEquivalentUSD: totalCost,
            models: models,
            repos: Array(repos.prefix(12))
        )
    }

    public static func cleanRepoName(fromCwd raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "/" else { return nil }
        let base = URL(fileURLWithPath: trimmed).lastPathComponent
        let clean = String(base.unicodeScalars.filter { $0.value >= 32 && $0.value != 127 && $0 != "/" && $0 != "\\" }.prefix(40))
        guard !clean.isEmpty, clean != ".", clean != "..", clean != "Users", clean != "home" else { return nil }
        return clean
    }

    public static func canonicalModelKey(_ raw: String) -> String {
        let lower = raw.lowercased()
        if lower.contains("opus") { return "claude-opus" }
        if lower.contains("fable") { return "claude-fable" }
        if lower.contains("sonnet") { return "claude-sonnet" }
        if lower.contains("haiku") { return "claude-haiku" }
        return lower
    }

    public static func displayName(for canonical: String) -> String {
        switch canonical {
        case "claude-opus": return "Claude Opus"
        case "claude-fable": return "Claude Fable"
        case "claude-sonnet": return "Claude Sonnet"
        case "claude-haiku": return "Claude Haiku"
        default: return canonical
        }
    }

    /// Approximate public API token pricing (USD per million tokens) for API-equivalent value display.
    /// Opus 4.5+ / 5.x models use the $5/$25 tier; legacy Opus 4.0/4.1 keeps the $15/$75 tier.
    public static func estimateCostUSD(model: String, input: Int64, output: Int64, cacheRead: Int64, cacheCreate: Int64) -> Double {
        let lower = model.lowercased()
        let key = canonicalModelKey(model)
        let rates: (input: Double, output: Double, cacheRead: Double, cacheCreate: Double)
        switch key {
        case "claude-opus":
            let isLegacyOpus4 = lower.contains("opus-4-0") || lower.contains("opus-4-1") || lower.contains("opus-4-2025")
            rates = isLegacyOpus4 ? (15.0, 75.0, 1.50, 18.75) : (5.0, 25.0, 0.50, 6.25)
        case "claude-fable":
            rates = (5.0, 25.0, 0.50, 6.25)
        case "claude-haiku":
            rates = (1.0, 5.0, 0.10, 1.25)
        default: // sonnet & unknown default
            rates = (3.0, 15.0, 0.30, 3.75)
        }
        let m = 1_000_000.0
        return (Double(input) * rates.input
            + Double(output) * rates.output
            + Double(cacheRead) * rates.cacheRead
            + Double(cacheCreate) * rates.cacheCreate) / m
    }
}
