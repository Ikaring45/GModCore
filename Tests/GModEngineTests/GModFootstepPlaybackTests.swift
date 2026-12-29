import XCTest
@testable import GModEngine
@testable import GModGameSession
import GModLua

final class GModFootstepPlaybackTests: XCTestCase {
    private func step(_ state: SourceWorldWalkState, _ steps: inout SourcePlayerFootsteps,
                      dt: Float = 1) -> SourcePlayerFootstep? {
        steps.advance(state: state, frameTime: dt, material: "C", hasLeftSound: true, hasRightSound: true)
    }

    func testFootAndKneeWaterUseAuthoredSurfacesSkipAndAlternate() throws {
        var state = SourceWorldWalkState(origin: .zero, velocity: .init(100, 0, 0), isOnGround: true)
        var steps = SourcePlayerFootsteps()
        state.waterLevel = .feet
        let shallow = try XCTUnwrap(step(state, &steps))
        XCTAssertEqual(shallow.kind.surfaceName, "water")
        XCTAssertEqual(shallow.foot, 0)
        XCTAssertEqual(shallow.volume, 0.2)
        state.waterLevel = .waist
        XCTAssertNil(step(state, &steps))
        let wade = try XCTUnwrap(step(state, &steps, dt: 0.015))
        XCTAssertEqual(wade.kind.surfaceName, "wade")
        XCTAssertEqual(wade.volume, 0.65)
        XCTAssertEqual(wade.foot, 1)
        XCTAssertEqual(steps.remainingMilliseconds, 600)
        XCTAssertNil(step(state, &steps, dt: 0.59))
        XCTAssertEqual(step(state, &steps)?.foot, 0)
        XCTAssertEqual(step(state, &steps)?.foot, 1)
        XCTAssertNil(step(state, &steps))
    }

    func testLadderAllowsVerticalMotionButDeadAndAirbornePlayersAreSilent() throws {
        var state = SourceWorldWalkState(origin: .zero, velocity: .init(0, 0, 65))
        var steps = SourcePlayerFootsteps()
        XCTAssertNil(step(state, &steps))
        state.moveType = .ladder
        let rung = try XCTUnwrap(step(state, &steps))
        XCTAssertEqual(rung.kind.surfaceName, "ladder")
        XCTAssertTrue(rung.walking)
        XCTAssertEqual(rung.volume, 0.5)
        XCTAssertEqual(steps.remainingMilliseconds, 450)
        state.movement.isDead = true
        XCTAssertNil(step(state, &steps))
    }

    func testWadePitchRangeAndInvalidDefinitions() {
        let parse = GModPlayerSurfaceCatalog.Sound.pitches
        XCTAssertEqual(parse("90, 110"), 90...110)
        XCTAssertEqual(parse("PITCH_NORM"), 100...100)
        XCTAssertEqual(parse("95"), 95...95)
        for bad in ["", "-1", "110,90", "0", "256", "90,", "1,2,3"] {
            XCTAssertNil(parse(bad))
        }
    }

    func testMountedScriptNamesPrefixesRangesAndInvalidPaths() throws {
        let files = SourceSearchPathFileSystem()
        let provider = try SourceMemoryFileProvider(utf8Files: [
            "scripts/game_sounds_manifest.txt": """
                "game_sounds_manifest" {
                    "precache_file" "scripts/broken.txt"
                    "declare_file" "scripts/test.txt"
                }
                """,
            "scripts/broken.txt": "Bad {",
            "scripts/test.txt": """
                "Weapon_Test.Single" {
                    "soundlevel" "SNDLVL_GUNFIRE" "pitch" "97,103" "volume" "0.5"
                    "rndwave" { "wave" ")weapons/a.wav" "wave" "*#weapons/b.wav" "wave" "../bad.wav" }
                }
                "Test.Drop" { "soundlevel" "SNDLVL_NORM" "wave" "physics/hit.wav" }
                """
        ])
        try files.addSearchPath(provider: provider, name: "sound-script-test", pathIDs: ["GAME"])
        let catalog = GModPlayerSurfaceCatalog(files: files, properties: nil)
        let gun = try XCTUnwrap(catalog.sound(named: "weapon_TEST.single"))
        XCTAssertEqual(gun.waves, ["weapons/a.wav", "weapons/b.wav"])
        XCTAssertEqual(gun.pitchRange, 97...103)
        XCTAssertEqual(gun.level, 140)
        XCTAssertEqual(gun.volume, 0.5)
        XCTAssertTrue(files.removeSearchPath(name: "sound-script-test"))
        XCTAssertEqual(try catalog.sound(named: "Test.Drop")?.level, 75)
        XCTAssertEqual(GModPlayerSurfaceCatalog.Sound.level("SNDLVL_105dB"), 105)
        XCTAssertEqual(GModPlayerSurfaceCatalog.wavePath(")*ui\\tick.wav"), "ui/tick.wav")
        for unsafe in ["../bad.wav", "/absolute.wav", ")*../bad.wav", "dir/../bad.wav",
                       "C:\\bad.wav", "http://invalid/a.wav", "bad%2fwave.mp3", "not.lua", "a\0.wav"] {
            XCTAssertNil(GModPlayerSurfaceCatalog.wavePath(unsafe), unsafe)
        }
    }

    func testLuaSoundAddResolvesBothQueuesOnceWithOriginalOwnership() throws {
        let game = try GModPlayableSession(configuration: .init(map: .flatgrass), logger: { _, _ in })
        defer { _ = try? game.close() }
        _ = try game.drainClientGameplaySoundEvents()
        _ = try game.drainClientSurfaceSoundRequests()
        try game.clientRuntime.execute("""
            sound.Add({name='Probe.Fire', sound=')weapons/test.wav', volume=0.5, pitch=110, level=90})
            surface.PlaySound('PROBE.fire')
            surface.PlaySound('ui/tick.wav')
            sound.Play('probe.fire', Vector(1,2,3), 75, 100, 0.5)
            """, sourceName: "=(sound queues)")
        let surface = try game.drainClientSurfaceSoundRequests()
        XCTAssertEqual(surface.requests.map { $0.soundPath.utf8String }, ["weapons/test.wav", "ui/tick.wav"])
        XCTAssertEqual(surface.diagnostics.retainedRequestCount, 2)
        let events = try game.drainClientGameplaySoundEvents()
        XCTAssertEqual(events.count, 1)
        let event = try XCTUnwrap(events.first)
        XCTAssertEqual(event.sound.utf8String, "weapons/test.wav")
        XCTAssertEqual([event.x, event.y, event.z], [1, 2, 3])
        XCTAssertEqual([event.pitch, event.volume, event.level], [110, 0.25, 90])
        XCTAssertTrue(try game.drainClientSurfaceSoundRequests().requests.isEmpty)
        XCTAssertTrue(try game.drainClientGameplaySoundEvents().isEmpty)
    }

    func testMountedWeaponFireReloadAndSurfaceImpactsReachWaveFiles() throws {
        guard let path = ProcessInfo.processInfo.environment["GMOD_CONTENT_PACK_DIAGNOSTIC_PATH"],
              !path.isEmpty else { throw XCTSkip("Real content ZIP not configured") }
        let game = try GModPlayableSession(configuration: .init(
            map: .flatgrass, contentPackURL: URL(fileURLWithPath: path)
        ), logger: { _, _ in })
        defer { _ = try? game.close() }
        _ = try game.runFixedTick()
        _ = try game.requestWeaponSelection(className: "weapon_pistol")
        for _ in 0..<4 { _ = try game.runFixedTick() }
        _ = try game.drainClientGameplaySoundEvents()
        _ = try game.runFixedTick(movementInput: .init(viewAngles: .zero, buttons: .attack))
        let fired = try game.drainClientGameplaySoundEvents()
        let pistol = try XCTUnwrap(fired.first { $0.sound.utf8String == "weapons/pistol/pistol_fire2.wav" })
        XCTAssertTrue((98...102).contains(pistol.pitch))
        XCTAssertEqual(pistol.volume, 0.55, accuracy: 0.001)
        let names = ["Weapon_357.Single", "Weapon_AR2.Reload", "Weapon_AR2.Single",
                     "Weapon_CombineGuard.Special1", "Weapon_Crossbow.Reload", "Weapon_Crossbow.Single",
                     "Weapon_IRifle.Single", "Weapon_Pistol.Single", "Weapon_SMG1.Reload",
                     "Weapon_SMG1.Single", "Weapon_Shotgun.Single", "Wood.BulletImpact",
                     "SolidMetal.BulletImpact", "Concrete.BulletImpact",
                     "weapons/physcannon/superphys_hold_loop.wav", "weapons/physgun_off.wav"]
        _ = try game.drainClientSurfaceSoundRequests()
        for name in names {
            try game.clientRuntime.execute("surface.PlaySound('\(name)')", sourceName: "=(authored sounds)")
        }
        let requests = try game.drainClientSurfaceSoundRequests().requests
        XCTAssertEqual(requests.count, names.count)
        for (request, name) in zip(requests, names) {
            let wave = request.soundPath.utf8String
            XCTAssertTrue(wave.lowercased().hasSuffix(".wav"), "\(name) -> \(wave)")
            let data = try game.clientFileSystem.readFile(at: "sound/" + wave)
            XCTAssertEqual(Data(data.prefix(4)), Data("RIFF".utf8), name)
            XCTAssertEqual(Data(data.dropFirst(8).prefix(4)), Data("WAVE".utf8), name)
        }
    }

    func testMountedAnalogWalkAndSprintWithAuthoredFootsteps() throws {
        guard let path = ProcessInfo.processInfo.environment["GMOD_CONTENT_PACK_DIAGNOSTIC_PATH"],
              !path.isEmpty else { throw XCTSkip("Real content ZIP not configured") }
        let session = try GModPlayableSession(configuration: .init(
            map: .flatgrass, contentPackURL: URL(fileURLWithPath: path), spawnLocalPlayer: true
        ), logger: { _, _ in })
        defer { _ = try? session.close() }
        for _ in 0..<128 {
            _ = try session.runFixedTick()
            if session.playerWalkState.isOnGround { break }
        }
        XCTAssertTrue(session.playerWalkState.isOnGround)
        for (axis, sprint, speed) in [(Float(0.25), false, Float(112.5)), (1, false, 200), (1, true, 400)] {
            var footsteps = [Int]()
            for tick in 0..<52 {
                _ = try session.runFixedTick(movementInput: .init(
                    viewAngles: .zero, forwardMove: axis, buttons: sprint ? [.forward, .speed] : .forward,
                    normalizedAxes: true, usesSourceCommandScale: true))
                for event in try session.drainClientGameplaySoundEvents() {
                    if event.sound.utf8String.hasPrefix("player/footsteps/concrete") {
                        footsteps.append(tick)
                    }
                }
            }
            XCTAssertEqual(session.playerWalkState.velocity.length, speed, accuracy: 0.01)
            XCTAssertGreaterThanOrEqual(footsteps.count, 2)
            if footsteps.count > 1 {
                XCTAssertEqual(footsteps.last! - footsteps[footsteps.count - 2], sprint ? 17 : 24)
            }
        }
    }
}
