// swift-tools-version: 6.0
import PackageDescription

// The portable targets build wherever Swift does. The macOS application builds only
// where AppKit is, so it is declared only when the package is built on a Mac.
var products: [Product] = [
    .library(name: "LikeButtonCore", targets: ["LikeButtonCore"]),
    .library(name: "LikeButtonHost", targets: ["LikeButtonHost"]),
    .library(name: "SafeFetch", targets: ["SafeFetch"]),
    .executable(name: "like-button-host", targets: ["LikeButtonHostCommand"]),
    .executable(name: "like-button-script-generator", targets: ["LikeButtonScriptGeneratorCommand"]),
]

var dependencies: [Package.Dependency] = []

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
    // What the sandboxed Safari extension links to reach the application: Foundation only and
    // no resources, so the `.appex` carries neither the store nor its icon bundles.
    .target(name: "SafariBridgeTransport"),
    .target(
        name: "LikeButtonHost",
        dependencies: [
            "LikeButtonCore",
            "SafariBridgeTransport",
            "SafeFetch",
            .target(name: "CWindowsHost", condition: .when(platforms: [.windows])),
        ]
    ),
    .executableTarget(
        name: "LikeButtonHostCommand",
        dependencies: ["LikeButtonCore", "LikeButtonHost"]
    ),
    .target(
        name: "LikeButtonScriptGenerator",
        dependencies: ["LikeButtonCore", "LikeButtonHost"]
    ),
    .executableTarget(
        name: "LikeButtonScriptGeneratorCommand",
        dependencies: ["LikeButtonScriptGenerator"]
    ),
    .testTarget(
        name: "LikeButtonCoreTests",
        dependencies: [
            "LikeButtonCore",
            .target(name: "CLinuxFileSystem", condition: .when(platforms: [.linux, .android])),
        ]
    ),
    .testTarget(
        name: "LikeButtonHostTests",
        dependencies: ["LikeButtonCore", "LikeButtonHost", "LikeButtonScriptGenerator", "SafariBridgeTransport", "SafeFetch"]
    ),
]

#if os(macOS)
products += [
    .library(name: "ArchiveQuery", targets: ["ArchiveQuery"]),
    .executable(name: "browser-history", targets: ["BrowserHistoryCommand"]),
    .library(name: "BrowserHistory", targets: ["BrowserHistory"]),
    .library(name: "LikeButtonApplicationInterface", targets: ["LikeButtonApplicationInterface"]),
    .library(name: "LikeButtonMacOS", targets: ["LikeButtonMacOS"]),
    .library(name: "LikeButtonShare", targets: ["LikeButtonShare"]),
    .library(name: "SafariBridgeTransport", targets: ["SafariBridgeTransport"]),
]
// Leads the person to System Settings for a permission, beside System Settings.
dependencies += [
    .package(url: "https://github.com/fluffyrabbot/permissionguide", from: "0.2.0"),
]
targets += [
    .target(name: "BrowserHistory", dependencies: ["LikeButtonCore"]),
    .target(name: "ArchiveQuery", dependencies: ["BrowserHistory", "LikeButtonCore"]),
    // Neither native messaging nor the MCP host links the visit archive.
    .executableTarget(name: "BrowserHistoryCommand", dependencies: ["ArchiveQuery", "BrowserHistory", "LikeButtonCore"]),
    .testTarget(name: "BrowserHistoryTests", dependencies: ["ArchiveQuery", "BrowserHistory", "LikeButtonCore"]),
    // What a share brings in, read and saved the same way through Services on the Mac and
    // through the Share extension of the iOS application.
    .target(
        name: "LikeButtonShare",
        dependencies: ["LikeButtonCore", "LikeButtonHost", "SafeFetch"]
    ),
    // What a private build adds to the application is declared here, apart from the
    // application, so that the private build is made against this and never the
    // application's own code.
    .target(
        name: "LikeButtonApplicationInterface",
        dependencies: ["LikeButtonCore", "LikeButtonHost", .product(name: "PermissionGuide", package: "permissionguide")]
    ),
    .target(
        name: "LikeButtonMacOS",
        dependencies: [
            "LikeButtonApplicationInterface", "LikeButtonCore", "LikeButtonHost", "LikeButtonShare", "SafariBridgeTransport",
            "SafeFetch", .product(name: "PermissionGuide", package: "permissionguide"),
        ]
    ),
    .testTarget(
        name: "LikeButtonMacOSTests",
        dependencies: [
            "LikeButtonApplicationInterface", "LikeButtonCore", "LikeButtonHost", "LikeButtonMacOS", "LikeButtonShare",
            .product(name: "PermissionGuide", package: "permissionguide"),
        ]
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
    dependencies: dependencies,
    targets: targets
)
