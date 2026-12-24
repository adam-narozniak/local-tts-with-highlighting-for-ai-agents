// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "LocalTTS",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.11.1")
    ],
    targets: [
        .target(name: "ChatGPTAccess", dependencies: ["ReaderCore"]),
        .target(name: "ReaderCore"),
        // The system framework adds an Objective-C category to NSCursor.
        .executableTarget(
            name: "LocalTTS",
            dependencies: [
                "ReaderCore",
                "ChatGPTAccess",
                .product(name: "Sparkle", package: "Sparkle")
            ],
            linkerSettings: [.linkedFramework("JavaRuntimeSupport")]
        ),
        .testTarget(name: "ReaderCoreTests", dependencies: ["ReaderCore"]),
        .testTarget(name: "ChatGPTAccessTests", dependencies: ["ChatGPTAccess", "ReaderCore"]),
        .testTarget(name: "LocalTTSTests", dependencies: ["LocalTTS", "ChatGPTAccess", "ReaderCore"])
    ]
)
