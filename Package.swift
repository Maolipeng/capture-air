// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "CaptureAir",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "CaptureAirCore", targets: ["CaptureAirCore"]),
        .executable(name: "CaptureAir", targets: ["CaptureAir"])
    ],
    targets: [
        .target(name: "CaptureAirCore"),
        .executableTarget(
            name: "CaptureAir",
            dependencies: ["CaptureAirCore"]
        ),
        .testTarget(
            name: "CaptureAirTests",
            dependencies: ["CaptureAirCore"]
        )
    ]
)
