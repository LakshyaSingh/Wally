// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Wally",
    platforms: [.macOS(.v14)],
    dependencies: [
        // In-app updates. Pinned: a new version is something to test, not to pick up by accident.
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.1")
    ],
    targets: [
        .executableTarget(
            name: "Wally",
            dependencies: [.product(name: "Sparkle", package: "Sparkle")],
            path: "Sources/Wally"
        )
    ]
)
