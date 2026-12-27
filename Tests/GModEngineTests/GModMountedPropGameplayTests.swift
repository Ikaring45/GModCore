import Foundation
import XCTest
import GModEngine
import GModLua
import GModGameAssets
@testable import GModGameSession

final class GModMountedPropGameplayTests: XCTestCase {
    private var crate: String { "models/props_junk/wood_crate001a.mdl" }

    private func packURL() throws -> URL {
        guard let path = ProcessInfo.processInfo.environment["GMOD_CONTENT_PACK_DIAGNOSTIC_PATH"] else {
            throw XCTSkip("Requires the mounted playable ZIP")
        }
        return URL(fileURLWithPath: path)
    }

    func testMountedRigidSolidsReadAuthoredMassLedgesAndChecksum() throws {
        let pack = try GarrysPADContentPack(url: packURL())
        let source = try GModContentPackAssetSource(pack: pack)
        let repo = GModStudioModelRepository(reader: source)
        let table = try SourcePhysicsMaterialNameTable(entries: [
            .init(name: "default", materialIndex: 0), .init(name: "Wood_Crate", materialIndex: 19)
        ])
        let resolver = try GModAttestedPropPhysicsAssetResolver(repository: repo, attestedAssets: [], mountedMaterials: table)
        let cases: [(String,Float,Int)] = [
            ("props_junk/wood_crate001a", 30, 1), ("props_c17/oildrum001", 30, 1),
            ("maxofs2d/button_06", 3, 1), ("props_c17/FurnitureChair001a", 10, 15),
            ("props_junk/metal_paintcan001a", 7, 1), ("props_c17/canister01a", 60, 1),
            ("props_junk/garbage_metalcan001a", 1, 1), ("hunter/blocks/cube1x1x1", 64, 1),
            ("props_c17/furnituretable001a", 60, 6), ("props_phx/construct/metal_plate1", 50, 1)
        ]
        for (stem,mass,count) in cases {
            let result = resolver.resolve(.init("models/" + stem + ".mdl"))
            guard case let .valid(model) = result else { return XCTFail("\(stem) \(result)") }
            XCTAssertEqual(model.bodyDefinition.shape.parts.count, count)
            XCTAssertEqual(model.bodyDefinition.massProperties.massKilograms, mass)
            XCTAssertTrue(model.bodyDefinition.isCollisionEnabled)
            XCTAssertTrue(model.bodyDefinition.isGravityEnabled)
            XCTAssertGreaterThan(model.collisionProperty.maxs.z, model.collisionProperty.mins.z)
            if stem.contains("oildrum") {
                XCTAssertEqual(model.bodyDefinition.massProperties.massCenterLocal.z, 22.5, accuracy: 0.001)
            }
        }
        let valid = try XCTUnwrap(resolver.resolve(.init(crate.uppercased())).asset)
        XCTAssertEqual(valid.identity.origin, .mountedPHY(surface: "wood_crate"))
        XCTAssertEqual(valid.identity.materialIndex, 19)
        XCTAssertEqual(resolver.cachedResolutionCount, cases.count)
        XCTAssertNil(resolver.resolve(.init("models/../bad.mdl")).asset)
        XCTAssertNil(resolver.resolve(.init("models/props_junk/not_a_file.mdl")).asset)
        XCTAssertNil(resolver.resolve(.init("models/humans/group01/male_07.mdl")).asset)
        let mdl = try XCTUnwrap(source.data(for: crate))
        var phy = try XCTUnwrap(source.data(for: crate.replacingOccurrences(of: ".mdl", with: ".phy")))
        func decode(_ bytes: Data) throws -> SourceAttestedPropPhysicsAsset {
            try .mountedPHY(normalizedModelPath: crate, mdl: mdl, phy: bytes, studioChecksum: valid.studioChecksum,
                            mdlSHA256: valid.mdlSHA256, phySHA256: valid.phySHA256, materials: table)
        }
        XCTAssertThrowsError(try decode(phy.prefix(44)))
        phy[12] ^= 1
        XCTAssertThrowsError(try decode(phy))
        phy[12] ^= 1
        phy[20] ^= 1
        XCTAssertThrowsError(try decode(phy))
        let manifestOnly = try GModAttestedPropPhysicsAssetResolver(repository: repo, attestedAssets: [])
        XCTAssertEqual(manifestOnly.resolve(.init(crate)), .invalid(.notAttested(crate)))
    }

    func testMountedQSpawnGrabMoveFreezeReloadAndUndo() throws {
        let session = try GModPlayableSession(configuration: .init(map: .flatgrass, contentPackURL: packURL()),
                                               logger: { _, _ in })
        defer { _ = try? session.close() }
        _ = try session.updateViewport(width: 1280, height: 920)
        let aim = SourceQAngle(pitch: 25, yaw: 0)
        _ = try session.runFixedTick(movementInput: .init(viewAngles: aim))
        XCTAssertEqual(try session.requestWeaponSelection(className: "weapon_physgun"), "weapon_physgun")
        _ = try session.runFixedTick(movementInput: .init(viewAngles: aim))
        try session.serverRuntime.execute("""
            assert(util.IsValidProp('\(crate)'))
            assert(not util.IsValidProp('models/props_junk/never_existed.mdl'))
            """, sourceName: "=(mounted prop eligibility)")
        try session.setSpawnMenuOpen(true)
        for _ in 0..<16 {
            let tick = try session.runFixedTick(movementInput: .init(viewAngles: aim))
            XCTAssertTrue(tick.client.timerFailures.isEmpty)
        }
        let registry = try XCTUnwrap(session.clientRuntime.vguiRegistry)
        for _ in 0..<8 { _ = try session.renderClientVGUIFrame() }
        let view = try XCTUnwrap(session.clientRuntime.screenMetrics?.viewport)
        let tree = registry.renderTree(viewportWidth: view.width, viewportHeight: view.height)
        let icons = tree.filter {
            $0.requestedClassName == "SpawnIcon" && $0.clipRect.width > 30 && $0.clipRect.height > 30
        }
        XCTAssertFalse(icons.isEmpty, "Mounted Props must be reachable from the visible Q tab")
        let thumbnail = "spawnicons/models/props_junk/wood_crate001a.png"
        XCTAssertTrue(registry.modelImageStateSnapshots.contains {
            $0.previewState == .mountedPNG(LuaString(thumbnail))
        })
        let png = try session.clientMaterialResolver.resolve(named: thumbnail)
        XCTAssertFalse(try XCTUnwrap(png.rgbaBytes).isEmpty)
        var clicked = false
        for (index, icon) in icons.enumerated() {
            let x = icon.frame.x + icon.frame.width / 2
            let y = icon.frame.y + icon.frame.height / 2
            let t = Double(index + 1)
            let hover = try session.dispatchClientVGUIPointerEvent(x: x, y: y, phase: .moved, timestamp: t)
            guard hover.hitPanelIdentifier == icon.identifier else { continue }
            let value = try session.clientRuntime.executeReturningValues(
                "return vgui.GetHoveredPanel():GetModelName()", sourceName: "=(mounted pointer target)")
            guard value.first?.printable == crate else { continue }
            let press = try session.dispatchClientVGUIPointerEvent(x: x, y: y, phase: .began, timestamp: t + 0.1)
            let release = try session.dispatchClientVGUIPointerEvent(x: x, y: y, phase: .ended, timestamp: t + 0.2)
            XCTAssertTrue(press.callbackNames.contains("OnMousePressed"))
            XCTAssertTrue(release.callbackNames.contains("OnMouseReleased"))
            clicked = true
            break
        }
        XCTAssertTrue(clicked)
        try session.setSpawnMenuOpen(false)
        let spawned = try session.runFixedTick(movementInput: .init(viewAngles: aim))
        XCTAssertEqual(spawned.actionFailures, [])
        let prop = try XCTUnwrap(session.clientCanonicalEntitySnapshots.first { $0.kind == .propPhysics })
        XCTAssertEqual(prop.model?.path, crate)
        let scene = try XCTUnwrap(session.clientDynamicEntityRenderScene(ifChangedFrom: nil))
        XCTAssertTrue(scene.issues.isEmpty, "\(scene.issues)")
        XCTAssertTrue(scene.instances.contains { $0.identity == prop.identity })
        XCTAssertTrue(scene.resources.contains { !$0.model.indices.isEmpty })
        try session.serverRuntime.execute("""
            local phys = Entity(\(prop.identity.entryIndex)):GetPhysicsObject()
            assert(IsValid(phys) and phys:GetMass() == 30)
            assert(phys:IsMotionEnabled())
            local ent = phys:GetEntity()
            assert(ent:IsSolid() and ent:GetSolid() == 6 and ent:GetSolidFlags() == 0)
            assert(ent:GetPhysicsObjectCount() == 1 and ent:GetPhysicsObjectNum(0) == phys)
            assert(math.abs(phys:GetInvMass()*30-1)<0.00001)
            assert(math.abs(phys:GetInvInertia().x*phys:GetInertia().x-1)<0.00001)
            assert(phys:GetEnergy() >= 0)
            assert(phys:GetMaterial():lower() == 'wood_crate',phys:GetMaterial())
            local convexes,mesh = phys:GetMeshConvexes(), phys:GetMesh()
            assert(#convexes == 1 and #convexes[1] == #mesh and #mesh % 3 == 0)
            assert(isvector(mesh[1].pos) and isvector(mesh[1].normal))
            assert(phys:GetSurfaceArea() > 9000 and phys:GetSurfaceArea() < 10000)
            assert(math.abs(phys:GetVolume()-62976.68)<2, tostring(phys:GetVolume()))
            """, sourceName: "=(mounted body)")
        func target() throws -> SourceQAngle {
            let frame = session.sourceAdapter.canonicalEntitySnapshots
            let player = try XCTUnwrap(frame.first { $0.kind == .player })
            let item = try XCTUnwrap(frame.first { $0.identity == prop.identity })
            let v = item.transform.origin - (player.transform.origin + player.viewOffset)
            return .init(pitch: -atan2(v.z,sqrt(v.x*v.x + v.y*v.y))*180 / .pi,
                         yaw: atan2(v.y,v.x)*180 / .pi)
        }
        let look = try target()
        let grab = try session.runFixedTick(movementInput: .init(viewAngles: look, buttons: [.attack]))
        XCTAssertEqual(grab.physgunGameplay.failures, [])
        guard grab.physgunGameplay.events.contains(where: { $0.kind == .pickup && $0.entity == prop.identity })
        else { return XCTFail("No pickup \(grab.physgunGameplay), prop \(prop.transform), aim \(look)") }
        _ = try session.runClientFrame()
        XCTAssertTrue(session.latestClientPhysgunDisplay.items.contains {
            $0.entity == prop.identity && $0.drawsDefaultEffects
        })
        let up = SourceQAngle(pitch: -8, yaw: 4)
        let move = try session.runFixedTick(movementInput: .init(viewAngles: up, buttons: [.attack,.use],
            physgunManipulation: .init(distanceDeltaSourceUnits: 16, rotationDelta: .init(pitch: 0, yaw: 12))))
        XCTAssertEqual(move.physgunGameplay.failures, [])
        for event in [SourceCanonicalPhysgunEventKind.move, .rotated, .distanceChanged] {
            XCTAssertTrue(move.physgunGameplay.events.contains { $0.kind == event }, "\(move.physgunGameplay)")
        }
        for _ in 0..<10 {
            _ = try session.runFixedTick(movementInput: .init(viewAngles: up, buttons: [.attack]))
        }
        let freeze = try session.runFixedTick(movementInput: .init(viewAngles: up, buttons: [.attack,.attack2]))
        XCTAssertEqual(freeze.physgunGameplay.failures, [])
        XCTAssertTrue(freeze.physgunGameplay.events.contains { $0.kind == .freeze })
        func origin() throws -> SourceVector3 {
            try XCTUnwrap(session.clientCanonicalEntitySnapshots.first { $0.identity == prop.identity }).transform.origin
        }
        let fixed = try origin()
        XCTAssertGreaterThan(fixed.z, prop.transform.origin.z + 5)
        for _ in 0..<5 { _ = try session.runFixedTick() }
        XCTAssertEqual(try origin(), fixed)
        let reload = try session.runFixedTick(movementInput: .init(viewAngles: target(), buttons: [.reload]))
        XCTAssertEqual(reload.physgunGameplay.failures, [])
        XCTAssertTrue(reload.physgunGameplay.events.contains { $0.kind == .unfreeze }, "\(reload.physgunGameplay)")
        for _ in 0..<5 { _ = try session.runFixedTick() }
        XCTAssertLessThan(try origin().z, fixed.z)
        let regrab = try session.runFixedTick(movementInput: .init(viewAngles: target(), buttons: [.attack]))
        XCTAssertTrue(regrab.physgunGameplay.events.contains { $0.kind == .pickup })
        let dropped = try session.runFixedTick()
        XCTAssertTrue(dropped.physgunGameplay.events.contains { $0.kind == .drop })
        try session.clientRuntime.execute("RunConsoleCommand('undo')", sourceName: "=(mounted undo)")
        for _ in 0..<3 { _ = try session.runFixedTick() }
        XCTAssertFalse(session.clientCanonicalEntitySnapshots.contains { $0.identity == prop.identity })
    }

    func testMountedToolgunWorldConstraintsAndRemoval() throws {
        let session = try GModPlayableSession(configuration: .init(map: .construct, contentPackURL: packURL()),
                                               logger: { _, _ in })
        defer { _ = try? session.close() }
        let aim = SourceQAngle(pitch: 27, yaw: 0)
        _ = try session.runFixedTick(movementInput: .init(viewAngles: aim))
        try session.clientRuntime.execute("RunConsoleCommand('gm_spawn','\(crate)','0','')",
                                         sourceName: "=(mounted tool target)")
        let spawned = try session.runFixedTick(movementInput: .init(viewAngles: aim))
        XCTAssertEqual(spawned.actionFailures, [])
        let prop = try XCTUnwrap(session.clientCanonicalEntitySnapshots.first { $0.kind == .propPhysics })
        func target() throws -> SourceQAngle {
            let frame = session.sourceAdapter.canonicalEntitySnapshots
            let player = try XCTUnwrap(frame.first { $0.kind == .player })
            let item = try XCTUnwrap(frame.first { $0.identity == prop.identity })
            let v = item.transform.origin - (player.transform.origin + player.viewOffset)
            return .init(pitch: -atan2(v.z,sqrt(v.x*v.x + v.y*v.y))*180 / .pi, yaw: atan2(v.y,v.x)*180 / .pi)
        }
        func equip(_ mode: String) throws {
            try session.executeClientConsoleCommandLine("gmod_tool \(mode)")
            for _ in 0..<3 { _ = try session.runFixedTick() }
            try session.serverRuntime.execute("""
                local weapon = Player(\(session.configuration.playerUserID)):GetActiveWeapon()
                assert(weapon:GetClass() == "gmod_tool" and weapon:GetMode() == "\(mode)")
                """, sourceName: "=(mounted tool selection)")
        }
        for mode in ["weld","rope","ballsocket","slider","axis"] {
            try equip(mode)
            let buttons: SourceInputButtons = mode == "axis" ? [.attack2] : [.attack]
            let first = try session.runFixedTick(movementInput: .init(viewAngles: target(), buttons: buttons))
            XCTAssertEqual(first.weaponGameplay.failures, [], mode)
            _ = try session.runFixedTick()
            let second = try session.runFixedTick(movementInput: .init(viewAngles: .init(pitch: 55,yaw: 85), buttons: buttons))
            XCTAssertEqual(second.weaponGameplay.failures, [], mode)
            switch mode {
            case "weld":
                let weld = try XCTUnwrap(second.propPhysics.fixedConstraints.first)
                XCTAssertEqual(weld.attachedBodyID.entityIdentity, prop.identity)
            case "rope":
                XCTAssertEqual(second.propPhysics.lengthConstraints.count, 1)
                XCTAssertTrue(second.dynamics.sandbox.lines.contains { $0.kind == .rope })
            default:
                XCTAssertEqual(second.propPhysics.jointConstraints.count, 1, mode)
            }
            _ = try session.runFixedTick()
            let removed = try session.runFixedTick(movementInput: .init(viewAngles: target(), buttons: [.reload]))
            XCTAssertEqual(removed.weaponGameplay.failures, [], mode)
            XCTAssertTrue(removed.propPhysics.fixedConstraints.isEmpty, mode)
            XCTAssertTrue(removed.propPhysics.lengthConstraints.isEmpty, mode)
            XCTAssertTrue(removed.propPhysics.jointConstraints.isEmpty, mode)
            XCTAssertFalse(removed.dynamics.sandbox.lines.contains { $0.kind == .rope })
        }
        for (mode, commands, check) in [
            ("colour", ["colour_r 7", "colour_g 100", "colour_b 145"],
             "local c = ent:GetColor() assert(c.r == 7 and c.g == 100 and c.b == 145)"),
            ("material", ["material_override models/debug/debugwhite"],
             "assert(ent:GetMaterial() == 'models/debug/debugwhite')"),
            ("physprop", ["physprop_material metal"],
             "assert(ent:GetPhysicsObject():GetMaterial():lower() == 'metal')")
        ] {
            for command in commands { try session.executeClientConsoleCommandLine(command) }
            try equip(mode)
            let press = try session.runFixedTick(movementInput: .init(viewAngles: target(), buttons: [.attack]))
            XCTAssertEqual(press.weaponGameplay.failures, [], mode)
            _ = try session.runFixedTick()
            try session.serverRuntime.execute("local ent = Entity(\(prop.identity.entryIndex)) " + check,
                                              sourceName: "=(mounted \(mode) result)")
            _ = try session.runFixedTick(movementInput: .init(viewAngles: target(), buttons: [.reload]))
        }
        try equip("axis")
        let start = try session.runFixedTick(movementInput: .init(viewAngles: target(), buttons: [.attack]))
        XCTAssertEqual(start.weaponGameplay.failures, [])
        let ghost = try XCTUnwrap(session.sourceAdapter.canonicalEntitySnapshots.first {
            $0.kind == .propPhysics && $0.identity != prop.identity
        })
        XCTAssertTrue(ghost.isNotSolid)
        XCTAssertEqual(ghost.moveType, .none)
        XCTAssertNil(session.sourceAdapter.primaryCanonicalPhysicsObject(for: ghost.identity))
        try session.serverRuntime.execute("""
            local ghost = Entity(\(ghost.identity.entryIndex))
            assert(ghost.IsToolGhost and ghost:GetColor().a == 150)
            assert(not IsValid(ghost:GetPhysicsObject()) and ghost:GetPhysicsObjectCount() == 0)
            """, sourceName: "=(axis preview)")
        let surface = SourceQAngle(pitch: 55, yaw: 85)
        let preview = try session.runFixedTick(movementInput: .init(viewAngles: surface))
        XCTAssertEqual(preview.weaponGameplay.failures, [])
        let done = try session.runFixedTick(movementInput: .init(viewAngles: surface, buttons: [.attack]))
        XCTAssertEqual(done.weaponGameplay.failures, [])
        XCTAssertEqual(done.propPhysics.jointConstraints.count, 1)
        XCTAssertFalse(session.clientCanonicalEntitySnapshots.contains { $0.identity == ghost.identity })
        _ = try session.runFixedTick()
        _ = try session.runFixedTick(movementInput: .init(viewAngles: target(), buttons: [.reload]))
        try equip("remover")
        let press = try session.runFixedTick(movementInput: .init(viewAngles: target(), buttons: [.attack]))
        XCTAssertEqual(press.weaponGameplay.failures, [])
        // The supplied remover immediately disables collisions and uses
        // timer.Simple(1, ...) before invalidating the entity handle.
        XCTAssertTrue(session.sourceAdapter.canonicalEntitySnapshots.contains {
            $0.identity == prop.identity && $0.isNotSolid
        })
        for _ in 0..<70 { _ = try session.runFixedTick() }
        XCTAssertFalse(session.clientCanonicalEntitySnapshots.contains { $0.identity == prop.identity })
    }
}
