// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "NeiroKit",
    platforms: [.macOS(.v13), .iOS(.v16)],
    products: [
        .library(name: "NeiroKit", targets: ["NeiroKit"]),
        .library(name: "NeiroCore", targets: ["NeiroCore"]),
        .executable(name: "neiro", targets: ["neiro"]),
        .executable(name: "NeiroPlayer", targets: ["NeiroPlayer"]),
    ],
    targets: [
        .target(name: "NeiroCore", publicHeadersPath: "include"),
        .target(name: "NeiroKit", dependencies: ["NeiroCore"]),
        .executableTarget(name: "neiro", dependencies: ["NeiroKit"]),
        .executableTarget(name: "NeiroPlayer", dependencies: ["NeiroKit"]),
        .testTarget(name: "NeiroKitTests", dependencies: ["NeiroKit", "NeiroCore"]),
    ],
    cxxLanguageStandard: .cxx17
)
