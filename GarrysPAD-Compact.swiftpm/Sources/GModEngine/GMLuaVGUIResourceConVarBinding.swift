/// Explicit constructor arguments supplied by a native page host, never a
/// guessed name inferred from a translated label or a fabricated ConVar.
public enum GMLuaVGUIResourceConVarBinding: Equatable, Sendable {
    case toggle(name: String)
    case slider(name: String, minimum: Double, maximum: Double, allowsOutOfRange: Bool)
}

extension SourceVGUIResource.Control {
    var isResourceCheckButton: Bool {
        ["checkbutton", "cvartogglecheckbutton"].contains(controlName?.lowercased() ?? "")
    }
}
