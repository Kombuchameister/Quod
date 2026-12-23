// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Quod",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "QuodCore", resources: [.copy("Resources/check.wl"), .copy("Resources/plot.wl"), .copy("Resources/worker.wl"), .copy("Resources/sandbox.sb")]),
        .executableTarget(name: "Quod", dependencies: ["QuodCore"]),
        .executableTarget(name: "quodcheck", dependencies: ["QuodCore"]),
        .testTarget(name: "QuodCoreTests", dependencies: ["QuodCore", "Quod"]),
    ],
    swiftLanguageVersions: [.v5]
)
