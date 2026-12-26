import Foundation

/// One map-local LDR reflection probe. Identity is stable while its six faces
/// are in use. VTF face order is +X,-X,+Y,-Y,+Z,-Z (the same as Metal).
public final class SourceStudioCube: Equatable, Sendable {
    public static func == (lhs: SourceStudioCube, rhs: SourceStudioCube) -> Bool { lhs === rhs }
    public let origin: SourceVector3
    public let faces: [SourceVTFDecodedImage]

    fileprivate init(origin: SourceVector3, data: Data) throws {
        let vtf = try SourceVTFFile(data: data)
        guard vtf.faceCount >= 6, vtf.width == vtf.height, vtf.width > 0, vtf.width <= 512 else {
            throw SourceStudioRig.Failure.malformed("env_cubemap")
        }
        self.origin = origin
        faces = try (0..<6).map { try vtf.decodeRGBA8(face:$0) }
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
        guard let data = try? map.lump(at:42).data, data.count <= 16*4096, data.count % 16 == 0 else {
            samples = []
            return
        }
        var paths: [String:String] = [:]
        for entry in pak.entries where entry.path.hasPrefix("materials/maps/") && entry.path.hasSuffix(".vtf") {
            if let name = entry.path.split(separator:"/").last { paths[String(name)] = entry.path }
        }
        samples = data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            func int(_ i: Int) -> Int32 { Int32(littleEndian:bytes.loadUnaligned(fromByteOffset:i,as:Int32.self)) }
            var found: [Sample] = []
            for i in stride(from:0,to:bytes.count,by:16) {
                let x=int(i), y=int(i+4), z=int(i+8)
                guard let path = paths["c\(x)_\(y)_\(z).vtf"] else { continue }
                found.append(.init(point:.init(Float(x),Float(y),Float(z)),path:path))
            }
            return found
        }
    }

    public func nearest(to p: SourceVector3) -> SourceStudioCube? {
        guard let s = samples.min(by: { ($0.point-p).lengthSquared < ($1.point-p).lengthSquared }),
              !unavailable.contains(s.path) else { return nil }
        if let existing = cache[s.path] {
            if recency.last != s.path { recency.removeAll { $0 == s.path }; recency.append(s.path) }
            return existing
        }
        do {
            guard let data = try pak.data(for:s.path,maximumByteCount:8_388_608) else {
                unavailable.insert(s.path)
                return nil
            }
            let cube = try SourceStudioCube(origin:s.point,data:data)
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
