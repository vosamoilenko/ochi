// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "AnnotationTools",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "AnnotationTools", targets: ["AnnotationTools"]),
        .library(name: "AnnotationCore", targets: ["AnnotationCore"]),
        .library(name: "AnnotationRender", targets: ["AnnotationRender"]),
        .library(name: "AnnotationUI", targets: ["AnnotationUI"]),
        .library(name: "AnnotationEditor", targets: ["AnnotationEditor"]),
    ],
    targets: [
        .target(name: "AnnotationTools", swiftSettings: [.swiftLanguageMode(.v6)]),
        .target(name: "AnnotationCore", dependencies: ["AnnotationTools"]),
        .target(name: "AnnotationRender", dependencies: ["AnnotationCore", "AnnotationTools"]),
        .target(
            name: "AnnotationUI", dependencies: ["AnnotationTools"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(
            name: "AnnotationEditor",
            dependencies: ["AnnotationCore", "AnnotationRender", "AnnotationTools", "AnnotationUI"]
        ),
    ]
)
