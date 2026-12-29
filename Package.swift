// swift-tools-version: 5.9

import PackageDescription

// Keep the public manifest static. Tools/ReadyURL/manifest.py selects the
// source build for Apple development and refreshes the Ready exclusion lists.
#if os(Windows) || os(Linux) // Full Swift sources

var products: [Product] = [
    .executable(
        name: "GModLuaConformance",
        targets: ["GModLuaConformance"]
    )
]

var engineDependencies: [Target.Dependency] = ["GModLua"]
var platformImageDecodeTargets: [Target] = []

#if os(Windows) || os(Linux)
engineDependencies.append("GModImageDecode")
platformImageDecodeTargets.append(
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

var targets: [Target] = platformImageDecodeTargets + [
    .target(
        name: "GModGameAssets",
        path: "Sources/GModGameAssets",
        exclude: ["ReadyResources.swift", "Resources/Maps/gm_construct.nav", "Resources/Maps/gm_flatgrass.nav"],
        resources: [
            .copy("Resources/ClientContent"),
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
        path: "Sources/GModLua"
    ),

    .target(
        name: "GModEngine",
        dependencies: engineDependencies,
        path: "Sources/GModEngine",
        exclude: ["ReadyResources.swift"],
        resources: [
            .copy("Resources/Lua51Tests")
        ],
        linkerSettings: [
            // Windows ships SQLite as winsqlite3 while Apple platforms and
            // Linux expose the same C ABI from sqlite3.
            .linkedLibrary("winsqlite3", .when(platforms: [.windows])),
            .linkedLibrary("sqlite3", .when(platforms: [.iOS, .macOS, .linux])),
            .linkedFramework("CoreFoundation", .when(platforms: [.iOS, .macOS])),
            .linkedFramework("CoreGraphics", .when(platforms: [.iOS, .macOS])),
            .linkedFramework("ImageIO", .when(platforms: [.iOS, .macOS]))
        ]
    ),

    .target(
        name: "GModGameSession",
        dependencies: [
            "GModEngine",
            "GModGameAssets",
            "GModLua"
        ],
        path: "Sources/GModGameSession"
    ),

    .executableTarget(
        name: "GModLuaConformance",
        dependencies: [
            "GModEngine"
        ],
        path: "Sources/GModLuaConformance",
        linkerSettings: [
            // The Windows default executable stack is too small for Lua
            // 5.1's required non-tail recursion depth. This affects only
            // the native diagnostic executable, not the iPad libraries.
            .unsafeFlags(
                ["-Xlinker", "/STACK:16777216"],
                .when(platforms: [.windows])
            )
        ]
    ),

    .testTarget(
        name: "GModEngineTests",
        dependencies: [
            "GModEngine",
            "GModLua",
            "GModGameAssets",
            "GModGameSession"
        ],
        path: "Tests/GModEngineTests",
        resources: [
            .copy("Fixtures")
        ]
    )
]

#if !os(Windows) && !os(Linux)
// Metal and the SwiftUI application are Apple-only. Keeping them out of the
// non-Apple manifest graph lets the native conformance runner and XCTest suite
// build without requiring unavailable Apple frameworks.
products.insert(
    .library(
        name: "GModApp",
        targets: ["GModApp"]
    ),
    at: 0
)

targets.insert(
    contentsOf: [
        .target(
            name: "GModMetal",
            dependencies: [
                "GModEngine"
            ],
            path: "Sources/GModMetal",
            linkerSettings: [
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreText")
            ]
        ),

        .target(
            name: "GModApp",
            dependencies: [
                "GModEngine",
                "GModLua",
                "GModMetal",
                "GModGameAssets",
                "GModGameSession"
            ],
            path: "Sources/GModApp",
            exclude: ["ReadyRoot.swift"],
            resources: [
                .process("Resources")
            ],
            linkerSettings: [
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreText")
            ]
        ),

        .testTarget(
            name: "GModAppTests",
            dependencies: [
                "GModApp",
                "GModEngine",
                "GModGameAssets",
                "GModLua",
                "GModMetal"
            ],
            path: "Tests/GModAppTests"
        )
    ],
    at: 2
)
#endif

#else
// Ready supplies the runtime. Keep these three targets for SwiftPM bundles.
let products: [Product] = [.library(name: "GModApp", targets: ["GModApp"])]
let targets: [Target] = [
    .binaryTarget(name: "PADRuntime", path: "Binaries/PADRuntime.xcframework"),
    .target(
        name: "GModGameAssets",
        path: "Sources/GModGameAssets",
        exclude: [ // Ready exclusions for GModGameAssets
            "GModContentIntegrity.swift",
            "GModGameAssets.swift",
            "GModMapAllocationPolicy.swift",
            "GarrysPADContentManifest.swift",
            "GarrysPADContentPack.swift",
            "Resources/Maps/gm_construct.nav",
            "Resources/Maps/gm_flatgrass.nav",
        ],
        sources: ["ReadyResources.swift"],
        resources: [
            .copy("Resources/ClientContent"),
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
        name: "GModEngine",
        path: "Sources/GModEngine",
        exclude: [ // Ready exclusions for GModEngine
            "GMEngine.swift",
            "GMLuaAchievements.swift",
            "GMLuaAddonMounts.swift",
            "GMLuaAnimationEnums.swift",
            "GMLuaBinaryUtilities.swift",
            "GMLuaBitLibrary.swift",
            "GMLuaChat.swift",
            "GMLuaClientConsoleCommandInvocation.swift",
            "GMLuaClientProps.swift",
            "GMLuaColorConversion.swift",
            "GMLuaCompression.swift",
            "GMLuaConVar.swift",
            "GMLuaConsoleCommands.swift",
            "GMLuaDerma.swift",
            "GMLuaDynamicTrace.swift",
            "GMLuaEffects.swift",
            "GMLuaEngineContent.swift",
            "GMLuaEngineGames.swift",
            "GMLuaEntityRegistry.swift",
            "GMLuaFileLibrary.swift",
            "GMLuaFileSystem.swift",
            "GMLuaGUIController.swift",
            "GMLuaGameEnvironment.swift",
            "GMLuaGamemodeLoader.swift",
            "GMLuaGameplayAssets.swift",
            "GMLuaGameplayEvents.swift",
            "GMLuaGameplayUtilities.swift",
            "GMLuaGeometryUtilities.swift",
            "GMLuaInput.swift",
            "GMLuaJSONUtilities.swift",
            "GMLuaKeyValuesUtilities.swift",
            "GMLuaLanguage.swift",
            "GMLuaMarlettSymbolText.swift",
            "GMLuaMenuSession.swift",
            "GMLuaNPCEnums.swift",
            "GMLuaNetMatrix.swift",
            "GMLuaNetTransport.swift",
            "GMLuaNetworkedGlobals.swift",
            "GMLuaPermissionRealmProjection.swift",
            "GMLuaPermissionSessionTransport.swift",
            "GMLuaPermissions.swift",
            "GMLuaPlatformImages.swift",
            "GMLuaPresets.swift",
            "GMLuaRenderCommandState.swift",
            "GMLuaRenderFrame.swift",
            "GMLuaResources.swift",
            "GMLuaRuntime+Close.swift",
            "GMLuaRuntime+HookDispatch.swift",
            "GMLuaRuntime+PlayerFootstep.swift",
            "GMLuaRuntime+PlayerMove.swift",
            "GMLuaRuntime.swift",
            "GMLuaSQL.swift",
            "GMLuaSandboxActors.swift",
            "GMLuaSandboxDevices.swift",
            "GMLuaScreenMetrics.swift",
            "GMLuaScreenRay.swift",
            "GMLuaScriptedEntityDataTables.swift",
            "GMLuaScriptedEntityLoader.swift",
            "GMLuaScriptedWeaponLoader.swift",
            "GMLuaScriptedWeaponRenderDefinition.swift",
            "GMLuaScriptedWeaponSelectionMetadata.swift",
            "GMLuaSharedSession.swift",
            "GMLuaSound.swift",
            "GMLuaSourceMaterialResolver.swift",
            "GMLuaSourceRuntimeAdapter.swift",
            "GMLuaSpawnMenuEngine.swift",
            "GMLuaStartupOrchestrator.swift",
            "GMLuaStudioPoser.swift",
            "GMLuaSurface.swift",
            "GMLuaSystemTime.swift",
            "GMLuaTimer.swift",
            "GMLuaTypeSystem.swift",
            "GMLuaUtilTrace.swift",
            "GMLuaVGUI.swift",
            "GMLuaVGUILayoutWorklist.swift",
            "GMLuaVGUIResourceConVarBinding.swift",
            "GMLuaVGUIResourceCvarCheckButton.swift",
            "GMLuaVGUIResourceCvarSlider.swift",
            "GMLuaVGUIResourceInstance.swift",
            "GMLuaVGUIResourceSchemeCheckButton.swift",
            "GMLuaVGUIResourceSchemeColors.swift",
            "GMLuaVGUIResourceSchemeFont.swift",
            "GMLuaVPKArchive.swift",
            "GMLuaVectorAngle.swift",
            "GMLuaWorkshop.swift",
            "GMLuaWorkshopAccount.swift",
            "Lua51ConformanceRunner.swift",
            "SourceAmbientCube.swift",
            "SourceAttestedPropPhysicsAsset.swift",
            "SourceAttestedStudioBodyGroupMetadata.swift",
            "SourceBSP.swift",
            "SourceBSPDetailedWorldCollisionProvider.swift",
            "SourceBSPDisplacementPhysicsGeometry.swift",
            "SourceBSPPakFile.swift",
            "SourceBSPStaticPhysicsBridge.swift",
            "SourceBrushHierarchy.swift",
            "SourceBrushMotion.swift",
            "SourceCanonicalCameraTool.swift",
            "SourceCanonicalDamagePhysicsImpulse.swift",
            "SourceCanonicalDuplicatorTool.swift",
            "SourceCanonicalEntity.swift",
            "SourceCanonicalEntityCreatorGLuaBridge.swift",
            "SourceCanonicalEntityGLuaBridge.swift",
            "SourceCanonicalEntityNetworkVariableGLuaBridge.swift",
            "SourceCanonicalEntitySpawnMetadataGLuaBridge.swift",
            "SourceCanonicalFireBulletsGLuaBridge.swift",
            "SourceCanonicalModelAppearance.swift",
            "SourceCanonicalNoClipConsoleCommand.swift",
            "SourceCanonicalNoCollideConstraintGLuaBridge.swift",
            "SourceCanonicalNoCollideTool.swift",
            "SourceCanonicalPhysgunGameplay.swift",
            "SourceCanonicalPhysgunInteraction.swift",
            "SourceCanonicalPhysicsObjectGLuaBridge.swift",
            "SourceCanonicalPlayerAmmoState.swift",
            "SourceCanonicalPlayerColorState.swift",
            "SourceCanonicalPlayerHandsGLuaBridge.swift",
            "SourceCanonicalPlayerLifecycle.swift",
            "SourceCanonicalPlayerLifecycleGLuaBridge.swift",
            "SourceCanonicalPlayerMovementSettings.swift",
            "SourceCanonicalPlayerObserverState.swift",
            "SourceCanonicalPlayerSpawnSettings.swift",
            "SourceCanonicalPropPhysicsCoordinator.swift",
            "SourceCanonicalRemoverTool.swift",
            "SourceCanonicalRopeConstraintGLuaBridge.swift",
            "SourceCanonicalRopePhysicsCommandQueue.swift",
            "SourceCanonicalSinglePlayerGLuaBridge.swift",
            "SourceCanonicalThrusterTool.swift",
            "SourceCanonicalToolActionBridge.swift",
            "SourceCanonicalWeaponCombatBridge.swift",
            "SourceCanonicalWeaponGameplay.swift",
            "SourceCanonicalWeaponPickup.swift",
            "SourceCanonicalWeaponReload.swift",
            "SourceCanonicalWeaponUseConsoleCommand.swift",
            "SourceCanonicalWeldConstraintGLuaBridge.swift",
            "SourceCollision.swift",
            "SourceCollisionProperty.swift",
            "SourceDeterministicPhysicsEnvironment.swift",
            "SourceDuDv.swift",
            "SourceDuplicatorCodec.swift",
            "SourceDynamics.swift",
            "SourceEntityRenderState.swift",
            "SourceEntityReplication.swift",
            "SourceEntityTransformMath.swift",
            "SourceFileSystem.swift",
            "SourceFlashlight.swift",
            "SourceIVPSimulation.swift",
            "SourceIVPWalkProvider.swift",
            "SourceInlineBrush.swift",
            "SourceKeyValues.swift",
            "SourceKeyValuesPlatformSelection.swift",
            "SourceLightmapTile.swift",
            "SourceMetalCommon.swift",
            "SourceMovement.swift",
            "SourceNativeRuntime.swift",
            "SourceNativeScene.swift",
            "SourceNativeWeaponGameplay.swift",
            "SourceNetwork.swift",
            "SourceNoClipMovement.swift",
            "SourceOwnedWeaponSelectorCatalog.swift",
            "SourcePHYCollision.swift",
            "SourcePaintDecals.swift",
            "SourcePhysicsAdvancedBallSocket.swift",
            "SourcePhysicsConstraint.swift",
            "SourcePhysicsDeterministicReplay.swift",
            "SourcePhysicsDynamicBroadphase.swift",
            "SourcePhysicsEnvironment.swift",
            "SourcePhysicsMaterialTable.swift",
            "SourcePhysicsRuntimeMaterialCatalog.swift",
            "SourcePlayerFootsteps.swift",
            "SourceProjectedTexture.swift",
            "SourceRigidMotion.swift",
            "SourceRopeVisual.swift",
            "SourceRuntimeKernel.swift",
            "SourceSandbox.swift",
            "SourceSandboxNavigation.swift",
            "SourceSandboxSaveGame.swift",
            "SourceSandboxSaveMenu.swift",
            "SourceSandboxVehicleDrive.swift",
            "SourceScriptedSphere.swift",
            "SourceShadow.swift",
            "SourceSkyPaint.swift",
            "SourceSpriteTrails.swift",
            "SourceStudio.swift",
            "SourceStudioAnimation.swift",
            "SourceStudioAnimationRotation.swift",
            "SourceStudioBodyGroupLayout.swift",
            "SourceStudioBodyGroupSelection.swift",
            "SourceStudioBoneMerge.swift",
            "SourceStudioEffects.swift",
            "SourceStudioModelAssets.swift",
            "SourceStudioModelMaterials.swift",
            "SourceStudioModelMesh.swift",
            "SourceStudioModelSpatialMetadata.swift",
            "SourceStudioMotion.swift",
            "SourceStudioReflection.swift",
            "SourceStudioRig.swift",
            "SourceStudioSolid.swift",
            "SourceStudioVehicle.swift",
            "SourceSurfaceProperties.swift",
            "SourceSwiftDynamics.swift",
            "SourceSwiftIVPAdvancedBallSocket.swift",
            "SourceSwiftIVPArticulation.swift",
            "SourceSwiftIVPConstraints.swift",
            "SourceSwiftIVPContacts.swift",
            "SourceSwiftIVPCore.swift",
            "SourceSwiftIVPFluid.swift",
            "SourceSwiftIVPImpact.swift",
            "SourceSwiftIVPIslands.swift",
            "SourceSwiftIVPPairs.swift",
            "SourceSwiftIVPUnilateral.swift",
            "SourceSwiftIVPVehicle.swift",
            "SourceSwiftIVPWorld.swift",
            "SourceToneMap.swift",
            "SourceToolEffectGeometry.swift",
            "SourceVGUIGeometry.swift",
            "SourceVGUIResource.swift",
            "SourceVGUIScheme.swift",
            "SourceVGUISchemeFont.swift",
            "SourceVMT.swift",
            "SourceVPhysicsCollision.swift",
            "SourceVTF.swift",
            "SourceViewModelActivityRandomStream.swift",
            "SourceViewModelSequenceLibrary.swift",
            "SourceWaterShaderContract.swift",
            "SourceWeaponAnimationClock.swift",
            "SourceWorkshop.swift",
            "SourceWorkshopCatalog.swift",
            "SourceWorkshopLZMA.swift",
            "SourceWorldEnvironmentEntities.swift",
            "SourceWorldWalk.swift",
            "StudioFace.swift",
        ],
        sources: ["ReadyResources.swift"],
        resources: [.copy("Resources/Lua51Tests")]
    ),
    .target(
        name: "GModApp",
        dependencies: ["PADRuntime", "GModGameAssets", "GModEngine"],
        path: "Sources/GModApp",
        exclude: [ // Ready exclusions for GModApp
            "GModAppDiagnostics.swift",
            "GModAppLocalizationResources.swift",
            "GModAppRuntimeFactory.swift",
            "GModBundledFonts.swift",
            "GModConsoleModel.swift",
            "GModContentPackSelection.swift",
            "GModContentSettings.swift",
            "GModDermaMenuModel.swift",
            "GModDynamicEntityMetalSceneBuilder.swift",
            "GModFirstPersonViewModelMetalSceneBuilder.swift",
            "GModGUIHost.swift",
            "GModGameForegroundSurfaceCapturePolicy.swift",
            "GModGameInputMailboxes.swift",
            "GModGamePresentationReducer.swift",
            "GModGameSessionModel.swift",
            "GModHardwareInput.swift",
            "GModHomeMenuView.swift",
            "GModInputVideoSettings.swift",
            "GModLoadingPage.swift",
            "GModMainView.swift",
            "GModMenuAudio.swift",
            "GModMenuCommands.swift",
            "GModMenuLocalization.swift",
            "GModMenuObservableSettings.swift",
            "GModOptionBindings.swift",
            "GModPermissionStore.swift",
            "GModPlaygroundContent.swift",
            "GModStudioAnimatedMetalResourceAdapter.swift",
            "GModTouchInput.swift",
            "GModUtilityWindows.swift",
            "GModWorkshopSection.swift",
            "Lua51ConformanceRunner.swift",
        ],
        sources: ["ReadyRoot.swift"],
        resources: [.process("Resources")],
        linkerSettings: [
            .linkedLibrary("sqlite3"),
            .linkedFramework("CoreFoundation"),
            .linkedFramework("CoreGraphics"),
            .linkedFramework("CoreText"),
            .linkedFramework("ImageIO")
        ]
    )
]
#endif

let package = Package(
    name: "GModCore",

    platforms: [
        .iOS(.v16)
    ],

    products: products,

    targets: targets
)
