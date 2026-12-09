// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Macrain",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "RainMacCore", targets: ["RainMacCore"]),
        .executable(name: "Macrain", targets: ["RainMacApp"]),
        .executable(name: "RainMacVerify", targets: ["RainMacVerify"])
    ],
    targets: [
        .target(
            name: "RainMacCore",
            path: "Sources/RainMacCore",
            linkerSettings: [
                .linkedFramework("Foundation"),
                .linkedFramework("IOKit"),
                .linkedFramework("SystemConfiguration"),
                .linkedFramework("Accelerate"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("ImageIO")
            ]
        ),
        .executableTarget(
            name: "RainMacApp",
            dependencies: ["RainMacCore"],
            path: "Sources/RainMacApp",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreText")
            ]
        ),
        .executableTarget(
            name: "RainMacVerify",
            dependencies: ["RainMacCore"],
            path: "Sources/RainMacVerify"
        ),
        .testTarget(
            name: "RainMacCoreTests",
            dependencies: ["RainMacCore"],
            path: "Tests/RainMacCoreTests"
        )
    ]
)
