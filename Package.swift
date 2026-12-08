// swift-tools-version:6.3
import PackageDescription

let package = Package(
    name: "whxx_screenshot",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "whxx_screenshot",
            path: "Sources/whxx_screenshot",
            swiftSettings: [
                // App code is UI code: isolate to the main actor by default and opt out explicitly
                // (`nonisolated` / `@concurrent`) for work that must run off the main thread.
                .defaultIsolation(MainActor.self),
                .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
                .enableUpcomingFeature("InferIsolatedConformances"),
            ]
        )
    ]
)
