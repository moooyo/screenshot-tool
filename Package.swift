// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "WeSnap",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(name: "WeSnapCore", targets: ["WeSnapCore"]),
        .executable(name: "WeSnap", targets: ["WeSnap"]),
    ],
    targets: [
        .target(
            name: "WeSnapCore",
            path: "Sources/WeSnapCore",
            resources: [
                .process("Resources"),
            ],
            linkerSettings: [
                .linkedFramework("CoreML"),
                .linkedFramework("CoreImage"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("Accelerate"),
                .linkedFramework("Vision"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("AppKit"),
                .linkedFramework("ServiceManagement"),
            ]
        ),
        .executableTarget(
            name: "WeSnap",
            dependencies: ["WeSnapCore"],
            path: "Sources/WeSnap",
            linkerSettings: [
                .linkedFramework("SwiftUI"),
                .linkedFramework("AppKit"),
                .linkedFramework("CoreML"),
                .linkedFramework("ScreenCaptureKit"),
            ]
        ),
        .testTarget(
            name: "WeSnapCoreTests",
            dependencies: ["WeSnapCore"],
            path: "Tests/WeSnapCoreTests"
        ),
    ]
)
