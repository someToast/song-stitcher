// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SongStitcher",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "SongStitcherCore", targets: ["SongStitcherCore"]),
        .executable(name: "stitch", targets: ["stitch"]),
    ],
    targets: [
        .target(name: "SongStitcherCore"),
        .executableTarget(name: "stitch", dependencies: ["SongStitcherCore"]),
        .testTarget(name: "SongStitcherCoreTests", dependencies: ["SongStitcherCore"]),
    ]
)
