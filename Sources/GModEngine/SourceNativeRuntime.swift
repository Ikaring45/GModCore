import Foundation
#if canImport(PADSourceRuntime)
import PADSourceRuntime
#endif

/// Identifies the actual compiled backend, independent of map/content versions.
public enum SourceNativeRuntime {
    /// Shared CGameRules policy for dynamic entity pairs. BSP world solids
    /// are independent of this policy, including Sandbox world-only group 20.
    public static func shouldCollide(_ first: Int32, _ second: Int32) -> Bool {
        #if canImport(PADSourceRuntime)
        return PADSourceShouldCollide(first, second) != 0
        #else
        // CGameRules::ShouldCollide with the Source shared group numbering.
        let a = min(first, second), b = max(first, second)
        guard a >= 0, b < 20 else { return false }
        if a == 1 && b == 17 { return true }
        if (a == 5 || a == 8) && b == 17 { return false }
        if a == 10 || b == 10 || a == 1 || a == 2 { return false }
        if b == 14 && a != 9 || a == 5 && b == 15 { return false }
        if (a == 16 || b == 16) && a != 0 { return false }
        if a == 3 && (b == 3 || b == 5 || b == 8) { return false }
        if a == 6 && b == 6 || b == 4 && a != 0 { return false }
        if b == 13 && (a == 11 || a == 13) { return false }
        if b == 11 && (a == 5 || a == 7 || a == 9) { return false }
        if a == 12 || b == 12 { return a == 7 }
        return true
        #endif
    }

    public static var revision: String? {
        #if canImport(PADSourceRuntime)
        return String(cString: PADSourceRevision())
        #else
        return nil
        #endif
    }
}

/// SERVER CheckStuck advances even on rejected commands. Keep this on the
/// simulation lane, outside replicated Player state and prediction snapshots.
public struct SourceStuckProbe: Equatable, Sendable {
    public private(set) var nextOffset: Int32 = 0
    public private(set) var lastTestTime: Float = 0
    public init() {}
    public mutating func clearOffset() { nextOffset = 0 }

    #if canImport(PADSourceRuntime)
    mutating func probe(origin: SourceVector3, serverTime: Float?,
                        blocked: @escaping (SourceVector3) throws -> Bool) throws -> SourceVector3? {
        var state = PADStuckState(index: nextOffset, lastTest: lastTestTime)
        var point = origin.native
        let context = SourcePositionProbe(blocked)
        let result = withExtendedLifetime(context) {
            PADCheckStuck(&state, serverTime == nil ? 0 : 1, serverTime ?? 0, &point,
                          { pointer, point in
                guard let pointer else { return 1 }
                let box = Unmanaged<SourcePositionProbe>.fromOpaque(pointer).takeUnretainedValue()
                guard box.failure == nil else { return 1 }
                do { return try box.blocked(SourceVector3(point)) ? 1 : 0 }
                catch { box.failure = error; return 1 }
            }, Unmanaged.passUnretained(context).toOpaque())
        }
        if let error = context.failure { throw error }
        nextOffset = state.index
        lastTestTime = state.lastTest
        return result == 0 ? SourceVector3(point) : nil
    }
    #else
    // CGameMovement::CreateStuckTable. Preserve the repeated zero
    // entries and the final zero-initialized slot in the 54-element table.
    private static let recoveryOffsets: [SourceVector3] = {
        typealias V = SourceVector3
        let small: [Float] = [-0.125, 0, 0.125]
        let corners: [Float] = [-0.125, 0.125]
        var out = small.map { V(0, 0, $0) }
        out += small.map { V(0, $0, 0) }
        out += small.map { V($0, 0, 0) }
        for x in corners { for y in corners { for z in corners { out.append(V(x, y, z)) } } }
        let heights: [Float] = [0, 1, 6]
        let sides: [Float] = [-2, 0, 2]
        out += heights.map { V(0, 0, $0) }
        out += sides.map { V(0, $0, 0) }
        out += sides.map { V($0, 0, 0) }
        for z in heights { for x in sides { for y in sides { out.append(V(x, y, z)) } } }
        out.append(.zero)
        return out
    }()

    mutating func probe(origin: SourceVector3, serverTime: Float?,
                        blocked: @escaping (SourceVector3) throws -> Bool) throws -> SourceVector3? {
        guard try blocked(origin) else { clearOffset(); return origin }
        guard let time = serverTime else {
            for offset in Self.recoveryOffsets {
                let p = origin + offset
                if try !blocked(p) { clearOffset(); return p }
            }
            clearOffset()
            return nil
        }
        guard time.isFinite, lastTestTime < time - 0.05 else { return nil }
        let p = origin + Self.recoveryOffsets[Int(nextOffset)]
        let occupied = try blocked(p)
        lastTestTime = time
        nextOffset = occupied ? (nextOffset + 1) % Int32(Self.recoveryOffsets.count) : 0
        return occupied ? nil : p
    }
    #endif
}

#if canImport(PADSourceRuntime)
private final class SourceHullTraceContext {
    let trace: (SourceVector3, SourceVector3) throws -> SourceGameTrace
    var failure: Error?
    init(_ trace: @escaping (SourceVector3, SourceVector3) throws -> SourceGameTrace) {
        self.trace = trace
    }
}

private final class SourcePositionProbe {
    let blocked: (SourceVector3) throws -> Bool
    var failure: Error?
    init(_ blocked: @escaping (SourceVector3) throws -> Bool) { self.blocked = blocked }
}

extension SourceVector3 {
    var native: PADVec3 { PADVec3(x: x, y: y, z: z) }
    init(_ value: PADVec3) { self.init(value.x, value.y, value.z) }
}

extension SourceQAngle {
    var native: PADVec3 { PADVec3(x: pitch, y: yaw, z: roll) }
}

extension SourceMoveData {
    var native: PADMove {
        PADMove(origin: origin.native, velocity: velocity.native, base: baseVelocity.native,
                wish: outputWishVelocity.native, gravity: entityGravity, surfaceFriction: surfaceFriction,
                waterJumpTime: waterJumpTime, grounded: isOnGround ? 1 : 0, dead: isDead ? 1 : 0)
    }
    mutating func commit(_ result: PADMove) {
        origin = SourceVector3(result.origin)
        velocity = SourceVector3(result.velocity)
        baseVelocity = SourceVector3(result.base)
        outputWishVelocity = SourceVector3(result.wish)
    }

    /// All probes are synchronous. A Swift error aborts the C++ command
    /// transaction. Never publish the partial displacement or a placeholder hit.
    mutating func travel(_ mode: PADTravelMode, command: SourceUserCommand,
                         configuration c: SourceWorldWalkConfiguration,
                         trace: @escaping (SourceVector3, SourceVector3) throws -> SourceGameTrace
    ) throws -> PADTravelReport {
        var data = native
        let p = c.movement
        let input = PADTravelInput(angles: command.viewAngles.native,
            input: PADVec3(x: command.forwardMove, y: command.sideMove, z: command.upMove),
            maxSpeed: c.maximumSpeed, clientSpeed: c.clientMaximumSpeed, accel: p.acceleration,
            airAccel: p.airAcceleration, stepSize: c.stepSize, jumping: command.buttons.contains(.jump) ? 1 : 0)
        let vars = PADVars(dt: p.frameTime, gravity: p.gravity, maxVelocity: p.maximumVelocity,
                           friction: p.friction, stopSpeed: p.stopSpeed, airSpeedCap: p.airSpeedCap)
        let context = SourceHullTraceContext(trace)
        let report = withExtendedLifetime(context) {
            PADTravel(mode, &data, vars, input, { raw, start, end, out in
                guard let raw, let out else { return 0 }
                let box = Unmanaged<SourceHullTraceContext>.fromOpaque(raw).takeUnretainedValue()
                do {
                    let hit = try box.trace(SourceVector3(start), SourceVector3(end))
                    out.pointee = PADHullTrace(end: hit.endPosition.native, normal: hit.plane.normal.native,
                        fraction: hit.fraction, startSolid: hit.startSolid ? 1 : 0, allSolid: hit.allSolid ? 1 : 0)
                    return 1
                } catch {
                    box.failure = error
                    return 0
                }
            }, Unmanaged.passUnretained(context).toOpaque())
        }
        if let error = context.failure { throw error }
        commit(data)
        return report
    }

    mutating func perform(_ op: PADOperation, _ p: SourceMovementParameters,
                          direction: SourceVector3 = .zero, speed: Float = 0, acceleration: Float = 0) {
        var data = native
        let vars = PADVars(dt: p.frameTime, gravity: p.gravity, maxVelocity: p.maximumVelocity,
                           friction: p.friction, stopSpeed: p.stopSpeed, airSpeedCap: p.airSpeedCap)
        PADMovement(op, &data, vars, direction.native, speed, acceleration)
        commit(data)
    }
}

/// The immutable side/plane store is built once when a BSP is loaded. Trace
/// scratch, entering surface index and fractions are private to each C++ call.
final class SourceNativeBrush: @unchecked Sendable {
    private let storage: OpaquePointer
    init(planes: [SourcePlane], bevels: [Bool]?, contents: SourceContents) {
        let values = planes.enumerated().map { i, plane in
            PADPlane(normal: plane.normal.native, distance: plane.distance,
                     bevel: bevels?[i] == true ? 1 : 0)
        }
        storage = values.withUnsafeBufferPointer {
            PADCreateBrush($0.baseAddress, Int32($0.count), Int32(bitPattern: contents.rawValue))!
        }
    }
    deinit { PADDestroyBrush(storage) }

    func trace(_ ray: SourceRay, tolerance: Float, brush: SourceConvexBrush) -> SourceGameTrace {
        let hit = PADTraceBrush(storage, ray.start.native, (ray.start + ray.delta).native,
                                ray.extents.native, ray.isRay ? 1 : 0, ray.isSwept ? 1 : 0, tolerance)
        var result = SourceGameTrace(ray: ray)
        guard hit.startSolid != 0 || hit.fraction < 1 else { return result }
        result.startSolid = hit.startSolid != 0
        result.allSolid = hit.allSolid != 0
        // The host merges one result per primitive and requires overlap to
        // point at the original start, even for a sweep leaving a brush.
        result.fraction = result.startSolid ? 0 : hit.fraction
        result.fractionLeftSolid = ray.isSwept ? min(1, max(0, hit.leftSolid)) : 0
        result.endPosition = ray.actualStart + ray.delta * result.fraction
        result.contents = brush.contents
        result.entityHandle = brush.entityHandle
        result.surface = brush.surface
        if hit.side >= 0 {
            let side = Int(hit.side)
            result.plane = brush.planes[side]
            if let surfaces = brush.planeSurfaces { result.surface = surfaces[side] }
        }
        return result
    }
}
#endif
