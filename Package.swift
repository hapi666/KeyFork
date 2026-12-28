// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "KeyFork",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "KeyForkCore", targets: ["KeyForkCore"]),
        .executable(name: "KeyFork", targets: ["KeyFork"]),
        .executable(name: "KeyForkSmoke", targets: ["KeyForkSmoke"])
    ],
    targets: [
        .target(
            name: "KeyForkCore",
            path: "Sources/KeyForkCore"
        ),
        .executableTarget(
            name: "KeyFork",
            dependencies: ["KeyForkCore"],
            path: "Sources/KeyFork"
        ),
        .executableTarget(
            name: "KeyForkSmoke",
            dependencies: ["KeyForkCore"],
            path: "Sources/KeyForkSmoke"
        )
    ]
)
