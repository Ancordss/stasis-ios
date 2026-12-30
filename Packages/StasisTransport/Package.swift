// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "StasisTransport",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "StasisTransport", targets: ["StasisTransport"])],
    dependencies: [
        .package(path: "../StasisProtocol"),
        .package(path: "../StasisShared"),
    ],
    targets: [
        .target(
            name: "StasisTransport",
            dependencies: [
                .product(name: "StasisProtocol", package: "StasisProtocol"),
                .product(name: "StasisShared", package: "StasisShared"),
            ]
        ),
        .testTarget(
            name: "StasisTransportTests",
            dependencies: [
                "StasisTransport",
                .product(name: "StasisProtocol", package: "StasisProtocol"),
                .product(name: "StasisShared", package: "StasisShared"),
            ]
        ),
    ]
)
