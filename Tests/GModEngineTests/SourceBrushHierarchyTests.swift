import XCTest
import GModGameAssets
@testable import GModEngine

final class SourceBrushHierarchyTests: XCTestCase {
    // Modify only the in-memory entity lump, leaving the real bmodels,
    // CM planes, hulls and the VPhysics solids of the room intact.
    private func room() throws -> SourceBSP {
        // Bundled maps can be mapped read-only. On iOS, Data.replaceSubrange
        // on that mapping faults before the controller is even constructed.
        // Copy the bytes to owned writable storage for these fixture edits.
        let map = try GModGameAssets.data(for: .construct, kind: .bsp)
        var bytes = map.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in Data(buffer) }
        func configure(_ id: Int, _ text: String) throws {
            let prefix = "\"model\" \"*\(id)\""
            let model = try XCTUnwrap(bytes.range(of:Data(prefix.utf8)))
            let end = try XCTUnwrap(bytes[model.upperBound...].firstIndex(of:125))
            var fields = Data((prefix+" "+text).utf8)
            guard fields.count <= end-model.lowerBound else { throw FixtureError.fields }
            fields.append(Data(repeating:32,count:end-model.lowerBound-fields.count))
            bytes.replaceSubrange(model.lowerBound..<end,with:fields)
        }
        try configure(4,#""classname" "func_brush" "origin" "-2048 -3600 -260" "parentname" "Wall" "targetname" "floor""#)
        try configure(1,#""classname" "func_brush" "origin" "-804 -3600 -52" "targetname" "wall" "parentname" "drive""#)
        try configure(3,#""classname" "func_rotating" "origin" "-2048 -3600 156" "maxspeed" "90" "targetname" "Drive""#)
        return try SourceBSP(data:bytes)
    }
    private enum FixtureError: Error { case fields }

    func testParentedRiderPushedOnceAndFamilyRollsBack() throws {
        let map = try room()
        let brushes = try SourceInlineBrush.read(map)
        let wall = try XCTUnwrap(brushes.first { $0.modelIndex == 1 })
        var cpu = try SourceBrushController(map)
        XCTAssertEqual(cpu.frame.parents,[1:3,4:1])
        XCTAssertFalse(cpu.send("drive","SetParent","floor"))
        XCTAssertFalse(cpu.send("wall","setparent","missing"))
        XCTAssertTrue(cpu.send("drive","StartForward"))
        XCTAssertTrue(cpu.console("*8","func_rotating","-30"))
        var rider = SourceWorldWalkState(origin:.init(-1948,-3600,-255.96875),isOnGround:true)
        let start = rider.origin
        try cpu.advance(seconds:0.1,in:map,player:&rider) { ray,id,old in
            XCTAssertEqual(old.root(of:id),3)
            var hit = SourceGameTrace(ray:ray)
            hit.startSolid = true
            return hit
        }
        XCTAssertEqual(rider.origin,start)
        XCTAssertEqual(cpu.frame.placed(wall),wall)
        XCTAssertEqual(cpu.frame.rotations[8]?.angles.yaw ?? 0,-3,accuracy:0.01)
        var count = 0
        for _ in 0..<60 {
            try cpu.advance(seconds:1.0/60,in:map,player:&rider) { ray,id,_ in
                count += 1
                XCTAssertEqual(id,4)
                return .init(ray:ray)
            }
        }
        XCTAssertEqual(count,60)
        XCTAssertEqual(rider.viewAngles.yaw,90,accuracy:0.01)
        XCTAssertEqual(rider.origin.x,-2048,accuracy:0.02)
        XCTAssertEqual(rider.origin.y,-3500,accuracy:0.02)
        let moved = cpu.frame.placed(wall)
        XCTAssertEqual(moved.origin.x,-2048,accuracy:0.002)
        XCTAssertEqual(moved.origin.y,-2356,accuracy:0.002)
        let ray = SourceRay(start:moved.origin - .init(100,40,0),end:moved.origin - .init(100,0,0))
        let h = try moved.trace(in:map,ray:ray,mask:.solid,collisionGroup:8)
        XCTAssertEqual(h.endPosition.y,-2360.03125,accuracy:0.002)
        XCTAssertEqual(h.plane.normal.y,-1,accuracy:0.001)
        XCTAssertTrue(cpu.send("wall","ClearParent"))
        XCTAssertEqual(cpu.frame.root(of:4),1)
        cpu.advance(seconds:0.5)
        XCTAssertEqual(cpu.frame.placed(wall),moved)
        XCTAssertTrue(cpu.send("wall","SetParent","*3"))
        XCTAssertEqual(cpu.frame.placed(wall),moved)
        cpu.advance(seconds:0.5)
        XCTAssertEqual(cpu.frame.placed(wall).angles.yaw,135,accuracy:0.001)
        print("Hierarchy 3->1->4 sweeps",count,"rider",rider.origin,"CM",h.endPosition.y)
    }

    func testSourceEdgeAndStudioCombos() throws {
        for i in 0...3 {
            let doc = try SourceVMTDocument.parse(source:"""
                LightmappedGeneric {
                    "$outline" "\(i & 1)" "$softedges" "\((i >> 1) & 1)"
                    "$outlinecolor" "[.3 .5 .7]" "$outlinealpha" ".4"
                    "$outlinestart0" ".1" "$outlinestart1" ".3" "$outlineend0" ".6" "$outlineend1" ".8"
                    "$edgesoftnessstart" ".55" "$edgesoftnessend" ".35"
                    "$translucent" "1" "$detailtint" "[1 0.5 0]"
                }
                """)
            let f = try XCTUnwrap(GMLuaSourceSurfaceLighting(doc))
            XCTAssertEqual(f.edge,.init(0.55,0.35,Float(i&1),Float(i>>1)))
            XCTAssertEqual(f.outlineLimits,.init(0.1,0.3,0.6,0.8))
            XCTAssertEqual(f.outlineColor,.init(0.3,0.5,0.7,0.4))
            XCTAssertTrue(f.translucent)
            XCTAssertEqual(f.detailTint,.init(1,0.5,0))
        }
        var flags = ["$selfillum_envmapmask_alpha":"1","$detailtint":"[1 .5 0]"]
        XCTAssertFalse(SourceStudioEffects(flags:flags).emissionFromEnvironmentAlpha)
        flags["$envmapmask"] = "mask"
        let generic = SourceStudioEffects(flags:flags)
        XCTAssertTrue(generic.emissionFromEnvironmentAlpha)
        XCTAssertEqual(generic.detailTint.y,0.217638,accuracy:0.00001)
        flags["$phong"] = "1"
        let skin = SourceStudioEffects(flags:flags)
        XCTAssertFalse(skin.emissionFromEnvironmentAlpha)
        XCTAssertEqual(skin.detailTint,.init(1,1,1))
    }

    func testChildLocalAnimationAndMirrorOverride() throws {
        let map = try room()
        var cpu = try SourceBrushController(map)
        XCTAssertTrue(cpu.console("*4","func_rotating","-30"))
        XCTAssertTrue(cpu.console("*4","mirror",""))
        XCTAssertTrue(cpu.send("*3","start"))
        cpu.advance(seconds:1)
        XCTAssertEqual(cpu.frame.rotations[4]?.angles.yaw ?? 0,60,accuracy:0.001)
        XCTAssertTrue(cpu.frame.mirrors.contains(4))
        XCTAssertTrue(cpu.send("floor","ClearParent"))
        cpu.advance(seconds:1)
        XCTAssertEqual(cpu.frame.rotations[4]?.angles.yaw ?? 0,30,accuracy:0.001)
        XCTAssertTrue(cpu.console("*4","restore",""))
        XCTAssertNil(cpu.frame.rotations[4])
        XCTAssertTrue(cpu.frame.mirrors.isEmpty)
    }
}
