import Foundation
import GModEngine

/// LightmappedReflective. Keep textures separate from the 128-byte
/// constant block. The two render targets contain linear light.
public struct GModMetalReflectiveGlass: Sendable, Equatable {
    struct Uniforms: Sendable, Equatable {
        let reflection, refraction, fresnel, amounts: SIMD4<Float>
        let bump0, bump1, base0, base1: SIMD4<Float>
    }
    let uniforms: Uniforms
    let bump, base, mask: GModMetalSurfaceBitmap?
    let translucent: Bool
    public var reflection: SIMD4<Float> { uniforms.reflection }
    public var refraction: SIMD4<Float> { uniforms.refraction }
    public var fresnel: SIMD4<Float> { uniforms.fresnel }

    public init?(_ doc: SourceVMTDocument) { self.init(doc,load:{ _ in nil }) }

    init?(_ doc: SourceVMTDocument, load: (String) -> GModMetalSurfaceBitmap?) {
        func texture(_ key: String) -> String? { (try? doc.string(named:key))?.lowercased() }
        func value(_ key: String, _ fallback: Float) -> Float? {
            if doc.lastEntry(named:key) == nil { return fallback }
            guard let n = try? doc.number(named:key), Float(n).isFinite else { return nil }
            return Float(n)
        }
        func tint(_ key: String) -> SIMD4<Float>? {
            if doc.lastEntry(named:key) == nil { return .init(repeating:1) }
            guard let v = try? doc.vector(named:key,componentCount:3...4),
                  v.allSatisfy({ $0 >= 0 && Float($0).isFinite }) else { return nil }
            func linear(_ x: Double) -> Float { Float(x > 1 ? x : pow(x,2.2)) }
            return .init(linear(v[0]),linear(v[1]),linear(v[2]),1)
        }
        func transform(_ key: String) -> GModMetalWorldUVTransform? {
            do { return GModMetalSurfaceSourceMaterialResolver.makeUVTransform(try doc.matrix(named:key),scale:1) }
            catch { return nil }
        }
        func target(_ key: String, _ name: String) -> Bool? {
            switch texture(key) {
            case nil, "", "0": return false
            case name: return true
            default: return nil
            }
        }
        guard doc.shader.lowercased() == "lightmappedreflective",
              let reflect = target("$reflecttexture","_rt_waterreflection"),
              let refract = target("$refracttexture","_rt_waterrefraction"),
              let r = value("$reflectamount",0.8), let t = value("$refractamount",0),
              var a = tint("$reflecttint"), var b = tint("$refracttint"),
              let low = value("$minreflectivity",0), let high = value("$maxreflectivity",1),
              let power = value("$fresnelpower",5), power >= 0, (high-low).isFinite,
              let bumpUV = transform("$bumptransform"), let baseUV = transform("$basetexturetransform")
        else { return nil }
        let normal = texture("$normalmap") ?? "dev/flat_normal"
        let baseName = texture("$basetexture")
        let maskName = baseName == nil ? nil : texture("$envmapmask")
        bump = normal == "dev/flat_normal" ? nil : load(normal)
        base = baseName.flatMap(load)
        mask = maskName.flatMap(load)
        guard reflect || refract || base != nil,
              normal == "dev/flat_normal" || bump != nil, baseName == nil || base != nil,
              maskName == nil || mask != nil else { return nil }
        translucent = value("$translucent",0) == 1
        a.w = reflect ? 1 : 0
        b.w = refract ? 1 : 0
        uniforms = .init(reflection:a,refraction:b,fresnel:.init(high-low,power,low,bump == nil ? 0 : 1),
                         amounts:.init(r,t,base == nil ? 0 : 1,mask == nil ? 0 : 1),
                         bump0:.init(bumpUV.row0,0),bump1:.init(bumpUV.row1,0),
                         base0:.init(baseUV.row0,0),base1:.init(baseUV.row1,0))
    }
}

extension GModMetalSurfaceSourceMaterialResolver {
    public func resolveGlass(named name: String, retain: (GModMetalSurfaceBitmap) -> Bool) -> GModMetalReflectiveGlass? {
        guard let doc = try? sourceMaterialResolver.resolveReflectiveGlass(named:name) else { return nil }
        return GModMetalReflectiveGlass(doc) { path in
            guard let bitmap = try? self.resolveWorldSourceTexture(named:path), retain(bitmap) else { return nil }
            return bitmap
        }
    }
}

/// The active glass plane is selected from the actual indexed face in
/// Metal space. Reflection and refraction use opposing 0.1-unit clip planes.
struct GModMetalGlassView {
    typealias V = SIMD3<Float>
    let firstIndex: Int
    let material: GModMetalReflectiveGlass
    let eye, forward, up: V
    let reflectionClip, refractionClip: SIMD4<Float>

    static func select(_ scene: GModMetalWorldScene, aspect: Float) -> Self? {
        let eye = scene.metalCameraEye, forward = scene.metalCameraForward, up = scene.metalCameraUp
        let right = V(forward.y*up.z-forward.z*up.y,forward.z*up.x-forward.x*up.z,forward.x*up.y-forward.y*up.x)
        let halfY = tan(scene.verticalFieldOfViewRadians / 2), halfX = halfY*aspect
        func dot(_ a: V, _ b: V) -> Float { (a*b).sum() }
        for (rangeIndex,range) in scene.materialRanges.enumerated() {
            guard let glass = range.glass, range.indexCount >= 3, range.firstIndex >= 0,
                  range.firstIndex <= scene.indices.count-range.indexCount else { continue }
            let indices = scene.indices[range.firstIndex..<(range.firstIndex+range.indexCount)]
            let first = Int(scene.indices[range.firstIndex])
            guard scene.metalNormals.indices.contains(first),
                  indices.allSatisfy({ scene.metalPositions.indices.contains(Int($0)) }) else { continue }
            let n = scene.metalNormals[first]
            let length = dot(n,n).squareRoot()
            guard length.isFinite, length > 0.0001 else { continue }
            let normal = n / length
            let d = dot(normal,scene.metalPositions[first])
            let distance = dot(eye,normal)-d
            guard distance > 0, distance.isFinite else { continue }
            // Reject a face wholly outside one frustum plane, including behind the eye.
            let sides = [forward,forward*halfX+right,forward*halfX-right,forward*halfY+up,forward*halfY-up]
            guard sides.allSatisfy({ side in
                indices.contains { dot(scene.metalPositions[Int($0)]-eye,side) >= 0 }
            }) else { continue }
            if let visibility = scene.worldVisibility, let pvs = visibility.potentialVisibility,
               let camera = visibility.cameraCluster(at:scene.cameraEye), camera >= 0 {
                var row: [UInt8] = []
                if pvs.decodeRow(from:Int(camera),into:&row) {
                    var tested = false, visible = false
                    for span in visibility.spans where span.materialRangeIndex == rangeIndex {
                        guard span.clusterCount > 0, span.clusterStartIndex >= 0,
                              span.clusterStartIndex <= visibility.spanClusters.count-span.clusterCount else {
                            visible = true
                            break
                        }
                        tested = true
                        let first = span.clusterStartIndex
                        if visibility.spanClusters[first..<(first+span.clusterCount)].contains(where: {
                            $0 < 0 || Int($0) >= pvs.clusterCount || pvs.contains(Int($0),inDecodedRow:row)
                        }) {
                            visible = true
                            break
                        }
                    }
                    if tested && !visible { continue }
                }
            }
            func reflect(_ v: V) -> V { v - normal * (2 * dot(v,normal)) }
            return .init(firstIndex:range.firstIndex, material:glass, eye:eye-normal*(2*distance),
                         forward:reflect(forward),up:reflect(up),
                         reflectionClip:.init(normal,-d-0.1), refractionClip:.init(-normal,d-0.1))
        }
        return nil
    }
}
