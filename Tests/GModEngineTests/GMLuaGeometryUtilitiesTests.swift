import XCTest
import GModLua
@testable import GModEngine

final class GMLuaGeometryUtilitiesTests: XCTestCase {
    private func check(_ script: String, realm: GMLuaRealm = .server) throws {
        let runtime = GMLuaRuntime(realm: realm, logger: { _ in }, bootstrapMode: .strict)
        defer { _ = runtime.close() }
        do {
            try runtime.execute("""
                local function near(a, b) return math.abs(a - b) < 0.0001 end
                local function xyz(v, x, y, z)
                    return v and near(v.x, x) and near(v.y, y) and near(v.z, z)
                end
                \(script)
                """, sourceName: "=(util geometry \(realm))")
        } catch let error as LuaRaisedError {
            XCTFail(error.value.printable)
        }
    }

    func testLineReturnsDistanceClosestPointAndWorldUnits() throws {
        try check("""
            local a, b, p = Vector(2,3,4), Vector(8,11,4), Vector(5,7,16)
            local d, q, along = util.DistanceToLine(a,b,p)
            assert(near(d,12) and xyz(q,5,7,4) and near(along,5))
            local zero, closest, length = util.DistanceToLine(a,a,p)
            assert(near(zero,13) and xyz(closest,2,3,4) and length == 0)
            closest.x = 100
            assert(xyz(a,2,3,4))
            assert(not pcall(util.DistanceToLine,a,b,{}))
            """)
    }

    func testRayPlaneIsUnboundedForwardAndRejectsParallelOrBehind() throws {
        try check("""
            local start, dir = Vector(0,1,4), Vector(2,0,-1)
            local point, normal = Vector(0,0,-2), Vector(0,0,3)
            assert(xyz(util.IntersectRayWithPlane(start,dir,point,normal),12,1,-2))
            assert(xyz(util.IntersectRayWithPlane(start,dir,start,normal),0,1,4))
            assert(util.IntersectRayWithPlane(start,Vector(1,0,0),point,normal) == nil)
            assert(util.IntersectRayWithPlane(start,Vector(0,0,1),point,normal) == nil)
            assert(util.IntersectRayWithPlane(start,dir,point,Vector(0,0,0)) == nil)
            """, realm: .client)
    }

    func testRotatedOBBTraceUsesFiniteSegmentAndWorldNormal() throws {
        try check("""
            local ray = util.IntersectRayWithOBB
            local origin, a = Vector(10,20,30), Angle(0,90,0)
            local mins, maxs = Vector(-2,-1,-1), Vector(2,1,1)
            local start = Vector(10,10,30)
            local hit, normal, f = ray(start, Vector(0,20,0), origin, a, mins, maxs)
            assert(xyz(hit,10,18,30) and xyz(normal,0,-1,0) and near(f,0.4))
            assert(ray(start,Vector(0,7,0),origin,a,mins,maxs) == nil)
            assert(ray(start,Vector(0,20,0),origin,a,maxs,mins) == nil)
            local inside, n, t = ray(origin,Vector(0,8,0),origin,a,mins,maxs)
            assert(xyz(inside,10,20,30) and xyz(n,0,1,0) and t == 0)
            local side, sn, st = ray(Vector(6,20,30),Vector(12,0,0),origin,a,mins,maxs)
            assert(xyz(side,9,20,30) and xyz(sn,-1,0,0) and near(st,0.25))
            """, realm: .client)
    }

    func testAimVectorCenteredOffAxisAndViewportValidation() throws {
        try check("""
            local aim = util.AimVector
            assert(xyz(aim(Angle(0,90,0),90,400,300,800,600),0,1,0))
            local right = aim(Angle(0,0,0),90,800,300,800,600)
            assert(xyz(right, math.sqrt(0.5), -math.sqrt(0.5), 0))
            assert(xyz(aim(Angle(0,0,0),90,400,0,800,600),0.8,0,0.6))
            assert(not pcall(aim,Angle(0,0,0),90,1,2,0,600))
            assert(not pcall(aim,Angle(0,0,0),180,1,2,800,600))
            """, realm: .client)
    }
}
