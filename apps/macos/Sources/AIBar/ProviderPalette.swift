import AppKit
import SwiftUI
import UsageCore

/// Command Line Tools do not ship actool. Resolve the bundled color catalog
/// directly when no compiled catalog is present; the catalog is the only color source.
enum ProviderPalette {
    static let claude = load("ClaudeColor")
    static let codex = load("CodexColor")
    static let amp = load("AmpColor")
    static let gemini = load("GeminiColor")
    static let grok = load("GrokColor")

    static func color(for service: HistoryProvider) -> Color {
        switch service {
        case .claude: return claude
        case .codex: return codex
        case .amp: return amp
        case .gemini: return gemini
        case .grok: return grok
        }
    }

    private static let resources = Bundle.main.resourceURL.flatMap { Bundle(url: $0.appendingPathComponent("AIBar_AIBar.bundle")) } ?? Bundle.module

    static func load(_ name: String) -> Color {
        if let compiled = NSColor(named: name, bundle: resources) { return Color(nsColor: compiled) }
        guard let url = resources.url(forResource: "ProviderColors", withExtension: "xcassets")?
            .appendingPathComponent("\(name).colorset/Contents.json"),
              let data = try? Data(contentsOf: url),
              let catalog = try? JSONDecoder().decode(Catalog.self, from: data),
              let light = catalog.colors.first(where: { $0.appearances == nil })?.color.nsColor,
              let dark = catalog.colors.first(where: { $0.appearances?.contains(where: { $0.value == "dark" }) == true })?.color.nsColor else { return .accentColor }
        return Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }

    private struct Catalog: Decodable {
        let colors: [Entry]
        struct Entry: Decodable {
            let appearances: [Appearance]?
            let color: CatalogColor
        }
        struct Appearance: Decodable { let value: String }
        struct CatalogColor: Decodable {
            let components: [String: String]
            var nsColor: NSColor? {
                guard let red = components["red"].flatMap(Double.init),
                      let green = components["green"].flatMap(Double.init),
                      let blue = components["blue"].flatMap(Double.init),
                      let alpha = components["alpha"].flatMap(Double.init) else { return nil }
                return NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
            }
        }
    }
}
