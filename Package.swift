// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "VPNPortSync",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "VPNPortSync",
            path: "Sources/VPNPortSync"
        ),
        .testTarget(
            name: "VPNPortSyncTests",
            dependencies: ["VPNPortSync"],
            path: "Tests/VPNPortSyncTests"
        )
    ]
)
