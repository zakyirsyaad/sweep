// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Sweep",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Sweep", targets: ["Sweep"]),
        .library(name: "SweepCore", targets: ["SweepCore"]),
    ],
    targets: [
        .target(name: "SweepCore"),
        .executableTarget(name: "Sweep", dependencies: ["SweepCore"]),
        .testTarget(name: "SweepCoreTests", dependencies: ["SweepCore"]),
        .testTarget(name: "SweepTests", dependencies: ["Sweep", "SweepCore"]),
    ]
)
