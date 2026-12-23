import AppKit
import Foundation

// Render the marketing site's vector logo into app icons without introducing a raster dependency.
let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let source = root.appendingPathComponent("Sources/AIBar/Resources/pulsar-icon.svg")
guard let image = NSImage(contentsOf: source) else { fatalError("Pulsar vector logo was not readable") }
let folder = root.appendingPathComponent(".build/Pulsar.iconset")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
func png(_ size: Int, sourceImage: NSImage = image) throws -> Data {
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: size * 4, bitsPerPixel: 32),
          let context = NSGraphicsContext(bitmapImageRep: bitmap) else { fatalError("Could not create icon renderer") }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    sourceImage.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
    NSGraphicsContext.restoreGraphicsState()
    guard let data = bitmap.representation(using: .png, properties: [:]) else { fatalError("Could not encode icon") }
    return data
}
for size in [16, 32, 128, 256, 512] {
    try png(size).write(to: folder.appendingPathComponent("icon_\(size)x\(size).png"))
    try png(size * 2).write(to: folder.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
try png(256).write(to: root.appendingPathComponent("../desktop/app/assets/icon.png"))
try png(1024).write(to: root.appendingPathComponent("Sources/AIBar/Resources/pulsar-icon.png"))
let task = Process(); task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", folder.path, "-o", root.appendingPathComponent("Sources/AIBar/Resources/Pulsar.icns").path]
try task.run(); task.waitUntilExit()
if task.terminationStatus != 0 { fatalError("Icon conversion failed") }

guard let mark = NSImage(contentsOf: root.appendingPathComponent("Sources/AIBar/Resources/pulsar-mark.svg")) else { fatalError("Orbital mark could not be read") }
try png(32, sourceImage: mark).write(to: root.appendingPathComponent("../desktop/app/assets/tray-icon.png"))
