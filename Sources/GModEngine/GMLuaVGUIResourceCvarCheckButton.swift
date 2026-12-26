import GModLua

/// Published vgui::CvarToggleCheckButton semantics. This registers the actual
/// public factory spelling, not an unverified CCvarNegateCheckButton alias.
struct GMLuaVGUIResourceCvarCheckButton {
    let name: String
    let resourceBinding: Bool
    let resourceStart: Bool

    init(control: SourceVGUIResource.Control, registry: GMLuaConVarRegistry?,
         constructor: GMLuaVGUIResourceConVarBinding?) throws {
        typealias Failure = GMLuaVGUIResourceInstance.ResourceError
        let supplied = control.value("cvar_name") ?? ""
        let fallback: String
        switch constructor {
        case let .toggle(name): fallback = name
        case .none: fallback = ""
        default: throw Failure.invalidField(control: control.name, key: "constructor convar binding")
        }
        name = supplied.isEmpty ? fallback : supplied
        guard !name.isEmpty, registry?.contains(name) == true else {
            throw Failure.invalidField(control: control.name, key: "cvar_name")
        }
        resourceBinding = !supplied.isEmpty
        resourceStart = control.value("cvar_value")?.lowercased() == "1"
    }

    func install(runtime: GMLuaRuntime, panel: LuaValue) throws {
        let configure = try runtime.executeReturningValues(Self.source,
            sourceName: "@garryspad/resource_cvar_checkbutton.lua").first ?? .nilValue
        _ = try runtime.state.call(configure, arguments: [panel, .string(LuaString(name)),
            .boolean(resourceBinding), .boolean(resourceStart)])
    }

    private static let source = """
        return function(p, name, fromResource, resourceStart)
            local cvar = assert(GetConVar(name))
            local s = p.GarrysPAD_CvarCheckState
            if not s or s.name ~= name then
                s = { name = name, start = cvar:GetBool() }
                p.GarrysPAD_CvarCheckState = s
                p:SetChecked(s.start)
            end
            -- Native ApplySettings calls the base first, then a nonempty
            -- resource cvar_name replaces the constructor binding. Its start
            -- value comes from cvar_value; Paint subsequently reconciles it.
            if fromResource then
                s.start = resourceStart
                p:SetChecked(cvar:GetBool())
            end
            function p:Reset()
                s.start = cvar:GetBool()
                self:SetChecked(s.start)
            end
            function p:HasBeenModified() return self:GetChecked() ~= s.start end
            function p:ApplyChanges()
                s.start = self:GetChecked()
                cvar:SetBool(s.start)
            end
            -- External updates are observed in Paint, as in the published
            -- template. A local click alone must not change the ConVar.
            if p.Paint ~= p.GarrysPAD_CvarCheckPaint then
                p.GarrysPAD_CvarCheckBasePaint = p.Paint
            end
            local paint = p.GarrysPAD_CvarCheckBasePaint
            p.Paint = function(self, w, h)
                local value = cvar:GetBool()
                if value ~= s.start then self:SetChecked(value); s.start = value end
                if paint then return paint(self, w, h) end
            end
            p.GarrysPAD_CvarCheckPaint = p.Paint
        end
        """
}
