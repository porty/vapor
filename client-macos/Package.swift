// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "GameDistribution",
    platforms: [.macOS(.v14)],
    targets: [
        // UI-agnostic engine: models, config, API, install/download/extract/launch.
        .target(name: "GDKit"),
        // Native SwiftUI app.
        .executableTarget(name: "GameDistribution", dependencies: ["GDKit"]),
        // Headless smoke harness for the full install+launch loop.
        .executableTarget(name: "gdsmoke", dependencies: ["GDKit"]),
        // Engine tests (download resume / inline-hash verification).
        .testTarget(name: "GDKitTests", dependencies: ["GDKit"]),
    ],
    // The skeleton uses Swift 5 language mode to avoid strict-concurrency churn in the
    // SwiftUI layer; the engine is plain value types + async/await regardless.
    swiftLanguageModes: [.v5]
)
