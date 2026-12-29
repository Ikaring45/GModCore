import GModEngine
import Foundation

/// Desktop block layout from clientshadowmgr.cpp, CTextureAllocator.
/// The Metal depth page is cleared every frame. The original's retained
/// color fragments and cross-frame LRU are not needed for a fresh page.
struct GModMetalShadowAtlas {
    static let width = 1024
    static let limit = 32
    private static let blocks = [0..<1,1..<2,2..<4,4..<10,10..<16]

    struct Tile: Equatable {
        let x, y, size: Int
        var uv: SIMD4<Float> {
            let span = Float(size-1)
            return SIMD4<Float>(Float(x)+0.5,Float(y)+0.5,span,span) / Float(width)
        }
    }

    struct View {
        typealias V = SIMD3<Float>
        let eye, forward, up: V
        let height: Float
        let halfX, halfY: Float
        init(eye: V, forward: V, up: V, pixels: SIMD2<Int>, verticalFOV: Float) {
            self.eye = eye
            self.forward = forward
            self.up = up
            height = Float(max(1,pixels.y))
            halfY = tan(verticalFOV/2)
            halfX = halfY * Float(max(1,pixels.x))/height
        }

        /// Project the two screen-up extremes of the Source bounding sphere.
        /// Cull against the whole projected volume so offscreen casters count.
        func area(_ p: SourceShadowProjection) -> Float {
            func dot(_ a: V, _ b: V) -> Float { (a*b).sum() }
            func metal(_ a: SourceVector3) -> V { .init(-a.y,a.z,-a.x) }
            let right = V(forward.y*up.z-forward.z*up.y,forward.z*up.x-forward.x*up.z,forward.x*up.y-forward.y*up.x)
            let center = metal(p.origin+p.direction*(p.reach*0.5))-eye
            let x = metal(p.horizontal)*(p.width*0.5)
            let y = metal(p.vertical)*(p.height*0.5)
            let z = metal(p.direction)*(p.reach*0.5)
            func outside(_ n: V) -> Bool {
                dot(center,n) + abs(dot(x,n)) + abs(dot(y,n)) + abs(dot(z,n)) < 0
            }
            if outside(forward) || outside(forward*halfX+right) || outside(forward*halfX-right) ||
                outside(forward*halfY+up) || outside(forward*halfY-up) { return 0 }
            let depth = max(0.001,dot(metal(p.casterCenter)-eye,forward))
            let diameter = height*p.casterRadius/(halfY*depth)
            return diameter*diameter
        }
    }

    private var used = [Int](repeating:0,count:5)
    mutating func allocate(area: Float, maximum: Int) -> Tile? {
        guard area > 0, maximum >= 16 else { return nil }
        var power = 0
        while power < 4, (16 << power) < maximum, Float(256 << (2*power)) < area { power += 1 }
        for level in stride(from:power,through:0,by:-1) {
            let range = Self.blocks[level]
            let size = 16 << level, side = 256 / size
            let index = used[level], cells = side * side
            guard index < range.count*cells else { continue }
            used[level] += 1
            let block = range.lowerBound + index / cells
            let local = index % cells
            return Tile(x:(block%4)*256+(local%side)*size, y:(block/4)*256+(local/side)*size, size:size)
        }
        return nil
    }

    static func layout(_ projections: [SourceShadowProjection], views: [View]) -> [(index: Int, tile: Tile)] {
        var allocator = Self()
        var ranked: [(index:Int,area:Float)] = []
        for (index,p) in projections.enumerated() {
            let area = views.reduce(Float.zero) { max($0,$1.area(p)) }
            if area > 0 { ranked.append((index,area)) }
        }
        ranked.sort { $0.area == $1.area ? $0.index < $1.index : $0.area > $1.area }
        return ranked.prefix(limit).compactMap { item in
            guard let tile = allocator.allocate(area:item.area,maximum:projections[item.index].resolution)
                else { return nil }
            return (item.index,tile)
        }
    }
}
