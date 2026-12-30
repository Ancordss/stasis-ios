// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "stasis-cli",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(path: "../../Packages/StasisPlayback"),
        .package(path: "../../Packages/StasisTransport"),
        .package(path: "../../Packages/StasisProtocol"),
        .package(path: "../../Packages/StasisMedia"),
    ],
    targets: [
        .executableTarget(
            name: "stasis-cli",
            dependencies: [
                .product(name: "StasisPlayback", package: "StasisPlayback"),
                .product(name: "StasisTransport", package: "StasisTransport"),
                .product(name: "StasisProtocol", package: "StasisProtocol"),
                .product(name: "StasisMedia", package: "StasisMedia"),
            ]
        ),
    ]
)
