// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "StasisProtocol",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "StasisProtocol", targets: ["StasisProtocol"])],
    targets: [
        .target(name: "StasisProtocol"),
        .testTarget(name: "StasisProtocolTests", dependencies: ["StasisProtocol"]),
    ]
)
