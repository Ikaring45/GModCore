import Foundation
import GModLua
import XCTest

final class LuaStateCloseTests: XCTestCase {
    func testCollectionUnwindsProtectedYieldsWithoutReenteringLua() throws {
        let state = LuaState(output: { _ in })
        defer { _ = state.close() }
        weak var victim: LuaThread?
        try state.execute("""
            victim = coroutine.create(function()
                xpcall(function()
                    pcall(function() coroutine.yield("parked") end)
                    returned = true
                end, function() handled = true end)
                done = true
            end)
            local ok, value = coroutine.resume(victim)
            assert(ok and value == "parked")
            """)
        if case let .thread(thread) = state.getGlobal("victim") { victim = thread }
        else { return XCTFail("Missing suspended worker") }
        try state.execute("""
            victim = nil
            collectgarbage("collect")
            assert(not returned and not handled and not done)
            """)
        for _ in 0..<100 where victim != nil { Thread.sleep(forTimeInterval: 0.002) }
        XCTAssertNil(victim)
    }

    func testCloseReleasesSuspendedModuleLoader() throws {
        weak var owner: LuaState?
        weak var victim: LuaThread?
        func run() throws {
            let state = LuaState(output: { _ in })
            owner = state
            defer { _ = state.close() }
            try state.execute("""
                package.preload.park = function() coroutine.yield(42) return {} end
                co = coroutine.create(function() require("park") end)
                local ok, value = coroutine.resume(co)
                assert(ok and value == 42)
                """)
            if case let .thread(thread) = state.getGlobal("co") { victim = thread }
            else { return XCTFail("Missing suspended loader") }
        }
        try run()
        for _ in 0..<100 where victim != nil || owner != nil { Thread.sleep(forTimeInterval: 0.002) }
        XCTAssertNil(victim)
        XCTAssertNil(owner)
    }

    func testCollectorMeasuresProtectedHostUnwindWithoutHoldingHeapLock() throws {
        let state = LuaState(output: { _ in })
        defer { _ = state.close() }
        state.register("protectedHost") { [unowned state] arguments in
            do { return try state.call(arguments[0]) }
            catch {
                _ = state.garbageCollectionMetrics
                Thread.sleep(forTimeInterval: 0.01)
                state.setGlobal("reentered", value: .boolean(true))
                try? state.execute("scriptAfter = true")
                return [.boolean(false)]
            }
        }
        try state.execute("""
            local co = coroutine.create(function()
                protectedHost(function() coroutine.yield(42) end)
                resumed = true
            end)
            local ok, value = coroutine.resume(co)
            assert(ok and value == 42)
            co = nil
            collectgarbage("collect")
            assert(not resumed and not reentered and not scriptAfter)
            """)
        XCTAssertGreaterThanOrEqual(state.garbageCollectionMetrics.lastPauseNanoseconds, 5_000_000)
    }

    func testFinalizerCanResumeAnotherWorkerDuringCollectionAndClose() throws {
        let state = LuaState(output: { _ in })
        var events: [String] = []
        state.register("record") { values in
            events.append(values[0].printable)
            return []
        }
        state.register("nestedClose") { [unowned state] _ in
            [.boolean(!state.close().errorMessages.isEmpty)]
        }
        try state.execute("""
            local function create(label)
                local co = coroutine.create(function()
                    coroutine.yield()
                    collectgarbage("collect")
                    collectgarbage("step", 1)
                    assert(nestedClose())
                    return label
                end)
                assert(coroutine.resume(co))
                local p = newproxy(true)
                getmetatable(p).__gc = function()
                    local ok, value = coroutine.resume(co)
                    assert(ok)
                    record(value)
                end
                return p
            end
            create("collect")
            collectgarbage("collect")
            held = create("close")
            """)
        XCTAssertEqual(events, ["collect"])
        XCTAssertTrue(state.close().errorMessages.isEmpty)
        XCTAssertEqual(events, ["collect", "close"])
    }

    func testCollectingWorkerCannotYieldOutOfFinalizer() throws {
        let state = LuaState(output: { _ in })
        try state.execute("""
            local co = coroutine.create(function()
                do
                    local p = newproxy(true)
                    getmetatable(p).__gc = function() coroutine.yield("escaped") end
                end
                local ok = pcall(collectgarbage, "collect")
                return ok
            end)
            local ok, result = coroutine.resume(co)
            assert(ok and result == false and coroutine.status(co) == "dead")
            collectgarbage("collect")
            """)
        XCTAssertTrue(state.close().errorMessages.isEmpty)
    }

    func testCloseFinalizesReachableUserdataInReverseOrderAndIsIdempotent() throws {
        let state = LuaState(output: { _ in })
        var events: [String] = []
        state.register("record") { arguments in
            events.append(arguments.first?.printable ?? "nil")
            return []
        }

        try state.execute(
            """
            labels = {}
            local prototype = newproxy(true)
            labels[prototype] = "1"
            getmetatable(prototype).__gc = function(object)
              record(labels[object])
            end
            held1 = prototype
            held2 = newproxy(prototype); labels[held2] = "2"
            held3 = newproxy(prototype); labels[held3] = "3"
            """,
            sourceName: "=(close reverse-order test)"
        )

        let first = state.close()
        XCTAssertEqual(events, ["3", "2", "1"])
        XCTAssertTrue(first.errorMessages.isEmpty)
        XCTAssertGreaterThanOrEqual(first.finalizedUserdataCount, 3)
        XCTAssertTrue(state.isClosed)

        let second = state.close()
        XCTAssertEqual(second, first)
        XCTAssertEqual(events, ["3", "2", "1"])
        XCTAssertThrowsError(try state.execute("return 1"))
    }

    func testCloseContinuesAfterMultipleFinalizerErrors() throws {
        let state = LuaState(output: { _ in })
        var events: [String] = []
        state.register("record") { arguments in
            events.append(arguments.first?.printable ?? "nil")
            return []
        }

        try state.execute(
            """
            local function install(label)
              local object = newproxy(true)
              getmetatable(object).__gc = function()
                record(label)
                error(label)
              end
              _G[label] = object
            end
            install("first")
            install("second")
            """,
            sourceName: "=(close error-continuation test)"
        )

        let report = state.close()
        XCTAssertEqual(events, ["second", "first"])
        XCTAssertEqual(report.errorMessages.count, 2)
        XCTAssertTrue(report.errorMessages[0].contains("second"))
        XCTAssertTrue(report.errorMessages[1].contains("first"))
    }

    func testCloseHandlesResurrectionAndDefersFinalizerCreatedUserdata() throws {
        let state = LuaState(output: { _ in })
        var events: [String] = []
        state.register("record") { _ in
            events.append("gc")
            return []
        }

        try state.execute(
            """
            local prototype = newproxy(true)
            getmetatable(prototype).__gc = function(object)
              record()
              resurrected = object
              newproxy(object)
            end
            globally_reachable = prototype
            """,
            sourceName: "=(close resurrection test)"
        )

        let report = state.close()
        XCTAssertEqual(events, ["gc"])
        XCTAssertEqual(report.additionalPasses, 0)
        XCTAssertEqual(report.deferredNewFinalizerCount, 1)
        XCTAssertTrue(report.errorMessages.isEmpty)
        if case .nilValue = state.getGlobal("globally_reachable") {
            // Expected: close tears down roots after finalization.
        } else {
            XCTFail("closed state retained its global table")
        }
    }
}
