#if !canImport(PADIVP)
import Foundation
import XCTest
import GModLua
@testable import GModEngine
@testable import GModGameSession

final class SourceConstraintBreakSoundTests: XCTestCase {
    private func makeSession(useDefaults: Bool) throws -> GModPlayableSession {
        let model = SourceEntityModelReference("models/props/breakable_rope_fixture.mdl")
        let asset = try makeAttestedPropPhysicsTestAsset(
            modelPath: model.path,
            bodyBehavior: SourceAttestedPropPhysicsBodyBehavior(
                motionType: .dynamicBody, damping: .zero,
                isGravityEnabled: false, isCollisionEnabled: false, startsAwake: true
            )
        )
        let session = try GModPlayableSession(
            configuration: .init(map: .construct, useDefaultConstraintSounds: useDefaults), textMeasurer: nil,
            logger: { _, _ in }, worldWalkCollisionProvider: nil,
            canonicalModelValidator: { requested, kind in
                requested == model && kind == .propPhysics ? .valid : .invalid
            },
            canonicalPropPhysicsAssetResolverForTesting:
                makeAttestedPropPhysicsTestResolver(asset: asset)
        )
        for (name, x) in [("LEFT", Float(0)), ("RIGHT", Float(24))] {
            var state = SourceCanonicalEntityState.defaults(for: .propPhysics)
            state.model = model
            state.transform.origin = SourceVector3(x, 0, 100)
            let prop = try session.sourceAdapter.createCanonicalEntity(
                kind: .propPhysics, state: state
            )
            _ = try session.sourceAdapter.spawnCanonicalEntity(prop.identity)
            _ = try session.sourceAdapter.activateCanonicalEntity(prop.identity)
            try session.serverRuntime.execute(
                "\(name) = Entity(\(prop.identity.entryIndex))",
                sourceName: "=(bind breakable rope endpoint)"
            )
        }
        _ = try session.runFixedTick()
        return session
    }

    func testAuthoredSoundUsesPhysicsMidpointAndOnBreakBeforeCleanup() throws {
        let session = try makeSession(useDefaults: false)
        defer { _ = try? session.close() }
        _ = try session.drainClientGameplaySoundEvents()
        try session.serverRuntime.execute(
            """
            local function connect()
                return constraint.Rope(LEFT, RIGHT, 0, 0,
                    Vector(0,0,0), Vector(0,0,0), 24, 0, 11, 2, "cable/rope", true)
            end
            LOUD = connect()
            LOUD:SetKeyValue("BreakSound", "test/authored_snap.wav")
            sound.Add({ name = "Break.Script", channel = 6, sound = "test/scripted.wav" })
            SCRIPTED = connect()
            SCRIPTED:SetKeyValue("breaksound", "Break.Script")
            SILENT = connect()
            NOTICES = 0
            hook.Add("OnBreak", "constraint-test", function(activator, caller)
                assert(activator == caller and (caller == LOUD or caller == SCRIPTED or caller == SILENT))
                NOTICES = NOTICES + 1
            end)
            RIGHT:GetPhysicsObject():SetVelocity(Vector(100,0,0))
            """, sourceName: "=(breaksound setup)"
        )
        let step = try session.runFixedTick().propPhysics
        XCTAssertEqual(step.brokenConstraintIDs.count, 3)
        let sounds = try session.drainClientGameplaySoundEvents()
        XCTAssertEqual(sounds.map { $0.sound.utf8String }, ["test/authored_snap.wav", "test/scripted.wav"])
        let sound = try XCTUnwrap(sounds.first)
        XCTAssertEqual(sound.sound.utf8String, "test/authored_snap.wav")
        let midpoint = step.bodies.reduce(0.0) { $0 + Double($1.transform.origin.x) } / 2
        XCTAssertEqual(sound.x, midpoint, accuracy: 0.0001)
        XCTAssertEqual(sound.z, 100, accuracy: 0.0001)
        XCTAssertEqual(sound.pitch, 100)
        XCTAssertEqual(sound.level, 75)
        XCTAssertEqual(sound.volume, 1)
        try session.serverRuntime.execute("assert(NOTICES == 3)", sourceName: "=(OnBreak events)")
        _ = try session.runFixedTick()
        XCTAssertTrue(try session.drainClientGameplaySoundEvents().isEmpty)
    }

    func testAppDefaultAndExplicitMuteAndManualDeletion() throws {
        let session = try makeSession(useDefaults: true)
        defer { _ = try? session.close() }
        _ = try session.drainClientGameplaySoundEvents()
        try session.serverRuntime.execute(
            """
            local function connect()
                return constraint.Rope(LEFT, RIGHT, 0, 0,
                    Vector(0,0,0), Vector(0,0,0), 24, 0, 11, 2, "cable/rope", true)
            end
            local deleted = connect()
            deleted:Remove()
            local muted = connect()
            muted:SetKeyValue("breaksound", "")
            local audible = constraint.Weld(LEFT, RIGHT, 0, 0, 11, false, false)
            assert(IsValid(audible))
            RIGHT:GetPhysicsObject():SetVelocity(Vector(100,0,0))
            """, sourceName: "=(app sounds and overrides)"
        )
        let step = try session.runFixedTick().propPhysics
        XCTAssertEqual(step.brokenConstraintIDs.count, 2)
        let sounds = try session.drainClientGameplaySoundEvents()
        XCTAssertEqual(sounds.map { $0.sound.utf8String }, [GModConstraintSound.weld])
    }

    func testOriginalBreakEffectsAreDeterministicBoundedMonoPCM() throws {
        for name in [GModConstraintSound.rope, GModConstraintSound.weld] {
            let path = "sound/" + name
            let data = try XCTUnwrap(GModConstraintSound.fallbackWAV(
                for: path, maximumByteCount: 64_000
            ))
            XCTAssertEqual(data.prefix(4), Data("RIFF".utf8))
            XCTAssertEqual(data[8..<12], Data("WAVE".utf8))
            XCTAssertEqual(data[22], 1)
            XCTAssertEqual(data[34], 16)
            XCTAssertTrue(data.dropFirst(44).contains { $0 != 0 })
            XCTAssertEqual(GModConstraintSound.fallbackWAV(
                for: path, maximumByteCount: UInt64(data.count)
            ), data)
            XCTAssertNil(GModConstraintSound.fallbackWAV(for: path, maximumByteCount: 44))
            if let directory = ProcessInfo.processInfo.environment["IVP_SOUND_DIR"], !directory.isEmpty {
                let root = URL(fileURLWithPath: directory, isDirectory: true)
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                let filename = URL(fileURLWithPath: name).lastPathComponent
                try data.write(to: root.appendingPathComponent(filename), options: .atomic)
            }
        }
        XCTAssertNil(GModConstraintSound.fallbackWAV(for: "sound/unknown.wav", maximumByteCount: 64_000))
    }
}
#endif
