import Foundation

/// Pose-parameter layers, sampled at their MDL blend-table knots. These
/// channels are relative to the vehicle's neutral animation, not the VVD
/// bind pose (the two frames face in opposite directions on this model).
struct SourceStudioVehicle: Sendable {
    typealias V = SourceVector3
    typealias M = SourceStudioMatrix3x4
    typealias Q = SourceStudioQuaternion
    typealias Failure = SourceStudioRig.Failure
    struct Attachment: Sendable {
        let bone: Int
        let point: V
        func position(_ world: [M]) -> V { world[bone].transformPoint(point) }
    }
    struct Layer: Sendable {
        let samples: [[SourceStudioAnimationBonePose]]
        let affected: [Int]
        init(_ name: String, _ animation: SourceStudioAnimationModel) throws {
            guard let sequence = animation.sequences.first(where: { $0.label == name }),
                  sequence.groupSizeY == 1, (2...8).contains(sequence.animationIndices.count),
                  sequence.flags & 0x14 == 0x14 else { throw Failure.malformed(name) }
            let poses = try sequence.animationIndices.map { i -> [SourceStudioAnimationBonePose] in
                guard animation.animations.indices.contains(i), animation.animations[i].frameCount == 1 else {
                    throw Failure.unsupported(name)
                }
                return try animation.evaluateChannels(animationIndex: i, delta: true).bones
            }
            samples = poses
            affected = poses[0].indices.filter { i in
                poses.contains { $0[i].position != .zero || $0[i].rotation != .identity }
            }
        }
        func apply(_ parameter: Float, to local: inout [M]) {
            let value = min(1,max(0,parameter))*Float(samples.count-1)
            let k = min(Int(value),samples.count-2)
            let t = value - Float(k)
            for i in affected {
                let a = samples[k][i], b = samples[k+1][i]
                let q = SourceStudioVehicle.slerp(a.rotation,b.rotation,t)
                let position = local[i].position + a.position*(1-t) + b.position*t
                let r = local[i].concatenating(q.matrix())
                local[i] = M(r.m00,r.m01,r.m02,position.x, r.m10,r.m11,r.m12,position.y,
                             r.m20,r.m21,r.m22,position.z)
            }
        }
    }

    let neutral: [M]
    let parents: [Int]
    let mounts: [Attachment]
    let eyes: Attachment
    let height, spin: [Layer]
    let turning, speedometer: Layer
    let hardpoints: [V]
    let travel: [Float]

    init(payload: SourceStudioImmutableRenderPayload) throws {
        let data = payload.mdlData
        let animation = try SourceStudioAnimationDecoder.decode(mdlData: data)
        guard let base = animation.animations.first(where: { $0.name == "neutral" }) else {
            throw Failure.missing("neutral")
        }
        let locals = try animation.pose(animationIndex: base.index,frame: 0).localTransforms
        let tree = payload.model.bones.map { Int($0.parent) }
        guard tree.indices.allSatisfy({ tree[$0] >= -1 && tree[$0] < $0 }) else { throw Failure.malformed("bone order") }
        let points = try Self.attachments(data, bones: tree.count)
        let names = ["wheel_fl","wheel_fr","wheel_rl","wheel_rr"]
        let wheels = try names.map { name -> Attachment in
            guard let a = points[name] else { throw Failure.missing(name) }
            return a
        }
        guard let camera = points["vehicle_driver_eyes"] else { throw Failure.missing("vehicle_driver_eyes") }
        eyes = camera
        let layers = try names.map { try Layer($0+"_suspension",animation) }
        func sample(_ u: Float) -> [V] {
            var m = locals
            for layer in layers { layer.apply(u,to:&m) }
            Self.resolve(&m,parents:tree)
            return wheels.map { $0.position(m) }
        }
        let top = sample(0), bottom = sample(1)
        let lengths = top.indices.map { top[$0].z-bottom[$0].z }
        guard lengths.allSatisfy({ $0.isFinite && $0>0 && $0<128 }) else {
            throw Failure.malformed("suspension travel \(lengths)")
        }
        neutral = locals
        parents = tree
        mounts = wheels
        height = layers
        spin = try names.map { try Layer($0+"_spin",animation) }
        turning = try Layer("turning",animation)
        speedometer = try Layer("speedometer",animation)
        hardpoints = top
        travel = lengths
    }

    func pose(centers: [V], rotations: [Float], steer: Float, speed: Float) -> [M] {
        var m = neutral
        for i in mounts.indices {
            let offset = centers.isEmpty ? 0 : (hardpoints[i].z-centers[i].z)/travel[i]
            height[i].apply(offset,to:&m)
            let angle = rotations.isEmpty ? 0 : -rotations[i]
            let wrapped = (angle+180)/360
            spin[i].apply(wrapped-floor(wrapped),to:&m)
        }
        turning.apply((steer+1)/2,to:&m)
        speedometer.apply(speed,to:&m)
        Self.resolve(&m,parents:parents)
        return m
    }

    private static func resolve(_ m: inout [M], parents: [Int]) {
        for i in parents.indices where parents[i] >= 0 { m[i] = m[parents[i]].concatenating(m[i]) }
    }

    private static func slerp(_ a: Q,_ b: Q,_ t: Float) -> Q {
        let dot = a.x*b.x + a.y*b.y + a.z*b.z + a.w*b.w
        let theta = acos(min(abs(dot),1))
        let inv = theta < 0.001 ? 1 : 1 / sin(theta)
        let x = theta < 0.001 ? 1-t : sin((1-t)*theta)*inv
        let y = (theta < 0.001 ? t : sin(t*theta)*inv) * (dot < 0 ? -1 : 1)
        return .init(x:a.x*x+b.x*y,y:a.y*x+b.y*y,z:a.z*x+b.z*y,w:a.w*x+b.w*y)
    }

    // studiohdr_t::pLocalAttachment, mstudioattachment_t::local.
    private static func attachments(_ data: Data, bones: Int) throws -> [String:Attachment] {
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            func int(_ at: Int) -> Int {
                Int(Int32(littleEndian:raw.loadUnaligned(fromByteOffset:at,as:Int32.self)))
            }
            func number(_ at: Int) -> Float { Float(bitPattern:UInt32(truncatingIfNeeded:int(at))) }
            guard raw.count >= 408 else { throw Failure.malformed("studiohdr") }
            let count=int(240), start=int(244)
            guard (1...256).contains(count), start>=408, start+92*count<=raw.count else {
                throw Failure.malformed("attachments")
            }
            var table: [String:Attachment] = [:]
            for i in 0..<count {
                let p=start+i*92, bone=int(p+8), offset=p+int(p)
                guard (0..<bones).contains(bone), offset>=408, offset<raw.count,
                      let end=raw[offset..<min(raw.count,offset+256)].firstIndex(of:0) else {
                    throw Failure.malformed("attachment")
                }
                let name=String(decoding:raw[offset..<end],as:UTF8.self).lowercased()
                let v=V(number(p+24),number(p+40),number(p+56))
                guard v.lengthSquared<1_000_000 else { throw Failure.malformed(name) }
                table[name] = .init(bone:bone,point:v)
            }
            return table
        }
    }
}
