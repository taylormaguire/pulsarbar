import AppKit
import SwiftUI
import Testing
import UsageCore
@testable import AIBar

@Test @MainActor func corruptHistoryIsPreservedInsteadOfOverwritten() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let bytes = Data("old history that cannot be read".utf8)
    try bytes.write(to: url)
    let history = UsageHistoryStore(url: url)
    #expect(history.error != nil)
    history.record(.amp, snapshot: UsageSnapshot(windows: []))
    #expect(try Data(contentsOf: url) == bytes)
}

@Test @MainActor func historyViewRendersReportedWeeksInLightAndDark() throws {
    let store = UsageStore(historyURL: nil, startServices: false)
    let now = Date()
    let weeks = HistoryCalendar.weeks(at: now)
    for (index, week) in weeks.enumerated() {
        store.history.record(AmpWeekReport(start: week.start, end: min(week.end, now), retrievedAt: now,
                                           recordedCostUSD: Double(index) + 0.25, tokens: Int64(index + 1) * 1_000_000,
                                           includedOrbHours: Double(index * 5), orbRuntimeHours: Double(index)))
    }
    for (name, scheme) in [("light", ColorScheme.light), ("dark", ColorScheme.dark)] {
        let view = UsageHistoryView(store: store, history: store.history, dateOverride: now)
            .frame(width: 820, height: 700).environment(\.colorScheme, scheme)
        let host = NSHostingView(rootView: view)
        #expect(host.fittingSize.width == 820)
        #expect(host.fittingSize.height == 700)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.nsImage)
        let bitmap = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: FileManager.default.temporaryDirectory.appendingPathComponent("ai-bar-history-\(name).png"))
    }
}

@Test @MainActor func historyViewRendersBurnCurveAndFlushesAsyncStore() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("usage-history.json")
    let store = UsageStore(historyURL: url, startServices: false)
    let now = Date()
    let weeks = HistoryCalendar.weeks(at: now, count: 12)
    let w0 = weeks[0].start
    store.history.record(.claude, snapshot: UsageSnapshot(windows: [UsageWindow(id: "weekly", title: "All models · Weekly", usedPercent: 72)], fetchedAt: w0.addingTimeInterval(600)))
    store.history.record(.claude, snapshot: UsageSnapshot(windows: [UsageWindow(id: "weekly", title: "All models · Weekly", usedPercent: 12)], fetchedAt: w0.addingTimeInterval(3600)))
    store.history.record(.claude, snapshot: UsageSnapshot(windows: [UsageWindow(id: "weekly", title: "All models · Weekly", usedPercent: 54)], fetchedAt: w0.addingTimeInterval(7200)))
    store.history.flush(wait: true)
    let reloaded = UsageHistoryStore(url: url)
    #expect(reloaded.archive.samples.count == 3)
    let view = UsageHistoryView(store: store, history: store.history, dateOverride: now, initialTab: .provider(.claude))
        .frame(width: 820, height: 700)
    let renderer = ImageRenderer(content: view)
    #expect(renderer.nsImage != nil)
}
