import Foundation

/// CBaseEntity::SetParent stores the child's pose in the new parent's
/// coordinate system. Its own CBaseToggle/rotor keeps advancing independently.
/// Keep the bind pose as well, so ClearParent preserves an active stroke.
struct SourceBrushHierarchy: Sendable {
    private struct Binding: Sendable {
        let raw: SourceEntityTransform
        let owner: SourceEntityTransform
        let world: SourceEntityTransform
        let local: SourcePhysicsFixedConstraintPose

        func resolve(parent: SourceEntityTransform, motion: SourceEntityTransform) -> SourceEntityTransform {
            if parent == owner && motion == raw { return world }
            let origin = parent.transformPointFromLocal(local.attachedOriginInReference)
            let axis = SourcePhysicsConstraintQuaternion(parent.angles) * local.attachedRotationInReference
                * SourcePhysicsConstraintQuaternion(raw.angles).inverse
            return .init(origin:origin + axis.rotate(motion.origin-raw.origin),
                         angles:(axis * SourcePhysicsConstraintQuaternion(motion.angles)).sourceAngles)
        }
    }

    private let models: [Int:SourceInlineBrush]
    private var names: [String:[Int]] = [:]
    private var bindings: [Int:Binding] = [:]
    private(set) var parents: [Int:Int] = [:]
    private var order = [Int]()
    private(set) var rest = SourceBrushFrame()
    private(set) var mapParents: [(Int,String)] = []

    init(_ brushes: [SourceInlineBrush], entities: [SourceBSPParsedEntity]) {
        models = Dictionary(uniqueKeysWithValues:brushes.map { ($0.modelIndex,$0) })
        var seen = Set<Int>()
        for e in entities {
            guard let ref = e.value(forKey:"model"), ref.first == "*", let i = Int(ref.dropFirst()),
                  let b = models[i], b.kind.rawValue == e.value(forKey:"classname")?.lowercased(),
                  seen.insert(i).inserted else { continue }
            names["*\(i)"] = [i]
            for key in ["targetname","hammerid"] {
                if let name = e.value(forKey:key)?.lowercased(), !name.isEmpty,
                   name.first != "*", names[name]?.contains(i) != true {
                    names[name,default:[]].append(i)
                }
            }
            if let key = e.value(forKey:"parentname"), !key.isEmpty {
                mapParents.append((i,key))
            }
            if !b.kind.angular, b.kind != .vehicleClip, let s = e.value(forKey:"angles") {
                let a = s.split(whereSeparator:\.isWhitespace).compactMap { Float($0) }
                if a.count == 3 && a.allSatisfy(\.isFinite) && a.contains(where: { $0 != 0 }) {
                    rest.rotations[i] = .init(origin:b.origin,angles:.init(pitch:a[0],yaw:a[1],roll:a[2]))
                }
            }
        }
    }

    func ids(_ name: String) -> [Int] { names[name.lowercased()] ?? [] }

    // Topological evaluation, without recursion through map data. Refuse
    // cycles before changing any bindings, including multi-target inputs.
    mutating func bind(_ children: [Int], to name: String?, frame: SourceBrushFrame, raw: SourceBrushFrame) -> Bool {
        guard !children.isEmpty else { return false }
        var parentID: Int?
        var parent = SourceEntityTransform.identity
        if let name {
            let target = String(name.prefix { $0 != "," }).trimmingCharacters(in:.whitespaces)
            guard let id = ids(target).first, let b = models[id] else { return false }
            parentID = id
            parent = frame.pose(b)
        }
        var proposed = parents
        for id in children {
            guard models[id] != nil else { return false }
            proposed[id] = parentID
        }
        var sequence = [Int]()
        var visited = Set<Int>()
        var inPath = Set<Int>()
        for start in Set(bindings.keys).union(children).sorted() where !visited.contains(start) {
            var path = [Int]()
            var node: Int? = start
            while let i = node, !visited.contains(i) {
                guard inPath.insert(i).inserted else { return false }
                path.append(i)
                node = proposed[i]
            }
            for i in path.reversed() {
                visited.insert(i)
                sequence.append(i)
            }
        }
        for i in children {
            guard let b = models[i], parents[i] != parentID else { continue }
            let absolute = frame.pose(b)
            let motion = raw.pose(b)
            parents[i] = parentID
            if parentID == nil && absolute == motion { bindings[i] = nil; continue }
            bindings[i] = Binding(raw:motion,owner:parent,world:absolute,
                                  local:.init(reference:parent,attached:absolute))
        }
        order = sequence.filter { bindings[$0] != nil }
        return true
    }

    mutating func restore(_ id: Int) -> Bool {
        guard bindings.removeValue(forKey:id) != nil else { return false }
        parents[id] = nil
        order.removeAll { $0 == id }
        return true
    }

    func resolved(_ raw: SourceBrushFrame) -> SourceBrushFrame {
        var result = raw
        result.parents = parents
        for i in order {
            guard let link = bindings[i], let brush = models[i] else { continue }
            let parent = parents[i].flatMap { models[$0] }.map { result.pose($0) } ?? .identity
            let p = link.resolve(parent:parent,motion:raw.pose(brush))
            // The mesh is baked around the original BSP pivot. Translation
            // and rotation must both survive a parent's orbital motion.
            result.rotations[i] = .init(origin:brush.origin,angles:p.angles)
            let delta = p.origin-brush.origin
            result.offsets[i] = delta == .zero ? nil : delta
        }
        return result
    }
}
