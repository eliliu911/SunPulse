// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "SunPulse",
    defaultLocalization: "zh-Hans",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "SunPulseKit", targets: ["SunPulseKit"]),
        .library(name: "SunPulseStore", targets: ["SunPulseStore"]),
        .executable(name: "sunpulse-probe", targets: ["sunpulse-probe"]),
        .executable(name: "sunpulsed", targets: ["sunpulsed"]),
        .executable(name: "SunPulseApp", targets: ["SunPulseApp"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0"),
        .package(url: "https://github.com/hummingbird-project/hummingbird.git", from: "2.0.0"),
    ],
    targets: [
        // PVS6 client, data models, varserver parsing, derivation, localized strings. No dependencies.
        .target(
            name: "SunPulseKit",
            resources: [.process("Resources")]
        ),
        // SQLite storage (GRDB): schema, writes, history queries, retention.
        .target(
            name: "SunPulseStore",
            dependencies: ["SunPulseKit", .product(name: "GRDB", package: "GRDB.swift")]
        ),
        // Collector + local API logic (testable). The executable is a thin entry point.
        .target(
            name: "SunPulseDaemon",
            dependencies: ["SunPulseKit", "SunPulseStore",
                           .product(name: "Hummingbird", package: "hummingbird")]
        ),
        // Client for the local sunpulsed API (no UI), shared by the app and tests.
        .target(
            name: "SunPulseClient",
            dependencies: ["SunPulseKit"]
        ),
        // macOS SwiftUI app + menu bar extra. Data from the local API; site settings straight from
        // the shared database (so first-run setup works before sunpulsed can start).
        .executableTarget(
            name: "SunPulseApp",
            dependencies: ["SunPulseClient", "SunPulseKit", "SunPulseStore"],
            resources: [.process("Resources")]
        ),
        .executableTarget(
            name: "sunpulsed",
            dependencies: ["SunPulseDaemon", "SunPulseKit"]
        ),
        // Read-only probe: logs in once, reads livedata / inverters / meters / gateway info,
        // prints a redacted JSON snapshot. Never writes a variable.
        // Stress harness against a mocked PVS6 (URLProtocol); never touches the network.
        .executableTarget(
            name: "sunpulse-stress",
            dependencies: ["SunPulseDaemon", "SunPulseKit", "SunPulseStore",
                           .product(name: "GRDB", package: "GRDB.swift"),
                           .product(name: "Hummingbird", package: "hummingbird")]
        ),
        .executableTarget(
            name: "sunpulse-probe",
            dependencies: ["SunPulseKit"]
        ),
        .testTarget(
            name: "SunPulseKitTests",
            dependencies: ["SunPulseKit"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(
            name: "SunPulseClientTests",
            dependencies: ["SunPulseClient"]
        ),
        .testTarget(
            name: "SunPulseStoreTests",
            dependencies: ["SunPulseStore", .product(name: "GRDB", package: "GRDB.swift")]
        ),
        .testTarget(
            name: "SunPulseDaemonTests",
            dependencies: ["SunPulseDaemon", "SunPulseClient",
                           .product(name: "HummingbirdTesting", package: "hummingbird")]
        ),
    ]
)
