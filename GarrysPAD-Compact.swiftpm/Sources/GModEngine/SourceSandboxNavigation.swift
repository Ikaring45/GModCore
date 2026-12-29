import Foundation

/// The ground-area subset of CNavMesh v16. Keep directed connections:
/// a ledge that can be dropped from is not necessarily climbable.
struct SourceSandboxNavigation {
    typealias V = SourceVector3
    struct Area {
        let id: Int
        let flags: Int
        let nw, se: V
        let neZ, swZ: Float
        let exits: [Int]

        var center: V { project((nw + se) * 0.5) }

        func project(_ p: V) -> V {
            let x = min(se.x, max(nw.x,p.x)), y = min(se.y, max(nw.y,p.y))
            let u = (x-nw.x) / max(0.001,se.x-nw.x)
            let v = (y-nw.y) / max(0.001,se.y-nw.y)
            let z = (nw.z + (neZ-nw.z)*u)*(1-v) + (swZ + (se.z-swZ)*u)*v
            return V(x,y,z)
        }

        // Enter at the shared edge, not at the center of a possibly very
        // large area. Move a little beyond it so the next hull clears it.
        func portal(to next: Area) -> V {
            let first = project(next.center)
            let edge = next.project(first)
            let delta = next.center-edge
            return next.project(edge + delta * min(1,20/max(delta.length,1)))
        }
    }

    private enum Invalid: Error { case nav }
    private struct Reader {
        let bytes: UnsafeRawBufferPointer
        var cursor = 0
        mutating func take(_ n: Int) throws -> Int {
            guard n >= 0, n <= bytes.count-cursor else { throw Invalid.nav }
            defer { cursor += n }
            return cursor
        }
        mutating func u8() throws -> Int {
            let p = try take(1)
            return Int(bytes[p])
        }
        mutating func u16() throws -> Int {
            let p = try take(2)
            return Int(UInt16(littleEndian:bytes.loadUnaligned(fromByteOffset:p,as:UInt16.self)))
        }
        mutating func u32() throws -> Int {
            let p = try take(4)
            return Int(UInt32(littleEndian:bytes.loadUnaligned(fromByteOffset:p,as:UInt32.self)))
        }
        mutating func coordinate() throws -> Float {
            let x = Float(bitPattern:UInt32(try u32()))
            guard abs(x) <= 1_048_576 else { throw Invalid.nav }
            return x
        }
        mutating func vector() throws -> V {
            try V(coordinate(),coordinate(),coordinate())
        }

        mutating func read(_ expectedBSPBytes: Int?) throws -> [Int:Area] {
            guard try u32() == 0xfeedface, try u32() == 16, try u32() == 0 else { throw Invalid.nav }
            let bspSize = try u32()
            guard expectedBSPBytes == nil || expectedBSPBytes == bspSize else { throw Invalid.nav }
            _ = try u8()
            for _ in 0..<(try u16()) {
                let n = try u16()
                _ = try take(n)
            }
            _ = try u8()
            let count = try u32()
            guard (1...32768).contains(count) else { throw Invalid.nav }
            var areas = [Int:Area]()
            for _ in 0..<count {
                let id = try u32(), flags = try u32()
                let nw = try vector(), se = try vector()
                let ne = try coordinate(), sw = try coordinate()
                guard id > 0, areas[id] == nil, nw.x < se.x, nw.y < se.y else { throw Invalid.nav }
                var exits = [Int]()
                for _ in 0..<4 {
                    let links = try u32()
                    guard links <= min(count,4096) else { throw Invalid.nav }
                    for _ in 0..<links { exits.append(try u32()) }
                }
                let hiding = try u8()
                _ = try take(hiding * 17)
                let encounters = try u32()
                guard encounters <= 65536 else { throw Invalid.nav }
                for _ in 0..<encounters {
                    _ = try take(10)
                    let spots = try u8()
                    _ = try take(5 * spots)
                }
                _ = try u16() // place
                for _ in 0..<2 {
                    let ladders = try u32()
                    _ = try take(4*ladders)
                }
                _ = try take(24) // two team arrival times, four light samples
                let visible = try u32()
                _ = try take(5 * visible + 4)
                areas[id] = Area(id:id,flags:flags,nw:nw,se:se,neZ:ne,swZ:sw,exits:exits)
            }
            return areas
        }
    }

    let areas: [Int:Area]

    init?(_ data: Data, matchingBSPBytes: Int? = nil) {
        guard data.count <= 32*1024*1024, let areas = try? data.withUnsafeBytes({ bytes in
            var reader = Reader(bytes:bytes)
            return try reader.read(matchingBSPBytes)
        }) else { return nil }
        self.areas = areas
    }

    func nearest(_ p: V, distance: Float = 160) -> Area? {
        var best = distance*distance
        var result: Area?
        for a in areas.values where a.flags & 0x80000000 == 0 {
            // Reject distant areas without evaluating the bilinear floor.
            let dx = max(0,a.nw.x-p.x,p.x-a.se.x)
            let dy = max(0,a.nw.y-p.y,p.y-a.se.y)
            if dx*dx + dy*dy > best { continue }
            let d = (a.project(p)-p).lengthSquared
            if d < best || (d == best && a.id < (result?.id ?? Int.max)) {
                best = d
                result = a
            }
        }
        return result
    }

    private struct Frontier {
        struct Entry {
            let id: Int
            let travelled, estimate: Float
            func precedes(_ other: Entry) -> Bool {
                estimate == other.estimate ? id < other.id : estimate < other.estimate
            }
        }
        private var queue: [Entry] = []

        mutating func push(_ node: Entry) {
            var i = queue.count
            queue.append(node)
            while i > 0 {
                let parent = (i-1)/2
                if !node.precedes(queue[parent]) { break }
                queue[i] = queue[parent]
                i = parent
            }
            queue[i] = node
        }

        mutating func pop() -> Entry? {
            guard let first = queue.first else { return nil }
            let tail = queue.removeLast()
            if queue.isEmpty { return first }
            var i = 0
            while i*2+1 < queue.count {
                var child = i*2+1
                if child+1 < queue.count && queue[child+1].precedes(queue[child]) { child += 1 }
                if !queue[child].precedes(tail) { break }
                queue[i] = queue[child]
                i = child
            }
            queue[i] = tail
            return first
        }
    }

    func route(from p: V, to goal: V) -> [V]? {
        guard let start = nearest(p), let finish = nearest(goal) else { return nil }
        if start.id == finish.id { return [goal] }
        let end = finish.center
        var cost = [start.id:Float.zero], parent = [Int:Int]()
        var open = Frontier()
        open.push(.init(id:start.id,travelled:0,estimate:0))
        var expansions = 0
        while expansions < 1024, let first = open.pop() {
            // A cheaper path to an open area supersedes its older entry.
            guard let here = areas[first.id], let travelled = cost[first.id],
                  travelled == first.travelled else { continue }
            expansions += 1
            if here.id == finish.id {
                var path = [goal], current = here
                while let id = parent[current.id], let prev = areas[id] {
                    path.append(prev.portal(to:current))
                    current = prev
                }
                return path.reversed()
            }
            let origin = here.center
            for id in here.exits {
                // No ladder, crouch or jumping controller on the walking hull.
                guard let next = areas[id], next.flags & 0x80000003 == 0 else { continue }
                let point = next.project(here.project(next.center))
                let rise = point.z-here.project(point).z
                guard rise <= 18.1, rise >= -96 else { continue }
                let step = (origin-next.center).length * (next.flags & 128 == 0 ? 1 : 5)
                let candidate = travelled + max(step,1)
                if candidate >= (cost[id] ?? .infinity) { continue }
                cost[id] = candidate
                parent[id] = here.id
                open.push(.init(id:id,travelled:candidate,estimate:candidate + (end-next.center).length))
            }
        }
        return nil
    }
}
