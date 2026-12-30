// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "StasisMedia",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "StasisMedia", targets: ["StasisMedia"])],
    dependencies: [
        .package(path: "../StasisProtocol"),
    ],
    targets: [
        .target(
            name: "StasisMedia",
            dependencies: [
                .product(name: "StasisProtocol", package: "StasisProtocol"),
            ]
        ),
        .testTarget(
            name: "StasisMediaTests",
            dependencies: [
                "StasisMedia",
                .product(name: "StasisProtocol", package: "StasisProtocol"),
            ]
        ),
    ]
)
