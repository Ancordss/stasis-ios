// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "StasisPlayback",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "StasisPlayback", targets: ["StasisPlayback"])],
    dependencies: [
        .package(path: "../StasisProtocol"),
        .package(path: "../StasisTransport"),
        .package(path: "../StasisMedia"),
    ],
    targets: [
        .target(
            name: "StasisPlayback",
            dependencies: [
                .product(name: "StasisProtocol", package: "StasisProtocol"),
                .product(name: "StasisTransport", package: "StasisTransport"),
                .product(name: "StasisMedia", package: "StasisMedia"),
            ]
        ),
        .testTarget(
            name: "StasisPlaybackTests",
            dependencies: [
                "StasisPlayback",
                .product(name: "StasisProtocol", package: "StasisProtocol"),
                .product(name: "StasisTransport", package: "StasisTransport"),
                .product(name: "StasisMedia", package: "StasisMedia"),
            ]
        ),
    ]
)
