// swift-tools-version: 6.2
// SPDX-License-Identifier: MIT
import PackageDescription

let package = Package(
    name: "MIDIInput",
    platforms: [.macOS(.v15)],
    dependencies: [.package(name: "NeiroKit", path: "../..")],
    targets: [
        .executableTarget(
            name: "ump",
            dependencies: [.product(name: "NeiroKit", package: "NeiroKit"),
                           .product(name: "NeiroTestSupport", package: "NeiroKit")])
    ])
