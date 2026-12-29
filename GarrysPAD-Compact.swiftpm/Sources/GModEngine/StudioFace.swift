import Foundation

/// Reads packed MDL controller/rule tables and applies normal or wrinkle
/// vertex records to the selected root LOD. No VANIM bytes are trusted just
/// because another mesh of the same Studio model was previously decoded.
struct StudioFace {
    struct State: Equatable {
        var weights = [Int:Float]()
        var scale: Float = 1
        var eyes = SourceVector3.zero
    }

    let data: Data
    func byte(_ p: Int) -> UInt8 { p >= 0 && p < data.count ? data[data.startIndex+p] : 0 }
    func word(_ p: Int) -> Int { Int(byte(p)) | Int(byte(p+1)) << 8 }
    func i(_ p: Int) -> Int { Int(Int32(truncatingIfNeeded:word(p) | word(p+2) << 16)) }
    func f(_ p: Int) -> Float {
        let v = Float(bitPattern:UInt32(truncatingIfNeeded:i(p)))
        return v.isFinite && abs(v) < 100000 ? v : 0
    }
    func range(_ offset: Int, _ count: Int, _ stride: Int, _ cap: Int) -> Range<Int> {
        guard offset > 0, count > 0, count <= cap, offset <= data.count-count*stride else { return 0..<0 }
        return 0..<count
    }
    func name(_ p: Int) -> String {
        var bytes = [UInt8]()
        for j in 0..<128 {
            let b = byte(p+j)
            if b == 0 { return String(decoding:bytes, as:UTF8.self) }
            bytes.append(b)
        }
        return ""
    }
    var controllers: Range<Int> { range(i(272),i(268),20,1024) }
    // mstudioflexcontroller_t starts with a relative type string offset,
    // distinct from the controller's name at byte four.
    func controllerType(_ n: Int) -> String {
        guard controllers.contains(n) else { return "" }
        let p = i(272)+20*n, offset = i(p)
        return offset == 0 ? "" : name(p+offset)
    }
    func controller(_ n: Int) -> (String,Float,Float) {
        let p = i(272)+20*n
        return (name(p+i(p+4)),f(p+12),f(p+16))
    }
    func eyes(_ studio: SourceStudioModel) -> SourceVector3? {
        for j in range(i(244),i(240),92,1024) {
            let p = i(244)+92*j, b = i(p+8)
            if studio.bones.indices.contains(b), name(p+i(p)) == "eyes" {
                return studio.defaultBoneToWorld()[b].transformPoint(.init(f(p+24),f(p+40),f(p+56)))
            }
        }
        return nil
    }

    /// Two planar texture axes from R_StudioEyeballPosition. Evaluating
    /// the affine projection in bind space also works after rigid bone motion.
    struct IrisProjection {
        let origin, u, v: SourceVector3
        init?(origin: SourceVector3, direction: SourceVector3, up: SourceVector3,
              offset: Float, scale: Float) {
            func unit(_ x: SourceVector3) -> SourceVector3? {
                let length = x.length
                return length > 0.000001 && length.isFinite ? x / length : nil
            }
            func cross(_ a: SourceVector3, _ b: SourceVector3) -> SourceVector3 {
                .init(a.y*b.z-a.z*b.y,a.z*b.x-a.x*b.z,a.x*b.y-a.y*b.x)
            }
            guard scale > 0, scale.isFinite, origin.lengthSquared.isFinite,
                  let aim = unit(direction), let side = unit(cross(aim,up)),
                  let forward = unit(aim + side * (offset + offset)),
                  let right = unit(cross(forward,up)), let vertical = unit(cross(right,forward)) else { return nil }
            self.origin = origin
            u = right * -scale
            v = vertical * -scale
        }

        func project(_ p: SourceVector3) -> SIMD2<Float>? {
            let value = SIMD2<Float>(p.dot(u) + (0.5 - origin.dot(u)),p.dot(v) + (0.5 - origin.dot(v)))
            return value.x.isFinite && value.y.isFinite ? value : nil
        }
    }

    func iris(model base: Int, index: Int, bind: [SourceStudioMatrix3x4],
              target: SourceVector3? = nil) -> IrisProjection? {
        let offset = i(base + 104)
        guard offset > 0, range(base + offset,i(base+100),172,32).contains(index) else { return nil }
        let record = base + offset + 172 * index, bone = i(record+4)
        guard bind.indices.contains(bone), f(record+24) > 0 else { return nil }
        func vec(_ j: Int) -> SourceVector3 { .init(f(record+j),f(record+j+4),f(record+j+8)) }
        let matrix = bind[bone]
        let origin = matrix.transformPoint(vec(8))
        let up = matrix.transformPoint(vec(28)) - matrix.position
        // The neutral gaze is parallel to the model's forward axis. The
        // authored zoffset supplies convergence independently for each eye.
        return .init(origin:origin,direction:target.map { $0-origin } ?? .init(1,0,0),
                     up:up,offset:f(record+20),scale:f(record+60))
    }

    func descriptors(_ state: State) -> [Float] {
        let inputs: [Float] = controllers.map {
            let (_,lo,hi) = controller($0)
            guard let v = state.weights[$0] else { return 0 }
            return lo+v*(hi-lo)
        }
        var values = [Float](repeating:0,count:range(i(264),i(260),4,4096).count)
        var budget = 32768
        rules: for n in range(i(280),i(276),12,4096) {
            let rule = i(280)+12*n, dest = i(rule), start = rule+i(rule+8)
            guard values.indices.contains(dest) else { continue }
            var stack = [Float]()
            for j in range(start,i(rule+4),8,256) {
                budget -= 1
                if budget < 0 { break rules }
                let p = start+8*j, op = i(p), k = i(p+4)
                switch op {
                case 1: stack.append(f(p+4))
                case 2 where inputs.indices.contains(k): stack.append(inputs[k])
                case 3 where values.indices.contains(k): stack.append(values[k])
                case 8:
                    guard let a = stack.popLast() else { continue rules }
                    stack.append(-a)
                case 10,11: continue
                case 4...7,13,14:
                    guard let b = stack.popLast(), let a = stack.popLast() else { continue rules }
                    switch op {
                    case 4: stack.append(a+b)
                    case 5: stack.append(a-b)
                    case 6: stack.append(a*b)
                    case 7: stack.append(b > 0.0001 ? a/b : 0)
                    case 13: stack.append(max(a,b))
                    default: stack.append(min(a,b))
                    }
                default: continue rules
                }
            }
            if let v = stack.last, v.isFinite { values[dest] = v }
        }
        return values
    }

    func vertices(_ vertices: [SourceStudioMeshVertexSnapshot], mesh: SourceStudioModelMeshSnapshot,
                  body: Int, studio: SourceStudioModel, state: State) -> [SourceStudioMeshVertexSnapshot] {
        let weights = descriptors(state)
        let bind = studio.defaultBoneToWorld()
        let eyeTarget = state.eyes == .zero ? nil : (eyes(studio) ?? .zero) + state.eyes
        var out = vertices, cursor = 0, budget = 524288
        let scaled = i(152) & 0x00200000 != 0
        let fixedScale: Float = f(392) > 0 ? min(1,f(392)) : 1/4096
        func v(_ p:Int) -> SourceVector3 {
            func channel(_ q:Int) -> Float {
                let bits = UInt16(word(q))
                let x = scaled ? Float(Int16(bitPattern:bits))*fixedScale : Float(Float16(bitPattern:bits))
                return x.isFinite && abs(x) < 512 ? x : 0
            }
            return .init(channel(p),channel(p+2),channel(p+4))
        }
        for bp in mesh.bodyParts where !bp.models.isEmpty {
            let part = i(236)+bp.index*16
            let model = bp.models[(body/max(1,Int(bp.modelSelectionBase))) % bp.models.count]
            let base = part+i(part+12)+model.index*148
            for m in model.meshes {
                let p = base+i(base+76)+116*m.index
                var dp = [Int:SourceVector3](), dn = [Int:SourceVector3]()
                let start = p+i(p+20)
                for j in range(start,i(p+16),60,4096) where state.scale != 0 {
                    let flex = start+60*j
                    let a = f(flex+4), b = f(flex+8), c = f(flex+12), d = f(flex+16)
                    func factor(_ k:Int) -> Float {
                        guard weights.indices.contains(k) else { return 0 }
                        let x = weights[k]
                        guard x > a, x < d else { return 0 }
                        if x < b { return (x-a)/(b-a) }
                        if x > c { return (d-x)/(d-c) }
                        return 1
                    }
                    let left = factor(i(flex))
                    let right = i(flex+28) == 0 ? left : factor(i(flex+28))
                    if left == 0 && right == 0 { continue }
                    let stride = byte(flex+32) == 1 ? 18 : 16
                    let first = flex+i(flex+24)
                    for k in range(first,i(flex+20),stride,65536) {
                        budget -= 1
                        if budget < 0 { return vertices }
                        let q = first+k*stride, key = word(q)
                        let w = state.scale*(left+(right-left)*Float(byte(q+3))/255)
                        dp[key,default:.zero] += v(q+4)*w
                        dn[key,default:.zero] += v(q+10)*w
                    }
                }
                let projection = i(p+24) == 1
                    ? iris(model:base,index:i(p+28),bind:bind,target:eyeTarget) : nil
                // Source moves the projection over the socket. Rotating this
                // mesh as well would cancel the eye movement in texture space
                // and change the animated silhouette and AO coordinates.
                for group in m.stripGroups {
                    for src in group.vertices {
                        guard cursor < out.count else { return vertices }
                        defer { cursor += 1 }
                        let k = src.originalMeshVertexIndex
                        if dp[k] == nil && (eyeTarget == nil || projection == nil) { continue }
                        let pos = src.position + (dp[k] ?? .zero), normal = src.normal + (dn[k] ?? .zero)
                        out[cursor] = .init(stripGroupVertexIndex:src.stripGroupVertexIndex,
                            originalMeshVertexIndex:k,rootLODVertexIndex:src.rootLODVertexIndex,
                            sourceVVDVertexIndex:src.sourceVVDVertexIndex,position:pos,normal:normal,
                            textureCoordinate:.init(u:src.textureCoordinate.u,v:src.textureCoordinate.v,
                                iris:projection?.project(pos) ?? src.textureCoordinate.iris),tangent:src.tangent,
                            boneInfluences:src.boneInfluences,optimizedBoneReferences:src.optimizedBoneReferences)
                    }
                }
            }
        }
        return out
    }
}
