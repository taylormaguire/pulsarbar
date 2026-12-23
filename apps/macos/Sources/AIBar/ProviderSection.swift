import SwiftUI
import UsageCore

enum UsageProvider {
    case claude, codex
    var name: String { self == .claude ? "Claude" : "ChatGPT / Codex" }
    var color: Color { self == .claude ? ProviderPalette.claude : ProviderPalette.codex }
}

struct ProviderSection: View {
    @Environment(\.compactUsageLayout) private var compactLayout
    let provider: UsageProvider
    let snapshot: UsageSnapshot?
    let error: String?
    let loading: Bool
    let now: Date
    let openUsage: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: compactLayout ? 6 : 8) {
            HStack(spacing: 7) {
                Circle().fill(provider.color).frame(width: 10, height: 10).accessibilityHidden(true)
                Text(provider.name).font(.system(size: 15, weight: .semibold))
                if let plan = snapshot?.plan {
                    GlassPill(text: (plan.prefix(1).uppercased() + plan.dropFirst()).replacingOccurrences(of: "x)", with: "×)"))
                }
                Spacer(minLength: 0)
                if loading { ProgressView().controlSize(.mini).accessibilityLabel("Refreshing \(provider.name)") }
                Button(action: openUsage) {
                    Image(systemName: "arrow.up.right")
                }
                .modifier(GlassControl())
                .accessibilityLabel("Open \(provider.name) usage page")
                .help("Open \(provider.name) usage page")
            }
            .padding(.horizontal, 12)
            if let snapshot {
                VStack(spacing: compactLayout ? 4 : 6) {
                    ForEach(Array(snapshot.windows.enumerated()), id: \.element.id) { index, window in
                        if index > 0 { Divider() }
                        LimitMeterRow(window: window, color: provider.color, automatic: provider == .codex,
                                      readAt: snapshot.fetchedAt, now: now, stale: error != nil)
                    }
                    if provider == .claude, !snapshot.windows.contains(where: { $0.title == "Weekly · Fable" }) {
                        Divider()
                        HStack {
                            Text("Weekly · Fable").font(.callout)
                            Spacer()
                            Text("Not reported").font(.caption).foregroundStyle(.secondary)
                        }
                        .help("Fable is tracked separately. Open Claude usage to check the limit; no percentage is assumed when Claude does not report it.")
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, compactLayout ? 8 : 12)
                .modifier(GlassSurface(radius: 10))
                .accessibilityElement(children: .contain)
                .accessibilityLabel("\(provider.name) usage limits")
                details(snapshot)
            } else if error == nil {
                Text(provider == .claude ? "Connect Claude to see usage limits." : "Reading your Codex login…")
                    .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 12)
            }
            if let error {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func details(_ snapshot: UsageSnapshot) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: compactLayout ? 5 : 7) {
            DetailRow(label: "Manual resets") {
                Text(error == nil ? snapshot.resets.availabilityValue : "Needs refresh")
                    .fontWeight(snapshot.resets.isAvailable ? .semibold : .regular)
                    .foregroundStyle(error == nil && snapshot.resets.isAvailable ? provider.color : .primary)
            }
            if error == nil {
                ForEach(Array(snapshot.manualResets.enumerated()), id: \.element.id) { index, reset in
                    DetailRow(label: "\(reset.title) \(index + 1)", indented: true) {
                        Text(reset.expiresAt.map {
                            "Expires \($0.formatted(.dateTime.month(.abbreviated).day())) · \(UsageCountdown.days(until: $0, at: now))"
                        } ?? "Expiry unavailable")
                        .font(.caption).foregroundStyle(.secondary)
                    }
                    .help([reset.detail, reset.expiresAt.map { $0.formatted(date: .complete, time: .shortened) }].compactMap { $0 }.joined(separator: "\n"))
                }
                if snapshot.manualResets.isEmpty, let expiry = snapshot.resets.expiryLabel {
                    GridRow { Text(expiry).font(.caption).foregroundStyle(.secondary).gridCellColumns(2) }
                }
                if case .available(let count?, _, _) = snapshot.resets, !snapshot.manualResets.isEmpty, count > snapshot.manualResets.count {
                    GridRow {
                        Text("Details unavailable for \(count - snapshot.manualResets.count) additional resets")
                            .font(.caption).foregroundStyle(.secondary).gridCellColumns(2)
                    }
                }
            }
            ForEach(snapshot.credits) { credit in
                DetailRow(label: credit.title) {
                    HStack(spacing: 5) {
                        creditBalance(credit)
                        if credit.id == "usage" {
                            GlassPill(text: credit.enabled.map { $0 ? "On" : "Off" } ?? "Unknown")
                        }
                    }
                }
                .help([credit.detail, error == nil ? nil : "Previous reading · refresh needed"].compactMap { $0 }.joined(separator: "\n"))
                if let expiry = credit.expiry {
                    GridRow {
                        Text(credit.expiryDate(readAt: snapshot.fetchedAt).map {
                            "Expires \($0.formatted(.dateTime.month(.abbreviated).day().hour().minute().timeZone(.specificName(.short)))) · \(UsageCountdown.days(until: $0, at: now))"
                        } ?? expiry)
                        .font(.caption).foregroundStyle(.secondary)
                        .gridCellColumns(2)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .font(.system(size: 12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
    }

    private func creditBalance(_ credit: CreditSummary) -> Text {
        let value = credit.displayBalance
        if let range = value.range(of: " of ") {
            return Text(String(value[..<range.lowerBound])).fontWeight(.semibold)
                + Text(String(value[range.lowerBound...])).foregroundColor(.secondary)
        }
        if credit.id == "codex-credits", let range = value.range(of: " credits remaining") {
            return Text(String(value[..<range.lowerBound])).fontWeight(.semibold)
                + Text(" remaining").foregroundColor(.secondary)
        }
        return Text(value).fontWeight(.semibold)
    }
}

struct DetailRow<Value: View>: View {
    let label: String
    var indented = false
    @ViewBuilder let value: () -> Value
    var body: some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary).padding(.leading, indented ? 8 : 0).frame(width: 130, alignment: .leading)
            value().frame(maxWidth: .infinity, alignment: .trailing).gridColumnAlignment(.trailing)
        }
    }
}

struct LimitMeterRow: View {
    @Environment(\.usageMeterDisplay) private var display
    let window: UsageWindow
    let color: Color
    let automatic: Bool
    let readAt: Date
    let now: Date
    var stale = false
    private var reset: Date? { window.resetDate(readAt: readAt) }
    private var needsRefresh: Bool { stale || reset.map { $0 <= now } == true }
    private var pace: UsagePace? { needsRefresh ? nil : window.pace(at: now, readAt: readAt) }
    private var tint: Color { needsRefresh ? .secondary : window.remainingPercent < 10 ? .red : window.remainingPercent < 25 ? .orange : color }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(window.title).font(.callout)
                Spacer(minLength: 4)
                (Text("\(Int(display.percentage(for: window).rounded()))%").fontWeight(.semibold) + Text(" \(display.label)").foregroundColor(.secondary))
                    .font(.callout).fixedSize()
            }
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule().fill(tint).frame(width: geometry.size.width * display.percentage(for: window) / 100)
                    if let pace { PaceTick(expectedLeft: display.pacePosition(expectedLeft: pace.expectedLeft)) }
                }
            }
            .frame(height: 6)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(window.title), \(Int(window.remainingPercent)) percent left, \(Int(window.usedPercent)) percent used")
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if needsRefresh { Text("Previous reading · refresh needed") }
                else if let reset {
                    Text("\(automatic ? "Auto reset" : "Resets") \(reset.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute()))")
                    Spacer(minLength: 0)
                    Text(UsageCountdown.label(until: reset, at: now)).fixedSize()
                } else { Text("Reset time unavailable").help(window.resetDescription ?? "The provider did not report a reset time.") }
            }
            .font(.system(size: 11.5)).foregroundStyle(.secondary)
            if let pace, let runOut = pace.projectedRunOut {
                Text("\(Int(pace.pointsAhead.rounded())) pts ahead of pace · runs out ~\(runOut.formatted(.dateTime.weekday(.abbreviated).hour()))")
                    .font(.system(size: 11.5)).foregroundStyle(.orange)
                    .help("Estimate assumes your average usage since this weekly window began continues. The tick marks the expected amount left at a steady pace.")
            }
        }
        .monospacedDigit()
    }
}

struct PaceTick: View {
    let expectedLeft: Double
    var body: some View {
        GeometryReader { geometry in
            Rectangle().fill(.primary.opacity(0.65)).frame(width: 2, height: 12)
                .offset(x: min(max(0, geometry.size.width * expectedLeft - 1), max(0, geometry.size.width - 2)), y: -3)
        }
        .accessibilityHidden(true)
    }
}

private struct UsageMeterDisplayKey: EnvironmentKey {
    static let defaultValue = UsageMeterDisplay.remaining
}

extension EnvironmentValues {
    var usageMeterDisplay: UsageMeterDisplay {
        get { self[UsageMeterDisplayKey.self] }
        set { self[UsageMeterDisplayKey.self] = newValue }
    }
}
