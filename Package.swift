// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "QuikTerm",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/LebJe/TOMLKit.git", from: "0.5.0"),
    ],
    targets: [
        .binaryTarget(name: "GhosttyKit", path: "Frameworks/GhosttyKit.xcframework"),
        .target(
            name: "QuikTermControl",
            path: "Sources/QuikTermControl"
        ),
        .testTarget(
            name: "QuikTermControlTests",
            dependencies: ["QuikTermControl"],
            path: "Tests/QuikTermControlTests"
        ),
        .target(
            name: "QuikTermMuxShared",
            path: "Sources/QuikTermMuxShared"
        ),
        .target(
            name: "QuikTermCrashGuard",
            path: "Sources/QuikTermCrashGuard"
        ),
        .executableTarget(
            name: "QuikTermRelay",
            dependencies: ["QuikTermMuxShared"],
            path: "Sources/QuikTermRelay"
        ),
        .target(
            name: "QuikTermCore",
            dependencies: [
                "GhosttyKit",
                "QuikTermControl",
                "QuikTermCrashGuard",
                "QuikTermMuxShared",
                .product(name: "TOMLKit", package: "TOMLKit"),
            ],
            path: "Sources/QuikTermCore",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Metal"),
                .linkedFramework("MetalKit"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("CoreText"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("IOSurface"),
                .linkedFramework("Carbon"),
                .linkedLibrary("c++"),
            ]
        ),
        .executableTarget(
            name: "QuikTermMain",
            dependencies: ["QuikTermCore"],
            path: "Sources/QuikTermMain"
        ),
        .executableTarget(
            name: "QuikTermCLI",
            dependencies: ["QuikTermControl"],
            path: "Sources/QuikTermCLI"
        ),
        .testTarget(
            name: "QuikTermTests",
            dependencies: ["QuikTermCore", "QuikTermCrashGuard", "QuikTermMuxShared"],
            path: "Tests/QuikTermTests"
        ),
    ]
)
