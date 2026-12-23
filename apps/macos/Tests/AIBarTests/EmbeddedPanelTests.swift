import AppKit
import SwiftUI
import Testing
@testable import AIBar

@Test @MainActor func historyAndSettingsFitInsideThePopoverWithoutCreatingWindows() {
    let store = UsagePreviewData.store()
    let previousWindows = Set(NSApplication.shared.windows.map(\.windowNumber))
    for page in [PanelPage.history, .settings] {
        for height in [CGFloat(500), 720] {
            let host = NSHostingView(rootView: OverviewPanel(store: store, refreshOnAppear: false, maximumHeight: height, pageOverride: page))
            #expect(host.fittingSize.width == 760)
            #expect(host.fittingSize.height == min(height, 720))
        }
    }
    #expect(Set(NSApplication.shared.windows.map(\.windowNumber)) == previousWindows)
}

@Test @MainActor func settingsTabsPreserveAllSectionsInsideThePanel() {
    let saved = UserDefaults.standard.object(forKey: "settingsTab")
    defer {
        if let saved { UserDefaults.standard.set(saved, forKey: "settingsTab") }
        else { UserDefaults.standard.removeObject(forKey: "settingsTab") }
    }
    #expect(SettingsTab.allCases.map(\.title) == ["Appearance", "Insights", "Providers"])
    let store = UsagePreviewData.store()
    for tab in SettingsTab.allCases {
        UserDefaults.standard.set(tab.rawValue, forKey: "settingsTab")
        let host = NSHostingView(rootView: UsageSettingsView(store: store, embedded: true).frame(width: 736, height: 440))
        #expect(host.fittingSize.width == 736)
        #expect(host.fittingSize.height == 440)
    }
}

@Test func legacyAccountsSettingsTabOpensProviders() {
    #expect(SettingsTab(rawValue: "accounts") == .providers)
    #expect(SettingsTab.providers.rawValue == "providers")
    #expect(SettingsTab(rawValue: "unknown") == nil)
}

@Test @MainActor func providerSidebarFitsAccountDetailsAtCompactAndNormalWidths() {
    let suite = "PulsarTests.sidebar.\(UUID())"
    guard let defaults = UserDefaults(suiteName: suite) else { Issue.record("Could not create isolated preferences"); return }
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set("providers", forKey: "settingsTab")
    let store = UsagePreviewData.store()
    for provider in store.providerOrder {
        defaults.set(provider.rawValue, forKey: "settingsProvider")
        let host = NSHostingView(rootView: UsageSettingsView(store: store).defaultAppStorage(defaults).frame(height: 580))
        #expect(host.fittingSize.width >= 580)
        #expect(host.fittingSize.width <= 760)
        #expect(host.fittingSize.height == 580)
    }
}
