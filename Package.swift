// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "UniversalLikeButton",
    platforms: [
        .macOS(.v14),
        .iOS(.v17),
    ],
    products: [
        .library(name: "LikeButtonCore", targets: ["LikeButtonCore"]),
        .library(name: "LikeButtonMacOS", targets: ["LikeButtonMacOS"]),
    ],
    targets: [
        .target(name: "LikeButtonCore"),
        .target(
            name: "LikeButtonMacOS",
            dependencies: ["LikeButtonCore"],
            resources: [.copy("Resources/TablerIcons")]
        ),
        .testTarget(
            name: "LikeButtonCoreTests",
            dependencies: ["LikeButtonCore"]
        ),
        .testTarget(
            name: "LikeButtonMacOSTests",
            dependencies: ["LikeButtonMacOS"]
        ),
    ]
)
