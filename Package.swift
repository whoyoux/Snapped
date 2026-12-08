// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "whxx_screenshot",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(name: "whxx_screenshot", path: "Sources/whxx_screenshot")
    ],
    swiftLanguageModes: [.v5]
)
