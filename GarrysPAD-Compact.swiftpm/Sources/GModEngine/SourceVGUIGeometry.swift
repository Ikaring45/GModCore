import Foundation
#if canImport(PADSourceRuntime)
import PADSourceRuntime
#endif

/// Screen-space positions and texture coordinates after Source Clip2D.
/// Every two vertices make a line or every three make a triangle.
public struct SourceVGUIGeometry: Sendable, Equatable {
    public let vertices: [SIMD4<Float>]
    public let lines: Bool
    public let clipped: Bool
    public let bounds: GMLuaPanelRect

    init?(_ input: [SIMD4<Float>], lines: Bool, clip: GMLuaPanelRect) {
        guard input.count >= (lines ? 2 : 3), input.count <= 4096,
              !lines || input.count.isMultiple(of:2),
              input.allSatisfy({ abs($0.x) < 1e9 && abs($0.y) < 1e9 && abs($0.z) < 1e9 && abs($0.w) < 1e9 })
        else { return nil }
        let l = Float(clip.x), t = Float(clip.y), r = Float(clip.x+clip.width), b = Float(clip.y+clip.height)
        guard l < r, t < b else { return nil }
        var list = [SIMD4<Float>]()
        #if canImport(PADSourceRuntime)
        let points = input.map { PADSurfaceVertex(m_Position:.init(x:$0.x,y:$0.y),m_TexCoord:.init(x:$0.z,y:$0.w)) }
        var output = [PADSurfaceVertex](repeating:.init(),count:lines ? 2 : 64*16)
        let capacity = Int32(output.count)
        func vertex(_ i: Int) -> SIMD4<Float> {
            let v = output[i]
            return .init(v.m_Position.x,v.m_Position.y,v.m_TexCoord.x,v.m_TexCoord.y)
        }
        func emit(_ polygon: ArraySlice<PADSurfaceVertex>) {
            let n = polygon.withUnsafeBufferPointer {
                Int(PADClipSurface($0.baseAddress,Int32($0.count),l,t,r,b,&output,capacity))
            }
            if lines {
                if n == 2 { list.append(vertex(0)); list.append(vertex(1)) }
            } else if n >= 3 {
                for i in 2..<n {
                    list.append(vertex(0)); list.append(vertex(i-1)); list.append(vertex(i))
                }
            }
        }
        #else
        let points = input
        // Clip2D processes top, bottom, left and right in order. Positions
        // and UV use the same edge parameter, including on reversed lines.
        func emit(_ polygon: ArraySlice<SIMD4<Float>>) {
            var input = Array(polygon)
            for (axis, edge, lower) in [(1,t,true), (1,b,false), (0,l,true), (0,r,false)] {
                guard let last = input.last else { return }
                func inside(_ v: SIMD4<Float>) -> Bool { lower ? v[axis] >= edge : v[axis] < edge }
                func intersection(_ a: SIMD4<Float>, _ z: SIMD4<Float>) -> SIMD4<Float> {
                    let s = (edge - a[axis]) / (z[axis] - a[axis])
                    return a + (z - a) * s
                }
                if lines {
                    let a = input[0], b = input[1]
                    let keepA = inside(a), keepB = inside(b)
                    guard keepA || keepB else { return }
                    if keepA != keepB { input[keepA ? 1 : 0] = intersection(a, b) }
                } else {
                    var output = [SIMD4<Float>]()
                    var start = last
                    for end in input {
                        if inside(start) != inside(end) { output.append(intersection(start, end)) }
                        if inside(end) { output.append(end) }
                        start = end
                    }
                    input = output
                }
            }
            if lines { list.append(contentsOf: input) }
            else if input.count >= 3 {
                for i in 2..<input.count { list.append(contentsOf: [input[0], input[i-1], input[i]]) }
            }
        }
        #endif
        if lines {
            for i in stride(from:0,to:points.count,by:2) { emit(points[i...i+1]) }
        } else if points.count <= 64 {
            emit(points[...])
        } else {
            // Split a large convex fan without dropping the shared edge.
            for start in stride(from:1,to:points.count-1,by:62) {
                let fan = [points[0]] + points[start..<min(start+63,points.count)]
                emit(fan[...])
            }
        }
        guard let first = list.first else { return nil }
        var x0 = first.x, x1 = first.x, y0 = first.y, y1 = first.y
        for v in list {
            x0 = min(x0,v.x); x1 = max(x1,v.x)
            y0 = min(y0,v.y); y1 = max(y1,v.y)
        }
        vertices = list
        self.lines = lines
        clipped = input.contains { $0.x < l || $0.x >= r || $0.y < t || $0.y >= b }
        bounds = .init(x:Double(x0),y:Double(y0),width:Double(max(1,x1-x0)),height:Double(max(1,y1-y0)))
    }
}
