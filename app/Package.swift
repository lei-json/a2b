// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "A2B",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "A2B",
            targets: ["A2B"]
        ),
    ],
    targets: [
        .target(
            name: "A2B"
        ),
        .testTarget(
            name: "A2BTests",
            dependencies: ["A2B"]
        ),
    ]
)
