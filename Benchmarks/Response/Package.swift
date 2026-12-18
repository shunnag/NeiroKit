// swift-tools-version: 6.2
// SPDX-License-Identifier: MIT
import PackageDescription

let package = Package(
    name: "SoundFontResponse",
    platforms: [.macOS(.v15)],
    dependencies: [.package(name: "NeiroKit", path: "../..")],
    targets: [
        .executableTarget(
            name: "response",
            dependencies: [.product(name: "NeiroKit", package: "NeiroKit")])
    ])
