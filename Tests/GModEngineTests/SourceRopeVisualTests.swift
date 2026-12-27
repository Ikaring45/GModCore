import XCTest
@testable import GModEngine

final class SourceRopeVisualTests: XCTestCase {
    func testSlackPredictsAtFiftyHertzWhileTensionAndRigidSpansStayStraight() throws {
        var cable = SourceRopeVisual()
        var budget = 0
        func sample(_ tick: UInt64, x: Float = 100, rigid: Bool = false) -> [SourceVector3] {
            cable.interior(start: .zero, end: .init(x, 0, 0), length: 140, rigid: rigid,
                           tick: tick, world: nil, remainingTraces: &budget)
        }
        let first = sample(1)
        XCTAssertEqual(first.count, 11)
        // First PSI is 3/4 of the way to the first simulated node.
        XCTAssertEqual(first[5].z, -0.3 * 0.75, accuracy: 0.00001)
        XCTAssertEqual(sample(1), first)
        XCTAssertEqual(sample(2)[5].z, -0.597, accuracy: 0.00001)
        var path = first
        for tick in 3...100 { path = sample(UInt64(tick)) }
        XCTAssertLessThan(path[5].z, -25)
        XCTAssertTrue(path.allSatisfy { $0.lengthSquared.isFinite })
        XCTAssertTrue(sample(101, x: 140).isEmpty)
        XCTAssertTrue(sample(102, x: 150).isEmpty)
        XCTAssertTrue(sample(103, rigid: true).isEmpty)
        XCTAssertEqual(sample(104), first)
        XCTAssertEqual(sample(UInt64.max), first)
    }

    func testSlackClipsAgainstBrushHullWithBoundedQueries() {
        struct Floor: SourceWorldWalkCollisionProvider {
            func worldWalkPointContents(at point: SourceVector3, mask: SourceContents) throws -> SourceContents { [] }
            func traceWorldWalk(_ ray: SourceRay, mask: SourceContents) throws -> SourceGameTrace {
                XCTAssertEqual(mask, SourceMasks.solidBrushOnly)
                XCTAssertEqual(ray.extents, .init(2, 2, 2))
                var result = SourceGameTrace(ray: ray)
                let offset = ray.actualStart.z - 2
                if offset + ray.delta.z < 0 {
                    result.fraction = offset / -ray.delta.z
                    result.plane = .init(normal: .init(0, 0, 1), distance: 0)
                }
                return result
            }
        }
        var cable = SourceRopeVisual()
        var traces = 0
        for tick in 1...100 {
            var budget = 32
            let nodes = cable.interior(start: .init(0, 0, 12), end: .init(100, 0, 12), length: 160,
                                       rigid: false, tick: UInt64(tick), world: Floor(), remainingTraces: &budget)
            XCTAssertGreaterThanOrEqual(nodes[5].z, 2)
            XCTAssertGreaterThanOrEqual(budget, 0)
            traces += 32 - budget
        }
        XCTAssertGreaterThan(traces, 0)
    }
}
