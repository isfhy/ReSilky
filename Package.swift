// swift-tools-version: 6.0
// SPDX-License-Identifier: GPL-3.0-only

import PackageDescription

let package = Package(
    name: "ReSilky",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "ReSilkyCore",
            targets: ["ReSilkyCore"]
        ),
        .library(
            name: "ReSilkyPlatform",
            targets: ["ReSilkyPlatform"]
        ),
        .executable(
            name: "ReSilkyApp",
            targets: ["ReSilkyApp"]
        )
    ],
    targets: [
        .target(
            name: "ReSilkyCore"
        ),
        .target(
            name: "ReSilkyPlatform",
            dependencies: ["ReSilkyCore"]
        ),
        .executableTarget(
            name: "ReSilkyApp",
            dependencies: ["ReSilkyCore", "ReSilkyPlatform"],
            resources: [
                .copy("Resources/builtin_rules.json"),
                .copy("Resources/ui.html")
            ]
        ),
        .testTarget(
            name: "ReSilkyCoreTests",
            dependencies: ["ReSilkyCore", "ReSilkyPlatform"],
            path: "tests/ReSilkyCoreTests"
        )
    ]
)
