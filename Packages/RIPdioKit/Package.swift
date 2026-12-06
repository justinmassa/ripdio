// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RIPdioKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "RIPdioKit", targets: ["RIPdioKit"]),
    ],
    targets: [
        .target(
            name: "RIPdioKit",
            swiftSettings: [.swiftLanguageMode(.v6), .enableUpcomingFeature("StrictConcurrency")]
        ),
        .testTarget(
            name: "RIPdioKitTests",
            dependencies: ["RIPdioKit"],
            resources: [.copy("Fixtures")],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
