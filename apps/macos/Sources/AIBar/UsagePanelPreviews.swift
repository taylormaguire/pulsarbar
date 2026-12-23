import SwiftUI
import UsageCore

@MainActor enum UsagePreviewData {
    static func store(used: Double = 64, ahead: Bool = false) -> UsageStore {
        let store = UsageStore(historyURL: nil, startServices: false)
        let now = Date()
        let reset = now.addingTimeInterval(ahead ? 5 * 86400 : 3 * 86400)
        store.claude = UsageSnapshot(windows: [
            UsageWindow(id: "session", title: "Current session", usedPercent: 12, resetsAt: now.addingTimeInterval(7200)),
            UsageWindow(id: "weekly", title: "Weekly · all models", usedPercent: used, resetsAt: reset),
            UsageWindow(id: "model", title: "Weekly · Fable", usedPercent: 2, resetsAt: reset),
        ], plan: "Max (20x)", fetchedAt: now, resets: .none, credits: [
            CreditSummary(id: "cloud", title: "Cloud session credits", balance: "$250 of $250 left", expiry: "Expires 12:59 AM PDT, November 5"),
            CreditSummary(id: "usage", title: "Usage credits", balance: "CA$0", enabled: false),
        ])
        store.codex = UsageSnapshot(windows: [
            UsageWindow(id: "codex", title: "Codex · Weekly", usedPercent: 13, resetsAt: reset),
            UsageWindow(id: "reserve", title: "GPT reserve · Weekly", usedPercent: 0, resetsAt: reset),
        ], plan: "plus", fetchedAt: now, resets: .available(count: 2, nextExpiry: now.addingTimeInterval(16 * 86400), expiryDescription: nil),
        credits: [CreditSummary(id: "codex-credits", title: "Codex usage credits", balance: "0 credits remaining")], manualResets: [
            ManualReset(id: "first", title: "Full reset", expiresAt: now.addingTimeInterval(16 * 86400)),
            ManualReset(id: "second", title: "Full reset", expiresAt: now.addingTimeInterval(23 * 86400)),
        ])
        store.amp = try? AmpUsage.parse("""
        Amp Megawatt Tier: agent usage $0.14 of $20 remaining (0.7%), orb usage 528.6h of 750h a1.small orb hours remaining (70%) - period 2026-10-22 to 2026-11-22
        Individual credits: $0.48 remaining
        Workspace example: $0 remaining
        """, at: now)
        let iso = ISO8601DateFormatter()
        let geminiQuota = """
        {"status":"SUCCESS","command":{"name":"usage","data":{"groups":[
        {"name":"Gemini Models","description":"Gemini-only allowance","buckets":[
        {"id":"gemini-weekly","name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":0.94,"reset_time":"\(iso.string(from: reset))"},
        {"id":"gemini-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":1,"reset_time":"\(iso.string(from: now.addingTimeInterval(5 * 3600)))"}]},
        {"name":"Claude and GPT models","description":"Google-provided partner model allowance","buckets":[
        {"id":"3p-weekly","name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z"},
        {"id":"3p-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z"}]}]}}}
        """
        store.gemini = try? GeminiUsage.decode(Data(geminiQuota.utf8), at: now)
        return store
    }
}

#if AI_BAR_PREVIEW_MACROS
#Preview("Light") {
    UsagePanel(store: UsagePreviewData.store(), refreshOnAppear: false).preferredColorScheme(.light)
}
#Preview("Dark") {
    UsagePanel(store: UsagePreviewData.store(), refreshOnAppear: false).preferredColorScheme(.dark)
}
#Preview("Under 10% left") {
    UsagePanel(store: UsagePreviewData.store(used: 94), refreshOnAppear: false).preferredColorScheme(.light)
}
#Preview("Ahead of pace") {
    UsagePanel(store: UsagePreviewData.store(used: 64, ahead: true), refreshOnAppear: false).preferredColorScheme(.dark)
}

#else
struct UsagePanelPreviews: PreviewProvider {
    @MainActor static var previews: some View {
        Group {
            UsagePanel(store: UsagePreviewData.store(), refreshOnAppear: false).preferredColorScheme(.light).previewDisplayName("Light")
            UsagePanel(store: UsagePreviewData.store(), refreshOnAppear: false).preferredColorScheme(.dark).previewDisplayName("Dark")
            UsagePanel(store: UsagePreviewData.store(used: 94), refreshOnAppear: false).previewDisplayName("Under 10% left")
            UsagePanel(store: UsagePreviewData.store(used: 64, ahead: true), refreshOnAppear: false).preferredColorScheme(.dark).previewDisplayName("Ahead of pace")
        }
    }
}
#endif
