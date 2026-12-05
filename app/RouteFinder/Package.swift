// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "RouteFinder",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "MapStore", targets: ["MapStore"]),
        .library(name: "RouteFinder", targets: ["RouteFinder"]),
    ],
    targets: [
        .target(name: "MapStore", resources: [.copy("Resources/a2b_map.sqlite"), .copy("Resources/floorplans")]),
        .target(name: "RouteFinder", dependencies: ["MapStore"],
                resources: [.copy("Resources/preference-contract.json")]),
        .testTarget(name: "RouteFinderTests", dependencies: ["MapStore", "RouteFinder"],
                    resources: [.copy("Fixtures/preference-requests.json")]),
    ]
)
