// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "CaptureAir",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "CaptureAirCore", targets: ["CaptureAirCore"]),
        .library(name: "EvidenceCore", targets: ["EvidenceCore"]),
        .executable(name: "CaptureAir", targets: ["CaptureAir"])
    ],
    targets: [
        .target(name: "CaptureAirCore"),
        .target(name: "EvidenceCore"),
        .executableTarget(
            name: "CaptureAir",
            dependencies: ["CaptureAirCore", "EvidenceCore"]
        ),
        .testTarget(
            name: "CaptureAirTests",
            dependencies: ["CaptureAirCore"]
        ),
        .testTarget(
            name: "EvidenceCoreTests",
            dependencies: ["EvidenceCore"]
        )
    ]
)
