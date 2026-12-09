// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "WebUITunnel",
    platforms: [
        .macOS(.v12)
    ],
    products: [
        .library(name: "WebUITunnelCore", targets: ["WebUITunnelCore"]),
        .executable(name: "WebUITunnelDaemon", targets: ["webui-tunneld"]),
        .executable(name: "WebUITunnelStatus", targets: ["WebUITunnelStatus"]),
    ],
    targets: [
        .target(
            name: "WebUITunnelCore",
            path: "Sources/WebUITunnelCore"
        ),
        .executableTarget(
            name: "webui-tunneld",
            dependencies: ["WebUITunnelCore"],
            path: "Sources/webui-tunneld"
        ),
        .executableTarget(
            name: "WebUITunnelStatus",
            dependencies: ["WebUITunnelCore"],
            path: "Sources/WebUITunnelStatus"
        ),
        .testTarget(
            name: "WebUITunnelCoreTests",
            dependencies: ["WebUITunnelCore"],
            path: "Tests/WebUITunnelCoreTests"
        ),
        .testTarget(
            name: "WebUITunnelDaemonTests",
            dependencies: ["WebUITunnelCore"],
            path: "Tests/WebUITunnelDaemonTests"
        ),
        .testTarget(
            name: "WebUITunnelStatusTests",
            dependencies: ["WebUITunnelCore", "WebUITunnelStatus"],
            path: "Tests/WebUITunnelStatusTests"
        ),
    ],
    swiftLanguageVersions: [.v5]
)
