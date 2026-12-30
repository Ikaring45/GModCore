import Foundation
import XCTest
@testable import GModEngine
@testable import GModGameSession

final class SourceFlashlightTests: XCTestCase {
    typealias V = SourceVector3
    private func stop(_ ray: SourceRay, after distance: Float) -> SourceGameTrace {
        var result = SourceGameTrace(ray: ray)
        result.fraction = distance / ray.delta.length
        result.endPosition = ray.start + ray.delta * result.fraction
        return result
    }

    func testOffsetSwingAndBasis() {
        for pitch: Float in [-65,0,45,89] {
            var c = SourceFlashlight.Controller()
            var rays: [SourceRay] = []
            let angles = SourceQAngle(pitch:pitch,yaw:21)
            let light = c.update(eye:.zero,angles:angles,ladder:false) { ray,mask in
                XCTAssertEqual(ray.extents,V(4,4,4))
                XCTAssertEqual(mask, rays.isEmpty ? SourceMasks.solid : SourceMasks.opaqueAndNPCs.union(.window))
                rays.append(ray)
                return .init(ray:ray)
            }
            XCTAssertEqual(rays.count,2)
            XCTAssertEqual(rays[0].delta.length,20-max(0,-12*angles.sourceBasis.forward.z),accuracy:0.001)
            XCTAssertEqual(light.nearZ,4.8,accuracy:0.001)
            XCTAssertEqual(light.forward.dot(light.up),0,accuracy:0.00001)
            XCTAssertEqual(light.right.dot(light.up),0,accuracy:0.00001)
            XCTAssertEqual(light.right.dot(light.forward),0,accuracy:0.00001)
            XCTAssertGreaterThan(light.right.dot(angles.sourceBasis.right),0.9999)
        }
    }

    func testTwoWallsAndLadder() {
        var c = SourceFlashlight.Controller()
        var count = 0
        let light = c.update(eye:.zero,angles:.zero,ladder:false) { ray,_ in
            count += 1
            return self.stop(ray,after:[1,20,7][count-1])
        }
        XCTAssertEqual(count,3)
        XCTAssertEqual(light.origin.x,-6.9,accuracy:0.001)
        XCTAssertEqual(light.nearZ,10.9,accuracy:0.001)
        let ladder = c.update(eye:.zero,angles:.zero,ladder:true) { ray,_ in
            count += 1
            return self.stop(ray,after:12)
        }
        XCTAssertEqual(count,4)
        XCTAssertEqual(ladder.origin.x,-(6.9+0.2*(40-6.9)),accuracy:0.001)
        let clear = c.update(eye:.zero,angles:.zero,ladder:true) { ray,_ in .init(ray:ray) }
        XCTAssertEqual(clear.origin.x,ladder.origin.x*0.8,accuracy:0.001)
    }

    func testMountedSurfaceOverridesAffectSubsequentDeclarationsOnly() throws {
        let files = [
            "scripts/surfaceproperties_manifest.txt": "surfaceproperties_manifest { file scripts/a.txt file scripts/b.txt }",
            "scripts/a.txt": "default { density 900 friction 0.5 elasticity 0.25 dampening 0 } metal { friction 0.7 } before { base metal }",
            "scripts/b.txt": "Metal { elasticity 0.35 } after { base metal }"
        ]
        let p = try SourceSurfacePropertiesLoader.mountedPhysics { files[$0].map { Data($0.utf8) } }
        XCTAssertEqual(p["before"]?.elasticity,0.25)
        XCTAssertEqual(p["after"]?.elasticity,0.35)
        XCTAssertEqual(p["after"]?.friction,0.7)
        XCTAssertEqual(p.count,4)
    }

    func testSourceMappedShaderCombinations() throws {
        func parse(_ values: String) throws -> GMLuaSourceSurfaceLighting {
            try XCTUnwrap(.init(SourceVMTDocument.parse(source:"LightmappedGeneric { \(values) }")))
        }
        let mapped = try parse("""
        "$seamless_scale" "0.02" "$envmap" "env_cubemap" "$envmaptint" "[.5 .25 1]"
        "$fresnelreflection" ".3" "$normalmapalphaenvmapmask" "1" "$bumpmap" "brick/bump"
        "$basealphaenvmapmask" "1" "$envmapmask" "ignored" "$ssbump" "1"
        """)
        XCTAssertTrue(mapped.normalAlphaMask && mapped.selfShadowed)
        XCTAssertFalse(mapped.baseAlphaMask)
        XCTAssertNil(mapped.mask)
        XCTAssertEqual(mapped.envTint,.init(0.5,0.25,1))
        XCTAssertEqual(mapped.fresnel,0.3)
        XCTAssertEqual(mapped.seamlessScale,0.02)
        let other = try parse("""
        "$envmap" "env_cubemap" "$envmapmask" "brick/mask" "$detail" "detail/noise"
        "$seamless_scale" ".25" "$basetexturetransform" "center .5 .5 scale 1 1 rotate 10 translate 0 0"
        """)
        XCTAssertEqual(other.mask,"brick/mask")
        XCTAssertNotNil(other.baseTransform)
        XCTAssertEqual(other.seamlessScale,0)
        let third = try parse("""
        "$bumpmap" "a" "$bumpmap2" "b" "$bumpmask" "c" "$lightwarptexture" "ignored"
        """)
        XCTAssertEqual(third.bumpMask,"c")
        XCTAssertNil(third.warp)
        let warp = try parse("""
        "$bumpmap" "a" "$lightwarptexture" "warp" "$maskedblending" "1" "$nodiffusebumplighting" "1"
        """)
        XCTAssertEqual(warp.warp,"warp")
        XCTAssertTrue(warp.maskedBlending)
        XCTAssertFalse(warp.diffuseBump)
    }

    func testMapProjectors() throws {
        let data = Data("""
        {"classname" "env_projectedtexture" "targetname" "Lamp" "origin" "1 2 3"
        "lightcolor" "255 128 0 510" "enableshadows" "1" "lightworld" "0"
        "lightfov" "60" "target" "Aim" "nearz" "2" "farz" "1040" "spawnflags" "1"}
        {"classname" "info_target" "targetname" "aim" "origin" "1 23 3"}
        {"classname" "env_projectedtexture" "targetname" "fill" "origin" "8 9 10"}
        """.utf8)
        let entities = try SourceBSPEntityText(rawBytes:data).parsedEntities()
        var lamps = SourceProjectedTextures(entities:entities) { _ in nil }
        XCTAssertEqual(lamps.active.count,1)
        let l = try XCTUnwrap(lamps.active.first)
        XCTAssertEqual(l.linearColor.x,2)
        XCTAssertEqual(l.linearColor.y,0.439,accuracy:0.001)
        XCTAssertEqual(l.forward.y,1,accuracy:0.00001)
        XCTAssertEqual(l.range,1040)
        XCTAssertEqual(l.nearZ,2)
        XCTAssertTrue(l.castsShadows)
        XCTAssertFalse(l.lightsWorld)
        XCTAssertTrue(lamps.input("FILL","TurnOn",""))
        XCTAssertTrue(lamps.input("LAMP","FOV","75"))
        XCTAssertEqual(lamps.active.count,2)
        XCTAssertEqual(lamps.active.first?.coneDegrees,75)
        XCTAssertFalse(lamps.input("lamp","FOV","180"))
        XCTAssertTrue(lamps.input("lamp","TurnOff",""))
        XCTAssertEqual(lamps.active.count,1)
        XCTAssertEqual(lamps.active.first?.castsShadows,false)
    }

    func testSimultaneousProjectorsAndButton() throws {
        let s = try GModPlayableSession(configuration:.init(map:.construct))
        defer { _ = try? s.close() }
        try s.executeClientConsoleCommandLine("pad_flashlight 1")
        for cmd in ["add 255 0 0 50 900","add 0 255 0","add 0 0 255 65"] {
            try s.executeClientConsoleCommandLine("pad_projector "+cmd)
        }
        XCTAssertThrowsError(try s.executeClientConsoleCommandLine("pad_projector add"))
        let player = try XCTUnwrap(s.serverRuntime.entityRegistry?.canonicalSnapshot(at:s.configuration.playerEntityIndex))
        _ = try s.sourceAdapter.updateCanonicalEntity(player.identity) {
            $0.applyPlayerWalkState(.init(origin:.init(-2698,-2550,-270),viewAngles:.init(yaw:-90)))
        }
        let held = GModPlayableMovementInput(buttons:.use)
        let first = try s.runFixedTick(movementInput:held).dynamics
        XCTAssertEqual(first.activeProjectors.count,4)
        XCTAssertEqual(first.activeProjectors.last?.linearColor,.init(0,0,1))
        XCTAssertEqual(first.brushes.offsets[7]?.y,1.5)
        XCTAssertEqual(first.brushes.lightStyles[32],false)
        _ = try s.runFixedTick(movementInput:held)
        let last = try s.runFixedTick(movementInput:held).dynamics
        XCTAssertEqual(last.brushes.lightStyles[32],false)
        XCTAssertEqual(last.projectors,first.projectors)
        for _ in 0..<10 { _ = try s.runFixedTick(movementInput:held) }
        XCTAssertEqual(try s.runFixedTick().dynamics.brushes.lightStyles[32],false)
        try s.executeClientConsoleCommandLine("pad_brush *7 Press")
        for _ in 0..<2 { _ = try s.runFixedTick() }
        XCTAssertEqual(try s.runFixedTick().dynamics.brushes.lightStyles[32],true)
        try s.executeClientConsoleCommandLine("pad_projector clear")
        XCTAssertEqual(try s.runFixedTick().dynamics.activeProjectors.count,1)
        for invalid in ["add nan 10 1","add 3 2 1 180","add 255 255 255 40 2","add 0 1"] {
            XCTAssertThrowsError(try s.executeClientConsoleCommandLine("pad_projector "+invalid))
        }
    }

    func testLightCollisionGroups() {
        for group: Int32 in 0...18 {
            XCTAssertEqual(SourceDeterministicPhysicsEnvironment.flashlightHits(group:group),group != 1 && group != 3)
        }
    }

    func testSessionCommandsWithoutExternalContent() throws {
        let session = try GModPlayableSession(configuration: .init(map:.flatgrass))
        defer { _ = try? session.close() }
        XCTAssertNil(try session.runFixedTick().dynamics.flashlight)
        XCTAssertThrowsError(try session.executeClientConsoleCommandLine("pad_flashlight 4"))
        try session.executeClientConsoleCommandLine("impulse 100")
        let frame = try session.runFixedTick().dynamics
        XCTAssertNotNil(frame.flashlight)
        XCTAssertNil(frame.flashlight?.cookie)
        try session.executeClientConsoleCommandLine("pad_flashlight 1")
        XCTAssertNotNil(try session.runFixedTick().dynamics.flashlight)
        try session.executeClientConsoleCommandLine("pad_flashlight")
        // Only the eye lighting and its nearest map cubemap survive the clear.
        let cleared = try session.runFixedTick().dynamics
        var expected = SourceDynamicsFrame.empty
        expected.viewModelAmbient = try XCTUnwrap(frame.viewModelAmbient)
        expected.viewModelReflection = try XCTUnwrap(frame.viewModelReflection)
        XCTAssertEqual(cleared, expected)
    }

    #if canImport(PADIVP) || os(Windows)
    func testCarBlocksLightAndCameraChangesOrigin() throws {
        guard let root = ProcessInfo.processInfo.environment["PAD_STUDIO_ROOT"] else {
            throw XCTSkip("Set PAD_STUDIO_ROOT for mounted light and vehicle")
        }
        let session = try GModPlayableSession(configuration:.init(map:.flatgrass,studioDirectory:URL(fileURLWithPath:root)))
        defer { _ = try? session.close() }
        try session.executeClientConsoleCommandLine("pad_vehicle")
        try session.executeClientConsoleCommandLine("pad_flashlight 1")
        let report = try session.runFixedTick()
        let image = try XCTUnwrap(report.dynamics.flashlight?.cookie?.image)
        print("Source flashlight mounted \(image.width)x\(image.height)")
        let center = try XCTUnwrap(report.dynamics.studio.first?.origin)
        let ray = SourceRay(start:center+V(0,0,120),end:center,mins:V(-4,-4,-4),maxs:V(4,4,4))
        let scene = SourceBSPWorldWalkCollisionProvider(bsp:session.bsp)
        let env = session.physicsEnvironment
        let car = try env.traceFlashlight(ray,mask:SourceMasks.solid,world:scene)
        XCTAssertTrue(car.didHitNonWorldEntity)
        XCTAssertLessThan(car.fraction,try env.traceFlashlight(ray,mask:SourceMasks.solid,world:scene,excludingVehicle:true).fraction)
        try session.executeClientConsoleCommandLine("pad_pilot 1")
        for command in ["pad_flashlight 1","pad_camera"] {
            try session.executeClientConsoleCommandLine(command)
            let tick = try session.runFixedTick()
            let camera = try XCTUnwrap(tick.vehicleCamera)
            let light = try XCTUnwrap(tick.dynamics.flashlight)
            XCTAssertLessThan((camera.origin-light.origin).length,130)
            XCTAssertGreaterThan(light.forward.dot(camera.angles.sourceBasis.forward),0.999)
        }
    }
    #endif
}
