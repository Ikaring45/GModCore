#if !canImport(PADIVP)
import XCTest
import Foundation
import GModEngine
import GModGameAssets
@testable import GModGameSession

final class SourceSandboxPlayTests: XCTestCase {
    typealias Frame = SourceSandboxFrame
    typealias Session = GModPlayableSession

    private func start(_ map: GModBundledMap, directory: URL? = nil) throws -> Session {
        let session = try Session(configuration:.init(map:map, spawnLocalPlayer:false,
            useDefaultConstraintSounds:true, enableSandboxTools:true, sandboxSaveDirectory:directory))
        let first = try session.runFixedTick()
        print("Sandbox \(map) spawn \(session.spawnPoint) walk \(first.movement.state.movement.origin)")
        XCTAssertTrue(first.dynamics.sandbox.enabled)
        XCTAssertTrue(first.dynamics.sandbox.props.isEmpty)
        return session
    }

    @discardableResult
    private func step(_ s: Session, _ command: String = "", yaw: Float? = nil, pitch: Float = 0,
                      ticks: Int = 1) throws -> GModPlayableFixedTickReport {
        if !command.isEmpty { XCTAssertEqual(try s.executeClientConsoleCommandLine(command),1) }
        let angles = yaw.map { SourceQAngle(pitch:pitch, yaw:$0) }
        var report = try s.runFixedTick(movementInput:.init(viewAngles:angles))
        for _ in 1..<ticks { report = try s.runFixedTick(movementInput:.init(viewAngles:angles)) }
        let f = report.dynamics.sandbox
        if !command.isEmpty {
            print("Build \(command) \(f.status), \(f.props.count) solids, aim \(f.aimedID ?? -1), held \(f.heldID ?? -1), \(f.lines.count) lines")
        }
        return report
    }

    func testPlaceCarryFreezeThrowAndClean() throws {
        let s = try start(.flatgrass)
        defer { _ = try? s.close() }
        let yaw = s.spawnPoint.angles.yaw
        XCTAssertThrowsError(try s.executeClientConsoleCommandLine("pad_spawn ../other"))
        XCTAssertThrowsError(try s.executeClientConsoleCommandLine("pad_distance nan"))
        let created = try step(s,"pad_spawn crate",yaw:yaw)
        let c = try XCTUnwrap(created.dynamics.sandbox.props.first)
        XCTAssertEqual(created.propPhysics.bodies.count,1)
        XCTAssertEqual(created.dynamics.sandbox.heldID,c.id)
        XCTAssertEqual(created.dynamics.sandbox.lines.first?.kind,.beam)
        let moved = try step(s,"pad_distance +24",yaw:yaw+20,ticks:6)
        let p = try XCTUnwrap(moved.dynamics.sandbox.props.first)
        XCTAssertGreaterThan((p.transform.origin-c.transform.origin).length,32)
        let rotated = try step(s,"pad_rotate yaw",ticks:3)
        XCTAssertNotEqual(rotated.dynamics.sandbox.props.first?.transform.angles,p.transform.angles)
        let frozen = try step(s,"pad_freeze",ticks:3)
        XCTAssertEqual(frozen.dynamics.sandbox.aimedID,c.id)
        XCTAssertNil(frozen.dynamics.sandbox.heldID)
        XCTAssertEqual(frozen.dynamics.sandbox.props.first?.frozen,true)
        let grabbed = try step(s,"pad_action")
        XCTAssertEqual(grabbed.dynamics.sandbox.heldID,c.id)
        XCTAssertEqual(grabbed.dynamics.sandbox.props.first?.frozen,false)
        let shot = try step(s,"pad_throw")
        XCTAssertNil(shot.dynamics.sandbox.heldID)
        XCTAssertGreaterThan(try XCTUnwrap(shot.propPhysics.bodies.first).linearVelocity.length,700)
        let cleared = try step(s,"pad_cleanup",ticks:3)
        XCTAssertTrue(cleared.propPhysics.bodies.isEmpty)
        XCTAssertFalse(cleared.dynamics.sandbox.canUndo)
    }

    func testAllJointToolsAndUndoUseCommittedBodies() throws {
        let s = try start(.flatgrass)
        defer { _ = try? s.close() }
        let a = s.spawnPoint.angles.yaw, b = a+38
        try step(s,"pad_spawn crate",yaw:a)
        let first = try XCTUnwrap(step(s,"pad_freeze").dynamics.sandbox.props.first)
        try step(s,"pad_spawn block",yaw:b)
        let pair = try step(s,"pad_freeze").dynamics.sandbox
        XCTAssertEqual(pair.props.count,2)
        XCTAssertTrue(pair.props.allSatisfy(\.frozen))
        for tool in ["weld","rope","axis","socket","slider","advanced","pulley"] {
            try step(s,"pad_tool \(tool)",yaw:a)
            let marked = try step(s,"pad_action",yaw:a).dynamics.sandbox
            XCTAssertEqual(marked.anchorID,first.id)
            XCTAssertEqual(try step(s,"pad_action",yaw:a).dynamics.sandbox.status,.chooseOther)
            let linked = try step(s,"pad_action",yaw:b)
            let f = linked.dynamics.sandbox
            XCTAssertEqual(f.status,.linked,tool)
            XCTAssertNil(f.anchorID)
            XCTAssertEqual(f.lines.count,tool=="pulley" ? 3 : 1,tool)
            let phys = linked.propPhysics
            XCTAssertEqual(phys.fixedConstraints.count,tool=="weld" ? 1 : 0)
            XCTAssertEqual(phys.lengthConstraints.count,tool=="rope" ? 1 : 0)
            XCTAssertEqual(phys.jointConstraints.count,tool=="weld" || tool=="rope" ? 0 : 1)
            let undone = try step(s,"pad_undo")
            XCTAssertTrue(undone.dynamics.sandbox.lines.isEmpty)
            XCTAssertTrue(undone.propPhysics.fixedConstraints.isEmpty)
            XCTAssertTrue(undone.propPhysics.lengthConstraints.isEmpty)
            XCTAssertTrue(undone.propPhysics.jointConstraints.isEmpty)
            try s.serverRuntime.execute("assert(#ents.FindByClass('keyframe_rope') == 0)",
                                        sourceName: "=(no orphaned construction guides after undo)")
        }
        try step(s,"pad_tool rope",yaw:a)
        try step(s,"pad_action",yaw:a)
        try step(s,"pad_action",yaw:b)
        let swinging = try step(s,"pad_freeze",yaw:b,ticks:12)
        XCTAssertEqual(swinging.propPhysics.lengthConstraints.count,1)
        XCTAssertTrue(swinging.propPhysics.bodies.contains { $0.linearVelocity.length > 1 })
        try step(s,"pad_tool remove",yaw:a)
        let removed = try step(s,"pad_action",yaw:a,ticks:2)
        XCTAssertTrue(removed.propPhysics.lengthConstraints.isEmpty)
        XCTAssertEqual(removed.dynamics.sandbox.props.count,1)
        XCTAssertTrue(try step(s,"pad_cleanup",ticks:2).propPhysics.bodies.isEmpty)
    }

    func testConstructionPaletteInConstruct() throws {
        let s = try start(.construct)
        defer { _ = try? s.close() }
        for kind in SourceSandboxKind.allCases {
            let spawn = try step(s,"pad_spawn \(kind.rawValue)",yaw:s.spawnPoint.angles.yaw)
            XCTAssertEqual(spawn.dynamics.sandbox.props.first?.kind,kind)
            XCTAssertEqual(spawn.propPhysics.bodies.first?.massProperties.massKilograms,kind.mass)
            let dropped = try step(s,"pad_action",ticks:8)
            XCTAssertNil(dropped.dynamics.sandbox.heldID)
            XCTAssertLessThan(try XCTUnwrap(dropped.propPhysics.bodies.first).linearVelocity.z,-5)
            let empty = try step(s,"pad_undo",ticks:2)
            XCTAssertTrue(empty.propPhysics.bodies.isEmpty)
        }
    }
    func testStarterScenesOnActualGround() throws {
        let s = try start(.flatgrass)
        defer { _ = try? s.close() }
        let yaw = s.spawnPoint.angles.yaw
        let placed = try step(s,"pad_scene stack",yaw:yaw)
        XCTAssertEqual(placed.dynamics.sandbox.status,.spawned)
        XCTAssertEqual(placed.propPhysics.bodies.count,3)
        let stack = try step(s,"pad_scene stack",yaw:yaw,ticks:45)
        XCTAssertEqual(stack.dynamics.sandbox.status,.blocked)
        let base = s.spawnPoint.origin.z-1
        let heights = stack.propPhysics.bodies.map { $0.transform.origin.z-base }.sorted()
        print("Stack heights \(heights)")
        XCTAssertEqual(heights.count,3)
        for (i,z) in heights.enumerated() { XCTAssertEqual(z,15+Float(i)*30,accuracy:1.5) }
        XCTAssertTrue(try step(s,"pad_undo").propPhysics.bodies.isEmpty)
        let launched = try step(s,"pad_scene domino",yaw:yaw)
        XCTAssertEqual(launched.propPhysics.bodies.count,6)
        XCTAssertEqual(launched.propPhysics.bodies.filter { $0.angularVelocity.length > 5 }.count,1)
        var rows = ["tick,index,x,y,z,pitch,yaw,roll"]
        var frame = launched
        let reference = s.spawnPoint.origin + SourceVector3(176,0,-1)
        for tick in 0...81 {
            if tick != 0 { frame = try step(s) }
            if tick % 16 == 0 {
                print("Domino heights \(frame.propPhysics.bodies.map { Int($0.transform.origin.z-base) })")
            }
            let ordered = frame.propPhysics.bodies.sorted {
                $0.bodyID.entityIdentity.entryIndex < $1.bodyID.entityIdentity.entryIndex
            }
            for (index,body) in ordered.enumerated() {
                let p = body.transform.origin-reference
                XCTAssertLessThan(p.z,28,"Domino \(index) gained energy at tick \(tick)")
                XCTAssertGreaterThan(p.z,1)
                let a = body.transform.angles
                rows.append("\(tick),\(index),\(p.x),\(p.y),\(p.z),\(a.pitch),\(a.yaw),\(a.roll)")
            }
        }
        if let path = ProcessInfo.processInfo.environment["PAD_DOMINO_CSV"] {
            try (rows.joined(separator:"\n")+"\n").write(toFile:path,atomically:true,encoding:.utf8)
        }
        XCTAssertEqual(frame.propPhysics.bodies.filter { $0.transform.origin.z-base < 18 }.count,6)
        XCTAssertTrue(try step(s,"pad_undo").propPhysics.bodies.isEmpty)
        // A corner can retain a friction witness even as another edge
        // crosses the opposite panel. Exercise both observed orientations.
        for angle: Float in [135,210] {
            var moving = try step(s,"pad_scene domino",yaw:angle)
            var peak: Float = 0
            for _ in 0..<100 {
                moving = try step(s)
                for body in moving.propPhysics.bodies {
                    peak = max(peak,body.transform.origin.z-base)
                }
            }
            XCTAssertLessThan(peak,25,"Late penetration correction in rotated chain")
            XCTAssertEqual(moving.propPhysics.bodies.filter { $0.transform.origin.z-base < 18 }.count,6)
            XCTAssertTrue(try step(s,"pad_undo").propPhysics.bodies.isEmpty)
        }
    }

    func testWalkingDuplicateAndControls() throws {
        let s = try start(.flatgrass)
        defer { _ = try? s.close() }
        let yaw = s.spawnPoint.angles.yaw
        try step(s,"pad_spawn crate",yaw:yaw)
        let frozen = try step(s,"pad_freeze")
        let original = try XCTUnwrap(frozen.dynamics.sandbox.props.first)
        let copy = try step(s,"pad_duplicate")
        XCTAssertEqual(copy.dynamics.sandbox.props.count,2)
        XCTAssertNotEqual(copy.dynamics.sandbox.heldID,original.id)
        try step(s,"pad_rotate roll",ticks:2)
        try step(s,"pad_rotate pitch",ticks:2)
        let cancel = try step(s,"pad_cancel")
        XCTAssertNil(cancel.dynamics.sandbox.heldID)
        let undo = try step(s,"pad_undo")
        XCTAssertEqual(undo.dynamics.sandbox.props.map(\.id),[original.id])
        var walk = undo.movement.state
        for _ in 0..<58 {
            walk = try s.runFixedTick(movementInput:.init(forwardMove:1,normalizedAxes:true)).movement.state
        }
        let advanced = walk.movement.origin.x-s.spawnPoint.origin.x
        print("Walked \(advanced) toward frozen crate")
        XCTAssertGreaterThan(advanced,70)
        XCTAssertLessThan(advanced,105)
        try step(s,"pad_cleanup")
        for _ in 0..<30 {
            walk = try s.runFixedTick(movementInput:.init(forwardMove:1,normalizedAxes:true)).movement.state
        }
        XCTAssertGreaterThan(walk.movement.origin.x-original.transform.origin.x,12)
        var state = SourceCanonicalEntityState.defaults(for:.propPhysics)
        state.model = SourceSandboxKind.block.model
        let adapter = s.sourceAdapter
        let id = try adapter.createCanonicalEntity(kind:.propPhysics,state:state).identity
        XCTAssertThrowsError(try adapter.spawnCanonicalEntity(id))
        XCTAssertThrowsError(try adapter.spawnConstructionProp(id,kind:.panel))
        try adapter.markCanonicalEntityForRemoval(id)
    }

    func testSaveReopenAndRestoreGraph() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let map = GModBundledMap.flatgrass
        let s = try start(map,directory:directory)
        let a = s.spawnPoint.angles.yaw, b = a+38
        XCTAssertEqual(try step(s,"pad_load").dynamics.sandbox.status,.emptySlot)
        try step(s,"pad_spawn crate",yaw:a)
        try step(s,"pad_freeze")
        try step(s,"pad_spawn drum",yaw:b)
        try step(s,"pad_freeze")
        try step(s,"pad_tool rope",yaw:a)
        try step(s,"pad_action",yaw:a)
        try step(s,"pad_action",yaw:b)
        let saved = try step(s,"pad_save").dynamics.sandbox
        XCTAssertEqual(saved.status,.saved)
        XCTAssertTrue(saved.hasBlueprint)
        let file = directory.appendingPathComponent(map.rawValue+".json")
        XCTAssertNotNil(GModSandboxBlueprint.read(file,map:map.rawValue))
        XCTAssertNil(GModSandboxBlueprint.read(file,map:GModBundledMap.construct.rawValue))
        XCTAssertEqual(try step(s,"pad_load").dynamics.sandbox.status,.clearFirst)
        _ = try s.close()
        let reopened = try start(map,directory:directory)
        defer { _ = try? reopened.close() }
        let restored = try step(reopened,"pad_load")
        XCTAssertEqual(restored.dynamics.sandbox.status,.restored)
        XCTAssertEqual(restored.propPhysics.lengthConstraints.count,1)
        XCTAssertEqual(restored.dynamics.sandbox.lines.count,1)
        XCTAssertEqual(restored.propPhysics.bodies.count,2)
        for obj in saved.props {
            let after = try XCTUnwrap(restored.dynamics.sandbox.props.first { $0.kind == obj.kind })
            XCTAssertTrue(after.frozen)
            XCTAssertLessThan((obj.transform.origin-after.transform.origin).length,0.1)
        }
        let empty = try step(reopened,"pad_undo")
        XCTAssertTrue(empty.propPhysics.bodies.isEmpty)
        XCTAssertTrue(empty.propPhysics.lengthConstraints.isEmpty)
        XCTAssertTrue(empty.dynamics.sandbox.hasBlueprint)
        try Data("{}".utf8).write(to:file)
        XCTAssertNil(GModSandboxBlueprint.read(file,map:map.rawValue))
    }
}
#endif
