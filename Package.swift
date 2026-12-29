// swift-tools-version: 5.9

import PackageDescription

// Swift Playgrounds evaluates this manifest without a SwiftPM context.
// Keep the public app graph static and limited to the six Swift libraries.
// The extra ordering edges mirror Compact, reducing concurrent module builds.
var products: [Product] = []
var engineDependencies: [Target.Dependency] = ["GModLua"]
var targets: [Target] = []

// Playgrounds copies the client data as a single resource. Developer tests
// exercise the original loose-file mount and the packed reader independently.
#if os(Windows) || os(Linux) // Loose client resources
let clientResource = "Resources/ClientContent"
let unusedClientResource = "Resources/ClientContent.zip"
#else
let clientResource = "Resources/ClientContent.zip"
let unusedClientResource = "Resources/ClientContent"
#endif

#if os(Windows) || os(Linux)
engineDependencies.append("GModImageDecode")
targets.append(
    .target(
        name: "GModImageDecode",
        path: "Sources/GModImageDecode",
        publicHeadersPath: "include",
        linkerSettings: [
            .linkedLibrary("ole32", .when(platforms: [.windows])),
            .linkedLibrary("windowscodecs", .when(platforms: [.windows]))
        ]
    )
)
#endif

targets += [
    // BEGIN shared libraries
    .target(
        name: "GModGameAssets",
        path: "Sources/GModGameAssets",
        exclude: ["Resources/Maps/gm_construct.nav", "Resources/Maps/gm_flatgrass.nav", unusedClientResource],
        resources: [
            .copy(clientResource),
            .copy("Resources/Maps/gm_construct.bsp"),
            .copy("Resources/Maps/gm_flatgrass.bsp"),
            .copy("Resources/Maps/graphs"),
            .copy("Resources/ReadyNavigation.zip"),
            .copy("Resources/GModClientContentManifest.json"),
            .copy("Resources/GModGameAssetManifest.json"),
            .copy("Resources/GModSourceMaterialAllowlist.json")
        ]
    ),
    .target(
        name: "GModLua",
        dependencies: ["GModGameAssets"],
        path: "Sources/GModLua"
    ),
    .target(
        name: "GModEngine",
        dependencies: engineDependencies,
        path: "Sources/GModEngine",
        resources: [.copy("Resources/Lua51Tests")],
        linkerSettings: [
            .linkedLibrary("winsqlite3", .when(platforms: [.windows])),
            .linkedLibrary("sqlite3", .when(platforms: [.iOS, .macOS, .linux])),
            .linkedFramework("CoreFoundation", .when(platforms: [.iOS, .macOS])),
            .linkedFramework("CoreGraphics", .when(platforms: [.iOS, .macOS])),
            .linkedFramework("ImageIO", .when(platforms: [.iOS, .macOS]))
        ]
    ),
    .target(
        name: "GModGameSession",
        dependencies: ["GModEngine", "GModGameAssets", "GModLua"],
        path: "Sources/GModGameSession"
    ),
    // END shared libraries
]

#if !os(Windows) && !os(Linux)
products.append(.library(name: "GModApp", targets: ["GModApp"]))
targets += [
    // BEGIN Apple libraries
    .target(
        name: "GModMetal",
        dependencies: ["GModGameSession", "GModEngine"],
        path: "Sources/GModMetal",
        linkerSettings: [
            .linkedFramework("CoreGraphics"),
            .linkedFramework("CoreText")
        ]
    ),
    .target(
        name: "GModApp",
        dependencies: ["GModEngine", "GModLua", "GModMetal", "GModGameAssets", "GModGameSession"],
        path: "Sources/GModApp",
        resources: [.process("Resources")],
        linkerSettings: [
            .linkedFramework("CoreGraphics"),
            .linkedFramework("CoreText")
        ]
    ),
    // END Apple libraries
]
#endif

#if os(Windows) || os(Linux) // Developer tools and tests
products.append(.executable(name: "GModLuaConformance", targets: ["GModLuaConformance"]))
targets += [
    .executableTarget(
        name: "GModLuaConformance",
        dependencies: ["GModEngine"],
        path: "Sources/GModLuaConformance",
        linkerSettings: [
            // Allow deep recursion in the Windows Lua diagnostic executable.
            .unsafeFlags(["-Xlinker", "/STACK:16777216"], .when(platforms: [.windows]))
        ]
    ),
    .testTarget(
        name: "GModEngineTests",
        dependencies: ["GModEngine", "GModLua", "GModGameAssets", "GModGameSession"],
        path: "Tests/GModEngineTests",
        resources: [.copy("Fixtures")]
    )
]
#if !os(Windows) && !os(Linux)
targets.append(
    .testTarget(
        name: "GModAppTests",
        dependencies: ["GModApp", "GModEngine", "GModGameAssets", "GModLua", "GModMetal"],
        path: "Tests/GModAppTests"
    )
)
#endif
#endif

let package = Package(
    name: "GModCore",
    platforms: [.iOS(.v16)],
    products: products,
    targets: targets
)
