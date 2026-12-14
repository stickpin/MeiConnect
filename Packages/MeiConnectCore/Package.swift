// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "MeiConnectCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "MeiConnectCore", targets: ["MeiConnectCore"])
    ],
    targets: [
        .target(name: "MeiConnectCore"),
        .testTarget(name: "MeiConnectCoreTests", dependencies: ["MeiConnectCore"])
    ]
)
