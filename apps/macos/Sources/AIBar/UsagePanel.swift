import AppKit
import SwiftUI
import UsageCore

struct UsagePanel: View {
    @ObservedObject var store: UsageStore
    @AppStorage("showUsedUsage") private var showUsedUsage = false
    @AppStorage("appearanceTheme") private var theme: AppearanceTheme = .glass
    var refreshOnAppear = true
    var themeOverride: AppearanceTheme? = nil

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            VStack(alignment: .leading, spacing: 16) {
                Text("Usage overview")
                    .font(.system(size: 18, weight: .semibold))
                    .padding(.horizontal, 12)
                GlassGroup {
                    HStack(alignment: .top, spacing: 28) {
                        VStack(alignment: .leading, spacing: 16) {
                            ProviderSection(provider: .claude, snapshot: store.claude, error: store.claudeError,
                                            loading: store.claudeLoading, now: context.date, openUsage: store.connectClaude)
                            Divider()
                            ProviderSection(provider: .codex, snapshot: store.codex, error: store.codexError,
                                            loading: store.codexLoading, now: context.date) {
                                NSWorkspace.shared.open(URL(string: "https://chatgpt.com/codex/settings/usage")!)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        VStack(alignment: .leading, spacing: 16) {
                            GeminiUsageSection(snapshot: store.gemini, error: store.geminiError, loading: store.geminiLoading, now: context.date)
                            Divider()
                            AmpUsageSection(snapshot: store.amp, error: store.ampError, loading: store.ampLoading)
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                    .overlay(alignment: .center) {
                        Rectangle().fill(.quaternary).frame(width: 1).padding(.vertical, 6).accessibilityHidden(true)
                    }
                }
                InsightsMessage(insights: UsageInsights.summarize(
                    claude: store.claude, codex: store.codex, at: context.date,
                    claudeUnavailable: store.claudeError != nil, codexUnavailable: store.codexError != nil,
                    amp: store.amp?.usage, ampUnavailable: store.ampError != nil,
                    gemini: store.gemini?.usage, geminiUnavailable: store.geminiError != nil
                ), wideLayout: true)
                Divider()
                footer
            }
            .padding(24)
            .frame(width: 900)
            .monospacedDigit()
            .modifier(GlassSurface(radius: 14, root: true))
        }
        .environment(\.appearanceTheme, themeOverride ?? theme)
        .environment(\.compactUsageLayout, false)
        .environment(\.usageMeterDisplay, showUsedUsage ? .used : .remaining)
        .fixedSize(horizontal: false, vertical: true)
        .task { if refreshOnAppear { store.refreshIfNeeded() } }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if let updated = [store.claude?.fetchedAt, store.codex?.fetchedAt, store.amp?.fetchedAt, store.gemini?.fetchedAt].compactMap({ $0 }).min() {
                (Text("Updated ") + Text(updated, style: .relative) + Text(" ago"))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .help("Last updated \(updated.formatted(date: .abbreviated, time: .shortened))")
                    .accessibilityLabel("Usage last updated")
                    .accessibilityValue(Text(updated, style: .relative))
            }
            Spacer(minLength: 2)
            Menu {
                Picker("Theme", selection: $theme) {
                    ForEach(AppearanceTheme.allCases) { option in
                        Text(option.name).tag(option)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Image(systemName: "paintpalette").accessibilityHidden(true)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .modifier(GlassMenuControl())
            .accessibilityLabel("Choose theme")
            .accessibilityValue((themeOverride ?? theme).name)
            .help("Appearance: \((themeOverride ?? theme).name)")
            Button { HistoryWindowController.shared.show(store: store) } label: {
                Image(systemName: "clock.arrow.circlepath")
            }
            .accessibilityLabel("Open usage history")
            .help("Week-over-week usage history")
            .modifier(GlassControl())
            Button { showUsedUsage.toggle() } label: {
                Image(systemName: "arrow.left.arrow.right")
            }
            .accessibilityLabel(showUsedUsage ? "Show remaining usage" : "Show used usage")
            .accessibilityValue(showUsedUsage ? "Showing used" : "Showing remaining")
            .help(showUsedUsage ? "Switch meters to percentage left" : "Switch meters to percentage used")
            .modifier(GlassControl())
            Button { store.refresh() } label: {
                Image(systemName: "arrow.clockwise")
            }
            .disabled(store.codexLoading && store.claudeLoading && store.ampLoading && store.geminiLoading)
            .accessibilityLabel("Refresh usage")
            .help("Refresh usage")
            .keyboardShortcut("r", modifiers: .command)
            .modifier(GlassControl())
            Menu {
                Picker("Refresh interval", selection: $store.refreshIntervalMinutes) {
                    ForEach([1, 5, 10, 15, 30], id: \.self) { minutes in
                        Text("Every \(minutes) \(minutes == 1 ? "minute" : "minutes")").tag(minutes)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                HStack(spacing: 4) {
                    Text("Auto · \(store.refreshIntervalMinutes)m")
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).accessibilityHidden(true)
                }
                .font(.caption)
            }
            .fixedSize()
            .accessibilityLabel("Automatic refresh interval")
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .modifier(GlassMenuControl())
            .accessibilityLabel("Automatic refresh interval")
            .accessibilityValue("Every \(store.refreshIntervalMinutes) minutes")
            Button("Quit") { store.stop(); NSApp.terminate(nil) }
                .font(.caption)
                .keyboardShortcut("q", modifiers: .command)
                .modifier(GlassControl())
        }
    }
}

struct GlassGroup<Content: View>: View {
    @Environment(\.appearanceTheme) private var theme
    @ViewBuilder var content: () -> Content
    var body: some View {
        #if compiler(>=6.2)
        if theme == .glass, #available(macOS 26, *) {
            GlassEffectContainer(spacing: 0) { content() }
        } else { content() }
        #else
        content()
        #endif
    }
}

struct GlassSurface: ViewModifier {
    @Environment(\.appearanceTheme) private var theme
    let radius: CGFloat
    var root = false
    func body(content: Content) -> some View {
        if theme == .flat {
            content.background(Color(nsColor: root ? .windowBackgroundColor : .controlBackgroundColor), in: RoundedRectangle(cornerRadius: radius))
                .overlay {
                    if !root {
                        RoundedRectangle(cornerRadius: radius).strokeBorder(.primary.opacity(0.1), lineWidth: 1)
                    }
                }
        } else {
            #if compiler(>=6.2)
            if #available(macOS 26, *) {
                content.glassEffect(.regular, in: .rect(cornerRadius: radius))
            } else if root {
                content.background(.regularMaterial, in: RoundedRectangle(cornerRadius: radius))
            } else {
                content.background(.thinMaterial, in: RoundedRectangle(cornerRadius: radius))
            }
            #else
            if root {
                content.background(.regularMaterial, in: RoundedRectangle(cornerRadius: radius))
            } else {
                content.background(.thinMaterial, in: RoundedRectangle(cornerRadius: radius))
            }
            #endif
        }
    }
}

struct GlassControl: ViewModifier {
    func body(content: Content) -> some View {
        content.buttonStyle(CompactGlassButtonStyle())
    }
}

private struct CompactGlassButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.caption)
            .padding(.horizontal, 7)
            .frame(minWidth: 32, minHeight: 32)
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.65 : 1)
            .modifier(ControlGlass())
    }
}

private struct ControlGlass: ViewModifier {
    @Environment(\.appearanceTheme) private var theme
    func body(content: Content) -> some View {
        if theme == .flat {
            content.background(Color(nsColor: .controlBackgroundColor), in: Capsule())
                .overlay { Capsule().strokeBorder(.primary.opacity(0.12), lineWidth: 1) }
        } else {
            #if compiler(>=6.2)
            if #available(macOS 26, *) {
                content.glassEffect(.regular.interactive(), in: .capsule)
            } else {
                content.background(.thinMaterial, in: Capsule())
            }
            #else
            content.background(.thinMaterial, in: Capsule())
            #endif
        }
    }
}

struct GlassMenuControl: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(.horizontal, 9).frame(minHeight: 32).modifier(ControlGlass())
    }
}

struct GlassPill: View {
    @Environment(\.appearanceTheme) private var theme
    let text: String
    private var label: some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
            .padding(.horizontal, 7).padding(.vertical, 3)
    }
    var body: some View {
        if theme == .flat {
            label.background(Color(nsColor: .controlBackgroundColor), in: Capsule())
                .overlay { Capsule().strokeBorder(.primary.opacity(0.1), lineWidth: 1) }
        } else {
            #if compiler(>=6.2)
            if #available(macOS 26, *) {
                label.glassEffect(.regular, in: .capsule)
            } else {
                label.background(.thinMaterial, in: Capsule())
            }
            #else
            label.background(.thinMaterial, in: Capsule())
            #endif
        }
    }
}

private struct CompactUsageLayoutKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var compactUsageLayout: Bool {
        get { self[CompactUsageLayoutKey.self] }
        set { self[CompactUsageLayoutKey.self] = newValue }
    }
}
