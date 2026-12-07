// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "WallMap",
    platforms: [.macOS(.v14)],
    targets: [
        // Syphon 公式のフレームワーク（scripts/build-syphon.sh でソースから作り直せる）
        .binaryTarget(name: "Syphon", path: "Frameworks/Syphon.xcframework"),
        .executableTarget(
            name: "WallMap",
            dependencies: ["Syphon"],
            path: "Sources/WallMap",
            swiftSettings: [.swiftLanguageMode(.v5)],
            // Syphon.framework を探す場所: swift run では実行ファイルの隣、アプリでは Contents/Frameworks
            linkerSettings: [.unsafeFlags([
                "-Xlinker", "-rpath", "-Xlinker", "@loader_path",
                "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
            ])]
        ),
        .testTarget(
            name: "WallMapTests",
            dependencies: ["WallMap"],
            path: "Tests/WallMapTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
