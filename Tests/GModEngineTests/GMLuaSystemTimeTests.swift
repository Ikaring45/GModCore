import Foundation
import XCTest
@testable import GModEngine

final class GMLuaSystemTimeTests: XCTestCase {
    func testFrameTimesSeparateRealAndSimulationDeltas() throws {
        let clock = SequenceSystemTimeSource([9, 9.03125, 10, 8])
        let runtime = GMLuaRuntime(realm: .client, logger: { _ in }, systemTimeSource: clock)
        defer { _ = runtime.close() }
        let timer = try XCTUnwrap(runtime.timerScheduler)
        try runtime.updateRealTimeSnapshot()
        try runtime.execute("""
            assert(RealFrameTime()==0 and FrameTime()==0)
            timer.Simple(0, function() duringTick=FrameTime() end)
            """)
        XCTAssertTrue(try timer.advance(by: 0.0625).isEmpty)
        try runtime.updateRealTimeSnapshot()
        try runtime.execute("""
            assert(RealFrameTime()==0.03125 and RealFrameTime()==0.03125)
            assert(duringTick==0.0625 and FrameTime()==0.0625)
            """)
        XCTAssertTrue(try timer.advance(to: 0.25).isEmpty)
        try runtime.updateRealTimeSnapshot()
        try runtime.execute("assert(RealFrameTime()==0.1 and FrameTime()==0.1875)")
        try runtime.updateRealTimeSnapshot()
        try runtime.execute("assert(RealFrameTime()==0 and CurTime()==0.25)")
    }

    func testConsoleColorsAndSurfaceStateAreCopiedPerCall() throws {
        for realm in [GMLuaRealm.client, .menu] {
            var lines: [String] = []
            let runtime = GMLuaRuntime(realm: realm, logger: { lines.append($0) })
            defer { _ = runtime.close() }
            var output: [GMLuaChatArgumentSnapshot] = []
            runtime.coloredConsoleSink = { output = $0 }
            try runtime.execute("""
                local meta={}
                RegisterMetaTable("Color",meta)
                surface.SetDrawColor(12,34,56,78)
                surface.SetTextColor(91,92,93,94)
                surface.SetAlphaMultiplier(0.5)
                assert(surface.GetAlphaMultiplier()==0.5)
                local a,b=surface.GetDrawColor(),surface.GetTextColor()
                assert(getmetatable(a)==meta and b.a==94 and b.g==92)
                MsgC(a,"ok",42)
                a.r=200
                b.g=200
                collectgarbage()
                assert(surface.GetDrawColor().r==12 and surface.GetTextColor().g==92)
                assert(ServerLog==nil)
                """)
            XCTAssertEqual(output, [.color(.init(r: 12, g: 34, b: 56, a: 78)), .text("ok"), .text("42")])
            runtime.coloredConsoleSink = nil
            try runtime.execute("MsgC(surface.GetDrawColor(),'colorless log')")
            XCTAssertEqual(lines.last, "[\(realm.rawValue)][Lua] colorless log")
        }
    }

    func testServerLogHonoursEchoWithoutDroppingHostRecord() throws {
        let catalog = try GMLuaEngineConVarCatalog(descriptors: [
            .init(name: "sv_logecho", defaultValue: "0")
        ])
        var console: [String] = [], records: [String] = []
        let runtime = GMLuaRuntime(realm: .server, logger: { console.append($0) }, engineConVarCatalog: catalog)
        defer { _ = runtime.close() }
        runtime.serverLogSink = { records.append($0) }
        console.removeAll()
        try runtime.execute("ServerLog('quiet'); assert(not pcall(ServerLog, {}))")
        XCTAssertEqual(records, ["ServerLog: quiet"])
        XCTAssertTrue(console.isEmpty)
        XCTAssertTrue(catalog.setCurrentValue("1", for: "sv_logecho"))
        try runtime.execute("ServerLog('visible')")
        XCTAssertEqual(records.last, "ServerLog: visible")
        XCTAssertEqual(console.last, "[SERVER][Lua] ServerLog: visible")
    }

    func testRealTimeIsStableWithinFrameAndIndependentOfCurTime() throws {
        let source = SequenceSystemTimeSource([12.5, 13.25])
        let runtime = GMLuaRuntime(realm: .client, logger: { _ in }, systemTimeSource: source)
        defer { _ = runtime.close() }
        try runtime.updateRealTimeSnapshot()
        try runtime.execute("assert(RealTime() == 12.5 and RealTime() == 12.5 and CurTime() == 0)")
        try runtime.updateRealTimeSnapshot()
        try runtime.execute("assert(RealTime() == 13.25 and CurTime() == 0)")
    }
    func testSysTimeSamplesInjectedHighResolutionSourceOnEveryCall() throws {
        let source = SequenceSystemTimeSource([12.5, 12.500_001, 13.25])
        for realm in [GMLuaRealm.server, .client, .menu] {
            source.reset()
            let runtime = GMLuaRuntime(
                realm: realm,
                logger: { _ in },
                systemTimeSource: source
            )
            let values = try runtime.executeReturningValues(
                "return SysTime(), SysTime(\"ignored\"), SysTime()",
                sourceName: "=(SysTime injected source)"
            )
            XCTAssertEqual(values.count, 3)
            for (value, expected) in zip(
                values,
                [12.5, 12.500_001, 13.25]
            ) {
                guard case let .number(actual) = value else {
                    return XCTFail("SysTime did not return a number")
                }
                XCTAssertEqual(actual, expected)
            }
            XCTAssertTrue(
                (runtime.systemTimeSource as AnyObject?) === source
            )
        }
    }

    func testSysTimeRejectsInvalidHostValuesAndDefaultClockIsMonotonic() throws {
        for invalid in [-1.0, Double.infinity, -Double.infinity, Double.nan] {
            let runtime = GMLuaRuntime(
                realm: .client,
                logger: { _ in },
                systemTimeSource: SequenceSystemTimeSource([invalid])
            )
            XCTAssertThrowsError(try runtime.execute("SysTime()")) { error in
                XCTAssertTrue(
                    GMLuaRuntime.describe(error).contains("invalid uptime")
                )
            }
        }

        let runtime = GMLuaRuntime(realm: .server, logger: { _ in })
        let values = try runtime.executeReturningValues(
            "local a = SysTime(); local b = SysTime(); return a, b, b >= a",
            sourceName: "=(SysTime monotonic source)"
        )
        guard case let .number(first) = values[0],
              case let .number(second) = values[1] else {
            return XCTFail("SysTime did not return numbers")
        }
        XCTAssertGreaterThanOrEqual(first, 0)
        XCTAssertGreaterThanOrEqual(second, first)
        guard case .boolean(true) = values[2] else {
            return XCTFail("SysTime monotonic comparison failed")
        }
    }
}

private final class SequenceSystemTimeSource: GMLuaSystemTimeSource,
    @unchecked Sendable
{
    private let lock = NSLock()
    private let values: [Double]
    private var index = 0

    init(_ values: [Double]) {
        precondition(!values.isEmpty)
        self.values = values
    }

    func reset() {
        lock.lock()
        index = 0
        lock.unlock()
    }

    func currentSystemTime() -> Double {
        lock.lock()
        defer { lock.unlock() }
        let value = values[min(index, values.count - 1)]
        index += 1
        return value
    }
}
