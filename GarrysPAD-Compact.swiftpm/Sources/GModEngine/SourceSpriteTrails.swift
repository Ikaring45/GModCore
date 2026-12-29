import Foundation
import GModLua

/// World-space ribbon points in tail-to-head order. Width is the full beam
/// width. Alpha already includes the entity's render brightness.
public struct SourceSpriteTrailSnapshot: Sendable, Equatable {
    public struct Point: Sendable, Equatable {
        public let position: SourceVector3
        public let width, alpha, texCoord: Float
    }
    public let owner: SourceCanonicalEntityIdentity
    public let attachment: Int
    public let material: String
    public let additive: Bool
    public let color: SourceVector3
    public let points: [Point]
}

/// Belongs to one SERVER execution lane. Sprite trails have GLua Entity
/// userdata, but own no solid, networked prop or mutable client-side table.
public final class SourceSpriteTrailRegistry: @unchecked Sendable {
    public typealias AttachmentPosition = @Sendable (SourceCanonicalEntitySnapshot, Int) -> SourceVector3?
    public typealias ModelAsset = @Sendable (SourceEntityModelReference) -> SourceStudioModelAsset?
    private struct Step {
        let position: SourceVector3
        let time: Double
        let texCoord: Float
    }

    private final class Trail {
        let owner: SourceCanonicalEntityIdentity
        let attachment: Int
        let material: String
        let additive: Bool
        let color: SourceVector3
        let alpha, startWidth, endWidth, resolution: Float
        let life: Double
        var steps: [Step] = []
        var nextUpdate = -Double.infinity
        var boundModel: SourceEntityModelReference?
        var boundOffset: SourceVector3?

        init(owner: SourceCanonicalEntityIdentity, attachment: Int, material: String,
             additive: Bool, color: SourceVector3, alpha: Float, startWidth: Float,
             endWidth: Float, resolution: Float, life: Double) {
            self.owner = owner
            self.attachment = attachment
            self.material = material
            self.additive = additive
            self.color = color
            self.alpha = alpha
            self.startWidth = startWidth
            self.endWidth = endWidth
            self.resolution = resolution
            self.life = life
        }

        // Source game/shared/SpriteTrail.cpp: sample at most 64 retained
        // points per lifetime, and always draw to the current attachment.
        func snapshot(at position: SourceVector3, time: Double) -> SourceSpriteTrailSnapshot {
            if let last = steps.last, time < last.time {
                steps.removeAll(keepingCapacity: true)
                nextUpdate = time
            }
            let distance = steps.last.map { (position - $0.position).length } ?? 0
            let coordinate = (steps.last?.texCoord ?? 0) + distance * resolution
            let current = Step(position: position, time: time, texCoord: coordinate.isFinite ? coordinate : 0)
            if time >= nextUpdate {
                if steps.isEmpty || distance > 2 {
                    if steps.count >= 64 { steps.removeFirst() }
                    steps.append(current)
                }
                nextUpdate = time + life / 64
            }
            // Native DrawModel emits the expired tail at zero opacity once
            // before retiring it. Retain only the last such point.
            let live = steps.firstIndex { $0.time + life > time } ?? steps.count
            var points = [SourceSpriteTrailSnapshot.Point]()
            points.reserveCapacity(steps.count + 1)
            for step in steps.dropFirst(max(0, live - 1)) {
                let remaining = Float(max(0, min(1, 1 - (time - step.time) / life)))
                let width = endWidth < 0 ? startWidth : endWidth + (startWidth - endWidth) * remaining
                points.append(.init(position: step.position, width: width, alpha: alpha * remaining,
                                    texCoord: step.texCoord))
            }
            if live > 0 { steps.removeFirst(live) }
            let head = SourceSpriteTrailSnapshot.Point(position: position, width: startWidth,
                                                        alpha: alpha, texCoord: current.texCoord)
            if points.last?.position == position {
                points[points.count - 1] = head
            } else {
                points.append(head)
            }
            return .init(owner: owner, attachment: attachment, material: material,
                         additive: additive, color: color, points: points)
        }
    }

    private weak var runtime: GMLuaRuntime?
    private let mirrorOwner = GMLuaSourceMirrorOwner()
    private let modelAsset: ModelAsset?
    private let attachmentPosition: AttachmentPosition?
    private var active: [SourceCanonicalEntityIdentity: Trail] = [:]
    private var serial = 0
    private var lastSample: Double?

    private init(runtime: GMLuaRuntime, modelAsset: ModelAsset?, attachmentPosition: AttachmentPosition?) {
        self.runtime = runtime
        self.modelAsset = modelAsset
        self.attachmentPosition = attachmentPosition
    }

    public static func install(
        in runtime: GMLuaRuntime,
        modelAsset: ModelAsset? = nil,
        attachmentPosition: AttachmentPosition? = nil
    ) throws -> SourceSpriteTrailRegistry {
        guard runtime.realm == .server, let meta = runtime.typeSystem?.metatable(named: "Entity"),
              runtime.entityRegistry != nil, case let .table(util) = runtime.state.getGlobal("util") else {
            throw LuaError.runtime("util.SpriteTrail requires a SERVER Entity registry")
        }
        let instance = SourceSpriteTrailRegistry(runtime: runtime, modelAsset: modelAsset,
                                                 attachmentPosition: attachmentPosition)
        let state = runtime.state
        try state.setRawTableValue(.nativeFunction(LuaNativeFunctionBox({ [instance] arguments in
            [try instance.create(arguments)]
        }, debugName: "util.SpriteTrail")), for: .string("SpriteTrail"), in: util)

        // Install after the constraint bridges. Preserve their dispatch and
        // GC roots for every other Entity, including all physical owners.
        for method in ["Remove", "GetPos", "GetParent"] {
            let key = LuaValue.string(LuaString(method))
            let previous = try state.rawTableValue(for: key, in: meta)
            let function = LuaNativeFunctionBox({ [weak state, instance] arguments in
                guard let state, let value = arguments.first else { return [] }
                if let registry = instance.runtime?.entityRegistry,
                   let identity = registry.sourceMirrorIdentity(for: value),
                   let trail = instance.active[identity] {
                    if method == "Remove" {
                        instance.remove(identity)
                        return []
                    }
                    guard let owner = instance.owner(of: trail, registry: registry) else {
                        return [state.getGlobal("NULL")]
                    }
                    if method == "GetParent" { return [registry.entity(at: owner.identity.index)] }
                    guard let system = instance.runtime?.typeSystem else { return [] }
                    let p = instance.position(trail, owner)
                    return [try GMLuaVectorAngle.makeNetworkVector(
                        Double(p.x), Double(p.y), Double(p.z), typeSystem: system
                    )]
                }
                let owner = method == "Remove" ? instance.runtime?.entityRegistry?.canonicalIdentity(for: value) : nil
                let result = try state.call(previous, arguments: arguments)
                if let owner { instance.retireChildren(of: owner) }
                return result
            }, debugName: "Entity:\(method)", gcReferences: { [previous] })
            try state.setRawTableValue(.nativeFunction(function), for: key, in: meta)
        }
        return instance
    }

    /// Invoke after the fixed tick on the owning SERVER execution lane.
    public func sample(time: Double) -> [SourceSpriteTrailSnapshot] {
        guard time.isFinite, let runtime, !runtime.isClosed, let registry = runtime.entityRegistry else { return [] }
        lastSample = time
        var snapshots = [SourceSpriteTrailSnapshot]()
        for id in active.keys.sorted(by: { $0.handle < $1.handle }) {
            guard let trail = active[id] else { continue }
            guard registry.sourceMirrorIdentity(for: registry.entity(at: id.index)) == id,
                  let owner = owner(of: trail, registry: registry) else {
                remove(id)
                continue
            }
            let p = position(trail, owner)
            guard p.lengthSquared.isFinite else { continue }
            snapshots.append(trail.snapshot(at: p, time: time))
        }
        return snapshots
    }

    private func position(_ trail: Trail, _ owner: SourceCanonicalEntitySnapshot) -> SourceVector3 {
        guard trail.attachment > 0 else { return owner.transform.origin }
        if let p = attachmentPosition?(owner, trail.attachment), p.lengthSquared.isFinite {
            return p
        }
        // Stock props use the immutable compiled bone pose. Cache only the
        // local point (including missing results) for this trail's model.
        if trail.boundModel != owner.model {
            trail.boundModel = owner.model
            trail.boundOffset = nil
            if let model = owner.model, let asset = modelAsset?(model) {
                trail.boundOffset = Self.attachmentOffset(asset.renderPayload, index: trail.attachment)
            }
        }
        if let offset = trail.boundOffset {
            return SourceStudioMatrix3x4(world: owner.transform).transformPoint(offset)
        }
        return owner.transform.origin
    }

    /// studiohdr_t::pLocalAttachment uses a zero-based table. The public
    /// Entity attachment index starts at one. The origin is the translation
    /// column of mstudioattachment_t::local in the indexed bone's space.
    private static func attachmentOffset(_ payload: SourceStudioImmutableRenderPayload,
                                         index: Int) -> SourceVector3? {
        payload.mdlData.withUnsafeBytes { (data: UnsafeRawBufferPointer) -> SourceVector3? in
            func int(_ p: Int) -> Int {
                Int(Int32(littleEndian: data.loadUnaligned(fromByteOffset: p, as: Int32.self)))
            }
            func scalar(_ p: Int) -> Float { Float(bitPattern: UInt32(truncatingIfNeeded: int(p))) }
            guard data.count >= 408 else { return nil }
            let count = int(240), start = int(244)
            guard (1...256).contains(count), index > 0, index <= count,
                  start >= 408, start <= data.count - count * 92 else { return nil }
            let row = start + (index - 1) * 92
            let bone = int(row + 8)
            guard payload.model.bones.indices.contains(bone) else { return nil }
            let local = SourceVector3(scalar(row + 24), scalar(row + 40), scalar(row + 56))
            let point = payload.model.defaultBoneToWorld()[bone].transformPoint(local)
            return point.lengthSquared.isFinite ? point : nil
        }
    }

    private func owner(of trail: Trail, registry: GMLuaEntityRegistry) -> SourceCanonicalEntitySnapshot? {
        guard let owner = registry.canonicalSnapshot(at: trail.owner.index),
              owner.identity == trail.owner, owner.lifecycle != .pendingRemoval,
              owner.lifecycle != .removed else { return nil }
        return owner
    }

    private func retireChildren(of owner: SourceCanonicalEntityIdentity) {
        for id in active.compactMap({ $0.value.owner == owner ? $0.key : nil }) { remove(id) }
    }

    private func remove(_ id: SourceCanonicalEntityIdentity) {
        guard active.removeValue(forKey: id) != nil, let runtime, let registry = runtime.entityRegistry else { return }
        let value = registry.entity(at: id.index)
        guard registry.sourceMirrorIdentity(for: value) == id else { return }
        runtime.dispatchContainedHostHook(named: "EntityRemoved", arguments: [value, .boolean(false)])
        registry.unregisterSourceMirror(owner: mirrorOwner, identity: id)
        invalidateIterator(runtime.state)
    }

    private func invalidateIterator(_ state: LuaState) {
        let invalidate = state.getGlobal("InvalidateInternalEntityCache")
        if case .luaFunction = invalidate {
            _ = try? state.call(invalidate, arguments: [.boolean(false)])
        }
    }

    private func create(_ arguments: [LuaValue]) throws -> LuaValue {
        guard let runtime, let registry = runtime.entityRegistry else { return .nilValue }
        let state = runtime.state
        let null = state.getGlobal("NULL")
        guard arguments.count >= 9, active.count < 256,
              let owner = registry.canonicalSnapshot(for: arguments[0]), owner.kind != .world,
              owner.lifecycle != .pendingRemoval, owner.lifecycle != .removed,
              case let .number(attachment) = arguments[1], let index = Int(exactly: attachment), index >= 0,
              case let .table(color) = arguments[2], case let .boolean(additive) = arguments[3],
              case let .number(startWidth) = arguments[4], (0...4096).contains(startWidth),
              case let .number(endWidth) = arguments[5], (-1...4096).contains(endWidth),
              case let .number(life) = arguments[6], life > 0, life <= 60,
              case let .number(resolution) = arguments[7], Float(resolution).isFinite,
              case let .string(path) = arguments[8], path.bytes.count <= 1024 else { return null }
        var material = path.utf8String.replacingOccurrences(of: "\\", with: "/").lowercased()
        guard !material.contains(":"), !material.unicodeScalars.contains(where: { $0.value < 32 }),
              (try? SourceLogicalPath.normalize(material, allowEmpty: false)) == material else { return null }
        if material.hasPrefix("materials/") { material.removeFirst(10) }
        if material.hasSuffix(".vmt") { material.removeLast(4) }
        guard !material.isEmpty, !material.hasSuffix("/") else { return null }
        func channel(_ name: String) throws -> Float? {
            let field = try state.rawTableValue(for: .string(LuaString(name)), in: color)
            if case .nilValue = field, name == "a" { return 1 }
            guard case let .number(value) = field, value.isFinite else { return nil }
            return Float(min(255, max(0, value)).rounded(.towardZero)) / 255
        }
        guard let r = try channel("r"), let g = try channel("g"), let b = try channel("b"),
              let alpha = try channel("a") else { return null }

        // Local effects use otherwise free non-networked entity slots. Never
        // adopt or overwrite an existing handle, including after slot reuse.
        let top = SourceEntityConstants.numEntEntries - 2
        guard let slot = (0..<256).map({ top - $0 }).first(where: {
            GMLuaTypeSystem.typedObject(from: registry.entity(at: $0))?.isValid != true
        }) else { return null }
        serial = serial % SourceEntityConstants.serialMask + 1
        let id = SourceCanonicalEntityIdentity(handle: .init(entryIndex: slot, serialNumber: serial))
        let entity = try registry.registerSourceMirror(owner: mirrorOwner, identity: id,
            kind: .entity, userID: nil, semanticValidity: true, className: "env_spritetrail")
        let trail = Trail(owner: owner.identity, attachment: index, material: material, additive: additive,
                          color: .init(r, g, b), alpha: alpha, startWidth: Float(startWidth),
                          endWidth: Float(endWidth), resolution: Float(resolution), life: life)
        let now = lastSample ?? runtime.timerScheduler?.currentTime ?? 0
        _ = trail.snapshot(at: position(trail, owner), time: now)
        active[id] = trail
        invalidateIterator(state)
        runtime.dispatchContainedHostHook(named: "OnEntityCreated", arguments: [entity])
        return entity
    }
}
