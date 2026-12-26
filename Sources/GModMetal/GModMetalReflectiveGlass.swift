import Foundation
import GModEngine

/// LightmappedReflective's flat normal, two render-target combo.
/// SetPixelShaderConstantGammaToLinear is applied to the two VMT tints.
public struct GModMetalReflectiveGlass: Sendable, Equatable {
    public let reflection, refraction, fresnel: SIMD4<Float>

    public init?(_ doc: SourceVMTDocument) {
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
        guard doc.shader.lowercased() == "lightmappedreflective",
              texture("$reflecttexture") == "_rt_waterreflection",
              texture("$refracttexture") == "_rt_waterrefraction",
              texture("$normalmap") == "dev/flat_normal",
              value("$reflectamount",1) == 0, value("$refractamount",1) == 0,
              texture("$basetexture") == nil, texture("$envmapmask") == nil,
              let a = tint("$reflecttint"), let b = tint("$refracttint"),
              let low = value("$minreflectivity",0), let high = value("$maxreflectivity",1),
              let power = value("$fresnelpower",5), power >= 0, (high-low).isFinite else { return nil }
        reflection = a
        refraction = b
        fresnel = .init(high-low,power,low,0)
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
