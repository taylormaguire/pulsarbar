import AppKit
import SwiftUI
import UsageCore

private typealias SettingsState<Value> = SwiftUI.State<Value>

struct UsageSettingsView: View {
    @ObservedObject var store: UsageStore
    @AppStorage("appearanceTheme") private var theme: AppearanceTheme = .flat
    @AppStorage("showProviderDetails") private var showProviderDetails = true
    @AppStorage("relativeDates") private var relativeDates = false
    @AppStorage("showUsedUsage") private var showUsed = true
    @AppStorage("aheadPoints") private var ahead = 10
    @AppStorage("behindPoints") private var behind = 15
    @AppStorage("minimumElapsedPercent") private var minimumElapsed = 20
    @AppStorage("insightBadgeEnabled") private var badge = true
    @AppStorage("showInsights") private var showInsights = true
    @AppStorage("insightsPlacement") private var insightsPlacement: InsightsPlacement = .top
    @AppStorage("menuBarDisplayMode") private var menuBarMode: MenuBarDisplayMode = .iconOnly
    @AppStorage("menuBarPinnedProvider") private var menuBarPinned: HistoryProvider = .claude
    @AppStorage("displayCurrency") private var displayCurrency: DisplayCurrency = .usd
    @AppStorage("monthlyBudgetUSD") private var monthlyBudgetUSD: Double = 0
    @AppStorage("globalHotkeyEnabled") private var globalHotkeyEnabled = true
    @AppStorage("alertsEnabled") private var alertsEnabled = false
    @AppStorage("alertsWarnThreshold") private var alertsWarnThreshold = 85
    @AppStorage("alertsNotifyOnReset") private var alertsNotifyOnReset = true
    @AppStorage("alertsNotifyOnExpiring") private var alertsNotifyOnExpiring = true
    @AppStorage("alertsQuietEnabled") private var alertsQuietEnabled = false
    @AppStorage("alertsQuietStart") private var alertsQuietStart = 22
    @AppStorage("alertsQuietEnd") private var alertsQuietEnd = 8
    @AppStorage("syncFolderPath") private var syncFolderPath = ""
    @AppStorage("settingsProvider") private var service: HistoryProvider = .claude
    @SettingsState private var addingAccount = false
    @SettingsState private var email = ""
    @SettingsState private var accessToken = ""
    @SettingsState private var openRouterKeyInput = ""
    @SettingsState private var openRouterKeyError: String?
    @SettingsState private var error: String?
    @SettingsState private var launchAtLogin = LaunchAtLogin.isEnabled
    @SettingsState private var launchAtLoginMessage: String?

    var embedded = false
    @AppStorage("settingsTab") private var selectedTab: SettingsTab = .appearance

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 4) {
                ForEach(SettingsTab.allCases) { tab in
                    PanelTabButton(title: tab.title, selected: selectedTab == tab) { selectedTab = tab }
                }
            }
            .padding(3).background(OverviewColors.track, in: RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal, 12)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Settings section")
            if selectedTab == .providers {
                HStack(alignment: .top, spacing: 0) {
                    providerSidebar.frame(width: 170).padding(.trailing, 12).padding(.top, 16)
                    Divider().opacity(0.35)
                    Form { providersSection }
                        .formStyle(.grouped).scrollContentBackground(.hidden)
                        .frame(minWidth: 0, idealWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
                }.padding(.horizontal, 12)
            } else {
                Form {
                    if selectedTab == .appearance { appearanceSection }
                    else { insightsSection }
                }
                .formStyle(.grouped).scrollContentBackground(.hidden).padding(.horizontal, 12)
            }
        }
        .frame(minWidth: embedded ? 0 : 580, minHeight: embedded ? 0 : 560)
        .onAppear {
            if UserDefaults.standard.string(forKey: "settingsTab") == "accounts" { selectedTab = .providers }
            launchAtLogin = LaunchAtLogin.isEnabled
            launchAtLoginMessage = LaunchAtLogin.requiresApproval ? "Approve PULSARBAR in System Settings → General → Login Items." : nil
            if UserDefaults.standard.bool(forKey: "settingsAddAccount") {
                selectedTab = .providers; addingAccount = true
                UserDefaults.standard.removeObject(forKey: "settingsAddAccount")
            }
        }
        .onChange(of: service) { _, _ in email = ""; accessToken = ""; error = nil }
        .onChange(of: selectedTab) { _, _ in accessToken = ""; openRouterKeyInput = "" }
        .onDisappear { accessToken = ""; openRouterKeyInput = "" }
        .onChange(of: badge) { _, _ in store.updateInsightBadge() }
        .onChange(of: showUsed) { _, _ in store.updateInsightBadge() }
        .onChange(of: menuBarMode) { _, _ in store.updateInsightBadge() }
        .onChange(of: menuBarPinned) { _, _ in store.updateInsightBadge() }
        .onChange(of: globalHotkeyEnabled) { _, enabled in GlobalHotkeyManager.shared.setEnabled(enabled) }
        .onChange(of: ahead) { _, _ in store.updateInsightBadge() }
        .onChange(of: behind) { _, _ in store.updateInsightBadge() }
        .onChange(of: minimumElapsed) { _, _ in store.updateInsightBadge() }
    }
    @ViewBuilder private var appearanceSection: some View {
        Section("General") {
            Toggle("Show percentage used (off shows remaining)", isOn: $showUsed)
            Toggle("Show provider details", isOn: $showProviderDetails)
            Text("Shows reset dates, spend, credits and workspace details beneath each provider name.").font(.caption).foregroundStyle(.secondary)
            Toggle("Use relative dates (for example, 5 days left)", isOn: $relativeDates)
            Picker("Menu bar readout", selection: $menuBarMode) {
                ForEach(MenuBarDisplayMode.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            if menuBarMode == .pinnedProvider || menuBarMode == .dualBars {
                Picker(menuBarMode == .dualBars ? "Dual bars provider" : "Pinned menu bar provider", selection: $menuBarPinned) {
                    ForEach(store.providerOrder) { provider in
                        Text(provider.name).tag(provider)
                    }
                }
            }
            Picker("Display currency", selection: $displayCurrency) {
                ForEach(DisplayCurrency.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            HStack {
                Text("Monthly AI budget (USD, optional)")
                Spacer()
                TextField("", text: Binding(
                    get: {
                        guard monthlyBudgetUSD > 0 else { return "" }
                        return monthlyBudgetUSD.truncatingRemainder(dividingBy: 1) == 0
                            ? String(Int(monthlyBudgetUSD)) : String(format: "%.2f", monthlyBudgetUSD)
                    },
                    set: { raw in
                        let cleaned = raw.replacingOccurrences(of: "$", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
                        if let v = Double(cleaned), v.isFinite, v > 0, v <= 100_000 {
                            monthlyBudgetUSD = (v * 100).rounded() / 100
                        } else if cleaned.isEmpty {
                            monthlyBudgetUSD = 0
                        }
                    }
                ), prompt: Text("e.g. 200"))
                .labelsHidden().textFieldStyle(.roundedBorder).frame(width: 110)
                .accessibilityLabel("Monthly AI budget cap in USD")
            }
            Toggle("Global shortcuts (⌥⌘P dashboard, ⌥⌘W desktop widget)", isOn: $globalHotkeyEnabled)
            Toggle("Launch PULSARBAR at login", isOn: Binding(
                get: { launchAtLogin },
                set: { desired in
                    do {
                        try LaunchAtLogin.setEnabled(desired)
                        launchAtLogin = LaunchAtLogin.isEnabled
                        launchAtLoginMessage = LaunchAtLogin.requiresApproval
                            ? "Approve PULSARBAR in System Settings → General → Login Items."
                            : nil
                    } catch {
                        launchAtLogin = LaunchAtLogin.isEnabled
                        launchAtLoginMessage = "Could not update login item: \(error.localizedDescription)"
                    }
                }
            ))
            Text("Keeps 15-minute local history snapshots running automatically after you sign in.").font(.caption).foregroundStyle(.secondary)
            if let launchAtLoginMessage {
                Text(launchAtLoginMessage).font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Multi-machine folder sync (zero-cloud)")
                    Text(syncFolderPath.isEmpty
                         ? "Optional — pick an iCloud Drive, Syncthing, or Dropbox folder to auto-merge history."
                         : (store.syncFolderStatus ?? URL(fileURLWithPath: syncFolderPath).lastPathComponent))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                if !syncFolderPath.isEmpty {
                    Button("Sync now") { store.syncFolderIfDue(force: true) }
                    Button("Clear") { store.setSyncFolder(nil) }
                }
                Button("Choose folder…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    panel.allowsMultipleSelection = false
                    panel.prompt = "Select Sync Folder"
                    if panel.runModal() == .OK, let url = panel.url {
                        store.setSyncFolder(url)
                    }
                }
            }
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Updates (manual check only)")
                    Text(updateStatusText).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if case let .updateAvailable(version, url) = store.updateResult {
                    Button("Open v\(version) ↗") { NSWorkspace.shared.open(url) }
                }
                Button(store.updateChecking ? "Checking…" : "Check for updates") { store.checkForUpdates() }
                    .disabled(store.updateChecking)
            }
        }
        Section("Theme") {
            ThemeChooser(selection: $theme)
        }

    }

    @ViewBuilder private var insightsSection: some View {
        Section("Insights") {
            Toggle("Show Insights on the usage page", isOn: $showInsights)
            Picker("Insights position", selection: $insightsPlacement) {
                ForEach(InsightsPlacement.allCases) { Text($0.title).tag($0) }
            }.disabled(!showInsights)
            Text("Hiding the panel keeps pace indicators and the menu bar badge available.").font(.caption).foregroundStyle(.secondary)
            Stepper("Moving too fast: \(ahead) points ahead", value: $ahead, in: 1...100)
            Stepper("Going unused: \(behind) points behind", value: $behind, in: 1...100)
            Stepper("Wait until \(minimumElapsed)% of the window has elapsed", value: $minimumElapsed, in: 1...100)
            Toggle("Show an insight badge in the menu bar", isOn: $badge)
            Text("Unused manual resets are highlighted during their final seven days.").font(.caption).foregroundStyle(.secondary)
        }
        Section("Notifications") {
            Toggle("Enable local OS notifications", isOn: Binding(
                get: { alertsEnabled },
                set: { desired in
                    alertsEnabled = desired
                    store.setNotificationsEnabled(desired)
                }
            ))
            Stepper("Warn when any limit reaches \(alertsWarnThreshold)%", value: $alertsWarnThreshold, in: 50...95, step: 5)
                .disabled(!alertsEnabled)
            Toggle("Notify when a depleted limit resets", isOn: $alertsNotifyOnReset)
                .disabled(!alertsEnabled)
            Toggle("Notify before manual resets or credits expire (48h)", isOn: $alertsNotifyOnExpiring)
                .disabled(!alertsEnabled)
            Toggle("Quiet hours (silence overnight alerts)", isOn: $alertsQuietEnabled)
                .disabled(!alertsEnabled)
            if alertsQuietEnabled {
                HStack(spacing: 12) {
                    Picker("From", selection: $alertsQuietStart) {
                        ForEach(0..<24, id: \.self) { h in Text(String(format: "%02d:00", h)).tag(h) }
                    }
                    Picker("Until", selection: $alertsQuietEnd) {
                        ForEach(0..<24, id: \.self) { h in Text(String(format: "%02d:00", h)).tag(h) }
                    }
                }
                .disabled(!alertsEnabled)
            }
            if !store.snoozedUntil.isEmpty {
                HStack {
                    Text("\(store.snoozedUntil.count) snoozed provider alert\(store.snoozedUntil.count == 1 ? "" : "s")")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Clear snoozes") {
                        for key in Array(store.snoozedUntil.keys) { store.clearSnooze(for: key) }
                    }
                    .font(.caption)
                }
            }
            if store.alertPermissionDenied && alertsEnabled {
                Text("Allow notifications for PULSARBAR in System Settings → Notifications.").font(.caption).foregroundStyle(.orange)
            } else {
                Text("Alerts run locally and deduplicate once per quota reset cycle.").font(.caption).foregroundStyle(.secondary)
            }
        }

    }

    private var updateStatusText: String {
        switch store.updateResult {
        case .none:
            return "PULSARBAR never checks for updates in the background."
        case let .upToDate(current):
            return "Up to date (v\(current))."
        case let .updateAvailable(version, _):
            return "Verified release v\(version) is available (SHA256SUMS checked)."
        case let .unconfigured(current):
            return "Running v\(current). Public release repository not configured yet."
        case let .unavailable(reason):
            return reason
        }
    }

    private var providerSidebar: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(store.providerOrder) { provider in
                Button { service = provider } label: {
                    HStack(spacing: 8) {
                        VendorIcon(service: provider, size: 24)
                        Text(provider.name).font(.system(size: 12, weight: .medium))
                            .lineLimit(2).multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 10)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .foregroundStyle(service == provider ? OverviewColors.text : OverviewColors.secondaryText(for: theme))
                    .background {
                        if service == provider {
                            RoundedRectangle(cornerRadius: 8).fill(OverviewColors.card)
                            if theme.usesProviderColors { RoundedRectangle(cornerRadius: 8).fill(provider.color.opacity(0.18)) }
                        }
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(provider.name)
                .accessibilityAddTraits(service == provider ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .contain).accessibilityLabel("Choose provider")
    }

    @ViewBuilder private var providersSection: some View {
        Section {
            HStack(spacing: 10) {
                VendorIcon(service: service)
                VStack(alignment: .leading, spacing: 2) {
                    Text(service.name).font(.headline)
                    Text(store.providerIsConnected(service) ? "Connected" : "Not connected").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button { store.moveProvider(service, by: -1) } label: { Image(systemName: "chevron.up").frame(width: 28, height: 28) }
                    .accessibilityLabel("Move \(service.name) up").disabled(store.providerOrder.first == service)
                Button { store.moveProvider(service, by: 1) } label: { Image(systemName: "chevron.down").frame(width: 28, height: 28) }
                    .accessibilityLabel("Move \(service.name) down").disabled(store.providerOrder.last == service)
            }

        }
        Section("Accounts") {
            ForEach(store.trackedAccounts.filter { $0.service == service }) { account in
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(account.identity).lineLimit(1).truncationMode(.middle).help(account.identity)
                            Text(account.isPrimary ? "Primary account" : "Additional account").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Button("Connect") { store.connectAccount(account.id) }
                    }
                    if let detected = store.accountReadings.first(where: { $0.account.id == account.id })?.snapshot?.plan,
                       !detected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        DetectedPlanSummary(provider: service, plan: detected)
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Custom plan name (optional)").font(.caption).foregroundStyle(.secondary)
                        TextField("", text: Binding(
                            get: { store.trackedAccounts.first(where: { $0.id == account.id })?.planLabel ?? "" },
                            set: { store.setPlanLabel($0, for: account.id) }
                        ), prompt: Text("Leave blank to use the detected plan"))
                            .labelsHidden().textFieldStyle(.roundedBorder).frame(maxWidth: .infinity).accessibilityLabel("\(account.identity) custom plan name")
                        if account.planLabel != nil {
                            Button("Use detected plan instead") { store.setPlanLabel("", for: account.id) }.font(.caption)
                        }
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Monthly plan cost (USD, optional)").font(.caption).foregroundStyle(.secondary)
                        TextField("", text: Binding(
                            get: {
                                guard let cost = store.trackedAccounts.first(where: { $0.id == account.id })?.monthlyCostUSD else { return "" }
                                return cost.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(cost)) : String(format: "%.2f", cost)
                            },
                            set: { raw in
                                let cleaned = raw.replacingOccurrences(of: "$", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
                                store.setMonthlyCost(cleaned.isEmpty ? nil : Double(cleaned), for: account.id)
                            }
                        ), prompt: Text("e.g. 20 or 100 — used for History monthly cost rollup"))
                            .labelsHidden().textFieldStyle(.roundedBorder).frame(maxWidth: .infinity)
                            .accessibilityLabel("\(account.identity) monthly plan cost in USD")
                    }
                    if let detected = account.reportedSubscriptionRenewalDate, detected >= Calendar.current.startOfDay(for: store.now) {
                        Text("From service: \(detected.formatted(date: .abbreviated, time: .omitted))").font(.caption).foregroundStyle(.secondary)
                    }
                    Toggle("Manual monthly renewal fallback", isOn: Binding(
                        get: { store.trackedAccounts.first(where: { $0.id == account.id })?.subscriptionRenewalDate != nil },
                        set: { store.setSubscriptionRenewalDate($0 ? Date() : nil, for: account.id) }
                    ))
                    if account.subscriptionRenewalDate != nil {
                        Picker("Monthly billing day", selection: Binding(
                            get: { Calendar.current.component(.day, from: store.trackedAccounts.first(where: { $0.id == account.id })?.subscriptionRenewalDate ?? Date()) },
                            set: { day in
                                store.setSubscriptionRenewalDate(Calendar.current.date(from: DateComponents(year: 2000, month: 1, day: day)), for: account.id)
                            }
                        )) {
                            ForEach(1...31, id: \.self) { day in Text("Day \(day)").tag(day) }
                        }
                    }
                    Text("Service-reported dates take priority. The manual date repeats on the same day each month; shorter months use their last day.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        Section("Add another \(service.name) account") {
            if addingAccount {
                addAccountFields
            } else {
                Text("Keep work and personal accounts connected at the same time.").font(.callout).foregroundStyle(.secondary)
                Button { addingAccount = true } label: {
                    Label("Add \(service.name) account", systemImage: "plus.circle.fill")
                }.buttonStyle(.borderedProminent).controlSize(.large)
            }
        }
        openRouterSection
        if let error = store.accountSettingsError {
            Section { Text(error).font(.caption).foregroundStyle(.red) }
        }
    }

    @ViewBuilder private var addAccountFields: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Account email").font(.callout.weight(.medium))
                TextField("", text: $email, prompt: Text("you@example.com"))
                    .labelsHidden().textFieldStyle(.roundedBorder).frame(maxWidth: .infinity).accessibilityLabel("New account email")
            }
            if service == .amp {
                VStack(alignment: .leading, spacing: 6) {
                    Text("AMP access token").font(.callout.weight(.medium))
                    SecureField("", text: $accessToken, prompt: Text("Paste your AMP access token"))
                        .labelsHidden().textFieldStyle(.roundedBorder).frame(maxWidth: .infinity).accessibilityLabel("AMP access token")
                }
                Link("Create an access token in AMP settings", destination: URL(string: "https://ampcode.com/settings")!)
                Text("Your token is stored in macOS Keychain.").font(.caption).foregroundStyle(.secondary)
            } else {
                Text(service == .gemini ? "Antigravity opens in Terminal. Sign in using this email, then return here." : service == .codex ? "Your browser will open to sign in to this ChatGPT account." : "Sign in with this email in the window that opens. Your other accounts stay connected.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                Button(service == .amp ? "Connect AMP account" : "Continue to sign in") {
                    do {
                        let id = try store.addAccount(service: service, email: email, accessToken: accessToken)
                        email = ""; accessToken = ""; error = nil; addingAccount = false
                        store.connectAccount(id)
                    } catch { self.error = error.localizedDescription }
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (service == .amp && accessToken.isEmpty))
                Button("Cancel") { addingAccount = false; email = ""; accessToken = ""; error = nil }.buttonStyle(.borderless)
            }
            if email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("Enter an email address to continue.").font(.caption).foregroundStyle(.secondary)
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
    }

    @ViewBuilder private var openRouterSection: some View {
        Section("API Credit Watch (OpenRouter)") {
            if store.openRouterConfigured {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(store.openRouter?.label ?? "OpenRouter Key (Keychain)")
                            .font(.callout.weight(.medium))
                        if let snap = store.openRouter {
                            let rem = snap.remainingUSD.map { $0.formatted(.currency(code: "USD").locale(Locale(identifier: "en_US"))) } ?? "No cap"
                            let week = snap.usageWeeklyUSD.map { " · \($0.formatted(.currency(code: "USD").locale(Locale(identifier: "en_US")))) this wk" } ?? ""
                            Text("Remaining: \(rem)\(week)").font(.caption).foregroundStyle(.secondary)
                        } else if let err = store.openRouterError {
                            Text(err).font(.caption).foregroundStyle(.orange)
                        } else {
                            Text("Connected · stored in macOS Keychain").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button("Refresh") { store.refreshOpenRouter() }.disabled(store.openRouterLoading)
                    Button("Remove", role: .destructive) { store.removeOpenRouterKey() }
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Optionally track OpenRouter pay-as-you-go credit limits alongside your subscriptions. Stored only in macOS Keychain.")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        SecureField("sk-or-v1-…", text: $openRouterKeyInput)
                            .textFieldStyle(.roundedBorder)
                        Button("Save key") {
                            do {
                                try store.saveOpenRouterKey(openRouterKeyInput)
                                openRouterKeyInput = ""
                                openRouterKeyError = nil
                            } catch {
                                openRouterKeyError = error.localizedDescription
                            }
                        }
                        .disabled(openRouterKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    if let openRouterKeyError {
                        Text(openRouterKeyError).font(.caption).foregroundStyle(.red)
                    }
                }
            }
        }
    }

}


enum SettingsTab: String, CaseIterable, Identifiable {
    case appearance, insights, providers
    init?(rawValue: String) {
        switch rawValue {
        case "appearance": self = .appearance
        case "insights": self = .insights
        case "providers", "accounts": self = .providers
        default: return nil
        }
    }
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

struct DetectedPlanSummary: View {
    let provider: HistoryProvider
    let plan: String
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Plan from \(provider.name)").font(.caption).foregroundStyle(.secondary)
                Text(plan.prefix(1).uppercased() + plan.dropFirst()).font(.system(size: 18, weight: .semibold)).foregroundStyle(.primary)
            }
            Spacer(minLength: 0)
            Label("Automatic", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.secondary)
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(provider.color.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(provider.color.opacity(0.22), lineWidth: 1) }
        .accessibilityElement(children: .combine)
    }
}
