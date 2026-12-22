// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "MacAndChibi",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "MacAndChibiCore",
            targets: ["MacAndChibiCore"]
        ),
        .library(
            name: "MacAndChibiEngine",
            targets: ["MacAndChibiEngine"]
        ),
        .executable(
            name: "MacAndChibi",
            targets: ["MacAndChibi"]
        )
    ],
    targets: [
        .target(
            name: "MacAndChibiCore",
            path: "Sources/Core"
        ),
        .target(
            name: "MacAndChibiEngine",
            dependencies: ["MacAndChibiCore"],
            path: "Sources",
            exclude: ["Core", "App"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("IOKit"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("CoreMediaIO"),
                .linkedFramework("Network"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("CoreGraphics")
            ]
        ),
        .executableTarget(
            name: "MacAndChibi",
            dependencies: ["MacAndChibiCore", "MacAndChibiEngine"],
            path: "Sources/App"
        ),
        .testTarget(
            name: "MacAndChibiTests",
            dependencies: ["MacAndChibiCore", "MacAndChibiEngine"],
            path: "Tests/MacAndChibiTests"
        )
    ]
)
