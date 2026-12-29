// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Ochi",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(path: "Packages/AnnotationTools"),
        .package(url: "https://github.com/FluidInference/FluidAudio.git", from: "0.18.7"),
    ],
    targets: [
        .target(
            name: "CaptureCore",
            path: "Sources/CaptureCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "CaptureStudio",
            dependencies: [
                "CaptureCore",
                .product(name: "AnnotationCore", package: "AnnotationTools"),
                .product(name: "AnnotationEditor", package: "AnnotationTools"),
                .product(name: "AnnotationTools", package: "AnnotationTools"),
            ],
            path: "Sources/CaptureStudio",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [.linkedFramework("Carbon"), .linkedFramework("ScreenCaptureKit")]
        ),
        .target(
            name: "OchiEyes",
            path: "Sources/OchiEyes",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(
            name: "OchiWire",
            path: "Sources/OchiWire",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .executableTarget(
            name: "Ochi",
            dependencies: [
                "CaptureCore",
                "CaptureStudio",
                "OchiEyes",
                "OchiWire",
                .product(name: "AnnotationCore", package: "AnnotationTools"),
                .product(name: "AnnotationEditor", package: "AnnotationTools"),
                .product(name: "AnnotationRender", package: "AnnotationTools"),
                .product(name: "AnnotationTools", package: "AnnotationTools"),
                .product(name: "AnnotationUI", package: "AnnotationTools"),
                .product(name: "FluidAudio", package: "FluidAudio"),
            ],
            path: "Sources/Ochi",
            // highlight.js is vendored: Highlightr, the only Swift wrapper with auto-detection, drops `language` and `relevance`.
            // `.copy` rather than `.process`, so the resource pipeline does not rename the bundle.
            // Ship its BSD-3 license notice alongside the binary.
            resources: [
                .copy("Code/Resources/highlight.min.js"),
                .copy("Code/Resources/highlight.js.LICENSE"),
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .executableTarget(
            name: "OchiCLI",
            dependencies: ["OchiWire"],
            path: "Sources/ochi-cli",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .executableTarget(
            name: "OchiSpeechWorker",
            dependencies: [
                "OchiWire",
                .product(name: "FluidAudio", package: "FluidAudio"),
            ],
            path: "Sources/OchiSpeechWorker",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "OchiTests",
            dependencies: [
                "Ochi", "OchiWire", "OchiCLI", "CaptureCore", "CaptureStudio", "OchiEyes",
                .product(name: "AnnotationCore", package: "AnnotationTools"),
                .product(name: "AnnotationEditor", package: "AnnotationTools"),
                .product(name: "AnnotationRender", package: "AnnotationTools"),
                .product(name: "AnnotationTools", package: "AnnotationTools"),
                .product(name: "AnnotationUI", package: "AnnotationTools"),
            ],
            path: "Tests/OchiTests",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "CaptureCoreTests",
            dependencies: ["CaptureCore"],
            path: "Tests/CaptureCoreTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "OchiEyesTests",
            dependencies: ["OchiEyes"],
            path: "Tests/OchiEyesTests",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "OchiPerf",
            dependencies: [
                "Ochi", "OchiWire", "OchiCLI", "CaptureCore", "CaptureStudio", "OchiEyes",
                .product(name: "AnnotationCore", package: "AnnotationTools"),
                .product(name: "AnnotationEditor", package: "AnnotationTools"),
                .product(name: "AnnotationRender", package: "AnnotationTools"),
                .product(name: "AnnotationTools", package: "AnnotationTools"),
                .product(name: "AnnotationUI", package: "AnnotationTools"),
            ],
            path: "Perf/OchiPerf",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
