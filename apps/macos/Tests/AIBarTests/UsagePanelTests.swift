import AppKit
import SwiftUI
import Testing
import UsageCore
@testable import AIBar

@Test @MainActor func connectedProvidersFitTheCappedOverview() {
    let store = UsageStore(historyURL: nil, startServices: false)
    store.claude = UsageSnapshot(windows: [
        UsageWindow(id: "session", title: "Current session", usedPercent: 0),
        UsageWindow(id: "weekly", title: "Weekly · all models", usedPercent: 64, resetDescription: "Resets Saturday 3:00 AM"),
        UsageWindow(id: "fable", title: "Weekly · Fable", usedPercent: 2, resetDescription: "Resets Saturday 3:00 AM"),
    ], plan: "Max (20x)", resets: .none, credits: [
        CreditSummary(id: "cloud", title: "Cloud session credits", balance: "$250 of $250 left", expiry: "Expires 12:59 AM PDT, November 5"),
        CreditSummary(id: "usage", title: "Usage credits", balance: "CA$0", enabled: false),
    ])
    store.codex = UsageSnapshot(windows: [
        UsageWindow(id: "weekly", title: "Codex · Weekly", usedPercent: 10, resetsAt: Date().addingTimeInterval(86400)),
        UsageWindow(id: "reserve", title: "GPT reserve · Weekly", usedPercent: 0, resetsAt: Date().addingTimeInterval(172800)),
    ], plan: "plus", resets: .available(count: 2, nextExpiry: Date().addingTimeInterval(86400), expiryDescription: nil), credits: [CreditSummary(id: "codex-credits", title: "Codex usage credits", balance: "0 credits remaining")], manualResets: [
        ManualReset(id: "first", title: "Full reset", expiresAt: Date().addingTimeInterval(86400)),
        ManualReset(id: "second", title: "Full reset", expiresAt: Date().addingTimeInterval(172800)),
    ])
    let host = NSHostingView(rootView: OverviewPanel(store: store, maximumHeight: 900))
    let size = host.fittingSize
    #expect(size.width == 760)
    #expect(size.height > 250)
    #expect(size.height <= 1100)
    #expect(host.fittingSize.height > 100)
}

@MainActor private func containsScrollView(_ view: NSView) -> Bool {
    view is NSScrollView || view.subviews.contains(where: containsScrollView)
}

@Test @MainActor func claudeHasAUsableViewportWithoutOpeningAnAccountWindow() {
    let connection = ClaudeConnection()
    connection.prepareWindow()
    #expect(connection.webView.window != nil)
    #expect(connection.webView.window?.isVisible == false)
    #expect(connection.webView.bounds.width >= 500)
    #expect(connection.webView.bounds.height >= 400)
}

@Test @MainActor func dashboardHasNoTitleBarAndStillAcceptsKeyboardInput() {
    let window = DashboardWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 500), styleMask: [.borderless], backing: .buffered, defer: false)
    #expect(!window.styleMask.contains(.titled))
    #expect(window.canBecomeKey)
    window.cancelOperation(nil)
    #expect(!window.isVisible)
}

@Test @MainActor func previewStatesFitAndRenderInBothAppearances() throws {
    for (name, used, ahead, scheme) in [
        ("light", 64.0, false, ColorScheme.light),
        ("dark", 64.0, false, ColorScheme.dark),
        ("low", 94.0, false, ColorScheme.light),
        ("pace", 64.0, true, ColorScheme.dark),
    ] {
        let store = UsagePreviewData.store(used: used, ahead: ahead)
        let view = OverviewPanel(store: store, refreshOnAppear: false).preferredColorScheme(scheme).environment(\.colorScheme, scheme)
        let host = NSHostingView(rootView: view)
        #expect(host.fittingSize.width == 760)
        #expect(host.fittingSize.height <= 1100)
        #expect(host.fittingSize.height > 100)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.nsImage)
        let bitmap = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: FileManager.default.temporaryDirectory.appendingPathComponent("ai-bar-preview-\(name).png"))
    }
}

@Test @MainActor func providerColorAssetsMatchTheSameBrandInBothAppearances() {
    for palette in [ProviderPalette.claude, ProviderPalette.codex, ProviderPalette.amp] {
        var light = EnvironmentValues()
        light.colorScheme = .light
        var dark = EnvironmentValues()
        dark.colorScheme = .dark
        let lightColor = palette.resolve(in: light)
        let darkColor = palette.resolve(in: dark)
        #expect(darkColor == lightColor)
    }
}

@Test @MainActor func roomierLayoutStillFitsWithAllThreeProviders() {
    let store = UsagePreviewData.store()
    if let snapshot = store.claude {
        store.claude = UsageSnapshot(windows: Array(snapshot.windows.prefix(2)), plan: snapshot.plan, fetchedAt: snapshot.fetchedAt,
                                     resets: snapshot.resets, credits: snapshot.credits)
    }
    if let snapshot = store.codex {
        store.codex = UsageSnapshot(windows: Array(snapshot.windows.prefix(1)), plan: snapshot.plan, fetchedAt: snapshot.fetchedAt,
                                    resets: .none, credits: snapshot.credits)
    }
    let host = NSHostingView(rootView: OverviewPanel(store: store, refreshOnAppear: false))
    #expect(host.fittingSize.width == 760)
    #expect(host.fittingSize.height <= 1100)
    #expect(host.fittingSize.height > 100)
}

@Test @MainActor func flatThemeFitsAndRendersInBothAppearances() throws {
    for (name, scheme) in [("light", ColorScheme.light), ("dark", ColorScheme.dark)] {
        let view = OverviewPanel(store: UsagePreviewData.store(), refreshOnAppear: false)
            .environment(\.colorScheme, scheme)
        let host = NSHostingView(rootView: view)
        #expect(host.fittingSize.width == 760)
        #expect(host.fittingSize.height <= 1100)
        #expect(host.fittingSize.height > 100)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.nsImage)
        let bitmap = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: FileManager.default.temporaryDirectory.appendingPathComponent("ai-bar-flat-\(name).png"))
    }
}

@Test @MainActor func allFourProvidersRenderInTheOverviewInBothThemes() throws {
    for theme in AppearanceTheme.allCases {
        UserDefaults.standard.set(theme.rawValue, forKey: "appearanceTheme")
        let store = UsagePreviewData.store()
        #expect(store.gemini?.groups.count == 2)
        let view = OverviewPanel(store: store, refreshOnAppear: false)
        let host = NSHostingView(rootView: view)
        #expect(host.fittingSize.width == 760)
        #expect(host.fittingSize.height <= 1100)
        #expect(host.fittingSize.height > 100)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.nsImage)
        let bitmap = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: FileManager.default.temporaryDirectory.appendingPathComponent("ai-bar-overview-\(theme.rawValue).png"))
    }
}

@Test @MainActor func overviewCapsRowsAndKeepsTwoAccountsInOneService() throws {
    let store = UsagePreviewData.store(ahead: true)
    let extra = TrackedAccount(service: .claude, email: "personal@example.invalid")
    store.trackedAccounts.append(extra)
    store.additionalReadings[extra.id] = AccountReading(account: extra, snapshot: store.claude)
    #expect(store.accountReadings.filter { $0.account.service == .claude }.count == 2)
    for mode in [OverviewLayout.onePage, .tabs] {
        let host = NSHostingView(rootView: OverviewPanel(store: store, refreshOnAppear: false, layoutOverride: mode, maximumHeight: 600))
        #expect(host.fittingSize.width == 760)
        #expect(host.fittingSize.height <= 600)
    }
    for scheme in [ColorScheme.light, .dark] {
        let row = OverviewAccountRow(reading: store.accountReadings.first!, insights: store.accountInsights(at: Date()), now: Date(), showUsed: true, connect: {})
            .frame(width: 736).padding(12).background(OverviewColors.bg).environment(\.colorScheme, scheme).monospacedDigit()
        let image = try #require(ImageRenderer(content: row).nsImage)
        let bitmap = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: FileManager.default.temporaryDirectory.appendingPathComponent("ai-bar-account-\(scheme).png"))
    }
}
