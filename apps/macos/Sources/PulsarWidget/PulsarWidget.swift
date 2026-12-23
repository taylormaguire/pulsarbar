import SwiftUI
import UsageCore
import WidgetKit

struct PulsarWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
    let isPlaceholder: Bool
}

struct PulsarTimelineProvider: TimelineProvider {
    private static func sampleSnapshot(at date: Date) -> WidgetSnapshot {
        WidgetSnapshot(
            rows: [
                WidgetMeterRow(id: "sample.claude", provider: .claude, title: "Claude", bucketLabel: "Weekly", usedPercent: 26, resetsAt: date.addingTimeInterval(6 * 86_400)),
                WidgetMeterRow(id: "sample.codex", provider: .codex, title: "ChatGPT / Codex", bucketLabel: "Weekly", usedPercent: 18, resetsAt: date.addingTimeInterval(5 * 86_400)),
                WidgetMeterRow(id: "sample.gemini", provider: .gemini, title: "Gemini", bucketLabel: "Weekly", usedPercent: 42, resetsAt: date.addingTimeInterval(3 * 86_400)),
                WidgetMeterRow(id: "sample.grok", provider: .grok, title: "Grok", bucketLabel: "Weekly", usedPercent: 54, resetsAt: date.addingTimeInterval(2 * 86_400)),
            ],
            showUsed: true,
            claudeCode24hSessions: 4,
            claudeCode24hTokens: 18_400_000,
            localAgents24hSessions: 7,
            localAgents24hTokens: 29_600_000,
            localAgents24hUSD: 14.20,
            bestHeadroomProvider: "ChatGPT / Codex",
            bestHeadroomPercent: 82,
            updatedAt: date
        )
    }

    func placeholder(in context: Context) -> PulsarWidgetEntry {
        PulsarWidgetEntry(date: Date(), snapshot: Self.sampleSnapshot(at: Date()), isPlaceholder: true)
    }

    func getSnapshot(in context: Context, completion: @escaping (PulsarWidgetEntry) -> Void) {
        let now = Date()
        if let loaded = WidgetSnapshotFile.load(), !loaded.rows.isEmpty {
            completion(PulsarWidgetEntry(date: now, snapshot: loaded, isPlaceholder: false))
        } else {
            completion(PulsarWidgetEntry(date: now, snapshot: Self.sampleSnapshot(at: now), isPlaceholder: true))
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<PulsarWidgetEntry>) -> Void) {
        let now = Date()
        let entry: PulsarWidgetEntry
        if let loaded = WidgetSnapshotFile.load(), !loaded.rows.isEmpty {
            entry = PulsarWidgetEntry(date: now, snapshot: loaded, isPlaceholder: false)
        } else {
            entry = PulsarWidgetEntry(
                date: now,
                snapshot: WidgetSnapshot(rows: [], showUsed: true, updatedAt: now),
                isPlaceholder: false
            )
        }
        let nextRefresh = Calendar.current.date(byAdding: .minute, value: 15, to: now) ?? now.addingTimeInterval(900)
        completion(Timeline(entries: [entry], policy: .after(nextRefresh)))
    }
}

struct PulsarWidgetEntryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: PulsarWidgetEntry

    var body: some View {
        VStack(alignment: .leading, spacing: family == .systemSmall ? 6 : 7) {
            HStack(spacing: 5) {
                Text("PULSARBAR")
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .tracking(1.0)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(entry.snapshot.showUsed ? "USED" : "LEFT")
                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            if entry.snapshot.rows.isEmpty {
                Spacer(minLength: 4)
                Text("Open PULSARBAR to sync live usage meters.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
            } else {
                let maxRows = family == .systemSmall ? 3 : (family == .systemLarge ? 6 : 4)
                ForEach(entry.snapshot.rows.prefix(maxRows)) { row in
                    widgetRow(row)
                }
            }

            if family == .systemLarge, let bestProvider = entry.snapshot.bestHeadroomProvider,
               let bestPct = entry.snapshot.bestHeadroomPercent {
                Divider().opacity(0.25)
                HStack(spacing: 6) {
                    Text("MOST HEADROOM")
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(bestProvider) · \(Int(bestPct.rounded()))% left")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Color(red: 0.06, green: 0.64, blue: 0.50))
                }
            }

            Spacer(minLength: 0)

            let agentTok = entry.snapshot.effectiveAgents24hTokens
            let agentSess = entry.snapshot.effectiveAgents24hSessions
            if family != .systemSmall, agentTok > 0 {
                HStack(spacing: 6) {
                    Text("Local Agents 24h")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(agentSess) \(agentSess == 1 ? "session" : "sessions") · \(WidgetSnapshot.formatTokens(agentTok)) tok")
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            } else if !entry.snapshot.rows.isEmpty {
                HStack {
                    Text(entry.isPlaceholder ? "Preview" : "Updated \(entry.snapshot.updatedAt.formatted(.dateTime.hour().minute()))")
                        .font(.system(size: 9))
                        .foregroundStyle(.tertiary)
                    Spacer()
                }
            }
        }
        .monospacedDigit()
        .containerBackground(.fill.tertiary, for: .widget)
    }

    private func widgetRow(_ row: WidgetMeterRow) -> some View {
        let displayPct = entry.snapshot.showUsed ? row.usedPercent : row.remainingPercent
        let tint = providerTint(row.provider)
        let reset = row.resetsAt.map {
            UsageCountdown.label(until: $0, at: entry.date).replacingOccurrences(of: "in ", with: "")
        }
        return VStack(alignment: .leading, spacing: 2.5) {
            HStack(spacing: 4) {
                Circle().fill(tint).frame(width: 5.5, height: 5.5)
                Text(family == .systemSmall ? shortTitle(row.title) : row.title)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                if family != .systemSmall {
                    Text(row.bucketLabel)
                        .font(.system(size: 8.5, weight: .medium))
                        .padding(.horizontal, 4).padding(.vertical, 0.5)
                        .background(Color.primary.opacity(0.08), in: Capsule())
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 2)
                if family != .systemSmall, let resetsAt = row.resetsAt {
                    if resetsAt > entry.date {
                        Text(resetsAt, style: .relative)
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else if let reset {
                        Text(reset)
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                    }
                }
                Text("\(Int(displayPct.rounded()))%")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(row.usedPercent >= 90 ? .orange : .primary)
            }
            GeometryReader { geo in
                let fraction = min(1, max(0, displayPct / 100))
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.11))
                    if fraction > 0.005 {
                        Capsule()
                            .fill(row.usedPercent >= 95 ? Color.red : tint)
                            .frame(width: max(4, geo.size.width * CGFloat(fraction)))
                    }
                }
            }
            .frame(height: 4.5)
        }
    }

    private func shortTitle(_ title: String) -> String {
        if title.hasPrefix("ChatGPT") { return "Codex" }
        if title.hasPrefix("AGY") { return "AGY 3P" }
        return title
    }

    private func providerTint(_ provider: HistoryProvider) -> Color {
        switch provider {
        case .claude: return Color(red: 0.85, green: 0.47, blue: 0.34)
        case .codex: return Color(red: 0.06, green: 0.64, blue: 0.50)
        case .gemini: return Color(red: 0.31, green: 0.56, blue: 0.97)
        case .amp: return Color(red: 0.655, green: 0.545, blue: 0.980)
        case .grok: return Color(red: 0.58, green: 0.64, blue: 0.72)
        }
    }
}

struct PulsarUsageWidget: Widget {
    let kind = "com.taylor.aibar.widget.usage"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: PulsarTimelineProvider()) { entry in
            PulsarWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("PULSARBAR")
        .description("Live AI usage limits, reset countdowns, headroom pick, and local coding agent activity.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

@main
struct PulsarWidgetBundle: WidgetBundle {
    var body: some Widget {
        PulsarUsageWidget()
    }
}
