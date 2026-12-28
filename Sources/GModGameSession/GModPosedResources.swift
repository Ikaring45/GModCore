import GModEngine

/// Per-pose geometry for non-rigged instances. Multiple entities may share a
/// bind asset but a changed skeleton must receive its own Metal buffer.
final class GModPosedResources {
    private var cache = [SourceCanonicalEntityIdentity:GModStudioRenderableModelResource]()

    func apply(_ frame: GModDynamicEntityRenderSceneSnapshot, poser: GMLuaStudioPoser,
               repository: GModStudioModelRepository?) -> GModDynamicEntityRenderSceneSnapshot {
        guard poser.revision != 0, let repository else { return frame }
        var resources = Dictionary(uniqueKeysWithValues:frame.resources.map { ($0.id,$0) })
        var live = [SourceCanonicalEntityIdentity:GModStudioRenderableModelResource]()
        let instances = frame.instances.map { instance -> GModDynamicEntityRenderInstanceSnapshot in
            let old = instance.resourceID
            guard let version = poser.version(for:instance.identity), let base = resources[old] else { return instance }
            let key = GModStudioRenderableModelResourceID(normalizedModelPath:old.normalizedModelPath,
                checksum:old.checksum,lodIndex:old.lodIndex,bodyValue:old.bodyValue,
                skinFamilyIndex:old.skinFamilyIndex,poseRevision:version)
            let resource: GModStudioRenderableModelResource
            if let cached = cache[instance.identity], cached.id == key {
                resource = cached
            } else {
                guard let asset = repository.renderAsset(for:.init(old.normalizedModelPath)).asset,
                      let matrices = poser.skinning(for:instance.identity, studio:asset.renderPayload.model),
                      let mesh = try? SourceStudioModelMeshDecoder.decodeRootLOD(asset.renderPayload,
                        budget:GModStudioRenderableModelCompilePolicy.initialIpadProp.meshDecodeBudget),
                      let source = try? GModStudioAnimatedRenderableModelCompiler.selectedSourceVertices(
                        mesh,bodyValue:old.bodyValue), source.count == base.model.vertices.count,
                      let vertices = try? poser.deformed(source,for:instance.identity,payload:asset.renderPayload,
                          mesh:mesh,body:old.bodyValue).enumerated().map({ pair -> GModDynamicModelVertex in
                        let skinned = try GModStudioAnimatedRenderableModelCompiler.skin(
                            pair.element, vertexIndex:pair.offset, matrices:matrices)
                        return .init(position:skinned.position,normal:skinned.normal,
                                     textureCoordinate:skinned.textureCoordinate)
                      }) else { return instance }
                let m = base.model
                resource = .init(id:key, model:.init(checksum:m.checksum,modelName:m.modelName,
                    lodIndex:m.lodIndex,bodyValue:m.bodyValue,skinFamilyIndex:m.skinFamilyIndex,
                    vertices:vertices,indices:m.indices,drawRanges:m.drawRanges))
            }
            live[instance.identity] = resource
            resources[key] = resource
            return .init(identity:instance.identity,sourceEntityRevision:instance.sourceEntityRevision,
                         transform:instance.transform,resourceID:key,colorModulation:instance.colorModulation,
                         renderMode:instance.renderMode,renderFX:instance.renderFX,vortFade:instance.vortFade,
                         materialOverride:instance.materialOverride)
        }
        cache = live
        let used = Set(instances.map(\.resourceID))
        return .init(revision:frame.revision &+ poser.revision, sourceProjectionCursor:frame.sourceProjectionCursor,
                     resources:used.sorted().compactMap { resources[$0] },instances:instances,issues:frame.issues)
    }
}
