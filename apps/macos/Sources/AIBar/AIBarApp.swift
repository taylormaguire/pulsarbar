import AppKit
import SwiftUI
import UsageCore

@main
struct AIBarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = UsageStore.shared
    @AppStorage("insightBadgeEnabled") private var insightBadgeEnabled = true
    @AppStorage("menuBarDisplayMode") private var menuBarMode: MenuBarDisplayMode = .iconOnly

    var body: some Scene {
        MenuBarExtra {
            OverviewPanel(store: store)
        } label: {
            HStack(spacing: 4) {
                if menuBarMode == .dualBars, let bars = store.menuBarDualBars {
                    Image(nsImage: PulsarStatusIcon.dualBarsImage(
                        burst: bars.burstFraction,
                        weekly: bars.weeklyFraction,
                        showBadge: store.menuBarInsightCount > 0 && insightBadgeEnabled
                    ))
                } else {
                    Image(nsImage: PulsarStatusIcon.image(showBadge: store.menuBarInsightCount > 0 && insightBadgeEnabled))
                }
                if let readout = store.menuBarReadout {
                    Text(readout)
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                }
            }
            .accessibilityLabel("PULSARBAR, \(store.menuBarReadout ?? "\(store.menuBarInsightCount) active insights")")
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static weak var shared: AppDelegate?
    private var dashboard: NSWindow?

    static func openMainDashboard() {
        shared?.showDashboard()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.shared = self
        NSApp.setActivationPolicy(.accessory)
        GlobalHotkeyManager.shared.onToggleDashboard = { [weak self] in
            self?.toggleDashboard()
        }
        GlobalHotkeyManager.shared.onToggleHUD = {
            FloatingWidgetController.shared.toggle(store: UsageStore.shared)
        }
        let hotkeyEnabled = UserDefaults.standard.object(forKey: "globalHotkeyEnabled") as? Bool ?? true
        GlobalHotkeyManager.shared.setEnabled(hotkeyEnabled)
        if !UserDefaults.standard.bool(forKey: "hasOpenedAIBar") {
            showDashboard()
            UserDefaults.standard.set(true, forKey: "hasOpenedAIBar")
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showDashboard()
        return false
    }

    /// Handles strictly allowlisted `pulsarbar://` deep-link verbs for Alfred, Shortcuts, Stream Deck, and editor extensions.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            guard url.scheme?.lowercased() == "pulsarbar" else { continue }
            let verb = (url.host ?? url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))).lowercased()
            switch verb {
            case "", "open", "dashboard":
                showDashboard()
            case "hud":
                FloatingWidgetController.shared.toggle(store: UsageStore.shared)
            case "history":
                HistoryWindowController.shared.show(store: UsageStore.shared)
            case "refresh":
                UsageStore.shared.refresh()
            default:
                break
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        GlobalHotkeyManager.shared.unregister()
        UsageStore.shared.stop()
    }

    func toggleDashboard() {
        if let dashboard, dashboard.isVisible {
            dashboard.orderOut(nil)
        } else {
            showDashboard()
        }
    }

    private func showDashboard() {
        if dashboard == nil {
            let host = NSHostingView(rootView: OverviewPanel(store: UsageStore.shared))
            let window = DashboardWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 640), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isMovableByWindowBackground = true
            window.isOpaque = false
            window.backgroundColor = .clear
            window.title = "PULSARBAR"
            window.contentView = host
            window.setContentSize(host.fittingSize)
            window.isReleasedWhenClosed = false
            window.center()
            dashboard = window
        }
        UsageStore.shared.refreshIfNeeded()
        NSApp.activate(ignoringOtherApps: true)
        dashboard?.makeKeyAndOrderFront(nil)
    }
}

@MainActor
final class DashboardWindow: NSWindow {
    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        orderOut(sender)
    }
}


/// A single template image lets NSStatusBar choose its tint for the current menu bar appearance.
@MainActor enum PulsarStatusIcon {
    private static var cache: [Bool: NSImage] = [:]
    static func image(showBadge: Bool = false) -> NSImage {
        if let cached = cache[showBadge] { return cached }
        let source = ProviderAssetBundle.image(named: "pulsar-menu", withExtension: "svg")
            ?? NSImage(systemSymbolName: "sparkle", accessibilityDescription: nil)!
        let image = NSImage(size: NSSize(width: 22, height: 18), flipped: false) { _ in
            source.draw(in: NSRect(x: 0, y: 0, width: 18, height: 18))
            if showBadge {
                NSColor.black.setFill()
                NSBezierPath(ovalIn: NSRect(x: 19, y: 14, width: 3, height: 3)).fill()
            }
            return true
        }
        image.isTemplate = true
        cache[showBadge] = image
        return image
    }

    /// Dual-tier template glyph: top bar = 5h burst window, thin bottom bar = 7d weekly window.
    static func dualBarsImage(burst: Double, weekly: Double, showBadge: Bool = false) -> NSImage {
        let b = min(1, max(0, burst))
        let w = min(1, max(0, weekly))
        let width: CGFloat = showBadge ? 27 : 23
        let image = NSImage(size: NSSize(width: width, height: 18), flipped: false) { _ in
            let barX: CGFloat = 1
            let barW: CGFloat = 20

            // Top bar: 5h session / burst window (5 pt tall)
            let topRect = NSRect(x: barX, y: 9.5, width: barW, height: 5.0)
            let topTrack = NSBezierPath(roundedRect: topRect, xRadius: 1.8, yRadius: 1.8)
            NSColor.black.withAlphaComponent(0.32).setStroke()
            topTrack.lineWidth = 1.0
            topTrack.stroke()
            if b > 0.01 {
                let fillW = max(2.2, (barW - 1.0) * CGFloat(b))
                let fillRect = NSRect(x: barX + 0.5, y: 10.0, width: fillW, height: 4.0)
                NSColor.black.setFill()
                NSBezierPath(roundedRect: fillRect, xRadius: 1.3, yRadius: 1.3).fill()
            }

            // Bottom thin bar: 7d weekly window (3 pt tall)
            let botRect = NSRect(x: barX, y: 4.0, width: barW, height: 3.0)
            let botTrack = NSBezierPath(roundedRect: botRect, xRadius: 1.2, yRadius: 1.2)
            NSColor.black.withAlphaComponent(0.32).setStroke()
            botTrack.lineWidth = 0.85
            botTrack.stroke()
            if w > 0.01 {
                let fillW = max(2.0, (barW - 0.8) * CGFloat(w))
                let fillRect = NSRect(x: barX + 0.4, y: 4.4, width: fillW, height: 2.2)
                NSColor.black.setFill()
                NSBezierPath(roundedRect: fillRect, xRadius: 0.9, yRadius: 0.9).fill()
            }

            if showBadge {
                NSColor.black.setFill()
                NSBezierPath(ovalIn: NSRect(x: 23.5, y: 13.5, width: 3, height: 3)).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
