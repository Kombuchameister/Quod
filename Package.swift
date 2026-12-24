// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Quod",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "QuodCore", resources: [
            .copy("Resources/check.wl"),
            .copy("Resources/plot.wl"),
            .copy("Resources/worker.wl"),
            .copy("Resources/sandbox.sb"),
            .copy("Resources/sandbox_sympy.sb"),
            .copy("Resources/wl_to_sympy.py"),
            .copy("Resources/sympy_check.py"),
            .copy("Resources/sympy_examples.py"),
            .copy("Resources/sympy_plot.py"),
            .copy("Resources/sympy_worker.py"),
            .copy("Resources/sympy-requirements.txt"),
        ]),
        .executableTarget(name: "Quod", dependencies: ["QuodCore"]),
        .executableTarget(name: "quodcheck", dependencies: ["QuodCore"]),
        .testTarget(name: "QuodCoreTests", dependencies: ["QuodCore", "Quod"]),
    ],
    swiftLanguageVersions: [.v5]
)
