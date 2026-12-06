// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "WallMap",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "WallMap",
            path: "Sources/WallMap",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "WallMapTests",
            dependencies: ["WallMap"],
            path: "Tests/WallMapTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
