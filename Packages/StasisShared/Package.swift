// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "StasisShared",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "StasisShared", targets: ["StasisShared"])],
    targets: [
        .target(name: "StasisShared"),
        .testTarget(name: "StasisSharedTests", dependencies: ["StasisShared"]),
    ]
)
