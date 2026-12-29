// swift-tools-version: 5.9

// Local build with embedded Swift modules. No remote packages.

import PackageDescription
import AppleProductTypes

let package = Package(
    name: "Garry’s PAD Local",
    platforms: [
        .iOS("26.0")
    ],
    products: [
        .iOSApplication(
            name: "Garry’s PAD Local",
            targets: ["AppModule"],
            displayVersion: "0.2.4",
            bundleVersion: "204",
            appIcon: .asset("AppIcon"),
            accentColor: .presetColor(.blue),
            supportedDeviceFamilies: [
                .pad,
                .phone
            ],
            supportedInterfaceOrientations: [
                .portrait,
                .landscapeRight,
                .landscapeLeft,
                .portraitUpsideDown(.when(deviceFamilies: [.pad]))
            ]
        )
    ],
    targets: [
        .executableTarget(
            name: "AppModule",
            dependencies: ["GModApp"],
            path: ".",
            exclude: ["Sources", "Notices"],
            resources: [
                .process("Resources")
            ],
            swiftSettings: [
                .enableUpcomingFeature("BareSlashRegexLiterals")
            ]
        ),
        .target(
            name: "GModGameAssets",
            path: "Sources/GModGameAssets",
            resources: [
                .copy("Resources/ClientContent"),
                .copy("Resources/Maps/gm_construct.bsp"),
                .copy("Resources/Maps/gm_flatgrass.bsp"),
                .copy("Resources/Maps/graphs"),
                .copy("Resources/ReadyNavigation.zip"),
                .copy("Resources/GModClientContentManifest.json"),
                .copy("Resources/GModGameAssetManifest.json"),
                .copy("Resources/GModSourceMaterialAllowlist.json")
            ],
            swiftSettings: [.unsafeFlags(["-j1", "-enable-batch-mode", "-driver-batch-count", "1", "-Xfrontend", "-gnone"])]
        ),
        .target(
            name: "GModLua",
            dependencies: ["GModGameAssets"],
            path: "Sources/GModLua",
            swiftSettings: [.unsafeFlags(["-j1", "-enable-batch-mode", "-driver-batch-count", "1", "-Xfrontend", "-gnone"])]
        ),
        .target(
            name: "GModEngine",
            dependencies: ["GModLua"],
            path: "Sources/GModEngine",
            resources: [.copy("Resources/Lua51Tests")],
            swiftSettings: [.unsafeFlags(["-j1", "-enable-batch-mode", "-driver-batch-count", "1", "-Xfrontend", "-gnone"])],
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
            path: "Sources/GModGameSession",
            swiftSettings: [.unsafeFlags(["-j1", "-enable-batch-mode", "-driver-batch-count", "1", "-Xfrontend", "-gnone"])]
        ),
        .target(
            name: "GModMetal",
            dependencies: ["GModGameSession", "GModEngine"],
            path: "Sources/GModMetal",
            swiftSettings: [.unsafeFlags(["-j1", "-enable-batch-mode", "-driver-batch-count", "1", "-Xfrontend", "-gnone"])],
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
            swiftSettings: [.unsafeFlags(["-j1", "-enable-batch-mode", "-driver-batch-count", "1", "-Xfrontend", "-gnone"])],
            linkerSettings: [
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreText")
            ]
        )
    ]
)
