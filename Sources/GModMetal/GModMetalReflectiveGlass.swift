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
    private let scrolls: [GMLuaSourceTextureScroll]

    // LightmappedReflective's normal map uses a different affine transform
    // from the shared base and environment-mask coordinates.
    func uniforms(at time: Float) -> Uniforms {
        guard !scrolls.isEmpty else { return uniforms }
        var base = (uniforms.base0,uniforms.base1), normal = (uniforms.bump0,uniforms.bump1)
        for proxy in scrolls {
            let uv = GModMetalWorldUVTransform(scroll:proxy,time:time)
            let rows = (SIMD4<Float>(uv.row0,0),SIMD4<Float>(uv.row1,0))
            switch proxy.targetVariable {
            case "$basetexturetransform": base = rows
            case "$bumptransform": normal = rows
            default: break
            }
        }
        return .init(reflection:uniforms.reflection,refraction:uniforms.refraction,
                     fresnel:uniforms.fresnel,amounts:uniforms.amounts,
                     bump0:normal.0,bump1:normal.1,base0:base.0,base1:base.1)
    }

    public var reflection: SIMD4<Float> { uniforms.reflection }
    public var refraction: SIMD4<Float> { uniforms.refraction }
    public var fresnel: SIMD4<Float> { uniforms.fresnel }

    public init?(_ doc: SourceVMTDocument) { self.init(doc,load:{ _,_ in nil }) }

    init?(_ doc: SourceVMTDocument, load: (String, String) -> GModMetalSurfaceBitmap?) {
        scrolls = GMLuaSourceTextureScroll.bindings(in:doc)
        func texture(_ key: String) -> String? { (try? doc.string(named:key))?.lowercased() }
        func value(_ key: String, _ fallback: Float) -> Float? {
            if doc.lastEntry(named:key) == nil { return fallback }
            guard let n = try? doc.number(named:key), Float(n).isFinite else { return nil }
            return Float(n)
        }
        func tint(_ key: String) -> SIMD4<Float>? {
            GModMetalSurfaceSourceMaterialResolver.linearTint(doc,key).map { SIMD4<Float>($0,1) }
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
        bump = normal == "dev/flat_normal" ? nil : load(normal,"$bumpframe")
        base = baseName.flatMap { load($0,"$frame") }
        mask = maskName.flatMap { load($0,"$envmapmaskframe") }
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
        return GModMetalReflectiveGlass(doc) { path, variable in
            guard let bitmap = try? self.resolveWorldSourceTexture(named:path,frame:doc.textureFrame(named:variable))
            else { return nil }
            let animated = self.animating(bitmap,document:doc,frameVariable:variable)
            if retain(animated) { return animated }
            return animated.animation != nil && retain(bitmap) ? bitmap : nil
        }
    }
}

/// The active glass plane is selected from the actual indexed face in
/// Metal space. Reflection and refraction use opposing 0.1-unit clip planes.
struct GModMetalGlassView {
    typealias V = SIMD3<Float>
    struct Surface {
        let rangeStart, firstIndex: Int
        var indexCount: Int
        let material: GModMetalReflectiveGlass
    }
    private(set) var surfaces = [Surface]()
    private(set) var reflect = false, refract = false
    let eye, forward, up: V
    let reflectionClip, refractionClip: SIMD4<Float>

    // Keep a single mirror at native resolution. Bound aggregate offscreen
    // pixels as more planes enter the frustum, keeping the camera aspect.
    static func viewport(_ pixels: SIMD2<Int>, planes: Int) -> SIMD2<Int> {
        let scale = max(1, sqrt(Double(planes) / 2))
        return .init(max(1,Int(Double(pixels.x)/scale)),max(1,Int(Double(pixels.y)/scale)))
    }

    static func select(_ scene: GModMetalWorldScene, aspect: Float) -> Self? {
        visible(scene,aspect:aspect).first
    }

    // C_ReflectiveGlass::IsReflectiveGlassInView, extended to enumerate
    // every visible plane. Batching by material may merge unrelated faces.
    static func visible(_ scene: GModMetalWorldScene, aspect: Float,
                        brushes: SourceBrushFrame = .init()) -> [Self] {
        guard let firstGlass = scene.passIndices.firstGlass else { return [] }
        let eye = scene.metalCameraEye, forward = scene.metalCameraForward, up = scene.metalCameraUp
        let right = V(forward.y*up.z-forward.z*up.y,forward.z*up.x-forward.x*up.z,forward.x*up.y-forward.y*up.x)
        let halfY = tan(scene.verticalFieldOfViewRadians / 2), halfX = halfY*aspect
        let sides = [forward,forward*halfX+right,forward*halfX-right,forward*halfY+up,forward*halfY-up]
        func dot(_ a: V, _ b: V) -> Float { (a*b).sum() }
        var views = [Self]()
        let template = brushes.mirrors.isEmpty ? nil : scene.materialRanges[firstGlass].glass
        var visibilityRow = [UInt8]()
        var rowAvailable: Bool?
        for rangeIndex in scene.passIndices.glassCandidates {
            let range = scene.materialRanges[rangeIndex]
            let override = range.movingModel.map { brushes.mirrors.contains($0) } ?? false
            guard let glass = range.glass ?? (override ? template : nil),
                  range.indexCount >= 3, range.firstIndex >= 0,
                  range.firstIndex <= scene.indices.count-range.indexCount else { continue }
            let moving = brushes.isMoving(range.movingModel)
            var spans: [Range<Int>]?
            if !moving, let spanIndices = scene.passIndices.glassSpanIndices[rangeIndex],
               let visibility = scene.worldVisibility, let pvs = visibility.potentialVisibility {
                if rowAvailable == nil {
                    let cluster = visibility.cameraCluster(at: scene.cameraEye) ?? -1
                    rowAvailable = cluster >= 0 && pvs.decodeRow(from: Int(cluster), into: &visibilityRow)
                }
                if rowAvailable == true {
                    for i in spanIndices {
                        let span = visibility.spans[i]
                        if spans == nil { spans = [] }
                        let start = span.clusterStartIndex, count = span.clusterCount
                        if count <= 0 || start < 0 || start > visibility.spanClusters.count-count ||
                            visibility.spanClusters[start..<(start+count)].contains(where: {
                                $0 < 0 || Int($0) >= pvs.clusterCount || pvs.contains(Int($0),inDecodedRow:visibilityRow)
                            }) {
                            spans?.append(span.firstIndex..<(span.firstIndex+span.indexCount))
                        }
                    }
                }
            }
            if spans?.isEmpty == true { continue }
            let matrix = GModMetalBrushTransform(brushes,model:range.movingModel)
            func apply(_ v: V, _ w: Float) -> V {
                let p = SIMD4<Float>(v,w)
                return V((matrix.x*p).sum(),(matrix.y*p).sum(),(matrix.z*p).sum())
            }
            for first in stride(from:range.firstIndex,through:range.firstIndex+range.indexCount-3,by:3) {
                if let spans, !spans.contains(where:{ $0.contains(first) }) { continue }
                let a = Int(scene.indices[first]), b = Int(scene.indices[first+1]), c = Int(scene.indices[first+2])
                guard scene.metalNormals.indices.contains(a), scene.metalPositions.indices.contains(a),
                      scene.metalPositions.indices.contains(b), scene.metalPositions.indices.contains(c) else { continue }
                let n = apply(scene.metalNormals[a],0)
                let length = dot(n,n).squareRoot()
                guard length.isFinite, length > 0.0001 else { continue }
                let normal = n / length
                let p = apply(scene.metalPositions[a],1)
                let d = dot(normal,p), distance = dot(eye,normal)-d
                guard distance > 0, distance.isFinite else { continue }
                let q = apply(scene.metalPositions[b],1)-eye, r = apply(scene.metalPositions[c],1)-eye
                guard sides.allSatisfy({ dot(p-eye,$0) >= 0 || dot(q,$0) >= 0 || dot(r,$0) >= 0 }) else { continue }
                let clip = SIMD4<Float>(normal,-d-0.1)
                let index = views.firstIndex { v in
                    let delta = v.reflectionClip-clip
                    return abs(delta.w) <= 0.002 && max(abs(delta.x),abs(delta.y),abs(delta.z)) <= 0.00001
                } ?? views.count
                if index == views.count {
                    func reflect(_ v: V) -> V { v - normal * (2 * dot(v,normal)) }
                    views.append(.init(eye:eye-normal*(2*distance),forward:reflect(forward),up:reflect(up),
                                       reflectionClip:clip,refractionClip:.init(-normal,d-0.1)))
                }
                views[index].reflect = views[index].reflect || glass.reflection.w != 0
                views[index].refract = views[index].refract || glass.refraction.w != 0
                if let last = views[index].surfaces.last, last.rangeStart == range.firstIndex,
                   last.firstIndex+last.indexCount == first {
                    let i = views[index].surfaces.count-1
                    views[index].surfaces[i].indexCount += 3
                } else {
                    views[index].surfaces.append(.init(rangeStart:range.firstIndex,firstIndex:first,
                                                        indexCount:3,material:glass))
                }
            }
        }
        return views
    }
}
