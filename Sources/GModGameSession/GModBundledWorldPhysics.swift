import GModEngine

extension SourceDeterministicPhysicsEnvironment {
    /// Native compact surfaces contain relative memory offsets. Only use
    /// them for the exact two shipped files. Changed maps take the checked
    /// brush / displacement geometry path. Both use the same IVP solver.
    func loadBundledPhysics(
        from bsp: SourceBSP, actualBSPHash: String,
        properties: SourceSurfacePropertiesAttestation? = nil,
        catalog: SourcePhysicsRuntimeMaterialCatalog? = nil,
        installed: [String:SourceSurfacePhysicsProperties] = [:],
        propMaterials: SourcePhysicsMaterialNameTable? = nil
    ) throws -> Int {
        guard supportsStudioPhysics else { return 0 }
        guard let (names, counts) = Self.bundledPhysicsInfo(actualBSPHash) else {
            try buildInlineBrushGeometry(bsp)
            return 0
        }
        let physics = try bsp.lump(at: 29) // LUMP_PHYSCOLLIDE
        var named = installed
        if let properties {
            named = Dictionary(uniqueKeysWithValues: properties.materials.map { ($0.name.lowercased(), $0.resolvedPhysics) })
        }
        var materials: [Int: SourceSurfacePhysicsProperties] = [:]
        for (index, name) in names.enumerated() {
            materials[index] = named[name]
        }
        var runtime: [Int: SourceSurfacePhysicsProperties] = [:]
        for entry in catalog?.entries ?? [] { runtime[entry.runtimeMaterialIndex] = entry.surfacePhysics }
        if catalog == nil, let propMaterials {
            // These indices are session-local. The BSP keeps its own table.
            for (name, value) in named {
                if let index = propMaterials.materialIndex(named: name) { runtime[index] = value }
            }
        }
        try importVerifiedWorld(
            physics, solidCount: counts.statics, totalCount: counts.total,
            worldMaterials: materials, runtimeMaterials: runtime,
            waterDensity: named["water"]?.density, studioMaterials:named,
            inlineBrushes: SourceInlineBrush.read(bsp)
        )
        return counts.statics
    }

    /// Contact audio and physics must agree on the world material table.
    static func bundledPhysicsInfo(_ actualBSPHash: String)
        -> (names: [String], counts: (statics: Int, total: Int))? {
        let counts: (statics: Int, total: Int)
        // Exact model-zero materialtable order for the two authenticated
        // lumps. Index zero selects the default surface on the solid.
        let names: [String]
        switch actualBSPHash {
        case "4d1c027f2b93fa9100bcc4cb08b1dfdda437cadf4cf7d01d4b515dc2caa5a6a2":
            names = ["default", "default_silent", "metal", "default", "concrete",
                     "grass", "plaster", "metalvent", "brick", "plastic", "sand"]
            counts = (24, 25) // index 24 is the fluid volume
        case "4dfd95ecb8f77a093e3079697b04c5be5675e8595c05639aaf57ad1541024d76":
            names = ["default", "default_silent", "default", "brick", "concrete", "grass"]
            counts = (17, 17)
        default:
            return nil
        }
        return (names, counts)
    }
}
