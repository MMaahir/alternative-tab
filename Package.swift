// swift-tools-version: 6.4

import PackageDescription

let package = Package(
    name: "AlternativeTab",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "SwitcherCore", targets: ["SwitcherCore"]),
        .library(name: "SwitcherMac", targets: ["SwitcherMac"]),
        .library(name: "SwitcherUI", targets: ["SwitcherUI"]),
        .library(name: "SwitcherFakes", targets: ["SwitcherFakes"]),
        .executable(name: "AlternativeTab", targets: ["AlternativeTab"]),
        .executable(name: "window-probe", targets: ["WindowProbe"]),
    ],
    targets: [
        .target(name: "SwitcherCore"),
        .target(name: "SwitcherMac", dependencies: ["SwitcherCore"]),
        .target(name: "SwitcherUI", dependencies: ["SwitcherCore"]),
        .target(name: "SwitcherFakes", dependencies: ["SwitcherCore"]),
        .executableTarget(
            name: "AlternativeTab",
            dependencies: ["SwitcherCore", "SwitcherMac", "SwitcherUI"]
        ),
        .executableTarget(name: "PanelPreview", dependencies: ["SwitcherCore", "SwitcherUI"]),
        .executableTarget(name: "WindowProbe", dependencies: ["SwitcherCore", "SwitcherMac"]),
        .testTarget(
            name: "AlternativeTabTests",
            dependencies: ["AlternativeTab", "SwitcherCore"]
        ),
        .testTarget(
            name: "SwitcherCoreTests",
            dependencies: ["SwitcherCore", "SwitcherFakes"]
        ),
        .testTarget(
            name: "SwitcherMacTests",
            dependencies: ["SwitcherCore", "SwitcherMac"]
        ),
    ]
)
