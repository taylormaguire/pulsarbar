import AppKit
import SwiftUI
import UsageCore

struct GeminiUsageSection: View {
    let snapshot: GeminiSnapshot?
    let error: String?
    let loading: Bool
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Circle().fill(ProviderPalette.gemini).frame(width: 10, height: 10).accessibilityHidden(true)
                Text("Gemini / Antigravity").font(.system(size: 15, weight: .semibold))
                Spacer(minLength: 0)
                if loading { ProgressView().controlSize(.mini).accessibilityLabel("Refreshing Antigravity") }
                Button { NSWorkspace.shared.open(URL(string: "https://antigravity.google/")!) } label: {
                    Image(systemName: "arrow.up.right")
                }
                .modifier(GlassControl())
                .accessibilityLabel("Open Google Antigravity")
            }
            .padding(.horizontal, 12)
            Text("Google allowances · separate from direct subscriptions")
                .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12)
            if let snapshot {
                ForEach(snapshot.groups) { group in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(group.title).font(.callout.weight(.semibold))
                            .help(group.description ?? "Models within this group share their quota.")
                        if group.windows.isEmpty {
                            Text("Limits not reported").font(.caption).foregroundStyle(.secondary)
                        }
                        ForEach(Array(group.windows.enumerated()), id: \.element.id) { index, window in
                            if index > 0 { Divider() }
                            LimitMeterRow(window: shortTitle(window), color: ProviderPalette.gemini, automatic: true,
                                          readAt: snapshot.fetchedAt, now: now, stale: error != nil)
                        }
                    }
                    .padding(12)
                    .modifier(GlassSurface(radius: 10))
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Antigravity \(group.title) allowance")
                }
            } else if error == nil {
                Text("Reading your existing Antigravity sign-in…").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12)
            }
            if let error {
                Label(error, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 12)
            }
        }
    }
    private func shortTitle(_ window: UsageWindow) -> UsageWindow {
        let title = window.title.components(separatedBy: " · ").dropFirst().joined(separator: " · ")
        return UsageWindow(id: window.id, title: title.isEmpty ? window.title : title, usedPercent: window.usedPercent,
                           resetsAt: window.resetsAt, resetDescription: window.resetDescription)
    }
}
