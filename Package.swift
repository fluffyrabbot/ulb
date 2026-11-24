// swift-tools-version: 6.0
import PackageDescription

// The portable targets build wherever Swift does. The macOS application builds only
// where AppKit is, so it is declared only when the package is built on a Mac.
var products: [Product] = [
    .library(name: "LikeButtonCore", targets: ["LikeButtonCore"]),
    .library(name: "LikeButtonHost", targets: ["LikeButtonHost"]),
    .executable(name: "like-button-host", targets: ["LikeButtonHostCommand"]),
]

var targets: [Target] = [
    .target(name: "CLinuxFileSystem"),
    .target(
        name: "CWindowsSystem",
        linkerSettings: [
            .linkedLibrary("advapi32", .when(platforms: [.windows])),
            .linkedLibrary("shell32", .when(platforms: [.windows])),
            .linkedLibrary("ole32", .when(platforms: [.windows])),
        ]
    ),
    .target(
        name: "LikeButtonCore",
        dependencies: [
            .target(name: "CLinuxFileSystem", condition: .when(platforms: [.linux, .android])),
            .target(name: "CWindowsSystem", condition: .when(platforms: [.windows])),
        ],
        resources: [.copy("Resources/TablerIcons"), .copy("Resources/FluentEmoji")]
    ),
    .target(
        name: "LikeButtonHost",
        dependencies: [
            "LikeButtonCore",
            .target(name: "CWindowsSystem", condition: .when(platforms: [.windows])),
        ]
    ),
    .executableTarget(
        name: "LikeButtonHostCommand",
        dependencies: ["LikeButtonCore", "LikeButtonHost"]
    ),
    .testTarget(
        name: "LikeButtonCoreTests",
        dependencies: ["LikeButtonCore"]
    ),
    .testTarget(
        name: "LikeButtonHostTests",
        dependencies: ["LikeButtonCore", "LikeButtonHost"]
    ),
]

#if os(macOS)
products += [
    .library(name: "LikeButtonMacOS", targets: ["LikeButtonMacOS"]),
]
targets += [
    .target(
        name: "LikeButtonMacOS",
        dependencies: ["LikeButtonCore", "LikeButtonHost"]
    ),
    .testTarget(
        name: "LikeButtonMacOSTests",
        dependencies: ["LikeButtonCore", "LikeButtonHost", "LikeButtonMacOS"]
    ),
]
#endif

let package = Package(
    name: "UniversalLikeButton",
    platforms: [
        .macOS(.v14),
    ],
    products: products,
    targets: targets
)
