// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Tocsin",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "TocsinCore", targets: ["TocsinCore"]),
        .executable(name: "tocsin-hook", targets: ["tocsin-hook"]),
        .executable(name: "Tocsin", targets: ["Tocsin"]),
    ],
    targets: [
        // Platform-neutral engine: Foundation only, no AppKit or SwiftUI.
        .target(name: "TocsinCore"),

        // CLI called by Claude Code hooks.
        .executableTarget(name: "tocsin-hook", dependencies: ["TocsinCore"]),

        // macOS app (banners, main window, settings).
        .executableTarget(name: "Tocsin", dependencies: ["TocsinCore"]),

        // Classifier timings for scripts/bench_inspect.py; not shipped.
        .executableTarget(name: "tocsin-bench", dependencies: ["TocsinCore"]),

        // Journal writers run as separate processes by the concurrency test; not shipped.
        .executableTarget(name: "tocsin-stress", dependencies: ["TocsinCore"]),

        // Foundation for tests without the missing CLT overlay (see TestSupport.swift).
        .target(name: "TocsinTestSupport", path: "Tests/TocsinTestSupport"),

        .testTarget(name: "TocsinCoreTests", dependencies: ["TocsinCore", "TocsinTestSupport"]),
    ]
)
