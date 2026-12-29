import Foundation
import XCTest
import GModLua
@testable import GModEngine
@testable import GModGameSession

final class GModImpactPlaybackTests: XCTestCase {
    private func contact(tick: UInt64 = 1, entry: Int = 20, serial: Int = 17, reversed: Bool = false)
        throws -> SourceDeterministicPhysicsEnvironment.ContactSnapshot {
        let prop = try SourcePhysicsBodyID(entityIdentity: .init(
            handle: SourceBaseHandle(entryIndex: entry, serialNumber: serial)), solidIndex: 0)
        let world = try SourcePhysicsBodyID(entityIdentity: .init(
            handle: SourceBaseHandle(entryIndex: 0, serialNumber: 0)), solidIndex: 0)
        return .init(firstBodyID: reversed ? world : prop, secondBodyID: reversed ? prop : world,
            firstMaterialIndex: reversed ? 0 : 1, secondMaterialIndex: reversed ? 1 : 0,
            normal: .init(0, 0, reversed ? 1 : -1), position: .init(0, 0, -20),
            penetration: 0, simulationTick: tick)
    }

    func testOnlyClosingMotionAtTheContactMakesAnImpact() throws {
        let face = try contact()
        let vertices = [SourceVector3(0,0,0), SourceVector3(1,0,0), SourceVector3(0,1,0), SourceVector3(0,0,1)]
        let triangles = try [(0,2,1), (0,1,3), (0,3,2), (1,2,3)].map {
            try SourcePhysicsIndexedTriangle(first: $0.0, second: $0.1, third: $0.2, materialIndex: 1)
        }
        let shape = try SourcePhysicsShapeSnapshot(topology: .convexParts,
            parts: [SourcePhysicsMeshPartSnapshot(vertices: vertices, triangles: triangles)])
        let creation = try SourcePhysicsBodyCreationCommand(bodyID: face.firstBodyID, shape: shape,
            massProperties: SourcePhysicsMassProperties(massKilograms: 10, principalInertia: .init(2,4,8)),
            transform: .init(origin: .zero, angles: .zero), linearVelocity: .init(80, 10, -240),
            angularVelocity: .zero, damping: .zero, motionType: .dynamicBody, materialIndex: 1,
            isGravityEnabled: true, isCollisionEnabled: true, startsAwake: true)
        var state = SourceDeterministicPhysicsEnvironment.BodyState.fresh(creation, tick: 0)
        let impact = try XCTUnwrap(SourcePhysicsImpact(face, incoming: [face.firstBodyID: state]))
        XCTAssertEqual(impact.speed, 240)
        XCTAssertTrue(impact.sourceIsFirst)
        let reversed = try XCTUnwrap(SourcePhysicsImpact(contact(reversed: true), incoming: [face.firstBodyID: state]))
        XCTAssertEqual(reversed.speed, 240)
        XCTAssertFalse(reversed.sourceIsFirst)
        for z: Float in [0, 240, -9] {
            state.linearVelocity = .init(900, 0, z)
            XCTAssertNil(SourcePhysicsImpact(face, incoming: [face.firstBodyID: state]))
        }
        state.linearVelocity = .init(0, 0, -250)
        let other = try contact(entry: 21)
        var partner = state
        partner.linearVelocity = .init(0, 0, -210)
        let pair = SourceDeterministicPhysicsEnvironment.ContactSnapshot(firstBodyID: face.firstBodyID,
            secondBodyID: other.firstBodyID, firstMaterialIndex: 1, secondMaterialIndex: 1,
            normal: face.normal, position: face.position, penetration: 0, simulationTick: 1)
        XCTAssertNil(SourcePhysicsImpact(pair, incoming: [face.firstBodyID: state, other.firstBodyID: partner]))
    }

    func testMultipleContactsCooldownAndGenerationReuse() throws {
        var playback = GModImpactPlayback(materials: nil, world: nil, worldSurfaces: [])
        func hit(_ tick: UInt64, _ speed: Float, serial: Int = 17, reversed: Bool = false) throws -> SourcePhysicsImpact {
            try XCTUnwrap(SourcePhysicsImpact(contact: contact(tick: tick, serial: serial, reversed: reversed),
                                            closingSpeed: speed, sourceIsFirst: !reversed))
        }
        let first = try playback.select([hit(1, 80), hit(1, 230, reversed: true), hit(1, 210)], tick: 1)
        XCTAssertEqual(first.map(\.speed), [230])
        XCTAssertTrue(try playback.select([hit(2, 110)], tick: 2).isEmpty)
        XCTAssertEqual(try playback.select([hit(3, 100, serial: 18)], tick: 3).count, 1)
        XCTAssertEqual(try playback.select([hit(8, 110)], tick: 8).count, 1)
        let many = try (100...120).map {
            try XCTUnwrap(SourcePhysicsImpact(contact: contact(tick: 9, entry: $0),
                                            closingSpeed: Float($0), sourceIsFirst: true))
        }
        XCTAssertEqual(playback.select(many, tick: 9).map(\.speed), [120,119,118,117,116,115,114,113])
    }

    func testMountedHardnessAndVelocityChooseInheritedImpactSounds() throws {
        let files = SourceSearchPathFileSystem()
        let provider = try SourceMemoryFileProvider(utf8Files: [
            "scripts/surfaceproperties_manifest.txt": """
                surfaceproperties_manifest { "file" "scripts/surfaceproperties.txt" }
                """,
            "scripts/surfaceproperties.txt": """
                "default" { "density" "2000" "elasticity" "0.25" "friction" "0.8" "dampening" "0.0"
                            "audiohardnessfactor" "1.0" "impacthardthreshold" "0.5" }
                "wood" { "impacthard" "Box.Hard" "impactsoft" "Box.Soft" "audiohardminvelocity" "120" }
                "crate" { "base" "wood" }
                "sand" { "audiohardnessfactor" "0.25" }
                """
        ])
        try files.addSearchPath(provider: provider, name: "impact-audio", pathIDs: ["GAME"])
        let catalog = try GModPlayerSurfaceCatalog(files: files, properties: SourceSurfacePropertiesLoader.load(from: files))
        XCTAssertEqual(catalog.impactScript(source: "crate", target: "default", speed: 300), "Box.Hard")
        XCTAssertEqual(catalog.impactScript(source: "crate", target: "default", speed: 100), "Box.Soft")
        XCTAssertEqual(catalog.impactScript(source: "crate", target: "sand", speed: 300), "Box.Soft")
        XCTAssertNil(catalog.impactScript(source: "crate", target: "default_silent", speed: 300))
    }

    func testMountedFallingCratePlaysWoodAtActualImpactAndSettlesQuietly() throws {
        guard let path = ProcessInfo.processInfo.environment["GMOD_CONTENT_PACK_DIAGNOSTIC_PATH"],
              !path.isEmpty else { throw XCTSkip("Requires the mounted playable ZIP") }
        let game = try GModPlayableSession(configuration: .init(
            map: .flatgrass, contentPackURL: URL(fileURLWithPath: path)), logger: { _, _ in })
        defer { _ = try? game.close() }
        _ = try game.runFixedTick()
        _ = try game.drainClientGameplaySoundEvents()
        try game.serverRuntime.execute("""
            local p = Player(\(game.configuration.playerUserID))
            local box = ents.Create("prop_physics")
            box:SetModel("models/props_junk/wood_crate001a.mdl")
            box:SetPos(p:GetPos()+Vector(96,0,128))
            box:Spawn()
            """, sourceName: "=(crate drop)")
        var hits = [Int]()
        for step in 1...88 {
            _ = try game.runFixedTick()
            let impacts = game.physicsEnvironment.latestImpacts
            let sounds = try game.drainClientGameplaySoundEvents().filter {
                $0.sound.utf8String.lowercased().hasPrefix("physics/wood/")
            }
            XCTAssertLessThanOrEqual(sounds.count, 1)
            for sound in sounds {
                let impact = try XCTUnwrap(impacts.first { Double($0.contact.position.z) == sound.z })
                XCTAssertEqual(sound.x, Double(impact.contact.position.x))
                XCTAssertEqual(sound.y, Double(impact.contact.position.y))
                XCTAssertGreaterThan(sound.volume, 0)
                XCTAssertLessThanOrEqual(sound.volume, 1)
                let data = try game.clientFileSystem.readFile(at: "sound/" + sound.sound.utf8String)
                XCTAssertEqual(Data(data.prefix(4)), Data("RIFF".utf8))
                hits.append(step)
            }
        }
        XCTAssertFalse(hits.isEmpty)
        XCTAssertTrue(hits.allSatisfy { $0 > 1 && $0 < 80 }, "Unexpected landing times \(hits)")
        for (a, b) in zip(hits, hits.dropFirst()) { XCTAssertGreaterThanOrEqual(b - a, 7) }
    }
}
