// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Purge",
    defaultLocalization: "de",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "PurgeCore"),
        .executableTarget(name: "Purge", dependencies: ["PurgeCore"]),
        .testTarget(name: "PurgeCoreTests", dependencies: ["PurgeCore"]),
        .testTarget(name: "PurgeAppTests", dependencies: ["Purge", "PurgeCore"]),
    ],
    swiftLanguageModes: [.v5]
)
