import Foundation
import GModLua

/// Binary-safe GLua bindings. A script can request a tighter expansion
/// budget than the host's per-file limit, but cannot disable that limit.
enum GMLuaCompression {
    static let maximumBytes = 64 * 1024 * 1024

    static func install(into state: LuaState) throws {
        let util: LuaTable
        if case let .table(existing) = state.getGlobal("util") {
            util = existing
        } else {
            util = LuaTable()
            state.setGlobal("util", value: .table(util))
        }
        let compress = LuaNativeFunctionBox({ arguments in
            guard case let .string(input)? = arguments.first else {
                throw LuaError.runtime("bad argument #1 to 'util.Compress' (string expected)")
            }
            if input.isEmpty { return [.string("")] }
            guard input.bytes.count <= maximumBytes else { return [.nilValue] }
            var encoder = Encoder()
            return [.string(LuaString(bytes: encoder.encode(input.bytes)))]
        }, debugName: "util.Compress")
        let decompress = LuaNativeFunctionBox({ arguments in
            guard case let .string(input)? = arguments.first else {
                throw LuaError.runtime("bad argument #1 to 'util.Decompress' (string expected)")
            }
            var limit = maximumBytes
            if arguments.count > 1, case .nilValue = arguments[1] {
                // An explicit nil has the same meaning as an omitted limit.
            } else if arguments.count > 1 {
                guard case let .number(value) = arguments[1], value.isFinite, value >= 0 else {
                    throw LuaError.runtime("bad argument #2 to 'util.Decompress' (non-negative size expected)")
                }
                limit = Int(min(value, Double(maximumBytes)))
            }
            if input.isEmpty { return [.string("")] }
            guard let data = try? SourceWorkshopLZMA.decode(Data(input.bytes), limit: limit) else {
                return [.nilValue]
            }
            return [.string(LuaString(bytes: Array(data)))]
        }, debugName: "util.Decompress")
        try state.setRawTableValue(.nativeFunction(compress), for: .string("Compress"), in: util)
        try state.setRawTableValue(.nativeFunction(decompress), for: .string("Decompress"), in: util)
    }

    /// LZMA1 with lc=3, lp=0 and pb=2. Use one candidate per three-byte
    /// hash for bounded greedy parsing. Normal matches do not require a
    /// repeat-distance search, and overlap copies are legal in LZMA1.
    struct Encoder {
        private typealias Model = SourceWorkshopLZMA.Model
        private static let window = 1 << 23
        private var probability = [UInt16](repeating: 1024, count: Model.literal + 768 * 8)
        private var range = UInt32.max
        private var low: UInt64 = 0
        private var cache: UInt8 = 0
        private var pending = 1
        private var output = [UInt8]()

        private mutating func shift() {
            let word = UInt32(truncatingIfNeeded: low)
            let carry = UInt8(truncatingIfNeeded: low >> 32)
            if word < 0xff00_0000 || carry != 0 {
                output.append(cache &+ carry)
                for _ in 1..<pending { output.append(0xff &+ carry) }
                cache = UInt8(word >> 24)
                pending = 0
            }
            pending += 1
            low = UInt64(word << 8)
        }

        @inline(__always)
        private mutating func normalize() {
            if range < 0x0100_0000 {
                range <<= 8
                shift()
            }
        }

        @inline(__always)
        private mutating func bit(_ index: Int, _ value: Int) {
            let p = probability[index]
            let bound = (range >> 11) * UInt32(p)
            if value == 0 {
                range = bound
                probability[index] = p + ((2048 - p) >> 5)
            } else {
                range -= bound
                low += UInt64(bound)
                probability[index] = p - (p >> 5)
            }
            normalize()
        }

        private mutating func tree(_ base: Int, _ count: Int, _ value: Int, reverse: Bool = false) {
            var node = 1
            for step in 0..<count {
                let next = (value >> (reverse ? step : count - 1 - step)) & 1
                bit(base + node, next)
                node = node * 2 + next
            }
        }

        private mutating func literal(_ value: UInt8, previous: UInt8, prediction: UInt8?) {
            let base = Model.literal + Int(previous >> 5) * 768
            var node = 1
            var predicting = prediction != nil
            for i in (0..<8).reversed() {
                let next = Int(value >> i) & 1
                let predicted = Int((prediction ?? 0) >> i) & 1
                bit(base + node + (predicting ? (predicted + 1) * 256 : 0), next)
                if next != predicted { predicting = false }
                node = node * 2 + next
            }
        }

        private mutating func match(position: Int, state: Int, count: Int, offset: Int) {
            let pos = position & 3
            bit(Model.match + state * 16 + pos, 1)
            bit(Model.repeated + state, 0)
            bit(Model.length, count < 10 ? 0 : 1)
            if count < 10 {
                tree(Model.length + 2 + pos * 8, 3, count - 2)
            } else {
                bit(Model.length + 1, count < 18 ? 0 : 1)
                if count < 18 { tree(Model.length + 130 + pos * 8, 3, count - 10) }
                else { tree(Model.length + 258, 8, count - 18) }
            }
            let base = Model.slot + min(count - 2, 3) * 64
            if offset < 4 {
                tree(base, 6, offset)
                return
            }
            let bits = Int.bitWidth - offset.leadingZeroBitCount - 2
            let slot = (bits + 1) * 2 + ((offset >> bits) & 1)
            tree(base, 6, slot)
            if slot < 14 {
                let prefix = (2 | (slot & 1)) << bits
                tree(Model.distance + prefix - slot - 1, bits, offset, reverse: true)
            } else {
                for i in (4..<bits).reversed() {
                    range >>= 1
                    if (offset >> i) & 1 != 0 { low += UInt64(range) }
                    normalize()
                }
                tree(Model.align, 4, offset, reverse: true)
            }
        }

        mutating func encode(_ input: [UInt8]) -> [UInt8] {
            output = [0x5d]
            withUnsafeBytes(of: UInt32(Self.window).littleEndian) { output.append(contentsOf: $0) }
            withUnsafeBytes(of: UInt64(input.count).littleEndian) { output.append(contentsOf: $0) }
            var positions = [Int32](repeating: -1, count: 65536)
            var i = 0, state = 0, distance = 1
            while i < input.count {
                var length = 0
                if input.count - i >= 3 {
                    let key = (Int(input[i]) << 16) | (Int(input[i + 1]) << 8) | Int(input[i + 2])
                    let slot = ((key * 0x1e35_a7bd) >> 16) & 0xffff
                    let candidate = Int(positions[slot])
                    positions[slot] = Int32(i)
                    if candidate >= 0 && i - candidate <= Self.window {
                        let maximum = min(input.count - i, 273)
                        while length < maximum && input[candidate + length] == input[i + length] {
                            length += 1
                        }
                        if length >= 3 { distance = i - candidate }
                    }
                }
                if length >= 3 {
                    match(position: i, state: state, count: length, offset: distance - 1)
                    state = state < 7 ? 7 : 10
                    i += length
                } else {
                    bit(Model.match + state * 16 + (i & 3), 0)
                    literal(input[i], previous: i == 0 ? 0 : input[i - 1],
                            prediction: state < 7 ? nil : input[i - distance])
                    state = state < 4 ? 0 : (state < 10 ? state - 3 : state - 6)
                    i += 1
                }
            }
            // LZMA-alone with a declared size uses the range coder's
            // final bytes alone. A second terminator breaks liblzma readers.
            for _ in 0..<5 { shift() }
            return output
        }
    }
}
