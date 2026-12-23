// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AIBar",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "AIBar", targets: ["AIBar"]),
        .executable(name: "PulsarWidget", targets: ["PulsarWidget"]),
    ],
    targets: [
        .target(name: "UsageCore"),
        .executableTarget(name: "AIBar", dependencies: ["UsageCore"], resources: [.process("Resources")]),
        .executableTarget(name: "PulsarWidget", dependencies: ["UsageCore"]),
        .testTarget(name: "UsageCoreTests", dependencies: ["UsageCore"]),
        .testTarget(name: "AIBarTests", dependencies: ["AIBar", "UsageCore"]),
    ],
    swiftLanguageModes: [.v5]
)
