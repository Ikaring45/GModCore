import Foundation
import GModEngine

/// Original local sandbox geometry. Vertices stay in model space and can be
/// shared by both limbs and by all four wheel instances across physics ticks.
struct GModDynamicsMesh {
    typealias V = SIMD3<Float>
    typealias Part = SourceDynamicsFrame.Part
    struct Vertex {
        let position: SIMD4<Float>
        let normal: SIMD4<Float>
        /// Display-sRGB enamel/stock colour and a material selector. The
        /// stride matches the existing DynamicEntityVertex depth pass.
        let surface: SIMD4<Float>
    }
    enum Key: Hashable {
        case prop(SourceSandboxKind)
        case cable, pin, ribbon
    }
    private enum Finish: Float { case paint, wood, steel, concrete, braid, pin, ribbon }
    private var finish: Finish = .paint
    private(set) var vertices: [Vertex] = []

    init(part: Part, half: SourceVector3) {
        let h = V(half.x, half.y, half.z)
        let iron = V(0.17,0.21,0.25), rubber = V(0.085,0.098,0.11)
        let alloy = V(0.67,0.73,0.77), ivory = V(0.91,0.92,0.88)
        let orange = V(1,0.57,0.08), teal = V(0.045,0.58,0.62)
        switch part {
        case .chassis:
            panel(.zero, h, 4, teal)
            panel(V(0,0,-5), V(24,53,3), 3, iron)
            panel(V(0,35,7), V(24,19,2), 2, teal)
            panel(V(0,-40,7), V(24,14,2), 2, teal)
            for side: Float in [-1,1] {
                panel(V(0,side*58,-2), V(27,2,3), 1, rubber)
                panel(V(side*19,58.5,3), V(6,0.8,2), 0.55, ivory)
                panel(V(side*19,-58.5,3), V(6,0.8,2), 0.55, V(1,0.16,0.05))
                panel(V(side*16,36,9.2), V(2,18,0.25), 0.2, ivory)
                panel(V(side*26,-3,7), V(2,18,2), 1, teal)
                panel(V(side*11,-10,10), V(8,11,3), 2, iron)
                panel(V(side*11,-19,19), V(8,2,8), 1.7, rubber)
                panel(V(side*11,-19,28), V(5,2,2.2), 1, iron)
                panel(V(side*21,-20,20), V(1.5,1.5,14), 1, iron)
            }
            panel(V(0,-20,34), V(22,1.6,1.6), 1, iron)
            panel(V(0,14,16), V(22,1,8), 0.7, V(0.135,0.29,0.34))
            panel(V(0,14,24), V(22,1.4,1), 0.7, iron)
            for y: Float in [-48,-44,-40,-36,-32] { panel(V(0,y,9.2), V(13,0.8,0.35), 0.25, iron) }
        case .wheel:
            drum(h.x, h.y, rubber)
            drum(h.x+0.1, h.y*0.68, alloy)
            drum(h.x+0.2, h.y*0.55, iron)
            for side: Float in [-1,1] {
                panel(V(side*(h.x+0.3),0,0), V(0.35,6.8,1), 0.25, alloy)
                panel(V(side*(h.x+0.3),0,0), V(0.35,1,6.8), 0.25, alloy)
                panel(V(side*(h.x+0.7),0,0), V(0.45,2,2), 0.4, teal)
            }
        case .head:
            panel(.zero, h, 2.2, orange)
            panel(V(0,h.y,0.65), V(3.6,0.7,1.6), 0.55, iron)
            panel(V(0,h.y+0.71,1), V(2.3,0.18,0.25), 0.1, teal)
        case .torso:
            panel(.zero, h, 2, orange)
            panel(V(0,0,-6.5), V(h.x+0.05,h.y+0.05,1.6), 1, iron)
            panel(V(0,h.y,2), V(3,0.4,3), 0.35, ivory)
            for s: Float in [-1,1] {
                panel(V(s*1.5,h.y+0.44,s*1.5+2), V(1.5,0.15,1.5), 0.1, rubber)
            }
        case .pelvis:
            panel(.zero,h,1.7,iron)
            panel(V(0,0,1.5),V(h.x+0.1,h.y+0.1,0.8),0.5,teal)
        case .upperArm, .forearm, .thigh, .shin, .foot, .hand:
            panel(.zero,h,1.2,orange)
            panel(V(0,0,h.z-1),V(h.x+0.05,h.y+0.05,1.1),0.8,iron)
            panel(V(0,0,1),V(h.x+0.04,h.y+0.04,0.6),0.4,ivory)
            if part == .shin { panel(V(0,1,-h.z+1.2),V(2.8,4,1.4),1,rubber) }
        }
    }

    private mutating func triangle(_ a: V, _ b: V, _ c: V, _ color: V) {
        let u = b-a, v = c-a
        let n = V(u.y*v.z-u.z*v.y, u.z*v.x-u.x*v.z, u.x*v.y-u.y*v.x)
        let length = (n.x*n.x+n.y*n.y+n.z*n.z).squareRoot()
        guard length > 1e-6 else { return }
        let normal = SIMD4<Float>(GModMetalWorldScene.convertSourceVector(n/length), 0)
        for p in [a,b,c] {
            vertices.append(Vertex(position: SIMD4<Float>(GModMetalWorldScene.convertSourceVector(p),1),
                                   normal: normal, surface: SIMD4<Float>(color,finish.rawValue)))
        }
    }

    private mutating func shell(_ rings: [[V]], _ color: V) {
        let end = rings.count-1
        for i in 0..<rings[0].count {
            let j = (i+1) % rings[0].count
            for k in 0..<end {
                let a = rings[k][i], b = rings[k][j], c = rings[k+1][j], d = rings[k+1][i]
                triangle(a,b,c,color)
                triangle(a,c,d,color)
            }
            if i != 0 && j != 0 {
                triangle(rings[0][0],rings[0][j],rings[0][i],color)
                triangle(rings[end][0],rings[end][i],rings[end][j],color)
            }
        }
    }

    private mutating func panel(_ p: V, _ h: V, _ bevel: Float, _ color: V) {
        let edge = min(bevel, min(h.x,min(h.y,h.z))*0.8)
        func ring(_ z: Float, _ inset: Float) -> [V] {
            let x = h.x-inset, y = h.y-inset, cut = edge * 0.68
            return [V(-x+cut,-y,z),V(x-cut,-y,z),V(x,-y+cut,z),V(x,y-cut,z),
                    V(x-cut,y,z),V(-x+cut,y,z),V(-x,y-cut,z),V(-x,-y+cut,z)].map { p+$0 }
        }
        shell([ring(-h.z,edge*0.5),ring(-h.z+edge,0),ring(h.z-edge,0),ring(h.z,edge*0.5)],color)
    }

    private mutating func drum(_ width: Float, _ radius: Float, _ color: V) {
        func ring(_ x: Float, _ r: Float) -> [V] {
            (0..<32).map { i in
                let a = Float(i)*Float.pi/16
                return V(x,r*cos(a),r*sin(a))
            }
        }
        shell([ring(-width,radius-1),ring(1-width,radius),ring(width-1,radius),ring(width,radius-1)],color)
    }
}

extension GModDynamicsMesh {
    // Model coordinates are in Source inches. The cable and beam are
    // normalized so both endpoints may move without a vertex upload.
    init(sandbox key: Key) {
        switch key {
        case .cable:
            finish = .braid
            cylinder(.zero, radius:1, low:0, high:1, color:V(repeating:1), sides:12)
        case .pin:
            finish = .pin
            var rings = [[V]]()
            for k in -3...3 {
                let a = Float(k) * .pi / 7
                rings.append(Self.circle(V(0,0,sin(a)),radius:cos(a),sides:12))
            }
            shell(rings,V(repeating:1))
        case .ribbon:
            // Local Metal X is the transverse direction and Y is the ray.
            let a = V(0,1,0), b = V(0,-1,0), c = V(0,-1,1), d = V(0,1,1)
            finish = .ribbon
            triangle(a,b,c,V(repeating:1))
            triangle(a,c,d,V(repeating:1))
        case let .prop(kind):
            switch kind {
            case .crate: crate()
            case .plank: plank()
            case .beam: girder()
            case .panel: wall()
            case .block: block()
            case .drum: barrel()
            }
        }
    }

    private static func circle(_ p: V, radius: Float, sides: Int) -> [V] {
        (0..<sides).map { i in
            let angle = Float(i) * (2 * Float.pi / Float(sides))
            return p + V(cos(angle)*radius,sin(angle)*radius,0)
        }
    }

    private mutating func cylinder(_ p: V, radius: Float, low: Float, high: Float,
                                   color: V, sides: Int = 16) {
        let a = Self.circle(p+V(0,0,low),radius:radius,sides:sides)
        let b = Self.circle(p+V(0,0,high),radius:radius,sides:sides)
        shell([a,b],color)
    }

    // A shallow raised strip in an arbitrary local plane. The frame is
    // right-handed, so cap and side normals agree on both sides of a prop.
    private mutating func strip(_ center: V, _ u: V, _ v: V, _ n: V, _ color: V) {
        let left: V = center - u
        let right: V = center + u
        let ring: [V] = [left - v, right - v, right + v, left + v]
        shell([ring.map { $0-n },ring.map { $0+n }],color)
    }

    private mutating func crate() {
        let oak = V(0.72,0.475,0.28), rail = V(0.91,0.71,0.45)
        let x = V(1,0,0), y = V(0,1,0), z = V(0,0,1)
        finish = .wood
        panel(.zero,V(repeating:13.85),0.38,V(0.29,0.17,0.10))
        for (u,v,n) in [(x,y,z),(x,-y,-z),(y,z,x),(y,-z,-x),(z,x,y),(z,-x,-y)] {
            finish = .wood
            for i in -2...2 {
                let center = n*13.9 + u*(Float(i)*5.05)
                strip(center,u*2.47,v*12.62,n*0.17,oak * (i.isMultiple(of:2) ? 1 : 0.9))
            }
            for s: Float in [-1,1] {
                strip(n*14.33 + u*(s*13.76),u*1.24,v*14.98,n*0.66,rail)
                strip(n*14.30 + v*(s*13.76),u*12.51,v*1.24,n*0.66,rail*0.96)
            }
            strip(n*14.40,(u+v)*11.8,(v-u)*0.72,n*0.34,rail*0.92)
            finish = .steel
            for a: Float in [-1,1] {
                for b: Float in [-1,1] {
                    let p = n*14.99 + u*(a*13.76) + v*(b*13.76)
                    strip(p,u*0.41,v*0.41,n*0.01,V(0.22,0.25,0.28))
                }
            }
        }
    }

    private mutating func plank() {
        finish = .wood
        panel(.zero,V(40,7.94,2.94),0.5,V(0.86,0.635,0.38))
        finish = .paint
        for s: Float in [-1,1] {
            panel(V(s*35,0,0),V(2.45,8,3),0.34,V(0.14,0.50,0.51))
            panel(V(s*30.8,0,0),V(0.44,7.99,2.99),0.3,V(0.14,0.50,0.51))
        }
    }

    private mutating func girder() {
        let oxide = V(0.73,0.285,0.205)
        finish = .steel
        panel(.zero,V(53.98,0.72,3.24),0.23,oxide*0.77)
        for s: Float in [-1,1] {
            panel(V(0,0,s*3.44),V(54,3.95,0.49),0.21,oxide)
            for a: Float in [-1,1] {
                panel(V(a*46,0,s*3.44),V(2.9,4,0.56),0.15,V(0.96,0.72,0.26))
            }
        }
        for x: Float in [-52,-25,0,25,52] {
            panel(V(x,0,0),V(0.49,3.79,3.09),0.19,oxide*0.94)
        }
    }

    private mutating func wall() {
        finish = .paint
        panel(.zero,V(29.6,2.35,21.6),0.38,V(0.145,0.41,0.455))
        for side: Float in [-1,1] {
            for x in -3...3 {
                panel(V(Float(x)*8,side*2.53,-2),V(1.85,0.38,17.9),0.34,V(0.26,0.585,0.61))
            }
            panel(V(0,side*2.45,17.95),V(28.4,0.21,1.46),0.16,V(0.83,0.9,0.86))
        }
        finish = .steel
        let frame = V(0.34,0.445,0.48)
        for s: Float in [-1,1] {
            panel(V(s*29,0,0),V(1,3,22),0.31,frame)
            panel(V(0,0,s*21),V(28.3,2.97,1),0.28,frame)
        }
    }

    private mutating func block() {
        finish = .concrete
        panel(.zero,V(12,12,7.97),0.9,V(0.64,0.675,0.68))
        for s: Float in [-1,1] {
            for t: Float in [-1,1] {
                panel(V(s*5.3,0,t*7.92),V(3.05,8.45,0.08),0.05,V(0.315,0.38,0.415))
            }
        }
    }

    private mutating func barrel() {
        let cobalt = V(0.145,0.41,0.67), rim = V(0.12,0.21,0.30)
        finish = .paint
        cylinder(.zero,radius:11.65,low:-17.6,high:17.6,color:cobalt)
        cylinder(.zero,radius:11.72,low:-5.5,high:5.5,color:V(0.91,0.9,0.79))
        for s: Float in [-1,1] {
            let v = V(0,0,1), u = V(s,0,0), n = V(0,-s,0)
            let t = (n*cos(Float.pi/16)+u*sin(Float.pi/16))
            let w = (u*cos(Float.pi/16)-n*sin(Float.pi/16))
            strip(t*11.50,(w+v)*1.11,(v-w)*1.11,t*0.03,V(0.95,0.49,0.20))
        }
        finish = .steel
        for s: Float in [-1,1] {
            cylinder(V(0,0,s*6.3),radius:12,low:-0.56,high:0.56,color:cobalt*0.73)
            cylinder(V(0,0,s*17.34),radius:12,low:-0.49,high:0.49,color:rim)
            cylinder(V(0,0,s*17.8),radius:11.15,low:-0.10,high:0.10,color:cobalt)
        }
        cylinder(V(6,3,0),radius:1.55,low:17.86,high:18,color:rim,sides:8)
    }
}
