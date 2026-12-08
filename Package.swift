// swift-tools-version:6.3
import PackageDescription

let package = Package(
    name: "Snapped",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "Snapped",
            path: "Sources/Snapped",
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
