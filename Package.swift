// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Atmos",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "OSBridge"),
        .target(name: "AtmosCore", dependencies: ["OSBridge"]),
        .executableTarget(name: "Atmos", dependencies: ["AtmosCore"]),
        .testTarget(
            name: "AtmosCoreTests",
            dependencies: ["AtmosCore"],
            // Command Line Tools だけの環境では、SwiftPM が Swift Testing のマクロの場所を渡さず、
            // ビルドに失敗することがある。
            swiftSettings: [
                .unsafeFlags([
                    "-plugin-path", "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing",
                ])
            ]),
    ],
    swiftLanguageModes: [.v6]
)
