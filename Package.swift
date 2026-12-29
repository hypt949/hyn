// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "DeArtifactStudio",
    platforms: [
        .macOS("26.0")
    ],
    products: [
        .library(
            name: "DeArtifactCore",
            targets: ["DeArtifactCore"]
        ),
        .executable(
            name: "DeArtifactStudio",
            targets: ["DeArtifactStudio"]
        )
    ],
    targets: [
        .target(
            name: "DeArtifactCore",
            path: "Sources/DeArtifactCore",
            resources: [
                .copy("Shaders/ArtifactKernels.metal")
            ],
            linkerSettings: [
                .linkedFramework("Metal"),
                .linkedFramework("MetalPerformanceShaders"),
                .linkedFramework("Accelerate"),
                .linkedFramework("CoreML"),
                .linkedFramework("CoreImage"),
                .linkedFramework("ImageIO"),
                .linkedFramework("UniformTypeIdentifiers")
            ]
        ),
        .executableTarget(
            name: "DeArtifactStudio",
            dependencies: ["DeArtifactCore"],
            path: "Sources/DeArtifactStudio",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("UniformTypeIdentifiers")
            ]
        ),
        .testTarget(
            name: "DeArtifactStudioTests",
            dependencies: ["DeArtifactCore", "DeArtifactStudio"],
            path: "Tests/DeArtifactStudioTests"
        )
    ]
)
