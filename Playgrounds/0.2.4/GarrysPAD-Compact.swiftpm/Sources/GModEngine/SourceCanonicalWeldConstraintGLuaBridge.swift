import Foundation
import GModLua

/// Compensation seam for a helper entity whose create/spawn/activate journal
/// has not yet been published. The ordinary Entity ABI intentionally exposes
/// only created-state rollback; multi-step native constraints need this
/// narrower all-lifecycle transaction boundary.
public protocol SourceCanonicalUnpublishedEntityRollbackHost: AnyObject {
    @discardableResult
    func rollbackUnpublishedCanonicalEntity(
        _ identity: SourceCanonicalEntityIdentity
    ) throws -> SourceCanonicalEntitySnapshot
}

extension GMLuaSourceRuntimeAdapter:
    SourceCanonicalUnpublishedEntityRollbackHost {}

public struct SourceCanonicalWeldConstraintBinding: Equatable, Sendable {
    public let constraintType: String
    public let graphIdentifier: UInt64
    public let physicsConstraintID: SourcePhysicsConstraintID
    public let constraintEntity: SourceCanonicalEntityIdentity
    public let firstEntity: SourceCanonicalEntityIdentity
    public let secondEntity: SourceCanonicalEntityIdentity
    public let firstBodyID: SourcePhysicsBodyID
    public let secondBodyID: SourcePhysicsBodyID
    public let forceLimit: Float
}

/// Engine-owned cross-reference between Source's constraint Entity, the
/// canonical topology graph, and the backend constraint identity.
public final class SourceCanonicalWeldConstraintStore: @unchecked Sendable {
    private let lock = NSLock()
    private var bindingsByConstraintHandle: [
        UInt32: SourceCanonicalWeldConstraintBinding
    ] = [:]

    public init() {}

    public var bindings: [SourceCanonicalWeldConstraintBinding] {
        lock.lock()
        defer { lock.unlock() }
        return bindingsByConstraintHandle.values.sorted {
            $0.graphIdentifier < $1.graphIdentifier
        }
    }

    func binding(
        for constraintEntity: SourceCanonicalEntityIdentity
    ) -> SourceCanonicalWeldConstraintBinding? {
        lock.lock()
        defer { lock.unlock() }
        let binding = bindingsByConstraintHandle[
            constraintEntity.handle.rawValue
        ]
        guard binding?.constraintEntity == constraintEntity else { return nil }
        return binding
    }

    func bindings(
        involving entity: SourceCanonicalEntityIdentity
    ) -> [SourceCanonicalWeldConstraintBinding] {
        lock.lock()
        defer { lock.unlock() }
        return bindingsByConstraintHandle.values.filter {
            $0.firstEntity == entity || $0.secondEntity == entity
        }.sorted { $0.graphIdentifier < $1.graphIdentifier }
    }

    func contains(
        firstBodyID: SourcePhysicsBodyID,
        secondBodyID: SourcePhysicsBodyID
    ) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return bindingsByConstraintHandle.values.contains {
            $0.constraintType == "Weld" && (
                ($0.firstBodyID == firstBodyID && $0.secondBodyID == secondBodyID) ||
                ($0.firstBodyID == secondBodyID && $0.secondBodyID == firstBodyID)
            )
        }
    }

    func insert(_ binding: SourceCanonicalWeldConstraintBinding) {
        lock.lock()
        defer { lock.unlock() }
        precondition(
            bindingsByConstraintHandle[
                binding.constraintEntity.handle.rawValue
            ] == nil,
            "canonical weld constraint EHANDLE must be unique"
        )
        bindingsByConstraintHandle[
            binding.constraintEntity.handle.rawValue
        ] = binding
    }

    @discardableResult
    func remove(
        constraintEntity: SourceCanonicalEntityIdentity
    ) -> SourceCanonicalWeldConstraintBinding? {
        lock.lock()
        defer { lock.unlock() }
        guard let binding = bindingsByConstraintHandle[
            constraintEntity.handle.rawValue
        ], binding.constraintEntity == constraintEntity else { return nil }
        bindingsByConstraintHandle.removeValue(
            forKey: constraintEntity.handle.rawValue
        )
        return binding
    }
}

private final class SourceCanonicalWeldWeakEntityHost: @unchecked Sendable {
    weak var value: (any SourceCanonicalEntityLuaHost)?

    init(_ value: any SourceCanonicalEntityLuaHost) {
        self.value = value
    }
}

private final class SourceCanonicalWeldWeakPhysicsHost: @unchecked Sendable {
    weak var value: (any SourceCanonicalPhysicsObjectLuaHost)?

    init(_ value: any SourceCanonicalPhysicsObjectLuaHost) {
        self.value = value
    }
}

private final class SourceCanonicalWeldWeakCommandQueue: @unchecked Sendable {
    weak var value: (
        any SourceCanonicalPhysicsConstraintCommandQueue &
        SourceCanonicalPropPhysicsMutationCommandQueue
    )?

    init(
        _ value: any SourceCanonicalPhysicsConstraintCommandQueue &
            SourceCanonicalPropPhysicsMutationCommandQueue
    ) {
        self.value = value
    }
}

/// The SERVER routes for welds and pivot joints share the exact same
/// helper entity, graph ID, deferred command and rollback lifecycle.
/// Only the Swift IVP environment accepts pivot and hinge commands.
public final class SourceCanonicalWeldConstraintGLuaBridge:
    @unchecked Sendable
{
    public let store: SourceCanonicalWeldConstraintStore

    private let runtime: GMLuaRuntime
    private let state: LuaState
    private let registry: GMLuaEntityRegistry
    private let entityHost: SourceCanonicalWeldWeakEntityHost
    private let physicsHost: SourceCanonicalWeldWeakPhysicsHost
    private let commandQueue: SourceCanonicalWeldWeakCommandQueue
    private let constraintGraph: SourceCanonicalConstraintGraph
    private let supportsBreakableFixedConstraints: Bool
    private let supportsJointConstraints: Bool
    private let worldPhysicsBodyID: SourcePhysicsBodyID?
    // Stock Weld installs Ent2:DeleteOnRemove(Ent1) independently of the
    // weld helper. Retain full handles so reused entity slots are safe.
    private var dependents = [SourceCanonicalEntityIdentity: [SourceCanonicalEntityIdentity]]()
    private var pendingDependents = [SourceCanonicalEntityIdentity]()
    private var drainingDependents = false

    private init(
        runtime: GMLuaRuntime,
        registry: GMLuaEntityRegistry,
        entityHost: any SourceCanonicalEntityLuaHost,
        physicsHost: any SourceCanonicalPhysicsObjectLuaHost,
        commandQueue: any SourceCanonicalPhysicsConstraintCommandQueue &
            SourceCanonicalPropPhysicsMutationCommandQueue,
        constraintGraph: SourceCanonicalConstraintGraph,
        supportsBreakableFixedConstraints: Bool,
        supportsJointConstraints: Bool,
        worldPhysicsBodyID: SourcePhysicsBodyID?,
        store: SourceCanonicalWeldConstraintStore
    ) {
        self.runtime = runtime
        state = runtime.state
        self.registry = registry
        self.entityHost = SourceCanonicalWeldWeakEntityHost(entityHost)
        self.physicsHost = SourceCanonicalWeldWeakPhysicsHost(physicsHost)
        self.commandQueue = SourceCanonicalWeldWeakCommandQueue(commandQueue)
        self.constraintGraph = constraintGraph
        self.supportsBreakableFixedConstraints = supportsBreakableFixedConstraints
        self.supportsJointConstraints = supportsJointConstraints
        self.worldPhysicsBodyID = worldPhysicsBodyID
        self.store = store
    }

    @discardableResult
    public static func install(
        into runtime: GMLuaRuntime,
        entityHost: any SourceCanonicalEntityLuaHost,
        physicsHost: any SourceCanonicalPhysicsObjectLuaHost,
        commandQueue: any SourceCanonicalPhysicsConstraintCommandQueue &
            SourceCanonicalPropPhysicsMutationCommandQueue,
        constraintGraph: SourceCanonicalConstraintGraph,
        supportsBreakableFixedConstraints: Bool = false,
        supportsJointConstraints: Bool = false,
        worldPhysicsBodyID: SourcePhysicsBodyID? = nil,
        store: SourceCanonicalWeldConstraintStore =
            SourceCanonicalWeldConstraintStore()
    ) throws -> SourceCanonicalWeldConstraintGLuaBridge {
        guard runtime.realm == .server,
              !runtime.isClosed,
              let registry = runtime.entityRegistry,
              let typeSystem = runtime.typeSystem,
              let entityMetatable = typeSystem.metatable(named: "Entity") else {
            throw LuaError.runtime(
                "canonical constraint.Weld requires an open SERVER Entity runtime"
            )
        }
        if let worldPhysicsBodyID {
            guard worldPhysicsBodyID.entityIdentity.entryIndex == 0,
                  worldPhysicsBodyID.solidIndex == 0 else {
                throw LuaError.runtime("constraint.Weld expects worldspawn solid zero")
            }
        }
        let bridge = SourceCanonicalWeldConstraintGLuaBridge(
            runtime: runtime,
            registry: registry,
            entityHost: entityHost,
            physicsHost: physicsHost,
            commandQueue: commandQueue,
            constraintGraph: constraintGraph,
            supportsBreakableFixedConstraints: supportsBreakableFixedConstraints,
            supportsJointConstraints: supportsJointConstraints,
            worldPhysicsBodyID: worldPhysicsBodyID,
            store: store
        )
        try bridge.installFunctions(entityMetatable: entityMetatable)
        return bridge
    }

    private func installFunctions(entityMetatable: LuaTable) throws {
        // Stock stools check util.IsValidPhysicsObject before SetObject,
        // which stores a world hit directly in map coordinates. The BSP is
        // an immutable endpoint, so it has no dynamic PhysObj in the host.
        if let worldPhysicsBodyID, case let .table(util) = state.getGlobal("util") {
            let previous = try state.rawTableValue(for: .string("IsValidPhysicsObject"), in: util)
            if !previous.isNil {
                try state.setRawTableValue(
                    native("util.IsValidPhysicsObject", retaining: [previous]) { [self] arguments in
                        guard let entity = canonicalSnapshot(arguments.first), entity.kind == .world else {
                            return try state.call(previous, arguments: arguments)
                        }
                        return [.boolean(entity.identity == worldPhysicsBodyID.entityIdentity &&
                            entity.lifecycle == .active && arguments.count >= 2 &&
                            exactNonNegativeInteger(arguments[1]) == worldPhysicsBodyID.solidIndex)]
                    },
                    for: .string("IsValidPhysicsObject"), in: util
                )
            }
        }
        let constraintTable: LuaTable
        if case let .table(existing) = state.getGlobal("constraint") {
            constraintTable = existing
        } else {
            constraintTable = LuaTable()
        }

        let functions: [JointFunction] = supportsJointConstraints
            ? [.weld, .socket, .axis, .pulley, .slider, .advanced] : [.weld]
        for function in functions {
            try state.setRawTableValue(
                native("constraint.\(function.rawValue)") { [self] arguments in
                    try create(function, arguments: arguments)
                },
                for: .string(LuaString(function.rawValue)),
                in: constraintTable
            )
        }
        try state.setRawTableValue(
            native("constraint.RemoveAll") { [self] arguments in
                guard let entity = canonicalSnapshot(arguments.first) else {
                    return [.boolean(false), .number(0)]
                }
                let bindings = store.bindings(involving: entity.identity)
                for binding in bindings {
                    try remove(binding: binding)
                }
                return [
                    .boolean(!bindings.isEmpty),
                    .number(Double(bindings.count)),
                ]
            },
            for: .string("RemoveAll"),
            in: constraintTable
        )
        state.setGlobal("constraint", value: .table(constraintTable))

        // lua/includes/extensions/entity.lua replaces the early native method
        // while init.lua loads. Rebind after that load so the stock tool and
        // constraint module read the engine-owned graph without requiring a
        // fabricated NWBool compatibility layer.
        try state.setRawTableValue(
            native("Entity:IsConstrained") { [self] arguments in
                guard let entity = canonicalSnapshot(arguments.first) else {
                    throw LuaError.runtime(
                        "bad self to 'Entity:IsConstrained' " +
                        "(live canonical Entity expected)"
                    )
                }
                return [.boolean(constraintGraph.hasConstraints(
                    involving: entity.identity
                ))]
            },
            for: .string("IsConstrained"),
            in: entityMetatable
        )

        try state.setRawTableValue(
            native("Entity:Remove") { [self] arguments in
                guard let entity = canonicalSnapshot(arguments.first),
                      let host = entityHost.value else {
                    throw LuaError.runtime(
                        "bad self to 'Entity:Remove' (live canonical Entity expected)"
                    )
                }
                if let binding = store.binding(
                    for: entity.identity
                ) {
                    try remove(binding: binding)
                    return []
                }
                for binding in store.bindings(involving: entity.identity) {
                    try remove(binding: binding)
                }
                _ = try host.markCanonicalEntityForRemoval(entity.identity)
                try removeDependents(of: entity.identity)
                return []
            },
            for: .string("Remove"),
            in: entityMetatable
        )
    }

    private func removeDependents(of parent: SourceCanonicalEntityIdentity) throws {
        if let children = dependents.removeValue(forKey: parent) {
            pendingDependents.append(contentsOf: children.reversed())
        }
        guard !drainingDependents, !pendingDependents.isEmpty,
              let mt = runtime.typeSystem?.metatable(named: "Entity") else { return }
        drainingDependents = true
        defer {
            pendingDependents.removeAll()
            drainingDependents = false
        }
        // Re-enter the outermost Entity:Remove to also detach ropes and
        // nocollides. Queue nested removals iteratively for chains or cycles.
        let remove = try state.rawTableValue(for: .string("Remove"), in: mt)
        while let child = pendingDependents.popLast() {
            guard let current = registry.canonicalSnapshot(at: child.entryIndex),
                  current.identity == child, current.lifecycle != .pendingRemoval else { continue }
            _ = try state.call(remove, arguments: [registry.entity(at: child.entryIndex)])
        }
    }

    private func jointFlag(_ args: [LuaValue], _ index: Int) -> Bool? {
        guard args.indices.contains(index) else { return false }
        switch args[index] {
        case .nilValue: return false
        case let .boolean(on): return on
        case let .number(n) where n.isFinite: return n > 0
        default: return nil
        }
    }

    private enum JointFunction: String {
        case weld = "Weld", socket = "Ballsocket", axis = "Axis"
        case pulley = "Pulley", slider = "Slider", advanced = "AdvBallsocket"

        var minimumArguments: Int {
            switch self {
            case .weld: return 4
            case .socket: return 5
            case .axis, .slider: return 6
            case .pulley: return 8
            case .advanced: return 14
            }
        }
    }

    private func vector(_ value: LuaValue, _ name: String) -> SourceVector3? {
        guard let v = try? GMLuaVectorAngle.networkVectorComponents(from: value, function: name)
        else { return nil }
        let p = SourceVector3(Float(v.0), Float(v.1), Float(v.2))
        return p.lengthSquared.isFinite ? p : nil
    }

    private struct Mechanism {
        let kind: SourcePhysicsJointKind
        let localA: SourceVector3
        let localB: SourceVector3
        var noCollide = false
        var fields: [(String, LuaValue)]
    }

    private func mechanism(_ function: JointFunction, _ args: [LuaValue],
                           _ a: SourceEntityTransform, _ b: SourceEntityTransform) -> Mechanism? {
        guard let localA = vector(args[4], function.rawValue),
              let localB = vector(args[5], function.rawValue) else { return nil }
        let start = a.transformPointFromLocal(localA)
        let end = b.transformPointFromLocal(localB)
        func optional(_ index: Int) -> LuaValue { args.indices.contains(index) ? args[index] : .nilValue }
        func visual(_ index: Int) -> [(String, LuaValue)] {
            [("width", optional(index)), ("material", optional(index + 1)), ("color", optional(index + 2)),
             ("RopeRenderAvailable", .boolean(false))]
        }
        let positions = [("LPos1", args[4]), ("LPos2", args[5])]
        switch function {
        case .slider:
            let line = end - start
            guard line.lengthSquared.isFinite, line.lengthSquared > 1e-12 else { return nil }
            return Mechanism(kind: .slider(referenceAxis: a.inverseTransformDirectionToLocal(line)),
                             localA: localA, localB: localB, fields: positions + visual(6))
        case .pulley:
            guard let first = vector(args[6], function.rawValue),
                  let second = vector(args[7], function.rawValue) else { return nil }
            let total = (first - start).lengthSquared.squareRoot() + (second - end).lengthSquared.squareRoot()
            guard total.isFinite else { return nil }
            // The Lua test is 'if rigid then', so a numeric zero is truthy.
            let rigid = !acceptsDisabledFlag(args, index: 9)
            let fields = [("Ent4", args[1]), ("Bone4", args[3]), ("LPos1", args[4]),
                          ("LPos4", args[5]), ("WPos2", args[6]), ("WPos3", args[7]), ("rigid", optional(9))]
            return Mechanism(kind: .pulley(referencePulley: first, attachedPulley: second,
                                           totalLength: total, isRigid: rigid),
                             localA: localA, localB: localB, fields: fields + visual(10))
        case .advanced:
            func triple(_ index: Int, optionalFriction: Bool = false) -> SourceVector3? {
                var values = [Float]()
                for i in index..<(index + 3) {
                    if optionalFriction && optional(i).isNil { values.append(0); continue }
                    guard case let .number(value) = optional(i), Float(value).isFinite else { return nil }
                    values.append(Float(value))
                }
                return SourceVector3(values[0], values[1], values[2])
            }
            guard authoredLimit(args, at: 7) != nil, let low = triple(8), let high = triple(11),
                  let friction = triple(14, optionalFriction: true),
                  let rotate = jointFlag(args, 17), let suppress = jointFlag(args, 18),
                  let params = try? SourcePhysicsAdvancedBallSocketParameters(
                    minimumDegrees: low, maximumDegrees: high, friction: friction, onlyRotation: rotate)
            else { return nil }
            let keys = ["torquelimit", "xmin", "ymin", "zmin", "xmax", "ymax", "zmax",
                        "xfric", "yfric", "zfric", "onlyrotation", "nocollide"]
            // The helper entity is spawned at WPos1. LPos2 survives in the duplicator table.
            return Mechanism(kind: .advancedBallSocket(params), localA: localA,
                             localB: b.inverseTransformPointToLocal(start), noCollide: suppress,
                             fields: positions + keys.enumerated().map { ($0.element, optional(7 + $0.offset)) })
        default: return nil
        }
    }

    private func create(_ function: JointFunction, arguments: [LuaValue]) throws -> [LuaValue] {
        let minimum = function.minimumArguments
        let forceIndex = function == .advanced ? 6 : minimum
        guard arguments.count >= minimum,
              let firstEntity = canonicalSnapshot(arguments[0]),
              let secondEntity = canonicalSnapshot(arguments[1]),
              firstEntity.identity != secondEntity.identity,
              let firstSolid = exactNonNegativeInteger(arguments[2]),
              let secondSolid = exactNonNegativeInteger(arguments[3]),
              let forceLimit = function == .slider ? Float(0) : authoredLimit(arguments, at: forceIndex),
              let physicsHost = physicsHost.value,
              let entityHost = entityHost.value,
              let commandQueue = commandQueue.value else { return [.boolean(false)] }

        let firstBodyID = try SourcePhysicsBodyID(entityIdentity: firstEntity.identity, solidIndex: firstSolid)
        let secondBodyID = try SourcePhysicsBodyID(entityIdentity: secondEntity.identity, solidIndex: secondSolid)
        func transform(_ entity: SourceCanonicalEntitySnapshot, _ id: SourcePhysicsBodyID) -> SourceEntityTransform? {
            if entity.kind == .world && entity.lifecycle == .active && id == worldPhysicsBodyID &&
                (function != .weld || supportsJointConstraints) {
                return entity.transform
            }
            guard entity.kind == .propPhysics, let body = physicsHost.canonicalPhysicsObject(for: id),
                  body.bodyID == id else { return nil }
            return body.transform
        }
        guard let a = transform(firstEntity, firstBodyID), let b = transform(secondEntity, secondBodyID)
        else { return [.boolean(false)] }

        let scale = SourcePhysicsContract.kilogramsPerPound
        let build: (SourcePhysicsConstraintID) throws -> SourceCanonicalQueuedPhysicsConstraintCommand
        var fields = [(String, LuaValue)]()
        let deleteOnBreak = function == .weld && arguments.indices.contains(6) && arguments[6].isTruthy
        if function == .weld {
            guard jointFlag(arguments, 5) != nil, jointFlag(arguments, 6) != nil,
                  !store.contains(firstBodyID: firstBodyID, secondBodyID: secondBodyID)
            else { return [.boolean(false)] }
            // These are Lua conditionals in constraint.lua. In particular,
            // button.lua passes numeric zero, which is truthy in Lua.
            let suppress = arguments.indices.contains(5) && arguments[5].isTruthy
            fields = [("nocollide", .boolean(suppress)), ("deleteonbreak", .boolean(deleteOnBreak))]
            // Keep the BSP as the immovable reference for either click order.
            // Ent1/Ent2 in the Lua constraint table still follow the tool.
            let worldFirst = firstEntity.kind == .world
            build = { id in
                .createFixed(try .init(constraintID: id,
                    referenceBodyID: worldFirst ? firstBodyID : secondBodyID,
                    attachedBodyID: worldFirst ? secondBodyID : firstBodyID,
                    forceLimitKilogramInchesPerSecond: forceLimit * scale,
                    disableCollisions: suppress))
            }
        } else if function == .slider || function == .pulley || function == .advanced {
            guard let joint = mechanism(function, arguments, a, b) else { return [.boolean(false)] }
            fields = joint.fields
            // CRagdollConstraint reads angular stops and friction but never calls GetBreakParams.
            let load = function == .pulley ? forceLimit * scale : 0
            build = { id in
                .createJoint(try .init(constraintID: id,
                    reference: .init(bodyID: firstBodyID, kind: firstEntity.kind == .world ? .staticWorld : .body,
                                     localAnchor: joint.localA),
                    attached: .init(bodyID: secondBodyID, kind: secondEntity.kind == .world ? .staticWorld : .body,
                                    localAnchor: joint.localB),
                    kind: joint.kind, forceLimitKilogramInchesPerSecond: load,
                    disableCollisions: joint.noCollide))
            }
        } else {
            let pivot = function == .axis
            let flag = pivot ? 9 : 7
            guard let local = vector(arguments[4], function.rawValue),
                  let torque = authoredLimit(arguments, at: minimum + 1),
                  let suppress = jointFlag(arguments, flag)
            else { return [.boolean(false)] }
            if arguments.indices.contains(flag) { fields.append(("nocollide", arguments[flag])) }
            let localA, localB: SourceVector3
            let kind: SourcePhysicsJointKind
            let friction: Float
            fields.append(("torquelimit", .number(Double(torque))))
            if pivot {
                guard let other = vector(arguments[5], function.rawValue),
                      let value = authoredLimit(arguments, at: 8), (value * 1000).isFinite,
                      acceptsDisabledFlag(arguments, index: 11),
                      let types = runtime.typeSystem else { return [.boolean(false)] }
                let point = a.transformPointFromLocal(local)
                let tip: SourceVector3
                // LocalAxis is a second position in Phys1's frame, not a direction.
                if arguments.indices.contains(10), !arguments[10].isNil {
                    guard let end = vector(arguments[10], function.rawValue) else { return [.boolean(false)] }
                    tip = a.transformPointFromLocal(end)
                } else {
                    tip = b.transformPointFromLocal(other)
                }
                let line = tip - point
                guard line.lengthSquared.isFinite && line.lengthSquared > 1e-12 else { return [.boolean(false)] }
                localA = local
                localB = b.inverseTransformPointToLocal(point)
                kind = .hinge(referenceAxis: a.inverseTransformDirectionToLocal(line),
                              attachedAxis: b.inverseTransformDirectionToLocal(line))
                friction = value
                let axis = a.inverseTransformPointToLocal(tip)
                let axisValue = try GMLuaVectorAngle.makeNetworkVector(
                    Double(axis.x), Double(axis.y), Double(axis.z), typeSystem: types)
                fields += [("LPos1", arguments[4]), ("LPos2", arguments[5]), ("LocalAxis", axisValue),
                           ("friction", .number(Double(value)))]
            } else {
                // The stock Ballsocket API supplies one anchor in Phys2 space.
                localA = a.inverseTransformPointToLocal(b.transformPointFromLocal(local))
                localB = local
                kind = .ballSocket
                friction = 0
                fields.append(("LPos", arguments[4]))
            }
            build = { id in
                .createJoint(try .init(constraintID: id,
                    reference: .init(bodyID: firstBodyID, kind: firstEntity.kind == .world ? .staticWorld : .body,
                                     localAnchor: localA),
                    attached: .init(bodyID: secondBodyID, kind: secondEntity.kind == .world ? .staticWorld : .body,
                                    localAnchor: localB),
                    kind: kind, forceLimitKilogramInchesPerSecond: forceLimit * scale,
                    // CPhysBallSocket clears the torque channel after GetBreakParams.
                    torqueLimitKilogramMetersSquaredDegreesPerSecond: pivot ? torque * scale : 0,
                    friction: friction, disableCollisions: suppress))
            }
        }

        let graphRecord: SourceCanonicalConstraintRecord
        do {
            graphRecord = try constraintGraph.insert(entities: [
                firstEntity.identity,
                secondEntity.identity,
            ])
        } catch {
            return [.boolean(false)]
        }
        let physicsConstraintID = try SourcePhysicsConstraintID(
            rawValue: graphRecord.identifier
        )
        var constraintEntity: SourceCanonicalEntitySnapshot?
        var queuedCommands: [SourcePhysicsCommand] = []
        do {
            let created = try entityHost.createCanonicalEntity(
                kind: .physicsConstraint,
                at: nil,
                state: nil,
                playerUserID: nil
            )
            constraintEntity = created
            let luaConstraint = registry.entity(at: created.identity.entryIndex)
            guard registry.canonicalIdentity(for: luaConstraint) == created.identity else {
                throw LuaError.runtime(
                    "constraint failed to publish its exact constraint EHANDLE"
                )
            }

            let wake: [SourcePhysicsBodyID] = [firstBodyID, secondBodyID].filter { body in
                guard let worldPhysicsBodyID else { return true }
                return body != worldPhysicsBodyID
            }
            let command = try build(physicsConstraintID)
            try (physicsHost as? GMLuaSourceRuntimeAdapter)?.prepareConstraintEndpoints(wake)
            queuedCommands = try commandQueue.enqueueCanonicalPhysicsConstraintCommands([command])
            queuedCommands += try commandQueue.enqueueCanonicalPhysicsBodyCommands(
                wake.map { .mutate(try SourcePhysicsBodyMutationCommand(bodyID: $0, mutation: .wake)) }
            )
            _ = try entityHost.spawnCanonicalEntity(created.identity)
            _ = try entityHost.activateCanonicalEntity(created.identity)

            let binding = SourceCanonicalWeldConstraintBinding(
                constraintType: function.rawValue,
                graphIdentifier: graphRecord.identifier,
                physicsConstraintID: physicsConstraintID,
                constraintEntity: created.identity,
                firstEntity: firstEntity.identity,
                secondEntity: secondEntity.identity,
                firstBodyID: firstBodyID,
                secondBodyID: secondBodyID,
                forceLimit: forceLimit
            )
            try populateLuaConstraintTables(
                binding: binding,
                constraintValue: luaConstraint,
                extra: fields,
                firstValue: arguments[0],
                secondValue: arguments[1],
                firstBone: firstSolid,
                secondBone: secondSolid
            )
            store.insert(binding)
            if deleteOnBreak, firstEntity.kind != .world, secondEntity.kind != .world {
                var children = dependents[secondEntity.identity, default: []]
                children.removeAll { $0.entryIndex == firstEntity.identity.entryIndex }
                children.append(firstEntity.identity)
                dependents[secondEntity.identity] = children
            }
            // Preserve Lua result counts even without a keyframe_rope renderer.
            switch function {
            case .pulley: return [luaConstraint, .nilValue, .nilValue, .nilValue]
            case .slider: return [luaConstraint, .nilValue]
            default: return [luaConstraint]
            }
        } catch {
            if !queuedCommands.isEmpty {
                commandQueue.rollbackCanonicalPhysicsConstraintCommands(
                    queuedCommands
                )
            }
            if let constraintEntity {
                if let rollbackHost = entityHost as?
                    any SourceCanonicalUnpublishedEntityRollbackHost
                {
                    _ = try? rollbackHost.rollbackUnpublishedCanonicalEntity(
                        constraintEntity.identity
                    )
                } else if entityHost.canonicalSnapshot(
                    for: constraintEntity.identity
                )?.lifecycle == .created {
                    _ = try? entityHost.rollbackCanonicalEntityCreation(
                        constraintEntity.identity
                    )
                }
            }
            _ = constraintGraph.remove(identifier: graphRecord.identifier)
            throw LuaError.runtime("constraint.Weld failed: \(error)")
        }
    }

    private func remove(
        binding: SourceCanonicalWeldConstraintBinding
    ) throws {
        guard let host = entityHost.value,
              let queue = commandQueue.value else {
            throw LuaError.runtime(
                "constraint removal SERVER authority is unavailable"
            )
        }
        let commands = try queue.enqueueCanonicalPhysicsConstraintCommands([
            .delete(SourcePhysicsConstraintDeletionCommand(
                constraintID: binding.physicsConstraintID
            )),
        ])
        do {
            _ = try host.markCanonicalEntityForRemoval(
                binding.constraintEntity
            )
        } catch {
            queue.rollbackCanonicalPhysicsConstraintCommands(commands)
            throw error
        }
        detach(binding)
    }

    func detach(_ binding: SourceCanonicalWeldConstraintBinding) {
        _ = store.remove(constraintEntity: binding.constraintEntity)
        _ = constraintGraph.remove(identifier: binding.graphIdentifier)
    }

    private func populateLuaConstraintTables(
        binding: SourceCanonicalWeldConstraintBinding,
        constraintValue: LuaValue,
        extra: [(String, LuaValue)],
        firstValue: LuaValue,
        secondValue: LuaValue,
        firstBone: Int,
        secondBone: Int
    ) throws {
        guard let table = registry.luaTable(for: constraintValue) else {
            throw LuaError.runtime(
                "constraint Entity table is unavailable"
            )
        }
        let fields: [(String, LuaValue)] = [
            ("Type", .string(LuaString(binding.constraintType))),
            ("Ent1", firstValue),
            ("Ent2", secondValue),
            ("Bone1", .number(Double(firstBone))),
            ("Bone2", .number(Double(secondBone))),
            ("forcelimit", .number(Double(binding.forceLimit))),
            ("nocollide", .boolean(false)),
            ("deleteonbreak", .boolean(false)),
            ("ConstraintID", .number(Double(binding.physicsConstraintID.rawValue))),
        ]
        for (name, value) in fields + extra {
            try state.setRawTableValue(
                value,
                for: .string(LuaString(name)),
                in: table
            )
        }
        try appendConstraint(constraintValue, to: firstValue)
        try appendConstraint(constraintValue, to: secondValue)
    }

    private func appendConstraint(
        _ constraint: LuaValue,
        to entity: LuaValue
    ) throws {
        guard let entityTable = registry.luaTable(for: entity) else {
            throw LuaError.runtime(
                "constraint.Weld endpoint Entity table is unavailable"
            )
        }
        let constraints: LuaTable
        switch try state.rawTableValue(
            for: .string("Constraints"),
            in: entityTable
        ) {
        case let .table(existing):
            constraints = existing
        case .nilValue:
            constraints = LuaTable()
            try state.setRawTableValue(
                .table(constraints),
                for: .string("Constraints"),
                in: entityTable
            )
        default:
            throw LuaError.runtime(
                "constraint.Weld endpoint Constraints field is not a table"
            )
        }
        var index = 1
        // Existing arrays may contain holes. Preserve their ordering and use
        // the first free numeric slot, matching Lua's table insertion intent.
        while !(try state.rawTableValue(
            for: .number(Double(index)),
            in: constraints
        ).isNil) {
            index += 1
        }
        try state.setRawTableValue(
            constraint,
            for: .number(Double(index)),
            in: constraints
        )
    }

    private func canonicalSnapshot(
        _ value: LuaValue?
    ) -> SourceCanonicalEntitySnapshot? {
        guard let value else { return nil }
        return registry.canonicalSnapshot(for: value)
    }

    private func exactNonNegativeInteger(_ value: LuaValue) -> Int? {
        guard case let .number(number) = value,
              number.isFinite,
              number.rounded(.towardZero) == number,
              let result = Int(exactly: number),
              result >= 0 else { return nil }
        return result
    }

    // Stock Weld sets only forcelimit. Torque is a separate native option.
    private func authoredLimit(_ arguments: [LuaValue], at index: Int) -> Float? {
        guard arguments.indices.contains(index), !arguments[index].isNil else { return 0 }
        guard case let .number(value) = arguments[index], value.isFinite,
              value >= 0, value <= Double(Float.greatestFiniteMagnitude) else { return nil }
        if value == 0 { return 0 }
        let pounds = Float(value)
        guard supportsBreakableFixedConstraints,
              pounds * SourcePhysicsContract.kilogramsPerPound > 0 else { return nil }
        return pounds
    }

    private func acceptsDisabledFlag(
        _ arguments: [LuaValue],
        index: Int
    ) -> Bool {
        guard arguments.indices.contains(index) else { return true }
        switch arguments[index] {
        case .nilValue, .boolean(false):
            return true
        default:
            return false
        }
    }

    private func native(
        _ name: String,
        retaining retained: [LuaValue] = [],
        body: @escaping LuaNativeFunction
    ) -> LuaValue {
        .nativeFunction(LuaNativeFunctionBox(
            body,
            debugName: name,
            gcReferences: { [weak self] in
                guard let self else { return retained }
                return retained + self.store.bindings.compactMap {
                    let value = self.registry.entity(
                        at: $0.constraintEntity.entryIndex
                    )
                    return self.registry.canonicalIdentity(for: value) ==
                        $0.constraintEntity ? value : nil
                }
            }
        ))
    }
}

private extension LuaValue {
    var isNil: Bool {
        if case .nilValue = self { return true }
        return false
    }
}
