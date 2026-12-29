import GModEngine

/// Pass immutable bind-pose data across the CLIENT drawing boundary. No entity
/// creation, physics companion, or separate Studio parser is required.
public enum GModLuaRenderModel {
    public static func compile(asset: SourceStudioModelAsset, skin: Int) throws -> GMLuaRenderModel {
        let mesh = try GModStudioRenderableModelCompiler.compile(
            asset: asset, bodyValue: 0, skinFamilyIndex: skin, policy: .initialIpadProp)
        return GMLuaRenderModel(
            vertices: mesh.vertices.map {
                .init($0.position, $0.normal, SIMD2($0.textureCoordinate.u, $0.textureCoordinate.v))
            }, indices: mesh.indices,
            parts: mesh.drawRanges.map {
                .init($0.firstIndex, $0.indexCount, $0.material.vmtCandidates)
            })
    }
}
