import AppKit
import Combine
import ServiceManagement
import UsageCore
import WidgetKit

@MainActor
enum LaunchAtLogin {
    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    static var requiresApproval: Bool {
        SMAppService.mainApp.status == .requiresApproval
    }

    static func setEnabled(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }
}

@MainActor
final class UsageStore: ObservableObject {
    static let shared = UsageStore()
    @Published private(set) var providerOrder: [HistoryProvider] = [.claude, .codex, .gemini, .amp, .grok]
    @Published private(set) var activeProviders: Set<HistoryProvider> = []
    private let preferences: UserDefaults
    @Published var trackedAccounts = TrackedAccount.defaults
    @Published var additionalReadings: [UUID: AccountReading] = [:]
    @Published var accountSettingsError: String?
    @Published var menuBarInsightCount = 0
    @Published var menuBarReadout: String?
    @Published var menuBarDualBars: MenuBarDualBars?
    @Published var claudeCodeSummary: ClaudeCodeSummary?
    @Published var codexLocalSummary: CodexLocalSummary?
    @Published var localAgentTelemetry: LocalAgentTelemetrySummary?
    @Published var syncFolderStatus: String?
    @Published var snoozedUntil: [String: Date] = [:]
    @Published var openRouter: OpenRouterCreditSnapshot?
    @Published var openRouterError: String?
    @Published var openRouterConfigured = false
    @Published var openRouterLoading = false
    @Published var alertPermissionDenied = false
    private var alertEvaluator: UsageAlertEvaluator
    private var claudeCodeTask: Task<Void, Never>?
    private var folderSyncTask: Task<Void, Never>?
    private var lastFolderSync = Date.distantPast
    private var lastSyncedWidgetSnapshot: WidgetSnapshot?
    private let registry = AccountRegistryFile()
    private let registration: AccountRegistration?
    private var registryWritable = true
    private var grokClients: [UUID: GrokConnection] = [:]
    private var extraClaude: [UUID: ClaudeConnection] = [:]
    private var extraCodex: [UUID: CodexClient] = [:]
    private var extraAmp: [UUID: AmpClient] = [:]
    private var extraGemini: [UUID: GeminiClient] = [:]
    @Published var gemini: GeminiSnapshot?
    @Published var geminiError: String?
    @Published var geminiLoading = false
    private let geminiClient = GeminiClient()
    @Published var amp: AmpSnapshot?
    @Published var ampError: String?
    @Published var ampLoading = false
    @Published var historyLoading = false
    @Published var historyImportError: String?
    @Published var updateChecking = false
    @Published var updateResult: ReleaseCheckResult?
    let history: UsageHistoryStore
    private let ampClient = AmpClient()
    private var historyTask: Task<Void, Never>?
    private let startServices: Bool
    @Published var codex: UsageSnapshot?
    @Published var claude: UsageSnapshot?
    @Published var codexError: String?
    @Published var claudeError: String?
    @Published var codexLoading = false
    @Published var claudeLoading = false
    @Published var now = Date()
    @Published var refreshIntervalMinutes = 5 {
        didSet {
            let clamped = min(30, max(1, refreshIntervalMinutes))
            if clamped != refreshIntervalMinutes {
                refreshIntervalMinutes = clamped
                return
            }
            preferences.set(clamped, forKey: "refreshIntervalMinutes")
        }
    }
    let claudeConnection = ClaudeConnection()
    private let codexClient = CodexClient()
    private var timer: AnyCancellable?
    private var planPersistTask: Task<Void, Never>?
    private var lastRefresh = Date.distantPast
    private var wakeObserver: NSObjectProtocol?

    init(historyURL: URL? = HistoryFile.defaultURL, startServices: Bool = true, preferences: UserDefaults = .standard, registration: AccountRegistration? = nil) {
        self.registration = registration ?? (startServices ? AccountRegistration(save: registry.save) : nil)
        self.preferences = preferences
        self.alertEvaluator = UsageAlertEvaluator(restoredKeys: preferences.stringArray(forKey: "notifiedAlertKeys") ?? [])
        if let rawSnooze = preferences.dictionary(forKey: "snoozedAlerts") as? [String: Double] {
            let nowEpoch = Date().timeIntervalSince1970
            snoozedUntil = rawSnooze.compactMapValues { $0 > nowEpoch ? Date(timeIntervalSince1970: $0) : nil }
        }
        if let savedInterval = preferences.object(forKey: "refreshIntervalMinutes") as? Int {
            refreshIntervalMinutes = min(30, max(1, savedInterval))
        }
        activeProviders = Set((preferences.stringArray(forKey: "activeProviders") ?? []).compactMap(HistoryProvider.init(rawValue:)))
        providerOrder = ProviderOrdering.normalized(preferences.stringArray(forKey: "providerOrder") ?? [])
        history = UsageHistoryStore(url: historyURL, asyncLoad: startServices)
        self.startServices = startServices
        if startServices {
            openRouterConfigured = OpenRouterKeychain.isConfigured
            do { trackedAccounts = try registry.load() }
            catch { registryWritable = false; accountSettingsError = "Accounts could not be read. The existing file has been preserved." }
        }
        claudeConnection.onRenewal = { [weak self] date, _ in self?.recordSubscriptionRenewal(date, for: TrackedAccount.primary(.claude).id) }
        claudeConnection.onSnapshot = { [weak self] snapshot, email in
            if let email { self?.recordIdentity(email, for: TrackedAccount.primary(.claude).id) }
            self?.claude = snapshot
            self?.claudeError = nil
            self?.claudeLoading = false
            self?.history.record(.claude, snapshot: snapshot, accountID: TrackedAccount.primary(.claude).id)
            self?.updateInsightBadge()
            return true
        }
        claudeConnection.onError = { [weak self] message in
            self?.claudeError = message
            self?.claudeLoading = false
        }
        guard startServices else { return }
        timer = Timer.publish(every: 30, on: .main, in: .common).autoconnect().sink { [weak self] date in
            guard let self else { return }
            if !Calendar.current.isDate(self.now, inSameDayAs: date) {
                self.now = date
            }
            self.updateInsightBadge(at: date)
            if date.timeIntervalSince(self.lastRefresh) >= Double(self.refreshIntervalMinutes * 60) { self.refresh() }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func refreshIfNeeded() {
        guard startServices else { return }
        now = Date()
        if now.timeIntervalSince(lastRefresh) >= 60 { refresh() }
    }

    func refresh() {
        guard startServices else { return }
        lastRefresh = Date()
        now = lastRefresh
        if !codexLoading {
            codexLoading = true
            Task {
                defer { codexLoading = false }
                do {
                    codex = try await codexClient.fetch()
                    codexError = nil
                    if let codex { history.record(.codex, snapshot: codex, accountID: TrackedAccount.primary(.codex).id) }
                    if let email = try? await codexClient.accountEmail() { recordIdentity(email, for: TrackedAccount.primary(.codex).id) }
                    updateInsightBadge()
                } catch { codexError = error.localizedDescription }
            }
        }
        if !geminiLoading {
            geminiLoading = true
            Task {
                defer { geminiLoading = false }
                do {
                    gemini = try await geminiClient.fetch(force: true)
                    geminiError = nil
                    if let gemini { history.record(.gemini, snapshot: gemini.usage, accountID: TrackedAccount.primary(.gemini).id) }
                    if let email = geminiClient.accountEmail { recordIdentity(email, for: TrackedAccount.primary(.gemini).id) }
                    updateInsightBadge()
                } catch { geminiError = error.localizedDescription }
            }
        }
        if !ampLoading {
            ampLoading = true
            Task {
                defer { ampLoading = false }
                do {
                    amp = try await ampClient.fetch(force: true)
                    ampError = nil
                    if let amp { history.record(.amp, snapshot: amp.usage, accountID: TrackedAccount.primary(.amp).id) }
                    if let email = amp?.email { recordIdentity(email, for: TrackedAccount.primary(.amp).id) }
                    updateInsightBadge()
                    loadAMPHistory()
                } catch { ampError = error.localizedDescription }
            }
        }
        if !claudeLoading {
            claudeLoading = true
            claudeConnection.refresh()
        }
        refreshClaudeCodeTelemetry()
        refreshOpenRouter()
        syncFolderIfDue()
        for account in trackedAccounts where !account.isPrimary || account.service == .grok { refreshAccount(account.id) }
    }

    func refreshClaudeCodeTelemetry() {
        guard startServices else { return }
        claudeCodeTask?.cancel()
        claudeCodeTask = Task.detached(priority: .utility) {
            async let ccScan = Task.detached(priority: .utility) { ClaudeCodeTelemetryScanner.shared.scan() }.value
            async let cxScan = Task.detached(priority: .utility) { CodexLocalTelemetryScanner.shared.scan() }.value
            async let gcScan = Task.detached(priority: .utility) { ExtraLocalAgentScanner.shared.scanGeminiCLI() }.value
            async let ocScan = Task.detached(priority: .utility) { ExtraLocalAgentScanner.shared.scanOpenCode() }.value
            let (cc, cx, gc, oc) = await (ccScan, cxScan, gcScan, ocScan)
            let combined = LocalAgentTelemetrySummary.combine(claude: cc, codex: cx, geminiCLI: gc, opencode: oc)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                self?.claudeCodeSummary = cc
                self?.codexLocalSummary = cx
                self?.localAgentTelemetry = combined
                self?.syncWidgetSnapshot()
            }
        }
    }

    func syncFolderIfDue(force: Bool = false) {
        guard startServices, history.isLoaded,
              let path = preferences.string(forKey: "syncFolderPath"), !path.isEmpty else { return }
        let now = Date()
        if !force && now.timeIntervalSince(lastFolderSync) < 600 { return }
        lastFolderSync = now
        let folderURL = URL(fileURLWithPath: path, isDirectory: true)
        folderSyncTask?.cancel()
        folderSyncTask = Task { [weak self] in
            guard let self else { return }
            do {
                let res = try await self.history.syncFolderAsync(at: folderURL)
                guard !Task.isCancelled else { return }
                self.syncFolderStatus = res.summaryText
            } catch {
                guard !Task.isCancelled else { return }
                self.syncFolderStatus = "Sync failed: \(error.localizedDescription)"
            }
        }
    }

    func setSyncFolder(_ url: URL?) {
        if let url {
            preferences.set(url.path, forKey: "syncFolderPath")
            syncFolderIfDue(force: true)
        } else {
            preferences.removeObject(forKey: "syncFolderPath")
            syncFolderStatus = nil
        }
    }

    func snoozeAlerts(for accountID: UUID, until date: Date) {
        snoozedUntil[accountID.uuidString] = date
        persistSnoozes()
        updateInsightBadge()
    }

    func clearSnooze(for key: String) {
        snoozedUntil.removeValue(forKey: key)
        persistSnoozes()
        updateInsightBadge()
    }

    private func persistSnoozes() {
        let nowEpoch = Date().timeIntervalSince1970
        let active = snoozedUntil.filter { $0.value.timeIntervalSince1970 > nowEpoch }
        snoozedUntil = active
        let raw = active.mapValues { $0.timeIntervalSince1970 }
        preferences.set(raw, forKey: "snoozedAlerts")
    }

    func refreshOpenRouter() {
        guard startServices, !openRouterLoading, let key = OpenRouterKeychain.load() else {
            openRouterConfigured = startServices ? OpenRouterKeychain.isConfigured : openRouterConfigured
            return
        }
        openRouterConfigured = true
        openRouterLoading = true
        Task {
            defer { openRouterLoading = false }
            do {
                openRouter = try await OpenRouterClient.fetch(apiKey: key)
                openRouterError = nil
            } catch {
                openRouterError = error.localizedDescription
            }
        }
    }

    func saveOpenRouterKey(_ key: String) throws {
        try OpenRouterKeychain.save(key)
        openRouterConfigured = true
        openRouterError = nil
        refreshOpenRouter()
    }

    func removeOpenRouterKey() {
        OpenRouterKeychain.delete()
        openRouterConfigured = false
        openRouter = nil
        openRouterError = nil
    }

    func setNotificationsEnabled(_ enabled: Bool) {
        preferences.set(enabled, forKey: "alertsEnabled")
        if enabled {
            UsageNotificationBridge.requestPermission { [weak self] granted in
                self?.alertPermissionDenied = !granted
            }
        } else {
            alertPermissionDenied = false
        }
        updateInsightBadge()
    }

    func connectClaude() {
        activateProvider(.claude)
        claudeLoading = true
        claudeConnection.show()
    }

    func loadAMPHistory(accountID: UUID? = nil, weeksCount: Int = 8) {
        guard startServices, !historyLoading, AmpClient.executablePath != nil else { return }
        let selectedID = accountID ?? TrackedAccount.primary(.amp).id
        guard let account = trackedAccounts.first(where: { $0.id == selectedID && $0.service == .amp }) else { return }
        let reportID: UUID? = account.isPrimary ? nil : account.id
        let client: AmpClient
        if account.isPrimary { client = ampClient }
        else {
            client = extraAmp[account.id] ?? AmpClient(accountID: account.id)
            extraAmp[account.id] = client
        }
        let now = Date()
        let clampedCount = min(26, max(8, weeksCount))
        let weeks = HistoryCalendar.weeks(at: now, count: clampedCount)
        let needed = weeks.filter { week in
            guard let report = history.archive.ampReports.first(where: { $0.start == week.start && $0.accountID == reportID }) else { return true }
            if week.end > now { return now.timeIntervalSince(report.retrievedAt) >= 3600 }
            return report.end < week.end
        }
        guard !needed.isEmpty else { return }
        historyLoading = true
        historyImportError = nil
        historyTask = Task {
            var imported = false
            defer {
                if imported { history.flush() }
                historyLoading = false
            }
            for week in needed {
                guard !Task.isCancelled else { return }
                do {
                    var report = try await client.fetchWeek(start: week.start, end: min(week.end, now), account: account)
                    guard !Task.isCancelled else { return }
                    report.accountID = reportID
                    history.record(report, saveImmediately: false)
                    imported = true
                } catch {
                    historyImportError = "AMP history import stopped: \(error.localizedDescription) Saved weeks remain available."
                    return
                }
            }
        }
    }

    func stop() {
        timer?.cancel()
        timer = nil
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
        if planPersistTask != nil {
            planPersistTask?.cancel()
            planPersistTask = nil
            persistAccounts()
        }
        historyTask?.cancel()
        claudeCodeTask?.cancel()
        folderSyncTask?.cancel()
        history.flush(wait: true)
        claudeConnection.stop()
        codexClient.stop()
        ampClient.stop()
        geminiClient.stop()
        extraClaude.values.forEach { $0.stop() }
        grokClients.values.forEach { $0.stop() }
        extraCodex.values.forEach { $0.stop() }
        extraAmp.values.forEach { $0.stop() }
        extraGemini.values.forEach { $0.stop() }
    }
}

extension UsageStore {
    var accountReadings: [AccountReading] {
        providerOrder.flatMap { service in
            trackedAccounts.filter { $0.service == service }.map { account in
                if !account.isPrimary {
                    var reading = additionalReadings[account.id] ?? AccountReading(account: account, error: "Connect this account in Settings.")
                    reading = AccountReading(account: account, snapshot: reading.snapshot, amp: reading.amp, gemini: reading.gemini, error: reading.error, loading: reading.loading)
                    return reading
                }
                switch service {
                case .grok:
                    let reading = additionalReadings[account.id] ?? AccountReading(account: account, error: "Connect Grok to read your subscription usage.")
                    return AccountReading(account: account, snapshot: reading.snapshot, error: reading.error, loading: reading.loading)
                case .claude: return AccountReading(account: account, snapshot: claude, error: claudeError, loading: claudeLoading)
                case .codex: return AccountReading(account: account, snapshot: codex, error: codexError, loading: codexLoading)
                case .gemini: return AccountReading(account: account, snapshot: gemini?.usage, gemini: gemini, error: geminiError, loading: geminiLoading)
                case .amp: return AccountReading(account: account, snapshot: amp?.usage, amp: amp, error: ampError, loading: ampLoading)
                }
            }
        }
    }
    var insightThresholds: InsightThresholds {
        let defaults = preferences
        return InsightThresholds(aheadPoints: defaults.object(forKey: "aheadPoints") as? Int ?? 10,
                                 behindPoints: defaults.object(forKey: "behindPoints") as? Int ?? 15,
                                 minimumElapsedPercent: defaults.object(forKey: "minimumElapsedPercent") as? Int ?? 20)
    }
    func accountInsights(at date: Date) -> [AccountInsight] {
        AccountInsights.generate(accountReadings.map { AccountUsageReading(account: $0.account, snapshot: $0.snapshot, unavailable: $0.error != nil) }, at: date, thresholds: insightThresholds)
    }
    var alertSettings: UsageAlertSettings {
        let defaults = preferences
        return UsageAlertSettings(
            enabled: defaults.bool(forKey: "alertsEnabled"),
            warnThresholdPercent: defaults.object(forKey: "alertsWarnThreshold") as? Int ?? 85,
            notifyOnReset: defaults.object(forKey: "alertsNotifyOnReset") as? Bool ?? true,
            notifyOnExpiringCredits: defaults.object(forKey: "alertsNotifyOnExpiring") as? Bool ?? true,
            quietHoursEnabled: defaults.bool(forKey: "alertsQuietEnabled"),
            quietStartHour: defaults.object(forKey: "alertsQuietStart") as? Int ?? 22,
            quietEndHour: defaults.object(forKey: "alertsQuietEnd") as? Int ?? 8,
            snoozedUntil: snoozedUntil
        )
    }

    func upcomingEvents(at date: Date = Date(), limit: Int = 8) -> [UpcomingEvent] {
        let usageReadings = accountReadings.map {
            AccountUsageReading(account: $0.account, snapshot: $0.snapshot, unavailable: $0.error != nil)
        }
        return ResetTimeline.upcoming(readings: usageReadings, accounts: trackedAccounts, at: date, limit: limit)
    }

    func bestHeadroom(at date: Date = Date()) -> BestHeadroomPick? {
        let usageReadings = accountReadings.map {
            AccountUsageReading(account: $0.account, snapshot: $0.snapshot, unavailable: $0.error != nil)
        }
        return ResetTimeline.bestHeadroom(readings: usageReadings, at: date)
    }

    func updateInsightBadge(at date: Date? = nil) {
        let evalDate = date ?? now
        let usageReadings = accountReadings.map {
            AccountUsageReading(account: $0.account, snapshot: $0.snapshot, unavailable: $0.error != nil)
        }
        let next = AccountInsights.generate(usageReadings, at: evalDate, thresholds: insightThresholds).count
        if menuBarInsightCount != next {
            menuBarInsightCount = next
        }
        let mode = MenuBarDisplayMode(rawValue: preferences.string(forKey: "menuBarDisplayMode") ?? "") ?? .iconOnly
        let pinned = HistoryProvider(rawValue: preferences.string(forKey: "menuBarPinnedProvider") ?? "") ?? .claude
        let showUsed = preferences.object(forKey: "showUsedUsage") as? Bool ?? true
        let nextReadout = MenuBarReadout.text(readings: usageReadings, mode: mode, pinnedProvider: pinned, showUsed: showUsed, at: evalDate)
        if menuBarReadout != nextReadout {
            menuBarReadout = nextReadout
        }
        let nextBars = mode == .dualBars
            ? MenuBarReadout.dualBars(readings: usageReadings, pinnedProvider: pinned, showUsed: showUsed, at: evalDate)
            : nil
        if menuBarDualBars != nextBars {
            menuBarDualBars = nextBars
        }
        if startServices {
            let alerts = alertEvaluator.evaluate(readings: usageReadings, settings: alertSettings, at: evalDate)
            if !alerts.isEmpty {
                preferences.set(alertEvaluator.persistedKeys, forKey: "notifiedAlertKeys")
                UsageNotificationBridge.post(alerts)
            }
            syncWidgetSnapshot(at: evalDate)
        }
    }

    func widgetSnapshot(at date: Date = Date(), showUsed: Bool? = nil) -> WidgetSnapshot {
        let used = showUsed ?? (preferences.object(forKey: "showUsedUsage") as? Bool ?? true)
        var geminiGroups: [UUID: [GeminiQuotaGroup]] = [:]
        for reading in accountReadings {
            if let g = reading.gemini?.groups, !g.isEmpty {
                geminiGroups[reading.account.id] = g
            }
        }
        let usageReadings = accountReadings.map {
            AccountUsageReading(account: $0.account, snapshot: $0.snapshot, unavailable: $0.error != nil)
        }
        return WidgetSnapshot.build(
            readings: usageReadings,
            geminiGroupsByAccount: geminiGroups,
            showUsed: used,
            claudeCode: claudeCodeSummary,
            localAgents: localAgentTelemetry,
            at: date
        )
    }

    private func syncWidgetSnapshot(at date: Date = Date()) {
        guard startServices, Bundle.main.bundleURL.pathExtension == "app" else { return }
        let snap = widgetSnapshot(at: date)
        if let prev = lastSyncedWidgetSnapshot, prev.hasSameContent(as: snap) {
            return
        }
        lastSyncedWidgetSnapshot = snap
        DispatchQueue.global(qos: .utility).async {
            WidgetSnapshotFile.save(snap)
            WidgetCenter.shared.reloadAllTimelines()
        }
    }
    private func persistAccounts() {
        guard startServices, registryWritable else { return }
        do { try registry.save(trackedAccounts) }
        catch { accountSettingsError = "Could not save accounts: \(error.localizedDescription)" }
    }
    private func recordIdentity(_ email: String, for id: UUID) {
        let clean = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.utf8.count <= 320,
              clean.rangeOfCharacter(from: .controlCharacters) == nil,
              clean.range(of: #"^[^@\s]+@[^@\s]+\.[^@\s]+$"#, options: .regularExpression) != nil,
              let index = trackedAccounts.firstIndex(where: { $0.id == id }),
              trackedAccounts[index].observedEmail != clean else { return }
        trackedAccounts[index].observedEmail = clean
        if trackedAccounts[index].email == nil { trackedAccounts[index].email = clean }
        persistAccounts()
    }

    /// Identity travels with this reading. A stored email is never proof of the
    /// session currently open in the provider's browser or CLI.
    @discardableResult func acceptReading(_ reading: AccountReading, email: String?) -> Bool {
        let id = reading.account.id
        guard let account = trackedAccounts.first(where: { $0.id == id && $0.service == reading.account.service }),
              let snapshot = reading.snapshot else { return false }
        do {
            if account.isPrimary {
                if let email { recordIdentity(email, for: id) }
            } else {
                recordIdentity(try AccountIdentity.checked(email, for: account), for: id)
            }
            additionalReadings[id] = reading
            history.record(account.service, snapshot: snapshot, accountID: id)
            updateInsightBadge()
            return true
        } catch {
            additionalReadings[id] = AccountReading(account: account, error: error.localizedDescription)
            updateInsightBadge()
            return false
        }
    }

    func addAccount(service: HistoryProvider, email: String, accessToken: String = "") throws -> UUID {
        guard registryWritable else { throw UsageError.unavailable("The existing account file could not be read; it has not been overwritten.") }
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard email.utf8.count <= 320, email.rangeOfCharacter(from: .controlCharacters) == nil,
              email.range(of: #"^[^@\s]+@[^@\s]+\.[^@\s]+$"#, options: .regularExpression) != nil else {
            throw UsageError.unavailable("Enter the email for the account you want to connect.")
        }
        var account = TrackedAccount(service: service, email: email)
        account.profilePath = registry.profilePath(for: account)
        guard let registration else { throw UsageError.unavailable("This preview cannot save accounts.") }
        try registration.register(account, alongside: trackedAccounts, accessToken: accessToken)
        trackedAccounts.append(account)
        additionalReadings[account.id] = AccountReading(account: account, error: "Not connected yet.")
        return account.id
    }
    func refreshAccount(_ id: UUID) {
        guard startServices, let account = trackedAccounts.first(where: { $0.id == id }), (!account.isPrimary || account.service == .grok),
              additionalReadings[id]?.loading != true else { return }
        additionalReadings[id] = AccountReading(account: account, snapshot: additionalReadings[id]?.snapshot, amp: additionalReadings[id]?.amp,
                                              gemini: additionalReadings[id]?.gemini, loading: true)
        if account.service == .grok { grokClient(for: account).refresh(); return }
        if account.service == .claude {
            claudeClient(for: account).refresh()
            return
        }
        Task {
            do {
                switch account.service {
                case .codex:
                    let client = codexClient(for: account)
                    _ = try AccountIdentity.checked(try await client.accountEmail(), for: account)
                    let snapshot = try await client.fetch()
                    acceptReading(AccountReading(account: account, snapshot: snapshot), email: try await client.accountEmail())
                case .amp:
                    let client = extraAmp[id] ?? AmpClient(accountID: id); extraAmp[id] = client
                    let snapshot = try await client.fetch()
                    acceptReading(AccountReading(account: account, snapshot: snapshot.usage, amp: snapshot), email: snapshot.email)
                case .gemini:
                    let client = extraGemini[id] ?? GeminiClient(profilePath: account.profilePath); extraGemini[id] = client
                    _ = try AccountIdentity.checked(client.accountEmail, for: account)
                    let snapshot = try await client.fetch()
                    acceptReading(AccountReading(account: account, snapshot: snapshot.usage, gemini: snapshot), email: client.accountEmail)
                case .claude, .grok: break
                }
            } catch {
                additionalReadings[id] = AccountReading(account: account, error: error.localizedDescription)
            }
            updateInsightBadge()
        }
    }
    private func claudeClient(for account: TrackedAccount) -> ClaudeConnection {
        if let existing = extraClaude[account.id] { return existing }
        let connection = ClaudeConnection(dataStoreIdentifier: account.id)
        connection.onRenewal = { [weak self] date, email in self?.recordSubscriptionRenewal(date, for: account.id, email: email) }
        connection.onSnapshot = { [weak self] snapshot, email in
            self?.acceptReading(AccountReading(account: account, snapshot: snapshot), email: email) ?? false
        }
        connection.onError = { [weak self] error in
            guard let self else { return }
            let previous = self.additionalReadings[account.id]
            self.additionalReadings[account.id] = AccountReading(account: account, snapshot: previous?.snapshot, error: error)
            self.updateInsightBadge()
        }
        extraClaude[account.id] = connection
        return connection
    }
    private func grokClient(for account: TrackedAccount) -> GrokConnection {
        if let existing = grokClients[account.id] { return existing }
        let client = GrokConnection(identifier: account.id, verifyBillingIdentity: !account.isPrimary)
        client.onRenewal = { [weak self] date, email in self?.recordSubscriptionRenewal(date, for: account.id, email: email) }
        client.onSnapshot = { [weak self] snapshot, email in
            self?.acceptReading(AccountReading(account: account, snapshot: snapshot), email: email) ?? false
        }
        client.onError = { [weak self] error in
            guard let self else { return }
            let previous = self.additionalReadings[account.id]
            self.additionalReadings[account.id] = AccountReading(account: account, snapshot: previous?.snapshot, error: error)
            self.updateInsightBadge()
        }
        grokClients[account.id] = client
        return client
    }
    private func codexClient(for account: TrackedAccount) -> CodexClient {
        if let existing = extraCodex[account.id] { return existing }
        let client = CodexClient(accountHome: account.profilePath.map { URL(fileURLWithPath: $0) })
        client.onLoginComplete = { [weak self] in self?.refreshAccount(account.id) }
        extraCodex[account.id] = client
        return client
    }
    func connectAccount(_ id: UUID) {
        guard let account = trackedAccounts.first(where: { $0.id == id }) else { return }
        activateProvider(account.service)
        switch account.service {
        case .grok: grokClient(for: account).show()
        case .claude:
            if account.isPrimary { connectClaude() } else { claudeClient(for: account).show() }
        case .codex:
            Task { [self] in
                do {
                    let client = account.isPrimary ? codexClient : codexClient(for: account)
                    if account.isPrimary { client.onLoginComplete = { [weak self] in self?.refresh() } }
                    NSWorkspace.shared.open(try await client.loginURL())
                } catch { accountSettingsError = error.localizedDescription }
            }
        case .amp:
            if account.isPrimary { NSWorkspace.shared.open(URL(string: "https://ampcode.com/settings")!) }
            else { refreshAccount(id) }
        case .gemini:
            guard let executable = GeminiClient.executablePath else { accountSettingsError = "Install Antigravity CLI first."; return }
            do {
                let container = HistoryFile.defaultURL.deletingLastPathComponent()
                let stagingRoot = container.appendingPathComponent("signin")
                try PrivateFile.prepareDirectory(container)
                try PrivateFile.prepareDirectory(stagingRoot)
                if let stale = try? FileManager.default.contentsOfDirectory(at: stagingRoot, includingPropertiesForKeys: [.creationDateKey], options: [.skipsHiddenFiles]) {
                    let cutoff = Date().addingTimeInterval(-3600)
                    for item in stale {
                        let created = (try? item.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                        if created < cutoff { try? FileManager.default.removeItem(at: item) }
                    }
                }
                let directory = stagingRoot.appendingPathComponent(UUID().uuidString)
                try PrivateFile.prepareDirectory(directory)
                func quote(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }
                var overrides: [String: String] = [:]
                if let profile = account.profilePath {
                    try AccountRegistryFile.prepareProfile(URL(fileURLWithPath: profile))
                    overrides["ANTIGRAVITY_GEMINI_DIR"] = profile
                    overrides["AGY_CLI_FORCE_FILE_TOKEN_STORAGE"] = "1"
                }
                let cleanEnv = ProviderProcess.environment(overrides: overrides)
                    .sorted { $0.key < $1.key }
                    .map { "\($0.key)=\(quote($0.value))" }
                    .joined(separator: " ")
                let script = directory.appendingPathComponent("Sign in to Antigravity.command")
                let text = "#!/bin/zsh -f\numask 077\n/bin/rm -f -- \(quote(script.path))\n/bin/rmdir -- \(quote(directory.path))\nprintf '%s\\n' 'Sign in, then quit the CLI and refresh AI Usage. No prompt is needed.'\nexec /usr/bin/env -i \(cleanEnv) \(quote(executable))\n"
                try PrivateFile.write(Data(text.utf8), to: script, limit: 16384, executable: true)
                NSWorkspace.shared.open(script)
            } catch { accountSettingsError = error.localizedDescription }
        }
    }
}

extension UsageStore {
    func moveProvider(_ service: HistoryProvider, to target: HistoryProvider) {
        guard service != target else { return }
        guard let index = providerOrder.firstIndex(of: target) else { return }
        var order = providerOrder.filter { $0 != service }
        order.insert(service, at: min(index, order.count))
        providerOrder = order
        preferences.set(order.map(\.rawValue), forKey: "providerOrder")
    }
    func moveProvider(_ service: HistoryProvider, by offset: Int) {
        guard let current = providerOrder.firstIndex(of: service) else { return }
        let target = current + offset
        guard providerOrder.indices.contains(target) else { return }
        var order = providerOrder
        order.swapAt(current, target)
        providerOrder = order
        preferences.set(order.map(\.rawValue), forKey: "providerOrder")
    }
}

enum ProviderOrdering {
    static func normalized(_ saved: [String]) -> [HistoryProvider] {
        var result: [HistoryProvider] = []
        for service in saved.compactMap(HistoryProvider.init(rawValue:)) + [.claude, .codex, .gemini, .amp, .grok] {
            if !result.contains(service) { result.append(service) }
        }
        return result
    }
}

extension UsageStore {
    func recordSubscriptionRenewal(_ date: Date, for id: UUID, email: String? = nil) {
        guard let index = trackedAccounts.firstIndex(where: { $0.id == id }) else { return }
        let account = trackedAccounts[index]
        if !account.isPrimary {
            guard let reading = additionalReadings[id], reading.snapshot != nil, !reading.loading else { return }
            do { _ = try AccountIdentity.checked(email, for: account) }
            catch {
                additionalReadings[id]?.error = "Renewal unavailable. " + error.localizedDescription
                updateInsightBadge()
                return
            }
        }
        guard account.reportedSubscriptionRenewalDate != date else { return }
        trackedAccounts[index].reportedSubscriptionRenewalDate = date
        persistAccounts()
    }
    func setSubscriptionRenewalDate(_ date: Date?, for id: UUID) {
        guard let index = trackedAccounts.firstIndex(where: { $0.id == id }) else { return }
        trackedAccounts[index].subscriptionRenewalDate = date.map { Calendar.current.startOfDay(for: $0) }
        persistAccounts()
    }
    func setPlanLabel(_ label: String, for id: UUID) {
        guard let index = trackedAccounts.firstIndex(where: { $0.id == id }) else { return }
        let value = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = value.isEmpty ? nil : String(value.prefix(60))
        guard trackedAccounts[index].planLabel != normalized else { return }
        trackedAccounts[index].planLabel = normalized
        planPersistTask?.cancel()
        planPersistTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            self?.planPersistTask = nil
            self?.persistAccounts()
        }
    }
    func setMonthlyCost(_ value: Double?, for id: UUID) {
        guard let index = trackedAccounts.firstIndex(where: { $0.id == id }) else { return }
        let normalized: Double? = value.flatMap { v in
            (v.isFinite && v > 0 && v <= 100_000) ? (v * 100).rounded() / 100 : nil
        }
        guard trackedAccounts[index].monthlyCostUSD != normalized else { return }
        trackedAccounts[index].monthlyCostUSD = normalized
        planPersistTask?.cancel()
        planPersistTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            self?.planPersistTask = nil
            self?.persistAccounts()
        }
    }
    func checkForUpdates() {
        guard !updateChecking else { return }
        let current = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.6.1"
        #if DEBUG
        let rawOwner = ProcessInfo.processInfo.environment["PULSARBAR_GITHUB_OWNER"]
            ?? (Bundle.main.infoDictionary?["PulsarBarGitHubOwner"] as? String)
            ?? ""
        #else
        let rawOwner = (Bundle.main.infoDictionary?["PulsarBarGitHubOwner"] as? String) ?? ""
        #endif
        let owner = rawOwner.trimmingCharacters(in: .whitespacesAndNewlines)
        let repo = "pulsarbar"
        guard ReleaseUpdateChecker.validSlug(owner) else {
            updateResult = .unconfigured(current: current)
            return
        }
        guard let url = URL(string: "https://api.github.com/repos/\(owner)/\(repo)/releases/latest") else {
            updateResult = .unavailable("Invalid update endpoint.")
            return
        }
        updateChecking = true
        Task {
            defer { updateChecking = false }
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 10
            config.timeoutIntervalForResource = 10
            let delegate = NoRedirectDelegate()
            let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
            defer { session.finishTasksAndInvalidate() }
            var request = URLRequest(url: url)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("PULSARBAR-macOS", forHTTPHeaderField: "User-Agent")
            do {
                let (bytes, response) = try await session.bytes(for: request)
                guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                    updateResult = .unavailable("Could not reach GitHub Releases.")
                    return
                }
                var data = Data()
                data.reserveCapacity(8192)
                for try await byte in bytes {
                    if data.count >= 512 * 1024 {
                        updateResult = .unavailable("Release metadata exceeded 512 KB safety limit.")
                        return
                    }
                    data.append(byte)
                }
                updateResult = ReleaseUpdateChecker.validateRelease(data: data, owner: owner, repo: repo, currentVersion: current)
            } catch {
                updateResult = .unavailable("Could not reach GitHub Releases. Check your connection and try again.")
            }
        }
    }
}

private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}


extension UsageStore {
    func providerIsConnected(_ provider: HistoryProvider) -> Bool {
        accountReadings.filter { $0.account.service == provider }.contains { reading in
            reading.snapshot != nil
                || reading.account.observedEmail != nil
                || history.hasSamples(for: provider, accountID: reading.account.id, isPrimary: reading.account.isPrimary)
        }
    }
    func activateProvider(_ provider: HistoryProvider) {
        activeProviders.insert(provider)
        preferences.set(activeProviders.map(\.rawValue).sorted(), forKey: "activeProviders")
    }
    func overviewProviders() -> [HistoryProvider] {
        providerOrder.filter { provider in
            trackedAccounts.contains(where: { $0.service == provider }) &&
                (activeProviders.contains(provider) || providerIsConnected(provider) || trackedAccounts.contains { $0.service == provider && !$0.isPrimary })
        }
    }
}
