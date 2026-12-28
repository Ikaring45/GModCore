#if !canImport(PADIVP)
import Foundation
import GModGameAssets
import XCTest
@testable import GModEngine
@testable import GModGameSession

final class SourceStudioDynamicsTests: XCTestCase {
    typealias V = SourceVector3

    func testSharedGameRulesCollisionPairs() {
        let provider = GModCanonicalDynamicTraceSource(studioRepository:nil, propPhysicsResolver:nil)
        var accepted = 0
        for a: Int32 in 0..<20 {
            for b: Int32 in 0..<20 {
                let ab = provider.shouldCollide(queryCollisionGroup:a, candidateCollisionGroup:b)
                XCTAssertEqual(ab,SourceNativeRuntime.shouldCollide(b,a))
                if ab { accepted += 1 }
            }
        }
        XCTAssertEqual(accepted,192)
        XCTAssertTrue(SourceNativeRuntime.shouldCollide(12,7))
        XCTAssertFalse(SourceNativeRuntime.shouldCollide(8,3))
        XCTAssertFalse(SourceNativeRuntime.shouldCollide(0,20))
        XCTAssertFalse(SourceNativeRuntime.shouldCollide(-1,7))
    }

    func testSkinWarpInputs() {
        let image = SourceVTFDecodedImage(width:1,height:1,rgbaBytes:Data([128,128,128,255]))
        let skin = SourceStudioEffects(flags:["$phong":"1","$envmapfresnel":"0.7","$invertphongmask":"1"],
                                       lightWarp:image,phongWarp:image)
        XCTAssertEqual(skin.lightWarp,image)
        XCTAssertEqual(skin.phongWarp,image)
        XCTAssertEqual(skin.envMapFresnel,0.7)
        XCTAssertTrue(skin.invertPhongMask)
        let unlit = SourceStudioEffects(shader:"UnlitGeneric",flags:["$phong":"1"],lightWarp:image,phongWarp:image)
        XCTAssertNil(unlit.lightWarp)
        XCTAssertNil(unlit.phongWarp)
    }

    func testShaderFlagsAndShadowControls() throws {
        let fx = SourceStudioEffects(shader:"UnlitGeneric",flags:[
            "$selfillum":"1","$selfillumtint":"{ 0 127 255 }", "$selfillumfresnel":"1",
            "$alpha":"nan", "$additive":"1", "$alphatest":"1", "$phongalbedotint":"1",
            "$envmapcontrast":"0.45", "$detailblendmode":"5", "$tintreplacefactor":"1"
        ])
        XCTAssertEqual(fx.emissionTint, V(0,127.0/255,1))
        XCTAssertEqual(fx.emissionFresnel,V(0,1,1))
        XCTAssertEqual(fx.specularTint,V(-1,-1,-1))
        XCTAssertEqual(fx.opacity,1)
        XCTAssertEqual(fx.alphaTest,0.5)
        XCTAssertEqual(fx.contrast,0.45)
        XCTAssertTrue(fx.additive && fx.noShadow && fx.unlit)
        XCTAssertEqual(fx.detailMode,5)
        XCTAssertNil(fx.tintReplacement)
        let control = SourceShadowControl { ["angles":"0 0 0","direction":"1 0 0","disableallshadows":"1"][$0] }
        XCTAssertFalse(control.enabled)
        XCTAssertEqual(control.direction.z,-0.984808,accuracy:0.0001)
        let light = SourceShadowControl { ["direction":"0 0 -7","distance":"70"][$0] }
        let box = SourceShadowBounds(minimum:V(-2,-4,-8),maximum:V(2,4,8))
        let axes = [V(1,0,0), V(0,1,0), V(0,0,1)]
        XCTAssertNil(SourceShadowProjection(center:.zero,axes:axes,bounds:box,control:control))
        let projection = try XCTUnwrap(SourceShadowProjection(center:.zero,axes:axes,bounds:box,control:light))
        XCTAssertEqual(projection.origin,V(0,0,8))
        XCTAssertEqual(projection.width,8)
        XCTAssertEqual(projection.height,12)
        XCTAssertEqual(projection.project(V(0,0,8)),V(0.5,0.5,0))
        XCTAssertEqual(projection.reach,78+Float(84).squareRoot(),accuracy:0.0001)
    }

    func testRejectTruncatedStudioSolids() throws {
        for n in [0,1,4,28,48,76,103,104,512] {
            XCTAssertThrowsError(try SourceStudioSolid(serialized: Data(repeating: 0, count: n)))
        }
    }

    func testCubemapHDRFallbackAndLegacyFaceStride() throws {
        let bsp = try SourceBSP(data:GModGameAssets.data(for:.construct,kind:.bsp))
        let pak = try SourceBSPPakFileSystem(bsp:bsp)
        let hdr = try XCTUnwrap(pak.entries.first(where:{ $0.path.hasSuffix(".hdr.vtf") })).path
        let ldr = String(hdr.dropLast(8)) + ".vtf"
        var bytes = try XCTUnwrap(pak.data(for:hdr,maximumByteCount:8_388_608))
        let fallback = try XCTUnwrap(pak.data(for:ldr,maximumByteCount:8_388_608))
        let vtf = try SourceVTFFile(data:bytes)
        XCTAssertEqual(vtf.faceCount,7)
        func load() throws -> SourceStudioCube {
            try XCTUnwrap(SourceStudioCube.load(origin:.zero,path:hdr) {
                $0 == hdr ? bytes : $0 == ldr ? fallback : nil
            })
        }
        let first = vtf.imageDataRange.lowerBound
        bytes[first+7] = 0xff
        bytes[first+6*8+1] = 0x7c // unused spherical face
        let good = try load()
        XCTAssertTrue(good.isHDR)
        XCTAssertEqual(good.mipFaces.last?.first?.rgbaBytes.suffix(2),Data([0,0x3c]))
        XCTAssertEqual(good.byteCount,65_520)
        bytes[first+1] = 0x7c
        let alternate = try load()
        XCTAssertFalse(alternate.isHDR)
        XCTAssertEqual(alternate.mipFaces.count,6)
        XCTAssertEqual(alternate.byteCount,32_760)
        bytes = Data([1])
        XCTAssertFalse(try load().isHDR)
    }

    func testFaceProbePrefersTheVisibleSideAndPreservesLumpOrder() {
        typealias Library = SourceStudioReflectionLibrary
        let samples: [Library.Sample] = [
            .init(point:.init(-1,0,0),path:"behind"),
            .init(point:.init(5,0,0),path:"front"),
            .init(point:.init(3,4,0),path:"tie")
        ]
        let axis = SourceVector3(1,0,0)
        XCTAssertEqual(Library.faceProbe(samples,center:.zero,normal:axis),"front")
        XCTAssertEqual(Library.faceProbe(samples,center:.zero,normal:axis * -1),"behind")
        XCTAssertEqual(Library.faceProbe(samples,center:.init(10,0,0),normal:axis),"front")
        XCTAssertEqual(Library.faceProbe(samples,center:.init(3,4,0),normal:axis),"tie")
        XCTAssertNil(Library.faceProbe([],center:.zero,normal:axis))
    }

    func testMountedReflectionProbes() throws {
        for map in [GModBundledMap.flatgrass,.construct] {
            let bsp = try SourceBSP(data:GModGameAssets.data(for:map,kind:.bsp))
            let library = try SourceStudioReflectionLibrary(map:bsp,pak:SourceBSPPakFileSystem(bsp:bsp))
            let shadow = library.shadows
            XCTAssertTrue(shadow.enabled)
            XCTAssertEqual(shadow.direction.z,-1,accuracy:0.0001)
            XCTAssertEqual(shadow.distance,map == .flatgrass ? 700 : 1000)
            XCTAssertEqual(shadow.color.x,map == .flatgrass ? 128.0/255 : 187.0/255,accuracy:0.0001)
            let expected = map == .flatgrass ? 8 : 28
            XCTAssertEqual(library.count,expected)
            let cube = try XCTUnwrap(library.nearest(to:.zero))
            XCTAssertEqual(cube.faces.count,6)
            XCTAssertTrue(cube.isHDR)
            XCTAssertEqual(cube.mipFaces.count,map == .flatgrass ? 9 : 6)
            XCTAssertEqual(cube.mipFaces.last?.first?.width,1)
            XCTAssertTrue(cube.mipFaces.allSatisfy { $0.count == 6 && $0.allSatisfy {
                $0.width == $0.height && $0.rgbaBytes.count == $0.width*$0.width*8
            } })
            XCTAssertTrue(cube === library.nearest(to:cube.origin))
        }
    }


    func testInvertedStudioVehicleOnFlatGround() throws {
        guard let root = ProcessInfo.processInfo.environment["PAD_STUDIO_ROOT"] else {
            throw XCTSkip("Set PAD_STUDIO_ROOT to the installed GarrysMod directory")
        }
        let session = try GModPlayableSession(configuration:.init(map:.flatgrass,studioDirectory:URL(fileURLWithPath:root)))
        defer { _ = try? session.close() }
        let world = session.physicsEnvironment
        _ = try session.executeClientConsoleCommandLine("pad_vehicle")
        let sim = try XCTUnwrap(world.ivp)
        var car = try XCTUnwrap(sim.rig.car)
        let pose = car.body.transform
        let p = pose.origin + pose.transformDirectionFromLocal(V(0,1,0)) * 2600
        let ground = try session.bsp.traceWorld(SourceRay(start:p+V(0,0,128),end:p-V(0,0,2048)),
                                               mask:SourceMasks.playerSolidBrushOnly)
        XCTAssertTrue(ground.didHit)
        car.body.transform.origin = ground.endPosition + V(0,0,100)
        car.body.transform.angles = .init(pitch:8,yaw:31,roll:176)
        car.body.linearVelocity = V(150,-80,-160)
        sim.rig.car = car
        _ = try session.executeClientConsoleCommandLine("pad_drive 0 0.4 1 1")
        var high: Float = 0
        for i in 1...330 {
            _ = try session.runFixedTick()
            let b = try XCTUnwrap(sim.rig.car?.body)
            if i >= 300 { high = max(high,b.linearVelocity.length) }
        }
        print("Inverted chassis peak speed over final 31 ticks \(high)")
        XCTAssertLessThan(high,5)
    }

    func testRagdollOnVehicleDoesNotPushItBackwards() throws {
        try runLoadedCar(onUpperPlatform:false)
    }

    func testRagdollOnVehicleLeavingThePlatform() throws {
        try runLoadedCar(onUpperPlatform:true)
    }

    private func runLoadedCar(onUpperPlatform:Bool) throws {
        guard let root = ProcessInfo.processInfo.environment["PAD_STUDIO_ROOT"] else {
            throw XCTSkip("Set PAD_STUDIO_ROOT to the installed GarrysMod directory")
        }
        let session = try GModPlayableSession(configuration: .init(map: .flatgrass, studioDirectory: URL(fileURLWithPath:root)))
        defer { _ = try? session.close() }
        let world = session.physicsEnvironment
        _ = try session.executeClientConsoleCommandLine("pad_vehicle")
        // The default start is near a 512-unit drop. On the lower plain
        // there is enough road to test 450 ticks of positive drive speed
        // followed by 220 ticks of braking with wheel contact.
        let spawned = world.dynamicsFrame
        let chassis = try XCTUnwrap(spawned.pieces.first?.transform)
        let direction = chassis.transformDirectionFromLocal(V(0,1,0))
        if !onUpperPlatform {
            let p = chassis.origin + direction * 2600
            let ground = try session.bsp.traceWorld(SourceRay(start:p+V(0,0,128),end:p-V(0,0,2048)),
                                                   mask:SourceMasks.playerSolidBrushOnly)
            XCTAssertTrue(ground.didHit)
            XCTAssertGreaterThan(ground.plane.normal.z,0.99)
            let model = try XCTUnwrap(spawned.studio.first?.model)
            try world.spawnStudioDynamics(model,at:.init(origin:ground.endPosition+V(0,0,12),
                                                         angles:chassis.angles),checkPlacement:true)
        }
        for _ in 0..<70 { _ = try session.runFixedTick() }
        let car = try XCTUnwrap(world.dynamicsFrame.studio.first)
        let asset = try XCTUnwrap(session.studioModelRepository).dynamicsModel(.ragdoll)
        try world.spawnStudioDynamics(asset,at:.init(origin:car.origin+V(0,0,88),angles:.init(yaw:-90)))
        for _ in 0..<90 { _ = try session.runFixedTick() }
        let loaded = world.dynamicsFrame
        let roof = try XCTUnwrap(loaded.studio.first?.origin)
        let pelvis = try XCTUnwrap(loaded.studio.last?.origin)
        XCTAssertLessThan((roof-car.origin).length, 5)
        XCTAssertGreaterThan(pelvis.z-roof.z,30)
        _ = try session.executeClientConsoleCommandLine("pad_drive 1 0 0")
        var speed: Float = 0, highGear = 0
        for i in 1...450 {
            let f = try session.runFixedTick().dynamics
            let forward = try XCTUnwrap(f.pieces.first?.transform).transformDirectionFromLocal(V(0,1,0))
            let axial = forward.dot(f.velocity)
            if i <= 180 { speed = max(speed,axial) }
            if i == 180 { XCTAssertGreaterThan(axial,500) }
            if i == 450 {
                let contacts = f.wheels.filter { $0.grounded }.count
                let displacement = try XCTUnwrap(f.studio.first?.origin) - roof
                print("Studio tick 450, upper platform \(onUpperPlatform), contacts \(contacts), axial \(axial), dz \(displacement.z)")
                if onUpperPlatform {
                    // The local forward axis tumbles with the car. Check
                    // actual forward travel and the fall on this trajectory.
                    XCTAssertGreaterThan(displacement.dot(direction),700)
                    XCTAssertLessThan(displacement.z,-256)
                } else {
                    XCTAssertGreaterThanOrEqual(contacts,2)
                    XCTAssertGreaterThan(axial,0)
                }
            }
            highGear = max(highGear,f.gear)
        }
        XCTAssertGreaterThanOrEqual(highGear,2)
        XCTAssertLessThan(speed,690)
        _ = try session.executeClientConsoleCommandLine("pad_drive 0 0.4 1 1")
        for _ in 0..<220 { _ = try session.runFixedTick() }
        if !onUpperPlatform {
            XCTAssertEqual(world.dynamicsFrame.wheels.filter { $0.grounded }.count,4)
        }
        let stopped = world.dynamicsFrame
        let stop = stopped.velocity.length
        let contacts = stopped.wheels.filter { $0.grounded }.count
        let localUp = stopped.pieces.first?.transform.transformDirectionFromLocal(V(0,0,1))
        print("Studio brake tick 220, contacts \(contacts), up.z \(localUp?.z ?? 0), velocity \(stopped.velocity)")
        if stop >= 5 {
            // Observe the transient without moving the original acceptance deadline.
            for i in 1...120 {
                let sample = try session.runFixedTick().dynamics
                if i % 30 == 0 {
                    print("Studio brake tick \(220+i), contacts \(sample.wheels.filter { $0.grounded }.count), speed \(sample.velocity.length)")
                }
            }
        }
        print("Studio roof test chassis delta \((roof-car.origin).length), peak before edge \(speed), final speed \(stop)")
        XCTAssertLessThan(stop,5)
    }

    func testPlacementChecksTravelAndPreservesLiveRigOnRejection() throws {
        guard let root = ProcessInfo.processInfo.environment["PAD_STUDIO_ROOT"] else {
            throw XCTSkip("Set PAD_STUDIO_ROOT to the installed GarrysMod directory")
        }
        let session = try GModPlayableSession(configuration: .init(map: .flatgrass,
            studioDirectory: URL(fileURLWithPath: root)))
        defer { _ = try? session.close() }
        let world = session.physicsEnvironment
        try session.executeClientConsoleCommandLine("pad_vehicle")
        try session.executeClientConsoleCommandLine("pad_ragdoll")
        let frame = world.dynamicsFrame
        let center = try XCTUnwrap(frame.studio.first?.origin)
        let ragdoll = try XCTUnwrap(frame.studio.last?.model)
        let car = try XCTUnwrap(frame.studio.first?.model)
        // Clear endpoints on opposite sides of a parked chassis.
        let axis = frame.pieces[0].transform.transformDirectionFromLocal(V(1,0,0))
        let start = center - axis * 175
        let end = center + axis * 175
        for p in [start,end] {
            try world.spawnStudioDynamics(ragdoll,at:.init(origin:p),checkPlacement:true)
        }
        let live = world.dynamicsFrame
        XCTAssertThrowsError(try world.spawnStudioDynamics(ragdoll,at:.init(origin:end),sweepFrom:start)) {
            guard case SourceDynamicsError.obstructed = $0 else { return XCTFail("Unexpected \($0)") }
        }
        XCTAssertEqual(world.dynamicsFrame,live)
        // The full vehicle must not pass through the same ragdoll either.
        let forward = frame.pieces[0].transform.transformDirectionFromLocal(V(0,1,0))
        let pose = SourceEntityTransform(origin:end + forward * 180,angles:frame.pieces[0].transform.angles)
        XCTAssertThrowsError(try world.spawnStudioDynamics(car,at:pose,sweepFrom:end - forward * 180)) {
            guard case SourceDynamicsError.obstructed = $0 else { return XCTFail("Unexpected \($0)") }
        }
        XCTAssertEqual(world.dynamicsFrame,live)
        try world.spawnStudioDynamics(car,at:pose,checkPlacement:true)
        XCTAssertNotEqual(world.dynamicsFrame,live)
        _ = try session.runFixedTick()
    }

    func testMountedStudioDynamics() throws {
        guard let root = ProcessInfo.processInfo.environment["PAD_STUDIO_ROOT"] else {
            throw XCTSkip("Set PAD_STUDIO_ROOT to the installed GarrysMod directory")
        }
        let session = try GModPlayableSession(configuration: .init(map: .flatgrass,
            studioDirectory: URL(fileURLWithPath: root)))
        defer { _ = try? session.close() }
        let world = session.physicsEnvironment
        XCTAssertFalse(world.usesNativeIVP)
        XCTAssertTrue(world.supportsStudioPhysics)
        XCTAssertEqual(try session.executeClientConsoleCommandLine("pad_vehicle"), 1)
        XCTAssertEqual(try session.executeClientConsoleCommandLine("pad_ragdoll"), 1)
        let ivp = try XCTUnwrap(world.ivp)
        print("Studio installed surfaces \(ivp.studioMaterials.count), world materials \(ivp.worldProperties.count)")
        XCTAssertNotNil(ivp.worldProperties[0])
        XCTAssertNotNil(ivp.studioMaterials["flesh"])
        let carSurface = try XCTUnwrap(ivp.studioMaterials["jalopy"] ?? ivp.studioMaterials["default"])
        XCTAssertEqual(ivp.studioSurface(for:try XCTUnwrap(ivp.rig.car?.body.bodyID)),carSurface)
        for bone in ivp.rig.figure {
            XCTAssertEqual(ivp.studioSurface(for:bone.body.bodyID),ivp.studioMaterials["flesh"])
        }
        let poses = world.dynamicsFrame.studio
        XCTAssertEqual(poses.map { $0.model.path }, ["models/vehicle.mdl","models/player/urban.mdl"])
        let car = try XCTUnwrap(poses.first?.model)
        XCTAssertEqual(car.solids.first?.shape.parts.count, 10)
        for kind in [SourceStudioRig.Kind.vehicle,.ragdoll] {
            let floor = try XCTUnwrap(world.sweepStudioDynamics(kind, by: .init(0,0,-192)))
            XCTAssertGreaterThan(floor.fraction,0)
            XCTAssertLessThan(floor.fraction,1)
            XCTAssertGreaterThan(floor.normal.z,0.98)
            XCTAssertNil(try world.sweepStudioDynamics(kind, by: .init(0,0,64)))
        }
        let carCenter = poses[0].origin
        let ray = SourceRay(start:carCenter + V(0,0,100),end:carCenter - V(0,0,100))
        XCTAssertTrue(try world.clipDynamicBodies(ray).didHit)
        XCTAssertFalse(try world.clipDynamicBodies(ray,excludingVehicle:true).didHit)
        let animation = try XCTUnwrap(car.vehicle)
        print("Studio wheel travel \(animation.travel)")
        XCTAssertEqual(animation.travel.count,4)
        XCTAssertTrue(animation.travel.allSatisfy { $0 > 2 && $0 < 48 })
        XCTAssertNotNil(poses.first?.driverEye)
        XCTAssertTrue(car.materials.contains { $0.environmentTint != .zero && $0.environmentNormalAlpha })
        XCTAssertTrue(poses.last?.model.materials.contains { $0.environmentMask != nil } == true)
        XCTAssertEqual(poses.last?.model.solids.count, 15)
        XCTAssertEqual(ivp.rig.links.count, 14)
        XCTAssertEqual(ivp.rig.figurePairs.count, 13)
        let setup = try XCTUnwrap(ivp.rig.carSetup)
        XCTAssertGreaterThan(setup.fifthGear,0)
        XCTAssertEqual(setup.totalWheelMass,400)
        XCTAssertEqual(setup.addGravity,0.5)
        XCTAssertEqual(setup.counterTorqueFactor,0.9)
        XCTAssertEqual(setup.maxMPH,35)
        XCTAssertEqual(setup.autobrakeSpeedGain,1.1,accuracy:0.0001)
        XCTAssertEqual(setup.autobrakeSpeedFactor,3)
        for pose in poses {
            let m = pose.model
            print("Mounted \(m.path) vertices \(m.vertices.count), indices \(m.indices.count), bones \(m.bones.count), materials \(m.materials.count)")
            XCTAssertGreaterThan(m.vertices.count, 3000)
            XCTAssertEqual(m.materials.reduce(0) { $0 + $1.count }, m.indices.count)
            XCTAssertTrue(m.materials.contains { $0.bump != nil })
        }
        var report = try session.runFixedTick()
        var maxSeparation: Float = 0, visualError: Float = 0
        for _ in 1..<120 {
            report = try session.runFixedTick()
            let rig = ivp.rig
            let figure = try XCTUnwrap(report.dynamics.studio.last)
            for link in rig.links {
                let a = try XCTUnwrap(rig.figure.first { $0.body.bodyID == link.parent })
                let b = try XCTUnwrap(rig.figure.first { $0.body.bodyID == link.child })
                let pa = a.body.transform.transformPointFromLocal(V(link.spec.parentAnchor))
                let pb = b.body.transform.transformPointFromLocal(V(link.spec.childAnchor))
                maxSeparation = max(maxSeparation, (pa - pb).length)
                let child = rig.figureBones[link.parent.solidIndex], parent = rig.figureBones[link.child.solidIndex]
                let bind = figure.model.bind[child].position
                let tip = figure.palette[parent].transformPoint(bind)
                visualError = max(visualError,(tip-figure.palette[child].transformPoint(bind)).length)
            }
        }
        let parked = report.dynamics
        print("Studio parked \(parked.studio.map(\.origin)), grounded \(parked.wheels.filter(\.grounded).count) joint drift \(maxSeparation)")
        XCTAssertLessThan(maxSeparation, 3)
        print("Studio render joint drift \(visualError)")
        XCTAssertLessThan(visualError,0.05)
        let collision = world.playerCollisionProvider(over: SourceBSPWorldWalkCollisionProvider(bsp:session.bsp))
        let center = try XCTUnwrap(parked.studio.first?.origin)
        let probe = SourceRay(start:center+V(0,0,140),end:center-V(0,0,40),
                              mins:V(-4,-4,0),maxs:V(4,4,12))
        let trace = try collision.traceWorldWalk(probe,mask:SourceMasks.playerSolid)
        XCTAssertTrue(trace.didHitNonWorldEntity)
        XCTAssertTrue(collision.allowsMovementHit(try XCTUnwrap(trace.entityHandle)))
        XCTAssertEqual(parked.wheels.filter(\.grounded).count, 4)
        XCTAssertTrue(parked.wheels.allSatisfy { $0.compression > 0 && $0.force > 0 })
        XCTAssertEqual(parked.studio.count, 2)
        for pose in parked.studio {
            XCTAssertNotNil(pose.ambient)
            XCTAssertEqual(pose.reflection?.faces.count,6)
            XCTAssertEqual(pose.palette.count, pose.model.bones.count)
            var radius: Float = 0
            for i in pose.model.vertices.indices {
                let p = try XCTUnwrap(pose.worldPosition(vertex: i))
                radius = max(radius, (p - pose.origin).length)
                guard p.x.isFinite && p.y.isFinite && p.z.isFinite else { return XCTFail("invalid vertex") }
            }
            print("Studio \(pose.model.path) radius \(radius)")
            XCTAssertGreaterThan(radius, 24)
            XCTAssertLessThan(radius, 220)
        }
        XCTAssertEqual(try session.executeClientConsoleCommandLine("pad_pilot 1"), 1)
        for _ in 0..<75 {
            report = try session.runFixedTick(movementInput: .init(forwardMove: 1, normalizedAxes: true))
        }
        XCTAssertNotNil(report.vehicleCamera)
        print("Studio moving \(report.dynamics.velocity) gear \(report.dynamics.gear), rpm \(report.dynamics.engineRPM)")
        XCTAssertGreaterThan(report.dynamics.velocity.length, 50)
        XCTAssertNotEqual(report.dynamics.studio.first?.palette, parked.studio.first?.palette)
        XCTAssertEqual(try session.executeClientConsoleCommandLine("pad_camera"), 1)
        report = try session.runFixedTick()
        XCTAssertEqual(report.vehicleCamera?.origin,try XCTUnwrap(report.dynamics.studio.first?.driverEye))
        XCTAssertEqual(try session.executeClientConsoleCommandLine("pad_camera"), 1)
        report = try session.runFixedTick()
        XCTAssertNotEqual(report.vehicleCamera?.origin,report.dynamics.studio.first?.driverEye)
        XCTAssertEqual(try session.executeClientConsoleCommandLine("pad_drive 0 0.6 1 1"), 1)
        for _ in 0..<120 { report = try session.runFixedTick() }
        XCTAssertGreaterThan(abs(try XCTUnwrap(report.dynamics.wheels.first?.steer)), 10)
        XCTAssertLessThan(report.dynamics.velocity.length, 35)
        XCTAssertEqual(try session.executeClientConsoleCommandLine("pad_clear"), 1)
        // Only the eye lighting and its nearest map cubemap survive the clear.
        let cleared = try session.runFixedTick().dynamics
        var expected = SourceDynamicsFrame.empty
        expected.viewModelAmbient = try XCTUnwrap(report.dynamics.viewModelAmbient)
        expected.viewModelReflection = try XCTUnwrap(report.dynamics.viewModelReflection)
        XCTAssertEqual(cleared, expected)
    }
}
#endif
