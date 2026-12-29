import Foundation
import GModLua

extension GMLuaGameplayUtilities {
    // Playgrounds' root is a virtual game directory. Never manufacture a
    // sandbox URL or pass arbitrary path arguments to host filesystem APIs.
    func menuPath(_ name: String, _ args: [LuaValue], state: LuaState) throws -> [LuaValue] {
        let raw = try Self.string(args.first, name).replacingOccurrences(of: "\\", with: "/")
        guard let files, raw.utf8.count <= 4096, !raw.utf8.contains(0) else { return [.nilValue] }
        let root = "/garrysmod/"
        let pathID = args.count > 1 && args[1].isTruthy ? try Self.string(args[1], name).uppercased() : "MOD"
        let subfolder: String
        switch pathID {
        case "MOD", "GAME": subfolder = ""
        case "LUA", "LCL", "LSV", "LMN": subfolder = "lua/"
        case "DATA": subfolder = "data/"
        default: return [.nilValue]
        }
        let prefix = root + subfolder
        let path: String
        if name == "FullPathToRelative_Menu" {
            guard raw.lowercased().hasPrefix(prefix) else { return [.nilValue] }
            path = String(raw.dropFirst(prefix.count))
        } else {
            path = raw
        }
        guard let relative = try? GMLuaMountedFileSystem.normalize(path, allowEmpty: false) else { return [.nilValue] }
        let logical = subfolder + relative
        if name == "RelativePathToGMA_Menu" {
            guard let addons = (files as? GMLuaMountedFileSystem)?.addonMounts,
                  let (archivePath, archive) = addons.files.archiveOwner(of: logical),
                  let addon = addons.addons.first(where: { $0.file == archivePath && $0.mounted }) else {
                return [.nilValue]
            }
            return [try Self.table(["ID": .string(LuaString(addon.workshopID)),
                "File": .string(LuaString(root + archivePath)), "Title": .string(LuaString(archive.title)),
                "Author": .string(LuaString(archive.author))], state)]
        }
        guard files.fileExists(at: logical) || files.directoryExists(at: logical) ||
                (files as? GMLuaMountedFileSystem)?.addonMounts?.addons.contains(where: { $0.file == logical }) == true
        else { return [.nilValue] }
        return [.string(LuaString(name == "FullPathToRelative_Menu" ? relative : prefix + relative))]
    }

    func isValidRagdoll(_ raw: String) -> Bool {
        guard let files, let path = try? GMLuaClientProps.modelPath(.string(LuaString(raw))) else { return false }
        func read(_ logical: String, _ limit: Int) throws -> Data {
            if let mounted = files as? GMLuaMountedFileSystem {
                return try mounted.readFile(at: logical, maximumBytes: limit)
            }
            return try boundedAddonRead(files, at: logical, limit: limit)
        }
        do {
            let phy = try read(String(path.dropLast(4)) + ".phy", 4_194_304)
            let model = try SourceStudioModel(data: read(path, 16_777_216))
            let envelope = try SourcePHYCollisionDecoder.decodeEnvelope(phy, expectedSourceModelChecksum: model.header.checksum,
                budget: .init(maximumFileBytes: 4_194_304, maximumSolids: 32, maximumBytesPerSolid: 2_097_152,
                              maximumTotalSolidBytes: 3_932_160, maximumKeyValuesBytes: 262_144))
            guard envelope.header.solidCount >= 2 else { return false }
            var parser = SourceKeyValuesParser(source: String(decoding: envelope.keyValues.bytes.prefix { $0 != 0 }, as: UTF8.self))
            let data = try parser.parse()
            let records = data.blocks("solid"), links = data.blocks("ragdollconstraint")
            guard records.count == envelope.header.solidCount, links.count == records.count - 1 else { return false }
            let bones = Set(model.bones.map { $0.name.lowercased() })
            var used = Set<String>(), children = Set<Int>()
            for (i, record) in records.enumerated() {
                guard try record.integer("index") == i, let bone = record.strings("name").first?.lowercased(),
                      bones.contains(bone), used.insert(bone).inserted else { return false }
                _ = try SourceStudioSolid(serialized: envelope.serializedSolids[i].serializedPayload)
            }
            for link in links {
                let p = try link.integer("parent"), c = try link.integer("child")
                guard records.indices.contains(p), records.indices.contains(c), p < c,
                      children.insert(c).inserted else { return false }
            }
            return true
        } catch { return false }
    }

    func surfaceData(_ args: [LuaValue], state: LuaState) throws -> [LuaValue] {
        guard case let .number(raw)? = args.first, let id = Int(exactly: raw) else {
            throw LuaError.runtime("GetSurfaceData expects an integer material ID")
        }
        guard let surfaces, let name = materials?.name(for: id), let surface = surfaces.material(named: name) else {
            return []
        }
        var values = [String:String]()
        var parent: String? = name
        var visited = Set<String>()
        while let key = parent?.lowercased(), visited.insert(key).inserted, let record = surfaces.material(named: key) {
            for pair in record.explicitProperties.reversed() where values[pair.key.lowercased()] == nil {
                values[pair.key.lowercased()] = pair.value
            }
            parent = record.baseName ?? (key == "default" ? nil : "default")
        }
        let p = surface.resolvedPhysics
        var fields: [String: LuaValue] = [
            "name": .string(LuaString(surface.name)), "friction": .number(Double(p.friction)),
            "dampening": .number(Double(p.dampening)), "density": .number(Double(p.density)),
            "elasticity": .number(Double(p.elasticity)), "thickness": .number(Double(p.thickness ?? 0))
        ]
        let material = values["gamematerial"] ?? "C"
        fields["material"] = .number(Double(Int(material) ?? Int(material.uppercased().utf8.first ?? 0)))
        for (field, property) in ["hardnessFactor":"audiohardnessfactor", "hardThreshold":"audiohardmin",
            "hardVelocityThreshold":"hardvelocitythreshold", "reflectivity":"audioreflectivity",
            "roughnessFactor":"audioroughnessfactor", "roughThreshold":"audioroughthreshold",
            "climbable":"climbable", "jumpFactor":"jumpfactor", "maxSpeedFactor":"maxspeedfactor"] {
            let fallback = field == "jumpFactor" || field == "maxSpeedFactor" ? 1.0 : 0.0
            let value = values[property].flatMap(Double.init) ?? fallback
            fields[field] = .number(value.isFinite ? value : fallback)
        }
        for (field, property) in ["breakSound":"break", "bulletImpactSound":"bulletimpact", "impactHardSound":"impacthard",
            "impactSoftSound":"impactsoft", "rollingSound":"rolling", "scrapeRoughSound":"scraperough", "scrapeSmoothSound":"scrapesmooth",
            "stepLeftSound":"stepleft", "stepRightSound":"stepright", "strainSound":"strain"] {
            fields[field] = .string(LuaString(values[property] ?? ""))
        }
        return [try Self.table(fields, state)]
    }

    /// CGameRules::RadiusDamage with the existing canonical Entity damage
    /// entrypoint, including TakeDamageInfo's health and impulse projection.
    func blastDamage(
        _ args: [LuaValue], runtime: GMLuaRuntime,
        physicsHost: (any SourceCanonicalPhysicsObjectLuaHost)? = nil
    ) throws {
        guard args.count >= 5, let registry = runtime.entityRegistry,
              let inflictor = registry.canonicalIdentity(for: args[0]),
              let attacker = registry.canonicalIdentity(for: args[1]),
              let world = registry.canonicalIdentity(at: 0), let types = runtime.typeSystem,
              let meta = types.metatable(named: "Entity"), let bridge = runtime.traceBridge, bridge.hasProvider else {
            throw LuaError.runtime("util.BlastDamage needs live inflictor and attacker entities and a trace provider")
        }
        let origin = try Self.vector(args[2], "BlastDamage") + SourceVector3(0, 0, 1)
        let radius = try Self.number(args[3], "BlastDamage"), damage = try Self.number(args[4], "BlastDamage")
        guard radius > 0, damage > 0 else { return }
        let take = try runtime.state.rawTableValue(for: .string("TakeDamageInfo"), in: meta)
        guard take.isTruthy else { throw LuaError.runtime("util.BlastDamage needs Entity:TakeDamageInfo") }
        var scale: Float = 1
        let getter = runtime.state.getGlobal("GetConVarNumber")
        if getter.isTruthy, case let .number(push)? = try runtime.state.call(getter, arguments: [.string("phys_pushscale")]).first,
           Float(push).isFinite { scale = Float(push) }
        for entity in registry.canonicalEntitySnapshots {
            guard entity.kind != .world,
                  entity.combat.takeDamageMode != 0 || (physicsHost != nil && entity.kind == .propPhysics),
                  entity.lifecycle == .spawned || entity.lifecycle == .active else { continue }
            var center = entity.transform.origin
            if let bounds = entity.collisionProperty {
                center = entity.transform.transformPointFromLocal((bounds.mins + bounds.maxs) * 0.5)
            } else if entity.kind == .player {
                center.z += (entity.motion.isDucked ? SourceWorldWalkSolver.duckHullMaxs.z : SourceWorldWalkSolver.standingHullMaxs.z) * 0.5
            }
            let offset = center - origin
            let distance = offset.length
            guard distance.isFinite else { continue }
            let closest = try entity.collisionProperty?.nearestPoint(to: origin, transform: entity.transform) ?? center
            guard (closest - origin).length < radius else { continue }
            var travel = distance
            if distance > 0 {
                let hit = try bridge.trace(.init(kind: .line, ray: .init(start: origin, end: center),
                    mask: SourceMasks.shot, worldIdentity: world, excludedEntityHandles: [inflictor.handle])) {
                    $0.identity != inflictor
                }
                guard !hit.didHit || hit.entityHandle == entity.identity.handle else { continue }
                if hit.didHit { travel = (hit.endPosition - origin).length }
            }
            guard travel < radius else { continue }
            let target = registry.entity(at: entity.identity.entryIndex)
            guard registry.canonicalIdentity(for: target) == entity.identity else { continue }
            let info = SourceCanonicalDamageInfoValue()
            info.attacker = attacker
            info.inflictor = inflictor
            info.position = origin
            info.damage = damage * (1 - travel / radius)
            info.damageType = 64 // DMG_BLAST
            if distance > 0 {
                let randomScale = damageRandom.randomFloat(minimum: 0.85, maximum: 1.15)
                let impulse = min(30_000, info.damage * 300) * randomScale * scale
                info.force = (offset * (1 / distance)) * impulse
            }
            if entity.combat.takeDamageMode == 0, let physicsHost {
                _ = try SourceCanonicalDamagePhysicsImpulse.enqueue(
                    target: entity, impulse: info.force, worldPosition: center, physicsHost: physicsHost
                )
                continue
            }
            let payload = try types.makeObject(metaName: "CTakeDamageInfo", payload: info)
            _ = try runtime.state.call(take, arguments: [target, payload])
        }
    }
}
