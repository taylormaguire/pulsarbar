import AppKit
import SwiftUI
import Testing
@testable import AIBar

@Test @MainActor func overflowFadesPartialCardsWithoutDimmingTheMiddle() throws {
    for softened in [false, true] {
        let view = Color.red.frame(width: 64, height: 100).mask { ScrollViewportMask(softened: softened) }
        let image = try #require(ImageRenderer(content: view).nsImage)
        let bitmap = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        let center = try #require(bitmap.colorAt(x: 32, y: 50))
        let top = try #require(bitmap.colorAt(x: 32, y: 0))
        let bottom = try #require(bitmap.colorAt(x: 32, y: 99))
        #expect(center.alphaComponent > 0.99)
        #expect(softened ? top.alphaComponent < 0.1 : top.alphaComponent > 0.99)
        #expect(softened ? bottom.alphaComponent < 0.1 : bottom.alphaComponent > 0.99)
    }
}
