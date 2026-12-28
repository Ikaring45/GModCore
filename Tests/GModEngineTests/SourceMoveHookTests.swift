import XCTest
@testable import GModEngine
@testable import GModGameSession
import GModLua

final class SourceMoveHookTests: XCTestCase {
    // Only model selection metadata is synthetic. Boot, map, Lua classes,
    // movement, canonical entity replication and hooks use the session path.
    private func makeSession() throws -> GModPlayableSession {
        let player = SourceEntityModelReference("models/player/kleiner.mdl")
        let hands = SourceEntityModelReference("models/weapons/c_arms_citizen.mdl")
        let body = try makeSyntheticStudioBodyGroupLayout(model: player, bodyParts: [
            .init(modelSelectionBase: 1, modelCount: 2), .init(modelSelectionBase: 2, modelCount: 3)
        ])
        let arms = try makeSyntheticStudioBodyGroupLayout(model: hands, bodyParts:
            [.init(modelSelectionBase: 1, modelCount: 2)] +
            Array(repeating: .init(modelSelectionBase: 2, modelCount: 1), count: 6))
        let session = try GModPlayableSession(
            configuration: .init(map: .construct, playerEntityIndex: 7, playerUserID: 70,
                                 spawnLocalPlayer: true),
            textMeasurer: nil, logger: { _, _ in }, worldWalkCollisionProvider: nil,
            canonicalBodyGroupLayoutResolverForTesting: { model in
                if model == player { return body }
                if model == hands { return arms }
                return nil
            })
        XCTAssertNil(session.initialSpawnFailure)
        for _ in 0..<64 {
            _ = try session.runFixedTick()
            if session.playerWalkState.isOnGround { break }
        }
        XCTAssertTrue(session.playerWalkState.isOnGround)
        XCTAssertEqual(session.lastMoveHookFailures, [])
        return session
    }

    func testOriginalSandboxClassBoostsOnceAndReplicates() throws {
        let session = try makeSession()
        defer { _ = try? session.close() }
        try session.serverRuntime.execute("""
            assert(Player(70):GetWalkSpeed() == 200 and Player(70):GetRunSpeed() == 400)
            hook.Add("SetupMove", "test.setup", function(p, m, c)
                assert(type(m) == "CMoveData" and type(c) == "CUserCmd")
                assert(m:GetForwardSpeed() == 200 and c:GetForwardMove() == 200)
                assert(m:GetButtons() == c:GetButtons() and c:KeyDown(IN_JUMP))
                assert(p:KeyDown(IN_JUMP) and p:GetMaxSpeed() == m:GetMaxSpeed())
                assert(m:KeyPressed(IN_JUMP) == (savedMove == nil))
                assert(c:CommandNumber() > 0 and c:TickCount() > 0)
                savedMove, savedCmd = m, c
            end)
            hook.Add("FinishMove", "test.before", function(p, m)
                beforeBoost = m:GetVelocity().x
            end)
            """, sourceName: "=(observe player_sandbox)")
        let jump = GModPlayableMovementInput(viewAngles: .zero, forwardMove: 1,
                                             buttons: [.forward, .jump], normalizedAxes: true)
        _ = try session.runFixedTick(movementInput: jump)
        XCTAssertEqual(session.lastMoveHookFailures, [])
        let state = session.playerWalkState
        XCTAssertFalse(state.isOnGround)
        XCTAssertEqual(state.velocity.z, 182, accuracy: 0.001)
        try session.serverRuntime.execute("""
            assert(math.abs(Player(70):GetVelocity().x - beforeBoost - 100) < .001)
            assert(not pcall(function() savedMove:GetVelocity() end))
            assert(not pcall(function() savedCmd:GetButtons() end))
            """, sourceName: "=(first jump)")
        try session.clientRuntime.execute("""
            assert(math.abs(LocalPlayer():GetVelocity().x - \(state.velocity.x)) < .001)
            assert(not LocalPlayer():OnGround())
            """, sourceName: "=(replicated jump)")
        _ = try session.runFixedTick(movementInput: jump)
        XCTAssertEqual(session.lastMoveHookFailures, [])
        try session.serverRuntime.execute("""
            assert(math.abs(Player(70):GetVelocity().x - beforeBoost) < .001)
            """, sourceName: "=(held jump)")
    }

    func testStepTimeUsesReplicatedClassSpeedAndLiveClientHooks() throws {
        let session = try makeSession()
        defer { _ = try? session.close() }
        let client = session.clientRuntime
        for (buttons, expected) in [(SourceInputButtons.walk, Float(400)), ([], 350), (.speed, 250)] {
            _ = try session.runFixedTick(movementInput: .init(buttons: buttons))
            XCTAssertEqual(session.lastMoveHookFailures, [])
            XCTAssertEqual(try client.normalPlayerStepTime(playerIndex: 7, walking: true), expected)
        }
        _ = try session.drainClientGameplaySoundEvents()
        try client.execute("""
            hook.Add("PlayerStepSoundTime", "test.step", function(p, kind, walking)
                assert(kind == STEPSOUNDTIME_NORMAL and p == LocalPlayer() and walking)
                return 137
            end)
            hook.Add("PlayerFootstep", "test.mute", function(p, pos, foot, path, volume)
                assert(foot == 0 and path == "fixture.wav")
                return true
            end)
            """, sourceName: "=(step hooks)")
        var steps = SourcePlayerFootsteps()
        steps.applyInterval(try client.normalPlayerStepTime(playerIndex: 7, walking: true))
        XCTAssertEqual(steps.remainingMilliseconds, 137)
        steps.applyInterval(.nan)
        XCTAssertEqual(steps.remainingMilliseconds, 137)
        try client.playLocalPlayerFootstep(playerIndex: 7, position: .zero,
                                           foot: 0, soundPath: "fixture.wav", volume: 0.5)
        XCTAssertTrue(try session.drainClientGameplaySoundEvents().isEmpty)
        try client.execute("hook.Remove('PlayerFootstep', 'test.mute')", sourceName: "=(remove mute)")
        try client.playLocalPlayerFootstep(playerIndex: 7, position: .zero,
                                           foot: 0, soundPath: "fixture.wav", volume: 0.5)
        XCTAssertEqual(try session.drainClientGameplaySoundEvents().count, 1)
    }

    func testMoveOverrideAndFailedSetupAreIsolated() throws {
        let session = try makeSession()
        defer { _ = try? session.close() }
        try session.serverRuntime.execute("""
            hook.Add("SetupMove", "test.fail", function(p, m)
                m:SetForwardSpeed(1500)
                m:SetSideSpeed(math.huge)
            end)
            hook.Add("Move", "test.override", function(p, m)
                assert(m:GetForwardSpeed() == 0)
                m:SetVelocity(Vector(12, -1, 23))
                return true
            end)
            """, sourceName: "=(Move override)")
        _ = try session.runFixedTick()
        XCTAssertEqual(session.lastMoveHookFailures.count, 1)
        XCTAssertTrue(session.lastMoveHookFailures.first?.contains("SetupMove") == true)
        XCTAssertEqual(session.playerWalkState.velocity, SourceVector3(12, -1, 23))
        try session.clientRuntime.execute("""
            assert(LocalPlayer():GetVelocity().x == 12)
            """, sourceName: "=(replicated override)")
    }

    func testCommandSurvivesCollectionBetweenMovementHooks() throws {
        let session = try makeSession()
        defer { _ = try? session.close() }
        let runtime = session.serverRuntime
        let player = try XCTUnwrap(runtime.entityRegistry?.canonicalIdentity(at: 7))
        try runtime.execute("""
            hook.Add("SetupMove", "test.commandgc", function(p, move, cmd)
                collectgarbage("collect")
                assert(move:GetButtons() == cmd:GetButtons())
            end)
            hook.Add("FinishMove", "test.commandgc", function(p, move)
                assert(move:GetMaxSpeed() == 200)
                finishedMove = move
            end)
            """, sourceName: "=(command roots)")
        var failures: [String] = []
        _ = try runtime.runPlayerMovement(player: player, from: session.playerWalkState,
            command: SourceUserCommand(commandNumber: 100, tickCount: 100),
            oldButtons: [], maximumSpeed: 200, failure: { failures.append($0) }
        ) { state, command, _ in
            // No Lua frame owns the movement data during native simulation.
            try runtime.execute("collectgarbage('collect')", sourceName: "=(simulation GC)")
            return SourceWorldWalkTick(commandNumber: command.commandNumber, state: state,
                bumpCount: 0, collisionCount: 0, didSnapToGround: false)
        }
        XCTAssertEqual(failures, [])
        try runtime.execute("""
            assert(finishedMove ~= nil and not pcall(function() finishedMove:GetButtons() end))
            """, sourceName: "=(command expired)")
    }
}
