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
        let uv: SIMD2<Float>
    }
    struct Batch {
        let color: V
        let start: Int
        let count: Int
    }
    private(set) var vertices: [Vertex] = []
    private(set) var batches: [Batch] = []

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

    private mutating func triangle(_ a: V, _ b: V, _ c: V) {
        let u = b-a, v = c-a
        let n = V(u.y*v.z-u.z*v.y, u.z*v.x-u.x*v.z, u.x*v.y-u.y*v.x)
        let length = (n.x*n.x+n.y*n.y+n.z*n.z).squareRoot()
        guard length > 1e-6 else { return }
        let normal = SIMD4<Float>(GModMetalWorldScene.convertSourceVector(n/length), 0)
        for p in [a,b,c] {
            vertices.append(Vertex(position: SIMD4<Float>(GModMetalWorldScene.convertSourceVector(p),1),
                                   normal: normal, uv: .zero))
        }
    }

    private mutating func shell(_ rings: [[V]], _ color: V) {
        let start = vertices.count
        let end = rings.count-1
        for i in 0..<rings[0].count {
            let j = (i+1) % rings[0].count
            for k in 0..<end {
                let a = rings[k][i], b = rings[k][j], c = rings[k+1][j], d = rings[k+1][i]
                triangle(a,b,c)
                triangle(a,c,d)
            }
            if i != 0 && j != 0 {
                triangle(rings[0][0],rings[0][j],rings[0][i])
                triangle(rings[end][0],rings[end][i],rings[end][j])
            }
        }
        batches.append(Batch(color: color, start: start, count: vertices.count-start))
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
