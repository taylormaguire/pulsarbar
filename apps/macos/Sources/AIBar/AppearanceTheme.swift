import AppKit
import SwiftUI

enum AppearanceTheme: String, CaseIterable, Identifiable {
    case glass, flat, providerColors, providerColorsGlass, pulsar, pulsarProviderColors, omarchy, omarchyProviderColors
    var preferredColorScheme: ColorScheme? { usesPulsar || usesOmarchy ? .dark : nil }
    var usesOmarchy: Bool { self == .omarchy || self == .omarchyProviderColors }
    var usesPulsar: Bool { self == .pulsar || self == .pulsarProviderColors }
    var usesGlass: Bool { self == .glass || self == .providerColorsGlass }
    var usesProviderColors: Bool { self == .providerColors || self == .providerColorsGlass || self == .pulsarProviderColors || self == .omarchyProviderColors }
    var id: String { rawValue }
    var name: String {
        switch self {
        case .omarchyProviderColors: return "Omarchy + Spectrum"
        case .omarchy: return "Omarchy"
        case .pulsar: return "Pulsar"
        case .pulsarProviderColors: return "Pulsar + Spectrum"
        case .glass: return "Glass"
        case .flat: return "Flat"
        case .providerColors: return "Spectrum"
        case .providerColorsGlass: return "Spectrum + Glass"
        }
    }
}

private struct AppearanceThemeKey: EnvironmentKey {
    static let defaultValue = AppearanceTheme.glass
}

extension EnvironmentValues {
    var appearanceTheme: AppearanceTheme {
        get { self[AppearanceThemeKey.self] }
        set { self[AppearanceThemeKey.self] = newValue }
    }
}

struct HistoryBackground: ViewModifier {
    var enabled = true
    @Environment(\.appearanceTheme) private var theme
    func body(content: Content) -> some View {
        if !enabled { content }
        else if theme.usesPulsar { content.background(PulsarPalette.canvas) }
        else if !theme.usesGlass { content.background(Color(nsColor: .windowBackgroundColor)) }
        else { content.background(.regularMaterial) }
    }
}

/// Pulsar's optional night-flight palette, matching the marketing site's surface tokens.
enum PulsarPalette {
    static let canvas = Color(red: 5/255, green: 6/255, blue: 10/255)
    static let deck = Color(red: 11/255, green: 14/255, blue: 22/255)
    static let elevated = Color(red: 17/255, green: 21/255, blue: 33/255)
    static let accent = Color(red: 108/255, green: 182/255, blue: 255/255)
}

struct PulsarSky: View {
    var body: some View {
        Canvas { context, size in
            let bounds = CGRect(origin: .zero, size: size)
            for (color, center, radius) in [
                (Color(red: 0.31, green: 0.56, blue: 0.97).opacity(0.2), CGPoint(x: size.width * 0.55, y: size.height * 0.02), size.width * 0.85),
                (Color(red: 0.65, green: 0.55, blue: 0.98).opacity(0.13), CGPoint(x: size.width * 0.95, y: size.height * 0.55), size.width * 0.7),
                (Color(red: 0.85, green: 0.47, blue: 0.34).opacity(0.09), CGPoint(x: size.width * 0.03, y: size.height * 0.35), size.width * 0.55)
            ] {
                context.fill(Path(bounds), with: .radialGradient(Gradient(colors: [color, .clear]), center: center, startRadius: 0, endRadius: radius))
            }
            let center = CGPoint(x: size.width * 0.54, y: size.height * 0.34)
            let baseRadius = min(size.width, size.height) * 0.48
            for (index, multiplier) in [0.42, 0.68, 0.96, 1.28].enumerated() {
                let r = baseRadius * multiplier
                context.stroke(Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)), with: .color(.white.opacity(0.065 - Double(index) * 0.009)), style: StrokeStyle(lineWidth: 0.65, dash: index.isMultiple(of: 2) ? [] : [3, 8]))
            }
            let tints: [Color] = [.white, Color(red: 0.78, green: 0.86, blue: 1), Color(red: 0.89, green: 0.85, blue: 1), Color(red: 1, green: 0.85, blue: 0.78), Color(red: 0.73, green: 0.96, blue: 0.89)]
            for index in 0..<165 {
                let x = CGFloat((index * 137 + 31) % 997) / 997 * size.width
                let y = CGFloat((index * 211 + 67) % 991) / 991 * size.height
                let bright = index.isMultiple(of: 9)
                let diameter: CGFloat = bright ? 2.2 : 0.8 + CGFloat(index % 4) * 0.2
                let tint = tints[index % tints.count]
                if bright {
                    context.fill(Path(ellipseIn: CGRect(x: x - 3, y: y - 3, width: 7, height: 7)), with: .radialGradient(Gradient(colors: [tint.opacity(0.14), .clear]), center: CGPoint(x: x + 0.5, y: y + 0.5), startRadius: 0, endRadius: 3.5))
                }
                context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: diameter, height: diameter)), with: .color(tint.opacity(bright ? 0.7 : 0.18 + Double(index % 5) * 0.07)))
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct PulsarMark: View {
    var size: CGFloat = 24
    var body: some View {
        if let image = ProviderAssetBundle.image(named: "pulsar-mark", withExtension: "svg") {
            Image(nsImage: image).resizable().scaledToFit().frame(width: size, height: size).background(PulsarPalette.canvas, in: Circle()).accessibilityHidden(true)
        }
    }
}

enum OmarchyPalette {
    static let background = Color(red: 0.10, green: 0.11, blue: 0.15)
    static let surface = Color(red: 0.14, green: 0.15, blue: 0.20)
    static let accent = Color(red: 0.48, green: 0.64, blue: 0.97)
}

/// Native text keeps the supplied two-tone wordmark crisp; AppKit's SVG decoder omits SVG text.
struct PulsarBrand: View {
    var size: CGFloat = 32
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        HStack(spacing: size * 9 / 32) {
            if let image = ProviderAssetBundle.image(named: "pulsar-icon", withExtension: "svg") {
                Image(nsImage: image).resizable().scaledToFit().frame(width: size, height: size)
            }
            HStack(spacing: 0) {
                Text("PULSAR").font(.system(size: size * 12.5 / 32, weight: .bold)).foregroundStyle(.primary)
                Text("BAR").font(.system(size: size * 12.5 / 32, weight: .medium))
                    .foregroundStyle(scheme == .dark ? Color(red: 147/255, green: 197/255, blue: 253/255) : Color(red: 29/255, green: 78/255, blue: 216/255))
            }.tracking(size / 20)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("PULSARBAR")
    }
}

/// MenuBarExtra and manually hosted windows do not consistently honor scene colour preferences.
/// Set only the containing window, and release the override for system-adaptive themes.
struct ThemeWindowAppearance: NSViewRepresentable {
    let forceDark: Bool
    func makeNSView(context: Context) -> ThemeAppearanceView {
        let view = ThemeAppearanceView(frame: .zero)
        view.forceDark = forceDark
        return view
    }
    func updateNSView(_ view: ThemeAppearanceView, context: Context) { view.forceDark = forceDark }
}

final class ThemeAppearanceView: NSView {
    var forceDark = false { didSet { applyAppearance() } }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); applyAppearance() }
    private func applyAppearance() {
        guard let window else { return }
        let appearance = forceDark ? NSAppearance(named: .darkAqua) : nil
        if window.appearance?.name != appearance?.name { window.appearance = appearance }
    }
}
