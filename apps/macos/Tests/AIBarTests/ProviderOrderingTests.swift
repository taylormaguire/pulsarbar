import Foundation
import SwiftUI
import Testing
import UsageCore
@testable import AIBar

@Test @MainActor func providerOrderPersistsAndKeepsAccountsTogether() throws {
    let name = "AIBarTests.order.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let store = UsageStore(historyURL: nil, startServices: false, preferences: defaults)
    let second = TrackedAccount(service: .claude, email: "second@example.invalid")
    store.trackedAccounts.append(second)
    store.moveProvider(.amp, to: .claude)
    #expect(store.providerOrder == [.amp, .claude, .codex, .gemini, .grok])
    #expect(store.accountReadings.map(\.account.service) == [.amp, .claude, .claude, .codex, .gemini, .grok])
    store.moveProvider(.amp, to: .gemini)
    #expect(store.providerOrder[3] == .amp)
    store.moveProvider(.amp, by: -1)
    let reopened = UsageStore(historyURL: nil, startServices: false, preferences: defaults)
    #expect(reopened.providerOrder == store.providerOrder)
    #expect(Set(reopened.providerOrder).count == 5)
}

@Test func savedProviderOrderIgnoresUnknownAndDuplicateValues() {
    #expect(ProviderOrdering.normalized(["amp", "unknown", "amp", "codex"]) == [.amp, .codex, .claude, .gemini, .grok])
}

@Test @MainActor func glassSecondaryTextUsesNearPrimaryContrast() {
    var environment = EnvironmentValues()
    for scheme in [ColorScheme.light, .dark] {
        environment.colorScheme = scheme
        let primary = OverviewColors.text.resolve(in: environment)
        for theme in [AppearanceTheme.glass, .providerColorsGlass] {
            let secondary = OverviewColors.secondaryText(for: theme).resolve(in: environment)
            #expect(secondary.red == primary.red)
            #expect(secondary.green == primary.green)
            #expect(secondary.blue == primary.blue)
            #expect(secondary.opacity > 0.9)
        }
        #expect(OverviewColors.secondaryText(for: .flat).resolve(in: environment) == OverviewColors.muted.resolve(in: environment))
    }
}
