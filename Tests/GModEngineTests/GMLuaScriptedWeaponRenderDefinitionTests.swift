import Foundation
import GModEngine
import GModLua
import XCTest

final class GMLuaScriptedWeaponRenderDefinitionTests: XCTestCase {
    func testNativeWeaponNeedsMountedScriptAndCompleteHandsModel() throws {
        let files = try LuaMemoryFileSystem(initialFiles: [
            "scripts/weapon_357.txt": Data("""
                WeaponData {
                    viewmodel "models/weapons/v_357.mdl"
                    playermodel "models/weapons/w_357.mdl"
                }
                """.utf8),
            "models/weapons/c_357.mdl": Data(),
            "models/weapons/c_357.vvd": Data()
        ])
        let runtime = GMLuaRuntime(realm: .client, logger: { _ in }, virtualFileSystem: files)
        defer { runtime.close() }
        try runtime.execute("weapons = { Get = function(name) return nil end }")
        XCTAssertThrowsError(try runtime.scriptedWeaponRenderDefinition(className: "unknown"))
        let original = try runtime.scriptedWeaponRenderDefinition(className: "weapon_357")
        XCTAssertEqual(original.viewModel?.path, "models/weapons/v_357.mdl")
        XCTAssertFalse(original.useHands)
        try files.writeFile(Data(), at: "models/weapons/c_357.dx90.vtx")
        let hands = try runtime.scriptedWeaponRenderDefinition(className: "weapon_357")
        XCTAssertEqual(hands.viewModel?.path, "models/weapons/c_357.mdl")
        XCTAssertTrue(hands.useHands)
        XCTAssertEqual(hands.worldModel?.path, "models/weapons/w_357.mdl")
        XCTAssertEqual(hands.viewModelFieldOfViewDegrees, 62)
        try runtime.execute("""
            function weapons.Get(name)
                return { ViewModel="", WorldModel="", ViewModelFOV=57 }
            end
            """)
        let override = try runtime.scriptedWeaponRenderDefinition(className: "weapon_357")
        XCTAssertNil(override.viewModel)
        XCTAssertNil(override.worldModel)
        XCTAssertEqual(override.viewModelFieldOfViewDegrees, 57)
    }

    func testPhysgunRegistrationSuppliesTheMountedModelAndPreservesOverrides() throws {
        let files = try LuaMemoryFileSystem(initialFiles: [
            "scripts/weapon_physgun.txt": Data("""
                WeaponData {
                    viewmodel "models/weapons/v_Physics.mdl"
                    playermodel "models/weapons/w_Physics.mdl"
                }
                """.utf8),
            "models/weapons/c_superphyscannon.mdl": Data(),
            "models/weapons/c_superphyscannon.vvd": Data(),
            "models/weapons/c_superphyscannon.dx90.vtx": Data()
        ])
        let runtime = GMLuaRuntime(realm: .client, logger: { _ in }, virtualFileSystem: files)
        defer { runtime.close() }
        try runtime.execute("""
            weapons = {}
            function weapons.Get(name) return weapons[name] end
            weapons.GetStored = weapons.Get
            function weapons.Register(definition, name) weapons[name] = definition end
            """)
        XCTAssertTrue(try SourceCanonicalPhysgunWeaponDefinition.install(into: runtime))
        let result = try runtime.scriptedWeaponRenderDefinition(className: "weapon_physgun")
        XCTAssertEqual(result.viewModel?.path, "models/weapons/c_superphyscannon.mdl")
        XCTAssertEqual(result.worldModel?.path, "models/weapons/w_physics.mdl")
        XCTAssertTrue(result.useHands)
        try runtime.execute("weapons.weapon_physgun.ViewModel = ''")
        XCTAssertFalse(try SourceCanonicalPhysgunWeaponDefinition.install(into: runtime))
        XCTAssertNil(try runtime.scriptedWeaponRenderDefinition(className: "weapon_physgun").viewModel)
    }

    func testReadsInheritedWeaponRenderFieldsFromWeaponsGet() throws {
        let runtime = GMLuaRuntime(realm: .client, logger: { _ in })
        defer { runtime.close() }
        try runtime.execute(
            """
            weapons = {}
            function weapons.Get(name)
                assert(name == "gmod_tool")
                return {
                    ViewModel = "models/weapons/c_toolgun.mdl",
                    WorldModel = "models/weapons/w_toolgun.mdl",
                    ViewModelFOV = 62
                }
            end
            """
        )

        XCTAssertEqual(
            try runtime.scriptedWeaponRenderDefinition(className: "gmod_tool"),
            GMLuaScriptedWeaponRenderDefinition(
                className: "gmod_tool",
                viewModel: SourceEntityModelReference(
                    "models/weapons/c_toolgun.mdl"
                ),
                worldModel: SourceEntityModelReference(
                    "models/weapons/w_toolgun.mdl"
                ),
                viewModelFieldOfViewDegrees: 62
            )
        )
    }

    func testPreservesIntentionalEmptyWorldModelWithoutFallback() throws {
        let runtime = GMLuaRuntime(realm: .client, logger: { _ in })
        defer { runtime.close() }
        try runtime.execute(
            """
            weapons = {}
            function weapons.Get(name)
                return {
                    ViewModel = "models/weapons/c_arms.mdl",
                    UseHands = true,
                    WorldModel = "",
                    ViewModelFOV = 54
                }
            end
            """
        )

        let definition = try runtime.scriptedWeaponRenderDefinition(
            className: "weapon_fists"
        )
        XCTAssertEqual(
            definition.viewModel,
            SourceEntityModelReference("models/weapons/c_arms.mdl")
        )
        XCTAssertNil(definition.worldModel)
        XCTAssertEqual(definition.viewModelFieldOfViewDegrees, 54)
        XCTAssertTrue(definition.useHands)
    }

    func testRejectsMissingOrInvalidViewModelFOV() throws {
        let runtime = GMLuaRuntime(realm: .client, logger: { _ in })
        defer { runtime.close() }
        try runtime.execute(
            """
            weapons = {}
            function weapons.Get(name)
                return {
                    ViewModel = "models/weapons/c_pistol.mdl",
                    WorldModel = "models/weapons/w_pistol.mdl",
                    ViewModelFOV = 180
                }
            end
            """
        )

        XCTAssertThrowsError(
            try runtime.scriptedWeaponRenderDefinition(
                className: "weapon_pistol"
            )
        ) { error in
            XCTAssertEqual(
                error as? GMLuaScriptedWeaponRenderDefinitionError,
                .invalidViewModelFieldOfView(
                    className: "weapon_pistol",
                    value: 180
                )
            )
        }
    }
}
