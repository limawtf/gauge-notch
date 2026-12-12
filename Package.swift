// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "ClaudeNotch",
    platforms: [
        .macOS(.v13)
    ],
    dependencies: [
        .package(path: "Vendor/DynamicNotchKit")
    ],
    targets: [
        .executableTarget(
            name: "ClaudeNotch",
            dependencies: [
                .product(name: "DynamicNotchKit", package: "DynamicNotchKit")
            ],
            path: "Sources/ClaudeNotch",
            resources: [
                .copy("Resources/ProviderIcons")
            ]
        ),
        .testTarget(
            name: "ClaudeNotchTests",
            dependencies: ["ClaudeNotch"],
            path: "Tests/ClaudeNotchTests"
        )
    ]
)
