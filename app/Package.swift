// swift-tools-version: 6.0
// SPDX-License-Identifier: GPL-3.0-or-later

import PackageDescription

let package = Package(
    name: "Blackwine",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "blackwine", targets: ["BlackwineApp"]),
        .executable(name: "blackwinectl", targets: ["BlackwineCLI"]),
        .executable(name: "blackwine-host", targets: ["BlackwineHost"]),
        .executable(name: "blackwine-mcp", targets: ["BlackwineMCP"]),
        .library(name: "BlackwineCore", targets: ["BlackwineCore"]),
    ],
    targets: [
        .target(name: "BlackwineCore"),
        .executableTarget(
            name: "BlackwineApp",
            dependencies: ["BlackwineCore"]
        ),
        .executableTarget(
            name: "BlackwineCLI",
            dependencies: ["BlackwineCore"]
        ),
        .executableTarget(
            name: "BlackwineHost",
            dependencies: ["BlackwineCore"]
        ),
        .executableTarget(
            name: "BlackwineMCP",
            dependencies: ["BlackwineCore"]
        ),
        .testTarget(
            name: "BlackwineCoreTests",
            dependencies: ["BlackwineCore"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
