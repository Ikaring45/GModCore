import XCTest
import GModLua

final class LuaAutomaticGarbageCollectionTests: XCTestCase {
    private func smallStep(_ state: LuaState) throws -> Bool {
        let result = try state.call(state.getGlobal("collectgarbage"), arguments: [.string("step"), .number(1)])
        guard case let .boolean(done)? = result.first else {
            XCTFail("collectgarbage('step') must return a boolean")
            return true
        }
        return done
    }

    func testManualStepsDoNotLoseCompletionToInterveningSafePoints() throws {
        let state = LuaState(output: { _ in })
        defer { _ = state.close() }
        try state.execute("""
            local done=false
            for i=1,512 do
                if collectgarbage("step",1) then done=true break end
            end
            assert(done)
            """)
        XCTAssertEqual(state.garbageCollectionMetrics.completedCycles, 1)
    }

    func testFullCollectionDrainsAPartialSweepAndRetainsNewAllocations() throws {
        let state = LuaState(output: { _ in })
        defer { _ = state.close() }
        try state.execute("""
            collectgarbage("stop")
            local dead={}
            for i=1,4096 do dead[i]=i end
            """)
        var partial = false
        for _ in 0..<500 {
            if try smallStep(state) { break }
            if state.garbageCollectionMetrics.lastSliceReleasedSlots > 0 {
                partial = true
                break
            }
        }
        XCTAssertTrue(partial)
        try state.execute("""
            saved={child={id=83}}
            collectgarbage()
            assert(saved.child.id==83)
            """)
        XCTAssertEqual(state.garbageCollectionMetrics.completedCycles, 2)
    }

    func testWeakSlotsAndDeadTableStorageAreReclaimedAcrossSteps() throws {
        let state = LuaState(output: { _ in })
        defer { _ = state.close() }
        try state.execute("""
            collectgarbage("stop")
            weak=setmetatable({}, {__mode="v"})
            local discarded={}
            for i=1,512 do
                weak[i]={nested={id=i}}
                discarded[i]=i
            end
            discarded.self=discarded
            """)
        var weakSlices = 0, sweepSlices = 0, releaseSlices = 0
        for _ in 0..<2000 {
            let done = try smallStep(state)
            let metrics = state.garbageCollectionMetrics
            XCTAssertLessThanOrEqual(metrics.lastSliceWeakSlots + metrics.lastSliceSweptObjects +
                                     metrics.lastSliceReleasedSlots, 16)
            if metrics.lastSliceWeakSlots > 0 {
                weakSlices += 1
                if weakSlices == 1 {
                    // Keep an as yet unvisited weak value in a captured local.
                    try state.execute("""
                        assert(weak[1]==nil)
                        local saved=weak[512]
                        readSaved=function() return saved.nested.id end
                        """)
                }
            }
            if metrics.lastSliceSweptObjects > 0 { sweepSlices += 1 }
            if metrics.lastSliceReleasedSlots > 0 { releaseSlices += 1 }
            if done { break }
        }
        XCTAssertEqual(state.garbageCollectionMetrics.completedCycles, 1)
        XCTAssertGreaterThanOrEqual(weakSlices, 32)
        XCTAssertGreaterThanOrEqual(sweepSlices, 32)
        XCTAssertGreaterThanOrEqual(releaseSlices, 32)
        XCTAssertGreaterThanOrEqual(state.garbageCollectionMetrics.lastReclaimedObjects, 1023)
        try state.execute("""
            assert(readSaved()==512 and weak[512].nested.id==512)
            readSaved=nil
            collectgarbage()
            assert(next(weak)==nil)
            """)
    }

    func testPollingAWeakSlotDoesNotPinItButAYieldedLocalSurvives() throws {
        let state = LuaState(output: { _ in })
        defer { _ = state.close() }
        try state.execute("""
            collectgarbage('stop')
            local weak=setmetatable({}, {__mode='v'})
            for i=1,1024 do weak[i]={nest={i=i}} end
            local worker=coroutine.create(function()
              local saved=weak[1024]
              coroutine.yield()
              assert(saved and saved.nest.i==1024)
            end)
            local resumed=false
            for i=1,2000 do
              local finished=collectgarbage('step', 1)
              if weak[1]==nil and not resumed then
                resumed=true
                assert(coroutine.resume(worker))
              end
              if finished then break end
            end
            assert(resumed)
            assert(coroutine.resume(worker))
            collectgarbage()
            assert(weak[1024]==nil)
            """)
    }

    func testPollingWeakValuesThroughCallResultsDoesNotPinThem() throws {
        let state = LuaState(output: { _ in })
        defer { _ = state.close() }
        try state.execute("""
            collectgarbage('stop')
            local weak = setmetatable({}, {__mode='v'})
            weak[1] = {id=123}
            local function read() return weak[1] end
            for i=1,512 do
                if rawget(weak,1)==nil or read()==nil or next(weak)==nil then break end
                if collectgarbage('step',1) then break end
            end
            assert(next(weak)==nil and read()==nil and rawget(weak,1)==nil)
            """)
    }

    func testEnvironmentRebindingDuringWeakSweepRetainsNewGraph() throws {
        let state = LuaState(output: { _ in })
        defer { _ = state.close() }
        try state.execute("""
            collectgarbage('stop')
            local weak = setmetatable({}, {__mode='v'})
            for i=1,512 do weak[i]={nested={id=i}} end
            local function f() return nested.id end
            local function g() return nested.id end
            local worker = coroutine.create(function() end)
            local rebound, done = false, false
            for i=1,2000 do
                done = collectgarbage('step', 1)
                if weak[1]==nil and not rebound then
                    assert(weak[509]~=nil)
                    setfenv(f,weak[512])
                    debug.setfenv(g,weak[511])
                    debug.setfenv(print,weak[510])
                    debug.setfenv(worker,weak[509])
                    rebound = true
                end
                if done then break end
            end
            assert(rebound and done)
            assert(f()==512 and g()==511)
            assert(debug.getfenv(print).nested.id==510)
            assert(debug.getfenv(worker).nested.id==509)
            setfenv(f,_G)
            debug.setfenv(g,_G)
            debug.setfenv(print,_G)
            debug.setfenv(worker,_G)
            collectgarbage()
            assert(next(weak)==nil)
            """)
    }

    func testSharedModeChangeDuringWeakSweepProtectsNewStrongEdges() throws {
        let state = LuaState(output: { _ in })
        defer { _ = state.close() }
        try state.execute("""
            collectgarbage("stop")
            mode={__mode="v"}
            left=setmetatable({},mode)
            right=setmetatable({},mode)
            for i=1,128 do
                left[i]={id=i}
                right[i]={id=i+10}
            end
            """)
        var changed = false
        for _ in 0..<1000 {
            let done = try smallStep(state)
            if !changed && state.garbageCollectionMetrics.lastSliceWeakSlots > 0 {
                changed = true
                try state.execute("mode.__mode=''")
            }
            if done { break }
        }
        XCTAssertTrue(changed)
        XCTAssertEqual(state.garbageCollectionMetrics.completedCycles, 1)
        try state.execute("assert(left[128].id==128 and right[128].id==138)")
    }

    func testFinalizersRunAcrossStepsInReverseOrderAndCanResumeWorkers() throws {
        let state = LuaState(output: { _ in })
        defer { _ = state.close() }
        try state.execute("""
            collectgarbage("stop")
            order={}
            held=setmetatable({}, {__mode="k"})
            values=setmetatable({}, {__mode="v"})
            worker=coroutine.create(function()
                local payload={n=75}
                coroutine.yield()
                collectgarbage("collect")
                return payload.n
            end)
            assert(coroutine.resume(worker))
            local function install(n)
                local obj=newproxy(true)
                held[obj]=n
                values[n]=obj
                getmetatable(obj).__gc=function(o)
                    assert(held[o]==n and values[n]==nil)
                    assert(collectgarbage("step",1))
                    order[#order+1]=n
                    if n==7 then
                        local ok,result=coroutine.resume(worker)
                        assert(ok and result==75)
                        revived=o
                    end
                end
            end
            for i=1,12 do install(i) end
            """)
        var callbackSlices = 0
        for _ in 0..<1000 {
            let done = try smallStep(state)
            let count = state.garbageCollectionMetrics.lastSliceFinalizers
            XCTAssertLessThanOrEqual(count, 1)
            callbackSlices += count
            if done { break }
        }
        XCTAssertEqual(state.garbageCollectionMetrics.completedCycles, 1)
        XCTAssertEqual(callbackSlices, 12)
        XCTAssertEqual(state.garbageCollectionMetrics.lastFinalizers, 12)
        try state.execute("""
            for i=1,12 do assert(order[i]==13-i) end
            assert(held[revived]==7)
            revived=nil
            collectgarbage()
            assert(next(held)==nil and #order==12)
            """)
    }

    func testOneFinalizerWithALargeCapturedTableSpreadsRetentionAcrossSteps() throws {
        let state = LuaState(output: { _ in })
        defer { _ = state.close() }
        try state.execute("""
            collectgarbage("stop")
            local t={}
            for i=1,1024 do t[i]=i end
            local u=newproxy(true)
            getmetatable(u).__gc=function() observed=t[1024] end
            """)
        var slices = 0
        for _ in 0..<1000 {
            let done = try smallStep(state)
            let retained = state.garbageCollectionMetrics.lastSliceRetainedSlots
            XCTAssertLessThanOrEqual(retained, 16)
            if retained > 0 { slices += 1 }
            if done { break }
        }
        XCTAssertEqual(state.garbageCollectionMetrics.completedCycles, 1)
        XCTAssertGreaterThanOrEqual(slices, 64)
        try state.execute("assert(observed==1024)")
    }

    func testIncrementalFinalizerErrorDoesNotDropQueueOrRepeatCallbacks() throws {
        let state = LuaState(output: { _ in })
        defer { _ = state.close() }
        try state.execute("""
            collectgarbage("stop")
            local function install(i)
                local u=newproxy(true)
                getmetatable(u).__gc=function()
                    calls=calls..i
                    if i==2 then error({reason="first"}) end
                    if i==1 then error("second") end
                end
            end
            calls=""
            for i=1,3 do install(i) end
            local ok,message=pcall(function()
                for i=1,1000 do
                    if collectgarbage("step",1) then break end
                end
            end)
            assert(not ok and message.reason=="first")
            assert(calls=="321")
            collectgarbage()
            assert(calls=="321")
            """)
    }

    func testWeakKeyDeathPreservesPendingUserdata() throws {
        let state = LuaState(output: { _ in })
        defer { _ = state.close() }
        try state.execute("""
            collectgarbage('stop')
            local calls=0
            local weak=setmetatable({}, {__mode="k"})
            do
                local u=newproxy(true)
                getmetatable(u).__gc=function() calls=calls+1 end
                weak[{}]=u
            end
            collectgarbage('collect')
            collectgarbage('collect')
            assert(next(weak)==nil)
            assert(calls==1,"lost __gc after weak key died, calls="..calls)
            collectgarbage("collect")
            assert(calls==1,"lost __gc after weak key died, calls="..calls)
            """)
    }

    func testUnlinkedUserdataSurvivesUntilNextFinalizerPass() throws {
        let state = LuaState(output: { _ in })
        defer { _ = state.close() }
        try state.execute("""
            collectgarbage("stop")
            local called=""
            kept=newproxy(true)
            getmetatable(kept).__gc=function() called=called.."B" end
            do
                local u=newproxy(true)
                getmetatable(u).__gc=function() called=called.."A" kept=nil end
            end
            collectgarbage("collect")
            collectgarbage("collect")
            assert(called=="AB","expected AB, got "..called)
            collectgarbage("collect")
            assert(called=="AB","expected AB, got "..called)
            """)
    }

    func testLastReferenceRemovedDuringIncrementalMark() throws {
        let state = LuaState(output: { _ in })
        defer { _ = state.close() }
        try state.execute("""
            collectgarbage("stop")
            local called=""
            local weak=setmetatable({},{__mode="v"})
            source={a=newproxy(true)}
            getmetatable(source.a).__gc=function() called=called.."A" end
            pad={}
            for i=1,2048 do pad[i]={i} end
            for i=1,64 do assert(not collectgarbage("step",1)) end
            source.a=nil
            weak.lost={}
            while not collectgarbage("step",1) do end
            collectgarbage("collect")
            assert(called=="A","lost after partial mark, got "..called)
            collectgarbage("collect")
            assert(called=="A","lost after partial mark, got "..called)
            """)
    }

    func testDeletedWeakKeysDoNotInvalidateFinalization() throws {
        let state = LuaState(output: { _ in })
        defer { _ = state.close() }
        try state.execute("""
            collectgarbage("stop")
            local called=""
            local weak=setmetatable({},{__mode="v"})
            weak.t="old"
            weak.t=nil
            source={a=newproxy(true)}
            getmetatable(source.a).__gc=function() called=called.."A" end
            pad={}
            for i=1,2048 do pad[i]={i} end
            for i=1,64 do assert(not collectgarbage("step",1)) end
            source.a=nil
            while not collectgarbage("step",1) do end
            collectgarbage("collect")
            assert(called=="A","lost due to tombstone, got "..called)
            collectgarbage("collect")
            assert(called=="A","lost due to tombstone, got "..called)
            """)
    }

    func testUnstartedCoroutineRetainsDebugHookUpvalues() throws {
        let state = LuaState(output: { _ in })
        defer { _ = state.close() }
        try state.execute("""
            local co = coroutine.create(function() local n=9 return n end)
            local ran = false
            do
                local guard = { n = 42 }
                debug.sethook(co, function() assert(guard.n == 42) ran = true end, "l")
            end
            collectgarbage("collect")
            local ok, message = coroutine.resume(co)
            assert(ok, tostring(message))
            assert(ran)
            """)
    }

    func testClosureTablesAreSlicedAndReboundUpvaluesAreRescanned() throws {
        let state = LuaState(output: { _ in })
        defer { _ = state.close() }
        try state.execute("""
            collectgarbage("stop")
            do
                local captured = {}
                for i=1,4096 do captured[i]={index=i} end
                access = function() return captured end
                replace = function(t) captured=t end
            end
            for i=1,10 do assert(not collectgarbage("step",1)) end
            replace({ fresh = { value = 91 } })
            local steps=0
            repeat
                steps=steps+1
                assert(steps < 5000)
            until collectgarbage("step",1)
            assert(steps > 32 and access().fresh.value == 91)
            """)
    }

    func testMutatingScannedTablesAndWeakModeBetweenCollectorSlices() throws {
        let state = LuaState(output: { _ in })
        defer { _ = state.close() }
        try state.execute("""
            collectgarbage("stop")
            local mode = { __mode = "v" }
            local t = setmetatable({}, mode)
            root = {t=t, keep={}}
            for i=1,400 do root[i] = { value = i } end
            t.foo = { z = 42 }
            for i=1,25 do assert(not collectgarbage("step",1)) end
            root.keep.inserted = { token = "after" }
            mode.__mode = ""
            local done = false
            for i=1,2000 do
                if collectgarbage("step",1) then done = true break end
            end
            assert(done and t.foo.z == 42 and root.keep.inserted.token == "after")
            assert(root[400].value == 400)
            """)
        let metrics = state.garbageCollectionMetrics
        XCTAssertGreaterThan(metrics.completedSlices, 25)
        XCTAssertEqual(metrics.completedCycles, 1)
        XCTAssertGreaterThan(metrics.lastEstimatedHeapBytes, 0)
        XCTAssertGreaterThanOrEqual(metrics.peakPauseNanoseconds, metrics.lastPauseNanoseconds)
        XCTAssertGreaterThanOrEqual(metrics.totalPauseNanoseconds, metrics.peakPauseNanoseconds)
    }

    func testHostAdoptionOfVeryDeepMetatableChainAndReclamation() throws {
        let state = LuaState(output: { _ in })
        defer { _ = state.close() }
        var head = LuaTable()
        for _ in 0..<20_000 {
            let next = LuaTable()
            next.metatable = head
            head = next
        }
        state.setGlobal("root", value: .table(head))
        try state.execute("collectgarbage('collect')")
        XCTAssertNotNil(head.metatable)
        let bytes = state.garbageCollectionMetrics.lastEstimatedHeapBytes
        try state.execute("root=nil; collectgarbage('collect')")
        let metrics = state.garbageCollectionMetrics
        XCTAssertGreaterThanOrEqual(metrics.lastReclaimedObjects, 20_001)
        XCTAssertLessThan(metrics.lastEstimatedHeapBytes, bytes)
        XCTAssertNil(head.metatable)
    }

    func testHeapEstimateIncludesTableKeysAndStringsButNotDeadStringDebt() throws {
        let state = LuaState(output: { _ in })
        defer { _ = state.close() }
        try state.execute("""
            t = {}
            collectgarbage("collect")
            local before = collectgarbage("count")
            t.value = string.rep("Z", 32768)
            local after = collectgarbage("count")
            assert(after >= before + 32)
            t.value = nil
            assert(collectgarbage("count") < after - 30)
            """)
    }

    func testHookVarargsRemainLiveDuringCollectionAndExpireOnReturn() throws {
        let state = LuaState(output: { _ in })
        try state.execute("""
            local weak = setmetatable({}, {__mode="v"})
            local function payload()
                local t = {token = 173}
                weak[1] = t
                return t
            end
            local function dispatch(event, ...)
                collectgarbage("collect")
                local object, middle, last = ...
                assert(event == "SetupMove" and object.token == 173 and object == weak[1])
                assert(middle == nil and last.code == 321)
            end
            dispatch("SetupMove", payload(), nil, {code=321})
            collectgarbage("collect")
            assert(weak[1] == nil)
            """)
    }

    func testTraceTableComputedKeysAndEarlierArgumentsSurviveNestedCollection() throws {
        let state = LuaState(output: { _ in })
        try state.execute("""
            local function collect()
                collectgarbage("collect")
                return { x = 640 }
            end
            local function trace(t, last)
                assert(t.start.x == 704 and t.endpos.x == 640 and last.x == 640)
            end
            trace({start={x=704}, endpos=collect()}, collect())
            local t = { [{tag="origin"}] = collect(), 18, collect() }
            assert(t[1]==18 and t[2].x==640)
            local found=false
            for k,v in pairs(t) do
                if type(k)=="table" then
                    assert(k.tag=="origin" and v.x==640)
                    found=true
                end
            end
            assert(found)
            local weak = setmetatable({}, {__mode="v"})
            local function fail()
                local item = {x=2}
                weak[1] = item
                return { start=item, finish=error("stop") }
            end
            assert(not pcall(fail))
            collectgarbage("collect")
            assert(weak[1]==nil)
            """)
    }

    func testGenericForRootsEphemeralIteratorStateAcrossBodyCollections() throws {
        let state = LuaState(output: { _ in })

        try state.execute(
            """
            local weak = setmetatable({}, { __mode = "v" })

            local function iteratorTriple()
                local iteratorState = {
                    index = 0,
                    values = { "first", "second", "third" }
                }
                weak.state = iteratorState

                return function(currentState)
                    currentState.index = currentState.index + 1
                    return currentState.values[currentState.index]
                end, iteratorState, nil
            end

            local seen = {}
            for value in iteratorTriple() do
                seen[#seen + 1] = value
                collectgarbage("collect")
            end

            assert(table.concat(seen, "|") == "first|second|third")
            collectgarbage("collect")
            assert(weak.state == nil, "generic-for state escaped the loop")
            """,
            sourceName: "@generic-for-hidden-state-gc-root.lua"
        )
    }

    func testStringAllocationPressureClearsWeakValueWithoutExplicitCollection() throws {
        let state = LuaState(output: { _ in })

        try state.execute(
            """
            local weak = setmetatable({}, { __mode = "v" })
            do
                local marker = {}
                weak[1] = marker
            end

            local seed = string.rep("x", 16384)
            local iterations = 0
            while weak[1] ~= nil and iterations < 1024 do
                local garbage = seed .. iterations
                iterations = iterations + 1
            end

            assert(weak[1] == nil, "automatic collection did not run under string allocation pressure")
            assert(iterations > 0 and iterations < 1024)
            """,
            sourceName: "@automatic-string-gc.lua"
        )
    }

    func testFullCollectionRestartsCollectorAfterStop() throws {
        let state = LuaState(output: { _ in })

        try state.execute(
            """
            collectgarbage("stop")
            collectgarbage("collect")

            local weak = setmetatable({}, { __mode = "v" })
            do
                local marker = {}
                weak[1] = marker
            end

            local seed = string.rep("x", 16384)
            local iterations = 0
            while weak[1] ~= nil and iterations < 1024 do
                local garbage = seed .. iterations
                iterations = iterations + 1
            end

            assert(weak[1] == nil)
            assert(iterations > 0 and iterations < 1024)
            """,
            sourceName: "@full-gc-restarts-automatic-gc.lua"
        )
    }

    func testAllocationDebtDoesNotMasqueradeAsLiveCollectgarbageCount() throws {
        let state = LuaState(output: { _ in })

        try state.execute(
            """
            collectgarbage("collect")
            held = string.rep("x", 16384) .. "!"
            local before = collectgarbage("count")
            collectgarbage("collect")
            local after = collectgarbage("count")
            assert(before == after, before .. " ~= " .. after)
            assert(#held == 16385)
            """,
            sourceName: "@automatic-string-gc-count.lua"
        )
    }

    func testCollectgarbageRejectsUnrepresentableNumbersAndSaturatesWorkMath() throws {
        let state = LuaState(output: { _ in })

        try state.execute(
            """
            for _, option in ipairs({ "step", "setpause", "setstepmul" }) do
                local ok, message = pcall(collectgarbage, option, math.huge)
                assert(not ok and string.find(message, "bad argument #2", 1, true))

                ok, message = pcall(collectgarbage, option, 0/0)
                assert(not ok and string.find(message, "bad argument #2", 1, true))

                ok, message = pcall(collectgarbage, option, 1e300)
                assert(not ok and string.find(message, "bad argument #2", 1, true))
            end

            assert(type(collectgarbage("step", 1e15)) == "boolean")
            collectgarbage("setpause", 1e15)
            collectgarbage("setstepmul", 1e15)
            assert(type(collectgarbage("step", 1e15)) == "boolean")
            """,
            sourceName: "@collectgarbage-number-safety.lua"
        )
    }

    func testFinalizerCannotReenterCloseDuringCollection() throws {
        let state = LuaState(output: { _ in })
        var reentrantReports: [LuaCloseReport] = []
        var finalizerCalls = 0
        state.register("requestHostClose") { _ in
            finalizerCalls += 1
            reentrantReports.append(state.close())
            return []
        }

        try state.execute(
            """
            local object = newproxy(true)
            getmetatable(object).__gc = function()
                requestHostClose()
            end
            object = nil
            collectgarbage("collect")
            survivedCollection = true
            """,
            sourceName: "@gc-close-reentry.lua"
        )

        XCTAssertEqual(finalizerCalls, 1)
        XCTAssertEqual(reentrantReports.count, 1)
        XCTAssertEqual(
            reentrantReports[0].errorMessages,
            ["LuaState.close() rejected during active garbage collection"]
        )
        XCTAssertFalse(state.isClosed)
        try state.execute("assert(survivedCollection)")

        _ = state.close()
        XCTAssertTrue(state.isClosed)
        XCTAssertEqual(finalizerCalls, 1)
    }

    func testStringDebtCreatedByFinalizerSurvivesCurrentCollection() throws {
        let state = LuaState(output: { _ in })

        try state.execute(
            """
            local object = newproxy(true)
            local finalizerCalls = 0
            getmetatable(object).__gc = function(finalizingObject)
                finalizerCalls = finalizerCalls + 1
                if finalizerCalls == 1 then
                    newproxy(finalizingObject)
                    local seed = string.rep("x", 16384)
                    for i = 1, 300 do
                        local garbage = seed .. i
                    end
                end
            end

            object = nil
            collectgarbage("collect")
            assert(finalizerCalls == 2)
            """,
            sourceName: "@gc-finalizer-string-debt.lua"
        )
    }
}
