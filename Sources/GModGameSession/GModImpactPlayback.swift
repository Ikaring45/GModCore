import GModEngine
import GModLua

/// The physics step may publish a manifold, multiple solids of a single
/// entity or several substeps. Emit one spatial sound per entity pair.
struct GModImpactPlayback {
    private struct Pair: Hashable {
        let lower: UInt64
        let upper: UInt64
        init(_ impact: SourcePhysicsImpact) {
            let a = impact.contact.firstBodyID.entityIdentity.generation
            let b = impact.contact.secondBodyID.entityIdentity.generation
            lower = min(a, b)
            upper = max(a, b)
        }
    }

    let materials: SourcePhysicsMaterialNameTable?
    let world: SourcePhysicsBodyID?
    let worldSurfaces: [String]
    private var recent: [Pair: UInt64] = [:]

    init(materials: SourcePhysicsMaterialNameTable?, world: SourcePhysicsBodyID?, worldSurfaces: [String]) {
        self.materials = materials
        self.world = world
        self.worldSurfaces = worldSurfaces
    }

    mutating func select(_ impacts: [SourcePhysicsImpact], tick: UInt64) -> [SourcePhysicsImpact] {
        // About 100 ms at 15 ms per tick. Bound both the voice count and
        // retained state, including after a reset of the simulation clock.
        recent = recent.filter { tick >= $0.value && tick - $0.value < 7 }
        var strongest: [SourcePhysicsImpact] = []
        for impact in impacts where impact.contact.simulationTick == tick {
            let pair = Pair(impact)
            guard pair.lower != pair.upper, recent[pair] == nil else { continue }
            if let index = strongest.firstIndex(where: { Pair($0) == pair }) {
                guard impact.speed > strongest[index].speed else { continue }
                strongest.remove(at: index)
            }
            let index = strongest.firstIndex { $0.speed < impact.speed } ?? strongest.count
            if index < 8 {
                strongest.insert(impact, at: index)
                if strongest.count > 8 { strongest.removeLast() }
            }
        }
        for impact in strongest { recent[Pair(impact)] = tick }
        return strongest
    }

    mutating func play(_ impacts: [SourcePhysicsImpact], tick: UInt64,
                       catalog: GModPlayerSurfaceCatalog, client: GMLuaSound?, server: GMLuaSound?) {
        guard let client else { return }
        func name(_ body: SourcePhysicsBodyID, _ index: Int?) -> String {
            guard let index else { return "default" }
            if body == world { return worldSurfaces.indices.contains(index) ? worldSurfaces[index] : "default" }
            return materials?.name(for: index) ?? "default"
        }
        for impact in select(impacts, tick: tick) {
            let contact = impact.contact
            let first = name(contact.firstBodyID, contact.firstMaterialIndex)
            let second = name(contact.secondBodyID, contact.secondMaterialIndex)
            guard let script = catalog.impactScript(
                source: impact.sourceIsFirst ? first : second, target: impact.sourceIsFirst ? second : first,
                speed: impact.speed),
                let wave = catalog.playback(LuaString(script), client: client, server: server) else { continue }
            let p = contact.position
            let strength = min(1, Double(impact.speed) / 320)
            try? client.receiveEnginePlayEvent(.init(realm: .client, sound: wave.path,
                x: Double(p.x), y: Double(p.y), z: Double(p.z), level: wave.level, pitch: wave.pitch,
                volume: wave.volume * strength * strength, dsp: 0))
        }
    }
}
