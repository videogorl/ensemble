// swift-tools-version: 5.9

import PackageDescription

let package = Package(
    name: "EnsembleCloud",
    platforms: [
        .iOS(.v17),
        .macOS("15.0"),
        .watchOS(.v10),
        .tvOS("26.0")
    ],
    products: [
        .library(
            name: "EnsembleCloud",
            targets: ["EnsembleCloud"]
        ),
    ],
    dependencies: [
        .package(path: "../EnsembleDomain"),
        .package(path: "../EnsembleRules"),
        .package(path: "../EnsembleSupport"),
    ],
    targets: [
        .target(
            name: "EnsembleCloud",
            dependencies: ["EnsembleDomain", "EnsembleRules", "EnsembleSupport"],
            path: "Sources"
        ),
        .testTarget(
            name: "EnsembleCloudTests",
            dependencies: ["EnsembleCloud", "EnsembleDomain", "EnsembleRules"],
            path: "Tests"
        ),
    ]
)
