import Darwin
import Foundation

private func satAdd(_ a: Int64, _ b: Int64) -> Int64 {
    let (res, overflow) = a.addingReportingOverflow(b)
    return overflow ? (b >= 0 ? Int64.max : Int64.min) : res
}

public struct CodexLocalSummary: Codable, Equatable, Sendable {
    public let last24h: ClaudeCodeWindowStats
    public let last7d: ClaudeCodeWindowStats
    public let scannedFiles: Int
    public let scannedAt: Date
    public var hasActivity: Bool { last7d.sessions > 0 && last7d.totalTokens > 0 }
}

public struct LocalAgentTelemetrySummary: Codable, Equatable, Sendable {
    public let claudeCode: ClaudeCodeSummary?
    public let codex: CodexLocalSummary?
    public let geminiCLI: ExtraLocalAgentSummary?
    public let opencode: ExtraLocalAgentSummary?
    public let topRepos7d: [LocalRepoStat]
    public let updatedAt: Date

    public init(claudeCode: ClaudeCodeSummary?, codex: CodexLocalSummary?,
                geminiCLI: ExtraLocalAgentSummary? = nil, opencode: ExtraLocalAgentSummary? = nil,
                topRepos7d: [LocalRepoStat], updatedAt: Date) {
        self.claudeCode = claudeCode
        self.codex = codex
        self.geminiCLI = geminiCLI
        self.opencode = opencode
        self.topRepos7d = topRepos7d
        self.updatedAt = updatedAt
    }

    public var hasActivity: Bool {
        (claudeCode?.hasActivity == true) || (codex?.hasActivity == true)
            || (geminiCLI?.hasActivity == true) || (opencode?.hasActivity == true)
    }

    public var sessions24h: Int {
        let c = claudeCode?.last24h.sessions ?? 0
        let x = codex?.last24h.sessions ?? 0
        let g = geminiCLI?.last24h.sessions ?? 0
        let o = opencode?.last24h.sessions ?? 0
        return c + x + g + o
    }

    public var sessions7d: Int {
        let c = claudeCode?.last7d.sessions ?? 0
        let x = codex?.last7d.sessions ?? 0
        let g = geminiCLI?.last7d.sessions ?? 0
        let o = opencode?.last7d.sessions ?? 0
        return c + x + g + o
    }

    public var tokens24h: Int64 {
        satAdd(satAdd(claudeCode?.last24h.totalTokens ?? 0, codex?.last24h.totalTokens ?? 0),
               satAdd(geminiCLI?.last24h.totalTokens ?? 0, opencode?.last24h.totalTokens ?? 0))
    }

    public var tokens7d: Int64 {
        satAdd(satAdd(claudeCode?.last7d.totalTokens ?? 0, codex?.last7d.totalTokens ?? 0),
               satAdd(geminiCLI?.last7d.totalTokens ?? 0, opencode?.last7d.totalTokens ?? 0))
    }

    public var estimatedAPIEquivalent24hUSD: Double {
        let c: Double = claudeCode?.last24h.estimatedAPIEquivalentUSD ?? 0
        let x: Double = codex?.last24h.estimatedAPIEquivalentUSD ?? 0
        let g: Double = geminiCLI?.last24h.estimatedAPIEquivalentUSD ?? 0
        let o: Double = opencode?.last24h.estimatedAPIEquivalentUSD ?? 0
        return c + x + g + o
    }

    public var estimatedAPIEquivalent7dUSD: Double {
        let c: Double = claudeCode?.last7d.estimatedAPIEquivalentUSD ?? 0
        let x: Double = codex?.last7d.estimatedAPIEquivalentUSD ?? 0
        let g: Double = geminiCLI?.last7d.estimatedAPIEquivalentUSD ?? 0
        let o: Double = opencode?.last7d.estimatedAPIEquivalentUSD ?? 0
        return c + x + g + o
    }

    public var combinedCacheHitPercent7d: Double? {
        let windows = [claudeCode?.last7d, codex?.last7d, geminiCLI?.last7d, opencode?.last7d].compactMap { $0 }
        var totalRead: Int64 = 0
        var totalIn: Int64 = 0
        for w in windows {
            totalRead = satAdd(totalRead, w.cacheReadTokens)
            totalIn = satAdd(totalIn, satAdd(w.inputTokens, satAdd(w.cacheReadTokens, w.cacheCreationTokens)))
        }
        guard totalIn > 0 else { return nil }
        return Double(totalRead) / Double(totalIn) * 100.0
    }

    public static func combine(claude: ClaudeCodeSummary?, codex: CodexLocalSummary?,
                               geminiCLI: ExtraLocalAgentSummary? = nil, opencode: ExtraLocalAgentSummary? = nil,
                               at now: Date = Date()) -> LocalAgentTelemetrySummary {
        var repoMap: [String: LocalRepoStat] = [:]
        let sources = [claude?.last7d.repos, codex?.last7d.repos, geminiCLI?.last7d.repos, opencode?.last7d.repos].compactMap { $0 }
        for list in sources {
            for repo in list {
                if let existing = repoMap[repo.name] {
                    repoMap[repo.name] = LocalRepoStat(
                        name: repo.name,
                        claudeTokens: satAdd(existing.claudeTokens, repo.claudeTokens),
                        codexTokens: satAdd(existing.codexTokens, repo.codexTokens),
                        otherTokens: satAdd(existing.otherTokens, repo.otherTokens),
                        sessions: existing.sessions + repo.sessions,
                        estimatedAPIEquivalentUSD: existing.estimatedAPIEquivalentUSD + repo.estimatedAPIEquivalentUSD
                    )
                } else {
                    repoMap[repo.name] = repo
                }
            }
        }
        let sorted = repoMap.values.sorted { lhs, rhs in
            if lhs.totalTokens != rhs.totalTokens { return lhs.totalTokens > rhs.totalTokens }
            return lhs.name < rhs.name
        }
        return LocalAgentTelemetrySummary(
            claudeCode: claude,
            codex: codex,
            geminiCLI: geminiCLI,
            opencode: opencode,
            topRepos7d: Array(sorted.prefix(10)),
            updatedAt: now
        )
    }
}

/// O(1)-memory local scanner for Codex CLI / Codex Desktop rollout JSONL files under `~/.codex/sessions`.
/// Reads only the file head (for session_meta & cwd) and tail (for cumulative total_token_usage) so
/// even 300 MB+ rollout logs parse in under a millisecond with zero conversation text retained.
public final class CodexLocalTelemetryScanner: @unchecked Sendable {
    public static let shared = CodexLocalTelemetryScanner()
    private static let maxFilesScanned = 2_000
    private static let headBytes = 32 * 1024
    private static let tailInitialBytes = 256 * 1024
    private static let tailFallbackBytes = 2 * 1024 * 1024
    private static let tokenNeedle = Data("\"token_count\"".utf8)
    private static let metaNeedle = Data("\"session_meta\"".utf8)
    private static let turnNeedle = Data("\"turn_context\"".utf8)

    private struct SessionRecord: Sendable {
        let sessionID: String
        let timestamp: TimeInterval
        let repoName: String?
        let model: String
        let uncachedInputTokens: Int64
        let cachedInputTokens: Int64
        let cacheWriteTokens: Int64
        let outputTokens: Int64
    }

    private struct CachedSession: Sendable {
        let mtime: TimeInterval
        let size: UInt64
        let record: SessionRecord?
    }

    private let lock = NSLock()
    private var cache: [String: CachedSession] = [:]

    public init() {}

    public static var defaultSessionsDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex", isDirectory: true)
            .appendingPathComponent("sessions", isDirectory: true)
    }

    public func scan(sessionsDirectory: URL = defaultSessionsDirectory, at now: Date = Date()) -> CodexLocalSummary? {
        var rootStat = stat()
        guard lstat(sessionsDirectory.path, &rootStat) == 0,
              (rootStat.st_mode & S_IFMT) == S_IFDIR else {
            return nil
        }

        let cutoff7d = now.timeIntervalSince1970 - 7 * 86_400
        let cutoff24h = now.timeIntervalSince1970 - 86_400
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: sessionsDirectory,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey, .contentModificationDateKey, .fileSizeKey],
            options: [.skipsPackageDescendants]
        ) else {
            return nil
        }

        var candidates: [(url: URL, mtime: TimeInterval, size: UInt64)] = []
        // Compute UTC calendar lower bound (with 2-day TZ cushion) for fast YYYY/MM/DD pruning.
        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = TimeZone(secondsFromGMT: 0)!
        let minDate = now.addingTimeInterval(-9 * 86_400)
        let minComps = utcCal.dateComponents([.year, .month, .day], from: minDate)
        let minY = minComps.year ?? 2000
        let minYM = minY * 100 + (minComps.month ?? 1)
        let minYMD = minYM * 100 + (minComps.day ?? 1)
        let rootPath = sessionsDirectory.standardizedFileURL.path

        while let item = enumerator.nextObject() as? URL {
            if candidates.count >= Self.maxFilesScanned { break }
            guard let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey, .contentModificationDateKey, .fileSizeKey]) else {
                continue
            }
            if values.isSymbolicLink == true {
                if values.isDirectory == true { enumerator.skipDescendants() }
                continue
            }
            if values.isDirectory == true {
                let rel = item.standardizedFileURL.path.replacingOccurrences(of: rootPath, with: "")
                let parts = rel.split(separator: "/")
                if parts.count == 1, let y = Int(parts[0]), parts[0].count == 4, y < minY {
                    enumerator.skipDescendants()
                } else if parts.count == 2, let y = Int(parts[0]), let m = Int(parts[1]), parts[0].count == 4, y * 100 + m < minYM {
                    enumerator.skipDescendants()
                } else if parts.count == 3, let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]), parts[0].count == 4, y * 10000 + m * 100 + d < minYMD {
                    enumerator.skipDescendants()
                }
                continue
            }
            guard values.isRegularFile == true, item.pathExtension == "jsonl" else { continue }
            let size = UInt64(max(0, values.fileSize ?? 0))
            guard size > 0 else { continue }
            let mtime = values.contentModificationDate?.timeIntervalSince1970 ?? 0
            if mtime > 0, mtime < cutoff7d - 3600 { continue }
            candidates.append((item, mtime, size))
        }

        guard !candidates.isEmpty else {
            return CodexLocalSummary(last24h: .empty, last7d: .empty, scannedFiles: 0, scannedAt: now)
        }

        let isoFrac = ISO8601DateFormatter()
        isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoPlain = ISO8601DateFormatter()
        isoPlain.formatOptions = [.withInternetDateTime]

        var activePaths: Set<String> = []
        var records7d: [SessionRecord] = []
        for entry in candidates {
            activePaths.insert(entry.url.path)
            if let record = recordForFile(url: entry.url, mtime: entry.mtime, size: entry.size, isoFrac: isoFrac, isoPlain: isoPlain),
               record.timestamp >= cutoff7d && record.timestamp <= now.timeIntervalSince1970 + 300 {
                records7d.append(record)
            }
        }

        lock.withLock {
            if cache.count > activePaths.count + 256 {
                cache = cache.filter { activePaths.contains($0.key) }
            }
        }

        let records24h = records7d.filter { $0.timestamp >= cutoff24h }
        return CodexLocalSummary(
            last24h: aggregate(records24h),
            last7d: aggregate(records7d),
            scannedFiles: candidates.count,
            scannedAt: now
        )
    }

    private func recordForFile(url: URL, mtime: TimeInterval, size: UInt64,
                               isoFrac: ISO8601DateFormatter, isoPlain: ISO8601DateFormatter) -> SessionRecord? {
        let path = url.path
        if let cached = lock.withLock({ cache[path] }), cached.mtime == mtime, cached.size == size {
            return cached.record
        }
        let parsed = autoreleasepool {
            parseRolloutFile(at: url, fallbackTimestamp: mtime, isoFrac: isoFrac, isoPlain: isoPlain)
        }
        lock.withLock {
            cache[path] = CachedSession(mtime: mtime, size: size, record: parsed)
        }
        return parsed
    }

    private func readSlice(fd: Int32, offset: off_t, length: Int) -> Data {
        guard length > 0, lseek(fd, offset, SEEK_SET) == offset else { return Data() }
        var data = Data(count: length)
        var total = 0
        while total < length {
            let n = data.withUnsafeMutableBytes { raw -> ssize_t in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.read(fd, base.advanced(by: total), length - total)
            }
            if n < 0 {
                if errno == EINTR { continue }
                break
            }
            if n == 0 { break }
            total += n
        }
        if total < length { data.count = total }
        return data
    }

    private func parseRolloutFile(at url: URL, fallbackTimestamp: TimeInterval,
                                  isoFrac: ISO8601DateFormatter, isoPlain: ISO8601DateFormatter) -> SessionRecord? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG,
              st.st_uid == geteuid(), st.st_size > 0 else {
            return nil
        }

        let fileSize = Int64(st.st_size)
        let headLen = Int(min(fileSize, Int64(Self.headBytes)))
        let headData = readSlice(fd: fd, offset: 0, length: headLen)

        var sessionID = url.deletingPathExtension().lastPathComponent
        var repoName: String?
        var model = "codex"

        func inspectMetaLines(_ data: Data) {
            var start = data.startIndex
            while start < data.endIndex {
                let end = data[start...].firstIndex(of: 10) ?? data.endIndex
                let slice = data[start..<end]
                start = end < data.endIndex ? data.index(after: end) : data.endIndex
                guard slice.count > 16,
                      slice.range(of: Self.metaNeedle) != nil || slice.range(of: Self.turnNeedle) != nil,
                      let obj = try? JSONSerialization.jsonObject(with: slice) as? [String: Any],
                      let type = obj["type"] as? String,
                      let payload = obj["payload"] as? [String: Any] else { continue }
                if type == "session_meta" {
                    if let sid = payload["id"] as? String, !sid.isEmpty { sessionID = sid }
                    if let cwd = payload["cwd"] as? String, repoName == nil {
                        repoName = ClaudeCodeTelemetryScanner.cleanRepoName(fromCwd: cwd)
                    }
                } else if type == "turn_context" {
                    if let m = payload["model"] as? String, !m.isEmpty { model = m }
                    if let cwd = payload["cwd"] as? String, repoName == nil {
                        repoName = ClaudeCodeTelemetryScanner.cleanRepoName(fromCwd: cwd)
                    }
                }
            }
        }

        inspectMetaLines(headData)

        // Reverse scan tail to locate the latest token_count & turn_context in minimal JSON decodes.
        func scanTailForTotals(windowSize: Int) -> (ts: TimeInterval, uncachedIn: Int64, cachedIn: Int64, cacheWr: Int64, out: Int64, model: String?)? {
            let len = Int(min(fileSize, Int64(windowSize)))
            let offset = fileSize - Int64(len)
            let data = offset == 0 && len == headLen ? headData : readSlice(fd: fd, offset: offset, length: len)
            var minStart = data.startIndex
            if offset > 0, let firstNL = data.firstIndex(of: 10) {
                minStart = data.index(after: firstNL)
            }
            var found: (ts: TimeInterval, uncachedIn: Int64, cachedIn: Int64, cacheWr: Int64, out: Int64, model: String?)?
            var tailModel: String?
            var lineEnd = data.endIndex
            while lineEnd > minStart {
                let prevIdx = data.index(before: lineEnd)
                let sliceStart: Data.Index
                if let nl = data[minStart..<lineEnd].lastIndex(of: 10) {
                    if nl == prevIdx {
                        lineEnd = nl
                        continue
                    }
                    sliceStart = data.index(after: nl)
                } else {
                    sliceStart = minStart
                }
                let slice = data[sliceStart..<lineEnd]
                lineEnd = sliceStart > minStart ? data.index(before: sliceStart) : minStart
                guard slice.count > 20 else { continue }

                if found == nil, slice.range(of: Self.tokenNeedle) != nil {
                    guard let obj = try? JSONSerialization.jsonObject(with: slice) as? [String: Any],
                          let payload = obj["payload"] as? [String: Any],
                          (payload["type"] as? String) == "token_count",
                          let info = payload["info"] as? [String: Any],
                          let totals = info["total_token_usage"] as? [String: Any] else { continue }
                    let rawInput = max(0, (totals["input_tokens"] as? NSNumber)?.int64Value ?? 0)
                    let cached = max(0, (totals["cached_input_tokens"] as? NSNumber)?.int64Value ?? 0)
                    let cacheWr = max(0, (totals["cache_write_input_tokens"] as? NSNumber)?.int64Value ?? 0)
                    let output = max(0, (totals["output_tokens"] as? NSNumber)?.int64Value ?? 0)
                    let uncached = max(0, rawInput - cached)
                    guard satAdd(satAdd(uncached, cached), satAdd(cacheWr, output)) > 0 else { continue }
                    let ts: TimeInterval
                    if let tsStr = obj["timestamp"] as? String,
                       let d = isoFrac.date(from: tsStr) ?? isoPlain.date(from: tsStr) {
                        ts = d.timeIntervalSince1970
                    } else {
                        ts = fallbackTimestamp
                    }
                    found = (ts, uncached, cached, cacheWr, output, tailModel)
                    if tailModel != nil && repoName != nil { break }
                } else if tailModel == nil || repoName == nil,
                          slice.count < 4096,
                          slice.range(of: Self.turnNeedle) != nil,
                          let obj = try? JSONSerialization.jsonObject(with: slice) as? [String: Any],
                          (obj["type"] as? String) == "turn_context",
                          let payload = obj["payload"] as? [String: Any] {
                    if tailModel == nil, let m = payload["model"] as? String, !m.isEmpty { tailModel = m }
                    if repoName == nil, let cwd = payload["cwd"] as? String {
                        repoName = ClaudeCodeTelemetryScanner.cleanRepoName(fromCwd: cwd)
                    }
                    if var f = found {
                        if f.model == nil { f.model = tailModel; found = f }
                        if tailModel != nil && repoName != nil { break }
                    }
                }
            }
            return found
        }

        let hit = scanTailForTotals(windowSize: Self.tailInitialBytes)
            ?? (fileSize > Int64(Self.tailInitialBytes) ? scanTailForTotals(windowSize: Self.tailFallbackBytes) : nil)
        guard let hit else { return nil }
        return SessionRecord(
            sessionID: sessionID,
            timestamp: hit.ts,
            repoName: repoName,
            model: hit.model ?? model,
            uncachedInputTokens: hit.uncachedIn,
            cachedInputTokens: hit.cachedIn,
            cacheWriteTokens: hit.cacheWr,
            outputTokens: hit.out
        )
    }

    private func aggregate(_ records: [SessionRecord]) -> ClaudeCodeWindowStats {
        guard !records.isEmpty else { return .empty }
        var totalIn: Int64 = 0
        var totalOut: Int64 = 0
        var totalRead: Int64 = 0
        var totalCreate: Int64 = 0
        var totalCost = 0.0

        struct ModelAcc {
            var displayName: String
            var count = 0
            var input: Int64 = 0
            var output: Int64 = 0
            var read: Int64 = 0
            var create: Int64 = 0
            var cost = 0.0
        }
        struct RepoAcc {
            var sessions = 0
            var tokens: Int64 = 0
            var cost = 0.0
        }
        var byModel: [String: ModelAcc] = [:]
        var byRepo: [String: RepoAcc] = [:]

        for r in records {
            totalIn = satAdd(totalIn, r.uncachedInputTokens)
            totalOut = satAdd(totalOut, r.outputTokens)
            totalRead = satAdd(totalRead, r.cachedInputTokens)
            totalCreate = satAdd(totalCreate, r.cacheWriteTokens)
            let cost = Self.estimateCostUSD(model: r.model, uncachedInput: r.uncachedInputTokens,
                                            output: r.outputTokens, cachedInput: r.cachedInputTokens)
            totalCost += cost

            let mkey = r.model.lowercased()
            var macc = byModel[mkey] ?? ModelAcc(displayName: r.model)
            macc.count += 1
            macc.input = satAdd(macc.input, r.uncachedInputTokens)
            macc.output = satAdd(macc.output, r.outputTokens)
            macc.read = satAdd(macc.read, r.cachedInputTokens)
            macc.create = satAdd(macc.create, r.cacheWriteTokens)
            macc.cost += cost
            byModel[mkey] = macc

            if let repo = r.repoName {
                var racc = byRepo[repo] ?? RepoAcc()
                racc.sessions += 1
                racc.tokens = satAdd(racc.tokens, satAdd(satAdd(r.uncachedInputTokens, r.cachedInputTokens), satAdd(r.cacheWriteTokens, r.outputTokens)))
                racc.cost += cost
                byRepo[repo] = racc
            }
        }

        let models = byModel.map { key, acc in
            ClaudeCodeModelStat(
                model: key, displayName: acc.displayName, messages: acc.count,
                inputTokens: acc.input, outputTokens: acc.output,
                cacheReadTokens: acc.read, cacheCreationTokens: acc.create,
                estimatedAPIEquivalentUSD: acc.cost
            )
        }.sorted { $0.totalTokens > $1.totalTokens }

        let repos = byRepo.map { name, acc in
            LocalRepoStat(
                name: name, claudeTokens: 0, codexTokens: acc.tokens,
                sessions: acc.sessions, estimatedAPIEquivalentUSD: acc.cost
            )
        }.sorted { lhs, rhs in
            if lhs.totalTokens != rhs.totalTokens { return lhs.totalTokens > rhs.totalTokens }
            return lhs.name < rhs.name
        }

        return ClaudeCodeWindowStats(
            sessions: records.count,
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

    /// Approximate OpenAI API rates (USD per 1M tokens) for API-equivalent value display.
    public static func estimateCostUSD(model: String, uncachedInput: Int64, output: Int64, cachedInput: Int64) -> Double {
        let lower = model.lowercased()
        let rates: (input: Double, output: Double, cached: Double)
        if lower.contains("mini") || lower.contains("nano") {
            rates = (0.40, 1.60, 0.10)
        } else if lower.contains("pro") {
            rates = (15.0, 60.0, 1.50)
        } else {
            // Standard flagship GPT / Codex tier (~$2.50 in / $10 out / $0.25 cached read)
            rates = (2.50, 10.0, 0.25)
        }
        let m = 1_000_000.0
        return (Double(uncachedInput) * rates.input
            + Double(output) * rates.output
            + Double(cachedInput) * rates.cached) / m
    }
}
