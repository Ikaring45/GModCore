import Foundation

/// VTF and Metal use +X,-X,+Y,-Y,+Z,-Z. Older Source VTFs also have
/// a legacy spheremap after those six faces in *each* mip. subresource()
/// handles that stride and the file's smallest-to-largest mip order.
public final class SourceStudioCube: Equatable, Sendable {
    public struct Face: Sendable {
        public let width, height: Int
        public let rgbaBytes: Data
    }
    public static func == (lhs: SourceStudioCube, rhs: SourceStudioCube) -> Bool { lhs === rhs }
    public let origin: SourceVector3
    public let isHDR: Bool
    public let mipFaces: [[Face]]
    public var faces: [Face] { mipFaces[0] }
    public var bytesPerPixel: Int { isHDR ? 8 : 4 }
    public let byteCount: Int

    static func load(origin: SourceVector3, path: String, frame: Int = 0,
                     read: (String) throws -> Data?) throws -> SourceStudioCube? {
        guard path.hasSuffix(".vtf") else { return nil }
        let stem = path.hasSuffix(".hdr.vtf") ? path.dropLast(8) : path.dropLast(4)
        if let data = try? read(stem + ".hdr.vtf"), data.count <= 8_388_608,
           let cube = try? SourceStudioCube(origin:origin,data:data,frame:frame), cube.isHDR { return cube }
        guard let bytes = try read(stem + ".vtf"), bytes.count <= 8_388_608 else { return nil }
        return try SourceStudioCube(origin:origin,data:bytes,frame:frame)
    }

    init(origin: SourceVector3, data: Data, frame requestedFrame: Int = 0) throws {
        let vtf = try SourceVTFFile(data:data)
        guard vtf.faceCount >= 6, vtf.width == vtf.height, (1...512).contains(vtf.width),
              vtf.depth == 1, vtf.mipCount > 0 else { throw SourceStudioRig.Failure.malformed("env_cubemap") }
        let frame = vtf.bindingFrame(requestedFrame)
        let hdr = vtf.imageFormat == .rgba16161616F
        var total = 0
        var levels: [[Face]] = []
        for level in 0..<vtf.mipCount {
            let n = max(1,vtf.width >> level)
            var images: [Face] = []
            for face in 0..<6 {
                var raw: Data
                if hdr {
                    raw = try vtf.subresource(mipLevel:level,frame:frame,face:face).data
                    // Preserve linear half floats, including highlights > 1.
                    // Some VBSPs left NaNs in the unused alpha channel.
                    // The shaders sample RGB. Preserve every RGB bit and
                    // repair only non-finite alpha (little-endian half).
                    let valid = raw.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) -> Bool in
                        guard bytes.count == n*n*8 else { return false }
                        var i = 0
                        while i < bytes.count {
                            if bytes[i+1] & 0x7c == 0x7c || bytes[i+3] & 0x7c == 0x7c || bytes[i+5] & 0x7c == 0x7c { return false }
                            if bytes[i+7] & 0x7c == 0x7c { bytes[i+6] = 0; bytes[i+7] = 0x3c }
                            i += 8
                        }
                        return true
                    }
                    guard valid else { throw SourceStudioRig.Failure.malformed("HDR cubemap sample") }
                } else {
                    raw = try vtf.decodeRGBA8(mipLevel:level,frame:frame,face:face).rgbaBytes
                }
                images.append(.init(width:n,height:n,rgbaBytes:raw))
                total += raw.count
            }
            levels.append(images)
        }
        self.origin = origin
        isHDR = hdr
        mipFaces = levels
        byteCount = total
    }
}

/// Session-lane cache. Resolve BSP LUMP_CUBEMAPS against the map's own
/// pakfile, without trying a filesystem path from the map or a loose VMT.
public final class SourceStudioReflectionLibrary {
    struct Sample {
        let point: SourceVector3
        let path: String
    }
    public let shadows: SourceShadowControl
    private let pak: SourceBSPPakFileSystem
    private let samples: [Sample]
    private var cache: [String:SourceStudioCube] = [:]
    private var unavailable = Set<String>()
    private var recency: [String] = []
    public var count: Int { samples.count }

    public init(map: SourceBSP, pak: SourceBSPPakFileSystem) {
        self.shadows = .init(map: map)
        self.pak = pak
        guard let lump = try? map.auxiliaryLump(at: 42), !lump.descriptor.isCompressed,
              lump.data.count <= 16*4096, lump.data.count % 16 == 0 else {
            samples = []
            return
        }
        var paths: [String:String] = [:]
        for entry in pak.entries where entry.path.hasPrefix("materials/maps/") && entry.path.hasSuffix(".vtf") {
            if let name = entry.path.split(separator:"/").last { paths[String(name)] = entry.path }
        }
        samples = lump.data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            func int(_ i: Int) -> Int32 { Int32(littleEndian:bytes.loadUnaligned(fromByteOffset:i,as:Int32.self)) }
            var found: [Sample] = []
            for i in stride(from:0,to:bytes.count,by:16) {
                let x=int(i), y=int(i+4), z=int(i+8)
                let stem = "c\(x)_\(y)_\(z)"
                guard let path = paths[stem+".vtf"] ?? paths[stem+".hdr.vtf"] else { continue }
                found.append(.init(point:.init(Float(x),Float(y),Float(z)),path:path))
            }
            return found
        }
    }

    private func closest(_ p: SourceVector3) -> Sample? {
        samples.min(by: { ($0.point-p).lengthSquared < ($1.point-p).lengthSquared })
    }

    /// Resolve placement in original BSP space before scaling the miniature sky.
    /// Keep the actual texture decode in the renderer's bounded map cache.
    public func nearestPath(to p: SourceVector3) -> String? { closest(p)?.path }

    /// VBSP Cubemap_FindClosestCubemap. Keep lump order on ties. The
    /// normalized direction has the same sign as the unscaled dot product.
    static func faceProbe(_ samples: [Sample], center: SourceVector3, normal: SourceVector3) -> String? {
        var front: Sample?, nearest: Sample?
        var frontDistance = Float.infinity, distance = Float.infinity
        for sample in samples {
            let delta = sample.point - center
            let d = delta.lengthSquared
            if d < distance { nearest = sample; distance = d }
            if d < frontDistance && delta.dot(normal) >= 0 {
                front = sample
                frontDistance = d
            }
        }
        return (front ?? nearest)?.path
    }

    public func nearestPath(to center: SourceVector3, facing normal: SourceVector3) -> String? {
        Self.faceProbe(samples,center:center,normal:normal)
    }

    public func nearest(to p: SourceVector3) -> SourceStudioCube? {
        guard let s = closest(p), !unavailable.contains(s.path) else { return nil }
        if let existing = cache[s.path] {
            if recency.last != s.path { recency.removeAll { $0 == s.path }; recency.append(s.path) }
            return existing
        }
        do {
            guard let cube = try SourceStudioCube.load(origin:s.point,path:s.path,read:{
                try pak.data(for:$0,maximumByteCount:8_388_608)
            }) else {
                unavailable.insert(s.path)
                return nil
            }
            if recency.count >= 3 { cache[recency.removeFirst()] = nil }
            cache[s.path] = cube
            recency.append(s.path)
            return cube
        } catch {
            unavailable.insert(s.path)
            return nil
        }
    }
}
