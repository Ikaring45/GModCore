import GModLua

extension GMLuaRuntime {
    // Only dispatch registered world passes. Default gamemode render methods
    // may require a full native CViewRender and must not re-enter RenderView.
    public func dispatchWorldRenderHooks() {
        guard realm == .client, !isClosed,
              case let .table(hooks) = state.getGlobal("hook"),
              let get = try? state.rawTableValue(for:.string("GetTable"),in:hooks),
              let result = try? state.call(get), case let .table(table)? = result.first else { return }
        for event in ["PreRender","PreDrawOpaqueRenderables","PostDrawOpaqueRenderables",
                      "PreDrawTranslucentRenderables","PostDrawTranslucentRenderables",
                      "PreDrawEffects","PostDrawEffects","RenderScreenspaceEffects","PostRender"] {
            guard case let .table(entries)? = try? state.rawTableValue(for:.string(LuaString(event)),in:table),
                  (try? state.rawTableIsEmpty(entries)) == false else { continue }
            let args: [LuaValue] = event.hasSuffix("Renderables") ? [.boolean(false),.boolean(false),.boolean(false)] : []
            if event == "PostDrawEffects", let renderCommandState {
                renderCommandState.scopedPostEffects {
                    dispatchContainedHostHook(named: event, arguments: args)
                }
            } else {
                dispatchContainedHostHook(named: event, arguments: args)
            }
        }
    }

    static let beforePanelEvents = ["PreDrawHUD","HUDPaintBackground","HUDPaint","PostDrawHUD"]
    static let afterPanelEvents = ["PostRenderVGUI","DrawOverlay"]

    // Query the live Lua registry so hook.Add and hook.Remove during
    // gameplay take effect without a restart or a synthetic root panel.
    private static let surfaceEvents = beforePanelEvents + afterPanelEvents

    func registeredSurfaceHooks(stopAfterFirst: Bool = false) -> Set<String> {
        guard realm == .client, !isClosed, case let .table(hooks) = state.getGlobal("hook"),
              let get = try? state.rawTableValue(for:.string("GetTable"),in:hooks),
              let result = try? state.call(get), case let .table(table)? = result.first else { return [] }
        var events = Set<String>()
        for event in Self.surfaceEvents {
            guard case let .table(entries)? = try? state.rawTableValue(for:.string(LuaString(event)),in:table),
                  (try? state.rawTableIsEmpty(entries)) == false else { continue }
            events.insert(event)
            if stopAfterFirst { break }
        }
        return events
    }

    public var hasRegisteredSurfaceHooks: Bool { !registeredSurfaceHooks(stopAfterFirst: true).isEmpty }

    /// Resolves the live hook dispatcher and active gamemode for every engine
    /// event. Neither value is cached: addons may replace hook.Call and the
    /// startup orchestrator may replace GAMEMODE between host frames.
    public func dispatchHostHook(
        named event: String,
        arguments: [LuaValue] = []
    ) throws {
        _ = try callHostHook(named: event, arguments: arguments)
    }

    func callHostHook(named event: String, arguments: [LuaValue]) throws -> [LuaValue] {
        guard !isClosed else {
            throw LuaError.runtime("cannot dispatch \(event) into a closed \(realm.rawValue) runtime")
        }
        guard case let .table(hookLibrary) = state.getGlobal("hook") else {
            throw LuaError.runtime("global hook table is unavailable for \(event)")
        }
        let call = try state.rawTableValue(for: .string("Call"), in: hookLibrary)
        switch call {
        case .luaFunction, .nativeFunction:
            break
        default:
            throw LuaError.runtime("hook.Call is \(call.typeName), expected function")
        }
        let gamemode = state.getGlobal("GAMEMODE")
        return try state.call(
            call,
            arguments: [.string(LuaString(event)), gamemode] + arguments
        )
    }

    /// Runs an engine-originated hook without allowing an addon failure to
    /// unwind the host lifecycle operation which produced the event. Source
    /// has already committed that operation by this boundary, so retrying the
    /// packet/tick would duplicate observable Lua work. The ordinary GLua
    /// error surface receives the diagnostic when it is available.
    @discardableResult
    func dispatchContainedHostHook(
        named event: String,
        arguments: [LuaValue] = []
    ) -> String? {
        state.withContainedFailure {
            do {
                try dispatchHostHook(named: event, arguments: arguments)
                return nil
            } catch {
                let message = "host hook \(event) failed: \(Self.describe(error))"
                let reporter = state.getGlobal("ErrorNoHaltWithStack")
                switch reporter {
                case .luaFunction, .nativeFunction:
                    _ = try? state.call(
                        reporter,
                        arguments: [.string(LuaString(message + "\n"))]
                    )
                default:
                    break
                }
                return message
            }
        }
    }
}
