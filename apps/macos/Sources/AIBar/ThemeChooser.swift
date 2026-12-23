import AppKit
import SwiftUI

/// A miniature of the same surfaces and provider accents used by the dashboard.
struct ThemePreview: View {
    let theme: AppearanceTheme
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        GeometryReader { geometry in
            ZStack {
                if theme.usesOmarchy { OmarchyPalette.background }
                else if theme.usesPulsar {
                    LinearGradient(colors: [PulsarPalette.elevated, PulsarPalette.canvas], startPoint: .topLeading, endPoint: .bottomTrailing)
                } else if theme.usesGlass { Rectangle().fill(.regularMaterial) }
                else { OverviewColors.bg }
                Canvas { context, size in
                    let unit = size.width / 180
                    if theme.usesPulsar {
                        for index in 0..<16 {
                            let x = CGFloat((index * 137 + 31) % 997) / 997 * size.width
                            let y = CGFloat((index * 211 + 67) % 991) / 991 * size.height
                            context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: unit, height: unit)), with: .color(.white.opacity(0.55)))
                        }
                    }
                    let accents: [Color] = [ProviderPalette.claude, ProviderPalette.codex, ProviderPalette.gemini]
                    for index in 0..<3 {
                        let y = size.height * (0.12 + Double(index) * 0.27)
                        let height = size.height * 0.21
                        let left = CGRect(x: size.width * 0.06, y: y, width: size.width * 0.33, height: height)
                        let right = CGRect(x: size.width * 0.43, y: y, width: size.width * 0.51, height: height)
                        let base = theme.usesOmarchy ? OmarchyPalette.surface : theme.usesPulsar ? PulsarPalette.elevated : OverviewColors.card
                        for rect in [left, right] {
                            context.fill(Path(roundedRect: rect, cornerRadius: 3 * unit), with: .color(base.opacity(theme.usesGlass ? 0.6 : 0.95)))
                        }
                        if theme.usesProviderColors {
                            let tint: GraphicsContext.Shading = theme == .pulsarProviderColors
                                ? .linearGradient(Gradient(colors: [accents[index].opacity(0.38), accents[index].opacity(0.13)]), startPoint: CGPoint(x: left.minX, y: left.minY), endPoint: CGPoint(x: left.maxX, y: left.maxY))
                                : .color(accents[index].opacity(0.27))
                            context.fill(Path(roundedRect: left, cornerRadius: 3 * unit), with: tint)
                        }
                        if theme.usesGlass {
                            context.stroke(Path(roundedRect: left, cornerRadius: 3 * unit), with: .color(.white.opacity(0.3)), lineWidth: 0.7 * unit)
                            context.stroke(Path(roundedRect: right, cornerRadius: 3 * unit), with: .color(.white.opacity(0.3)), lineWidth: 0.7 * unit)
                        }
                        context.fill(Path(roundedRect: CGRect(x: left.minX + 5 * unit, y: y + height * 0.3, width: left.width * 0.65, height: height * 0.12), cornerRadius: unit), with: .color(OverviewColors.text.opacity(0.5)))
                        let track = CGRect(x: right.minX + 5 * unit, y: y + height * 0.45, width: right.width - 10 * unit, height: height * 0.15)
                        context.fill(Path(roundedRect: track, cornerRadius: unit), with: .color(OverviewColors.track))
                        context.fill(Path(roundedRect: CGRect(x: track.minX, y: track.minY, width: track.width * [0.68, 0.36, 0.82][index], height: track.height), cornerRadius: unit), with: .color(accents[index]))
                    }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .environment(\.colorScheme, (theme.usesPulsar || theme.usesOmarchy) ? .dark : scheme)
        .accessibilityHidden(true)
    }
    @MainActor private static var menuImageCache: [String: NSImage] = [:]
    @MainActor static func menuImage(for theme: AppearanceTheme, colorScheme: ColorScheme) -> NSImage {
        let key = "\(theme.rawValue)-\(colorScheme == .dark ? "dark" : "light")"
        if let cached = menuImageCache[key] { return cached }
        let renderer = ImageRenderer(content: ThemePreview(theme: theme).frame(width: 44, height: 26).environment(\.colorScheme, colorScheme))
        renderer.scale = 2
        let image = renderer.nsImage ?? NSImage(size: NSSize(width: 44, height: 26))
        image.size = NSSize(width: 44, height: 26)
        menuImageCache[key] = image
        return image
    }
}

struct ThemeChooser: View {
    @Binding var selection: AppearanceTheme
    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 10) {
            ForEach(AppearanceTheme.allCases) { option in
                Button { selection = option } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        ThemePreview(theme: option).frame(height: 68).clipShape(RoundedRectangle(cornerRadius: 8))
                        HStack(spacing: 6) {
                            Text(option.name).font(.system(size: 12, weight: .medium)).lineLimit(2).frame(height: 30, alignment: .leading)
                            Spacer(minLength: 0)
                            Image(systemName: selection == option ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(selection == option ? Color.accentColor : .secondary)
                        }
                    }
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
                    .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(selection == option ? Color.accentColor : Color.primary.opacity(0.1), lineWidth: selection == option ? 2 : 1) }
                    .contentShape(RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(option.name)
                .accessibilityAddTraits(selection == option ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Theme")
    }
}
