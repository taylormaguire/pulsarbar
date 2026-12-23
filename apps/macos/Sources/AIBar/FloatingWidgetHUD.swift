import AppKit
import SwiftUI
import UsageCore

@MainActor
final class FloatingWidgetController {
    static let shared = FloatingWidgetController()
    private var panel: NSPanel?
    private var moveObserver: NSObjectProtocol?
    private static let frameOriginXKey = "floatingHudOriginX"
    private static let frameOriginYKey = "floatingHudOriginY"

    var isVisible: Bool { panel?.isVisible == true }

    func toggle(store: UsageStore) {
        if isVisible {
            hide()
        } else {
            show(store: store)
        }
    }

    func show(store: UsageStore) {
        let pinned = UserDefaults.standard.object(forKey: "floatingHudAlwaysOnTop") as? Bool ?? true
        if panel == nil {
            let hud = FloatingHUDPanel(
                contentRect: NSRect(x: 0, y: 0, width: 320, height: 220),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            hud.isMovable = true
            hud.isMovableByWindowBackground = true
            hud.isOpaque = false
            hud.backgroundColor = .clear
            hud.hasShadow = true
            hud.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            hud.isReleasedWhenClosed = false
            hud.level = pinned ? .floating : .normal
            let host = NSHostingView(rootView: FloatingWidgetView(
                store: store,
                panelProvider: { [weak hud] in hud },
                onExpand: {
                    AppDelegate.openMainDashboard()
                },
                onClose: { [weak self] in self?.hide() }
            ))
            hud.contentView = host
            hud.setContentSize(host.fittingSize)
            if let x = UserDefaults.standard.object(forKey: Self.frameOriginXKey) as? Double,
               let y = UserDefaults.standard.object(forKey: Self.frameOriginYKey) as? Double {
                hud.setFrameOrigin(NSPoint(x: x, y: y))
            } else if let screen = NSScreen.main?.visibleFrame {
                hud.setFrameOrigin(NSPoint(x: screen.maxX - 340, y: screen.maxY - hud.frame.height - 20))
            }
            moveObserver = NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: hud, queue: .main) { [weak hud] _ in
                MainActor.assumeIsolated {
                    guard let origin = hud?.frame.origin else { return }
                    UserDefaults.standard.set(Double(origin.x), forKey: Self.frameOriginXKey)
                    UserDefaults.standard.set(Double(origin.y), forKey: Self.frameOriginYKey)
                }
            }
            panel = hud
        }
        panel?.level = pinned ? .floating : .normal
        store.refreshIfNeeded()
        panel?.orderFrontRegardless()
    }

    func setAlwaysOnTop(_ pinned: Bool) {
        UserDefaults.standard.set(pinned, forKey: "floatingHudAlwaysOnTop")
        panel?.level = pinned ? .floating : .normal
    }

    func hide() {
        panel?.orderOut(nil)
    }

    static func persistOrigin(_ origin: NSPoint) {
        UserDefaults.standard.set(Double(origin.x), forKey: frameOriginXKey)
        UserDefaults.standard.set(Double(origin.y), forKey: frameOriginYKey)
    }
}

@MainActor
private final class FloatingHUDPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { orderOut(sender) }
}

private typealias HUDState<Value> = SwiftUI.State<Value>

struct FloatingWidgetView: View {
    @ObservedObject var store: UsageStore
    var panelProvider: () -> NSPanel?
    var onExpand: () -> Void
    var onClose: () -> Void
    @AppStorage("showUsedUsage") private var showUsed = true
    @AppStorage("floatingHudAlwaysOnTop") private var alwaysOnTop = true
    @AppStorage("appearanceTheme") private var theme: AppearanceTheme = .flat
    @HUDState private var dragStartMouse: NSPoint?
    @HUDState private var dragStartOrigin: NSPoint?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let widget = store.widgetSnapshot(at: context.date, showUsed: showUsed)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                    Text("PULSARBAR")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .tracking(1.1)
                        .foregroundStyle(.secondary)
                    Button { showUsed.toggle(); store.updateInsightBadge() } label: {
                        Text(showUsed ? "USED" : "LEFT")
                            .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 5).padding(.vertical, 1.5)
                            .background(Color.primary.opacity(0.09), in: Capsule())
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(showUsed ? "Showing % used — click for % remaining" : "Showing % remaining — click for % used")
                    Spacer()
                    Button(action: onExpand) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Open full PULSARBAR dashboard (⌥⌘P)")

                    Button {
                        alwaysOnTop.toggle()
                        FloatingWidgetController.shared.setAlwaysOnTop(alwaysOnTop)
                    } label: {
                        Image(systemName: alwaysOnTop ? "pin.fill" : "pin.slash")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(alwaysOnTop ? Color.accentColor : .secondary)
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(alwaysOnTop ? "Always on top (click to unpin)" : "Click to keep floating above windows")

                    Button { store.refresh() } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Refresh usage")

                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Close desktop widget (⌥⌘W)")
                }

                if widget.rows.isEmpty {
                    Text("Connect a provider in PULSARBAR to see live meters here.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 8)
                } else {
                    VStack(spacing: 7) {
                        ForEach(widget.rows) { row in
                            let displayPct = showUsed ? row.usedPercent : row.remainingPercent
                            let tint = ProviderPalette.color(for: row.provider)
                            let reset = row.resetsAt.map {
                                UsageCountdown.label(until: $0, at: context.date).replacingOccurrences(of: "in ", with: "")
                            }
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 5) {
                                    Circle()
                                        .fill(tint)
                                        .frame(width: 6, height: 6)
                                    Text(row.title)
                                        .font(.system(size: 11, weight: .semibold))
                                        .lineLimit(1)
                                    Text(row.bucketLabel)
                                        .font(.system(size: 9, weight: .medium))
                                        .padding(.horizontal, 4.5).padding(.vertical, 1)
                                        .background(Color.primary.opacity(0.08), in: Capsule())
                                        .foregroundStyle(.secondary)
                                    Spacer(minLength: 4)
                                    if let reset {
                                        Text(reset)
                                            .font(.system(size: 10))
                                            .foregroundStyle(.secondary)
                                    }
                                    Text("\(Int(displayPct.rounded()))%")
                                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                                        .foregroundStyle(row.usedPercent >= 90 ? .orange : .primary)
                                }
                                GeometryReader { geo in
                                    let fraction = min(1, max(0, displayPct / 100))
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(Color.primary.opacity(0.10))
                                        if fraction > 0.005 {
                                            Capsule()
                                                .fill(row.usedPercent >= 95 ? Color.red : tint)
                                                .frame(width: max(4, geo.size.width * CGFloat(fraction)))
                                        }
                                    }
                                }
                                .frame(height: 5)
                            }
                        }
                    }
                }

                let agentTok = widget.effectiveAgents24hTokens
                let agentSess = widget.effectiveAgents24hSessions
                if agentTok > 0 {
                    Divider().opacity(0.3)
                    HStack(spacing: 6) {
                        Text("Local Agents 24h")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        let sessText = agentSess == 1 ? "1 session" : "\(agentSess) sessions"
                        Text("\(sessText) · \(WidgetSnapshot.formatTokens(agentTok)) tok")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(12)
            .frame(width: 320)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { _ in
                        guard let panel = panelProvider() else { return }
                        let mouse = NSEvent.mouseLocation
                        if dragStartMouse == nil || dragStartOrigin == nil {
                            dragStartMouse = mouse
                            dragStartOrigin = panel.frame.origin
                        }
                        if let startMouse = dragStartMouse, let startOrigin = dragStartOrigin {
                            panel.setFrameOrigin(NSPoint(
                                x: startOrigin.x + (mouse.x - startMouse.x),
                                y: startOrigin.y + (mouse.y - startMouse.y)
                            ))
                        }
                    }
                    .onEnded { _ in
                        if let origin = panelProvider()?.frame.origin {
                            FloatingWidgetController.persistOrigin(origin)
                        }
                        dragStartMouse = nil
                        dragStartOrigin = nil
                    }
            )
            .environment(\.appearanceTheme, theme)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}
