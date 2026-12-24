// swift-tools-version: 5.9

import PackageDescription

let package = Package(
    name: "EnsembleRules",
    platforms: [
        .iOS(.v17),
        .macOS("15.0"),
        .watchOS(.v10),
        .tvOS("26.0"),
    ],
    products: [
        .library(
            name: "EnsembleRules",
            targets: ["EnsembleRules"]
        )
    ],
    dependencies: [
        .package(path: "../EnsembleDomain")
    ],
    targets: [
        .target(
            name: "EnsembleRules",
            dependencies: ["EnsembleDomain"],
            path: "Sources"
        ),
        .testTarget(
            name: "EnsembleRulesTests",
            dependencies: ["EnsembleRules", "EnsembleDomain"],
            path: "Tests"
        ),
    ]
)
