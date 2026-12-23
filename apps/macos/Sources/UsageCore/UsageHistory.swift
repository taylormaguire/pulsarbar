import Darwin
import Foundation

public enum HistoryProvider: String, CaseIterable, Codable, Identifiable, Sendable {
    case claude, codex, amp, gemini, grok
    public var id: String { rawValue }
    public var name: String {
        switch self { case .claude: return "Claude"; case .codex: return "ChatGPT / Codex"; case .amp: return "AMP Code"; case .gemini: return "Gemini / Antigravity"; case .grok: return "Grok" }
    }
}

public struct HistorySample: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let provider: HistoryProvider
    public let accountID: UUID?
    public let snapshot: UsageSnapshot
    public init(provider: HistoryProvider, snapshot: UsageSnapshot, accountID: UUID? = nil) {
        id = UUID()
        self.provider = provider
        self.accountID = accountID
        self.snapshot = snapshot
    }
}

public struct HistoryWeek: Identifiable, Equatable, Sendable {
    public var id: Date { start }
    public let start: Date
    public let end: Date
}

public enum HistoryCalendar {
    public static func calendar(timeZone: TimeZone = .current) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        calendar.minimumDaysInFirstWeek = 4
        calendar.timeZone = timeZone
        return calendar
    }
    public static func weeks(at now: Date, count: Int = 8, calendar: Calendar = calendar()) -> [HistoryWeek] {
        guard let current = calendar.dateInterval(of: .weekOfYear, for: now), count > 0 else { return [] }
        return (0..<count).compactMap { offset in
            guard let start = calendar.date(byAdding: .weekOfYear, value: -offset, to: current.start),
                  let end = calendar.date(byAdding: .weekOfYear, value: 1, to: start) else { return nil }
            return HistoryWeek(start: start, end: end)
        }
    }
}

public enum HistoryRange: Int, CaseIterable, Identifiable, Sendable {
    case weeks8 = 8
    case weeks12 = 12
    case weeks26 = 26
    public var id: Int { rawValue }
    public var label: String { "\(rawValue)W" }
}

public struct ObservedWeek: Identifiable, Equatable, Sendable {
    public var id: Date { week.start }
    public let week: HistoryWeek
    public let peakUsed: Double
    public let sampleCount: Int
    public let firstReading: Date
    public let lastReading: Date
    public let latestSnapshot: UsageSnapshot
    public let resetDrops: Int
    public init(week: HistoryWeek, peakUsed: Double, sampleCount: Int, firstReading: Date,
                lastReading: Date, latestSnapshot: UsageSnapshot, resetDrops: Int = 0) {
        self.week = week
        self.peakUsed = peakUsed
        self.sampleCount = sampleCount
        self.firstReading = firstReading
        self.lastReading = lastReading
        self.latestSnapshot = latestSnapshot
        self.resetDrops = resetDrops
    }
}

public struct HistoryDataPoint: Identifiable, Equatable, Sendable {
    public var id: Date { fetchedAt }
    public let fetchedAt: Date
    public let usedPercent: Double
    public let isResetDrop: Bool
    public init(fetchedAt: Date, usedPercent: Double, isResetDrop: Bool = false) {
        self.fetchedAt = fetchedAt
        self.usedPercent = usedPercent
        self.isResetDrop = isResetDrop
    }
}

public struct HistorySummaryMetrics: Equatable, Sendable {
    public let wowDelta: Double?
    public let average: Double?
    public let peak: Double?
    public let recordedWeeks: Int
    public let highPressureWeeks: Int
    public let limitHitWeeks: Int
    public let totalResets: Int
    public let totalCostUSD: Double?
    public let totalTokens: Int64?
    public let totalOrbHours: Double?
    public init(wowDelta: Double? = nil, average: Double? = nil, peak: Double? = nil,
                recordedWeeks: Int = 0, highPressureWeeks: Int = 0, limitHitWeeks: Int = 0,
                totalResets: Int = 0, totalCostUSD: Double? = nil, totalTokens: Int64? = nil,
                totalOrbHours: Double? = nil) {
        self.wowDelta = wowDelta
        self.average = average
        self.peak = peak
        self.recordedWeeks = recordedWeeks
        self.highPressureWeeks = highPressureWeeks
        self.limitHitWeeks = limitHitWeeks
        self.totalResets = totalResets
        self.totalCostUSD = totalCostUSD
        self.totalTokens = totalTokens
        self.totalOrbHours = totalOrbHours
    }
}

public struct ProviderHeatmapCell: Identifiable, Equatable, Sendable {
    public var id: Date { week.start }
    public let week: HistoryWeek
    public let intensity: Double?
    public let rawValue: Double?
    public let displayValue: String
    public let sampleCount: Int
    public let isPartial: Bool
}

public struct ProviderHeatmapRow: Identifiable, Equatable, Sendable {
    public var id: String { "\(provider.rawValue)-\(accountID.uuidString)" }
    public let provider: HistoryProvider
    public let accountID: UUID
    public let accountLabel: String
    public let metricTitle: String
    public let cells: [ProviderHeatmapCell]
    public let peakLabel: String
    public let averageLabel: String?
    public let wowLabel: String?
    public let monthlyCostUSD: Double?
    public let recordedWeeks: Int
}

public struct UsageHistoryArchive: Codable, Equatable, Sendable {
    public var version = 1
    public private(set) var samples: [HistorySample] = []
    public private(set) var ampReports: [AmpWeekReport] = []
    public init() {}

    public mutating func record(provider: HistoryProvider, snapshot: UsageSnapshot, accountID: UUID? = nil) {
        guard !samples.contains(where: { $0.provider == provider && $0.accountID == accountID && $0.snapshot.fetchedAt == snapshot.fetchedAt }) else { return }
        // Keep one reading per 15-minute bucket, preserving any observed reset/drop.
        // Quota drops may be manual resets, so they must not erase the prior peak.
        if let index = samples.lastIndex(where: { $0.provider == provider && $0.accountID == accountID }),
           snapshot.fetchedAt >= samples[index].snapshot.fetchedAt,
           Int(snapshot.fetchedAt.timeIntervalSince1970 / 900) == Int(samples[index].snapshot.fetchedAt.timeIntervalSince1970 / 900) {
            let previousWindows = samples[index].snapshot.windows
            let resetsChanged: (Date?, Date?) -> Bool = { a, b in
                switch (a, b) {
                case let (x?, y?): return abs(x.timeIntervalSince(y)) > 300
                case (nil, nil): return false
                default: return true
                }
            }
            let droppedOrAdded = snapshot.windows.contains(where: { window in
                guard let previous = previousWindows.first(where: { $0.id == window.id }) else { return true }
                return resetsChanged(previous.resetsAt, window.resetsAt) || window.usedPercent < previous.usedPercent
            }) || previousWindows.contains(where: { prev in
                !snapshot.windows.contains(where: { $0.id == prev.id })
            })
            if !droppedOrAdded {
                samples.remove(at: index)
            }
        }
        let needsSort = samples.last.map { $0.snapshot.fetchedAt > snapshot.fetchedAt } ?? false
        samples.append(HistorySample(provider: provider, snapshot: snapshot, accountID: accountID))
        if needsSort {
            samples.sort { $0.snapshot.fetchedAt < $1.snapshot.fetchedAt }
        }
        let cutoff = (samples.last?.snapshot.fetchedAt ?? snapshot.fetchedAt).addingTimeInterval(-26 * 7 * 86400)
        if let oldest = samples.first, oldest.snapshot.fetchedAt < cutoff {
            samples.removeAll { $0.snapshot.fetchedAt < cutoff }
        }
    }

    public mutating func record(report: AmpWeekReport) {
        // Current weeks are replaced as new totals arrive, never summed repeatedly.
        ampReports.removeAll { $0.start == report.start && $0.accountID == report.accountID }
        let needsSort = ampReports.last.map { $0.start > report.start } ?? false
        ampReports.append(report)
        if needsSort {
            ampReports.sort { $0.start < $1.start }
        }
        let accountReports = ampReports.filter { $0.accountID == report.accountID }
        if accountReports.count > 53 {
            let cutoff = accountReports[accountReports.count - 53].start
            ampReports.removeAll { $0.accountID == report.accountID && $0.start < cutoff }
        }
    }

    public mutating func merge(from newer: UsageHistoryArchive) {
        _ = mergeWithStats(from: newer)
    }

    public mutating func mergeWithStats(from newer: UsageHistoryArchive) -> HistoryMergeSummary {
        var addedSamples = 0
        var skippedSamples = 0
        var existingSampleKeys = Set(samples.map { sampleDedupKey($0) })
        var incomingSamples: [HistorySample] = []
        incomingSamples.reserveCapacity(newer.samples.count)
        for sample in newer.samples {
            guard sample.snapshot.windows.count <= 64,
                  sample.snapshot.windows.allSatisfy({ $0.usedPercent.isFinite && (0...100).contains($0.usedPercent) }) else {
                skippedSamples += 1
                continue
            }
            let key = sampleDedupKey(sample)
            if !existingSampleKeys.insert(key).inserted {
                skippedSamples += 1
                continue
            }
            incomingSamples.append(sample)
            addedSamples += 1
        }
        if !incomingSamples.isEmpty {
            samples.append(contentsOf: incomingSamples)
            samples.sort { $0.snapshot.fetchedAt < $1.snapshot.fetchedAt }
            if let newest = samples.last?.snapshot.fetchedAt {
                let cutoff = newest.addingTimeInterval(-26 * 7 * 86400)
                if let oldest = samples.first, oldest.snapshot.fetchedAt < cutoff {
                    samples.removeAll { $0.snapshot.fetchedAt < cutoff }
                }
            }
            if samples.count > 100_000 {
                samples.removeFirst(samples.count - 100_000)
            }
        }

        var addedReports = 0
        var updatedReports = 0
        if !newer.ampReports.isEmpty {
            struct ReportKey: Hashable {
                let start: Date
                let accountID: UUID?
            }
            var byKey: [ReportKey: AmpWeekReport] = Dictionary(
                uniqueKeysWithValues: ampReports.map { (ReportKey(start: $0.start, accountID: $0.accountID), $0) }
            )
            for report in newer.ampReports {
                guard report.end >= report.start else { continue }
                if let cost = report.recordedCostUSD, (!cost.isFinite || cost < 0) { continue }
                if let orb = report.includedOrbHours, (!orb.isFinite || orb < 0) { continue }
                let key = ReportKey(start: report.start, accountID: report.accountID)
                if let existing = byKey[key] {
                    let existingCost = existing.recordedCostUSD ?? -1
                    let incomingCost = report.recordedCostUSD ?? -1
                    if report.end > existing.end || incomingCost > existingCost || (report.tokens ?? 0) > (existing.tokens ?? 0) {
                        byKey[key] = report
                        updatedReports += 1
                    }
                } else if byKey.count < 10_000 {
                    byKey[key] = report
                    addedReports += 1
                }
            }
            if addedReports > 0 || updatedReports > 0 {
                var merged = Array(byKey.values).sorted { $0.start < $1.start }
                // Retain up to 53 newest weeks per account.
                var countsByAccount: [UUID?: Int] = [:]
                var kept: [AmpWeekReport] = []
                kept.reserveCapacity(merged.count)
                for r in merged.reversed() {
                    let c = countsByAccount[r.accountID, default: 0]
                    if c < 53 {
                        countsByAccount[r.accountID] = c + 1
                        kept.append(r)
                    }
                }
                merged = kept.reversed()
                ampReports = merged
            }
        }
        return HistoryMergeSummary(
            addedSamples: addedSamples,
            skippedSamples: skippedSamples,
            addedAmpReports: addedReports,
            updatedAmpReports: updatedReports
        )
    }

    private func sampleDedupKey(_ sample: HistorySample) -> String {
        let acct = sample.accountID?.uuidString ?? "primary"
        let ts = Int(sample.snapshot.fetchedAt.timeIntervalSince1970.rounded())
        return "\(sample.provider.rawValue)|\(acct)|\(ts)"
    }

    public var earliestDate: Date? {
        let firstSample = samples.first?.snapshot.fetchedAt
        let firstReport = ampReports.first?.start
        switch (firstSample, firstReport) {
        case let (a?, b?): return min(a, b)
        case let (a?, nil): return a
        case let (nil, b?): return b
        case (nil, nil): return nil
        }
    }

    private func matches(_ sample: HistorySample, accountID: UUID?) -> Bool {
        guard let accountID else { return true }
        return sample.accountID == accountID || sample.accountID == nil && accountID == TrackedAccount.primary(sample.provider).id
    }

    private func matches(_ report: AmpWeekReport, accountID: UUID?) -> Bool {
        guard let accountID else { return true }
        return report.accountID == accountID || report.accountID == nil && accountID == TrackedAccount.primary(.amp).id
    }

    public func windowNames(provider: HistoryProvider, accountID: UUID? = nil) -> [(id: String, title: String)] {
        var names: [String: String] = [:]
        for sample in samples where sample.provider == provider && matches(sample, accountID: accountID) {
            for window in sample.snapshot.windows { names[window.id] = window.title }
        }
        return names.map { ($0.key, $0.value) }.sorted { lhs, rhs in
            let leftWeekly = lhs.title.localizedCaseInsensitiveContains("weekly")
            let rightWeekly = rhs.title.localizedCaseInsensitiveContains("weekly")
            return leftWeekly != rightWeekly ? leftWeekly : lhs.title < rhs.title
        }
    }

    public func observedWeeks(provider: HistoryProvider, windowID: String, at now: Date,
                              count: Int = 8, accountID: UUID? = nil,
                              calendar: Calendar = HistoryCalendar.calendar()) -> [ObservedWeek] {
        let weeks = HistoryCalendar.weeks(at: now, count: count, calendar: calendar)
        guard let earliest = weeks.last?.start, let latest = weeks.first?.end else { return [] }
        let matching = samples.compactMap { sample -> (HistorySample, UsageWindow)? in
            guard sample.provider == provider, matches(sample, accountID: accountID),
                  sample.snapshot.fetchedAt >= earliest, sample.snapshot.fetchedAt < latest,
                  let window = sample.snapshot.windows.first(where: { $0.id == windowID }) else { return nil }
            return (sample, window)
        }.sorted { $0.0.snapshot.fetchedAt < $1.0.snapshot.fetchedAt }
        return weeks.compactMap { week in
            var first: Date?
            var last: HistorySample?
            var peak = -Double.infinity
            var count = 0
            var resets = 0
            var prevWindow: UsageWindow?
            for (sample, window) in matching where sample.snapshot.fetchedAt >= week.start && sample.snapshot.fetchedAt < week.end {
                if first == nil { first = sample.snapshot.fetchedAt }
                last = sample
                if window.usedPercent > peak { peak = window.usedPercent }
                if let prev = prevWindow {
                    let dropped = window.usedPercent < prev.usedPercent - 0.5
                    let resetShifted: Bool = {
                        guard let a = prev.resetsAt, let b = window.resetsAt else { return false }
                        return b.timeIntervalSince(a) > 300
                    }()
                    if dropped || resetShifted { resets += 1 }
                }
                prevWindow = window
                count += 1
            }
            guard let first, let last, count > 0, peak.isFinite else { return nil }
            return ObservedWeek(week: week, peakUsed: peak, sampleCount: count,
                                firstReading: first, lastReading: last.snapshot.fetchedAt,
                                latestSnapshot: last.snapshot, resetDrops: resets)
        }
    }

    public func intraWeekSeries(provider: HistoryProvider, windowID: String, week: HistoryWeek,
                                accountID: UUID? = nil) -> [HistoryDataPoint] {
        let filtered = samples.compactMap { sample -> (Date, UsageWindow)? in
            guard sample.provider == provider, matches(sample, accountID: accountID),
                  sample.snapshot.fetchedAt >= week.start, sample.snapshot.fetchedAt < week.end,
                  let window = sample.snapshot.windows.first(where: { $0.id == windowID }) else { return nil }
            return (sample.snapshot.fetchedAt, window)
        }.sorted { $0.0 < $1.0 }
        var result: [HistoryDataPoint] = []
        result.reserveCapacity(filtered.count)
        var prev: UsageWindow?
        for (fetchedAt, window) in filtered {
            var isDrop = false
            if let prior = prev {
                let dropped = window.usedPercent < prior.usedPercent - 0.5
                let shifted = prior.resetsAt.flatMap { a in window.resetsAt.map { $0.timeIntervalSince(a) > 300 } } ?? false
                isDrop = dropped || shifted
            }
            result.append(HistoryDataPoint(fetchedAt: fetchedAt, usedPercent: window.usedPercent, isResetDrop: isDrop))
            prev = window
        }
        return result
    }

    public func observedMetrics(observed: [ObservedWeek], weeks: [HistoryWeek]) -> HistorySummaryMetrics {
        guard !observed.isEmpty else { return HistorySummaryMetrics() }
        let byStart = Dictionary(uniqueKeysWithValues: observed.map { ($0.week.start, $0) })
        let wowDelta: Double? = {
            guard weeks.count > 2,
                  let lastFull = byStart[weeks[1].start],
                  let priorFull = byStart[weeks[2].start] else { return nil }
            return lastFull.peakUsed - priorFull.peakUsed
        }()
        let peaks = observed.map(\.peakUsed)
        let avg = peaks.reduce(0, +) / Double(peaks.count)
        let peak = peaks.max()
        let highPressure = observed.filter { $0.peakUsed >= 90 }.count
        let limitHit = observed.filter { $0.peakUsed >= 100 }.count
        let totalResets = observed.reduce(0) { $0 + $1.resetDrops }
        return HistorySummaryMetrics(
            wowDelta: wowDelta,
            average: avg,
            peak: peak,
            recordedWeeks: observed.count,
            highPressureWeeks: highPressure,
            limitHitWeeks: limitHit,
            totalResets: totalResets
        )
    }

    public func ampMetrics(reports: [AmpWeekReport], weeks: [HistoryWeek]) -> HistorySummaryMetrics {
        guard !reports.isEmpty else { return HistorySummaryMetrics() }
        let byStart = Dictionary(uniqueKeysWithValues: reports.map { ($0.start, $0) })
        let wowDelta: Double? = {
            guard weeks.count > 2,
                  let lastReport = byStart[weeks[1].start], lastReport.end == weeks[1].end,
                  let last = lastReport.recordedCostUSD,
                  let prevReport = byStart[weeks[2].start], prevReport.end == weeks[2].end,
                  let prev = prevReport.recordedCostUSD else { return nil }
            return last - prev
        }()
        let costs = reports.compactMap(\.recordedCostUSD)
        let totalCost = costs.isEmpty ? nil : costs.reduce(0, +)
        let avgCost = costs.isEmpty ? nil : costs.reduce(0, +) / Double(costs.count)
        let peakCost = costs.max()
        let tokens = reports.compactMap(\.tokens)
        let totalTokens = tokens.isEmpty ? nil : tokens.reduce(0, +)
        let orbs = reports.compactMap(\.includedOrbHours)
        let totalOrbs = orbs.isEmpty ? nil : orbs.reduce(0, +)
        return HistorySummaryMetrics(
            wowDelta: wowDelta,
            average: avgCost,
            peak: peakCost,
            recordedWeeks: reports.count,
            totalCostUSD: totalCost,
            totalTokens: totalTokens,
            totalOrbHours: totalOrbs
        )
    }

    public func providerOverview(at now: Date, count: Int = 12, accounts: [TrackedAccount],
                                 providerOrder: [HistoryProvider] = HistoryProvider.allCases,
                                 calendar: Calendar = HistoryCalendar.calendar()) -> [ProviderHeatmapRow] {
        let weeksDesc = HistoryCalendar.weeks(at: now, count: count, calendar: calendar)
        let weeksAsc = Array(weeksDesc.reversed())
        let currentStart = weeksDesc.first?.start
        var rows: [ProviderHeatmapRow] = []
        for provider in providerOrder {
            let matchingAccounts = accounts.filter { $0.service == provider }
            let targets = matchingAccounts.isEmpty ? [TrackedAccount.primary(provider)] : matchingAccounts
            for account in targets {
                if provider == .amp {
                    let matchedReports = ampReports.filter { report in
                        matches(report, accountID: account.id) && weeksDesc.contains(where: { $0.start == report.start })
                    }
                    if matchedReports.isEmpty && !account.isPrimary { continue }
                    let byStart = Dictionary(uniqueKeysWithValues: matchedReports.map { ($0.start, $0) })
                    let maxCost = max(1.0, matchedReports.compactMap(\.recordedCostUSD).max() ?? 1.0)
                    let cells = weeksAsc.map { week -> ProviderHeatmapCell in
                        let report = byStart[week.start]
                        let cost = report?.recordedCostUSD
                        let partial = week.start == currentStart || (report.map { $0.end < week.end } ?? false)
                        let formatted = cost.map { Self.formatUSD($0) } ?? "Not recorded"
                        return ProviderHeatmapCell(
                            week: week,
                            intensity: cost.map { min(1.0, max(0.08, $0 / maxCost)) },
                            rawValue: cost,
                            displayValue: formatted,
                            sampleCount: report != nil ? 1 : 0,
                            isPartial: partial
                        )
                    }
                    let metrics = ampMetrics(reports: matchedReports, weeks: weeksDesc)
                    let peakLabel = metrics.peak.map(Self.formatUSD) ?? "—"
                    let avgLabel = metrics.average.map { "\(Self.formatUSD($0))/wk" }
                    let wowLabel = metrics.wowDelta.map { d in "\(d >= 0 ? "+" : "−")\(Self.formatUSD(abs(d))) WoW" }
                    rows.append(ProviderHeatmapRow(
                        provider: provider,
                        accountID: account.id,
                        accountLabel: account.identity,
                        metricTitle: "Recorded cost",
                        cells: cells,
                        peakLabel: peakLabel,
                        averageLabel: avgLabel,
                        wowLabel: wowLabel,
                        monthlyCostUSD: account.monthlyCostUSD,
                        recordedWeeks: matchedReports.count
                    ))
                } else {
                    let windows = windowNames(provider: provider, accountID: account.id)
                    let chosen = windows.first
                    let observed = chosen.map {
                        observedWeeks(provider: provider, windowID: $0.id, at: now, count: count, accountID: account.id, calendar: calendar)
                    } ?? []
                    if observed.isEmpty && !account.isPrimary { continue }
                    let byStart = Dictionary(uniqueKeysWithValues: observed.map { ($0.week.start, $0) })
                    let cells = weeksAsc.map { week -> ProviderHeatmapCell in
                        let item = byStart[week.start]
                        return ProviderHeatmapCell(
                            week: week,
                            intensity: item.map { min(1.0, max(0.06, $0.peakUsed / 100.0)) },
                            rawValue: item?.peakUsed,
                            displayValue: item.map { "\(Int($0.peakUsed.rounded()))%" } ?? "Not recorded",
                            sampleCount: item?.sampleCount ?? 0,
                            isPartial: week.start == currentStart
                        )
                    }
                    let metrics = observedMetrics(observed: observed, weeks: weeksDesc)
                    let peakLabel = metrics.peak.map { "\(Int($0.rounded()))%" } ?? "—"
                    let avgLabel = metrics.average.map { "avg \(Int($0.rounded()))%" }
                    let wowLabel = metrics.wowDelta.map { d in
                        let rounded = Int(d.rounded())
                        return "\(rounded >= 0 ? "+" : "−")\(abs(rounded)) pts WoW"
                    }
                    rows.append(ProviderHeatmapRow(
                        provider: provider,
                        accountID: account.id,
                        accountLabel: account.identity,
                        metricTitle: chosen?.title ?? "Weekly peak",
                        cells: cells,
                        peakLabel: peakLabel,
                        averageLabel: avgLabel,
                        wowLabel: wowLabel,
                        monthlyCostUSD: account.monthlyCostUSD,
                        recordedWeeks: observed.count
                    ))
                }
            }
        }
        return rows
    }

    public func exportCSV(provider: HistoryProvider?, accountID: UUID?, windowID: String?,
                          count: Int = 26, at now: Date,
                          calendar: Calendar = HistoryCalendar.calendar()) -> String {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withFullDate]
        let weeks = HistoryCalendar.weeks(at: now, count: count, calendar: calendar)
        func escape(_ s: String) -> String {
            // Neutralize spreadsheet formula prefixes (=, +, -, @, tab, CR) to prevent CSV/DDE injection.
            let guarded: String
            if let first = s.first, ["=", "+", "-", "@", "\t", "\r"].contains(first) {
                guarded = "'\(s)"
            } else {
                guarded = s
            }
            let safe = guarded.replacingOccurrences(of: "\"", with: "\"\"")
            return (safe.contains(",") || safe.contains("\"") || safe.contains("\n") || safe.contains("\r")) ? "\"\(safe)\"" : safe
        }
        if provider == .amp {
            let reports = ampReports.filter { matches($0, accountID: accountID) }
            let byStart = Dictionary(uniqueKeysWithValues: reports.map { ($0.start, $0) })
            var lines = ["week_start,recorded_cost_usd,tokens,included_orb_hours,partial"]
            for week in weeks {
                let r = byStart[week.start]
                let cost = r?.recordedCostUSD.map { String(format: "%.2f", $0) } ?? ""
                let tokens = r?.tokens.map(String.init) ?? ""
                let orb = r?.includedOrbHours.map { String(format: "%.2f", $0) } ?? ""
                let partial = r.map { ($0.end < week.end || week.start == weeks.first?.start) ? "true" : "false" } ?? ""
                lines.append([iso.string(from: week.start), cost, tokens, orb, partial].map(escape).joined(separator: ","))
            }
            return lines.joined(separator: "\n") + "\n"
        } else if let provider, let windowID, !windowID.isEmpty {
            let observed = observedWeeks(provider: provider, windowID: windowID, at: now, count: count, accountID: accountID, calendar: calendar)
            let byStart = Dictionary(uniqueKeysWithValues: observed.map { ($0.week.start, $0) })
            var lines = ["provider,window,week_start,peak_used_percent,readings,reset_drops,first_reading,last_reading"]
            let isoFull = ISO8601DateFormatter()
            for week in weeks {
                let item = byStart[week.start]
                let peak = item.map { String(format: "%.1f", $0.peakUsed) } ?? ""
                let readings = item.map { String($0.sampleCount) } ?? ""
                let drops = item.map { String($0.resetDrops) } ?? ""
                let first = item.map { isoFull.string(from: $0.firstReading) } ?? ""
                let last = item.map { isoFull.string(from: $0.lastReading) } ?? ""
                lines.append([provider.rawValue, windowID, iso.string(from: week.start), peak, readings, drops, first, last].map(escape).joined(separator: ","))
            }
            return lines.joined(separator: "\n") + "\n"
        } else {
            var lines = ["provider,metric,week_start,value,unit,readings"]
            for p in HistoryProvider.allCases {
                if p == .amp {
                    let reports = ampReports.filter { matches($0, accountID: TrackedAccount.primary(.amp).id) }
                    let byStart = Dictionary(uniqueKeysWithValues: reports.map { ($0.start, $0) })
                    for week in weeks {
                        if let cost = byStart[week.start]?.recordedCostUSD {
                            lines.append([p.rawValue, "recorded_cost", iso.string(from: week.start), String(format: "%.2f", cost), "USD", "1"].map(escape).joined(separator: ","))
                        }
                    }
                } else if let win = windowNames(provider: p).first {
                    let observed = observedWeeks(provider: p, windowID: win.id, at: now, count: count, calendar: calendar)
                    for item in observed {
                        lines.append([p.rawValue, win.title, iso.string(from: item.week.start), String(format: "%.1f", item.peakUsed), "%", String(item.sampleCount)].map(escape).joined(separator: ","))
                    }
                }
            }
            return lines.joined(separator: "\n") + "\n"
        }
    }

    public func exportSanitizedJSON(at now: Date, count: Int = 26, prettyPrinted: Bool = true,
                                    calendar: Calendar = HistoryCalendar.calendar()) throws -> Data {
        struct ExportPayload: Encodable {
            struct ExportSample: Encodable {
                let provider: String
                let fetchedAt: Date
                let plan: String?
                let windows: [ExportWindow]
            }
            struct ExportWindow: Encodable {
                let id: String
                let title: String
                let usedPercent: Double
                let resetsAt: Date?
            }
            struct ExportAmpWeek: Encodable {
                let start: Date
                let end: Date
                let recordedCostUSD: Double?
                let tokens: Int64?
                let includedOrbHours: Double?
            }
            let exportedAt: Date
            let rangeWeeks: Int
            let samples: [ExportSample]
            let ampReports: [ExportAmpWeek]
        }
        let weeks = HistoryCalendar.weeks(at: now, count: count, calendar: calendar)
        let cutoff = weeks.last?.start ?? now.addingTimeInterval(Double(-count) * 7 * 86400)
        let payload = ExportPayload(
            exportedAt: now,
            rangeWeeks: count,
            samples: samples.filter { $0.snapshot.fetchedAt >= cutoff }.map { s in
                ExportPayload.ExportSample(
                    provider: s.provider.rawValue,
                    fetchedAt: s.snapshot.fetchedAt,
                    plan: s.snapshot.plan,
                    windows: s.snapshot.windows.map {
                        ExportPayload.ExportWindow(id: $0.id, title: $0.title, usedPercent: $0.usedPercent, resetsAt: $0.resetsAt)
                    }
                )
            },
            ampReports: ampReports.filter { $0.start >= cutoff }.map {
                ExportPayload.ExportAmpWeek(start: $0.start, end: $0.end, recordedCostUSD: $0.recordedCostUSD,
                                            tokens: $0.tokens, includedOrbHours: $0.includedOrbHours)
            }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = prettyPrinted ? [.prettyPrinted, .sortedKeys] : [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(payload)
    }

    public func rightSizingSignals(at now: Date, count: Int = 12, accounts: [TrackedAccount],
                                   providerOrder: [HistoryProvider] = HistoryProvider.allCases,
                                   calendar: Calendar = HistoryCalendar.calendar()) -> [PlanRightSizingSignal] {
        var signals: [PlanRightSizingSignal] = []
        let weeks = HistoryCalendar.weeks(at: now, count: count, calendar: calendar)
        for provider in providerOrder where provider != .amp {
            let matchingAccounts = accounts.filter { $0.service == provider }
            let targets = matchingAccounts.isEmpty ? [TrackedAccount.primary(provider)] : matchingAccounts
            for account in targets {
                guard let chosen = windowNames(provider: provider, accountID: account.id).first else { continue }
                let observed = observedWeeks(provider: provider, windowID: chosen.id, at: now, count: count, accountID: account.id, calendar: calendar)
                guard observed.count >= 3 else { continue }
                let metrics = observedMetrics(observed: observed, weeks: weeks)
                guard let avg = metrics.average else { continue }
                let highShare = Double(metrics.highPressureWeeks) / Double(observed.count)
                let monthlyCost = account.monthlyCostUSD
                let costPerCycle: Double? = {
                    guard let cost = monthlyCost, cost > 0, avg > 1 else { return nil }
                    // Weekly cycles per month (~4.33); effective cost for each full 100% weekly quota consumed.
                    let weeklySpend = cost / 4.333
                    return weeklySpend / (avg / 100.0)
                }()

                if metrics.limitHitWeeks >= 2 || (highShare >= 0.5 && observed.count >= 4) {
                    let headline = "Frequently bottlenecked"
                    let detail = "Hit 90%+ in \(metrics.highPressureWeeks) of \(observed.count) weeks (avg \(Int(avg.rounded()))%, \(metrics.limitHitWeeks) capped)"
                    signals.append(PlanRightSizingSignal(
                        kind: .bottlenecked, provider: provider, accountID: account.id,
                        accountLabel: account.identity, headline: headline, detail: detail,
                        avgPeakPercent: avg, limitHitWeeks: metrics.limitHitWeeks,
                        recordedWeeks: observed.count, monthlyCostUSD: monthlyCost,
                        costPerFullCycleUSD: costPerCycle
                    ))
                } else if observed.count >= 4 && avg < 35 && (monthlyCost ?? 0) >= 20 {
                    let headline = "Likely over-provisioned"
                    let costText = monthlyCost.map { " on \(Self.formatUSD($0))/mo" } ?? ""
                    let detail = "Averaged \(Int(avg.rounded()))% weekly peak across \(observed.count) weeks\(costText)"
                    signals.append(PlanRightSizingSignal(
                        kind: .overProvisioned, provider: provider, accountID: account.id,
                        accountLabel: account.identity, headline: headline, detail: detail,
                        avgPeakPercent: avg, limitHitWeeks: metrics.limitHitWeeks,
                        recordedWeeks: observed.count, monthlyCostUSD: monthlyCost,
                        costPerFullCycleUSD: costPerCycle
                    ))
                } else if observed.count >= 4 {
                    let headline = "Well-sized plan"
                    let costNote = costPerCycle.map { " · ~\(Self.formatUSD($0))/full week" } ?? ""
                    let detail = "Avg \(Int(avg.rounded()))% peak across \(observed.count) weeks\(costNote)"
                    signals.append(PlanRightSizingSignal(
                        kind: .balanced, provider: provider, accountID: account.id,
                        accountLabel: account.identity, headline: headline, detail: detail,
                        avgPeakPercent: avg, limitHitWeeks: metrics.limitHitWeeks,
                        recordedWeeks: observed.count, monthlyCostUSD: monthlyCost,
                        costPerFullCycleUSD: costPerCycle
                    ))
                }
            }
        }
        return signals.sorted { lhs, rhs in
            if lhs.kind.sortRank != rhs.kind.sortRank { return lhs.kind.sortRank < rhs.kind.sortRank }
            return lhs.avgPeakPercent > rhs.avgPeakPercent
        }
    }

    public func burnRhythm(at now: Date, count: Int = 12,
                           calendar: Calendar = HistoryCalendar.calendar()) -> BurnRhythmSummary? {
        let weeks = HistoryCalendar.weeks(at: now, count: count, calendar: calendar)
        guard let earliest = weeks.last?.start, let latest = weeks.first?.end else { return nil }

        // Group chronological samples per (provider, account, window) to measure real positive burn deltas.
        var lastBySeries: [String: (date: Date, used: Double)] = [:]
        var weekdayTotals = Array(repeating: 0.0, count: 7) // 0 = Mon ... 6 = Sun
        var blockTotals = Array(repeating: 0.0, count: 4)   // 0..5, 6..11, 12..17, 18..23
        var intervals = 0

        let filtered = samples
            .filter { $0.snapshot.fetchedAt >= earliest && $0.snapshot.fetchedAt < latest }
            .sorted { $0.snapshot.fetchedAt < $1.snapshot.fetchedAt }

        for sample in filtered {
            let acct = sample.accountID?.uuidString ?? "primary"
            for window in sample.snapshot.windows {
                let key = "\(sample.provider.rawValue)|\(acct)|\(window.id)"
                defer { lastBySeries[key] = (sample.snapshot.fetchedAt, window.usedPercent) }
                guard let prev = lastBySeries[key] else { continue }
                let dt = sample.snapshot.fetchedAt.timeIntervalSince(prev.date)
                // Only attribute genuine continuous intervals up to 4 hours with positive quota consumption.
                guard dt > 60 && dt <= 4 * 3600 else { continue }
                let delta = window.usedPercent - prev.used
                guard delta > 0.2 else { continue }
                let weekdayRaw = calendar.component(.weekday, from: sample.snapshot.fetchedAt) // 1=Sun, 2=Mon...7=Sat
                let monIndex = (weekdayRaw + 5) % 7
                let hour = calendar.component(.hour, from: sample.snapshot.fetchedAt)
                weekdayTotals[monIndex] += delta
                blockTotals[min(3, max(0, hour / 6))] += delta
                intervals += 1
            }
        }

        guard intervals >= 4 else { return nil }
        let maxDay = weekdayTotals.max() ?? 0
        guard maxDay > 0 else { return nil }
        let shares = weekdayTotals.map { $0 / maxDay }
        let dayNames = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
        let topDays = shares.enumerated()
            .filter { $0.element >= 0.65 }
            .map { dayNames[$0.offset] }
        let peakDaysLabel = topDays.isEmpty ? dayNames[shares.enumerated().max(by: { $0.element < $1.element })?.offset ?? 0] : topDays.joined(separator: " · ")

        let blockLabels = ["12am–6am", "6am–12pm", "12pm–6pm", "6pm–12am"]
        let peakBlockIdx = blockTotals.enumerated().max(by: { $0.element < $1.element })?.offset ?? 1
        return BurnRhythmSummary(
            weekdayShares: shares,
            peakDaysLabel: peakDaysLabel,
            peakWindowLabel: blockLabels[peakBlockIdx],
            sampleIntervals: intervals
        )
    }

    public func weeklyMarkdownDigest(
        at now: Date,
        count: Int = 8,
        accounts: [TrackedAccount],
        providerOrder: [HistoryProvider] = HistoryProvider.allCases,
        agentTelemetry: LocalAgentTelemetrySummary? = nil,
        calendar: Calendar = HistoryCalendar.calendar()
    ) -> String {
        let rows = providerOverview(at: now, count: count, accounts: accounts, providerOrder: providerOrder, calendar: calendar)
        let signals = rightSizingSignals(at: now, count: count, accounts: accounts, providerOrder: providerOrder, calendar: calendar)
        let rhythm = burnRhythm(at: now, count: count, calendar: calendar)
        let weeks = HistoryCalendar.weeks(at: now, count: count, calendar: calendar)
        let ampInRange = ampReports.filter { r in weeks.contains(where: { $0.start == r.start }) }
        let ampSpend = ampInRange.compactMap(\.recordedCostUSD).reduce(0, +)
        let ampWeeklyAvg = ampInRange.isEmpty ? 0.0 : ampSpend / Double(ampInRange.count)
        let subMonthly = accounts.compactMap(\.monthlyCostUSD).filter { $0 > 0 }.reduce(0, +)
        let estMonthly = subMonthly + ampWeeklyAvg * 4.33

        let dateLabel = now.formatted(date: .abbreviated, time: .omitted)
        var lines: [String] = [
            "# PULSARBAR Weekly Digest (\(dateLabel))",
            "",
            "- **Window**: Last \(count) calendar weeks (Monday – Sunday)",
            "- **Local snapshots**: \(samples.count.formatted())",
        ]
        if subMonthly > 0 {
            lines.append("- **Est. monthly spend**: \(Self.formatUSD(estMonthly)) (plans \(Self.formatUSD(subMonthly))" + (ampWeeklyAvg > 0 ? " + AMP ~\(Self.formatUSD(ampWeeklyAvg * 4.33))" : "") + ")")
        } else if !ampInRange.isEmpty {
            lines.append("- **AMP spend (\(count)W)**: \(Self.formatUSD(ampSpend)) across \(ampInRange.count) wk reports")
        }
        if let rhythm {
            lines.append("- **Peak burn rhythm**: \(rhythm.peakDaysLabel) · \(rhythm.peakWindowLabel) (\(rhythm.sampleIntervals) observed deltas)")
        }

        func mdEscape(_ s: String) -> String {
            String(s.unicodeScalars.filter { $0.value >= 32 && $0.value != 127 }.map { $0 == "|" ? "·" : Character($0) })
        }

        lines.append("")
        lines.append("## Provider Pressure (\(count)W)")
        lines.append("| Provider | Metric | Peak | Average | WoW |")
        lines.append("| :--- | :--- | ---: | ---: | ---: |")
        for row in rows where row.recordedWeeks > 0 {
            lines.append("| \(mdEscape(row.provider.name)) | \(mdEscape(row.metricTitle)) | \(mdEscape(row.peakLabel)) | \(mdEscape(row.averageLabel ?? "—")) | \(mdEscape(row.wowLabel ?? "—")) |")
        }

        if !signals.isEmpty {
            lines.append("")
            lines.append("## Plan Right-Sizing Signals")
            for s in signals {
                lines.append("- **\(mdEscape(s.provider.name)) — \(mdEscape(s.headline))**: \(mdEscape(s.detail))")
            }
        }

        if let agents = agentTelemetry, agents.hasActivity {
            lines.append("")
            lines.append("## Local Coding Agents (7d)")
            let cacheStr = agents.combinedCacheHitPercent7d.map { " · \(Int($0.rounded()))% cache" } ?? ""
            lines.append("- **Combined**: \(agents.sessions7d) sessions · \(WidgetSnapshot.formatTokens(agents.tokens7d)) tokens\(cacheStr) · ~\(Self.formatUSD(agents.estimatedAPIEquivalent7dUSD)) API equiv.")
            if let cc = agents.claudeCode, cc.hasActivity {
                lines.append("- **Claude Code**: \(cc.last7d.sessions) sessions · \(WidgetSnapshot.formatTokens(cc.last7d.totalTokens)) tok · ~\(Self.formatUSD(cc.last7d.estimatedAPIEquivalentUSD))")
            }
            if let cx = agents.codex, cx.hasActivity {
                lines.append("- **Codex CLI**: \(cx.last7d.sessions) sessions · \(WidgetSnapshot.formatTokens(cx.last7d.totalTokens)) tok · ~\(Self.formatUSD(cx.last7d.estimatedAPIEquivalentUSD))")
            }
        }

        return lines.joined(separator: "\n") + "\n"
    }

    private static func formatUSD(_ value: Double) -> String {
        value.formatted(.currency(code: "USD").locale(Locale(identifier: "en_US")))
    }
}

public struct HistoryFolderSyncResult: Equatable, Sendable {
    public let peersScanned: Int
    public let mergeSummary: HistoryMergeSummary
    public let exportedFileName: String

    public var summaryText: String {
        if peersScanned == 0 {
            return "Synced local snapshot to \(exportedFileName) (no peer machines yet)."
        }
        return "Synced \(exportedFileName) · \(peersScanned) peer\(peersScanned == 1 ? "" : "s"): \(mergeSummary.summaryText)"
    }
}

/// Zero-cloud multi-machine history merge over any user-chosen local synced folder (iCloud Drive, Syncthing, Dropbox).
public enum HistoryFolderSync {
    public static func safeHostSlug(_ raw: String? = nil) -> String {
        let base = (raw ?? ProcessInfo.processInfo.hostName)
            .lowercased()
            .replacingOccurrences(of: ".local", with: "")
        let clean = String(base.unicodeScalars.filter {
            ($0.value >= 97 && $0.value <= 122) || ($0.value >= 48 && $0.value <= 57) || $0 == "-"
        }.prefix(32))
        return clean.isEmpty ? "mac" : clean
    }

    public static func sync(
        archive: inout UsageHistoryArchive,
        folderURL: URL,
        hostSlug: String = safeHostSlug(),
        at now: Date = Date()
    ) throws -> HistoryFolderSyncResult {
        var dirStat = stat()
        guard lstat(folderURL.path, &dirStat) == 0,
              (dirStat.st_mode & S_IFMT) == S_IFDIR else {
            throw UsageError.unavailable("Sync folder must be a real directory (symlinks are rejected).")
        }

        let ownFileName = "pulsarbar-\(safeHostSlug(hostSlug)).json"
        let ownURL = folderURL.appendingPathComponent(ownFileName)

        // 1. Merge peer snapshots first so our outgoing export stays up to date too.
        let fm = FileManager.default
        let entries = (try? fm.contentsOfDirectory(at: folderURL, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])) ?? []
        var peersScanned = 0
        var totalAddedSamples = 0
        var totalSkippedSamples = 0
        var totalAddedAmp = 0
        var totalUpdatedAmp = 0

        for file in entries {
            if peersScanned >= 32 { break }
            let name = file.lastPathComponent
            guard name.hasPrefix("pulsarbar-"), name.hasSuffix(".json"), name != ownFileName else { continue }
            guard let vals = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  vals.isSymbolicLink != true, vals.isRegularFile == true else { continue }
            guard let peerArchive = try? HistoryFile.loadForImport(from: file) else { continue }
            let merged = archive.mergeWithStats(from: peerArchive)
            peersScanned += 1
            totalAddedSamples += merged.addedSamples
            totalSkippedSamples += merged.skippedSamples
            totalAddedAmp += merged.addedAmpReports
            totalUpdatedAmp += merged.updatedAmpReports
        }

        // 2. Atomically export our sanitized local archive (zero emails/account IDs, O_NOFOLLOW).
        let payload = try archive.exportSanitizedJSON(at: now, count: 26, prettyPrinted: false)
        let tempURL = folderURL.appendingPathComponent(".\(UUID().uuidString).tmp")
        let fd = open(tempURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            throw UsageError.unavailable("Could not write sync snapshot to the chosen folder.")
        }
        let ok = payload.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            var written = 0
            while written < raw.count {
                let n = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                written += n
            }
            return true
        }
        _ = fsync(fd)
        close(fd)
        guard ok else {
            unlink(tempURL.path)
            throw UsageError.unavailable("Could not finish writing sync snapshot.")
        }
        var destStat = stat()
        if lstat(ownURL.path, &destStat) == 0 && (destStat.st_mode & S_IFMT) == S_IFLNK {
            unlink(tempURL.path)
            throw UsageError.unavailable("Refusing to overwrite a symlink inside the sync folder.")
        }
        guard rename(tempURL.path, ownURL.path) == 0 else {
            unlink(tempURL.path)
            throw UsageError.unavailable("Could not replace sync snapshot atomically.")
        }

        return HistoryFolderSyncResult(
            peersScanned: peersScanned,
            mergeSummary: HistoryMergeSummary(
                addedSamples: totalAddedSamples,
                skippedSamples: totalSkippedSamples,
                addedAmpReports: totalAddedAmp,
                updatedAmpReports: totalUpdatedAmp
            ),
            exportedFileName: ownFileName
        )
    }
}

public struct HistoryMergeSummary: Equatable, Sendable {
    public let addedSamples: Int
    public let skippedSamples: Int
    public let addedAmpReports: Int
    public let updatedAmpReports: Int
    public var summaryText: String {
        var parts: [String] = []
        parts.append("\(addedSamples) new snapshot\(addedSamples == 1 ? "" : "s")")
        if addedAmpReports > 0 || updatedAmpReports > 0 {
            let ampTotal = addedAmpReports + updatedAmpReports
            parts.append("\(ampTotal) AMP week\(ampTotal == 1 ? "" : "s")")
        }
        if skippedSamples > 0 {
            parts.append("\(skippedSamples) duplicate\(skippedSamples == 1 ? "" : "s") skipped")
        }
        return "Merged " + parts.joined(separator: ", ") + "."
    }
}

public enum PlanRightSizingKind: String, Codable, Equatable, Sendable {
    case bottlenecked
    case overProvisioned
    case balanced

    var sortRank: Int {
        switch self {
        case .bottlenecked: return 0
        case .overProvisioned: return 1
        case .balanced: return 2
        }
    }
}

public struct PlanRightSizingSignal: Identifiable, Equatable, Sendable {
    public var id: String { "\(provider.rawValue)-\(accountID.uuidString)" }
    public let kind: PlanRightSizingKind
    public let provider: HistoryProvider
    public let accountID: UUID
    public let accountLabel: String
    public let headline: String
    public let detail: String
    public let avgPeakPercent: Double
    public let limitHitWeeks: Int
    public let recordedWeeks: Int
    public let monthlyCostUSD: Double?
    public let costPerFullCycleUSD: Double?
}

public struct BurnRhythmSummary: Equatable, Sendable {
    public let weekdayShares: [Double]
    public let peakDaysLabel: String
    public let peakWindowLabel: String
    public let sampleIntervals: Int
}

/// Stores usage summaries only: no credentials, conversation text, or AMP thread titles.
public struct HistoryFile: Sendable {
    private static let maxSize = 128 * 1024 * 1024
    private static let maxImportSize = 64 * 1024 * 1024
    public let url: URL
    public init(url: URL) { self.url = url }
    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AI Bar", isDirectory: true).appendingPathComponent("usage-history.json")
    }
    public func load() throws -> UsageHistoryArchive {
        guard let data = try PrivateFile.read(url, limit: Self.maxSize) else { return UsageHistoryArchive() }
        let archive = try PrivateFile.decode(UsageHistoryArchive.self, from: data)
        guard archive.version == 1 else { throw UsageError.unavailable("This history format is newer than this app can read.") }
        guard archive.samples.allSatisfy({ sample in
            sample.snapshot.windows.allSatisfy { (0...100).contains($0.usedPercent) }
        }) else { throw UsageError.unavailable("This history contains invalid usage readings.") }
        return archive
    }
    public func save(_ archive: UsageHistoryArchive) throws {
        if url == Self.defaultURL { try PrivateFile.prepareDirectory(url.deletingLastPathComponent()) }
        try PrivateFile.write(JSONEncoder().encode(archive), to: url, limit: Self.maxSize)
    }

    /// Reads an external JSON history archive or sanitized PULSARBAR export from a user-chosen file without following symlinks.
    public static func loadForImport(from url: URL) throws -> UsageHistoryArchive {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            throw UsageError.unavailable("Could not open import file (symlinks and special files are rejected).")
        }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == geteuid() else {
            throw UsageError.unavailable("Import target must be a regular user-owned JSON file.")
        }
        guard st.st_size > 0, Int(st.st_size) <= Self.maxImportSize else {
            throw UsageError.unavailable("Import file is empty or exceeds the 64 MB safety limit.")
        }
        let size = Int(st.st_size)
        var data = Data(count: size)
        var offset = 0
        while offset < size {
            let n = data.withUnsafeMutableBytes { buf -> ssize_t in
                guard let base = buf.baseAddress else { return -1 }
                return Darwin.read(fd, base.advanced(by: offset), size - offset)
            }
            if n < 0 {
                if errno == EINTR { continue }
                throw UsageError.unavailable("Could not read import file.")
            }
            if n == 0 { break }
            offset += n
        }
        if offset < size { data.count = offset }
        return try decodeImport(data)
    }

    /// Decodes either a native macOS `UsageHistoryArchive`, a sanitized PULSARBAR JSON export,
    /// or a Desktop (ISO-8601 + fractional seconds + `used`/`cost`/`orbHours`) archive into a validated `UsageHistoryArchive`.
    public static func decodeImport(_ data: Data) throws -> UsageHistoryArchive {
        guard data.count <= Self.maxImportSize else {
            throw UsageError.unavailable("Import payload exceeds the 64 MB safety limit.")
        }
        // 1. Try native macOS archive first.
        if let native = try? PrivateFile.decode(UsageHistoryArchive.self, from: data), native.version == 1 {
            guard native.samples.count <= 100_000, native.ampReports.count <= 10_000 else {
                throw UsageError.unavailable("Imported history exceeds safety limits.")
            }
            guard native.samples.allSatisfy({ s in
                s.snapshot.windows.count <= 64
                    && s.snapshot.windows.allSatisfy { $0.usedPercent.isFinite && (0...100).contains($0.usedPercent) }
            }) else {
                throw UsageError.unavailable("Imported history contains out-of-range quota values.")
            }
            guard native.ampReports.allSatisfy({ r in
                r.end >= r.start
                    && r.recordedCostUSD.map { $0.isFinite && $0 >= 0 } ?? true
                    && r.includedOrbHours.map { $0.isFinite && $0 >= 0 } ?? true
            }) else {
                throw UsageError.unavailable("Imported AMP history contains invalid values.")
            }
            return native
        }

        // 2. Fallback: sanitized PULSARBAR export or Desktop ISO-8601 JSON format (with fractional seconds & key aliases).
        struct PortableExport: Decodable {
            struct PortableWindow: Decodable {
                let id: String
                let title: String
                let usedPercent: Double
                let resetsAt: Date?

                enum CodingKeys: String, CodingKey {
                    case id, title, usedPercent, used, resetsAt
                }
                init(from decoder: Decoder) throws {
                    let c = try decoder.container(keyedBy: CodingKeys.self)
                    id = try c.decode(String.self, forKey: .id)
                    title = (try? c.decode(String.self, forKey: .title)) ?? id
                    if let pct = try c.decodeIfPresent(Double.self, forKey: .usedPercent) {
                        usedPercent = pct
                    } else if let pct = try c.decodeIfPresent(Double.self, forKey: .used) {
                        usedPercent = pct
                    } else {
                        throw DecodingError.keyNotFound(CodingKeys.usedPercent, .init(codingPath: c.codingPath, debugDescription: "Missing usedPercent/used"))
                    }
                    resetsAt = try c.decodeIfPresent(Date.self, forKey: .resetsAt)
                }
            }
            struct PortableSnapshot: Decodable {
                let fetchedAt: Date
                let plan: String?
                let windows: [PortableWindow]
            }
            struct PortableSample: Decodable {
                let provider: String
                let accountID: UUID?
                let fetchedAt: Date?
                let plan: String?
                let windows: [PortableWindow]?
                let snapshot: PortableSnapshot?
            }
            struct PortableAmpWeek: Decodable {
                let start: Date
                let end: Date
                let accountID: UUID?
                let recordedCostUSD: Double?
                let tokens: Int64?
                let includedOrbHours: Double?

                enum CodingKeys: String, CodingKey {
                    case start, end, accountID, recordedCostUSD, cost, tokens, includedOrbHours, orbHours
                }
                init(from decoder: Decoder) throws {
                    let c = try decoder.container(keyedBy: CodingKeys.self)
                    start = try c.decode(Date.self, forKey: .start)
                    end = try c.decode(Date.self, forKey: .end)
                    accountID = try c.decodeIfPresent(UUID.self, forKey: .accountID)
                    recordedCostUSD = try c.decodeIfPresent(Double.self, forKey: .recordedCostUSD)
                        ?? (try c.decodeIfPresent(Double.self, forKey: .cost))
                    tokens = try c.decodeIfPresent(Int64.self, forKey: .tokens)
                    includedOrbHours = try c.decodeIfPresent(Double.self, forKey: .includedOrbHours)
                        ?? (try c.decodeIfPresent(Double.self, forKey: .orbHours))
                }
            }
            let samples: [PortableSample]?
            let ampReports: [PortableAmpWeek]?
        }

        let isoFrac = ISO8601DateFormatter()
        isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoPlain = ISO8601DateFormatter()
        isoPlain.formatOptions = [.withInternetDateTime]

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { dec in
            let container = try dec.singleValueContainer()
            if let s = try? container.decode(String.self) {
                if let d = isoFrac.date(from: s) ?? isoPlain.date(from: s) {
                    return d
                }
            } else if let ref = try? container.decode(Double.self), ref.isFinite {
                let d = Date(timeIntervalSinceReferenceDate: ref)
                if d >= .distantPast && d <= .distantFuture { return d }
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid date")
        }
        let portable: PortableExport
        do {
            portable = try decoder.decode(PortableExport.self, from: data)
        } catch {
            throw UsageError.unavailable("Could not recognize this JSON file as a PULSARBAR history archive or export.")
        }

        let rawSamples = portable.samples ?? []
        let rawReports = portable.ampReports ?? []
        guard rawSamples.count <= 100_000, rawReports.count <= 10_000 else {
            throw UsageError.unavailable("Import file exceeds safety caps.")
        }

        var archive = UsageHistoryArchive()
        for sample in rawSamples {
            guard let provider = HistoryProvider(rawValue: sample.provider) else { continue }
            let fetchedAt: Date
            let plan: String?
            let rawWindows: [PortableExport.PortableWindow]
            if let snap = sample.snapshot {
                fetchedAt = snap.fetchedAt
                plan = snap.plan
                rawWindows = snap.windows
            } else if let ts = sample.fetchedAt, let wins = sample.windows {
                fetchedAt = ts
                plan = sample.plan
                rawWindows = wins
            } else {
                continue
            }
            guard rawWindows.count <= 64 else { continue }
            var windows: [UsageWindow] = []
            for w in rawWindows {
                guard w.usedPercent.isFinite, (0...100).contains(w.usedPercent) else {
                    throw UsageError.unavailable("Imported history contains out-of-range quota values.")
                }
                windows.append(UsageWindow(id: w.id, title: w.title, usedPercent: w.usedPercent, resetsAt: w.resetsAt))
            }
            guard !windows.isEmpty else { continue }
            let snapshot = UsageSnapshot(windows: windows, plan: plan, fetchedAt: fetchedAt)
            archive.record(provider: provider, snapshot: snapshot, accountID: sample.accountID)
        }
        for report in rawReports {
            guard report.end >= report.start else { continue }
            if let c = report.recordedCostUSD, (!c.isFinite || c < 0) { continue }
            if let o = report.includedOrbHours, (!o.isFinite || o < 0) { continue }
            var item = AmpWeekReport(
                start: report.start,
                end: report.end,
                retrievedAt: report.end,
                recordedCostUSD: report.recordedCostUSD,
                tokens: report.tokens,
                includedOrbHours: report.includedOrbHours,
                orbRuntimeHours: nil
            )
            item.accountID = report.accountID
            archive.record(report: item)
        }
        guard !archive.samples.isEmpty || !archive.ampReports.isEmpty else {
            throw UsageError.unavailable("No valid PULSARBAR history samples were found in this file.")
        }
        return archive
    }
}
