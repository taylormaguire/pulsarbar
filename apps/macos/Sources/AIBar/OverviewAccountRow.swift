import SwiftUI
import UsageCore

private struct OverviewDetail: Identifiable {
    let id: String
    let label: String
    let value: String
    var date: Date? = nil
    init(_ label: String, _ value: String, id: String? = nil) { self.id = id ?? label; self.label = label; self.value = value }
}

struct OverviewAccountRow: View {
    @AppStorage("appearanceTheme") private var theme: AppearanceTheme = .flat
    @AppStorage("showProviderDetails") private var showProviderDetails = true
    @AppStorage("relativeDates") private var relativeDates = false
    let reading: AccountReading
    let insights: [AccountInsight]
    let now: Date
    let showUsed: Bool
    let connect: () -> Void
    private var account: TrackedAccount { reading.account }
    private var snapshot: UsageSnapshot? { reading.snapshot }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            infoBox.frame(width: 300).frame(maxHeight: .infinity, alignment: showProviderDetails ? .top : .center).modifier(OverviewBox(quiet: true, provider: account.service))
            usageBox.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center).modifier(OverviewBox())
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(account.service.name), \(account.identity)")
    }

    private var infoBox: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                VendorIcon(service: account.service)
                VStack(alignment: .leading, spacing: 1) {
                    Text(account.service.name).font(.system(size: 14, weight: .semibold)).tracking(-0.14)
                    Text(account.identity).font(.system(size: 11)).foregroundStyle(OverviewColors.secondaryText(for: theme)).lineLimit(1).truncationMode(.middle).help(account.identity)
                }
                Spacer(minLength: 0)
                if let plan = reading.planName {
                    Text(plan)
                        .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(OverviewColors.secondaryText(for: theme))
                        .padding(.vertical, 2).padding(.horizontal, 8)
                        .overlay { Capsule().strokeBorder(OverviewColors.text.opacity(0.08), lineWidth: 1) }
                        .fixedSize()
                }
            }
            .frame(minHeight: 32)
            if showProviderDetails {
            VStack(spacing: 0) {
                ForEach(Array(details.enumerated()), id: \.element.id) { index, detail in
                    HStack(spacing: 8) {
                        Text(detail.label).foregroundStyle(OverviewColors.secondaryText(for: theme)).lineLimit(1)
                        Spacer(minLength: 0)
                        if let date = detail.date {
                            ToggleDateText(date: date, now: now, relativeByDefault: relativeDates)
                        } else {
                            Text(detail.value).lineLimit(1).truncationMode(.middle)
                        }
                    }
                    .font(.system(size: 11.5)).frame(height: 22)
                    .overlay(alignment: .top) { if index > 0 { Rectangle().fill(OverviewColors.text.opacity(0.08)).frame(height: 1) } }
                    .help("\(detail.label): \(detail.value)")
                }
            }
            }
        }
        .padding(.vertical, 14).padding(.horizontal, 16)
    }

    private var usageBox: some View {
        VStack(alignment: .leading, spacing: 14) {
            if reading.account.service == .amp, let amp = reading.amp {
                LazyVGrid(columns: [GridItem(.flexible(), alignment: .topLeading), GridItem(.flexible(), alignment: .topLeading)], spacing: 16) {
                    ForEach(amp.balances) { credit in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(credit.creditTitle).font(.system(size: 12, weight: .medium))
                            Text(credit.formatted).font(.system(size: 22, weight: .semibold)).tracking(-0.44)
                            if !credit.isPersonal {
                                Text(credit.scopeName).font(.system(size: 11)).foregroundStyle(OverviewColors.secondaryText(for: theme))
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } else if account.service == .gemini, let gemini = reading.gemini {
                ForEach(gemini.groups) { group in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(group.title.uppercased()).font(.system(size: 10.5, weight: .semibold)).tracking(0.525).foregroundStyle(OverviewColors.secondaryText(for: theme))
                            .help(group.description ?? "Models in this group share their allowance.")
                        HStack(alignment: .top, spacing: 16) {
                            ForEach(group.windows) { window in meter(window, short: true).frame(maxWidth: .infinity) }
                        }
                        if group.windows.isEmpty { Text("Limits not reported").font(.system(size: 11)).foregroundStyle(OverviewColors.secondaryText(for: theme)) }
                    }
                }
            } else if let snapshot {
                ForEach(snapshot.windows) { window in meter(window) }
                if account.service == .claude, !snapshot.windows.contains(where: { $0.title == "Weekly · Fable" }) {
                    HStack { Text("Fable · weekly"); Spacer(); Text("Not reported").foregroundStyle(OverviewColors.secondaryText(for: theme)) }.font(.system(size: 12))
                }
            }
            if let error = reading.error {
                Label(error, systemImage: "exclamationmark.circle").font(.system(size: 11)).foregroundStyle(OverviewColors.secondaryText(for: theme)).fixedSize(horizontal: false, vertical: true)
                if snapshot == nil { Button("Connect account", action: connect).buttonStyle(OverviewButtonStyle(filled: true)) }
            } else if snapshot == nil {
                HStack(spacing: 8) {
                    if reading.loading { ProgressView().controlSize(.small) }
                    Text(reading.loading ? "Refreshing usage…" : "Waiting for a usage reading").font(.system(size: 11)).foregroundStyle(OverviewColors.secondaryText(for: theme))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(14)
    }
    private func meter(_ window: UsageWindow, short: Bool = false) -> some View {
        OverviewMeter(window: window, service: account.service, readingDate: snapshot?.fetchedAt ?? now, now: now, showUsed: showUsed,
                      insight: insights.first { $0.windowID == window.id }, stale: reading.error != nil,
                      title: meterTitle(window, short: short))
    }
    private func meterTitle(_ window: UsageWindow, short: Bool) -> String {
        if short { return window.isWeekly ? "Weekly" : window.title.localizedCaseInsensitiveContains("5-hour") ? "5-hour session" : window.title }
        if window.title == "Weekly · all models" { return "All models · weekly" }
        if window.title == "Weekly · Fable" { return "Fable · weekly" }
        return window.title.replacingOccurrences(of: " · Weekly", with: " · weekly")
    }
    private func detailDate(_ date: Date) -> String { relativeDates ? UsageDateText.timeLeft(date, at: now) : UsageDateText.fullReset(date) }
    private var details: [OverviewDetail] {
        var rows = [OverviewDetail("Subscription renewal", account.renewalDate(at: now).map {
            relativeDates ? UsageDateText.timeLeft($0, at: now) : $0.formatted(.dateTime.month(.abbreviated).day().year())
        } ?? "")]
        rows[0].date = account.renewalDate(at: now)
        guard let snapshot else { return rows + [OverviewDetail("Connection", reading.loading ? "Refreshing…" : "Not connected")] }
        if account.service == .claude || account.service == .codex {
            for window in snapshot.windows {
                let label = window.title == "Weekly · all models" || window.title == "Codex · Weekly" ? "Weekly reset"
                    : window.title == "Weekly · Fable" ? "Fable weekly reset" : "\(window.title) reset"
                rows.append(OverviewDetail(label, window.resetDate(readAt: snapshot.fetchedAt).map(detailDate) ?? "Unavailable", id: window.id))
            }
            if account.service == .claude {
                let usage = snapshot.credits.first { $0.id == "usage" }
                let spend = usage?.detail?.replacingOccurrences(of: "Monthly spend: ", with: "").replacingOccurrences(of: " this month", with: "")
                rows.append(OverviewDetail("Spend this month", spend ?? "Not reported"))
                rows.append(OverviewDetail("Usage credits", usage?.enabled.map { $0 ? "On" : "Off" } ?? "Unknown"))
                if let usage { rows.append(OverviewDetail("Usage balance", usage.balance)) }
                if let cloud = snapshot.credits.first(where: { $0.id == "cloud" }) {
                    rows.append(OverviewDetail("Cloud session credits", cloud.displayBalance))
                    if let expiry = cloud.expiry { rows.append(OverviewDetail("Cloud credits expiry", cloud.expiryDate(readAt: snapshot.fetchedAt).map(detailDate) ?? expiry)) }
                }
            }
            rows.append(OverviewDetail("Manual resets", reading.error == nil ? snapshot.resets.availabilityValue : "Needs refresh"))
            for (index, reset) in snapshot.manualResets.enumerated() {
                rows.append(OverviewDetail("\(reset.title) \(index + 1)", reset.expiresAt.map { relativeDates ? UsageDateText.timeLeft($0, at: now) : "Expires \(UsageDateText.monthDay($0)) · \(UsageCountdown.days(until: $0, at: now))" } ?? "Expiry unavailable", id: reset.id))
            }
            if snapshot.manualResets.isEmpty, let expiry = snapshot.resets.expiryLabel { rows.append(OverviewDetail("Reset expiry", expiry)) }
            if case .available(let count?, _, _) = snapshot.resets, count > snapshot.manualResets.count, !snapshot.manualResets.isEmpty {
                rows.append(OverviewDetail("Additional resets", "\(count - snapshot.manualResets.count) · details unavailable"))
            }
            if account.service == .codex {
                for credit in snapshot.credits { rows.append(OverviewDetail("Codex credits", credit.displayBalance.replacingOccurrences(of: " credits remaining", with: " remaining"), id: credit.id)) }
            }
        } else if account.service == .grok {
            for window in snapshot.windows { rows.append(OverviewDetail("\(window.title) reset", window.resetDate(readAt: snapshot.fetchedAt).map(detailDate) ?? window.resetDescription ?? "Unavailable", id: window.id)) }
            for credit in snapshot.credits { rows.append(OverviewDetail(credit.title, credit.displayBalance, id: credit.id)) }
        } else if let gemini = reading.gemini {
            for group in gemini.groups {
                for window in group.windows {
                    rows.append(OverviewDetail("\(group.isGemini ? "Gemini" : "Claude/GPT") \(window.isWeekly ? "weekly" : "5-hour") reset",
                        window.resetsAt.map(detailDate) ?? "Unavailable", id: window.id))
                }
            }
            rows.append(OverviewDetail("Allowance", "Separate Google quota"))
        } else if let amp = reading.amp {
            for balance in amp.balances {
                rows.append(OverviewDetail("Workspace", balance.scopeName, id: balance.id))
            }
            for allowance in amp.allowances { rows.append(OverviewDetail(allowance.title, allowance.balance, id: allowance.id)) }
            if let renewal = amp.renewalLabel { rows.append(OverviewDetail("Renewal", renewal)) }
            rows.append(OverviewDetail("Shown as", "Credit balance, not spend"))
            rows.append(OverviewDetail("Currency", "USD"))
        }
        for index in rows.indices {
            let row = rows[index]
            if row.label == "Subscription renewal" {
                rows[index].date = account.renewalDate(at: now)
            } else if let window = snapshot.windows.first(where: { $0.id == row.id }) {
                rows[index].date = window.resetDate(readAt: snapshot.fetchedAt)
            } else if let reset = snapshot.manualResets.first(where: { $0.id == row.id }) {
                rows[index].date = reset.expiresAt
            } else if row.label == "Cloud credits expiry" {
                rows[index].date = snapshot.credits.first(where: { $0.id == "cloud" })?.expiryDate(readAt: snapshot.fetchedAt)
            } else if let window = reading.gemini?.groups.flatMap(\.windows).first(where: { $0.id == row.id }) {
                rows[index].date = window.resetsAt
            }
        }
        return rows
    }
}

private struct OverviewMeter: View {
    @AppStorage("appearanceTheme") private var theme: AppearanceTheme = .flat
    let window: UsageWindow
    let service: HistoryProvider
    let readingDate: Date
    let now: Date
    let showUsed: Bool
    let insight: AccountInsight?
    let stale: Bool
    let title: String
    private var pace: UsagePace? { stale ? nil : window.pace(at: now, readAt: readingDate) }
    private var reset: Date? { window.resetDate(readAt: readingDate) }
    private var expired: Bool { stale || reset.map { $0 <= now } == true }
    private var value: Double { showUsed ? window.usedPercent : window.remainingPercent }
    private var stateColor: Color { insight?.category == .tooFast ? OverviewColors.warn : insight?.category == .goingUnused ? OverviewColors.info : OverviewColors.secondaryText(for: theme) }
    private var caption: String {
        if expired { return "Refresh needed" }
        if let insight, insight.category == .tooFast, let end = pace?.estimatedRunOut { return "Runs out ~\(UsageDateText.dayTime(end))" }
        return reset.map { "Resets \(UsageCountdown.label(until: $0, at: now))" } ?? "Reset time unavailable"
    }
    private var status: String {
        guard !expired, let pace else { return "" }
        if let insight { return "\(abs(insight.delta ?? pace.deltaPoints)) pts \(insight.category == .tooFast ? "ahead" : "behind")" }
        return "On track"
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.system(size: 12, weight: .medium))
                Spacer(minLength: 4)
                Text("\(Int(value.rounded()))%").font(.system(size: 15, weight: .semibold)).tracking(-0.15)
            }
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 4).fill(OverviewColors.track)
                    if value > 0 { RoundedRectangle(cornerRadius: 4).fill(expired ? OverviewColors.secondaryText(for: theme) : service.color).frame(width: geometry.size.width * value / 100) }
                    if let pace {
                        let fraction = showUsed ? pace.elapsedPercent / 100 : 1 - pace.elapsedPercent / 100
                        RoundedRectangle(cornerRadius: 1).fill(OverviewColors.tick).frame(width: 2, height: 14)
                            .offset(x: max(0, min(geometry.size.width - 2, geometry.size.width * fraction - 1)), y: -3)
                    }
                }
            }.frame(height: 8)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(caption)
                Spacer(minLength: 4)
                if !status.isEmpty {
                    HStack(spacing: 3) {
                        if let insight { Image(systemName: insight.category == .tooFast ? "arrow.up.right" : "arrow.down.right").font(.system(size: 9, weight: .semibold)) }
                        Text(status)
                    }
                }
            }
            .font(.system(size: 11, weight: insight == nil ? .regular : .semibold)).foregroundStyle(stateColor)
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(Int(value.rounded())) percent \(showUsed ? "used" : "remaining"), \(status), \(caption)")
    }
}

private typealias DateTextState<Value> = SwiftUI.State<Value>

struct ToggleDateText: View {
    let date: Date
    let now: Date
    let relativeByDefault: Bool
    @DateTextState private var inverted = false

    var body: some View {
        Button {
            inverted.toggle()
        } label: {
            Text(relativeByDefault != inverted ? UsageDateText.timeLeft(date, at: now) : UsageDateText.fullReset(date))
                .monospacedDigit().lineLimit(1).truncationMode(.middle)
                .frame(minHeight: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Click to switch between time remaining and date/time")
        .accessibilityLabel(relativeByDefault != inverted ? UsageDateText.timeLeft(date, at: now) : UsageDateText.fullReset(date))
        .accessibilityHint("Switch date format")
        .onChange(of: relativeByDefault) { _, _ in inverted = false }
    }
}
