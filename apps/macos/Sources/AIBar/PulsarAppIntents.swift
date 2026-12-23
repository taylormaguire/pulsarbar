import AppIntents
import Foundation
import UsageCore

@available(macOS 14.0, *)
struct GetMostHeadroomIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Most AI Headroom"
    static let description = IntentDescription("Returns which connected AI subscription currently has the most remaining quota headroom.")
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let store = UsageStore.shared
        guard let pick = store.bestHeadroom(at: Date()) else {
            return .result(value: "No live AI quota readings available yet. Open PULSARBAR to refresh.")
        }
        let left = Int(pick.headroomPercent.rounded())
        return .result(value: "\(pick.providerName) has the most headroom (\(left)% left · \(pick.tightestWindow)).")
    }
}

@available(macOS 14.0, *)
struct GetUsageSummaryIntent: AppIntent {
    static let title: LocalizedStringResource = "Get AI Usage Summary"
    static let description = IntentDescription("Returns a concise privacy-safe summary of current AI quota percentages (zero emails or tokens).")
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let store = UsageStore.shared
        let now = Date()
        var parts: [String] = []
        for reading in store.accountReadings {
            guard reading.error == nil, let snap = reading.snapshot, !snap.windows.isEmpty else { continue }
            let live = snap.windows.filter { w in w.resetDate(readAt: snap.fetchedAt).map { $0 > now } ?? true }
            guard let peak = (live.isEmpty ? snap.windows : live).max(by: { $0.usedPercent < $1.usedPercent }) else { continue }
            parts.append("\(reading.account.service.name) \(Int(peak.usedPercent.rounded()))% used")
        }
        if parts.isEmpty {
            return .result(value: "No active AI quota readings yet.")
        }
        return .result(value: parts.joined(separator: " · "))
    }
}

@available(macOS 14.0, *)
struct ToggleFloatingHUDIntent: AppIntent {
    static let title: LocalizedStringResource = "Toggle PULSARBAR Floating HUD"
    static let description = IntentDescription("Shows or hides the translucent PULSARBAR Floating Desktop Widget HUD.")
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult {
        FloatingWidgetController.shared.toggle(store: UsageStore.shared)
        return .result()
    }
}

@available(macOS 14.0, *)
struct RefreshUsageIntent: AppIntent {
    static let title: LocalizedStringResource = "Refresh PULSARBAR Usage"
    static let description = IntentDescription("Triggers an immediate refresh across all connected AI providers.")
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult {
        UsageStore.shared.refresh()
        return .result()
    }
}

@available(macOS 14.0, *)
struct PulsarShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: GetMostHeadroomIntent(),
            phrases: [
                "Which AI has the most headroom in \(.applicationName)",
                "Best AI limit in \(.applicationName)"
            ],
            shortTitle: "Most AI Headroom",
            systemImageName: "gauge.with.dots.needle.67percent"
        )
        AppShortcut(
            intent: GetUsageSummaryIntent(),
            phrases: [
                "AI usage summary in \(.applicationName)",
                "Check my AI limits in \(.applicationName)"
            ],
            shortTitle: "AI Usage Summary",
            systemImageName: "chart.bar.xaxis"
        )
        AppShortcut(
            intent: ToggleFloatingHUDIntent(),
            phrases: [
                "Toggle floating widget in \(.applicationName)"
            ],
            shortTitle: "Toggle Floating HUD",
            systemImageName: "macwindow.on.rectangle"
        )
    }
}
