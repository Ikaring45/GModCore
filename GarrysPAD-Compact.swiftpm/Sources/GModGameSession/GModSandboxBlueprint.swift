import Foundation
import GModEngine

/// A build recipe. No runtime handles, script strings, controllers, meshes,
/// velocities or mounted content cross the save boundary.
struct GModSandboxBlueprint: Codable {
    private let version: Int
    private let map: String
    let parts: [Part]
    let links: [Link]

    struct Coordinates: Codable {
        let x, y, z: Float
        init(_ point: SourceVector3) { x = point.x; y = point.y; z = point.z }
        var vector: SourceVector3 { .init(x,y,z) }
        func within(_ n: Float) -> Bool { abs(x) <= n && abs(y) <= n && abs(z) <= n }
    }
    struct Part: Codable {
        let kind: SourceSandboxKind
        let origin, rotation: Coordinates
        let frozen: Bool
        init(_ kind: SourceSandboxKind, _ body: SourceCanonicalPhysicsObjectSnapshot) {
            self.kind = kind
            origin = Coordinates(body.transform.origin)
            let a = body.transform.angles
            rotation = Coordinates(.init(a.pitch,a.yaw,a.roll))
            frozen = !body.isMotionEnabled
        }
        var transform: SourceEntityTransform {
            .init(origin:origin.vector,angles:.init(pitch:rotation.x,yaw:rotation.y,roll:rotation.z))
        }
    }
    struct Link: Codable {
        let tool: SourceSandboxTool
        let a, b: Int
        let from, to: Coordinates
    }

    init(map: String, parts: [Part], links: [Link]) {
        version = 1
        self.map = map
        self.parts = parts
        self.links = links
    }

    func valid(for name: String) -> Bool {
        guard version == 1, map == name, !parts.isEmpty, parts.count <= SourceSandboxFrame().limit,
              links.count <= 64, parts.allSatisfy({ $0.origin.within(32768) && $0.rotation.within(36000) })
        else { return false }
        for link in links {
            guard parts.indices.contains(link.a), parts.indices.contains(link.b), link.a != link.b,
                  link.tool != .grab, link.tool != .remove, link.from.within(128), link.to.within(128)
            else { return false }
            let a = parts[link.a].transform.transformPointFromLocal(link.from.vector)
            let b = parts[link.b].transform.transformPointFromLocal(link.to.vector)
            guard (a-b).length < 2048 else { return false }
        }
        return true
    }

    static func read(_ file: URL, map: String) -> Self? {
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size <= 128 * 1024, let data = try? Data(contentsOf:file),
              let slot = try? JSONDecoder().decode(Self.self,from:data),
              slot.valid(for:map) else { return nil }
        return slot
    }

    func write(_ file: URL) throws {
        try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),
                                                withIntermediateDirectories:true)
        try JSONEncoder().encode(self).write(to:file,options:.atomic)
    }
}
