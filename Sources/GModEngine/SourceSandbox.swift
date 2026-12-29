import Foundation

/// Original construction solids. Dimensions are in Source inches. These
/// descriptors are owned by the app and never used as evidence for a mounted PHY.
public enum SourceSandboxKind: String, CaseIterable, Sendable, Codable {
    case crate, plank, beam, panel, block, drum

    public var halfSize: SourceVector3 {
        switch self {
        case .crate: return .init(15,15,15)
        case .plank: return .init(40,8,3)
        case .beam: return .init(54,4,4)
        case .panel: return .init(30,3,22)
        case .block: return .init(12,12,8)
        case .drum: return .init(12,12,18)
        }
    }

    public var model: SourceEntityModelReference {
        .init("models/garryspad/construction/\(rawValue).mdl")
    }

    public var mass: Float {
        switch self {
        case .crate: return 18
        case .plank: return 8
        case .beam: return 16
        case .panel: return 12
        case .block: return 32
        case .drum: return 22
        }
    }

    public func makeBody() throws -> SourceCanonicalPropPhysicsBodyDefinition {
        typealias V = SourceVector3
        let h = halfSize, m = mass, metre: Float = 0.0254
        let size = h * metre
        var vertices = [V]()
        var faces = [(Int,Int,Int)]()
        let inertia: V
        if self == .drum {
            let n = 16
            for z in [-h.z,h.z] {
                for i in 0..<n {
                    let angle = 2 * Float.pi * Float(i) / Float(n)
                    vertices.append(V(h.x*cos(angle), h.y*sin(angle), z))
                }
            }
            for i in 0..<n {
                let next = (i+1) % n
                faces.append((i,next,i+n))
                faces.append((i+n,next,next+n))
            }
            for i in 1..<(n-1) {
                faces.append((0,i+1,i))
                faces.append((n,n+i,n+i+1))
            }
            // Uniform solid regular prism. The cross-section approaches
            // a circular disk as n increases.
            let radius2 = size.x * size.x
            let axial = radius2 * (2 + cos(2 * Float.pi / Float(n))) / 6
            let side = axial/2 + size.z*size.z/3
            inertia = V(side,side,axial) * m
        } else {
            for z in [-h.z,h.z] {
                vertices += [V(-h.x,-h.y,z),V(h.x,-h.y,z),V(h.x,h.y,z),V(-h.x,h.y,z)]
            }
            faces = [(0,2,1),(0,3,2),(4,5,6),(4,6,7),(0,1,5),(0,5,4),
                     (1,2,6),(1,6,5),(2,3,7),(2,7,6),(3,0,4),(3,4,7)]
            let xx = size.x*size.x, yy = size.y*size.y, zz = size.z*size.z
            inertia = V(yy+zz,xx+zz,xx+yy) * (m/3)
        }
        let triangles = try faces.map {
            try SourcePhysicsIndexedTriangle(first:$0.0,second:$0.1,third:$0.2,materialIndex:0)
        }
        let part = try SourcePhysicsMeshPartSnapshot(vertices:vertices,triangles:triangles)
        return try SourceCanonicalPropPhysicsBodyDefinition(
            solidIndex:0,shape:.init(topology:.convexParts,parts:[part]),
            massProperties:.init(massKilograms:m,principalInertia:inertia,massCenterLocal:.zero),
            damping:.init(linear:0.1,angular:0.1),motionType:.dynamicBody,materialIndex:0,
            isGravityEnabled:true,isCollisionEnabled:true,startsAwake:true)
    }
}

public enum SourceSandboxTool: String, CaseIterable, Sendable, Codable {
    case grab, weld, rope, axis, socket, slider, advanced, pulley, remove
}

public enum SourceSandboxStatus: Equatable, Sendable {
    case ready, spawned, grabbed, released, frozen, unfrozen, thrown, anchorSet, linked
    case removed, cleared, undone, cancelled, blocked, limitReached, aimAtProp, chooseOther
    case saved, restored, clearFirst, emptySlot
    case nothingToUndo, unavailable, rotated
}

public struct SourceSandboxProp: Equatable, Sendable {
    public let id: Int
    public let kind: SourceSandboxKind
    public let transform: SourceEntityTransform
    public let frozen: Bool
    public var ambient: SourceAmbientCube?
    public var halfSize: SourceVector3 { kind.halfSize }

    public init(id: Int, kind: SourceSandboxKind, transform: SourceEntityTransform,
                frozen: Bool, ambient: SourceAmbientCube? = nil) {
        self.id = id
        self.kind = kind
        self.transform = transform
        self.frozen = frozen
        self.ambient = ambient
    }
}

public struct SourceSandboxLine: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case rope, beam, weld, axis, slider, socket, tracer, projectile, explosion, tripwire, spore }
    public struct Rope: Equatable, Sendable {
        /// The interior display samples only. Start and end are the exact
        /// committed attachments and always live on the enclosing line.
        public let interior: [SourceVector3]
        public let width: Float
        public let material: String
        public let color: SourceCanonicalRopeColor?
        public let maximumLength: Float
        public let isRigid: Bool
    }
    public let start, end: SourceVector3
    public let kind: Kind
    public let rope: Rope?
    /// The local first-person attachment is independent of other energy beams.
    public let isPhysgunBeam: Bool

    public init(start: SourceVector3, end: SourceVector3, kind: Kind, rope: Rope? = nil,
                isPhysgunBeam: Bool = false) {
        self.isPhysgunBeam = kind == .beam && isPhysgunBeam
        self.start = start
        self.end = end
        self.kind = kind
        self.rope = rope
    }
}

/// Read-only HUD and Metal data. IDs are display identifiers. Physics and
/// undo keep full entity handles, including generation, on the SERVER lane.
public struct SourceSandboxFrame: Equatable, Sendable {
    public var enabled = false
    public var props = [SourceSandboxProp]()
    public var lines = [SourceSandboxLine]()
    public var decals = [SourcePaintDecalSnapshot]()
    public var trails = [SourceSpriteTrailSnapshot]()
    public var luaRender = GMLuaRenderFrame()
    public var effectTextures = [String:SourceToolTexture]()
    public var aimedID, heldID, anchorID: Int?
    public var tool: SourceSandboxTool = .grab
    public var hasBlueprint = false
    public var canUndo = false
    public let limit = 32
    public var status: SourceSandboxStatus = .ready
    public init() {}
}
