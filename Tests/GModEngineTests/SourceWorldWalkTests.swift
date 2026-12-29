import Foundation
import XCTest
@testable import GModEngine
import GModGameAssets

private struct CollisionWorldWalkProvider: SourceWorldWalkCollisionProvider {
    let world: SourceCollisionWorld

    func traceWorldWalk(
        _ ray: SourceRay,
        mask: SourceContents
    ) throws -> SourceGameTrace {
        world.trace(ray, mask: mask)
    }

    func worldWalkPointContents(
        at point: SourceVector3,
        mask: SourceContents
    ) throws -> SourceContents {
        world.pointContents(at: point, mask: mask)
    }
}

private struct ForcedWorldWalkProvider: SourceWorldWalkCollisionProvider {
    enum Mode {
        case dynamicEntity
        case displacement
        case missingIdentity
        case nonUnitNormal
        case inconsistentEndPosition
    }

    let mode: Mode

    func traceWorldWalk(
        _ ray: SourceRay,
        mask _: SourceContents
    ) throws -> SourceGameTrace {
        var result = SourceGameTrace(ray: ray)
        result.fraction = 0.5
        result.endPosition = ray.actualStart + ray.delta * Float(0.5)
        result.plane = SourcePlane(normal: SourceVector3(0, 0, 1))
        switch mode {
        case .dynamicEntity:
            result.entityHandle = SourceBaseHandle(entryIndex: 7, serialNumber: 1)
        case .displacement:
            result.entityHandle = SourceBaseHandle(entryIndex: 0, serialNumber: 0)
            result.displacementFlags = 1
        case .missingIdentity:
            result.entityHandle = nil
        case .nonUnitNormal:
            result.entityHandle = SourceBaseHandle(entryIndex: 0, serialNumber: 0)
            result.plane = SourcePlane(normal: SourceVector3(0, 0, 2))
        case .inconsistentEndPosition:
            result.entityHandle = SourceBaseHandle(entryIndex: 0, serialNumber: 0)
            result.endPosition.x += 1
        }
        return result
    }

    func worldWalkPointContents(
        at _: SourceVector3,
        mask _: SourceContents
    ) throws -> SourceContents {
        .empty
    }
}

private struct FractionZeroGroundProvider: SourceWorldWalkCollisionProvider {
    func traceWorldWalk(
        _ ray: SourceRay,
        mask _: SourceContents
    ) throws -> SourceGameTrace {
        var result = SourceGameTrace(ray: ray)
        if ray.delta == SourceVector3(0, 0, -SourceWorldWalkSolver.groundProbeDistance) {
            result.fraction = 0
            result.endPosition = ray.actualStart
            result.plane = SourcePlane(normal: SourceVector3(0, 0, 1))
            result.entityHandle = SourceBaseHandle(entryIndex: 0, serialNumber: 0)
        }
        return result
    }

    func worldWalkPointContents(
        at _: SourceVector3,
        mask _: SourceContents
    ) throws -> SourceContents {
        .empty
    }
}

private enum WorldWalkInjectedTraceError: Error, Equatable {
    case ladderContact
    case stepUp
}

private final class NoClipRecordingProvider:
    SourceWorldWalkCollisionProvider, @unchecked Sendable
{
    private let lock = NSLock()
    private var storedTraceRays: [SourceRay] = []
    private var storedPointQueries: [(SourceVector3, SourceContents)] = []

    var traceRays: [SourceRay] {
        lock.lock()
        defer { lock.unlock() }
        return storedTraceRays
    }

    var pointQueries: [(SourceVector3, SourceContents)] {
        lock.lock()
        defer { lock.unlock() }
        return storedPointQueries
    }

    func traceWorldWalk(
        _ ray: SourceRay,
        mask _: SourceContents
    ) throws -> SourceGameTrace {
        lock.lock()
        storedTraceRays.append(ray)
        lock.unlock()
        return SourceGameTrace(ray: ray)
    }

    func worldWalkPointContents(
        at point: SourceVector3,
        mask: SourceContents
    ) throws -> SourceContents {
        lock.lock()
        storedPointQueries.append((point, mask))
        lock.unlock()
        return .empty
    }
}

private struct EmbeddedNoClipProvider: SourceWorldWalkCollisionProvider {
    func traceWorldWalk(
        _ ray: SourceRay,
        mask _: SourceContents
    ) throws -> SourceGameTrace {
        var result = SourceGameTrace(ray: ray)
        result.startSolid = true
        result.allSolid = true
        result.fraction = 0
        result.endPosition = ray.actualStart
        result.entityHandle = SourceBaseHandle(entryIndex: 0, serialNumber: 0)
        return result
    }

    func worldWalkPointContents(
        at _: SourceVector3,
        mask _: SourceContents
    ) throws -> SourceContents {
        .solid
    }
}

private struct LadderContactThrowingProvider: SourceWorldWalkCollisionProvider {
    func traceWorldWalk(
        _ ray: SourceRay,
        mask _: SourceContents
    ) throws -> SourceGameTrace {
        if ray.delta.z == 0, ray.delta.lengthSquared > 0 {
            throw WorldWalkInjectedTraceError.ladderContact
        }
        return SourceGameTrace(ray: ray)
    }

    func worldWalkPointContents(
        at _: SourceVector3,
        mask _: SourceContents
    ) throws -> SourceContents {
        .empty
    }
}

private struct StepUpThrowingProvider: SourceWorldWalkCollisionProvider {
    let world: SourceCollisionWorld

    func traceWorldWalk(
        _ ray: SourceRay,
        mask: SourceContents
    ) throws -> SourceGameTrace {
        if ray.delta.x == 0,
           ray.delta.y == 0,
           ray.delta.z > SourceWorldWalkConfiguration.sourceSDKDefaultStepSize {
            throw WorldWalkInjectedTraceError.stepUp
        }
        return world.trace(ray, mask: mask)
    }

    func worldWalkPointContents(
        at point: SourceVector3,
        mask: SourceContents
    ) throws -> SourceContents {
        world.pointContents(at: point, mask: mask)
    }
}

final class SourceWorldWalkTests: XCTestCase {
    func testCenteredHullEndpointRoundingDoesNotInvalidateRealTrace() {
        let solver = makeSolver(world: floorWorld(), maximumSpeed: 200)
        var roundingDifferences = 0
        for index in 0..<4096 {
            let start = SourceVector3(0, 0, 16350 + Float(index) * 0.01)
            let ray = SourceRay(start: start, end: start + SourceVector3(0, 0, 1.1111),
                mins: SourceVector3(-16, -16, 0), maxs: SourceVector3(16, 16, 72))
            let centered = ray.start + ray.delta * Float(0.37) + ray.startOffset
            let reassociated = ray.actualStart + ray.delta * Float(0.37)
            if abs(centered.z - reassociated.z) > 0.0001 { roundingDifferences += 1 }
            XCTAssertTrue(solver.traceEndPositionMatches(centered, ray: ray, fraction: 0.37))
            XCTAssertFalse(solver.traceEndPositionMatches(centered + SourceVector3(1, 0, 0), ray: ray, fraction: 0.37))
        }
        XCTAssertGreaterThan(roundingDifferences, 0, "fixture must exercise the old false-rejection path")
    }

    private let worldHandle = SourceBaseHandle(entryIndex: 0, serialNumber: 0)

    func testRecoverableClassificationIncludesOnlyExplicitUnsupportedErrors() {
        for feature in SourceWorldWalkUnsupportedFeature.allCases {
            XCTAssertEqual(
                SourceWorldWalkError.unsupported(feature)
                    .recoverableUnsupportedReason,
                .feature(feature)
            )
        }
        XCTAssertEqual(
            SourceWorldWalkError.unsupportedDynamicEntity(7)
                .recoverableUnsupportedReason,
            .dynamicEntityCollision(entityIndex: 7)
        )

        let fatalErrors: [SourceWorldWalkError] = [
            .nonFinite("velocity.x"),
            .invalidConfiguration("frameTime"),
            .embeddedInWorld(allSolid: false),
            .embeddedInWorld(allSolid: true),
            .hitMissingWorldIdentity,
            .inconsistentTrace("HitPos"),
        ]
        for error in fatalErrors {
            XCTAssertNil(error.recoverableUnsupportedReason)
        }
    }

    func testStandingHullGroundWalkUsesExistingFloatEquationsAndSnapsToFloor() throws {
        let solver = makeSolver(world: floorWorld(), maximumSpeed: 200)
        let initial = SourceWorldWalkState(
            origin: SourceVector3(0, 0, 1),
            viewAngles: .zero
        )
        let command = SourceUserCommand(
            commandNumber: 1,
            tickCount: 1,
            viewAngles: .zero,
            forwardMove: 200,
            buttons: [.forward]
        )

        let tick = try solver.simulate(state: initial, command: command)

        XCTAssertEqual(tick.commandNumber, 1)
        XCTAssertEqual(tick.state.velocity.x, 29.999_998, accuracy: 0.000_001)
        XCTAssertEqual(tick.state.velocity.y, 0, accuracy: 0.000_001)
        XCTAssertEqual(tick.state.velocity.z, 0, accuracy: 0.000_001)
        XCTAssertEqual(tick.state.origin.x, 0.45, accuracy: 0.000_001)
        XCTAssertEqual(tick.state.origin.y, 0, accuracy: 0.000_001)
        XCTAssertEqual(
            tick.state.origin.z,
            SourceCollisionConstants.distanceEpsilon,
            accuracy: 0.000_001
        )
        XCTAssertTrue(tick.state.isOnGround)
        XCTAssertEqual(tick.bumpCount, 1)
        XCTAssertEqual(tick.collisionCount, 0)
        XCTAssertTrue(tick.didSnapToGround)
        XCTAssertEqual(initial.origin, SourceVector3(0, 0, 1), "input state is immutable")
    }

    func testSixteenGroundTicksAreExactAndReplayDeterministically() throws {
        let solver = makeSolver(world: floorWorld(), maximumSpeed: 200)
        let initial = SourceWorldWalkState(
            origin: SourceVector3(0, 0, SourceCollisionConstants.distanceEpsilon),
            viewAngles: .zero,
            isOnGround: true
        )

        func replay() throws -> SourceWorldWalkState {
            var state = initial
            for commandNumber in Int32(1) ... Int32(16) {
                state = try solver.simulate(
                    state: state,
                    command: SourceUserCommand(
                        commandNumber: commandNumber,
                        tickCount: commandNumber,
                        forwardMove: 200,
                        buttons: [.forward]
                    )
                ).state
            }
            return state
        }

        let first = try replay()
        let second = try replay()
        XCTAssertEqual(first, second)
        XCTAssertEqual(first.origin.x, 37.453_45, accuracy: 0.001)
        XCTAssertEqual(first.origin.y, 0, accuracy: 0.000_001)
        XCTAssertEqual(first.velocity.x, 200, accuracy: 0.000_1)
        XCTAssertTrue(first.isOnGround)
    }

    func testMovingSolidFlagDoesNotTurnAStandingJumpIntoSwimming() throws {
        struct DryProvider: SourceWorldWalkCollisionProvider {
            let world: SourceCollisionWorld

            func traceWorldWalk(_ ray: SourceRay, mask: SourceContents) throws -> SourceGameTrace {
                world.trace(ray, mask: mask)
            }

            func worldWalkPointContents(at point: SourceVector3, mask: SourceContents) throws -> SourceContents {
                XCTAssertFalse(mask.contains(.solid))
                // BSP leaves may include unrelated contents bits.
                return [.moveable, .detail]
            }
        }
        let solver = SourceWorldWalkSolver(collisionProvider: DryProvider(world: floorWorld()))
        var state = SourceWorldWalkState(
            origin: SourceVector3(0, 0, SourceCollisionConstants.distanceEpsilon),
            isOnGround: true
        )
        let ground = state.origin.z
        for index in Int32(1)...35 {
            state = try solver.simulate(
                state: state, command: SourceUserCommand(commandNumber: index, tickCount: index,
                    buttons: index == 1 ? [.jump] : []),
                maximumSpeed: 200, crouchedWalkSpeed: 0.3, jumpPower: 200
            ).state
            XCTAssertEqual(state.waterLevel, .notInWater)
            if index == 1 {
                XCTAssertEqual(state.velocity.z, 182, accuracy: 0.001)
                XCTAssertEqual(state.origin.z - ground, 2.82, accuracy: 0.001)
            }
            if index == 2 { XCTAssertEqual(state.velocity.z, 170, accuracy: 0.001) }
        }
        XCTAssertTrue(state.isOnGround)
        XCTAssertEqual(state.velocity.z, 0)
        XCTAssertGreaterThanOrEqual(state.origin.z, 0)
        XCTAssertLessThanOrEqual(state.origin.z, ground + SourceWorldWalkSolver.groundProbeDistance)
    }

    func testHorizontalBasisPreservesForwardYawAndPositiveSideSigns() throws {
        let solver = makeSolver(world: floorWorld(), maximumSpeed: 200)
        let origin = SourceVector3(0, 0, SourceCollisionConstants.distanceEpsilon)

        let yawNinety = try solver.simulate(
            state: SourceWorldWalkState(origin: origin, isOnGround: true),
            command: SourceUserCommand(
                commandNumber: 1,
                viewAngles: SourceQAngle(pitch: 0, yaw: 90, roll: 0),
                forwardMove: 200
            )
        ).state
        XCTAssertEqual(yawNinety.origin.x, 0, accuracy: 0.000_001)
        XCTAssertGreaterThan(yawNinety.origin.y, 0)

        let positiveSide = try solver.simulate(
            state: SourceWorldWalkState(origin: origin, isOnGround: true),
            command: SourceUserCommand(commandNumber: 1, sideMove: 200)
        ).state
        XCTAssertEqual(positiveSide.origin.x, 0, accuracy: 0.000_001)
        XCTAssertLessThan(positiveSide.origin.y, 0)
    }

    func testFractionZeroUpwardPlaneStillCategorizesAsGround() throws {
        let solver = SourceWorldWalkSolver(
            collisionProvider: FractionZeroGroundProvider(),
            configuration: SourceWorldWalkConfiguration(maximumSpeed: 200)
        )
        let tick = try solver.simulate(
            state: SourceWorldWalkState(origin: SourceVector3(0, 0, 10)),
            command: SourceUserCommand(commandNumber: 1)
        )

        XCTAssertTrue(tick.state.isOnGround)
        XCTAssertEqual(tick.state.origin, SourceVector3(0, 0, 10))
        XCTAssertEqual(tick.state.movement.surfaceFriction, 1)
    }

    func testStandingPlayerSlidesAlongWorldWallWithAtMostFourBumps() throws {
        var world = floorWorld()
        world.addAxisAlignedBox(
            SourceAABBCollider(
                mins: SourceVector3(18, -100, -100),
                maxs: SourceVector3(30, 100, 100),
                contents: .solid,
                entityHandle: worldHandle
            )
        )
        let solver = makeSolver(world: world, maximumSpeed: 200)
        let initial = SourceWorldWalkState(
            origin: SourceVector3(0, 0, SourceCollisionConstants.distanceEpsilon),
            velocity: SourceVector3(200, -100, 0),
            viewAngles: .zero,
            isOnGround: true
        )

        let tick = try solver.simulate(
            state: initial,
            command: SourceUserCommand(commandNumber: 1, tickCount: 1)
        )

        XCTAssertGreaterThan(tick.collisionCount, 0)
        XCTAssertLessThanOrEqual(tick.bumpCount, SourceWorldWalkSolver.maximumBumps)
        XCTAssertEqual(tick.state.origin.x, 1.968_75, accuracy: 0.000_1)
        XCTAssertLessThan(tick.state.origin.y, -1)
        XCTAssertEqual(tick.state.velocity.x, 0, accuracy: 0.000_1)
        XCTAssertLessThan(tick.state.velocity.y, 0)
        XCTAssertTrue(tick.state.isOnGround)
    }

    func testGroundedPlayerStepsOntoLowWorldBrush() throws {
        let solver = makeSolver(world: stairWorld(height: 12), maximumSpeed: 200)
        let initial = SourceWorldWalkState(
            origin: SourceVector3(-16, 0, SourceCollisionConstants.distanceEpsilon),
            velocity: SourceVector3(200, 0, 0),
            isOnGround: true
        )

        let tick = try solver.simulate(
            state: initial,
            command: SourceUserCommand(
                commandNumber: 1,
                forwardMove: 200,
                buttons: [.forward]
            )
        )

        XCTAssertGreaterThan(tick.state.origin.x, -14)
        XCTAssertEqual(
            tick.state.origin.z,
            12 + SourceCollisionConstants.distanceEpsilon,
            accuracy: 0.000_1
        )
        XCTAssertEqual(tick.state.velocity.z, 0, accuracy: 0.000_1)
        XCTAssertEqual(tick.stepHeight, 12, accuracy: 0.000_1)
        XCTAssertTrue(tick.state.isOnGround)
    }

    func testObstacleAboveSourceStepSizeDoesNotStep() throws {
        let solver = makeSolver(world: stairWorld(height: 24), maximumSpeed: 200)
        let initial = SourceWorldWalkState(
            origin: SourceVector3(-16, 0, SourceCollisionConstants.distanceEpsilon),
            velocity: SourceVector3(200, 0, 0),
            isOnGround: true
        )

        let tick = try solver.simulate(
            state: initial,
            command: SourceUserCommand(
                commandNumber: 1,
                forwardMove: 200,
                buttons: [.forward]
            )
        )

        XCTAssertLessThan(tick.state.origin.x, -13)
        XCTAssertEqual(
            tick.state.origin.z,
            SourceCollisionConstants.distanceEpsilon,
            accuracy: 0.000_1
        )
        XCTAssertEqual(tick.stepHeight, 0)
    }

    func testLowStepRequiresStandingHullHeadClearance() throws {
        let solver = makeSolver(
            world: stairWorld(height: 12, ceilingBottom: 80),
            maximumSpeed: 200
        )
        let initial = SourceWorldWalkState(
            origin: SourceVector3(-16, 0, SourceCollisionConstants.distanceEpsilon),
            velocity: SourceVector3(200, 0, 0),
            isOnGround: true
        )

        let tick = try solver.simulate(
            state: initial,
            command: SourceUserCommand(
                commandNumber: 1,
                forwardMove: 200,
                buttons: [.forward]
            )
        )

        XCTAssertLessThan(tick.state.origin.x, -13)
        XCTAssertEqual(
            tick.state.origin.z,
            SourceCollisionConstants.distanceEpsilon,
            accuracy: 0.000_1
        )
        XCTAssertEqual(tick.stepHeight, 0)
    }

    func testAirMoveCannotAcquireWorldBrushStep() throws {
        let solver = makeSolver(world: stairWorld(height: 12), maximumSpeed: 200)
        let initial = SourceWorldWalkState(
            origin: SourceVector3(-16, 0, 5),
            velocity: SourceVector3(200, 0, 0),
            isOnGround: false
        )

        let tick = try solver.simulate(
            state: initial,
            command: SourceUserCommand(
                commandNumber: 1,
                forwardMove: 200,
                buttons: [.forward]
            )
        )

        XCTAssertLessThan(tick.state.origin.x, -13)
        XCTAssertLessThan(tick.state.origin.z, initial.origin.z)
        XCTAssertEqual(tick.stepHeight, 0)
    }

    func testStepBranchTraceFailureIsTransactional() throws {
        let world = stairWorld(height: 12)
        let solver = SourceWorldWalkSolver(
            collisionProvider: StepUpThrowingProvider(world: world),
            configuration: SourceWorldWalkConfiguration(maximumSpeed: 200)
        )
        let input = SourceWorldWalkState(
            origin: SourceVector3(-16, 0, SourceCollisionConstants.distanceEpsilon),
            velocity: SourceVector3(200, 0, 0),
            isOnGround: true
        )

        XCTAssertThrowsError(
            try solver.simulate(
                state: input,
                command: SourceUserCommand(
                    commandNumber: 1,
                    forwardMove: 200,
                    buttons: [.forward]
                )
            )
        ) {
            XCTAssertEqual($0 as? WorldWalkInjectedTraceError, .stepUp)
        }
        XCTAssertEqual(
            input,
            SourceWorldWalkState(
                origin: SourceVector3(
                    -16,
                    0,
                    SourceCollisionConstants.distanceEpsilon
                ),
                velocity: SourceVector3(200, 0, 0),
                isOnGround: true
            )
        )
    }

    func testAirGravityLandsWithoutPenetratingWorld() throws {
        let solver = makeSolver(world: floorWorld(), maximumSpeed: 200)
        var state = SourceWorldWalkState(origin: SourceVector3(0, 0, 100))

        for commandNumber in Int32(1) ... Int32(100) {
            let tick = try solver.simulate(
                state: state,
                command: SourceUserCommand(
                    commandNumber: commandNumber,
                    tickCount: commandNumber
                )
            )
            state = tick.state
            if state.isOnGround {
                XCTAssertEqual(commandNumber, 33)
                break
            }
        }

        // CategorizePosition sees the floor within 2 units after 33 ticks
        // of split gravity. WalkMove returns at speeds below 1 before
        // StayOnGround can snap the origin (5198d80 gamemovement.cpp).
        XCTAssertTrue(state.isOnGround)
        let seconds = Float(33) * SourceGlobalVars.intervalPerTick
        let height = Float(100) - 400 * seconds * seconds
        XCTAssertEqual(state.origin.z, height, accuracy: 0.000_1)
        XCTAssertEqual(state.velocity.z, 0, accuracy: 0.000_1)
        let idle = try solver.simulate(state: state, command: .init(commandNumber: 34))
        XCTAssertFalse(idle.didSnapToGround)
        XCTAssertEqual(idle.state.origin, state.origin)
        let walking = try solver.simulate(state: idle.state,
            command: .init(commandNumber: 35, forwardMove: 200))
        XCTAssertTrue(walking.didSnapToGround)
        XCTAssertEqual(walking.state.origin.z, SourceCollisionConstants.distanceEpsilon, accuracy: 0.000_1)
    }

    func testNoClipUsesDedicatedSourcePathAndPersistsCanonicalMoveType() throws {
        let provider = NoClipRecordingProvider()
        let solver = SourceWorldWalkSolver(
            collisionProvider: provider,
            configuration: SourceWorldWalkConfiguration(
                noClipMovement: SourceNoClipMovementParameters(
                    frameTime: 0.015,
                    speedFactor: 5,
                    maximumAcceleration: 0,
                    maximumSpeed: 320,
                    friction: 4
                )
            )
        )
        var canonical = SourceCanonicalEntityState.defaults(for: .player)
        canonical.moveType = .noClip
        canonical.transform.origin = SourceVector3(10, 20, 30)
        canonical.motion.linearVelocity = SourceVector3(9, 8, 7)

        let first = try solver.simulate(
            state: canonical.playerWalkState,
            command: SourceUserCommand(
                commandNumber: 1,
                viewAngles: SourceQAngle(pitch: 90, yaw: 0),
                forwardMove: 100,
                sideMove: 20,
                upMove: 10
            )
        )
        canonical.applyPlayerWalkState(first.state)

        XCTAssertEqual(first.bumpCount, 0)
        XCTAssertEqual(first.collisionCount, 0)
        XCTAssertFalse(first.didSnapToGround)
        XCTAssertEqual(canonical.moveType, .noClip)
        XCTAssertEqual(canonical.transform.origin.x, 10, accuracy: 0.000_01)
        XCTAssertEqual(canonical.transform.origin.y, 18.5, accuracy: 0.000_01)
        XCTAssertEqual(canonical.transform.origin.z, 23.25, accuracy: 0.000_01)
        XCTAssertEqual(canonical.motion.linearVelocity.x, 0, accuracy: 0.000_1)
        let basisScale: Float = 1 / (1 + Float.ulpOfOne)
        XCTAssertEqual(canonical.motion.linearVelocity.y, -100 * basisScale, accuracy: 0.000_01)
        XCTAssertEqual(canonical.motion.linearVelocity.z, -500 * basisScale + 50, accuracy: 0.000_01)
        XCTAssertEqual(provider.pointQueries.count, 1)
        XCTAssertEqual(provider.pointQueries[0].1,
                       SourceContents([.water, .slime]).union(SourceMasks.current))
        XCTAssertEqual(provider.traceRays.count, 1)
        XCTAssertEqual(
            provider.traceRays[0].delta,
            SourceVector3(0, 0, -SourceWorldWalkSolver.groundProbeDistance)
        )

        let speedTick = try solver.simulate(
            state: canonical.playerWalkState,
            command: SourceUserCommand(
                commandNumber: 2,
                viewAngles: .zero,
                forwardMove: 100,
                buttons: [.speed]
            )
        )
        canonical.applyPlayerWalkState(speedTick.state)
        XCTAssertEqual(canonical.moveType, .noClip)
        XCTAssertEqual(canonical.motion.linearVelocity, SourceVector3(250 * basisScale, 0, 0))
        XCTAssertEqual(canonical.transform.origin.x, 13.75, accuracy: 0.000_01)
        XCTAssertEqual(provider.pointQueries.count, 2)
        XCTAssertEqual(provider.traceRays.count, 2)

        let idleTick = try solver.simulate(
            state: canonical.playerWalkState,
            command: SourceUserCommand(commandNumber: 3)
        )
        canonical.applyPlayerWalkState(idleTick.state)
        XCTAssertEqual(canonical.moveType, .noClip)
        XCTAssertEqual(canonical.motion.linearVelocity, .zero)
        XCTAssertEqual(canonical.transform.origin.x, 13.75, accuracy: 0.000_01)
        XCTAssertEqual(canonical.transform.origin.y, 18.5, accuracy: 0.000_01)
        XCTAssertEqual(canonical.transform.origin.z, 23.25, accuracy: 0.000_01)
        XCTAssertEqual(provider.pointQueries.count, 3)
        XCTAssertEqual(provider.traceRays.count, 3)

        let duckTick = try solver.simulate(
            state: canonical.playerWalkState,
            command: SourceUserCommand(commandNumber: 4, buttons: [.duck])
        )
        canonical.applyPlayerWalkState(duckTick.state)
        XCTAssertTrue(canonical.motion.isDucked)
        XCTAssertEqual(canonical.viewOffset, SourceVector3(0, 0, 28))
        XCTAssertEqual(canonical.moveType, .noClip)
        XCTAssertEqual(canonical.transform.origin.z, 59.25, accuracy: 0.000_01)
        // The initial PlayerMove categorization plus FinishDuck's
        // recategorization are the only traces. LadderMove and the noclip
        // displacement itself add none.
        XCTAssertEqual(provider.pointQueries.count, 5)
        XCTAssertEqual(provider.traceRays.count, 5)
        XCTAssertTrue(provider.traceRays.allSatisfy {
            $0.delta == SourceVector3(
                0,
                0,
                -SourceWorldWalkSolver.groundProbeDistance
            )
        })
    }

    func testNoClipCanStartEmbeddedWithoutStoppingTheSession() throws {
        let solver = SourceWorldWalkSolver(
            collisionProvider: EmbeddedNoClipProvider()
        )
        var state = SourceWorldWalkState(
            origin: SourceVector3(32, 64, -128)
        )
        state.moveType = .noClip

        let tick = try solver.simulate(
            state: state,
            command: SourceUserCommand(
                commandNumber: 1,
                viewAngles: .zero,
                forwardMove: 100
            )
        )
        state = tick.state

        XCTAssertEqual(state.moveType, .noClip)
        XCTAssertGreaterThan(state.origin.x, 32)
        XCTAssertFalse(state.isOnGround)
        XCTAssertEqual(tick.bumpCount, 0)
        XCTAssertEqual(tick.collisionCount, 0)
    }

    func testDuckUsesHL2MPHullViewAndInstantEndpointTransitions() throws {
        XCTAssertEqual(
            SourceWorldWalkSolver.duckHullMins,
            SourceVector3(-16, -16, 0)
        )
        XCTAssertEqual(
            SourceWorldWalkSolver.duckHullMaxs,
            SourceVector3(16, 16, 36)
        )

        let solver = makeSolver(world: floorWorld(), maximumSpeed: 200)
        let standing = SourceWorldWalkState(
            origin: SourceVector3(
                0,
                0,
                SourceCollisionConstants.distanceEpsilon
            ),
            isOnGround: true
        )
        let ducked = try solver.simulate(
            state: standing,
            command: SourceUserCommand(commandNumber: 1, buttons: [.duck])
        ).state
        XCTAssertTrue(ducked.isDucked)
        XCTAssertEqual(ducked.viewOffset, SourceVector3(0, 0, 28))
        XCTAssertEqual(ducked.origin, standing.origin)

        let stood = try solver.simulate(
            state: ducked,
            command: SourceUserCommand(commandNumber: 2)
        ).state
        XCTAssertFalse(stood.isDucked)
        XCTAssertEqual(stood.viewOffset, SourceVector3(0, 0, 64))
        XCTAssertEqual(stood.origin, standing.origin)
    }

    func testFullyDuckedGroundInputUsesExactSDKOneThirdCrop() throws {
        let solver = makeSolver(world: floorWorld(), maximumSpeed: 200)
        let ducked = SourceWorldWalkState(
            movement: SourceMoveData(
                origin: SourceVector3(
                    0,
                    0,
                    SourceCollisionConstants.distanceEpsilon
                ),
                isOnGround: true
            ),
            isDucked: true,
            viewOffset: SourceVector3(0, 0, 28)
        )

        let moved = try solver.simulate(
            state: ducked,
            command: SourceUserCommand(
                commandNumber: 1,
                forwardMove: 200,
                buttons: [.duck, .forward]
            )
        ).state

        XCTAssertTrue(moved.isDucked)
        XCTAssertEqual(moved.velocity.x, 10, accuracy: 0.000_01)
        XCTAssertEqual(moved.origin.x, 0.15, accuracy: 0.000_01)
        XCTAssertEqual(
            moved.movement.outputWishVelocity.x,
            66.666_664,
            accuracy: 0.000_01
        )
    }

    func testStandingHullCeilingTraceBlocksUnduckTransactionally() throws {
        var lowCeiling = floorWorld()
        lowCeiling.addAxisAlignedBox(
            SourceAABBCollider(
                mins: SourceVector3(-100, -100, 50),
                maxs: SourceVector3(100, 100, 100),
                contents: .solid,
                entityHandle: worldHandle
            )
        )
        let ducked = SourceWorldWalkState(
            movement: SourceMoveData(
                origin: SourceVector3(
                    0,
                    0,
                    SourceCollisionConstants.distanceEpsilon
                ),
                isOnGround: true
            ),
            isDucked: true,
            viewOffset: SourceVector3(0, 0, 28)
        )

        let blocked = try makeSolver(
            world: lowCeiling,
            maximumSpeed: 200
        ).simulate(
            state: ducked,
            command: SourceUserCommand(commandNumber: 1)
        ).state
        XCTAssertTrue(blocked.isDucked)
        XCTAssertEqual(blocked.origin, ducked.origin)
        XCTAssertEqual(blocked.viewOffset, ducked.viewOffset)

        let clear = try makeSolver(
            world: floorWorld(),
            maximumSpeed: 200
        ).simulate(
            state: blocked,
            command: SourceUserCommand(commandNumber: 2)
        ).state
        XCTAssertFalse(clear.isDucked)
        XCTAssertEqual(clear.viewOffset, SourceVector3(0, 0, 64))
    }

    func testAirDuckKeepsHullTopFixedAcrossBothEndpoints() throws {
        let solver = SourceWorldWalkSolver(
            collisionProvider: CollisionWorldWalkProvider(world: SourceCollisionWorld()),
            configuration: SourceWorldWalkConfiguration(
                movement: SourceMovementParameters(gravity: 0),
                maximumSpeed: 200
            )
        )
        let standing = SourceWorldWalkState(origin: SourceVector3(0, 0, 100))

        let ducked = try solver.simulate(
            state: standing,
            command: SourceUserCommand(commandNumber: 1, buttons: [.duck])
        ).state
        XCTAssertTrue(ducked.isDucked)
        XCTAssertEqual(ducked.origin.z, 136, accuracy: 0.000_01)
        XCTAssertEqual(
            ducked.origin.z + SourceWorldWalkSolver.duckHullMaxs.z,
            standing.origin.z + SourceWorldWalkSolver.standingHullMaxs.z,
            accuracy: 0.000_01
        )

        let stood = try solver.simulate(
            state: ducked,
            command: SourceUserCommand(commandNumber: 2)
        ).state
        XCTAssertFalse(stood.isDucked)
        XCTAssertEqual(stood.origin, standing.origin)
    }

    func testDuckEyeOffsetDrivesSourceWaterLevelSampling() throws {
        var shallowWater = floorWorld()
        shallowWater.addAxisAlignedBox(
            SourceAABBCollider(
                mins: SourceVector3(-100, -100, 0),
                maxs: SourceVector3(100, 100, 30),
                contents: .water,
                entityHandle: worldHandle
            )
        )
        let solver = makeSolver(
            world: shallowWater,
            maximumSpeed: 200
        )
        let origin = SourceVector3(
            0,
            0,
            SourceCollisionConstants.distanceEpsilon
        )
        let standing = try solver.simulate(
            state: SourceWorldWalkState(origin: origin, isOnGround: true),
            command: SourceUserCommand(commandNumber: 1)
        ).state
        XCTAssertEqual(standing.waterLevel, .feet)

        let ducked = try solver.simulate(
            state: SourceWorldWalkState(origin: origin, isOnGround: true),
            command: SourceUserCommand(commandNumber: 2, buttons: [.duck])
        ).state
        XCTAssertTrue(ducked.isDucked)
        XCTAssertEqual(ducked.waterLevel, .eyes)
    }

    func testUnsupportedCommandAndWorldFeaturesFailExplicitly() throws {
        let solver = makeSolver(world: floorWorld(), maximumSpeed: 200)
        let state = SourceWorldWalkState(origin: SourceVector3(0, 0, 1))

        let unsupportedCommands: [(SourceUserCommand, SourceWorldWalkError)] = [
            (
                SourceUserCommand(commandNumber: 1, upMove: 1),
                .unsupported(.verticalMove)
            ),
        ]
        for (command, expected) in unsupportedCommands {
            XCTAssertThrowsError(try solver.simulate(state: state, command: command)) {
                XCTAssertEqual($0 as? SourceWorldWalkError, expected)
            }
            XCTAssertEqual(state.origin, SourceVector3(0, 0, 1))
        }

        XCTAssertFalse(SourceWorldWalkSolver.unsupportedFeatures.contains(.stepUp))
        XCTAssertFalse(SourceWorldWalkSolver.unsupportedFeatures.contains(.jump))
        XCTAssertFalse(SourceWorldWalkSolver.unsupportedFeatures.contains(.duckTransition))
        XCTAssertFalse(SourceWorldWalkSolver.unsupportedFeatures.contains(.duckJump))
        XCTAssertFalse(SourceWorldWalkSolver.unsupportedFeatures.contains(.stuckRecovery))
        XCTAssertFalse(SourceWorldWalkSolver.unsupportedFeatures.contains(.waterJump))
        XCTAssertFalse(SourceWorldWalkSolver.unsupportedFeatures.contains(.waterCurrent))
        XCTAssertTrue(
            SourceWorldWalkSolver.unsupportedFeatures.contains(.dynamicWaterVolume)
        )
        XCTAssertFalse(SourceWorldWalkSolver.unsupportedFeatures.contains(.ladder))
        XCTAssertFalse(
            SourceWorldWalkSolver.unsupportedFeatures.contains(.displacementCollision)
        )
        XCTAssertTrue(
            SourceWorldWalkSolver.unsupportedFeatures.contains(.dynamicEntityCollision)
        )
        XCTAssertTrue(SourceWorldWalkSolver.unsupportedFeatures.contains(.vPhysics))

        var dead = state
        dead.movement.isDead = true
        XCTAssertThrowsError(
            try solver.simulate(state: dead, command: SourceUserCommand(commandNumber: 1))
        ) {
            XCTAssertEqual($0 as? SourceWorldWalkError, .unsupported(.deadPlayer))
        }

        var nonWalk = state
        nonWalk.moveType = .fly
        XCTAssertThrowsError(
            try solver.simulate(state: nonWalk, command: SourceUserCommand(commandNumber: 1))
        ) {
            XCTAssertEqual($0 as? SourceWorldWalkError, .unsupported(.nonWalkMoveType))
        }
    }

    func testStandingAndDuckedJumpsApplyGravityInSourceOrder() throws {
        let solver = makeSolver(world: floorWorld(), maximumSpeed: 200)
        for ducked in [false, true] {
            let start = SourceVector3(0, 0, SourceCollisionConstants.distanceEpsilon)
            var state = SourceWorldWalkState(origin: start, isOnGround: true)
            state.isDucked = ducked
            let tick = try solver.simulate(
                state: state,
                command: .init(commandNumber: 1, buttons: ducked ? [.jump, .duck] : [.jump]),
                maximumSpeed: 200, crouchedWalkSpeed: 0.3, jumpPower: 200
            )
            XCTAssertEqual(tick.state.velocity.z, ducked ? 188 : 182, accuracy: 0.0001)
            XCTAssertEqual(tick.state.origin.z - start.z, ducked ? 2.91 : 2.82, accuracy: 0.0001)
            XCTAssertEqual(tick.stepHeight, 0.15, accuracy: 0.0001)
        }
    }

    func testOversizedDiagonalGetsCappedBeforeDuckCrop() throws {
        let solver = makeSolver(world: floorWorld(), maximumSpeed: 200)
        var state = SourceWorldWalkState(origin: SourceVector3(0, 0, 1), isOnGround: true)
        state.isDucked = true
        let tick = try solver.simulate(
            state: state, command: .init(commandNumber: 1, forwardMove: 300, sideMove: 400, buttons: [.duck]),
            maximumSpeed: 200, crouchedWalkSpeed: 0.3, jumpPower: 200
        )
        XCTAssertEqual(tick.state.velocity.x, 5.4, accuracy: 0.0001)
        XCTAssertEqual(tick.state.velocity.y, -7.2, accuracy: 0.0001)
        XCTAssertEqual(tick.state.velocity.length, 9, accuracy: 0.0001)
    }

    func testRisingAirAccelerationUsesSourceQuarterFriction() throws {
        let solver = makeSolver(world: floorWorld(), maximumSpeed: 200)
        let tick = try solver.simulate(
            state: .init(origin: .init(0, 0, 32), velocity: .init(0, 0, 100)),
            command: .init(commandNumber: 1, forwardMove: 200)
        )
        XCTAssertEqual(tick.state.movement.surfaceFriction, 0.25)
        XCTAssertEqual(tick.state.velocity.x, 7.5, accuracy: 0.0001)
        XCTAssertEqual(tick.state.velocity.z, 88, accuracy: 0.0001)
    }

    func testGroundQuadrantRecoversSupportWithoutMovingIntoSteepFace() throws {
        struct Corner: SourceWorldWalkCollisionProvider {
            func traceWorldWalk(_ ray: SourceRay, mask: SourceContents) throws -> SourceGameTrace {
                var hit = SourceGameTrace(ray: ray)
                guard ray.delta.z == -2 else { return hit }
                let supported = ray.startOffset.x == 8 && ray.startOffset.y == -8
                hit.fraction = supported ? 0.75 : 0
                hit.endPosition = ray.actualStart + ray.delta * hit.fraction
                hit.plane = SourcePlane(normal: supported ? .init(0, 0, 1) : .init(1, 0, 0))
                hit.surface = SourceTraceSurface(name: supported ? "floor" : "wall")
                hit.entityHandle = SourceBaseHandle(entryIndex: 0, serialNumber: 0)
                return hit
            }
            func worldWalkPointContents(at point: SourceVector3, mask: SourceContents) throws -> SourceContents { .empty }
        }
        let solver = SourceWorldWalkSolver(collisionProvider: Corner())
        let tick = try solver.simulate(state: .init(origin: .zero), command: .init(commandNumber: 1))
        XCTAssertTrue(tick.state.isOnGround)
        XCTAssertEqual(tick.state.origin, .zero)
        XCTAssertEqual(tick.groundSurface?.name, "floor")
    }

    func testWaterExitRequiresClearanceAndCarriesImpulseThroughCanonicalState() throws {
        func solver(wallHeight: Float) -> SourceWorldWalkSolver {
            var world = waterWorld(maximumZ: 45)
            world.addAxisAlignedBox(SourceAABBCollider(mins: .init(30, -100, -20),
                maxs: .init(80, 100, wallHeight), contents: .solid, entityHandle: worldHandle))
            return makeSolver(world: world, maximumSpeed: 200)
        }
        let low = solver(wallHeight: 56)
        let blocked = solver(wallHeight: 118)
        let input = SourceUserCommand(commandNumber: 1)
        var canonical = SourceCanonicalEntityState.defaults(for: .player)
        let start = SourceWorldWalkState(origin: .zero)
        let exit = try low.simulate(state: start, command: input)
        XCTAssertEqual(exit.state.movement.waterJumpTime, 2000)
        XCTAssertEqual(exit.state.velocity.z, 240.64, accuracy: 0.001)
        XCTAssertEqual(exit.state.waterJumpVelocity, .init(50, 0, 0))
        canonical.applyPlayerWalkState(exit.state)
        let second = try low.simulate(state: canonical.playerWalkState, command: .init(commandNumber: 2))
        XCTAssertEqual(second.state.movement.waterJumpTime, 1985)
        XCTAssertEqual(second.state.velocity.x, 50)
        XCTAssertEqual(second.state.origin.x, 0.75, accuracy: 0.0001)
        XCTAssertEqual(try blocked.simulate(state: start, command: input).state.movement.waterJumpTime, 0)
        for velocity in [SourceVector3(-1, 0, 0), SourceVector3(0, 0, -181)] {
            let retreat = try low.simulate(state: .init(origin: .zero, velocity: velocity), command: input)
            XCTAssertEqual(retreat.state.movement.waterJumpTime, 0)
        }
    }

    func testGroundJumpUsesSourceHeightImpulseAndLeavesGround() throws {
        let solver = makeSolver(world: floorWorld(), maximumSpeed: 200)
        let state = SourceWorldWalkState(
            origin: SourceVector3(0, 0, SourceCollisionConstants.distanceEpsilon),
            isOnGround: true
        )

        let tick = try solver.simulate(
            state: state,
            command: SourceUserCommand(commandNumber: 1, buttons: [.jump])
        )

        XCTAssertFalse(tick.state.isOnGround)
        XCTAssertGreaterThan(tick.state.origin.z, state.origin.z)
        XCTAssertGreaterThan(tick.state.velocity.z, 0)
        XCTAssertEqual(tick.commandNumber, 1)
    }

    func testWaterMovesAndJumpSwims() throws {
        let waterSolver = makeSolver(
            world: waterWorld(contents: .water),
            maximumSpeed: 200
        )
        let state = SourceWorldWalkState(origin: SourceVector3(0, 0, 0))
        let swimming = try waterSolver.simulate(
            state: state,
            command: SourceUserCommand(
                commandNumber: 1,
                forwardMove: 200,
                buttons: [.jump]
            )
        )
        XCTAssertGreaterThan(swimming.state.origin.x, state.origin.x)
        XCTAssertGreaterThan(swimming.state.origin.z, state.origin.z)
        XCTAssertFalse(swimming.state.isOnGround)
        XCTAssertEqual(swimming.state.waterLevel, .eyes)
        XCTAssertEqual(swimming.state.velocity.x, 16.970_562, accuracy: 0.000_01)
        XCTAssertEqual(swimming.state.velocity.z, 110.970_56, accuracy: 0.000_01)
    }

    func testWaterLevelSamplesFeetWaistAndStandingEyeOffset() throws {
        let expectations: [(maximumZ: Float, level: SourcePlayerWaterLevel)] = [
            (20, .feet),
            (50, .waist),
            // The standing eye is at z + 64 in the Source player state. This
            // volume deliberately ends below the old hull-top approximation.
            (65, .eyes),
        ]

        for expectation in expectations {
            let solver = makeSolver(
                world: waterWorld(maximumZ: expectation.maximumZ),
                maximumSpeed: 200
            )
            let tick = try solver.simulate(
                state: SourceWorldWalkState(origin: .zero),
                command: SourceUserCommand(commandNumber: 1)
            )
            XCTAssertEqual(
                tick.state.waterLevel,
                expectation.level,
                "water top z=\(expectation.maximumZ)"
            )
        }
    }

    func testWaterMoveUsesSDKFrictionAccelerationSinkAndUpInput() throws {
        let solver = makeSolver(world: waterWorld(), maximumSpeed: 200)
        let state = SourceWorldWalkState(origin: .zero)

        let accelerated = try solver.simulate(
            state: state,
            command: SourceUserCommand(commandNumber: 1, forwardMove: 100)
        ).state
        XCTAssertEqual(accelerated.velocity.x, 12, accuracy: 0.000_01)
        XCTAssertEqual(accelerated.origin.x, 0.18, accuracy: 0.000_01)
        XCTAssertEqual(
            accelerated.movement.outputWishVelocity.x,
            12,
            accuracy: 0.000_01
        )

        let sinking = try solver.simulate(
            state: state,
            command: SourceUserCommand(commandNumber: 2)
        ).state
        XCTAssertEqual(sinking.velocity.z, -7.2, accuracy: 0.000_01)
        XCTAssertEqual(sinking.origin.z, -0.108, accuracy: 0.000_01)

        let rising = try solver.simulate(
            state: state,
            command: SourceUserCommand(commandNumber: 3, upMove: 50)
        ).state
        XCTAssertEqual(rising.velocity.z, 6, accuracy: 0.000_01)
        XCTAssertEqual(rising.origin.z, 0.09, accuracy: 0.000_01)

        let frictionState = SourceWorldWalkState(
            origin: .zero,
            velocity: SourceVector3(100, 0, 0)
        )
        let friction = try solver.simulate(
            state: frictionState,
            command: SourceUserCommand(commandNumber: 4)
        ).state
        XCTAssertEqual(friction.velocity.x, 94, accuracy: 0.000_01)
        XCTAssertEqual(friction.velocity.z, 0, accuracy: 0.000_01)
    }

    func testWaterAndSlimeJumpAuthorExactSDKVerticalSpeeds() throws {
        let state = SourceWorldWalkState(origin: .zero)
        let command = SourceUserCommand(commandNumber: 1, buttons: [.jump])

        let water = try makeSolver(
            world: waterWorld(contents: [.water, .detail]),
            maximumSpeed: 200
        ).simulate(state: state, command: command).state
        XCTAssertEqual(water.velocity.z, 118, accuracy: 0.000_01)

        let slime = try makeSolver(
            world: waterWorld(contents: [.water, .slime, .detail]),
            maximumSpeed: 200
        ).simulate(state: state, command: command).state
        XCTAssertEqual(slime.velocity.z, 99.2, accuracy: 0.000_01)
    }

    func testEnteringWaistWaterSuppressesSecondHalfGravity() throws {
        let world = SourceCollisionWorld(
            primitives: [
                .axisAlignedBox(
                    SourceAABBCollider(
                        mins: SourceVector3(0, -100, -100),
                        maxs: SourceVector3(100, 100, 100),
                        contents: .water,
                        entityHandle: worldHandle
                    )
                ),
            ]
        )
        let tick = try makeSolver(world: world, maximumSpeed: 200).simulate(
            state: SourceWorldWalkState(origin: SourceVector3(-0.1, 0, 0)),
            command: SourceUserCommand(commandNumber: 1, forwardMove: 200)
        )

        XCTAssertEqual(tick.state.waterLevel, .eyes)
        XCTAssertEqual(tick.state.velocity.z, -6, accuracy: 0.000_01)
    }

    func testWaterCurrentSixSDKDirectionsUseUnnormalizedBaseVelocity() throws {
        let cases: [(String, SourceContents, SourceVector3)] = [
            ("CURRENT_0", .current0, SourceVector3(1, 0, 0)),
            ("CURRENT_90", .current90, SourceVector3(0, 1, 0)),
            ("CURRENT_180", .current180, SourceVector3(-1, 0, 0)),
            ("CURRENT_270", .current270, SourceVector3(0, -1, 0)),
            ("CURRENT_UP", .currentUp, SourceVector3(0, 0, 1)),
            ("CURRENT_DOWN", .currentDown, SourceVector3(0, 0, -1)),
        ]

        for (name, current, direction) in cases {
            let solver = makeCurrentSolver(
                world: waterWorld(contents: [.water, current])
            )
            let state = try solver.simulate(
                state: SourceWorldWalkState(origin: .zero),
                command: SourceUserCommand(commandNumber: 1)
            ).state

            // PlayerMove and FullWalkMove each call CheckWater before
            // WaterMove, so 2 * (50 * WL_Eyes) moves this command. The final
            // CategorizePosition contributes the third persistent current.
            XCTAssertEqual(state.origin.x, direction.x * 4.5, accuracy: 0.000_01, name)
            XCTAssertEqual(state.origin.y, direction.y * 4.5, accuracy: 0.000_01, name)
            XCTAssertEqual(state.origin.z, direction.z * 4.5, accuracy: 0.000_01, name)
            XCTAssertEqual(state.velocity.x, 0, accuracy: 0.000_01, name)
            XCTAssertEqual(state.velocity.y, 0, accuracy: 0.000_01, name)
            XCTAssertEqual(state.velocity.z, 0, accuracy: 0.000_01, name)
            XCTAssertEqual(
                state.movement.baseVelocity.x,
                direction.x * 450,
                accuracy: 0.000_01,
                name
            )
            XCTAssertEqual(
                state.movement.baseVelocity.y,
                direction.y * 450,
                accuracy: 0.000_01,
                name
            )
            XCTAssertEqual(
                state.movement.baseVelocity.z,
                direction.z * 450,
                accuracy: 0.000_01,
                name
            )
            XCTAssertEqual(state.waterCurrentBaseVelocity, state.movement.baseVelocity)
            XCTAssertEqual(state.waterLevel, .eyes)
        }
    }

    func testWaterCurrentBitsCombineInSDKStatementOrderWithoutNormalization() throws {
        let contents: SourceContents = [
            .water,
            .current0,
            .current90,
            .current180,
            .currentUp,
        ]
        let state = try makeCurrentSolver(
            world: waterWorld(contents: contents)
        ).simulate(
            state: SourceWorldWalkState(origin: .zero),
            command: SourceUserCommand(commandNumber: 1)
        ).state

        XCTAssertEqual(state.origin.x, 0, accuracy: 0.000_01)
        XCTAssertEqual(state.origin.y, 4.5, accuracy: 0.000_01)
        XCTAssertEqual(state.origin.z, 4.5, accuracy: 0.000_01)
        XCTAssertEqual(state.movement.baseVelocity, SourceVector3(0, 450, 450))
        XCTAssertEqual(state.waterCurrentBaseVelocity, SourceVector3(0, 450, 450))
    }

    func testWaistAndFeetCurrentsUseLastProbeAndMovementBoundary() throws {
        var waistWorld = waterWorld(
            maximumZ: 50,
            contents: [.water, .current0]
        )
        waistWorld.addAxisAlignedBox(
            SourceAABBCollider(
                mins: SourceVector3(-100, -100, 60),
                maxs: SourceVector3(100, 100, 70),
                contents: .current90,
                entityHandle: worldHandle
            )
        )
        let waist = try makeCurrentSolver(world: waistWorld).simulate(
            state: SourceWorldWalkState(origin: .zero),
            command: SourceUserCommand(commandNumber: 1)
        ).state

        // Eye is dry but its complete contents are the final CheckWater probe.
        // WL_Waist swims and therefore moves with CURRENT_90, not the feet
        // volume's CURRENT_0.
        XCTAssertEqual(waist.waterLevel, .waist)
        XCTAssertEqual(waist.origin.x, 0, accuracy: 0.000_01)
        XCTAssertEqual(waist.origin.y, 3, accuracy: 0.000_01)
        XCTAssertEqual(waist.movement.baseVelocity, SourceVector3(0, 300, 0))

        var feetWorld = waterWorld(
            maximumZ: 20,
            contents: [.water, .current0]
        )
        feetWorld.addAxisAlignedBox(
            SourceAABBCollider(
                mins: SourceVector3(-100, -100, 30),
                maxs: SourceVector3(100, 100, 40),
                contents: .current180,
                entityHandle: worldHandle
            )
        )
        let feet = try makeCurrentSolver(world: feetWorld).simulate(
            state: SourceWorldWalkState(origin: .zero),
            command: SourceUserCommand(commandNumber: 2)
        ).state

        // WL_Feet does not enter WaterMove. Its two pre-move current samples
        // still displace AirMove, followed by post-move and gravity-decision
        // CheckWater samples that persist for the next command.
        XCTAssertEqual(feet.waterLevel, .feet)
        XCTAssertEqual(feet.origin.x, -1.5, accuracy: 0.000_01)
        XCTAssertEqual(feet.origin.z, -0.09, accuracy: 0.000_01)
        XCTAssertEqual(feet.velocity, SourceVector3(0, 0, -12))
        XCTAssertEqual(feet.movement.baseVelocity, SourceVector3(-200, 0, 0))
        XCTAssertEqual(feet.waterCurrentBaseVelocity, SourceVector3(-200, 0, 0))
    }

    func testWaterCurrentCanonicalRoundTripTransfersPriorMomentum() throws {
        let solver = makeCurrentSolver(
            world: waterWorld(contents: [.water, .current0])
        )
        var canonical = SourceCanonicalEntityState.defaults(for: .player)

        let first = try solver.simulate(
            state: canonical.playerWalkState,
            command: SourceUserCommand(commandNumber: 1)
        )
        canonical.applyPlayerWalkState(first.state)
        XCTAssertEqual(canonical.motion.baseVelocity, SourceVector3(450, 0, 0))
        XCTAssertEqual(
            canonical.motion.waterCurrentBaseVelocity,
            SourceVector3(450, 0, 0)
        )

        let second = try solver.simulate(
            state: canonical.playerWalkState,
            command: SourceUserCommand(commandNumber: 2)
        )
        canonical.applyPlayerWalkState(second.state)

        // CheckMovingGround transfers the unflagged prior base velocity with
        // Source's (1 + frametime * 0.5) factor before this command's currents.
        XCTAssertEqual(canonical.motion.linearVelocity.x, 453.375, accuracy: 0.000_01)
        XCTAssertEqual(canonical.transform.origin.x, 15.800_625, accuracy: 0.000_01)
        XCTAssertEqual(canonical.motion.baseVelocity, SourceVector3(450, 0, 0))
        XCTAssertEqual(
            canonical.motion.waterCurrentBaseVelocity,
            SourceVector3(450, 0, 0)
        )
    }

    func testBundledConstructWaterLeafDrivesWorldOnlySwimming() throws {
        let bsp = try SourceBSP(data: GModGameAssets.data(for: .construct, kind: .bsp))
        let waterOrigins = bsp.faces.compactMap { face -> SourceVector3? in
            guard face.textureInfoIndex >= 0 else { return nil }
            let textureInfo = bsp.textureInfo[Int(face.textureInfoIndex)]
            guard let materialName = bsp.textureName(
                forTextureDataIndex: Int(textureInfo.textureDataIndex)
            ), materialName.contains("water_13"),
               !materialName.contains("water_13_beneath") else { return nil }

            let firstEdge = Int(face.firstSurfaceEdge)
            let points = (0..<Int(face.surfaceEdgeCount)).map { offset in
                let signedEdge = bsp.surfaceEdges[firstEdge + offset]
                let edge = bsp.edges[Int(abs(Int64(signedEdge)))]
                let vertexIndex = signedEdge >= 0
                    ? Int(edge.firstVertex)
                    : Int(edge.secondVertex)
                return bsp.vertices[vertexIndex].point
            }
            guard !points.isEmpty else { return nil }
            let center = points.reduce(SourceVector3.zero) { partial, point in
                partial + SourceVector3(point.x, point.y, point.z)
            } / Float(points.count)
            return center - SourceVector3(0, 0, 65)
        }
        let origin = try XCTUnwrap(waterOrigins.first { candidate in
            let sampleOffsets: [Float] = [1, 36, 64]
            return sampleOffsets.allSatisfy { offset in
                guard let contents = try? bsp.worldPointContents(
                    at: candidate + SourceVector3(0, 0, offset),
                    mask: SourceMasks.water
                ) else { return false }
                return !contents.intersection(SourceMasks.water).isEmpty
            }
        }, "expected an authored gm_construct water leaf")
        let solver = SourceWorldWalkSolver(
            collisionProvider: SourceBSPWorldWalkCollisionProvider(bsp: bsp),
            configuration: SourceWorldWalkConfiguration(maximumSpeed: 200)
        )

        let tick = try solver.simulate(
            state: SourceWorldWalkState(origin: origin),
            command: SourceUserCommand(commandNumber: 1)
        )
        XCTAssertEqual(tick.state.waterLevel, .eyes)
        XCTAssertLessThan(tick.state.velocity.z, 0)
    }

    func testConstructRealLadderContentsPlaneClimbDescendJumpAndContactLoss() throws {
        let data = try GModGameAssets.data(for: .construct, kind: .bsp)
        let bsp = try SourceBSP(data: data)
        let ladderBrushes = bsp.brushes.enumerated().filter { _, brush in
            SourceContents(rawValue: UInt32(bitPattern: brush.contents)).contains(.ladder)
        }
        XCTAssertEqual(ladderBrushes.map(\.offset), [803])

        // Authored gm_construct LADDER brush 803 spans x -2932 ... -2908,
        // y -1058 ... -1056, z -144 ... -16. This standing origin is one
        // Source unit outside the -Y expanded hull face, in the authored room
        // leaf, so the SDK's exact
        // two-unit LadderDistance trace must select the map-authored plane.
        let origin = SourceVector3(-2920, -1075, -95)
        let towardLadder = SourceVector3(0, 1, 0)
        let contact = try bsp.traceWorld(
            SourceRay(
                start: origin,
                end: origin + towardLadder * SourceWorldWalkSolver.ladderDistance,
                mins: SourceWorldWalkSolver.standingHullMins,
                maxs: SourceWorldWalkSolver.standingHullMaxs
            ),
            mask: SourceWorldWalkSolver.ladderMask
        )
        XCTAssertTrue(contact.contents.contains(.ladder))
        XCTAssertEqual(contact.plane.normal, SourceVector3(0, -1, 0))
        XCTAssertEqual(contact.fraction, 0.484_375, accuracy: 0.000_001)

        let solver = SourceWorldWalkSolver(
            collisionProvider: SourceBSPWorldWalkCollisionProvider(bsp: bsp),
            configuration: SourceWorldWalkConfiguration(maximumSpeed: 200)
        )
        let facingLadder = SourceQAngle(pitch: 0, yaw: 90, roll: 0)

        let climbed = try solver.simulate(
            state: SourceWorldWalkState(origin: origin, viewAngles: facingLadder),
            command: SourceUserCommand(
                commandNumber: 1,
                tickCount: 1,
                viewAngles: facingLadder,
                forwardMove: 200,
                buttons: [.forward]
            )
        ).state
        XCTAssertEqual(climbed.moveType, .ladder)
        XCTAssertEqual(climbed.ladderNormal, SourceVector3(0, -1, 0))
        XCTAssertEqual(climbed.velocity.x, 0, accuracy: 0.000_01)
        XCTAssertEqual(climbed.velocity.y, 0, accuracy: 0.000_01)
        XCTAssertEqual(climbed.velocity.z, 200, accuracy: 0.000_01)
        XCTAssertEqual(
            climbed.origin.z - origin.z,
            SourceWorldWalkSolver.maximumClimbSpeed * SourceGlobalVars.intervalPerTick,
            accuracy: 0.000_001
        )

        let descended = try solver.simulate(
            state: climbed,
            command: SourceUserCommand(
                commandNumber: 2,
                tickCount: 2,
                viewAngles: facingLadder,
                forwardMove: -200,
                buttons: [.back]
            )
        ).state
        XCTAssertEqual(descended.moveType, .ladder)
        XCTAssertEqual(descended.velocity.x, 0, accuracy: 0.000_01)
        XCTAssertEqual(descended.velocity.y, 0, accuracy: 0.000_01)
        XCTAssertEqual(descended.velocity.z, -200, accuracy: 0.000_01)
        XCTAssertEqual(descended.origin.z, origin.z, accuracy: 0.000_001)

        let jumped = try solver.simulate(
            state: descended,
            command: SourceUserCommand(
                commandNumber: 3,
                tickCount: 3,
                viewAngles: facingLadder,
                buttons: [.jump]
            )
        ).state
        XCTAssertEqual(jumped.moveType, .walk)
        XCTAssertEqual(jumped.velocity.y, -SourceWorldWalkSolver.ladderJumpOffSpeed)
        XCTAssertLessThan(jumped.origin.y, descended.origin.y)

        var lostContact = descended
        lostContact.origin.y = -1084
        let detached = try solver.simulate(
            state: lostContact,
            command: SourceUserCommand(
                commandNumber: 4,
                tickCount: 4,
                viewAngles: facingLadder
            )
        ).state
        XCTAssertEqual(detached.moveType, .walk)
        XCTAssertEqual(detached.origin.y, lostContact.origin.y)
    }

    func testConstructAuthoredBrush137StepsUpSixteenUnits() throws {
        let bsp = try SourceBSP(
            data: GModGameAssets.data(for: .construct, kind: .bsp)
        )

        // Authored gm_construct world brush 137 has a west face at x -3200
        // and a walkable top at z 256. The adjacent authored floor is z 240,
        // so the standing hull must climb the real 16-unit map step.
        let origin = SourceVector3(-3217, -2816, 240.031_25)
        let destination = origin + SourceVector3(3, 0, 0)
        let blocked = try bsp.traceWorld(
            SourceRay(
                start: origin,
                end: destination,
                mins: SourceWorldWalkSolver.standingHullMins,
                maxs: SourceWorldWalkSolver.standingHullMaxs
            ),
            mask: SourceWorldWalkSolver.playerMask
        )
        XCTAssertTrue(blocked.didHitWorld)
        XCTAssertEqual(blocked.plane.normal, SourceVector3(-1, 0, 0))
        XCTAssertLessThan(blocked.fraction, 1)

        let solver = SourceWorldWalkSolver(
            collisionProvider: SourceBSPWorldWalkCollisionProvider(bsp: bsp),
            configuration: SourceWorldWalkConfiguration(maximumSpeed: 200)
        )
        let tick = try solver.simulate(
            state: SourceWorldWalkState(
                origin: origin,
                velocity: SourceVector3(200, 0, 0),
                isOnGround: true
            ),
            command: SourceUserCommand(
                commandNumber: 1,
                forwardMove: 200,
                buttons: [.forward]
            )
        )

        XCTAssertEqual(tick.state.origin, SourceVector3(-3214, -2816, 256.031_25))
        XCTAssertEqual(tick.state.velocity, SourceVector3(200, 0, 0))
        XCTAssertEqual(tick.stepHeight, 16)
        XCTAssertTrue(tick.state.isOnGround)
    }

    func testLadderTraceAndMalformedLadderStateFailTransactionally() throws {
        let throwingSolver = SourceWorldWalkSolver(
            collisionProvider: LadderContactThrowingProvider()
        )
        let input = SourceWorldWalkState(origin: SourceVector3(10, 20, 30))
        XCTAssertThrowsError(
            try throwingSolver.simulate(
                state: input,
                command: SourceUserCommand(
                    commandNumber: 1,
                    forwardMove: 200,
                    buttons: [.forward]
                )
            )
        ) {
            XCTAssertEqual($0 as? WorldWalkInjectedTraceError, .ladderContact)
        }
        XCTAssertEqual(input, SourceWorldWalkState(origin: SourceVector3(10, 20, 30)))

        var malformed = input
        malformed.moveType = .ladder
        malformed.ladderNormal = SourceVector3(.nan, 0, 0)
        XCTAssertThrowsError(
            try throwingSolver.simulate(
                state: malformed,
                command: SourceUserCommand(commandNumber: 2)
            )
        ) {
            XCTAssertEqual(
                $0 as? SourceWorldWalkError,
                .nonFinite("state ladderNormal.x")
            )
        }
        XCTAssertTrue(malformed.ladderNormal.x.isNaN)
    }

    func testProviderCannotInjectDynamicOrIdentitylessHits() throws {
        for (mode, expected) in [
            (
                ForcedWorldWalkProvider.Mode.dynamicEntity,
                SourceWorldWalkError.unsupportedDynamicEntity(7)
            ),
            (
                .missingIdentity,
                .hitMissingWorldIdentity
            ),
            (
                .nonUnitNormal,
                .inconsistentTrace("non-unit hit plane normal")
            ),
            (
                .inconsistentEndPosition,
                .inconsistentTrace("HitPos")
            ),
        ] {
            let solver = SourceWorldWalkSolver(
                collisionProvider: ForcedWorldWalkProvider(mode: mode)
            )
            XCTAssertThrowsError(
                try solver.simulate(
                    state: SourceWorldWalkState(origin: SourceVector3(0, 0, 1)),
                    command: SourceUserCommand(commandNumber: 1)
                )
            ) {
                XCTAssertEqual($0 as? SourceWorldWalkError, expected)
            }
        }
    }

    func testProviderMayReturnRealDisplacementSurfaceFlags() throws {
        let solver = SourceWorldWalkSolver(
            collisionProvider: ForcedWorldWalkProvider(mode: .displacement)
        )
        let tick = try solver.simulate(
            state: SourceWorldWalkState(origin: SourceVector3(0, 0, 10)),
            command: SourceUserCommand(commandNumber: 1)
        )

        XCTAssertTrue(tick.state.isOnGround)
    }

    func testShallowFloorAndWallOverlapRecoversBeforeApplyingCommand() throws {
        let solver = makeSolver(world: floorWorld(), maximumSpeed: 200)
        let state = SourceWorldWalkState(origin: SourceVector3(0, 0, -0.25))
        let input = SourceUserCommand(commandNumber: 8, forwardMove: 200)
        let tick = try solver.simulate(state: state, command: input)
        XCTAssertEqual(tick.recoveryOffset, SourceVector3(0, 0, 1))
        XCTAssertGreaterThan(tick.state.origin.x, 0)
        XCTAssertTrue(tick.state.isOnGround)
        XCTAssertEqual(tick, try solver.simulate(state: state, command: input))
        XCTAssertEqual(state.origin.z, -0.25)
        let wall = makeSolver(world: stairWorld(height: 128), maximumSpeed: 200)
        let clear = try wall.simulate(state: .init(origin: SourceVector3(-13, 0, 1)),
                                      command: .init(commandNumber: 1))
        XCTAssertLessThan(clear.recoveryOffset.x, 0)
        XCTAssertEqual(clear.recoveryOffset.z, 0)
    }


    func testTimedDuckReversesAndSurvivesCanonicalRoundTrip() throws {
        let solver = makeSolver(world: floorWorld(), maximumSpeed: 200)
        let floorZ = SourceCollisionConstants.distanceEpsilon
        var state = SourceWorldWalkState(origin: SourceVector3(0, 0, floorZ), isOnGround: true)
        func step(_ duck: Bool) throws {
            let next = try solver.simulate(state: state,
                command: .init(commandNumber: 1, buttons: duck ? [.duck] : []),
                maximumSpeed: 200, crouchedWalkSpeed: 0.3, jumpPower: 250,
                duckSpeed: 0.06, unDuckSpeed: 0.03).state
            var player = SourceCanonicalEntityState.defaults(for: .player)
            player.applyPlayerWalkState(next)
            XCTAssertEqual(player.playerWalkState, next)
            state = player.playerWalkState
        }
        try step(true)
        XCTAssertEqual(state.viewOffset.z, 58.375, accuracy: 0.001)
        XCTAssertFalse(state.isDucked)
        try step(true)
        XCTAssertEqual(state.viewOffset.z, 46, accuracy: 0.001)
        try step(false)
        XCTAssertEqual(state.viewOffset.z, 64)
        XCTAssertNil(state.duckProgress)
        for _ in 0..<4 { try step(true) }
        XCTAssertTrue(state.isDucked)
        XCTAssertEqual(state.viewOffset.z, 28)
        try step(false)
        XCTAssertEqual(state.viewOffset.z, 46, accuracy: 0.001)
        try step(true)
        XCTAssertLessThan(state.viewOffset.z, 46)
        try step(true)
        XCTAssertTrue(state.isDucked)
        XCTAssertEqual(state.origin.z, floorZ, accuracy: 0.0001)
    }

    func testDuckJumpDoesNotAutorepeatOnLanding() throws {
        let solver = makeSolver(world: floorWorld(), maximumSpeed: 200)
        var state = SourceWorldWalkState(origin: SourceVector3(0, 0, 1), isOnGround: true)
        let combo = SourceUserCommand(commandNumber: 1, buttons: [.jump, .duck])
        state = try solver.simulate(state: state, command: combo).state
        XCTAssertGreaterThan(state.velocity.z, 0)
        XCTAssertTrue(state.isDucked)
        for _ in 0..<70 { state = try solver.simulate(state: state, command: combo).state }
        XCTAssertTrue(state.isOnGround)
        XCTAssertEqual(state.velocity.z, 0)
        state = try solver.simulate(state: state, command: .init(commandNumber: 72)).state
        XCTAssertFalse(state.isDucked)
        XCTAssertGreaterThan(try solver.simulate(state: state, command: combo).state.velocity.z, 0)
    }

    func testEmbeddedAndNonFiniteInputsAreTransactionalFailures() throws {
        let solver = makeSolver(world: floorWorld(), maximumSpeed: 200)
        let embedded = SourceWorldWalkState(origin: SourceVector3(0, 0, -9))
        XCTAssertThrowsError(
            try solver.simulate(
                state: embedded,
                command: SourceUserCommand(commandNumber: 1)
            )
        ) {
            XCTAssertEqual(
                $0 as? SourceWorldWalkError,
                .embeddedInWorld(allSolid: true)
            )
        }
        XCTAssertEqual(embedded.origin, SourceVector3(0, 0, -9))

        var nonFinite = SourceWorldWalkState(origin: SourceVector3(0, 0, 1))
        nonFinite.velocity.x = .nan
        XCTAssertThrowsError(
            try solver.simulate(
                state: nonFinite,
                command: SourceUserCommand(commandNumber: 1)
            )
        ) {
            XCTAssertEqual($0 as? SourceWorldWalkError, .nonFinite("state velocity.x"))
        }
        XCTAssertTrue(nonFinite.velocity.x.isNaN)

        XCTAssertThrowsError(
            try solver.simulate(
                state: SourceWorldWalkState(origin: SourceVector3(0, 0, 1)),
                command: SourceUserCommand(commandNumber: 1, forwardMove: .infinity)
            )
        ) {
            XCTAssertEqual(
                $0 as? SourceWorldWalkError,
                .nonFinite("command forwardMove")
            )
        }

        XCTAssertThrowsError(
            try solver.simulate(
                state: SourceWorldWalkState(origin: SourceVector3(0, 0, 1)),
                command: SourceUserCommand(
                    commandNumber: 1,
                    forwardMove: .greatestFiniteMagnitude,
                    sideMove: .greatestFiniteMagnitude
                )
            )
        ) {
            XCTAssertEqual(
                $0 as? SourceWorldWalkError,
                .nonFinite("ladder wish velocity lengthSquared")
            )
        }
    }

    func testBundledConstructAndFlatgrassWalkSixteenTicksFromFirstPlayerStart() throws {
        struct ExpectedMap {
            let map: GModBundledMap
            let spawn: SourceVector3
            let angles: SourceQAngle
            let expectedX: Float
        }
        let expectedMaps = [
            ExpectedMap(
                map: .construct,
                spawn: SourceVector3(704, 132, -143),
                angles: SourceQAngle(pitch: 0, yaw: 180, roll: 0),
                expectedX: 666.546_55
            ),
            ExpectedMap(
                map: .flatgrass,
                spawn: SourceVector3(-512, 576, -12_287),
                angles: SourceQAngle(pitch: 0, yaw: 0, roll: 0),
                expectedX: -474.546_55
            ),
        ]

        for expected in expectedMaps {
            let data = try GModGameAssets.data(for: expected.map, kind: .bsp)
            let bsp = try SourceBSP(data: data)
            XCTAssertEqual(
                bsp.prebuiltWorldCollisionPrimitiveCount,
                bsp.brushes.count
            )
            let parsedSpawn = try XCTUnwrap(
                try parsePlayerStarts(try XCTUnwrap(bsp.entities.text)).first
            )
            XCTAssertEqual(parsedSpawn.origin, expected.spawn)
            XCTAssertEqual(parsedSpawn.angles, expected.angles)

            let solver = SourceWorldWalkSolver(
                collisionProvider: SourceBSPWorldWalkCollisionProvider(bsp: bsp),
                configuration: SourceWorldWalkConfiguration(maximumSpeed: 200)
            )
            var state = SourceWorldWalkState(
                origin: parsedSpawn.origin,
                viewAngles: parsedSpawn.angles
            )
            var collisionCount = 0

            for commandNumber in Int32(1) ... Int32(16) {
                let tick = try solver.simulate(
                    state: state,
                    command: SourceUserCommand(
                        commandNumber: commandNumber,
                        tickCount: commandNumber,
                        viewAngles: parsedSpawn.angles,
                        forwardMove: 200,
                        buttons: [.forward]
                    )
                )
                state = tick.state
                collisionCount += tick.collisionCount
                XCTAssertTrue(
                    state.isOnGround,
                    "\(expected.map.rawValue) left the spawn floor at command \(commandNumber)"
                )
                XCTAssertEqual(
                    state.origin.z,
                    parsedSpawn.origin.z - Float(0.968_75),
                    accuracy: 0.001
                )
            }

            XCTAssertEqual(state.origin.x, expected.expectedX, accuracy: 0.001)
            XCTAssertEqual(state.origin.y, expected.spawn.y, accuracy: 0.01)
            XCTAssertEqual(collisionCount, 0)
            XCTAssertEqual(state.velocity.length, 200, accuracy: 0.01)
        }
    }

    private func floorWorld() -> SourceCollisionWorld {
        SourceCollisionWorld(
            primitives: [
                .axisAlignedBox(
                    SourceAABBCollider(
                        mins: SourceVector3(-1_000, -1_000, -100),
                        maxs: SourceVector3(1_000, 1_000, 0),
                        contents: .solid,
                        entityHandle: worldHandle
                    )
                ),
            ]
        )
    }

    private func waterWorld(
        maximumZ: Float = 100,
        contents: SourceContents = .water
    ) -> SourceCollisionWorld {
        SourceCollisionWorld(
            primitives: [
                .axisAlignedBox(
                    SourceAABBCollider(
                        mins: SourceVector3(-100, -100, -100),
                        maxs: SourceVector3(100, 100, maximumZ),
                        contents: contents,
                        entityHandle: worldHandle
                    )
                ),
            ]
        )
    }

    private func stairWorld(
        height: Float,
        ceilingBottom: Float? = nil
    ) -> SourceCollisionWorld {
        var world = floorWorld()
        world.addAxisAlignedBox(
            SourceAABBCollider(
                mins: SourceVector3(2, -100, 0),
                maxs: SourceVector3(30, 100, height),
                contents: .solid,
                entityHandle: worldHandle
            )
        )
        if let ceilingBottom {
            world.addAxisAlignedBox(
                SourceAABBCollider(
                    mins: SourceVector3(-100, -100, ceilingBottom),
                    maxs: SourceVector3(100, 100, ceilingBottom + 20),
                    contents: .solid,
                    entityHandle: worldHandle
                )
            )
        }
        return world
    }

    private func makeSolver(
        world: SourceCollisionWorld,
        maximumSpeed: Float
    ) -> SourceWorldWalkSolver {
        SourceWorldWalkSolver(
            collisionProvider: CollisionWorldWalkProvider(world: world),
            configuration: SourceWorldWalkConfiguration(maximumSpeed: maximumSpeed)
        )
    }

    private func makeCurrentSolver(
        world: SourceCollisionWorld
    ) -> SourceWorldWalkSolver {
        SourceWorldWalkSolver(
            collisionProvider: CollisionWorldWalkProvider(world: world),
            configuration: SourceWorldWalkConfiguration(
                movement: SourceMovementParameters(
                    friction: 0,
                    acceleration: 0,
                    airAcceleration: 0
                ),
                maximumSpeed: 200
            )
        )
    }

    private func parsePlayerStarts(_ text: String) throws
        -> [(origin: SourceVector3, angles: SourceQAngle)] {
        let pairExpression = try NSRegularExpression(
            pattern: #"\"([^\"]+)\"\s+\"([^\"]*)\""#
        )
        var starts: [(origin: SourceVector3, angles: SourceQAngle)] = []
        for block in text.split(separator: "}", omittingEmptySubsequences: true) {
            let string = String(block)
            let range = NSRange(string.startIndex ..< string.endIndex, in: string)
            var values: [String: String] = [:]
            for match in pairExpression.matches(in: string, range: range) {
                guard let keyRange = Range(match.range(at: 1), in: string),
                      let valueRange = Range(match.range(at: 2), in: string) else {
                    continue
                }
                values[String(string[keyRange])] = String(string[valueRange])
            }
            guard values["classname"] == "info_player_start",
                  let origin = values["origin"],
                  let angles = values["angles"],
                  let originVector = parseVector(origin),
                  let angleVector = parseVector(angles) else {
                continue
            }
            starts.append(
                (
                    originVector,
                    SourceQAngle(
                        pitch: angleVector.x,
                        yaw: angleVector.y,
                        roll: angleVector.z
                    )
                )
            )
        }
        return starts
    }

    private func parseVector(_ value: String) -> SourceVector3? {
        let components = value.split(whereSeparator: \.isWhitespace)
        guard components.count == 3,
              let x = Float(components[0]),
              let y = Float(components[1]),
              let z = Float(components[2]) else {
            return nil
        }
        return SourceVector3(x, y, z)
    }
}
