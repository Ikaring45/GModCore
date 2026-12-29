import Foundation

public struct GMLuaRenderModel: Sendable {
    public struct Vertex: Sendable {
        let position, normal: SourceVector3
        let uv: SIMD2<Float>
        public init(_ position: SourceVector3, _ normal: SourceVector3, _ uv: SIMD2<Float>) {
            self.position = position
            self.normal = normal
            self.uv = uv
        }
    }
    public struct Part: Sendable {
        let start, count: Int
        let candidates: [String]
        public init(_ start: Int, _ count: Int, _ candidates: [String]) {
            self.start = start
            self.count = count
            self.candidates = candidates
        }
    }
    let vertices: [Vertex]
    let indices: [UInt32]
    let parts: [Part]
    public init(vertices: [Vertex], indices: [UInt32], parts: [Part]) {
        self.vertices = vertices
        self.indices = indices
        self.parts = parts
    }
}

public struct GMLuaRenderTarget: Equatable, Hashable, Sendable {
    public let name: String
    public let width, height: Int
    public let fullSize: Bool
    public let depthOnly: Bool
}

public struct GMLuaRenderStencil: Hashable, Sendable {
    public internal(set) var enabled = false
    public internal(set) var comparison = 8, fail = 1, pass = 1, depthFail = 1
    public internal(set) var reference: UInt32 = 0, readMask: UInt32 = 255, writeMask: UInt32 = 255
}

public struct GMLuaRenderStyle: Equatable, Sendable {
    public internal(set) var stencil = GMLuaRenderStencil()
    public internal(set) var modulation = SIMD4<Float>(repeating: 1)
    public internal(set) var clipping = false
    public internal(set) var planes = [SIMD4<Float>]()
    public internal(set) var depth = SIMD2<Float>(0, 1)
    public internal(set) var ignoreZ = false
    public internal(set) var writeZ = false
    public internal(set) var cull = 0
    public internal(set) var fog = SIMD4<Float>(0, 0, 0, 1)
    public internal(set) var fogMode = 0
    public internal(set) var fogRange = SIMD2<Float>(0, 1000)
    public internal(set) var materials = [String]()
    public enum ScreenBlend: Equatable, Sendable { case normal, add, multiply }
    public internal(set) var screenBlend: ScreenBlend = .normal
    public internal(set) var texture: GMLuaRenderTarget?
    public internal(set) var destination: GMLuaRenderTarget?
    /// A normalized left/top/width/height rectangle, relative to the attachment.
    public internal(set) var viewport = SIMD4<Float>(0, 0, 1, 1)
}

public struct GMLuaRenderView: Equatable, Sendable {
    public let origin: SourceVector3?
    public let angles: SourceQAngle?
    public let fov: Float?
    public let near, far: Float
}

public struct GMLuaRenderVertex: Equatable, Sendable {
    public let position: SourceVector3
    public let uv: SIMD2<Float>
    public let color: SIMD4<Float>
    init(_ p: SourceVector3, _ uv: SIMD2<Float>, _ c: SIMD4<Float>) {
        position = p
        self.uv = uv
        color = c
    }
}

public struct GMLuaRenderBeamPoint: Equatable, Sendable {
    public let point: SourceVector3
    public let width, coordinate: Float
    public let color: SIMD4<Float>
}

extension SourceVector3 {
    func renderCross(_ b: SourceVector3) -> SourceVector3 {
        SourceVector3(y*b.z-z*b.y, z*b.x-x*b.z, x*b.y-y*b.x)
    }
    func renderUnit(or fallback: SourceVector3) -> SourceVector3 {
        lengthSquared > 1e-16 ? self / length : fallback
    }
}

public enum GMLuaRenderGeometry: Equatable, Sendable {
    case triangles([GMLuaRenderVertex])
    case lines([GMLuaRenderVertex])
    case sprite(SourceVector3, SIMD2<Float>, SIMD4<Float>)
    case beam([GMLuaRenderBeamPoint])
    case screen(SIMD4<Float>)

    static func quad(center: SourceVector3, right: SourceVector3, up: SourceVector3,
                     color: SIMD4<Float>) -> [GMLuaRenderVertex] {
        let a = GMLuaRenderVertex(center-right+up, SIMD2(0,0), color)
        let b = GMLuaRenderVertex(center+right+up, SIMD2(1,0), color)
        let c = GMLuaRenderVertex(center+right-up, SIMD2(1,1), color)
        let d = GMLuaRenderVertex(center-right-up, SIMD2(0,1), color)
        return [a,b,c, a,c,d]
    }

    // Build facing geometry at presentation time, using the actual camera
    // (including chase camera). All input coordinates are still Source units.
    public func vertices(eye: SourceVector3, right: SourceVector3, up: SourceVector3) -> [GMLuaRenderVertex] {
        switch self {
        case .triangles(let v), .lines(let v): return v
        case let .sprite(p,size,c):
            return Self.quad(center:p, right:right*(size.x/2), up:up*(size.y/2), color:c)
        case let .screen(rect):
            return Self.quad(center: SourceVector3(2*rect.x+rect.z-1, 1-2*rect.y-rect.w, 0),
                             right: SourceVector3(rect.z,0,0), up: SourceVector3(0,rect.w,0),
                             color: SIMD4(repeating: 1))
        case let .beam(points):
            var result = [GMLuaRenderVertex]()
            guard points.count >= 2 else { return [] }
            var lastSide = right
            for i in points.indices {
                let knot = points[i]
                let tangent = points[min(i+1, points.count-1)].point - points[max(0,i-1)].point
                var side = tangent.renderCross(eye-knot.point).renderUnit(or:lastSide)
                if i != 0 && side.dot(lastSide) < 0 { side = -side }
                lastSide = side
                let offset = side * (knot.width/2)
                result.append(.init(knot.point-offset, SIMD2(0,knot.coordinate), knot.color))
                result.append(.init(knot.point+offset, SIMD2(1,knot.coordinate), knot.color))
            }
            return result
        }
    }
}

public struct GMLuaRenderCapture: Equatable, Sendable {
    public let rect: SIMD4<Int>
    public let size: SIMD2<Int>
    public let target: GMLuaRenderTarget?
    public let png, alpha: Bool
    public let quality: Int
}

/// The Metal queue never re-enters Lua. A subsequent matching Capture can
/// consume the last completed image. Other rectangles and targets cannot.
public final class GMLuaRenderReadback: @unchecked Sendable, Equatable {
    public static func == (a: GMLuaRenderReadback, b: GMLuaRenderReadback) -> Bool { a === b }
    private let lock = NSLock()
    private var image: (GMLuaRenderCapture, Data)?
    private var pending = false
    public func reserve() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !pending else { return false }
        pending = true
        return true
    }
    public func complete(_ request: GMLuaRenderCapture, data: Data?) {
        lock.lock()
        defer { lock.unlock() }
        pending = false
        if let data, data.count <= 16 * 1024 * 1024 { image = (request, data) }
    }
    func take(_ request: GMLuaRenderCapture) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        guard image?.0 == request else { return nil }
        defer { image = nil }
        return image?.1
    }
}

public enum GMLuaRenderAction: Equatable, Sendable {
    case draw(GMLuaRenderGeometry)
    case clear(SIMD4<Float>?, depth: Bool, stencil: Bool)
    case copy(to: GMLuaRenderTarget)
    case blur(GMLuaRenderTarget, SIMD2<Float>, Int)
    case view(GMLuaRenderView)
    case hud(SIMD4<Float>)
    case capture(GMLuaRenderCapture, GMLuaRenderReadback)
}

public struct GMLuaRenderCommand: Equatable, Sendable {
    public let style: GMLuaRenderStyle
    public let action: GMLuaRenderAction
}

public struct GMLuaRenderFrame: Equatable, Sendable {
    public internal(set) var commands = [GMLuaRenderCommand]()
    var presentation: GMLuaRenderPresentation?
    public init() {}
    public var materialPaths: [String] {
        var seen = Set<String>()
        return commands.flatMap { $0.style.materials }.filter { seen.insert($0).inserted }
    }

    /// Consume exactly one intermediate scene once a drawable has been
    /// acquired. Without a queued Spin this is the ordinary completed frame.
    public func nextPresentation() -> GMLuaRenderFrame {
        guard let pending = presentation?.next() else { return self }
        var frame = GMLuaRenderFrame()
        frame.commands = pending
        return frame
    }
}

/// One queue per CLIENT, shared only with that CLIENT's drawables. Keep a
/// bounded number of immutable command prefixes, never Lua or a drawable.
final class GMLuaRenderPresentation: @unchecked Sendable, Equatable {
    static func == (a: GMLuaRenderPresentation, b: GMLuaRenderPresentation) -> Bool { a === b }
    private let lock = NSLock()
    private var queue = [[GMLuaRenderCommand]]()
    func submit(_ commands: [GMLuaRenderCommand]) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard queue.count < 8 else { return false }
        queue.append(commands)
        return true
    }
    func next() -> [GMLuaRenderCommand]? {
        lock.lock()
        defer { lock.unlock() }
        return queue.isEmpty ? nil : queue.removeFirst()
    }
}
