// swift-tools-version: 6.0
import PackageDescription

// The portable targets build wherever Swift does. The macOS application builds only
// where AppKit is, so it is declared only when the package is built on a Mac.
var products: [Product] = [
    .library(name: "LikeButtonCore", targets: ["LikeButtonCore"]),
]

var targets: [Target] = [
    .target(name: "CLinuxFileSystem"),
    .target(
        name: "LikeButtonCore",
        dependencies: [.target(name: "CLinuxFileSystem", condition: .when(platforms: [.linux, .android]))]
    ),
    .testTarget(
        name: "LikeButtonCoreTests",
        dependencies: ["LikeButtonCore"]
    ),
]

#if os(macOS)
products += [
    .library(name: "LikeButtonMacOS", targets: ["LikeButtonMacOS"]),
]
targets += [
    .target(
        name: "LikeButtonMacOS",
        dependencies: ["LikeButtonCore"],
        resources: [.copy("Resources/TablerIcons")]
    ),
    .testTarget(
        name: "LikeButtonMacOSTests",
        dependencies: ["LikeButtonMacOS"]
    ),
]
#endif

let package = Package(
    name: "UniversalLikeButton",
    platforms: [
        .macOS(.v14),
        .iOS(.v17),
    ],
    products: products,
    targets: targets
)
