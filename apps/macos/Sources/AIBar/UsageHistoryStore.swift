import Foundation
import UsageCore

@MainActor
final class UsageHistoryStore: ObservableObject {
    @Published private(set) var archive: UsageHistoryArchive
    @Published private(set) var error: String?
    @Published private(set) var isLoaded: Bool
    @Published private(set) var fileSizeBytes: Int64?
    private(set) var revision: UInt64 = 0
    private(set) var recordedAccounts: Set<UUID> = []
    private(set) var recordedPrimaryProviders: Set<HistoryProvider> = []
    private let file: HistoryFile?
    private var writable = true
    private var dirty = false
    private var saveTask: Task<Void, Never>?
    private let saveQueue = DispatchQueue(label: "com.taylor.aibar.history-io", qos: .utility)

    // Revision-keyed in-memory view caches so SwiftUI body re-evaluations never rescan 26 weeks of samples.
    private var cacheRevision: UInt64 = UInt64.max
    private var cachedWindows: [String: [(id: String, title: String)]] = [:]
    private var cachedObserved: [String: [ObservedWeek]] = [:]
    private var cachedOverviews: [String: [ProviderHeatmapRow]] = [:]
    private var cachedRightSizing: [String: [PlanRightSizingSignal]] = [:]
    private var cachedRhythm: [String: BurnRhythmSummary?] = [:]
    private var cachedIntraWeek: [String: [HistoryDataPoint]] = [:]

    var storageURL: URL? { file?.url }

    init(url: URL? = HistoryFile.defaultURL, asyncLoad: Bool = false) {
        guard let url else {
            file = nil
            archive = UsageHistoryArchive()
            isLoaded = true
            return
        }
        let file = HistoryFile(url: url)
        self.file = file
        if asyncLoad {
            archive = UsageHistoryArchive()
            isLoaded = false
            Task.detached(priority: .userInitiated) {
                let result: Result<(UsageHistoryArchive, Int64?), Error> = Result {
                    let loaded = try file.load()
                    let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
                    return (loaded, size)
                }
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    switch result {
                    case let .success((loaded, size)):
                        var merged = loaded
                        merged.merge(from: self.archive)
                        self.archive = merged
                        self.fileSizeBytes = size
                        self.rebuildIndex()
                        self.bumpRevision()
                        if self.dirty { self.scheduleSave() }
                    case let .failure(loadError):
                        self.error = "History could not be read. The existing file has been preserved. \(loadError.localizedDescription)"
                        self.writable = false
                        self.dirty = false
                    }
                    self.isLoaded = true
                }
            }
        } else {
            isLoaded = true
            do {
                archive = try file.load()
                fileSizeBytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
                rebuildIndex()
            } catch {
                archive = UsageHistoryArchive()
                self.error = "History could not be read. The existing file has been preserved. \(error.localizedDescription)"
                writable = false
            }
        }
    }

    private func bumpRevision() {
        revision &+= 1
        invalidateCaches()
    }

    private func invalidateCaches() {
        cacheRevision = revision
        cachedWindows.removeAll(keepingCapacity: true)
        cachedObserved.removeAll(keepingCapacity: true)
        cachedOverviews.removeAll(keepingCapacity: true)
        cachedRightSizing.removeAll(keepingCapacity: true)
        cachedRhythm.removeAll(keepingCapacity: true)
        cachedIntraWeek.removeAll(keepingCapacity: true)
    }

    private func ensureCacheCurrent() {
        if cacheRevision != revision { invalidateCaches() }
    }

    private func rebuildIndex() {
        recordedAccounts.removeAll(keepingCapacity: true)
        recordedPrimaryProviders.removeAll(keepingCapacity: true)
        for sample in archive.samples {
            if let accountID = sample.accountID {
                recordedAccounts.insert(accountID)
            } else {
                recordedPrimaryProviders.insert(sample.provider)
            }
        }
        for report in archive.ampReports {
            if let accountID = report.accountID {
                recordedAccounts.insert(accountID)
            } else {
                recordedPrimaryProviders.insert(.amp)
            }
        }
    }

    func hasSamples(for provider: HistoryProvider, accountID: UUID, isPrimary: Bool) -> Bool {
        recordedAccounts.contains(accountID) || (isPrimary && recordedPrimaryProviders.contains(provider))
    }

    func cachedWindowNames(provider: HistoryProvider, accountID: UUID) -> [(id: String, title: String)] {
        ensureCacheCurrent()
        let key = "\(provider.rawValue):\(accountID.uuidString)"
        if let hit = cachedWindows[key] { return hit }
        let computed = archive.windowNames(provider: provider, accountID: accountID)
        cachedWindows[key] = computed
        return computed
    }

    func cachedObservedWeeks(provider: HistoryProvider, windowID: String, at now: Date,
                             count: Int, accountID: UUID) -> [ObservedWeek] {
        ensureCacheCurrent()
        let weekKey = Int(HistoryCalendar.weeks(at: now, count: 1).first?.start.timeIntervalSince1970 ?? 0)
        let key = "\(provider.rawValue):\(accountID.uuidString):\(windowID):\(count):\(weekKey)"
        if let hit = cachedObserved[key] { return hit }
        let computed = archive.observedWeeks(provider: provider, windowID: windowID, at: now, count: count, accountID: accountID)
        cachedObserved[key] = computed
        return computed
    }

    func cachedOverview(at now: Date, count: Int, accounts: [TrackedAccount],
                        providerOrder: [HistoryProvider]) -> [ProviderHeatmapRow] {
        ensureCacheCurrent()
        let weekKey = Int(HistoryCalendar.weeks(at: now, count: 1).first?.start.timeIntervalSince1970 ?? 0)
        let acctKey = accounts.map { "\($0.id.uuidString):\($0.identity):\($0.monthlyCostUSD ?? -1)" }.joined(separator: ",")
        let orderKey = providerOrder.map(\.rawValue).joined(separator: ",")
        let key = "\(count):\(weekKey):\(orderKey):\(acctKey)"
        if let hit = cachedOverviews[key] { return hit }
        let computed = archive.providerOverview(at: now, count: count, accounts: accounts, providerOrder: providerOrder)
        cachedOverviews[key] = computed
        return computed
    }

    func cachedRightSizingSignals(at now: Date, count: Int, accounts: [TrackedAccount],
                                  providerOrder: [HistoryProvider]) -> [PlanRightSizingSignal] {
        ensureCacheCurrent()
        let weekKey = Int(HistoryCalendar.weeks(at: now, count: 1).first?.start.timeIntervalSince1970 ?? 0)
        let acctKey = accounts.map { "\($0.id.uuidString):\($0.identity):\($0.monthlyCostUSD ?? -1)" }.joined(separator: ",")
        let orderKey = providerOrder.map(\.rawValue).joined(separator: ",")
        let key = "\(count):\(weekKey):\(orderKey):\(acctKey)"
        if let hit = cachedRightSizing[key] { return hit }
        let computed = archive.rightSizingSignals(at: now, count: count, accounts: accounts, providerOrder: providerOrder)
        cachedRightSizing[key] = computed
        return computed
    }

    func cachedBurnRhythm(at now: Date, count: Int) -> BurnRhythmSummary? {
        ensureCacheCurrent()
        let weekKey = Int(HistoryCalendar.weeks(at: now, count: 1).first?.start.timeIntervalSince1970 ?? 0)
        let key = "\(count):\(weekKey)"
        if let hit = cachedRhythm[key] { return hit }
        let computed = archive.burnRhythm(at: now, count: count)
        cachedRhythm[key] = computed
        return computed
    }

    func cachedIntraWeekSeries(provider: HistoryProvider, windowID: String, week: HistoryWeek,
                               accountID: UUID) -> [HistoryDataPoint] {
        ensureCacheCurrent()
        let key = "\(provider.rawValue):\(accountID.uuidString):\(windowID):\(Int(week.start.timeIntervalSince1970))"
        if let hit = cachedIntraWeek[key] { return hit }
        let computed = archive.intraWeekSeries(provider: provider, windowID: windowID, week: week, accountID: accountID)
        cachedIntraWeek[key] = computed
        return computed
    }

    func importArchive(from url: URL) throws -> HistoryMergeSummary {
        guard writable else {
            throw UsageError.unavailable("The local history file could not be read and is currently locked to prevent overwriting.")
        }
        let imported = try HistoryFile.loadForImport(from: url)
        let summary = archive.mergeWithStats(from: imported)
        rebuildIndex()
        bumpRevision()
        dirty = true
        if isLoaded { flush(wait: false) }
        return summary
    }

    func syncFolder(at folderURL: URL) throws -> HistoryFolderSyncResult {
        guard writable else {
            throw UsageError.unavailable("The local history file could not be read and is currently locked to prevent overwriting.")
        }
        let result = try HistoryFolderSync.sync(archive: &archive, folderURL: folderURL)
        if result.mergeSummary.addedSamples > 0 || result.mergeSummary.addedAmpReports > 0 || result.mergeSummary.updatedAmpReports > 0 {
            rebuildIndex()
            bumpRevision()
            dirty = true
            if isLoaded { flush(wait: false) }
        }
        return result
    }

    /// Runs folder sync I/O off the main thread and merges newly imported peer data back cleanly.
    func syncFolderAsync(at folderURL: URL) async throws -> HistoryFolderSyncResult {
        guard writable else {
            throw UsageError.unavailable("The local history file could not be read and is currently locked to prevent overwriting.")
        }
        let snapshotArchive = archive
        let (mergedArchive, result) = try await Task.detached(priority: .utility) { () throws -> (UsageHistoryArchive, HistoryFolderSyncResult) in
            var copy = snapshotArchive
            let res = try HistoryFolderSync.sync(archive: &copy, folderURL: folderURL)
            return (copy, res)
        }.value
        if result.mergeSummary.addedSamples > 0 || result.mergeSummary.addedAmpReports > 0 || result.mergeSummary.updatedAmpReports > 0 {
            archive.merge(from: mergedArchive)
            rebuildIndex()
            bumpRevision()
            dirty = true
            if isLoaded { flush(wait: false) }
        }
        return result
    }

    func record(_ provider: HistoryProvider, snapshot: UsageSnapshot, accountID: UUID? = nil) {
        guard writable, archive.samples.last(where: { $0.provider == provider && $0.accountID == accountID })?.snapshot.fetchedAt != snapshot.fetchedAt else { return }
        archive.record(provider: provider, snapshot: snapshot, accountID: accountID)
        if let accountID { recordedAccounts.insert(accountID) }
        else { recordedPrimaryProviders.insert(provider) }
        bumpRevision()
        dirty = true
        if isLoaded { scheduleSave() }
    }

    func record(_ report: AmpWeekReport, saveImmediately: Bool = true) {
        guard writable else { return }
        archive.record(report: report)
        if let accountID = report.accountID { recordedAccounts.insert(accountID) }
        else { recordedPrimaryProviders.insert(.amp) }
        bumpRevision()
        dirty = true
        if isLoaded && saveImmediately { scheduleSave() }
    }

    func flush(wait: Bool = false) {
        guard writable, dirty, isLoaded, let file else { return }
        saveTask?.cancel()
        saveTask = nil
        dirty = false
        let snapshot = archive
        if wait {
            let result: Result<Int64?, Error> = saveQueue.sync {
                Result {
                    try file.save(snapshot)
                    return (try? FileManager.default.attributesOfItem(atPath: file.url.path)[.size] as? NSNumber)?.int64Value
                }
            }
            applySaveResult(result)
        } else {
            persistAsync(snapshot, to: file)
        }
    }

    private func scheduleSave() {
        guard file != nil else { return }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(1200)) } catch { return }
            self?.flush(wait: false)
        }
    }

    private func persistAsync(_ snapshot: UsageHistoryArchive, to file: HistoryFile) {
        saveQueue.async { [weak self] in
            let result: Result<Int64?, Error> = Result {
                try file.save(snapshot)
                return (try? FileManager.default.attributesOfItem(atPath: file.url.path)[.size] as? NSNumber)?.int64Value
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.applySaveResult(result)
                }
            }
        }
    }

    private func applySaveResult(_ result: Result<Int64?, Error>) {
        switch result {
        case let .success(size):
            self.error = nil
            if let size { self.fileSizeBytes = size }
        case let .failure(saveError):
            self.error = "History could not be saved: \(saveError.localizedDescription)"
        }
    }
}
