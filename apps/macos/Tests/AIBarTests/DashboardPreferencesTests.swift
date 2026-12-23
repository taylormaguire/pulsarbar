import AppKit
import SwiftUI
import Testing
import UsageCore
@testable import AIBar

@Test @MainActor func hidingInsightsReclaimsSpaceAndKeepsPaceInsightsAvailable() throws {
    let defaults = UserDefaults.standard
    let keys = ["showInsights", "insightsPlacement", "overviewLayout"]
    let saved = keys.map { defaults.object(forKey: $0) }
    defer { for (key, value) in zip(keys, saved) { if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) } } }
    defaults.set("onePage", forKey: "overviewLayout")
    let store = UsageStore(historyURL: nil, startServices: false)
    store.trackedAccounts = [.primary(.claude)]
    store.claude = UsageSnapshot(windows: [UsageWindow(id: "weekly", title: "Weekly", usedPercent: 90, resetsAt: store.now.addingTimeInterval(4 * 86400))])
    func height(show: Bool, placement: InsightsPlacement) -> CGFloat {
        defaults.set(show, forKey: "showInsights")
        defaults.set(placement.rawValue, forKey: "insightsPlacement")
        return NSHostingView(rootView: OverviewPanel(store: store, refreshOnAppear: false, maximumHeight: 900)).fittingSize.height
    }
    let top = height(show: true, placement: .top)
    let bottom = height(show: true, placement: .bottom)
    let hidden = height(show: false, placement: .bottom)
    #expect(abs(top - bottom) < 2)
    #expect(hidden < top)
    #expect(!store.accountInsights(at: store.now).isEmpty)
    #expect(defaults.string(forKey: "insightsPlacement") == "bottom")
}

@Test @MainActor func providerVisibilityKeepsConnectedAndPreviouslyConnectedProviders() {
    let store = UsageStore(historyURL: nil, startServices: false)
    #expect(store.overviewProviders().isEmpty)
    store.codex = UsageSnapshot(windows: [UsageWindow(id: "weekly", title: "Weekly", usedPercent: 10)])
    store.codexError = "Offline"
    let extra = TrackedAccount(service: .claude, email: "not-signed-in@example.invalid")
    store.trackedAccounts.append(extra)
    #expect(store.overviewProviders() == [.claude, .codex])
    store.history.record(.grok, snapshot: UsageSnapshot(windows: [UsageWindow(id: "weekly", title: "Weekly", usedPercent: 20)]), accountID: TrackedAccount.primary(.grok).id)
    #expect(store.overviewProviders() == [.claude, .codex, .grok])
    #expect(store.trackedAccounts.contains { $0.service == .claude })
}

@Test @MainActor func allVisualThemePreviewsProduceUsableMenuImages() throws {
    for theme in AppearanceTheme.allCases {
        let image = ThemePreview.menuImage(for: theme, colorScheme: .dark)
        #expect(image.size.width == 44 && image.size.height == 26)
        #expect(image.tiffRepresentation != nil)
    }
    let view = ThemeChooser(selection: .constant(.pulsarProviderColors))
        .frame(width: 650, height: 370).padding(14).background(PulsarPalette.canvas).environment(\.colorScheme, .dark)
    let renderer = ImageRenderer(content: view); renderer.scale = 2
    let image = try #require(renderer.nsImage)
    let bitmap = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
    try #require(bitmap.representation(using: .png, properties: [:])).write(to: FileManager.default.temporaryDirectory.appendingPathComponent("pulsar-theme-chooser.png"))
}


@Test @MainActor func menuThemePreviewsMatchLightAndDarkAppearances() throws {
    func brightness(_ theme: AppearanceTheme, _ scheme: ColorScheme) throws -> Double {
        let image = ThemePreview.menuImage(for: theme, colorScheme: scheme)
        let bitmap = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        // Sample a card surface, away from its text and meter, including glass previews.
        let pixel = try #require(bitmap.colorAt(x: 50, y: 9)?.usingColorSpace(.sRGB))
        return Double(pixel.redComponent + pixel.greenComponent + pixel.blueComponent) / 3
    }
    for theme in AppearanceTheme.allCases where !theme.usesPulsar && !theme.usesOmarchy {
        let light = try brightness(theme, .light)
        let dark = try brightness(theme, .dark)
        #expect(light > dark + 0.3)
    }
    for theme in AppearanceTheme.allCases where theme.usesPulsar {
        #expect(try brightness(theme, .light) == brightness(theme, .dark))
    }
}

@Test @MainActor func providerActivationPersistsAndIgnoresLegacyHidePreferences() throws {
    let suite = "PulsarTests.activation.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(false, forKey: "hideUnconnectedProviders")
    let store = UsageStore(historyURL: nil, startServices: false, preferences: defaults)
    #expect(store.overviewProviders().isEmpty)
    store.activateProvider(.grok)
    #expect(store.overviewProviders() == [.grok])
    let reopened = UsageStore(historyURL: nil, startServices: false, preferences: defaults)
    #expect(reopened.overviewProviders() == [.grok])
    #expect(reopened.activeProviders == [.grok])
}

@Test @MainActor func statusBarLogoAndBadgeUseSystemTemplateTinting() {
    for badge in [false, true] {
        let image = PulsarStatusIcon.image(showBadge: badge)
        #expect(image.isTemplate)
        #expect(image.size == NSSize(width: 22, height: 18))
        #expect(image.tiffRepresentation != nil)
    }
}

@Test func humanReadableDatesHandleDaysHoursAndOverdueResets() {
    let now = Date(timeIntervalSince1970: 100000)
    #expect(UsageDateText.timeLeft(now.addingTimeInterval(5 * 86400), at: now) == "5 days left")
    #expect(UsageDateText.timeLeft(now.addingTimeInterval(3600), at: now) == "1 hour left")
    #expect(UsageDateText.timeLeft(now.addingTimeInterval(60), at: now) == "1 minute left")
    #expect(UsageDateText.timeLeft(now.addingTimeInterval(-1), at: now) == "Due now")
}

@Test func subscriptionRenewalDatesRoundTripAndOldAccountsRemainCompatible() throws {
    var account = TrackedAccount.primary(.claude)
    let original = try JSONEncoder().encode(account)
    #expect(try JSONDecoder().decode(TrackedAccount.self, from: original).subscriptionRenewalDate == nil)
    account.subscriptionRenewalDate = Date(timeIntervalSince1970: 1800000000)
    let restored = try JSONDecoder().decode(TrackedAccount.self, from: JSONEncoder().encode(account))
    #expect(restored.subscriptionRenewalDate == account.subscriptionRenewalDate)
    #expect(restored.id == account.id)
}

@Test func subscriptionRenewalRepeatsMonthlyAndUsesConfirmedServiceDatesFirst() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
    func date(_ year: Int, _ month: Int, _ day: Int) throws -> Date {
        try #require(calendar.date(from: DateComponents(year: year, month: month, day: day)))
    }
    var account = TrackedAccount.primary(.claude)
    account.subscriptionRenewalDate = try date(2026, 1, 31)
    #expect(account.renewalDate(at: try date(2027, 2, 3), calendar: calendar) == (try date(2027, 2, 28)))
    #expect(account.renewalDate(at: try date(2028, 2, 3), calendar: calendar) == (try date(2028, 2, 29)))
    #expect(account.renewalDate(at: try date(2027, 3, 3), calendar: calendar) == (try date(2027, 3, 31)))
    account.reportedSubscriptionRenewalDate = try date(2027, 1, 12)
    #expect(account.renewalDate(at: try date(2026, 12, 7), calendar: calendar) == (try date(2027, 1, 12)))
    #expect(account.renewalDate(at: try date(2027, 1, 13), calendar: calendar) == (try date(2027, 1, 31)))
    account.subscriptionRenewalDate = try date(2026, 1, 12)
    #expect(account.renewalDate(at: try date(2026, 12, 20), calendar: calendar) == (try date(2027, 1, 12)))
    account.subscriptionRenewalDate = nil
    #expect(account.renewalDate(at: try date(2027, 1, 13), calendar: calendar) == nil)
    #expect(SubscriptionRenewal.reportedDate("2027-02-30") == nil)
}
