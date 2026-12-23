import AppKit
import Charts
import SwiftUI
import UniformTypeIdentifiers
import UsageCore

@MainActor
final class HistoryWindowController {
    static let shared = HistoryWindowController()
    private var window: NSWindow?
    func show(store: UsageStore) {
        if window == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 740),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.title = "PULSARBAR · Usage history"
            window.contentView = NSHostingView(rootView: UsageHistoryView(store: store, history: store.history))
            window.contentMinSize = NSSize(width: 720, height: 560)
            window.isReleasedWhenClosed = false
            window.setFrameAutosaveName("AIBarUsageHistory")
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        store.loadAMPHistory()
    }
}

extension HistoryProvider {
    var color: Color {
        switch self {
        case .claude: return ProviderPalette.claude
        case .codex: return ProviderPalette.codex
        case .amp: return ProviderPalette.amp
        case .gemini: return ProviderPalette.gemini
        case .grok: return ProviderPalette.grok
        }
    }
}

enum HistoryTab: Hashable {
    case overview
    case provider(HistoryProvider)
}

// The CLI SDK lacks the new State macro plugin; use the property-wrapper type.
private typealias HistoryViewState<Value> = SwiftUI.State<Value>

struct UsageHistoryView: View {
    @AppStorage("appearanceTheme") private var theme: AppearanceTheme = .flat
    @AppStorage("displayCurrency") private var displayCurrency: DisplayCurrency = .usd
    @AppStorage("monthlyBudgetUSD") private var monthlyBudgetUSD: Double = 0
    @ObservedObject var store: UsageStore
    @ObservedObject var history: UsageHistoryStore
    @HistoryViewState private var selectedTab: HistoryTab
    @HistoryViewState private var range: HistoryRange = .weeks12
    @HistoryViewState private var selectedWindow = ""
    @HistoryViewState private var selectedAccount: UUID?
    @HistoryViewState private var selectedWeekStart: Date?
    @HistoryViewState private var hoveredCell: (row: ProviderHeatmapRow, cell: ProviderHeatmapCell)?
    @HistoryViewState private var exportNotice: String?

    var dateOverride: Date?
    var embedded = false

    init(store: UsageStore, history: UsageHistoryStore, dateOverride: Date? = nil, embedded: Bool = false, initialTab: HistoryTab = .overview) {
        self.store = store
        self.history = history
        self.dateOverride = dateOverride
        self.embedded = embedded
        self._selectedTab = HistoryViewState(initialValue: initialTab)
    }

    private var now: Date { dateOverride ?? store.now }
    private var activeProvider: HistoryProvider? {
        if case let .provider(p) = selectedTab { return p }
        return nil
    }
    private var accounts: [TrackedAccount] {
        guard let provider = activeProvider else { return [] }
        return store.trackedAccounts.filter { $0.service == provider }
    }
    private var accountID: UUID {
        guard let provider = activeProvider else { return TrackedAccount.primary(.claude).id }
        return accounts.first(where: { $0.id == selectedAccount })?.id ?? accounts.first?.id ?? TrackedAccount.primary(provider).id
    }
    private var weeks: [HistoryWeek] { HistoryCalendar.weeks(at: now, count: range.rawValue) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerBar
            providerTabBar
            if let provider = activeProvider, accounts.count > 1 {
                Picker("Account", selection: Binding(get: { accountID }, set: { selectedAccount = $0; selectedWeekStart = nil })) {
                    ForEach(accounts) { Text($0.identity).tag($0.id) }
                }
                .accessibilityLabel("\(provider.name) account")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch selectedTab {
                    case .overview:
                        overviewContent
                    case .provider(.amp):
                        ampHistory
                    case let .provider(provider):
                        observedHistory(for: provider)
                    }
                    if let error = history.error {
                        Label(error, systemImage: "exclamationmark.circle")
                            .font(.caption).foregroundStyle(OverviewColors.secondaryText(for: theme))
                    }
                    if let error = store.historyImportError {
                        Label(error, systemImage: "exclamationmark.circle")
                            .font(.caption).foregroundStyle(OverviewColors.secondaryText(for: theme))
                    }
                    if let exportNotice {
                        Label(exportNotice, systemImage: "checkmark.circle")
                            .font(.caption).foregroundStyle(OverviewColors.secondaryText(for: theme))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            footerMeta
        }
        .padding(embedded ? 12 : 24)
        .monospacedDigit()
        .modifier(HistoryBackground(enabled: !embedded))
        .environment(\.appearanceTheme, theme)
        .frame(minWidth: embedded ? 0 : 720, minHeight: embedded ? 0 : 560)
        .task { if embedded { store.loadAMPHistory() } }
    }

    private var headerBar: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Week over week").font(.title2.weight(.semibold))
                Text("Weeks start Monday · \(TimeZone.current.identifier) · 26-week local archive")
                    .font(.caption).foregroundStyle(OverviewColors.secondaryText(for: theme))
            }
            Spacer(minLength: 8)
            HStack(spacing: 2) {
                ForEach(HistoryRange.allCases) { option in
                    Button {
                        range = option
                        selectedWeekStart = nil
                    } label: {
                        Text(option.label)
                            .font(.system(size: 11, weight: range == option ? .semibold : .medium))
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(range == option ? OverviewColors.card : .clear, in: RoundedRectangle(cornerRadius: 6))
                            .foregroundStyle(range == option ? OverviewColors.text : OverviewColors.secondaryText(for: theme))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Show \(option.rawValue) weeks")
                    .accessibilityAddTraits(range == option ? .isSelected : [])
                }
            }
            .padding(2)
            .background(OverviewColors.track, in: RoundedRectangle(cornerRadius: 8))
            if store.historyLoading {
                ProgressView().controlSize(.small).accessibilityLabel("Importing AMP history")
            }
            if selectedTab == .provider(.amp) || selectedTab == .overview {
                Button {
                    let targetID = selectedTab == .provider(.amp) ? accountID : nil
                    store.loadAMPHistory(accountID: targetID, weeksCount: range.rawValue)
                } label: {
                    Label("Update AMP", systemImage: "arrow.clockwise")
                }
                .disabled(store.historyLoading).modifier(GlassControl())
                .help("Import \(range.rawValue) weeks of AMP spend history")
            }
            Menu {
                Button("Copy Weekly Digest (Markdown)") { copyWeeklyDigest() }
                Button("Export Resets & Renewals (.ics)…") { exportCalendarICS() }
                Divider()
                Button("Export CSV…") { exportCSV() }
                Button("Export Sanitized JSON…") { exportJSON() }
                Divider()
                Button("Import / Merge JSON…") { importJSON() }
                if history.storageURL != nil {
                    Divider()
                    Button("Reveal Archive in Finder") { revealArchiveInFinder() }
                }
            } label: {
                Image(systemName: "square.and.arrow.up").accessibilityHidden(true)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .modifier(GlassMenuControl())
            .accessibilityLabel("Export or reveal history")
            .help("Export CSV/JSON or reveal local history file")
        }
    }

    private func shortTabName(_ service: HistoryProvider) -> String {
        switch service {
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .gemini: return "Gemini"
        case .amp: return "AMP"
        case .grok: return "Grok"
        }
    }

    private var providerTabBar: some View {
        HStack(spacing: 4) {
            PanelTabButton(title: "All", selected: selectedTab == .overview) {
                selectedTab = .overview
                selectedWeekStart = nil
            }
            ForEach(store.providerOrder) { service in
                PanelTabButton(title: shortTabName(service), selected: selectedTab == .provider(service), provider: service) {
                    selectedTab = .provider(service)
                    selectedAccount = nil
                    selectedWindow = ""
                    selectedWeekStart = nil
                }
            }
        }
        .padding(3).background(OverviewColors.track, in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("History provider")
    }

    // MARK: - All Providers Overview Heatmap

    private var overviewContent: some View {
        let rows = history.cachedOverview(at: now, count: range.rawValue, accounts: store.trackedAccounts, providerOrder: store.providerOrder)
        let currentWeeks = weeks
        let oldestLabel = currentWeeks.last.map { weekAxisLabel($0.start) } ?? ""
        let midLabel = currentWeeks.count > 2 ? weekAxisLabel(currentWeeks[currentWeeks.count / 2].start) : ""
        let totalRecordedRows = rows.filter { $0.recordedWeeks > 0 }.count
        let ampReportsInRange = history.archive.ampReports.filter { r in currentWeeks.contains(where: { $0.start == r.start }) }
        let ampSpend = ampReportsInRange.compactMap(\.recordedCostUSD).reduce(0, +)
        let subMonthly = store.trackedAccounts.compactMap(\.monthlyCostUSD).filter { $0 > 0 }.reduce(0, +)
        let ampWeeklyAvg = ampReportsInRange.isEmpty ? 0.0 : (ampSpend / Double(ampReportsInRange.count))
        let estMonthlyTotal = subMonthly + ampWeeklyAvg * 4.33

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                kpiCard(title: "Range", value: "\(range.rawValue) weeks", detail: "Monday – Sunday")
                kpiCard(title: "Tracked series", value: "\(totalRecordedRows) / \(rows.count)", detail: "Providers with data")
                kpiCard(title: "Local snapshots", value: history.archive.samples.count.formatted(), detail: "15m · reset-safe")
                if subMonthly > 0 || monthlyBudgetUSD > 0 {
                    let pct = monthlyBudgetUSD > 0 ? Int(((estMonthlyTotal / monthlyBudgetUSD) * 100).rounded()) : 0
                    let spendDetail = monthlyBudgetUSD > 0
                        ? (pct > 100 ? "Over \(usd(monthlyBudgetUSD)) cap" : "\(pct)% of \(usd(monthlyBudgetUSD)) budget")
                        : (ampWeeklyAvg > 0 ? "Plans \(usd(subMonthly)) + AMP ~\(usd(ampWeeklyAvg * 4.33))" : "Configured plan costs")
                    kpiCard(title: "Est. monthly spend", value: usd(estMonthlyTotal), detail: spendDetail)
                } else if !ampReportsInRange.isEmpty {
                    kpiCard(title: "AMP spend (\(range.label))", value: usd(ampSpend), detail: "\(ampReportsInRange.count) wk reports")
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(range.rawValue)-week peak intensity").font(.headline)
                        Text("Each cell shows a calendar week’s highest observed quota or AMP spend. Offline gaps stay blank.")
                            .font(.caption).foregroundStyle(OverviewColors.secondaryText(for: theme))
                    }
                    Spacer()
                    Text("LOCAL JSON · 26W")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(OverviewColors.track, in: Capsule())
                        .foregroundStyle(OverviewColors.secondaryText(for: theme))
                }

                VStack(spacing: 8) {
                    ForEach(rows) { row in
                        heatmapRow(row)
                    }
                }

                HStack {
                    Text(oldestLabel)
                    Spacer()
                    if !midLabel.isEmpty { Text(midLabel); Spacer() }
                    Text("This week")
                }
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(OverviewColors.secondaryText(for: theme))
                .padding(.leading, 128).padding(.trailing, 74)

                Divider().opacity(0.4)
                HStack(spacing: 8) {
                    if let hovered = hoveredCell {
                        Circle().fill(hovered.row.provider.color).frame(width: 7, height: 7)
                        Text("\(hovered.row.provider.name) · \(hovered.row.metricTitle) · Week of \(weekAxisLabel(hovered.cell.week.start))\(hovered.cell.isPartial ? " (so far)" : ""): ")
                            .font(.caption).foregroundStyle(OverviewColors.secondaryText(for: theme))
                        Text(hovered.cell.displayValue).font(.caption.weight(.semibold))
                        if hovered.cell.sampleCount > 0 && hovered.row.provider != .amp {
                            Text("· \(hovered.cell.sampleCount) readings")
                                .font(.caption).foregroundStyle(OverviewColors.secondaryText(for: theme))
                        }
                    } else {
                        Text("Hover any week cell to inspect exact values · Click a provider row for detailed charts & burn curves.")
                            .font(.caption).foregroundStyle(OverviewColors.secondaryText(for: theme))
                    }
                    Spacer()
                }
                .frame(minHeight: 16)
            }
            .padding(14)
            .modifier(OverviewBox())

            let rightSizing = history.cachedRightSizingSignals(at: now, count: range.rawValue, accounts: store.trackedAccounts, providerOrder: store.providerOrder)
            let rhythm = history.cachedBurnRhythm(at: now, count: range.rawValue)
            if !rightSizing.isEmpty || rhythm != nil {
                HStack(alignment: .top, spacing: 12) {
                    if !rightSizing.isEmpty {
                        rightSizingCard(rightSizing)
                    }
                    if let rhythm {
                        burnRhythmCard(rhythm)
                    }
                }
            }

            let upcoming = store.upcomingEvents(at: now, limit: 6)
            if !upcoming.isEmpty {
                upcomingTimelineCard(upcoming)
            }
            if let agents = store.localAgentTelemetry, !agents.topRepos7d.isEmpty {
                topReposCard(agents)
            }
        }
    }

    private func heatmapRow(_ row: ProviderHeatmapRow) -> some View {
        let multiAccount = store.trackedAccounts.filter { $0.service == row.provider }.count > 1
        return Button {
            selectedTab = .provider(row.provider)
            selectedAccount = row.accountID
            selectedWindow = ""
            selectedWeekStart = nil
        } label: {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    VendorIcon(service: row.provider, size: 18)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(row.provider.name.components(separatedBy: " / ").first ?? row.provider.name)
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                        if multiAccount {
                            Text(row.accountLabel)
                                .font(.system(size: 9.5))
                                .foregroundStyle(OverviewColors.secondaryText(for: theme))
                                .lineLimit(1).truncationMode(.middle)
                        } else {
                            let costPrefix = row.monthlyCostUSD.map { "\(usd($0))/mo · " } ?? ""
                            Text(costPrefix + (row.wowLabel ?? row.averageLabel ?? row.metricTitle))
                                .font(.system(size: 9.5))
                                .foregroundStyle(OverviewColors.secondaryText(for: theme))
                                .lineLimit(1)
                        }
                    }
                }
                .frame(width: 120, alignment: .leading)

                HStack(spacing: range == .weeks26 ? 3 : 4) {
                    ForEach(row.cells) { cell in
                        heatmapCell(row: row, cell: cell)
                    }
                }
                .frame(maxWidth: .infinity)

                VStack(alignment: .trailing, spacing: 1) {
                    Text(row.peakLabel)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(row.recordedWeeks > 0 ? OverviewColors.text : OverviewColors.secondaryText(for: theme))
                    Text("peak")
                        .font(.system(size: 9))
                        .foregroundStyle(OverviewColors.secondaryText(for: theme))
                }
                .frame(width: 66, alignment: .trailing)
            }
            .padding(.vertical, 5).padding(.horizontal, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(row.provider.name) \(row.metricTitle), peak \(row.peakLabel), \(row.recordedWeeks) recorded weeks")
    }

    private func heatmapCell(row: ProviderHeatmapRow, cell: ProviderHeatmapCell) -> some View {
        let isHovered = hoveredCell?.row.id == row.id && hoveredCell?.cell.id == cell.id
        return RoundedRectangle(cornerRadius: range == .weeks26 ? 3 : 5)
            .fill(cell.intensity.map { row.provider.color.opacity(0.18 + $0 * 0.82) } ?? Color.clear)
            .overlay {
                if cell.intensity == nil {
                    RoundedRectangle(cornerRadius: range == .weeks26 ? 3 : 5)
                        .strokeBorder(OverviewColors.text.opacity(0.10), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                } else if cell.isPartial || isHovered {
                    RoundedRectangle(cornerRadius: range == .weeks26 ? 3 : 5)
                        .strokeBorder(isHovered ? OverviewColors.text : row.provider.color, lineWidth: isHovered ? 1.5 : 1)
                }
            }
            .frame(height: 24)
            .onHover { hovering in
                if hovering { hoveredCell = (row, cell) }
                else if isHovered { hoveredCell = nil }
            }
            .help("\(row.provider.name) · Week of \(weekAxisLabel(cell.week.start)): \(cell.displayValue)")
    }

    // MARK: - AMP History Detail

    private var ampHistory: some View {
        let currentWeeks = weeks
        let currentReports = history.archive.ampReports.filter { report in
            (report.accountID == accountID || report.accountID == nil && accountID == TrackedAccount.primary(.amp).id)
                && currentWeeks.contains(where: { $0.start == report.start })
        }.sorted { $0.start > $1.start }
        let reportsByStart = Dictionary(uniqueKeysWithValues: currentReports.map { ($0.start, $0) })
        let metrics = history.archive.ampMetrics(reports: currentReports, weeks: currentWeeks)
        let comparison = metrics.wowDelta.map { d in
            "\(d >= 0 ? "+" : "−")\(usd(abs(d))) vs prior"
        }

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                kpiCard(title: "Period total (\(range.label))",
                        value: metrics.totalCostUSD.map(usd) ?? "—",
                        detail: "\(metrics.recordedWeeks) of \(range.rawValue) weeks")
                kpiCard(title: "Weekly average",
                        value: metrics.average.map(usd) ?? "—",
                        detail: metrics.peak.map { "Peak \(usd($0))" } ?? "No recorded spend")
                kpiCard(title: "Week over week",
                        value: comparison ?? "—",
                        detail: "Last full vs prior week",
                        accent: metrics.wowDelta.map { $0 > 0 ? OverviewColors.warn : OverviewColors.info })
                kpiCard(title: "Tokens & Orb hrs",
                        value: metrics.totalTokens.map(formatTokens) ?? "—",
                        detail: metrics.totalOrbHours.map { "\($0.formatted(.number.precision(.fractionLength(0...1))))h Orb included" } ?? "—")
            }

            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("AMP recorded cost").font(.headline)
                        Text("USD · current week is partial · includes covered and paid usage")
                            .font(.caption).foregroundStyle(OverviewColors.secondaryText(for: theme))
                    }
                    Spacer()
                }
                if currentReports.isEmpty {
                    ContentUnavailableView("No AMP history yet", systemImage: "clock.arrow.circlepath",
                                           description: Text(store.historyLoading ? "Importing weeks from AMP…" : "Connect AMP, then click Update AMP. Missing weeks stay empty."))
                        .frame(height: 200)
                } else {
                    let stride = axisStride(for: currentWeeks.count)
                    let axisLabels = currentWeeks.reversed().map { weekAxisLabel($0.start) }
                    let visibleAxis = Set(axisLabels.enumerated().compactMap { ($0.offset % stride == 0 || $0.offset == axisLabels.count - 1) ? $0.element : nil })
                    Chart(currentReports) { report in
                        if let amount = report.recordedCostUSD {
                            let isPartial = report.end > now || report.end < (currentWeeks.first(where: { $0.start == report.start })?.end ?? report.end)
                            BarMark(x: .value("Week", weekAxisLabel(report.start)), y: .value("Recorded cost (USD)", amount))
                                .foregroundStyle(ProviderPalette.amp.opacity(isPartial ? 0.55 : 1))
                                .cornerRadius(4)
                                .annotation(position: .top, spacing: 3) {
                                    if range != .weeks26 {
                                        Text("$\(Int(amount.rounded()))")
                                            .font(.system(size: 9.5, weight: .medium))
                                            .foregroundStyle(OverviewColors.secondaryText(for: theme))
                                    }
                                }
                                .accessibilityLabel("Week of \(report.start.formatted(date: .abbreviated, time: .omitted))")
                                .accessibilityValue("\(usd(amount)), \(isPartial ? "week to date" : "full week")")
                        }
                    }
                    .chartXScale(domain: axisLabels)
                    .chartXAxis {
                        AxisMarks(values: axisLabels.filter { visibleAxis.contains($0) }) { _ in
                            AxisValueLabel(anchor: .top)
                        }
                    }
                    .chartYAxisLabel("USD")
                    .chartYAxis { AxisMarks(position: .trailing) { _ in AxisGridLine(); AxisValueLabel(anchor: .leading) } }
                    .frame(height: 200)
                }
            }
            .padding(14)
            .modifier(OverviewBox())

            VStack(alignment: .leading, spacing: 10) {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                    GridRow { Text("Week"); Text("Recorded cost"); Text("Tokens"); Text("Included orb hours") }
                        .font(.caption.weight(.semibold)).foregroundStyle(OverviewColors.secondaryText(for: theme))
                    ForEach(currentWeeks) { week in
                        let report = reportsByStart[week.start]
                        GridRow {
                            Text(weekLabel(week, firstStart: currentWeeks.first?.start))
                            Text(report?.recordedCostUSD.map(usd) ?? "Not available").gridColumnAlignment(.trailing)
                            Text(report?.tokens.map { $0.formatted() } ?? "—").gridColumnAlignment(.trailing)
                            Text(report?.includedOrbHours.map { "\($0.formatted(.number.precision(.fractionLength(0...1))))h" } ?? "—").gridColumnAlignment(.trailing)
                        }
                        .font(.callout)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text("Recorded cost is what AMP charged to included/granted or paid credits. It excludes included orb hours, subscription fees, and inference billed by linked providers. Tokens are not converted into dollars; included orb hours are not wall-clock runtime.")
                    .font(.caption).foregroundStyle(OverviewColors.secondaryText(for: theme)).fixedSize(horizontal: false, vertical: true)
                if let latest = currentReports.first {
                    Text("Last imported \(latest.retrievedAt.formatted(date: .abbreviated, time: .shortened)). Current-week totals update at most hourly.")
                        .font(.caption).foregroundStyle(OverviewColors.secondaryText(for: theme))
                }
            }
            .padding(14)
            .modifier(OverviewBox())

            let rightSizing = history.cachedRightSizingSignals(at: now, count: range.rawValue, accounts: store.trackedAccounts, providerOrder: store.providerOrder)
            let rhythm = history.cachedBurnRhythm(at: now, count: range.rawValue)
            if !rightSizing.isEmpty || rhythm != nil {
                HStack(alignment: .top, spacing: 12) {
                    if !rightSizing.isEmpty {
                        rightSizingCard(rightSizing)
                    }
                    if let rhythm {
                        burnRhythmCard(rhythm)
                    }
                }
            }

            let upcoming = store.upcomingEvents(at: now, limit: 6)
            if !upcoming.isEmpty {
                upcomingTimelineCard(upcoming)
            }
            if let agents = store.localAgentTelemetry, !agents.topRepos7d.isEmpty {
                topReposCard(agents)
            }
        }
    }

    // MARK: - Observed Provider Detail + Intra-Week Burn Curve

    private func observedHistory(for provider: HistoryProvider) -> some View {
        let currentWeeks = weeks
        let currentWindows = history.cachedWindowNames(provider: provider, accountID: accountID)
        let activeWindowID = currentWindows.contains(where: { $0.id == selectedWindow }) ? selectedWindow : currentWindows.first?.id ?? ""
        let currentObserved = history.cachedObservedWeeks(provider: provider, windowID: activeWindowID, at: now, count: range.rawValue, accountID: accountID)
        let observedByStart = Dictionary(uniqueKeysWithValues: currentObserved.map { ($0.week.start, $0) })
        let metrics = history.archive.observedMetrics(observed: currentObserved, weeks: currentWeeks)
        let activeWeek = currentObserved.first(where: { $0.week.start == selectedWeekStart }) ?? currentObserved.first
        let burnSeries = activeWeek.map {
            history.cachedIntraWeekSeries(provider: provider, windowID: activeWindowID, week: $0.week, accountID: accountID)
        } ?? []
        let wowText = metrics.wowDelta.map { d -> String in
            let r = Int(d.rounded())
            return "\(r >= 0 ? "+" : "−")\(abs(r)) pts"
        } ?? "—"

        return VStack(alignment: .leading, spacing: 14) {
            if provider == .claude, let cc = store.claudeCodeSummary, cc.hasActivity {
                claudeCodeHistoryCard(cc)
            }
            if provider == .codex, let cx = store.codexLocalSummary, cx.hasActivity {
                codexLocalHistoryCard(cx)
            }
            if !currentWindows.isEmpty {
                Picker("Limit", selection: Binding(get: { activeWindowID }, set: { selectedWindow = $0; selectedWeekStart = nil })) {
                    ForEach(currentWindows, id: \.id) { Text($0.title).tag($0.id) }
                }
                .frame(maxWidth: 380)
            }

            HStack(spacing: 10) {
                kpiCard(title: "Week over week",
                        value: wowText,
                        detail: "Last full vs prior week",
                        accent: metrics.wowDelta.map { $0 >= 10 ? OverviewColors.warn : ($0 <= -10 ? OverviewColors.info : nil) } ?? nil)
                kpiCard(title: "Period average",
                        value: metrics.average.map { "\(Int($0.rounded()))%" } ?? "—",
                        detail: "\(metrics.recordedWeeks) of \(range.rawValue) weeks recorded")
                kpiCard(title: "Period peak",
                        value: metrics.peak.map { "\(Int($0.rounded()))%" } ?? "—",
                        detail: metrics.limitHitWeeks > 0 ? "Hit 100% in \(metrics.limitHitWeeks) wk\(metrics.limitHitWeeks == 1 ? "" : "s")" : "Highest weekly peak")
                kpiCard(title: "Pressure & resets",
                        value: "\(metrics.highPressureWeeks) wk ≥90%",
                        detail: "\(metrics.totalResets) reset drop\(metrics.totalResets == 1 ? "" : "s") seen",
                        accent: metrics.highPressureWeeks >= max(2, metrics.recordedWeeks / 2) && metrics.recordedWeeks > 0 ? OverviewColors.warn : nil)
            }

            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Peak observed limit usage").font(.headline)
                        Text("Highest quota percentage seen each calendar week. Click any week row below to inspect its burn curve.")
                            .font(.caption).foregroundStyle(OverviewColors.secondaryText(for: theme))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                }
                if currentObserved.isEmpty {
                    ContentUnavailableView("History starts with your next reading", systemImage: "chart.bar.xaxis",
                                           description: Text("\(provider.name) does not provide past weekly readings through this connection. Keep PULSARBAR running to build your comparison."))
                        .frame(height: 190)
                } else {
                    let stride = axisStride(for: currentWeeks.count)
                    let axisLabels = currentWeeks.reversed().map { weekAxisLabel($0.start) }
                    let visibleAxis = Set(axisLabels.enumerated().compactMap { ($0.offset % stride == 0 || $0.offset == axisLabels.count - 1) ? $0.element : nil })
                    Chart(currentObserved) { item in
                        let isSelected = activeWeek?.week.start == item.week.start
                        let isPartial = item.week.start == currentWeeks.first?.start
                        BarMark(x: .value("Week", weekAxisLabel(item.week.start)), y: .value("Peak used (%)", item.peakUsed))
                            .foregroundStyle(provider.color.opacity(isSelected ? 1.0 : (isPartial ? 0.55 : 0.78)))
                            .cornerRadius(4)
                            .annotation(position: .top, spacing: 3) {
                                if range != .weeks26 {
                                    Text("\(Int(item.peakUsed.rounded()))%")
                                        .font(.system(size: 9.5, weight: isSelected ? .bold : .medium))
                                        .foregroundStyle(isSelected ? OverviewColors.text : OverviewColors.secondaryText(for: theme))
                                }
                            }
                            .accessibilityLabel("Week of \(item.week.start.formatted(date: .abbreviated, time: .omitted))")
                            .accessibilityValue("\(Int(item.peakUsed.rounded())) percent peak observed, \(item.sampleCount) readings")
                    }
                    .chartYScale(domain: 0...100)
                    .chartYAxisLabel("Used (%)")
                    .chartYAxis { AxisMarks(position: .trailing) { _ in AxisGridLine(); AxisValueLabel(anchor: .leading) } }
                    .chartXScale(domain: axisLabels)
                    .chartXAxis {
                        AxisMarks(values: axisLabels.filter { visibleAxis.contains($0) }) { _ in
                            AxisValueLabel(anchor: .top)
                        }
                    }
                    .frame(height: 195)
                }
            }
            .padding(14)
            .modifier(OverviewBox())

            if let activeWeek, burnSeries.count >= 2 {
                intraWeekBurnCard(provider: provider, observedWeek: activeWeek, series: burnSeries, allObserved: currentObserved)
            }

            VStack(alignment: .leading, spacing: 10) {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                    GridRow { Text("Week"); Text("Peak used"); Text("Resets"); Text("Readings"); Text("Observed coverage") }
                        .font(.caption.weight(.semibold)).foregroundStyle(OverviewColors.secondaryText(for: theme))
                    ForEach(currentWeeks) { week in
                        let value = observedByStart[week.start]
                        let isSelected = activeWeek?.week.start == week.start && value != nil
                        GridRow {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(isSelected ? provider.color : Color.clear)
                                    .frame(width: 6, height: 6)
                                Text(weekLabel(week, firstStart: currentWeeks.first?.start))
                                    .fontWeight(isSelected ? .semibold : .regular)
                            }
                            Text(value.map { "\(Int($0.peakUsed.rounded()))%" } ?? "Not recorded").gridColumnAlignment(.trailing)
                            Text(value.map { $0.resetDrops > 0 ? String($0.resetDrops) : "—" } ?? "—").gridColumnAlignment(.trailing)
                            Text(value.map { String($0.sampleCount) } ?? "—").gridColumnAlignment(.trailing)
                            Text(value.map { "\($0.firstReading.formatted(.dateTime.month(.abbreviated).day())) – \($0.lastReading.formatted(.dateTime.month(.abbreviated).day()))" } ?? "—")
                        }
                        .font(.callout)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if value != nil { selectedWeekStart = week.start }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if let latest = currentObserved.first, !latest.latestSnapshot.credits.isEmpty {
                    Divider()
                    Text("Latest recorded balances · \(latest.lastReading.formatted(date: .abbreviated, time: .shortened))").font(.caption.weight(.semibold))
                    ForEach(latest.latestSnapshot.credits) { credit in
                        HStack { Text(credit.title).foregroundStyle(OverviewColors.secondaryText(for: theme)); Spacer(); Text(credit.balanceLabel) }.font(.callout)
                        if let detail = credit.detail { Text(detail).font(.caption).foregroundStyle(OverviewColors.secondaryText(for: theme)) }
                    }
                }
            }
            .padding(14)
            .modifier(OverviewBox())

            let rightSizing = history.cachedRightSizingSignals(at: now, count: range.rawValue, accounts: store.trackedAccounts, providerOrder: store.providerOrder)
            let rhythm = history.cachedBurnRhythm(at: now, count: range.rawValue)
            if !rightSizing.isEmpty || rhythm != nil {
                HStack(alignment: .top, spacing: 12) {
                    if !rightSizing.isEmpty {
                        rightSizingCard(rightSizing)
                    }
                    if let rhythm {
                        burnRhythmCard(rhythm)
                    }
                }
            }

            let upcoming = store.upcomingEvents(at: now, limit: 6)
            if !upcoming.isEmpty {
                upcomingTimelineCard(upcoming)
            }
            if let agents = store.localAgentTelemetry, !agents.topRepos7d.isEmpty {
                topReposCard(agents)
            }
        }
    }

    private func intraWeekBurnCard(provider: HistoryProvider, observedWeek: ObservedWeek,
                                   series: [HistoryDataPoint], allObserved: [ObservedWeek]) -> some View {
        let idx = allObserved.firstIndex(where: { $0.week.start == observedWeek.week.start }) ?? 0
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Burn curve · Week of \(weekAxisLabel(observedWeek.week.start))").font(.headline)
                    Text("\(series.count) sampled snapshots · peak \(Int(observedWeek.peakUsed.rounded()))% · \(observedWeek.resetDrops) reset drop\(observedWeek.resetDrops == 1 ? "" : "s")")
                        .font(.caption).foregroundStyle(OverviewColors.secondaryText(for: theme))
                }
                Spacer()
                HStack(spacing: 4) {
                    Button {
                        if idx + 1 < allObserved.count { selectedWeekStart = allObserved[idx + 1].week.start }
                    } label: { Image(systemName: "chevron.left") }
                    .disabled(idx + 1 >= allObserved.count)
                    .buttonStyle(OverviewButtonStyle(filled: true))
                    .accessibilityLabel("Older recorded week")

                    Button {
                        if idx > 0 { selectedWeekStart = allObserved[idx - 1].week.start }
                    } label: { Image(systemName: "chevron.right") }
                    .disabled(idx == 0)
                    .buttonStyle(OverviewButtonStyle(filled: true))
                    .accessibilityLabel("Newer recorded week")
                }
            }

            Chart(series) { point in
                AreaMark(x: .value("Time", point.fetchedAt), y: .value("Used (%)", point.usedPercent))
                    .foregroundStyle(LinearGradient(colors: [provider.color.opacity(0.28), provider.color.opacity(0.02)],
                                                    startPoint: .top, endPoint: .bottom))
                LineMark(x: .value("Time", point.fetchedAt), y: .value("Used (%)", point.usedPercent))
                    .foregroundStyle(provider.color)
                    .lineStyle(StrokeStyle(lineWidth: 2))
                if point.isResetDrop {
                    PointMark(x: .value("Time", point.fetchedAt), y: .value("Used (%)", point.usedPercent))
                        .foregroundStyle(OverviewColors.warn)
                        .symbol(.diamond)
                        .symbolSize(48)
                }
            }
            .chartYScale(domain: 0...100)
            .chartXScale(domain: observedWeek.week.start...observedWeek.week.end)
            .chartYAxis { AxisMarks(position: .trailing, values: [0, 50, 100]) { _ in AxisGridLine(); AxisValueLabel(anchor: .leading) } }
            .chartXAxis {
                AxisMarks(values: .stride(by: .day, count: 1)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.weekday(.abbreviated))
                }
            }
            .frame(height: 145)
        }
        .padding(14)
        .modifier(OverviewBox())
    }

    // MARK: - Helpers & Export

    private func kpiCard(title: String, value: String, detail: String, accent: Color? = nil) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(OverviewColors.secondaryText(for: theme))
                .lineLimit(1)
            Text(value)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(accent ?? OverviewColors.text)
                .lineLimit(1).minimumScaleFactor(0.8)
            Text(detail)
                .font(.system(size: 10))
                .foregroundStyle(OverviewColors.secondaryText(for: theme))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .modifier(OverviewBox(quiet: true))
    }

    private var footerMeta: some View {
        let sizeText = history.fileSizeBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        let sinceText = history.archive.earliestDate.map { "since \($0.formatted(.dateTime.month(.abbreviated).day()))" }
        let parts = [
            "\(history.archive.samples.count.formatted()) snapshots",
            sizeText,
            sinceText
        ].compactMap { $0 }
        return HStack(spacing: 8) {
            Text("Usage summaries stay on this Mac. Time offline is never inferred.")
                .font(.caption).foregroundStyle(OverviewColors.secondaryText(for: theme))
            Spacer()
            Text(parts.joined(separator: " · "))
                .font(.caption).foregroundStyle(OverviewColors.secondaryText(for: theme))
        }
    }

    private func exportCSV() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "pulsarbar-history-\(range.rawValue)w.csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let windowForExport: String? = activeProvider.flatMap { p in
            guard p != .amp else { return nil }
            let wins = history.cachedWindowNames(provider: p, accountID: accountID)
            return wins.contains(where: { $0.id == selectedWindow }) ? selectedWindow : wins.first?.id
        }
        let csv = history.archive.exportCSV(provider: activeProvider, accountID: activeProvider != nil ? accountID : nil,
                                            windowID: windowForExport, count: range.rawValue, at: now)
        do {
            try PrivateFile.writeExport(Data(csv.utf8), to: url)
            exportNotice = "Exported CSV to \(url.lastPathComponent)."
        } catch {
            exportNotice = "Export failed: \(error.localizedDescription)"
        }
    }

    private func exportJSON() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "pulsarbar-history-\(range.rawValue)w.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try history.archive.exportSanitizedJSON(at: now, count: range.rawValue)
            try PrivateFile.writeExport(data, to: url)
            exportNotice = "Exported sanitized JSON to \(url.lastPathComponent)."
        } catch {
            exportNotice = "Export failed: \(error.localizedDescription)"
        }
    }

    private func importJSON() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = "Import & Merge"
        panel.message = "Select a PULSARBAR usage-history.json or sanitized JSON export to merge into your local archive."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let summary = try history.importArchive(from: url)
            exportNotice = summary.summaryText
        } catch {
            exportNotice = "Import failed: \(error.localizedDescription)"
        }
    }

    private func copyWeeklyDigest() {
        let md = history.archive.weeklyMarkdownDigest(
            at: now,
            count: range.rawValue,
            accounts: store.trackedAccounts,
            providerOrder: store.providerOrder,
            agentTelemetry: store.localAgentTelemetry
        )
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(md, forType: .string)
        exportNotice = "Copied \(range.rawValue)-week Markdown digest to clipboard."
    }

    private func exportCalendarICS() {
        let events = store.upcomingEvents(at: now, limit: 24)
        guard !events.isEmpty else {
            exportNotice = "No upcoming resets or billing renewals to export."
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "ics") ?? .plainText]
        panel.nameFieldStringValue = "pulsarbar-resets-renewals.ics"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let ics = ResetTimeline.exportICS(events: events, generatedAt: now)
        do {
            try PrivateFile.writeExport(Data(ics.utf8), to: url)
            exportNotice = "Exported \(events.count) calendar reminders to \(url.lastPathComponent)."
        } catch {
            exportNotice = "Calendar export failed: \(error.localizedDescription)"
        }
    }

    private func upcomingTimelineCard(_ events: [UpcomingEvent]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Upcoming resets & renewals").font(.headline)
                    Text("Next quota refills, expiring manual reset vouchers, and billing dates.")
                        .font(.caption).foregroundStyle(OverviewColors.secondaryText(for: theme))
                }
                Spacer()
                Button("Export .ics") { exportCalendarICS() }
                    .font(.caption)
                    .modifier(GlassControl())
            }
            ForEach(events) { ev in
                HStack(spacing: 8) {
                    Circle().fill(ev.provider.color).frame(width: 7, height: 7)
                    Text(ev.title).font(.system(size: 11.5, weight: .semibold)).lineLimit(1)
                    Text(ev.kind.badge)
                        .font(.system(size: 9.5, weight: .medium))
                        .padding(.horizontal, 6).padding(.vertical, 1.5)
                        .background(OverviewColors.track, in: Capsule())
                        .foregroundStyle(OverviewColors.secondaryText(for: theme))
                    Spacer(minLength: 6)
                    Text(ev.detail)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(OverviewColors.secondaryText(for: theme))
                        .lineLimit(1)
                }
            }
        }
        .padding(14)
        .modifier(OverviewBox())
    }

    private func topReposCard(_ agents: LocalAgentTelemetrySummary) -> some View {
        let maxTok = max(1, agents.topRepos7d.map(\.totalTokens).max() ?? 1)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Top local coding projects (7d)").font(.headline)
                    Text("Combined Claude Code & Codex CLI tokens by repository folder name (zero prompt data).")
                        .font(.caption).foregroundStyle(OverviewColors.secondaryText(for: theme))
                }
                Spacer()
                Text(usd(agents.estimatedAPIEquivalent7dUSD))
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(OverviewColors.track, in: Capsule())
            }
            ForEach(agents.topRepos7d.prefix(6)) { repo in
                HStack(spacing: 8) {
                    Text(repo.name)
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .frame(width: 130, alignment: .leading)
                        .lineLimit(1).truncationMode(.middle)
                    GeometryReader { geo in
                        let frac = min(1.0, max(0.03, Double(repo.totalTokens) / Double(maxTok)))
                        ZStack(alignment: .leading) {
                            Capsule().fill(OverviewColors.track)
                            Capsule()
                                .fill(repo.codexTokens > repo.claudeTokens ? ProviderPalette.codex : ProviderPalette.claude)
                                .frame(width: geo.size.width * CGFloat(frac))
                        }
                    }
                    .frame(height: 6)
                    Text("\(formatTokens(repo.totalTokens)) · \(usd(repo.estimatedAPIEquivalentUSD))")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(OverviewColors.secondaryText(for: theme))
                        .frame(width: 120, alignment: .trailing)
                }
            }
        }
        .padding(14)
        .modifier(OverviewBox())
    }

    private func codexLocalHistoryCard(_ cx: CodexLocalSummary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Codex CLI local sessions").font(.headline)
                    Text("Read directly from ~/.codex/sessions · head/tail O(1) scan · est. API equiv.")
                        .font(.caption).foregroundStyle(OverviewColors.secondaryText(for: theme))
                }
                Spacer()
                Text("7D LOCAL")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(OverviewColors.track, in: Capsule())
                    .foregroundStyle(OverviewColors.secondaryText(for: theme))
            }
            HStack(spacing: 10) {
                kpiCard(title: "7d sessions", value: "\(cx.last7d.sessions)", detail: "\(cx.last24h.sessions) in last 24h")
                kpiCard(title: "7d tokens", value: formatTokens(cx.last7d.totalTokens), detail: "\(formatTokens(cx.last24h.totalTokens)) in 24h")
                kpiCard(title: "Cache hit rate",
                        value: cx.last7d.cacheHitPercent.map { "\(Int($0.rounded()))%" } ?? "—",
                        detail: "\(cx.scannedFiles) rollout files")
                kpiCard(title: "Est. API equiv.",
                        value: usd(cx.last7d.estimatedAPIEquivalentUSD),
                        detail: "\(usd(cx.last24h.estimatedAPIEquivalentUSD)) in 24h")
            }
        }
        .padding(14)
        .modifier(OverviewBox())
    }

    private func rightSizingCard(_ signals: [PlanRightSizingSignal]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Plan right-sizing").font(.headline)
                Spacer()
                Text("ROI").font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(OverviewColors.track, in: Capsule())
                    .foregroundStyle(OverviewColors.secondaryText(for: theme))
            }
            ForEach(signals.prefix(4)) { signal in
                Button {
                    selectedTab = .provider(signal.provider)
                    selectedAccount = signal.accountID
                    selectedWindow = ""
                    selectedWeekStart = nil
                } label: {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(signal.kind == .bottlenecked ? OverviewColors.warn : signal.kind == .overProvisioned ? OverviewColors.info : Color.green)
                            .frame(width: 7, height: 7)
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 5) {
                                Text(signal.provider.name).font(.system(size: 11.5, weight: .semibold))
                                Text("· \(signal.headline)")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(signal.kind == .bottlenecked ? OverviewColors.warn : OverviewColors.secondaryText(for: theme))
                            }
                            Text(signal.detail)
                                .font(.system(size: 10.5))
                                .foregroundStyle(OverviewColors.secondaryText(for: theme))
                                .lineLimit(2)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .modifier(OverviewBox())
    }

    private func burnRhythmCard(_ rhythm: BurnRhythmSummary) -> some View {
        let labels = ["M", "T", "W", "T", "F", "S", "S"]
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Burn rhythm").font(.headline)
                Spacer()
                Text("\(rhythm.sampleIntervals) deltas")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(OverviewColors.secondaryText(for: theme))
            }
            Text("Peak burn: \(rhythm.peakDaysLabel) · \(rhythm.peakWindowLabel)")
                .font(.caption)
                .foregroundStyle(OverviewColors.secondaryText(for: theme))
            HStack(alignment: .bottom, spacing: 6) {
                ForEach(0..<min(7, rhythm.weekdayShares.count), id: \.self) { idx in
                    let share = rhythm.weekdayShares[idx]
                    VStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(share >= 0.65 ? ProviderPalette.claude : OverviewColors.text.opacity(0.28))
                            .frame(height: max(6, CGFloat(share) * 44))
                        Text(labels[idx])
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(OverviewColors.secondaryText(for: theme))
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 62, alignment: .bottom)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .modifier(OverviewBox())
    }

    private func claudeCodeHistoryCard(_ cc: ClaudeCodeSummary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Claude Code local sessions").font(.headline)
                    Text("Read directly from ~/.claude/projects · zero network · est. API equiv.")
                        .font(.caption).foregroundStyle(OverviewColors.secondaryText(for: theme))
                }
                Spacer()
                Text("7D LOCAL")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(OverviewColors.track, in: Capsule())
                    .foregroundStyle(OverviewColors.secondaryText(for: theme))
            }
            HStack(spacing: 10) {
                kpiCard(title: "7d sessions", value: "\(cc.last7d.sessions)", detail: "\(cc.last24h.sessions) in last 24h")
                kpiCard(title: "7d tokens", value: formatTokens(cc.last7d.totalTokens), detail: "\(formatTokens(cc.last24h.totalTokens)) in 24h")
                kpiCard(title: "Cache hit rate",
                        value: cc.last7d.cacheHitPercent.map { "\(Int($0.rounded()))%" } ?? "—",
                        detail: "\(cc.last7d.messages) turns")
                kpiCard(title: "Est. API equiv.",
                        value: usd(cc.last7d.estimatedAPIEquivalentUSD),
                        detail: "\(usd(cc.last24h.estimatedAPIEquivalentUSD)) in 24h")
            }
            if !cc.last7d.models.isEmpty {
                HStack(spacing: 8) {
                    ForEach(cc.last7d.models.prefix(3)) { model in
                        HStack(spacing: 5) {
                            Circle().fill(ProviderPalette.claude).frame(width: 6, height: 6)
                            Text(model.displayName).font(.system(size: 11, weight: .semibold))
                            Text("\(formatTokens(model.totalTokens)) · \(usd(model.estimatedAPIEquivalentUSD))")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(OverviewColors.secondaryText(for: theme))
                        }
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(OverviewColors.track, in: Capsule())
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(14)
        .modifier(OverviewBox())
    }

    private func revealArchiveInFinder() {
        guard let url = history.storageURL else { return }
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(url.deletingLastPathComponent())
        }
    }

    private func axisStride(for count: Int) -> Int {
        count >= 20 ? 4 : count >= 10 ? 2 : 1
    }
    private func weekAxisLabel(_ date: Date) -> String { date.formatted(.dateTime.month(.abbreviated).day()) }
    private func usd(_ value: Double) -> String { displayCurrency.format(usd: value) }
    private func formatTokens(_ count: Int64) -> String {
        if count >= 1_000_000_000 { return String(format: "%.2fB", Double(count) / 1_000_000_000) }
        if count >= 1_000_000 { return String(format: "%.1fM", Double(count) / 1_000_000) }
        if count >= 1_000 { return "\(count / 1_000)k" }
        return count.formatted()
    }
    private func weekLabel(_ week: HistoryWeek, firstStart: Date?) -> String {
        "\(week.start.formatted(.dateTime.month(.abbreviated).day()))\(week.start == firstStart ? " · so far" : "")"
    }
}
