import AppKit
import SwiftUI
import UsageCore

enum OverviewColors {
    static let bg = ProviderPalette.load("OverviewBg")
    static let card = ProviderPalette.load("OverviewCard")
    static let card2 = ProviderPalette.load("OverviewCard2")
    static let text = ProviderPalette.load("OverviewText")
    static let muted = ProviderPalette.load("OverviewMuted")
    static func secondaryText(for theme: AppearanceTheme) -> Color { theme.usesGlass ? text.opacity(0.94) : muted }
    static let track = ProviderPalette.load("OverviewTrack")
    static let tick = ProviderPalette.load("OverviewTick")
    static let warn = ProviderPalette.load("OverviewWarn")
    static let info = ProviderPalette.load("OverviewInfo")
}

private typealias OverviewState<Value> = SwiftUI.State<Value>

enum OverviewLayout: String, CaseIterable { case onePage, tabs }
enum PanelPage: String { case usage, history, settings }

struct OverviewBox: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @AppStorage("appearanceTheme") private var theme: AppearanceTheme = .flat
    var quiet = false
    var root = false
    var provider: HistoryProvider? = nil
    func body(content: Content) -> some View {
        if theme.usesOmarchy {
            content.background {
                ZStack {
                    root ? OmarchyPalette.background : OmarchyPalette.surface
                    if quiet, theme.usesProviderColors, let provider { provider.color.opacity(0.22) }
                }.clipShape(RoundedRectangle(cornerRadius: root ? 16 : 8))
            }
                .overlay { RoundedRectangle(cornerRadius: root ? 16 : 8).strokeBorder(OmarchyPalette.accent.opacity(0.28), lineWidth: 1) }
        } else if theme.usesPulsar {
            content.background {
                ZStack {
                    if root { PulsarPalette.canvas; PulsarSky() }
                    else {
                        LinearGradient(colors: quiet ? [PulsarPalette.elevated.opacity(0.88), PulsarPalette.deck.opacity(0.92)] : [PulsarPalette.deck.opacity(0.88), PulsarPalette.elevated.opacity(0.88)], startPoint: .topLeading, endPoint: .bottomTrailing)
                        if quiet, theme.usesProviderColors, let provider {
                            LinearGradient(colors: [provider.color.opacity(0.32), provider.color.opacity(0.21), provider.color.opacity(0.10)], startPoint: .topLeading, endPoint: .bottomTrailing)
                        }
                    }
                }.clipShape(RoundedRectangle(cornerRadius: root ? 16 : 12))
            }.overlay {
                RoundedRectangle(cornerRadius: root ? 16 : 12)
                    .strokeBorder((root ? PulsarPalette.accent : .white).opacity(root ? 0.22 : 0.09), lineWidth: 1)
            }
        } else if theme.usesGlass {
            #if compiler(>=6.2)
            if #available(macOS 26, *) {
                if root {
                    content.glassEffect(.regular, in: .rect(cornerRadius: 16))
                } else if theme.usesProviderColors, quiet, let provider {
                    content.glassEffect(.regular.tint(provider.color.opacity(0.3)), in: .rect(cornerRadius: 12))
                        .clipShape(.rect(cornerRadius: 12))
                } else {
                    content.glassEffect(.regular, in: .rect(cornerRadius: 12))
                        .clipShape(.rect(cornerRadius: 12))
                }
            } else {
                content.background(root ? .regularMaterial : .thinMaterial, in: RoundedRectangle(cornerRadius: root ? 16 : 12))
                    .background {
                        if theme.usesProviderColors, quiet, let provider {
                            RoundedRectangle(cornerRadius: 12).fill(provider.color.opacity(0.2))
                        }
                    }
            }
            #else
            content.background(root ? .regularMaterial : .thinMaterial, in: RoundedRectangle(cornerRadius: root ? 16 : 12))
                .background {
                    if theme.usesProviderColors, quiet, let provider {
                        RoundedRectangle(cornerRadius: 12).fill(provider.color.opacity(0.2))
                    }
                }
            #endif
        } else {
            content.background {
                ZStack {
                    (root ? OverviewColors.bg : quiet ? OverviewColors.card2 : OverviewColors.card)
                    if theme.usesProviderColors, let provider, quiet {
                        provider.color.opacity(scheme == .dark ? 0.22 : 0.16)
                    }
                }.clipShape(RoundedRectangle(cornerRadius: root ? 16 : 12))
            }
                .overlay {
                    if !root { RoundedRectangle(cornerRadius: 12).strokeBorder(OverviewColors.text.opacity(0.08), lineWidth: 1) }
                }
                .shadow(color: scheme == .light && !quiet && !root ? .black.opacity(0.05) : .clear, radius: 1, x: 0, y: 1)
        }
    }
}

struct VendorIcon: View {
    @AppStorage("appearanceTheme") private var theme: AppearanceTheme = .flat
    let service: HistoryProvider
    var size: CGFloat = 28
    private var file: String { service == .claude ? "claude-icon.ico" : service == .codex ? "codex-icon.png" : service == .gemini ? "gemini-icon.png" : service == .grok ? "grok-icon.svg" : "amp-icon.png" }
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 8 / 28).fill(service.color.opacity(service == .amp ? 0.2 : 0.18))
            if let image = ProviderAssetBundle.image(named: file) {
                Image(nsImage: image).renderingMode(service == .codex || service == .grok ? .template : .original).resizable().scaledToFit().foregroundStyle(OverviewColors.text).scaleEffect(service == .codex ? 2 : 1).padding(size * 5 / 28)
            } else { Image(systemName: "square.dashed").foregroundStyle(OverviewColors.secondaryText(for: theme)) }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

enum ProviderAssetBundle {
    static let bundle = Bundle.main.resourceURL.flatMap { Bundle(url: $0.appendingPathComponent("AIBar_AIBar.bundle")) } ?? Bundle.module
    @MainActor private static var imageCache: [String: NSImage] = [:]
    @MainActor static func image(named resource: String, withExtension ext: String? = nil) -> NSImage? {
        let key = ext.map { "\(resource).\($0)" } ?? resource
        if let cached = imageCache[key] { return cached }
        guard let url = bundle.url(forResource: resource, withExtension: ext),
              let image = NSImage(contentsOf: url) else { return nil }
        imageCache[key] = image
        return image
    }
}

struct OverviewButtonStyle: ButtonStyle {
    @AppStorage("appearanceTheme") private var theme: AppearanceTheme = .flat
    var filled = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12, weight: .medium))
            .foregroundStyle(filled ? OverviewColors.text : OverviewColors.secondaryText(for: theme))
            .padding(.horizontal, filled ? 12 : 0).frame(minWidth: 32, minHeight: 32)
            .background(filled ? OverviewColors.card : .clear, in: RoundedRectangle(cornerRadius: 8))
            .overlay { if filled { RoundedRectangle(cornerRadius: 8).strokeBorder(OverviewColors.text.opacity(0.08), lineWidth: 1) } }
            .contentShape(RoundedRectangle(cornerRadius: 8)).opacity(configuration.isPressed ? 0.6 : 1)
    }
}

struct OverviewPanel: View {
    @ObservedObject var store: UsageStore
    @Environment(\.colorScheme) private var scheme
    @AppStorage("appearanceTheme") private var theme: AppearanceTheme = .flat
    @AppStorage("overviewLayout") private var layout: OverviewLayout = .onePage
    @AppStorage("overviewService") private var selectedService: String = HistoryProvider.claude.rawValue
    @AppStorage("showProviderDetails") private var showProviderDetails = true
    @AppStorage("relativeDates") private var relativeDates = false
    @AppStorage("showUsedUsage") private var showUsed = true
    @AppStorage("aheadPoints") private var ahead = 10
    @AppStorage("behindPoints") private var behind = 15
    @AppStorage("minimumElapsedPercent") private var elapsed = 20
    @AppStorage("showInsights") private var showInsights = true
    @AppStorage("insightBadgeEnabled") private var insightBadge = true
    @AppStorage("insightsPlacement") private var insightsPlacement: InsightsPlacement = .top
    @OverviewState private var page: PanelPage = .usage
    @OverviewState private var heights: [PanelSection: CGFloat] = [:]
    var refreshOnAppear = true
    var layoutOverride: OverviewLayout? = nil
    var serviceOverride: HistoryProvider? = nil
    var maximumHeight: CGFloat? = nil
    var pageOverride: PanelPage? = nil
    private var mode: OverviewLayout { layoutOverride ?? layout }
    private var selected: HistoryProvider {
        let requested = serviceOverride ?? HistoryProvider(rawValue: selectedService) ?? .claude
        return services.contains(requested) ? requested : services.first ?? .claude
    }
    private var displayed: [AccountReading] { store.accountReadings.filter { services.contains($0.account.service) && (mode == .onePage || $0.account.service == selected) } }
    private var services: [HistoryProvider] { store.overviewProviders() }
    private var cap: CGFloat { maximumHeight ?? min(1040, max(400, (NSScreen.main?.visibleFrame.height ?? 900) - 16)) }

    var body: some View {
        Group {
            if (pageOverride ?? page) == .usage { usageBody }
            else { embeddedPage(pageOverride ?? page) }
        }
        .environment(\.colorScheme, theme.preferredColorScheme ?? scheme)
        .preferredColorScheme(theme.preferredColorScheme)
        .background {
            ThemeWindowAppearance(forceDark: theme.preferredColorScheme == .dark)
                .frame(width: 0, height: 0).accessibilityHidden(true)
        }
        .tint(theme.usesPulsar ? PulsarPalette.accent : .accentColor)
    }
    private func embeddedPage(_ destination: PanelPage) -> some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Button { page = .usage } label: { Label("Usage", systemImage: "chevron.left") }
                    .buttonStyle(OverviewButtonStyle(filled: true)).accessibilityLabel("Back to usage")
                Text(destination == .history ? "History" : "Settings").font(.system(size: 15, weight: .semibold))
                Spacer()
                if destination == .history {
                    Button { HistoryWindowController.shared.show(store: store) } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 13))
                    }
                    .buttonStyle(OverviewButtonStyle())
                    .accessibilityLabel("Open history in separate window")
                    .help("Open history in a resizable window")
                }
                Button { page = destination == .history ? .settings : .history } label: {
                    Image(systemName: destination == .history ? "gearshape" : "clock").font(.system(size: 16))
                }
                .buttonStyle(OverviewButtonStyle())
                .accessibilityLabel(destination == .history ? "Settings" : "History")
            }
            .padding(.horizontal, 4)
            Group {
                if destination == .history { UsageHistoryView(store: store, history: store.history, embedded: true) }
                else { UsageSettingsView(store: store, embedded: true) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(12)
        .frame(width: 760, height: min(cap, 720))
        .foregroundStyle(OverviewColors.text).monospacedDigit()
        .modifier(OverviewBox(root: true))
    }
    private func openSettings(_ tab: SettingsTab, provider: HistoryProvider? = nil, addAccount: Bool = false) {
        UserDefaults.standard.set(addAccount, forKey: "settingsAddAccount")
        if let provider { UserDefaults.standard.set(provider.rawValue, forKey: "settingsProvider") }
        UserDefaults.standard.set(tab.rawValue, forKey: "settingsTab")
        page = .settings
    }
    private var insightsVisibilityToggle: some View {
        Toggle("Show Insights", isOn: $showInsights)
    }
    private func insightsBar(_ insights: [AccountInsight]) -> some View {
        OverviewInsightsBar(insights: insights)
            .contentShape(Rectangle())
            .contextMenu {
                insightsVisibilityToggle
                Picker("Position", selection: $insightsPlacement) {
                    ForEach(InsightsPlacement.allCases) { Text($0.title).tag($0) }
                }.pickerStyle(.inline)
                Divider()
                Toggle("Show menu bar badge", isOn: $insightBadge)
                Button("Insights settings…") { openSettings(.insights) }
            }
    }
    private var chromeHeight: CGFloat {
        var height = (heights[.header] ?? 48) + (heights[.footer] ?? 36)
        if showInsights { height += heights[.insights] ?? 120 }
        if mode == .tabs { height += (heights[.tabs] ?? 32) + 32 }
        else { height += 24 }
        if !showInsights { height -= 8 }
        return height + 26
    }
    private var usageBody: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let insights = store.accountInsights(at: context.date)
            let chrome = chromeHeight
            let rowsHeight = min(heights[.rows] ?? max(120, CGFloat(displayed.count) * 190), max(80, cap - chrome))
            let needsScrolling = (heights[.rows] ?? rowsHeight) > rowsHeight + 1
            VStack(alignment: .leading, spacing: 8) {
                header.measure(.header)
                if showInsights && insightsPlacement == .top { insightsBar(insights).measure(.insights) }
                if mode == .tabs { tabs(insights: insights).measure(.tabs) }
                providerList(insights: insights, at: context.date, height: rowsHeight, scrolling: needsScrolling)
                if showInsights && insightsPlacement == .bottom { insightsBar(insights).measure(.insights) }
                footer(insights: insights).measure(.footer)
            }
            .padding(.top, 14).padding([.horizontal, .bottom], 12)
            .frame(width: 760).frame(maxHeight: cap, alignment: .top)
            .foregroundStyle(OverviewColors.text).monospacedDigit()
            .modifier(OverviewBox(root: true))
            .contentShape(Rectangle())
            .contextMenu { insightsVisibilityToggle }
            .onPreferenceChange(PanelHeightKey.self) { heights = $0 }
        }
        .fixedSize(horizontal: false, vertical: true)
        .task { if refreshOnAppear { store.refreshIfNeeded() } }
        .onChange(of: ahead) { _, _ in store.updateInsightBadge() }
        .onChange(of: behind) { _, _ in store.updateInsightBadge() }
        .onChange(of: elapsed) { _, _ in store.updateInsightBadge() }
        .onChange(of: insightBadge) { _, _ in store.updateInsightBadge() }
    }
    private func providerList(insights: [AccountInsight], at date: Date, height: CGFloat, scrolling: Bool) -> some View {
                ScrollView(.vertical) {
                    VStack(spacing: 12) {
                        if displayed.isEmpty {
                            VStack(spacing: 8) {
                                Text("No connected providers").font(.callout.weight(.semibold))
                                Text("Connect an account in Settings to show its usage.").font(.caption).foregroundStyle(OverviewColors.secondaryText(for: theme))
                                Button("Connect accounts") { openSettings(.providers) }
                                    .buttonStyle(OverviewButtonStyle(filled: true))
                            }.frame(maxWidth: .infinity).padding(.vertical, 20)
                        }
                        ForEach(displayed, id: \.account.id) { reading in
                            OverviewAccountRow(reading: reading, insights: insights.filter { $0.accountID == reading.account.id }, now: date,
                                               showUsed: showUsed, connect: { store.connectAccount(reading.account.id) })
                                .draggable(reading.account.service.rawValue)
                                .dropDestination(for: String.self) { items, _ in
                                    guard let raw = items.first, let source = HistoryProvider(rawValue: raw), source != reading.account.service else { return false }
                                    store.moveProvider(source, to: reading.account.service)
                                    return true
                                }
                                .contentShape(Rectangle())
                                .contextMenu {
                                    Button("Connect account") { store.connectAccount(reading.account.id) }
                                    insightsVisibilityToggle
                                    Toggle("Show details for all providers", isOn: $showProviderDetails)
                                    Toggle("Use relative dates", isOn: $relativeDates)
                                    Button("Provider settings…") { openSettings(.providers, provider: reading.account.service) }
                                    Divider()
                                    Button("Move provider up") { store.moveProvider(reading.account.service, by: -1) }
                                        .disabled(store.providerOrder.first == reading.account.service)
                                    Button("Move provider down") { store.moveProvider(reading.account.service, by: 1) }
                                        .disabled(store.providerOrder.last == reading.account.service)
                                    Divider()
                                    if store.snoozedUntil[reading.account.id.uuidString].map({ $0 > date }) == true {
                                        Button("Resume alerts for \(reading.account.service.name)") {
                                            store.clearSnooze(for: reading.account.id.uuidString)
                                        }
                                    } else {
                                        Button("Snooze alerts until reset") {
                                            let nextReset = reading.snapshot?.windows
                                                .compactMap { $0.resetDate(readAt: reading.snapshot?.fetchedAt ?? date) }
                                                .filter { $0 > date }
                                                .min() ?? date.addingTimeInterval(6 * 3600)
                                            store.snoozeAlerts(for: reading.account.id, until: nextReset)
                                        }
                                    }
                                }
                        }
                        if let agents = store.localAgentTelemetry, agents.hasActivity {
                            localAgentTelemetryStrip(agents)
                        } else if let cc = store.claudeCodeSummary, cc.hasActivity {
                            claudeCodeTelemetryStrip(cc)
                        }
                        if store.openRouterConfigured, (store.openRouter != nil || store.openRouterError != nil) {
                            openRouterWatchRow
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .contentShape(Rectangle())
                    .contextMenu { insightsVisibilityToggle }
                    .measure(.rows)
                }
                .frame(height: height)
                .scrollDisabled(!scrolling)
                .mask { ScrollViewportMask(softened: scrolling) }
    }
    private var header: some View {
        HStack {
            PulsarBrand(size: 40)
            Spacer()
            HStack(spacing: 2) {
                ForEach([OverviewLayout.onePage, .tabs], id: \.rawValue) { option in
                    Button { layout = option } label: {
                        Text(option == .onePage ? "One page" : "Tabs").font(.system(size: 12, weight: .medium))
                            .foregroundStyle(mode == option ? OverviewColors.text : OverviewColors.secondaryText(for: theme))
                            .padding(.horizontal, 12).frame(height: 28)
                            .background(mode == option ? OverviewColors.card : .clear, in: RoundedRectangle(cornerRadius: 7))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityAddTraits(mode == option ? .isSelected : [])
                }
            }
            .padding(2).background(OverviewColors.track, in: RoundedRectangle(cornerRadius: 9))
        }
        .padding(.horizontal, 4).padding(.bottom, 4)
    }
    private func tabs(insights: [AccountInsight]) -> some View {
        HStack(spacing: 6) {
            ForEach(services) { service in
                let count = store.trackedAccounts.filter { $0.service == service }.count
                let alerts = insights.filter { $0.service == service }
                Button { selectedService = service.rawValue } label: {
                    HStack(spacing: 6) {
                        VendorIcon(service: service, size: 20)
                        Text(service.name + (count > 1 ? " · \(count) accounts" : ""))
                        if !alerts.isEmpty {
                            Circle().fill(alerts.contains { $0.category == .tooFast } ? OverviewColors.warn : OverviewColors.info).frame(width: 6, height: 6).accessibilityHidden(true)
                        }
                    }
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(selected == service ? OverviewColors.text : OverviewColors.secondaryText(for: theme))
                    .frame(maxWidth: .infinity).frame(height: 32)
                    .background(selected == service ? OverviewColors.card : .clear, in: RoundedRectangle(cornerRadius: 8))
                    .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(OverviewColors.text.opacity(0.08), lineWidth: 1) }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(service.name + ", \(count) accounts" + (alerts.contains { $0.category == .tooFast } ? ", usage moving too fast" : !alerts.isEmpty ? ", allowance going unused" : ", no insights"))
                .accessibilityAddTraits(selected == service ? .isSelected : [])
            }
        }
    }
    private func footer(insights: [AccountInsight]) -> some View {
        HStack(spacing: 2) {
            Button { store.refresh() } label: { Image(systemName: "arrow.clockwise").font(.system(size: 16)) }
                .accessibilityLabel("Refresh now").help("Refresh now").keyboardShortcut("r", modifiers: .command)
            Button { page = .history } label: { Image(systemName: "clock").font(.system(size: 16)) }
                .accessibilityLabel("History").help("History")
            Button { FloatingWidgetController.shared.toggle(store: store) } label: { Image(systemName: "macwindow.on.rectangle").font(.system(size: 15)) }
                .accessibilityLabel("Floating desktop widget").help("Floating desktop widget (⌥⌘W)")
            Button { page = .settings } label: { Image(systemName: "gearshape").font(.system(size: 16)) }
                .accessibilityLabel("Settings").help("Settings")
            Button { openSettings(.providers, addAccount: true) } label: { Image(systemName: "plus").font(.system(size: 16)) }
                .accessibilityLabel("Add account or provider").help("Add account or provider")
            Menu {
                Picker("Theme", selection: $theme) {
                    ForEach(AppearanceTheme.allCases) { option in
                        Label { Text(option.name) } icon: { Image(nsImage: ThemePreview.menuImage(for: option, colorScheme: (theme.usesPulsar || theme.usesOmarchy) ? .dark : scheme)) }.tag(option)
                    }
                }.pickerStyle(.inline)
            } label: {
                Image(systemName: "paintpalette").font(.system(size: 16))
                    .foregroundStyle(OverviewColors.secondaryText(for: theme)).frame(width: 32, height: 32)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).buttonStyle(.plain).frame(width: 32, height: 32)
            .accessibilityLabel("Theme: \(theme.name)").help("Theme: \(theme.name)")
            Button { showUsed.toggle() } label: {
                Image(systemName: "arrow.left.arrow.right").font(.system(size: 16))
            }
            .accessibilityLabel(showUsed ? "Show remaining usage" : "Show used usage")
            .accessibilityValue(showUsed ? "Showing used" : "Showing remaining")
            .help(showUsed ? "Showing used · Switch to remaining" : "Showing remaining · Switch to used")
            Spacer(minLength: 8)
            Group {
                if let oldest = store.accountReadings.compactMap({ $0.snapshot?.fetchedAt }).min() {
                    Text("Updated ") + Text(oldest, style: .relative) + Text(" ago") + Text(insights.isEmpty ? "" : " · \(insights.count) insights")
                } else {
                    Text("Waiting for usage readings")
                }
            }
            .font(.system(size: 11)).foregroundStyle(OverviewColors.secondaryText(for: theme))
            .lineLimit(1).minimumScaleFactor(0.85)
            Spacer(minLength: 8)
            Menu {
                Picker("Refresh interval", selection: $store.refreshIntervalMinutes) {
                    ForEach([1, 5, 10, 15, 30], id: \.self) { Text($0 == 1 ? "Every 1 minute" : "Every \($0) minutes").tag($0) }
                }.pickerStyle(.inline)
            } label: { Text("Auto · \(store.refreshIntervalMinutes)m").font(.system(size: 12, weight: .medium)).padding(.horizontal, 12).frame(height: 32) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).buttonStyle(.plain).frame(width: 88, height: 32)
            .background(OverviewColors.card, in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(OverviewColors.text.opacity(0.08), lineWidth: 1) }
            .accessibilityLabel("Automatic refresh interval")
            Button("Quit") { store.stop(); NSApp.terminate(nil) }.buttonStyle(OverviewButtonStyle(filled: true)).keyboardShortcut("q", modifiers: .command).padding(.leading, 4)
        }
        .buttonStyle(OverviewButtonStyle()).padding(.top, 4)
    }

    private func claudeCodeTelemetryStrip(_ cc: ClaudeCodeSummary) -> some View {
        HStack(spacing: 10) {
            VendorIcon(service: .claude, size: 22)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("Claude Code · Local")
                        .font(.system(size: 12, weight: .semibold))
                    if let top = cc.last7d.models.first {
                        Text(top.displayName)
                            .font(.system(size: 10, weight: .medium))
                            .padding(.horizontal, 6).padding(.vertical, 1.5)
                            .background(OverviewColors.track, in: Capsule())
                            .foregroundStyle(OverviewColors.secondaryText(for: theme))
                    }
                }
                let cacheText = cc.last7d.cacheHitPercent.map { " · \(Int($0.rounded()))% cache" } ?? ""
                let s24 = cc.last24h.sessions == 1 ? "1 session" : "\(cc.last24h.sessions) sessions"
                let s7d = cc.last7d.sessions == 1 ? "1 session" : "\(cc.last7d.sessions) sessions"
                Text("24h: \(s24), \(formatCompactTokens(cc.last24h.totalTokens)) tok · 7d: \(s7d), \(formatCompactTokens(cc.last7d.totalTokens)) tok\(cacheText)")
                    .font(.system(size: 11))
                    .foregroundStyle(OverviewColors.secondaryText(for: theme))
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 1) {
                Text(cc.last7d.estimatedAPIEquivalentUSD.formatted(.currency(code: "USD").locale(Locale(identifier: "en_US"))))
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                Text("7d API equiv.")
                    .font(.system(size: 9.5))
                    .foregroundStyle(OverviewColors.secondaryText(for: theme))
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .modifier(OverviewBox(quiet: true, provider: .claude))
        .help("Local Claude Code transcripts (~/.claude/projects). Estimated API-equivalent value (not a charge); most tokens are low-cost prompt cache reads.")
    }

    private func localAgentTelemetryStrip(_ agents: LocalAgentTelemetrySummary) -> some View {
        let hasCC = agents.claudeCode?.hasActivity == true
        let hasCodex = agents.codex?.hasActivity == true
        let title = hasCC && hasCodex ? "Local Agents · Claude Code + Codex" : hasCodex ? "Codex CLI · Local" : "Claude Code · Local"
        let s24 = agents.sessions24h == 1 ? "1 session" : "\(agents.sessions24h) sessions"
        let s7d = agents.sessions7d == 1 ? "1 session" : "\(agents.sessions7d) sessions"
        let cacheText = agents.combinedCacheHitPercent7d.map { " · \(Int($0.rounded()))% cache" } ?? ""
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                VendorIcon(service: hasCC ? .claude : .codex, size: 22)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(title)
                            .font(.system(size: 12, weight: .semibold))
                        if let best = store.bestHeadroom(at: store.now) {
                            Text("Most headroom: \(best.providerName.components(separatedBy: " / ").first ?? best.providerName) \(Int(best.headroomPercent.rounded()))%")
                                .font(.system(size: 9.5, weight: .medium))
                                .padding(.horizontal, 6).padding(.vertical, 1.5)
                                .background(OverviewColors.track, in: Capsule())
                                .foregroundStyle(OverviewColors.secondaryText(for: theme))
                        }
                    }
                    Text("24h: \(s24), \(formatCompactTokens(agents.tokens24h)) tok · 7d: \(s7d), \(formatCompactTokens(agents.tokens7d)) tok\(cacheText)")
                        .font(.system(size: 11))
                        .foregroundStyle(OverviewColors.secondaryText(for: theme))
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 1) {
                    Text(agents.estimatedAPIEquivalent7dUSD.formatted(.currency(code: "USD").locale(Locale(identifier: "en_US"))))
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    Text("7d API equiv.")
                        .font(.system(size: 9.5))
                        .foregroundStyle(OverviewColors.secondaryText(for: theme))
                }
            }
            if !agents.topRepos7d.isEmpty {
                HStack(spacing: 6) {
                    Text("Top repos:")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(OverviewColors.secondaryText(for: theme))
                    ForEach(agents.topRepos7d.prefix(3)) { repo in
                        Text("\(repo.name) · \(formatCompactTokens(repo.totalTokens))")
                            .font(.system(size: 10, design: .monospaced))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(OverviewColors.track, in: Capsule())
                            .foregroundStyle(OverviewColors.secondaryText(for: theme))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .modifier(OverviewBox(quiet: true, provider: hasCC ? .claude : .codex))
        .help("Read locally from ~/.claude/projects and ~/.codex/sessions. Estimated API-equivalent value (not a charge); most tokens are low-cost prompt cache reads.")
    }

    private var openRouterWatchRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "key.horizontal.fill")
                .font(.system(size: 13))
                .foregroundStyle(OverviewColors.info)
                .frame(width: 22, height: 22)
                .background(OverviewColors.info.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 2) {
                Text(store.openRouter?.label.map { "OpenRouter · \($0)" } ?? "OpenRouter API Credits")
                    .font(.system(size: 12, weight: .semibold))
                if let snap = store.openRouter {
                    let rem = snap.remainingUSD.map { $0.formatted(.currency(code: "USD").locale(Locale(identifier: "en_US"))) } ?? "No key cap"
                    let wk = snap.usageWeeklyUSD.map { " · \($0.formatted(.currency(code: "USD").locale(Locale(identifier: "en_US")))) this wk" } ?? ""
                    Text("Remaining: \(rem)\(wk)")
                        .font(.system(size: 11))
                        .foregroundStyle(OverviewColors.secondaryText(for: theme))
                } else if let err = store.openRouterError {
                    Text(err).font(.system(size: 11)).foregroundStyle(OverviewColors.warn)
                }
            }
            Spacer(minLength: 8)
            if let pct = store.openRouter?.usedPercent {
                Text("\(Int(pct.rounded()))% used")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(pct >= 85 ? OverviewColors.warn : OverviewColors.text)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .modifier(OverviewBox(quiet: true))
    }

    private func formatCompactTokens(_ count: Int64) -> String {
        if count >= 1_000_000_000 { return String(format: "%.2fB", Double(count) / 1_000_000_000) }
        if count >= 1_000_000 { return String(format: "%.1fM", Double(count) / 1_000_000) }
        if count >= 1_000 { return String(format: "%.1fK", Double(count) / 1_000) }
        return "\(count)"
    }
}

private enum PanelSection: Hashable { case header, insights, tabs, rows, footer }
private struct PanelHeightKey: PreferenceKey {
    static var defaultValue: [PanelSection: CGFloat] = [:]
    static func reduce(value: inout [PanelSection: CGFloat], nextValue: () -> [PanelSection: CGFloat]) { value.merge(nextValue()) { _, new in new } }
}
private extension View {
    func measure(_ section: PanelSection) -> some View {
        background(GeometryReader { geometry in Color.clear.preference(key: PanelHeightKey.self, value: [section: geometry.size.height]) })
    }
}

struct OverviewInsightsBar: View {
    @AppStorage("appearanceTheme") private var theme: AppearanceTheme = .flat
    let insights: [AccountInsight]
    var body: some View {
        Group {
            if insights.isEmpty {
                Text("No limits running hot and nothing going unused.").font(.system(size: 11)).foregroundStyle(OverviewColors.secondaryText(for: theme)).frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(alignment: .top, spacing: 20) {
                    column(.tooFast, title: "Moving too fast", symbol: "arrow.up.right", empty: "Nothing running hot")
                    column(.goingUnused, title: "Going unused", symbol: "arrow.down.right", empty: "Nothing going to waste")
                }
            }
        }
        .padding(14).modifier(OverviewBox())
    }
    private func column(_ category: UsageInsightCategory, title: String, symbol: String, empty: String) -> some View {
        let items = insights.filter { $0.category == category }
        return VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(category == .tooFast ? OverviewColors.warn : OverviewColors.info)
            if items.isEmpty { Text(empty).font(.system(size: 11)).foregroundStyle(OverviewColors.secondaryText(for: theme)) }
            ForEach(items) { item in
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title).font(.system(size: 12, weight: .medium))
                    Text(item.detail).font(.system(size: 11)).foregroundStyle(OverviewColors.secondaryText(for: theme))
                }.fixedSize(horizontal: false, vertical: true)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

#if DEBUG
struct OverviewPreviews: PreviewProvider {
    static var previews: some View {
        Group {
            OverviewPanel(store: UsagePreviewData.store(), refreshOnAppear: false).preferredColorScheme(.light).previewDisplayName("One page · Light")
            OverviewPanel(store: UsagePreviewData.store(), refreshOnAppear: false, layoutOverride: .tabs).preferredColorScheme(.dark).previewDisplayName("Tabs · Dark")
            OverviewPanel(store: UsagePreviewData.store(used: 94), refreshOnAppear: false).previewDisplayName("Under 10% left")
            OverviewPanel(store: UsagePreviewData.store(ahead: true), refreshOnAppear: false).previewDisplayName("Ahead of pace")
        }
    }
}
#endif

/// Insets protect whole cards at rest; this fade softens partial cards while scrolling.
struct ScrollViewportMask: View {
    let softened: Bool
    var body: some View {
        GeometryReader { geometry in
            let edge = min(16 / max(geometry.size.height, 1), 0.25)
            LinearGradient(stops: [
                .init(color: softened ? .clear : .black, location: 0),
                .init(color: .black, location: edge),
                .init(color: .black, location: 1 - edge),
                .init(color: softened ? .clear : .black, location: 1)
            ], startPoint: .top, endPoint: .bottom)
        }
        .accessibilityHidden(true)
    }
}

struct PanelTabButton: View {
    @AppStorage("appearanceTheme") private var theme: AppearanceTheme = .flat
    let title: String
    let selected: Bool
    var provider: HistoryProvider? = nil
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let provider { VendorIcon(service: provider, size: 20) }
                Text(title).lineLimit(1)
            }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(selected ? OverviewColors.text : OverviewColors.secondaryText(for: theme))
                .frame(maxWidth: .infinity, minHeight: 32)
                .background(selected ? OverviewColors.card : .clear, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityLabel(title)
    }
}
