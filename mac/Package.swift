// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "IMForward",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "imforward", targets: ["imforward"]),
        .library(name: "IMForwardCore", targets: ["IMForwardCore"]),
    ],
    targets: [
        .target(name: "IMForwardCore"),
        .executableTarget(name: "imforward", dependencies: ["IMForwardCore"]),
        .testTarget(name: "IMForwardCoreTests", dependencies: ["IMForwardCore"]),
    ]
)
