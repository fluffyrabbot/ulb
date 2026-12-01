// swift-tools-version: 6.0
import PackageDescription

// The portable targets build wherever Swift does. The macOS application builds only
// where AppKit is, so it is declared only when the package is built on a Mac.
var products: [Product] = [
    .library(name: "LikeButtonCore", targets: ["LikeButtonCore"]),
    .library(name: "LikeButtonHost", targets: ["LikeButtonHost"]),
    .library(name: "SafeFetch", targets: ["SafeFetch"]),
    .executable(name: "like-button-host", targets: ["LikeButtonHostCommand"]),
    .executable(name: "like-button-page-assets", targets: ["LikeButtonPageAssetsCommand"]),
]

var targets: [Target] = [
    .target(name: "CLinuxFileSystem"),
    .target(
        name: "CWindowsSystem",
        linkerSettings: [
            .linkedLibrary("shell32", .when(platforms: [.windows])),
            .linkedLibrary("ole32", .when(platforms: [.windows])),
        ]
    ),
    .target(
        name: "CWindowsHost",
        linkerSettings: [
            .linkedLibrary("advapi32", .when(platforms: [.windows])),
            .linkedLibrary("ws2_32", .when(platforms: [.windows])),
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
        name: "SafeFetch",
        dependencies: [
            "LikeButtonCore",
            .target(name: "CWindowsHost", condition: .when(platforms: [.windows])),
        ]
    ),
    .target(
        name: "LikeButtonHost",
        dependencies: [
            "LikeButtonCore",
            "SafeFetch",
            .target(name: "CWindowsHost", condition: .when(platforms: [.windows])),
        ]
    ),
    .executableTarget(
        name: "LikeButtonHostCommand",
        dependencies: ["LikeButtonCore", "LikeButtonHost"]
    ),
    .target(
        name: "LikeButtonPageAssets",
        dependencies: ["LikeButtonCore"]
    ),
    .executableTarget(
        name: "LikeButtonPageAssetsCommand",
        dependencies: ["LikeButtonPageAssets"]
    ),
    .testTarget(
        name: "LikeButtonCoreTests",
        dependencies: ["LikeButtonCore"]
    ),
    .testTarget(
        name: "LikeButtonHostTests",
        dependencies: ["LikeButtonCore", "LikeButtonHost", "LikeButtonPageAssets", "SafeFetch"]
    ),
]

#if os(macOS)
products += [
    .library(name: "LikeButtonMacOS", targets: ["LikeButtonMacOS"]),
]
targets += [
    .target(
        name: "LikeButtonMacOS",
        dependencies: ["LikeButtonCore", "LikeButtonHost", "SafeFetch"]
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
        .iOS(.v17),
    ],
    products: products,
    targets: targets
)
