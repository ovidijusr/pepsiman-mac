// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PepsiMac",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "PepsiContracts", targets: ["PepsiContracts"]),
        .library(name: "PepsiAssets", targets: ["PepsiAssets"]),
        .library(name: "PepsiAnim", targets: ["PepsiAnim"]),
        .library(name: "PepsiRender", targets: ["PepsiRender"]),
        .library(name: "PepsiBehavior", targets: ["PepsiBehavior"]),
        .library(name: "PepsiShell", targets: ["PepsiShell"]),
        .library(name: "PepsiPipeline", targets: ["PepsiPipeline"]),
        .executable(name: "PepsiApp", targets: ["PepsiApp"])
    ],
    targets: [
        .target(
            name: "PepsiContracts",
            path: "Sources/Contracts"
        ),
        .target(
            name: "PepsiAssets",
            dependencies: ["PepsiContracts"],
            path: "Sources/Assets"
        ),
        .target(
            name: "PepsiAnim",
            dependencies: ["PepsiContracts"],
            path: "Sources/Anim"
        ),
        .target(
            name: "PepsiRender",
            dependencies: ["PepsiContracts"],
            path: "Sources/Render"
        ),
        .target(
            name: "PepsiBehavior",
            dependencies: ["PepsiContracts"],
            path: "Sources/Behavior"
        ),
        .target(
            name: "PepsiShell",
            dependencies: ["PepsiContracts"],
            path: "Sources/Shell"
        ),
        .target(
            name: "PepsiPipeline",
            dependencies: ["PepsiContracts", "PepsiAssets", "PepsiAnim", "PepsiRender", "PepsiBehavior"],
            path: "Sources/Pipeline"
        ),
        .executableTarget(
            name: "PepsiApp",
            dependencies: [
                "PepsiContracts",
                "PepsiAssets",
                "PepsiAnim",
                "PepsiRender",
                "PepsiBehavior",
                "PepsiShell",
                "PepsiPipeline"
            ],
            path: "Sources/App"
        ),
        .testTarget(
            name: "GoldenTests",
            dependencies: [
                "PepsiContracts",
                "PepsiAssets",
                "PepsiAnim",
                "PepsiRender",
                "PepsiBehavior",
                "PepsiPipeline",
                "PepsiShell"
            ],
            path: "Tests/Golden"
        )
    ]
)
