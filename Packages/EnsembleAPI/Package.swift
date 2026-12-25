// swift-tools-version: 5.9

import PackageDescription

let package = Package(
    name: "EnsembleAPI",
    platforms: [
        .iOS(.v17),
        .macOS("15.0"),
        .watchOS(.v10),
        .tvOS("26.0")
    ],
    products: [
        .library(
            name: "EnsembleAPI",
            targets: ["EnsembleAPI"]
        ),
    ],
    dependencies: [
        .package(path: "../EnsembleSupport"),
        .package(path: "../EnsembleDomain"),
        .package(url: "https://github.com/kishikawakatsumi/KeychainAccess.git", from: "4.2.0"),
    ],
    targets: [
        .target(
            name: "EnsembleAPI",
            dependencies: [
                "EnsembleSupport",
                "EnsembleDomain",
                "KeychainAccess",
            ],
            path: "Sources"
        ),
        .testTarget(
            name: "EnsembleAPITests",
            dependencies: ["EnsembleAPI"],
            path: "Tests"
        ),
    ]
)
