import AppKit
import SwiftUI
import Testing
import UsageCore
@testable import AIBar

@Test @MainActor func providerThemeTintsOnlyTheAccountColumnInBothAppearances() throws {
    let defaults = UserDefaults.standard
    let saved = defaults.object(forKey: "appearanceTheme")
    defer {
        if let saved { defaults.set(saved, forKey: "appearanceTheme") }
        else { defaults.removeObject(forKey: "appearanceTheme") }
    }
    #expect(AppearanceTheme.allCases.map(\.name) == ["Glass", "Flat", "Spectrum", "Spectrum + Glass", "Pulsar", "Pulsar + Spectrum", "Omarchy", "Omarchy + Spectrum"])
    let store = UsagePreviewData.store()
    for scheme in [ColorScheme.light, .dark] {
        for reading in store.accountReadings {
            func render(_ theme: AppearanceTheme) throws -> NSBitmapImageRep {
                defaults.set(theme.rawValue, forKey: "appearanceTheme")
                let view = OverviewAccountRow(reading: reading, insights: [], now: store.now, showUsed: true, connect: {})
                    .frame(width: 736).padding(12).background(OverviewColors.bg).environment(\.colorScheme, scheme)
                let image = try #require(ImageRenderer(content: view).nsImage)
                return try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
            }
            let flat = try render(.flat)
            let colored = try render(.providerColors)
            #expect(flat.pixelsHigh == colored.pixelsHigh)
            #expect(flat.colorAt(x: 24, y: 24) != colored.colorAt(x: 24, y: 24))
            #expect(flat.colorAt(x: 330, y: 24) == colored.colorAt(x: 330, y: 24))
        }
    }
}

@Test func glassAndProviderColorOptionsComposeIndependently() {
    #expect(AppearanceTheme.providerColorsGlass.usesGlass)
    #expect(AppearanceTheme.providerColorsGlass.usesProviderColors)
    #expect(AppearanceTheme.glass.usesGlass && !AppearanceTheme.glass.usesProviderColors)
    #expect(!AppearanceTheme.providerColors.usesGlass && AppearanceTheme.providerColors.usesProviderColors)
    #expect(!AppearanceTheme.flat.usesGlass && !AppearanceTheme.flat.usesProviderColors)
    #expect(AppearanceTheme(rawValue: "providerColorsGlass") == .providerColorsGlass)
}

@Test func pulsarIsAnIndependentPersistableNightTheme() {
    #expect(AppearanceTheme(rawValue: "pulsar") == .pulsar)
    #expect(!AppearanceTheme.pulsar.usesGlass)
    #expect(!AppearanceTheme.pulsar.usesProviderColors)
    #expect(AppearanceTheme.pulsarProviderColors.usesPulsar)
    #expect(AppearanceTheme.pulsarProviderColors.usesProviderColors)
    #expect(!AppearanceTheme.pulsarProviderColors.usesGlass)
}

@Test @MainActor func pulsarRendersTheCappedDashboardWithGrokInLightSystemAppearance() throws {
    let defaults = UserDefaults.standard, saved = UserDefaults.standard.object(forKey: "appearanceTheme")
    defer { if let saved { defaults.set(saved, forKey: "appearanceTheme") } else { defaults.removeObject(forKey: "appearanceTheme") } }
    defaults.set("pulsar", forKey: "appearanceTheme")
    let store = UsagePreviewData.store()
    let account = TrackedAccount.primary(.grok)
    store.additionalReadings[account.id] = AccountReading(account: account, snapshot: UsageSnapshot(windows: [UsageWindow(id: "grok-weekly", title: "Grok · Weekly", usedPercent: 38, resetsAt: store.now.addingTimeInterval(4 * 86400))], plan: "SuperGrok", credits: [CreditSummary(id: "grok-credits", title: "Extra Usage Credits", balance: "$24.50")]))
    let row = OverviewAccountRow(reading: try #require(store.additionalReadings[account.id]), insights: [], now: store.now, showUsed: true, connect: {})
        .frame(width: 736).foregroundStyle(OverviewColors.text).padding(12).modifier(OverviewBox(root: true)).environment(\.colorScheme, .dark)
    let rowRenderer = ImageRenderer(content: row); rowRenderer.scale = 2
    let rowImage = try #require(rowRenderer.nsImage)
    let rowBitmap = try #require(rowImage.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
    try #require(rowBitmap.representation(using: .png, properties: [:])).write(to: FileManager.default.temporaryDirectory.appendingPathComponent("ai-bar-pulsar-grok.png"))
    let view = OverviewPanel(store: store, refreshOnAppear: false, maximumHeight: 900).environment(\.colorScheme, .light)
    let renderer = ImageRenderer(content: view); renderer.scale = 2
    let image = try #require(renderer.nsImage)
    let bitmap = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
    #expect(bitmap.pixelsWide == 1520)
    #expect(bitmap.pixelsHigh <= 1800)
    let pixel = try #require(bitmap.colorAt(x: 10, y: 150)?.usingColorSpace(.sRGB))
    func linear(_ value: CGFloat) -> Double {
        let c = Double(value)
        return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }
    let luminance = 0.2126 * linear(pixel.redComponent) + 0.7152 * linear(pixel.greenComponent) + 0.0722 * linear(pixel.blueComponent)
    #expect(luminance < 0.04)
    try #require(bitmap.representation(using: .png, properties: [:])).write(to: FileManager.default.temporaryDirectory.appendingPathComponent("ai-bar-pulsar.png"))
}

@Test @MainActor func pulsarProviderColorsTintTheIdentityCardAndPreserveTheMeterSurface() throws {
    let defaults = UserDefaults.standard, saved = UserDefaults.standard.object(forKey: "appearanceTheme")
    defer { if let saved { defaults.set(saved, forKey: "appearanceTheme") } else { defaults.removeObject(forKey: "appearanceTheme") } }
    let store = UsagePreviewData.store()
    let reading = try #require(store.accountReadings.first)
    func render(_ theme: AppearanceTheme) throws -> NSBitmapImageRep {
        defaults.set(theme.rawValue, forKey: "appearanceTheme")
        let view = OverviewAccountRow(reading: reading, insights: [], now: store.now, showUsed: true, connect: {})
            .frame(width: 736).padding(12).background(PulsarPalette.canvas).environment(\.colorScheme, .dark)
        let image = try #require(ImageRenderer(content: view).nsImage)
        return try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
    }
    let plain = try render(.pulsar), colored = try render(.pulsarProviderColors)
    #expect(plain.colorAt(x: 24, y: 24) != colored.colorAt(x: 24, y: 24))
    #expect(plain.colorAt(x: 330, y: 24) == colored.colorAt(x: 330, y: 24))
    #expect(plain.pixelsHigh == colored.pixelsHigh)
}

@Test @MainActor func pulsarBrandAssetsIncludeTheMenuMarkAndAppIcon() throws {
    for file in ["pulsar-mark.svg", "pulsar-menu.svg", "Pulsar.icns"] {
        let url = try #require(ProviderAssetBundle.bundle.url(forResource: file, withExtension: nil))
        let image = try #require(NSImage(contentsOf: url))
        #expect(image.size.width > 0 && image.size.height > 0)
    }
}

@Test func adaptiveThemesReleaseTheWindowAppearanceOverride() {
    for theme in [AppearanceTheme.flat, .glass, .providerColors, .providerColorsGlass] {
        #expect(theme.preferredColorScheme == nil)
    }
    for theme in [AppearanceTheme.pulsar, .pulsarProviderColors, .omarchy, .omarchyProviderColors] {
        #expect(theme.preferredColorScheme == .dark)
    }
}

@Test func omarchySpectrumCombinesSystemPaletteAndProviderTints() {
    #expect(AppearanceTheme.omarchyProviderColors.usesOmarchy)
    #expect(AppearanceTheme.omarchyProviderColors.usesProviderColors)
    #expect(!AppearanceTheme.omarchyProviderColors.usesPulsar)
    #expect(!AppearanceTheme.omarchy.usesProviderColors)
}

@Test @MainActor func nativeWordmarkRendersTextInBothAppearances() throws {
    for scheme in [ColorScheme.light, .dark] {
        let view = PulsarBrand().frame(width: 180, height: 44).background(scheme == .dark ? Color.black : Color.white).environment(\.colorScheme, scheme)
        let image = try #require(ImageRenderer(content: view).nsImage)
        let bitmap = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        let foregroundPixels = (55..<170).reduce(0) { total, x in
            total + (10..<34).filter { y in
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
                let brightness = (color.redComponent + color.greenComponent + color.blueComponent) / 3
                return scheme == .dark ? brightness > 0.4 : brightness < 0.6
            }.count
        }
        #expect(foregroundPixels > 100)
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: FileManager.default.temporaryDirectory.appendingPathComponent("pulsarbar-wordmark-\(scheme == .dark ? "dark" : "light").png"))
    }
}

@Test @MainActor func darkThemeWordmarkStaysReadableUnderALightHost() throws {
    let suite = "PulsarTests.dark-host.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(false, forKey: "showInsights")
    let store = UsagePreviewData.store()
    for theme in [AppearanceTheme.pulsar, .pulsarProviderColors, .omarchy, .omarchyProviderColors] {
        defaults.set(theme.rawValue, forKey: "appearanceTheme")
        let view = OverviewPanel(store: store, refreshOnAppear: false, maximumHeight: 600)
            .defaultAppStorage(defaults).environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        let image = try #require(renderer.nsImage)
        let bitmap = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        let lightInk = (68..<134).reduce(0) { count, x in
            count + (24..<45).filter { y in
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
                return (color.redComponent + color.greenComponent + color.blueComponent) / 3 > 0.65
            }.count
        }
        #expect(lightInk > 60, "\(theme.name) must draw a readable light wordmark even when the host is light")
    }
}

@Test @MainActor func themeWindowAppearanceReturnsToSystemWhenDarkThemeIsDisabled() {
    let appAppearance = NSApplication.shared.appearance?.name
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 40, height: 40), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let bridge = ThemeAppearanceView(frame: .zero)
    bridge.forceDark = true
    window.contentView = bridge
    #expect(window.appearance?.name == .darkAqua)
    bridge.forceDark = false
    #expect(window.appearance == nil)
    bridge.forceDark = true
    #expect(window.appearance?.name == .darkAqua)
    #expect(NSApplication.shared.appearance?.name == appAppearance)
}
