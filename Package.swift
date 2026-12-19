// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "NeiroKit",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        .library(name: "NeiroKit", targets: ["NeiroKit"]),
        .library(name: "NeiroCore", targets: ["NeiroCore", "NeiroEngine"]),
        .library(name: "NeiroTestSupport", targets: ["NeiroTestSupport"]),
        .executable(name: "neiro", targets: ["neiro"]),
        .executable(name: "NeiroPlayer", targets: ["NeiroPlayer"]),
    ],
    targets: [
        .target(name: "NeiroCore", publicHeadersPath: "include"),
        .target(name: "NeiroEngine", dependencies: ["NeiroCore"],
                resources: [.copy("PrivacyInfo.xcprivacy")]),
        .target(name: "NeiroAudio", dependencies: ["NeiroCore", "NeiroEngine"], publicHeadersPath: "include",
                linkerSettings: [.linkedFramework("AVFAudio"), .linkedFramework("CoreMIDI")]),
        .target(name: "NeiroKit", dependencies: ["NeiroCore", "NeiroEngine", "NeiroAudio"]),
        .target(name: "NeiroTestSupport"),
        .executableTarget(name: "neiro", dependencies: ["NeiroKit", "NeiroTestSupport"]),
        .target(name: "NeiroLiveExample", dependencies: ["NeiroKit"], path: "Examples/Live"),
        .executableTarget(name: "NeiroPlayer", dependencies: ["NeiroKit", "NeiroLiveExample"]),
        .testTarget(name: "NeiroKitTests",
                    dependencies: ["NeiroKit", "NeiroCore", "NeiroTestSupport", "NeiroLiveExample",
                                   .target(name: "NeiroPlayer", condition: .when(platforms: [.macOS]))]),
    ]
)
