// swift-tools-version:5.9
import PackageDescription

// MRCore: the confCons.xml model, parser, serializer and crypto — no UI, testable on its own:
//   swift test
let package = Package(
    name: "MRCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "MRCore", targets: ["MRCore"]),
    ],
    targets: [
        .target(name: "MRCore"),
        .testTarget(
            name: "MRCoreTests",
            dependencies: ["MRCore"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
