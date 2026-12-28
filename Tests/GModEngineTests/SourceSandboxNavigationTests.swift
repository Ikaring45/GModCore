import Foundation
import XCTest
@testable import GModEngine

final class SourceSandboxNavigationTests: XCTestCase {
    private func graph() -> Data {
        var d = Data()
        func byte(_ b: UInt8 = 0) { d.append(b) }
        func word(_ v: UInt32) {
            var n = v.littleEndian
            withUnsafeBytes(of:&n) { d.append(contentsOf:$0) }
        }
        func area(_ id: UInt32, _ x: Float, _ y: Float, _ links: [UInt32]) {
            word(id)
            word(0)
            for coordinate: Float in [x,y,0,x+128,y+128,0,0,0] { word(coordinate.bitPattern) }
            word(UInt32(links.count))
            links.forEach(word)
            word(0); word(0); word(0)
            byte() // hiding spots
            word(0) // encounters
            byte(); byte() // place
            word(0); word(0) // ladders
            for _ in 0..<8 { word(0) } // occupancy, light, visibility and inheritance
        }
        word(0xfeedface); word(16); word(0); word(1234)
        byte(1); byte(); byte(); byte()
        word(3)
        area(11,0,0,[12])
        area(12,128,0,[13])
        area(13,128,128,[])
        return d
    }

    func testDirectedCornerAndNearestProjection() throws {
        let mesh = try XCTUnwrap(SourceSandboxNavigation(graph(),matchingBSPBytes:1234))
        let start = SourceVector3(22,30,0), target = SourceVector3(240,224,0)
        let path = try XCTUnwrap(mesh.route(from:start,to:target))
        XCTAssertEqual(path.count,3)
        XCTAssertGreaterThan(path[0].x,128)
        XCTAssertLessThan(path[0].y,128)
        XCTAssertEqual(path.last,target)
        XCTAssertNil(mesh.route(from:target,to:start))
        XCTAssertEqual(mesh.nearest(.init(150,14,18))?.id,12)
        XCTAssertNil(mesh.nearest(.init(150,14,400)))
        XCTAssertEqual(mesh.areas[11]?.project(target),SourceVector3(128,128,0))
    }

    func testRejectsStaleAndTruncatedGraphs() {
        let data = graph()
        XCTAssertNil(SourceSandboxNavigation(data,matchingBSPBytes:1235))
        for n in [0,1,20,data.count-1] {
            XCTAssertNil(SourceSandboxNavigation(data.prefix(n)))
        }
    }
}
