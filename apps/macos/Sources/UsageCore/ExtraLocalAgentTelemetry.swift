import Darwin
import Foundation
import SQLite3

private func satAddExtra(_ a: Int64, _ b: Int64) -> Int64 {
    let (res, overflow) = a.addingReportingOverflow(b)
    return overflow ? (b >= 0 ? Int64.max : Int64.min) : res
}

public struct ExtraLocalAgentSummary: Codable, Equatable, Sendable {
    public let agent: String
    public let last24h: ClaudeCodeWindowStats
    public let last7d: ClaudeCodeWindowStats
    public let scannedFiles: Int
    public let scannedAt: Date
    public var hasActivity: Bool { last7d.messages > 0 && last7d.totalTokens > 0 }
}

/// Zero-network, symlink-safe (`O_NOFOLLOW | O_NONBLOCK` + UID) local scanners for
/// Gemini CLI (`~/.gemini/tmp/*/chats/session-*.json[l]`) and OpenCode (`~/.local/share/opencode/storage/message/**/*.json`).
public final class ExtraLocalAgentScanner: @unchecked Sendable {
    public static let shared = ExtraLocalAgentScanner()
    private static let maxGeminiFiles = 2_000
    private static let maxOpenCodeFiles = 4_000
    private static let maxGeminiJSONBytes: UInt64 = 16 * 1024 * 1024
    private static let maxOpenCodeJSONBytes: UInt64 = 2 * 1024 * 1024
    private static let maxOpenCodeDBBytes: UInt64 = 512 * 1024 * 1024
    private static let maxLineBytes = 256 * 1024

    private struct TurnRecord: Sendable {
        let timestamp: TimeInterval
        let sessionID: String
        let repoName: String?
        let model: String
        let inputTokens: Int64
        let outputTokens: Int64
        let cacheReadTokens: Int64
        let cacheCreateTokens: Int64
        let explicitCostUSD: Double?
    }

    private struct CachedFile: Sendable {
        let mtime: TimeInterval
        let size: UInt64
        let records: [TurnRecord]
    }

    private let lock = NSLock()
    private var geminiCache: [String: CachedFile] = [:]
    private var openCodeCache: [String: CachedFile] = [:]

    public static var defaultGeminiCLIDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini", isDirectory: true)
            .appendingPathComponent("tmp", isDirectory: true)
    }

    public static var defaultOpenCodeDirectory: URL {
        var candidates: [URL] = []
        if let xdg = ProcessInfo.processInfo.environment["XDG_DATA_HOME"], !xdg.isEmpty {
            candidates.append(URL(fileURLWithPath: xdg, isDirectory: true).appendingPathComponent("opencode", isDirectory: true))
        }
        candidates.append(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share/opencode", isDirectory: true))
        for base in candidates {
            let db = base.appendingPathComponent("opencode.db")
            let msg = base.appendingPathComponent("storage/message", isDirectory: true)
            if FileManager.default.fileExists(atPath: db.path) || FileManager.default.fileExists(atPath: msg.path) {
                return base
            }
        }
        return candidates.last!
    }

    public func scanGeminiCLI(root: URL = defaultGeminiCLIDirectory, now: Date = Date()) -> ExtraLocalAgentSummary? {
        guard isSafeDirectory(root) else { return nil }
        let cutoff7d = now.timeIntervalSince1970 - 7 * 86_400
        let cutoff24h = now.timeIntervalSince1970 - 86_400
        let files = collectFiles(root: root, minMtime: cutoff7d - 3600, maxFiles: Self.maxGeminiFiles, mode: .gemini)
        guard !files.isEmpty else {
            return ExtraLocalAgentSummary(agent: "gemini-cli", last24h: .empty, last7d: .empty, scannedFiles: 0, scannedAt: now)
        }
        var records7d: [TurnRecord] = []
        var active = Set<String>()
        for f in files {
            active.insert(f.path)
            let parsed = cachedGeminiRecords(path: f.path, mtime: f.mtime, size: f.size)
            for r in parsed where r.timestamp >= cutoff7d && r.timestamp <= now.timeIntervalSince1970 + 300 {
                records7d.append(r)
            }
        }
        lock.withLock {
            if geminiCache.count > active.count + 256 {
                geminiCache = geminiCache.filter { active.contains($0.key) }
            }
        }
        let records24h = records7d.filter { $0.timestamp >= cutoff24h }
        return ExtraLocalAgentSummary(
            agent: "gemini-cli",
            last24h: aggregate(records24h, isGemini: true),
            last7d: aggregate(records7d, isGemini: true),
            scannedFiles: files.count,
            scannedAt: now
        )
    }

    public func scanOpenCode(root: URL = defaultOpenCodeDirectory, now: Date = Date()) -> ExtraLocalAgentSummary? {
        guard isSafeDirectory(root) else { return nil }
        let cutoff7d = now.timeIntervalSince1970 - 7 * 86_400
        let cutoff24h = now.timeIntervalSince1970 - 86_400
        var records7d: [TurnRecord] = []
        var scannedCount = 0

        // 1. OpenCode v2 SQLite database (`opencode.db`) strictly read-only via system SQLite3.
        let directDB = root.appendingPathComponent("opencode.db")
        let parentDB = root.lastPathComponent == "message"
            ? root.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("opencode.db")
            : nil
        let dbURL: URL? = FileManager.default.fileExists(atPath: directDB.path)
            ? directDB
            : (parentDB.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil })
        if let dbURL {
            let dbRecs = scanOpenCodeSQLite(dbURL: dbURL, cutoff7d: cutoff7d, maxTS: now.timeIntervalSince1970 + 300)
            if !dbRecs.isEmpty {
                scannedCount += 1
                records7d.append(contentsOf: dbRecs)
            }
        }

        // 2. OpenCode legacy/JSON message storage (`storage/message/**/*.json` or directly under `root`).
        let msgSubdir = root.appendingPathComponent("storage/message", isDirectory: true)
        let msgRoot = isSafeDirectory(msgSubdir) ? msgSubdir : root
        let files = collectFiles(root: msgRoot, minMtime: cutoff7d - 3600, maxFiles: Self.maxOpenCodeFiles, mode: .openCode)
        if !files.isEmpty {
            scannedCount += files.count
            var active = Set<String>()
            for f in files {
                active.insert(f.path)
                let parsed = cachedOpenCodeRecords(path: f.path, mtime: f.mtime, size: f.size)
                for r in parsed where r.timestamp >= cutoff7d && r.timestamp <= now.timeIntervalSince1970 + 300 {
                    records7d.append(r)
                }
            }
            lock.withLock {
                if openCodeCache.count > active.count + 256 {
                    openCodeCache = openCodeCache.filter { active.contains($0.key) || $0.key.hasSuffix("opencode.db") }
                }
            }
        }

        if records7d.isEmpty && scannedCount == 0 {
            return ExtraLocalAgentSummary(agent: "opencode", last24h: .empty, last7d: .empty, scannedFiles: 0, scannedAt: now)
        }
        let records24h = records7d.filter { $0.timestamp >= cutoff24h }
        return ExtraLocalAgentSummary(
            agent: "opencode",
            last24h: aggregate(records24h, isGemini: false),
            last7d: aggregate(records7d, isGemini: false),
            scannedFiles: scannedCount,
            scannedAt: now
        )
    }

    private func scanOpenCodeSQLite(dbURL: URL, cutoff7d: TimeInterval, maxTS: TimeInterval) -> [TurnRecord] {
        var st = stat()
        guard lstat(dbURL.path, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_uid == geteuid(),
              st.st_size > 0,
              UInt64(st.st_size) <= Self.maxOpenCodeDBBytes else { return [] }
        let dbMtime = TimeInterval(st.st_mtimespec.tv_sec) + TimeInterval(st.st_mtimespec.tv_nsec) / 1e9
        var walSt = stat()
        let hasWal = lstat(dbURL.path + "-wal", &walSt) == 0 && (walSt.st_mode & S_IFMT) == S_IFREG && walSt.st_uid == geteuid()
        let walMtime = hasWal ? (TimeInterval(walSt.st_mtimespec.tv_sec) + TimeInterval(walSt.st_mtimespec.tv_nsec) / 1e9) : 0
        let cacheMtime = max(dbMtime, walMtime)
        let cacheSize = UInt64(st.st_size) + (hasWal ? UInt64(max(0, walSt.st_size)) : 0)

        if let hit = lock.withLock({ openCodeCache[dbURL.path] }), hit.mtime == cacheMtime, hit.size == cacheSize {
            return hit.records.filter { $0.timestamp >= cutoff7d && $0.timestamp <= maxTS }
        }

        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(dbURL.path, &db, flags, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return []
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 500)

        let sql = """
        SELECT m.session_id, m.time_created, m.data, COALESCE(s.directory, '')
        FROM message m
        LEFT JOIN session s ON s.id = m.session_id
        WHERE m.time_created >= ?1
        ORDER BY m.time_created DESC
        LIMIT 20000;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }

        let cutoffMs = Int64(max(0, cutoff7d - 3600) * 1000.0)
        sqlite3_bind_int64(stmt, 1, cutoffMs)

        var parsed: [TurnRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let sid = sqlite3_column_text(stmt, 0).map { String(cString: $0) }
            let createdMs = sqlite3_column_int64(stmt, 1)
            guard let dataPtr = sqlite3_column_text(stmt, 2) else { continue }
            let dir = sqlite3_column_text(stmt, 3).map { String(cString: $0) }
            let blob = Data(String(cString: dataPtr).utf8)
            let fallbackTS = createdMs > 10_000_000_000 ? TimeInterval(createdMs) / 1000.0 : (createdMs > 0 ? TimeInterval(createdMs) : cacheMtime)
            if let rec = parseOpenCodeData(blob, fallbackSID: sid, fallbackCwd: dir, fallbackTS: fallbackTS) {
                parsed.append(rec)
            }
        }
        lock.withLock { openCodeCache[dbURL.path] = CachedFile(mtime: cacheMtime, size: cacheSize, records: parsed) }
        return parsed.filter { $0.timestamp >= cutoff7d && $0.timestamp <= maxTS }
    }

    private enum ScanMode { case gemini, openCode }
    private struct FileCandidate { let path: String; let mtime: TimeInterval; let size: UInt64 }

    private func isSafeDirectory(_ url: URL) -> Bool {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return false }
        let kind = st.st_mode & S_IFMT
        return kind == S_IFDIR && st.st_uid == geteuid()
    }

    private func collectFiles(root: URL, minMtime: TimeInterval, maxFiles: Int, mode: ScanMode) -> [FileCandidate] {
        var out: [FileCandidate] = []
        func walk(_ dir: URL, depth: Int) {
            guard depth <= 4, out.count < maxFiles else { return }
            guard let items = try? FileManager.default.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey, .contentModificationDateKey, .fileSizeKey],
                options: [.skipsPackageDescendants]
            ) else { return }
            for item in items {
                guard out.count < maxFiles else { break }
                guard let vals = try? item.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey, .contentModificationDateKey, .fileSizeKey]) else { continue }
                if vals.isSymbolicLink == true { continue }
                if vals.isDirectory == true {
                    walk(item, depth: depth + 1)
                    continue
                }
                guard vals.isRegularFile == true else { continue }
                let name = item.lastPathComponent
                switch mode {
                case .gemini:
                    guard item.deletingLastPathComponent().lastPathComponent == "chats",
                          name.hasPrefix("session-"),
                          name.hasSuffix(".json") || name.hasSuffix(".jsonl") else { continue }
                case .openCode:
                    guard name.hasSuffix(".json") else { continue }
                }
                let mtime = vals.contentModificationDate?.timeIntervalSince1970 ?? 0
                guard mtime >= minMtime else { continue }
                out.append(FileCandidate(path: item.path, mtime: mtime, size: UInt64(max(0, vals.fileSize ?? 0))))
            }
        }
        walk(root, depth: 0)
        return out
    }

    private func safeReadData(path: String, maxBytes: UInt64) -> Data? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_uid == geteuid(),
              st.st_size > 0,
              UInt64(st.st_size) <= maxBytes else { return nil }
        var data = Data(capacity: min(Int(st.st_size), 512 * 1024))
        var buf = [UInt8](repeating: 0, count: 65_536)
        while data.count < Int(maxBytes) {
            let n = buf.withUnsafeMutableBytes { ptr in
                Darwin.read(fd, ptr.baseAddress, min(65_536, Int(maxBytes) - data.count))
            }
            if n > 0 {
                data.append(buf, count: n)
            } else if n == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }
        return data
    }

    private func cachedGeminiRecords(path: String, mtime: TimeInterval, size: UInt64) -> [TurnRecord] {
        if let hit = lock.withLock({ geminiCache[path] }), hit.mtime == mtime, hit.size == size {
            return hit.records
        }
        let parsed = autoreleasepool { parseGeminiFile(path: path, fallbackTS: mtime) }
        lock.withLock { geminiCache[path] = CachedFile(mtime: mtime, size: size, records: parsed) }
        return parsed
    }

    private func cachedOpenCodeRecords(path: String, mtime: TimeInterval, size: UInt64) -> [TurnRecord] {
        if let hit = lock.withLock({ openCodeCache[path] }), hit.mtime == mtime, hit.size == size {
            return hit.records
        }
        let parsed = autoreleasepool { parseOpenCodeFile(path: path, fallbackTS: mtime) }
        lock.withLock { openCodeCache[path] = CachedFile(mtime: mtime, size: size, records: parsed) }
        return parsed
    }

    private func isHexHash(_ s: String) -> Bool {
        s.count >= 16 && s.unicodeScalars.allSatisfy { CharacterSet(charactersIn: "0123456789abcdefABCDEF").contains($0) }
    }

    private func parseGeminiFile(path: String, fallbackTS: TimeInterval) -> [TurnRecord] {
        guard let data = safeReadData(path: path, maxBytes: Self.maxGeminiJSONBytes) else { return [] }
        let url = URL(fileURLWithPath: path)
        let defaultSID = url.deletingPathExtension().lastPathComponent
        let parentName = url.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
        let fallbackRepo: String? = isHexHash(parentName) ? nil : ClaudeCodeTelemetryScanner.cleanRepoName(fromCwd: parentName)
        let isoFrac = ISO8601DateFormatter()
        isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoPlain = ISO8601DateFormatter()
        isoPlain.formatOptions = [.withInternetDateTime]
        func parseTS(_ raw: Any?) -> TimeInterval? {
            guard let s = raw as? String else { return nil }
            return (isoFrac.date(from: s) ?? isoPlain.date(from: s))?.timeIntervalSince1970
        }

        var seenIDs = Set<String>()
        func makeRecord(_ msg: [String: Any], sid: String, repo: String?, defaultTS: TimeInterval) -> TurnRecord? {
            if let kind = ((msg["type"] as? String) ?? (msg["role"] as? String))?.lowercased(),
               kind == "user" || kind == "system" { return nil }
            guard let tok = msg["tokens"] as? [String: Any] else { return nil }
            let rawIn = max(0, (tok["input"] as? NSNumber)?.int64Value ?? 0)
            let cached = max(max(0, (tok["cached"] as? NSNumber)?.int64Value ?? 0),
                             max(0, (tok["cacheRead"] as? NSNumber)?.int64Value ?? 0))
            let uncached = max(0, rawIn - cached)
            let rawOut = max(0, (tok["output"] as? NSNumber)?.int64Value ?? 0)
            let thoughts = max(max(0, (tok["thoughts"] as? NSNumber)?.int64Value ?? 0),
                               max(0, (tok["thought"] as? NSNumber)?.int64Value ?? 0))
            let out = satAddExtra(rawOut, thoughts)
            guard satAddExtra(satAddExtra(uncached, cached), out) > 0 else { return nil }
            if let mid = msg["id"] as? String, !mid.isEmpty {
                guard seenIDs.insert(mid).inserted else { return nil }
            }
            let model = (msg["model"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "gemini-2.5-pro"
            let msgRepo = (msg["cwd"] as? String).flatMap(ClaudeCodeTelemetryScanner.cleanRepoName(fromCwd:)) ?? repo
            return TurnRecord(
                timestamp: parseTS(msg["timestamp"]) ?? defaultTS,
                sessionID: sid,
                repoName: msgRepo,
                model: model,
                inputTokens: uncached,
                outputTokens: out,
                cacheReadTokens: cached,
                cacheCreateTokens: 0,
                explicitCostUSD: nil
            )
        }

        if path.hasSuffix(".jsonl") {
            var out: [TurnRecord] = []
            var sid = defaultSID
            var repo = fallbackRepo
            var idx = data.startIndex
            while idx < data.endIndex {
                let nl = data[idx...].firstIndex(of: 10) ?? data.endIndex
                let slice = data[idx..<nl]
                idx = nl < data.endIndex ? data.index(after: nl) : data.endIndex
                guard slice.count > 16, slice.count <= Self.maxLineBytes,
                      let obj = try? JSONSerialization.jsonObject(with: slice) as? [String: Any] else { continue }
                if let s = obj["sessionId"] as? String, !s.isEmpty { sid = s }
                if let c = obj["cwd"] as? String, let r = ClaudeCodeTelemetryScanner.cleanRepoName(fromCwd: c) { repo = r }
                if let rec = makeRecord(obj, sid: sid, repo: repo, defaultTS: fallbackTS) { out.append(rec) }
            }
            return out
        }

        guard let rootObj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let messages = rootObj["messages"] as? [[String: Any]] else { return [] }
        let sid = (rootObj["sessionId"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? defaultSID
        let sessionTS = parseTS(rootObj["startTime"]) ?? fallbackTS
        let rawRepo = (rootObj["cwd"] as? String) ?? (rootObj["projectRoot"] as? String)
        let repo = rawRepo.flatMap(ClaudeCodeTelemetryScanner.cleanRepoName(fromCwd:)) ?? fallbackRepo
        return messages.compactMap { makeRecord($0, sid: sid, repo: repo, defaultTS: sessionTS) }
    }

    private func parseOpenCodeData(_ data: Data, fallbackSID: String?, fallbackCwd: String?, fallbackTS: TimeInterval) -> TurnRecord? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let role = obj["role"] as? String, role.lowercased() != "assistant" { return nil }
        guard let tok = obj["tokens"] as? [String: Any] else { return nil }
        let input = max(0, (tok["input"] as? NSNumber)?.int64Value ?? 0)
        let rawOut = max(0, (tok["output"] as? NSNumber)?.int64Value ?? 0)
        let reasoning = max(0, (tok["reasoning"] as? NSNumber)?.int64Value ?? 0)
        let cache = tok["cache"] as? [String: Any]
        let cacheRead = max(0, (cache?["read"] as? NSNumber)?.int64Value ?? 0)
        let cacheWrite = max(0, (cache?["write"] as? NSNumber)?.int64Value ?? 0)
        let output = satAddExtra(rawOut, reasoning)
        guard satAddExtra(satAddExtra(input, output), satAddExtra(cacheRead, cacheWrite)) > 0 else { return nil }

        var ts = fallbackTS
        if let time = obj["time"] as? [String: Any],
           let raw = time["completed"] ?? time["created"] {
            if let num = raw as? NSNumber {
                let v = num.doubleValue
                ts = v > 10_000_000_000 ? v / 1000.0 : v
            } else if let s = raw as? String {
                let iso = ISO8601DateFormatter()
                iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                if let d = iso.date(from: s) { ts = d.timeIntervalSince1970 }
            }
        }
        let rawSID = (obj["sessionID"] as? String) ?? (obj["sessionId"] as? String)
        let sid = rawSID.flatMap { $0.isEmpty ? nil : $0 } ?? (fallbackSID.flatMap { $0.isEmpty ? nil : $0 }) ?? "opencode"
        let rawModel = (obj["modelID"] as? String) ?? (obj["model"] as? String)
        let model = rawModel.flatMap { $0.isEmpty ? nil : $0 } ?? "opencode"
        let pathObj = obj["path"] as? [String: Any]
        let rawCwd = (pathObj?["cwd"] as? String) ?? (pathObj?["root"] as? String) ?? fallbackCwd
        let repo = rawCwd.flatMap(ClaudeCodeTelemetryScanner.cleanRepoName(fromCwd:))
        let explicitCost: Double? = (obj["cost"] as? NSNumber).flatMap { n in
            let v = n.doubleValue
            return (v.isFinite && v >= 0 && v <= 10_000) ? v : nil
        }
        return TurnRecord(
            timestamp: ts,
            sessionID: sid,
            repoName: repo,
            model: model,
            inputTokens: input,
            outputTokens: output,
            cacheReadTokens: cacheRead,
            cacheCreateTokens: cacheWrite,
            explicitCostUSD: explicitCost
        )
    }

    private func parseOpenCodeFile(path: String, fallbackTS: TimeInterval) -> [TurnRecord] {
        guard let data = safeReadData(path: path, maxBytes: Self.maxOpenCodeJSONBytes) else { return [] }
        let url = URL(fileURLWithPath: path)
        let parentSID = url.deletingLastPathComponent().lastPathComponent
        return parseOpenCodeData(data, fallbackSID: parentSID, fallbackCwd: nil, fallbackTS: fallbackTS).map { [$0] } ?? []
    }

    private func estimateCostUSD(_ rec: TurnRecord, isGemini: Bool) -> Double {
        if let c = rec.explicitCostUSD { return c }
        let m = rec.model.lowercased()
        let rates: (Double, Double, Double, Double)
        if isGemini {
            if m.contains("flash-lite") { rates = (0.075, 0.30, 0.02, 0.075) }
            else if m.contains("flash") { rates = (0.15, 0.60, 0.0375, 0.15) }
            else if m.contains("3.") || m.contains("gemini-3") { rates = (2.00, 12.00, 0.50, 2.00) }
            else { rates = (1.25, 10.00, 0.31, 1.25) }
        } else {
            if m.contains("opus") { rates = (5.00, 25.00, 0.50, 6.25) }
            else if m.contains("sonnet") { rates = (3.00, 15.00, 0.30, 3.75) }
            else if m.contains("haiku") { rates = (1.00, 5.00, 0.10, 1.25) }
            else if m.contains("flash") { rates = (0.15, 0.60, 0.0375, 0.15) }
            else if m.contains("gemini") { rates = (1.25, 10.00, 0.31, 1.25) }
            else if m.contains("mini") || m.contains("nano") { rates = (0.40, 1.60, 0.10, 0.40) }
            else { rates = (2.50, 10.00, 0.25, 2.50) }
        }
        return (Double(rec.inputTokens) * rates.0
            + Double(rec.outputTokens) * rates.1
            + Double(rec.cacheReadTokens) * rates.2
            + Double(rec.cacheCreateTokens) * rates.3) / 1_000_000.0
    }

    private func aggregate(_ records: [TurnRecord], isGemini: Bool) -> ClaudeCodeWindowStats {
        guard !records.isEmpty else { return .empty }
        var sessions = Set<String>()
        var totalIn: Int64 = 0
        var totalOut: Int64 = 0
        var totalRead: Int64 = 0
        var totalCreate: Int64 = 0
        var totalCost = 0.0
        var byModel: [String: (count: Int, i: Int64, o: Int64, cr: Int64, cc: Int64, cost: Double)] = [:]
        var byRepo: [String: (sessions: Set<String>, tokens: Int64, cost: Double)] = [:]

        for r in records {
            sessions.insert(r.sessionID)
            totalIn = satAddExtra(totalIn, r.inputTokens)
            totalOut = satAddExtra(totalOut, r.outputTokens)
            totalRead = satAddExtra(totalRead, r.cacheReadTokens)
            totalCreate = satAddExtra(totalCreate, r.cacheCreateTokens)
            let cost = estimateCostUSD(r, isGemini: isGemini)
            totalCost += cost

            var m = byModel[r.model] ?? (0, 0, 0, 0, 0, 0)
            m.count += 1
            m.i = satAddExtra(m.i, r.inputTokens)
            m.o = satAddExtra(m.o, r.outputTokens)
            m.cr = satAddExtra(m.cr, r.cacheReadTokens)
            m.cc = satAddExtra(m.cc, r.cacheCreateTokens)
            m.cost += cost
            byModel[r.model] = m

            if let repo = r.repoName {
                let tok = satAddExtra(satAddExtra(r.inputTokens, r.outputTokens), satAddExtra(r.cacheReadTokens, r.cacheCreateTokens))
                var acc = byRepo[repo] ?? ([], 0, 0)
                acc.sessions.insert(r.sessionID)
                acc.tokens = satAddExtra(acc.tokens, tok)
                acc.cost += cost
                byRepo[repo] = acc
            }
        }

        let models = byModel.map { id, acc in
            ClaudeCodeModelStat(
                model: id,
                displayName: id,
                messages: acc.count,
                inputTokens: acc.i,
                outputTokens: acc.o,
                cacheReadTokens: acc.cr,
                cacheCreationTokens: acc.cc,
                estimatedAPIEquivalentUSD: acc.cost
            )
        }.sorted { $0.estimatedAPIEquivalentUSD > $1.estimatedAPIEquivalentUSD }

        let repos = byRepo.map { name, acc in
            LocalRepoStat(
                name: name,
                claudeTokens: 0,
                codexTokens: 0,
                otherTokens: acc.tokens,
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
}
