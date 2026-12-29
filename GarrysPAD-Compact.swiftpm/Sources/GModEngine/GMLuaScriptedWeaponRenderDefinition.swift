import Foundation
import GModLua

/// Renderer-relevant fields from the inherited SWEP table or a mounted
/// native WeaponData script. Empty model strings are a no-model request;
/// this value does not validate or manufacture a Studio asset.
public struct GMLuaScriptedWeaponRenderDefinition: Sendable, Equatable {
    public let className: String
    public let viewModel: SourceEntityModelReference?
    public let worldModel: SourceEntityModelReference?
    public let viewModelFieldOfViewDegrees: Float
    public let useHands: Bool

    /// The stock camera's c_arms_animations.mdl carries sequences and bones
    /// but zero Studio body parts. Preserve the SWEP's authored model for
    /// animation while skipping mesh and hands passes for its clear view.
    public var drawableViewModel: SourceEntityModelReference? {
        if className == "gmod_camera",
           viewModel?.path.replacingOccurrences(of: "\\", with: "/").lowercased()
            == "models/weapons/c_arms_animations.mdl" {
            return nil
        }
        return viewModel
    }

    public init(
        className: String,
        viewModel: SourceEntityModelReference?,
        worldModel: SourceEntityModelReference?,
        viewModelFieldOfViewDegrees: Float,
        useHands: Bool = false
    ) {
        self.className = className
        self.viewModel = viewModel
        self.worldModel = worldModel
        self.viewModelFieldOfViewDegrees = viewModelFieldOfViewDegrees
        self.useHands = useHands
    }
}

public enum GMLuaScriptedWeaponRenderDefinitionError:
    Error,
    Sendable,
    Equatable,
    CustomStringConvertible
{
    case runtimeClosed
    case invalidClassName(String)
    case weaponsLibraryUnavailable
    case getFunctionUnavailable(actualType: String)
    case classUnavailable(String, actualType: String)
    case invalidField(className: String, field: String, actualType: String)
    case invalidModelUTF8(className: String, field: String)
    case invalidViewModelFieldOfView(className: String, value: Double)

    public var description: String {
        switch self {
        case .runtimeClosed:
            return "scripted Weapon render definition runtime is closed"
        case let .invalidClassName(className):
            return "scripted Weapon render class name is invalid: '\(className)'"
        case .weaponsLibraryUnavailable:
            return "weapons library is unavailable"
        case let .getFunctionUnavailable(actualType):
            return "weapons.Get is unavailable (got \(actualType))"
        case let .classUnavailable(className, actualType):
            return "weapons.Get('\(className)') returned \(actualType)"
        case let .invalidField(className, field, actualType):
            return "\(className).\(field) has type \(actualType)"
        case let .invalidModelUTF8(className, field):
            return "\(className).\(field) is not valid UTF-8"
        case let .invalidViewModelFieldOfView(className, value):
            return "\(className).ViewModelFOV is outside (0, 180): \(value)"
        }
    }
}

public extension GMLuaRuntime {
    /// Resolves the real inherited SWEP table in this realm. The caller must
    /// invoke this on the runtime's serialized lane, just like other Lua reads.
    func scriptedWeaponRenderDefinition(
        className: String
    ) throws -> GMLuaScriptedWeaponRenderDefinition {
        guard !isClosed else {
            throw GMLuaScriptedWeaponRenderDefinitionError.runtimeClosed
        }
        guard SourceCanonicalEntityKind.isStructurallyValidWeaponClassName(
            className
        ) else {
            throw GMLuaScriptedWeaponRenderDefinitionError.invalidClassName(
                className
            )
        }
        guard case let .table(weapons) = state.getGlobal("weapons") else {
            throw GMLuaScriptedWeaponRenderDefinitionError
                .weaponsLibraryUnavailable
        }
        let get = try state.rawTableValue(
            for: .string("Get"),
            in: weapons
        )
        switch get {
        case .luaFunction, .nativeFunction:
            break
        default:
            throw GMLuaScriptedWeaponRenderDefinitionError
                .getFunctionUnavailable(actualType: get.typeName)
        }
        let resolved = try state.call(
            get,
            arguments: [.string(LuaString(className))]
        ).first ?? .nilValue
        if case .nilValue = resolved,
           let native = try nativeWeaponRenderDefinition(className: className) {
            return native
        }
        guard case let .table(table) = resolved else {
            throw GMLuaScriptedWeaponRenderDefinitionError.classUnavailable(
                className,
                actualType: resolved.typeName
            )
        }
        return try scriptedWeaponRenderDefinition(
            className: className,
            resolvedTable: table
        )
    }
}

extension GMLuaRuntime {
    /// Source's native weapons can be in the inventory without a Lua SWEP.
    /// Resolve their authored models through the same GAME mount as selection.
    func nativeWeaponRenderDefinition(
        className: String
    ) throws -> GMLuaScriptedWeaponRenderDefinition? {
        guard let fields = try nativeWeaponData(className: className),
              let files = state.virtualFileSystem else { return nil }
        func field(_ name: String) -> String? {
            guard let entry = fields.first(where: { $0.key == name }),
                  case let .string(value) = entry.value else { return nil }
            return value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func model(_ key: String) -> String? {
            guard let value = field(key), !value.isEmpty else { return nil }
            let path = value.replacingOccurrences(of: "\\", with: "/").lowercased()
            guard path.hasPrefix("models/"), path.hasSuffix(".mdl"),
                  !path.contains("\0"), !path.split(separator: "/").contains("..") else { return nil }
            return path
        }
        let declared = model("viewmodel")
        var view = declared
        var hands = declared?.hasPrefix("models/weapons/c_") == true
        if let declared, declared.hasPrefix("models/weapons/v_") {
            // The mounted HL2 scripts name the original v_ files. Only select
            // the GMod hands variant when its full Studio triplet is mounted.
            let stem = declared.dropFirst("models/weapons/v_".count).dropLast(4)
            let isPhysgun = className == SourceCanonicalPhysgunWeaponDefinition.className &&
                declared == "models/weapons/v_physics.mdl"
            let base = isPhysgun ? "models/weapons/c_superphyscannon" : "models/weapons/c_\(stem)"
            if [".mdl", ".vvd", ".dx90.vtx"].allSatisfy({ files.fileExists(at: base + $0) }) {
                view = base + ".mdl"
                hands = true
            }
        }
        // Match the bundled weapon_base FOV when WeaponData omits the field.
        let fov = field("viewmodelfov").flatMap { Float($0) } ?? 62
        guard fov.isFinite, fov > 0, fov < 180 else {
            throw GMLuaScriptedWeaponRenderDefinitionError
                .invalidViewModelFieldOfView(className: className, value: Double(fov))
        }
        return GMLuaScriptedWeaponRenderDefinition(
            className: className,
            viewModel: view.map { SourceEntityModelReference($0) },
            worldModel: model("playermodel").map { SourceEntityModelReference($0) },
            viewModelFieldOfViewDegrees: fov,
            useHands: hands
        )
    }

    /// Shared by SERVER initialization after it has already obtained the exact
    /// `weapons.Get` result and by the public CLIENT read above.
    func scriptedWeaponRenderDefinition(
        className: String,
        resolvedTable table: LuaTable
    ) throws -> GMLuaScriptedWeaponRenderDefinition {
        let viewModel = try scriptedWeaponModelField(
            "ViewModel",
            className: className,
            table: table
        )
        let worldModel = try scriptedWeaponModelField(
            "WorldModel",
            className: className,
            table: table
        )
        let fovValue = try state.rawTableValue(
            for: .string("ViewModelFOV"),
            in: table
        )
        guard case let .number(rawFOV) = fovValue else {
            throw GMLuaScriptedWeaponRenderDefinitionError.invalidField(
                className: className,
                field: "ViewModelFOV",
                actualType: fovValue.typeName
            )
        }
        guard rawFOV.isFinite, rawFOV > 0, rawFOV < 180 else {
            throw GMLuaScriptedWeaponRenderDefinitionError
                .invalidViewModelFieldOfView(
                    className: className,
                    value: rawFOV
                )
        }
        return GMLuaScriptedWeaponRenderDefinition(
            className: className,
            viewModel: viewModel,
            worldModel: worldModel,
            viewModelFieldOfViewDegrees: Float(rawFOV),
            useHands: try state.rawTableValue(for: .string("UseHands"), in: table).isTruthy
        )
    }

    private func scriptedWeaponModelField(
        _ field: String,
        className: String,
        table: LuaTable
    ) throws -> SourceEntityModelReference? {
        let value = try state.rawTableValue(
            for: .string(LuaString(field)),
            in: table
        )
        guard case let .string(bytes) = value else {
            throw GMLuaScriptedWeaponRenderDefinitionError.invalidField(
                className: className,
                field: field,
                actualType: value.typeName
            )
        }
        guard let path = String(bytes: bytes.bytes, encoding: .utf8) else {
            throw GMLuaScriptedWeaponRenderDefinitionError.invalidModelUTF8(
                className: className,
                field: field
            )
        }
        return path.isEmpty ? nil : SourceEntityModelReference(path)
    }
}
