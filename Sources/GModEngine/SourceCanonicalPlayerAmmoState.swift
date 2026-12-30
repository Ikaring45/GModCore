import Foundation
import GModLua

/// A default or explicitly registered session-local ammo type.
struct SourceCanonicalDefaultAmmoType: Equatable, Sendable {
    let id: Int32
    let name: String
    private let customMaximum: Int32?

    init(id: Int32, name: String, customMaximum: Int32? = nil) {
        self.id = id
        self.name = name
        self.customMaximum = customMaximum
    }

    /// Player reserve amounts from the stock skill.cfg and skill1.cfg.
    /// A type without a player reserve (for example, an NPC cannon) has
    /// no default grant when the global Sandbox override is turned off.
    var maximumCarry: Int32 {
        if let customMaximum { return customMaximum }
        switch id {
        case 1: return 60   // AR2
        case 2, 8, 9: return 3
        case 3, 12: return 150
        case 4: return 225
        case 5: return 12
        case 6: return 10
        case 7, 13, 18: return 30
        case 10, 11: return 5
        case 23: return 250
        case 24: return 36
        case 25: return 125
        case 26: return 50
        case 27, 30: return 10
        case 28, 33, 34: return 5
        case 29: return 100
        case 31: return 8
        case 32: return 15
        default: return 0
        }
    }

    func reserveLimit(override: Int32) -> Int32 {
        override > 0 ? override : maximumCarry
    }
}

enum SourceCanonicalDefaultAmmoCatalog {
    static let all: [SourceCanonicalDefaultAmmoType] = [
        .init(id: 1, name: "AR2"),
        .init(id: 2, name: "AR2AltFire"),
        .init(id: 3, name: "Pistol"),
        .init(id: 4, name: "SMG1"),
        .init(id: 5, name: "357"),
        .init(id: 6, name: "XBowBolt"),
        .init(id: 7, name: "Buckshot"),
        .init(id: 8, name: "RPG_Round"),
        .init(id: 9, name: "SMG1_Grenade"),
        .init(id: 10, name: "Grenade"),
        .init(id: 11, name: "slam"),
        .init(id: 12, name: "AlyxGun"),
        .init(id: 13, name: "SniperRound"),
        .init(id: 14, name: "SniperPenetratedRound"),
        .init(id: 15, name: "Thumper"),
        .init(id: 16, name: "Gravity"),
        .init(id: 17, name: "Battery"),
        .init(id: 18, name: "GaussEnergy"),
        .init(id: 19, name: "CombineCannon"),
        .init(id: 20, name: "AirboatGun"),
        .init(id: 21, name: "StriderMinigun"),
        .init(id: 22, name: "HelicopterGun"),
        .init(id: 23, name: "9mmRound"),
        .init(id: 24, name: "357Round"),
        .init(id: 25, name: "BuckshotHL1"),
        .init(id: 26, name: "XBowBoltHL1"),
        .init(id: 27, name: "MP5_Grenade"),
        .init(id: 28, name: "RPG_Rocket"),
        .init(id: 29, name: "Uranium"),
        .init(id: 30, name: "GrenadeHL1"),
        .init(id: 31, name: "Hornet"),
        .init(id: 32, name: "Snark"),
        .init(id: 33, name: "TripMine"),
        .init(id: 34, name: "Satchel"),
        .init(id: 35, name: "12mmRound"),
        .init(id: 36, name: "StriderMinigunDirect"),
        .init(id: 37, name: "CombineHeavyCannon"),
    ]

    static func type(id: Int32) -> SourceCanonicalDefaultAmmoType? {
        all.first { $0.id == id }
    }

    static func type(name: String) -> SourceCanonicalDefaultAmmoType? {
        all.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }
}

/// The transport owns this registry for exactly one game. Shared Lua
/// files run twice, so re-registering a name must preserve the first ID.
final class SourceCanonicalAmmoCatalog: @unchecked Sendable {
    private let lock = NSLock()
    private var types = SourceCanonicalDefaultAmmoCatalog.all
    private var byName = Dictionary(uniqueKeysWithValues:
        SourceCanonicalDefaultAmmoCatalog.all.map { ($0.name.lowercased(), $0) })

    var all: [SourceCanonicalDefaultAmmoType] {
        lock.lock()
        defer { lock.unlock() }
        return types
    }

    func type(id: Int32) -> SourceCanonicalDefaultAmmoType? {
        lock.lock()
        defer { lock.unlock() }
        guard id > 0, id <= types.count else { return nil }
        return types[Int(id) - 1]
    }

    func type(name: String) -> SourceCanonicalDefaultAmmoType? {
        lock.lock()
        defer { lock.unlock() }
        return byName[name.lowercased()]
    }

    private func register(_ name: String, maximum: Int32) throws {
        guard (1...128).contains(name.utf8.count), !name.unicodeScalars.contains(where: { $0.value < 32 }) else {
            throw LuaError.runtime("game.AddAmmoType requires a nonempty ammo name of at most 128 bytes")
        }
        lock.lock()
        defer { lock.unlock() }
        let key = name.lowercased()
        guard byName[key] == nil else { return }
        guard types.count < 255 else { throw LuaError.runtime("game.AddAmmoType exceeded the ammo catalog limit") }
        let entry = SourceCanonicalDefaultAmmoType(id: Int32(types.count + 1), name: name, customMaximum: maximum)
        types.append(entry)
        byName[key] = entry
    }

    func install(into state: LuaState) throws {
        guard case let .table(game) = state.getGlobal("game") else { throw LuaError.runtime("game library missing") }
        func bind(_ name: String, _ body: @escaping LuaNativeFunction) throws {
            try state.setRawTableValue(.nativeFunction(LuaNativeFunctionBox(body, debugName: "game." + name)),
                                       for: .string(LuaString(name)), in: game)
        }
        try bind("AddAmmoType") { [weak state, self] arguments in
            guard let state, case let .table(fields)? = arguments.first,
                  case let .string(name) = try state.rawTableValue(for: .string("name"), in: fields) else {
                throw LuaError.runtime("game.AddAmmoType expected a table with a name")
            }
            let maximum: Int32
            switch try state.rawTableValue(for: .string("maxcarry"), in: fields) {
            case .nilValue:
                maximum = 9_999
            case let .number(n) where n.isFinite && n >= 0 && n <= Double(Int32.max):
                maximum = Int32(n)
            default:
                throw LuaError.runtime("game.AddAmmoType expected nonnegative maxcarry")
            }
            try register(name.utf8String, maximum: maximum)
            return []
        }
        try bind("GetAmmoID") { [self] arguments in
            guard case let .string(name)? = arguments.first else { throw LuaError.runtime("game.GetAmmoID expected a name") }
            return [.number(Double(type(name: name.utf8String)?.id ?? -1))]
        }
        try bind("GetAmmoName") { [self] arguments in
            guard case let .number(n)? = arguments.first, let id = Int32(exactly: n),
                  let entry = type(id: id) else { return [.nilValue] }
            return [.string(LuaString(entry.name))]
        }
        try bind("GetAmmoTypes") { [weak state, self] _ in
            guard let state else { return [] }
            let result = LuaTable()
            for entry in all {
                try state.setRawTableValue(.string(LuaString(entry.name)), for: .number(Double(entry.id)), in: result)
            }
            return [.table(result)]
        }
    }
}

/// Player-only reserve ammunition. Zero counts are represented by absence so
/// `RemoveAllAmmo` clears one small, ordered value while SERVER and CLIENT
/// snapshots retain identical ammo IDs, names, and counts.
public struct SourceCanonicalPlayerAmmoState: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public let typeID: Int32
        public let typeName: String
        public var count: Int32
        // Only actual registry lookups may introduce non-default IDs.
        fileprivate let registered: Bool

        init(type: SourceCanonicalDefaultAmmoType, count: Int32) {
            typeID = type.id
            typeName = type.name
            self.count = count
            registered = true
        }

        public init(typeID: Int32, typeName: String, count: Int32) {
            self.typeID = typeID
            self.typeName = typeName
            self.count = count
            registered = SourceCanonicalDefaultAmmoCatalog.type(id: typeID)?.name == typeName
        }
    }

    public private(set) var entries: [Entry]

    public init(entries: [Entry] = []) {
        self.entries = entries.sorted { $0.typeID < $1.typeID }
    }

    public static let empty = SourceCanonicalPlayerAmmoState()

    func count(for type: SourceCanonicalDefaultAmmoType) -> Int32 {
        entries.first { $0.typeID == type.id }?.count ?? 0
    }

    @discardableResult
    mutating func give(
        _ amount: Int32,
        of type: SourceCanonicalDefaultAmmoType,
        maximumCount: Int32
    ) -> Int32 {
        guard amount > 0, maximumCount > 0 else { return 0 }
        let current = count(for: type)
        guard current < maximumCount else { return 0 }
        let added = min(amount, maximumCount - current)
        guard added > 0 else { return 0 }

        if let index = entries.firstIndex(where: { $0.typeID == type.id }) {
            entries[index].count += added
        } else {
            entries.append(Entry(type: type, count: added))
            entries.sort { $0.typeID < $1.typeID }
        }
        return added
    }

    /// Removes up to `amount` rounds from one registered Source ammo type.
    /// Zero-count entries are erased so snapshots retain the same canonical
    /// compact representation used by `RemoveAllAmmo` and `GiveAmmo`.
    @discardableResult
    mutating func consume(
        _ amount: Int32,
        of type: SourceCanonicalDefaultAmmoType
    ) -> Int32 {
        guard amount > 0,
              let index = entries.firstIndex(where: {
                  $0.typeID == type.id
              }) else { return 0 }
        let removed = min(amount, entries[index].count)
        guard removed > 0 else { return 0 }
        entries[index].count -= removed
        if entries[index].count == 0 {
            entries.remove(at: index)
        }
        return removed
    }

    @discardableResult
    mutating func removeAll() -> Bool {
        guard !entries.isEmpty else { return false }
        entries.removeAll(keepingCapacity: true)
        return true
    }

    var isValid: Bool {
        var previousID: Int32 = 0
        for entry in entries {
            guard entry.typeID > previousID,
                  entry.count > 0,
                  entry.registered else { return false }
            previousID = entry.typeID
        }
        return true
    }
}
