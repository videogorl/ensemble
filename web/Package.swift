// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "EnsembleWeb",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(path: "../Packages/EnsembleRules"),
        .package(path: "../Packages/EnsembleDomain"),
    ],
    targets: [
        .executableTarget(name: "EnsembleWeb", dependencies: ["EnsembleRules", "EnsembleDomain"])
    ]
)
