import Foundation

/// LZMA-alone streams used by older Workshop .gma files. The stream carries
/// no checksum. The caller still has to validate the GMAD index and CRCs.
public enum SourceWorkshopLZMA {
    public enum Failure: Error, Equatable {
        case invalidHeader, truncated, invalidStream, invalidDistance, sizeMismatch, limit
    }

    public static func decode(_ data: Data, limit: Int) throws -> Data {
        guard limit >= 0 else { throw Failure.limit }
        return try data.withUnsafeBytes { (input: UnsafeRawBufferPointer) -> Data in
            guard input.count >= 18 else { throw Failure.truncated }
            let properties = Int(input[0])
            guard properties < 9 * 5 * 5, input[13] == 0 else { throw Failure.invalidHeader }
            let dictionary = UInt32(littleEndian: input.loadUnaligned(fromByteOffset: 1, as: UInt32.self))
            let size = UInt64(littleEndian: input.loadUnaligned(fromByteOffset: 5, as: UInt64.self))
            let unknown = size == UInt64.max
            guard unknown || size <= UInt64(limit) else { throw Failure.limit }
            var decoder = Decoder(input: input, properties: properties,
                                  dictionary: max(4096, Int(clamping: dictionary)))
            return try decoder.run(maximum: unknown ? limit : Int(size), unknown: unknown)
        }
    }

    /// Source BSP uses a 17-byte Valve envelope instead of LZMA-alone.
    /// Share the range decoder directly, without copying the compressed
    /// payload or accepting the Workshop-only footer as part of a map.
    static func decodeValveLump(_ data: Data, declaredSize: UInt32, limit: Int) throws -> Data {
        guard declaredSize > 0, Int(declaredSize) <= limit else { throw Failure.limit }
        return try data.withUnsafeBytes { (input: UnsafeRawBufferPointer) -> Data in
            guard input.count >= 22 else { throw Failure.truncated }
            func word(_ offset: Int) -> UInt32 {
                UInt32(littleEndian: input.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
            }
            guard word(0) == 0x414D_5A4C, word(4) == declaredSize,
                  Int(word(8)) == input.count - 17, input[12] < 9 * 5 * 5,
                  input[17] == 0 else { throw Failure.invalidHeader }
            var decoder = Decoder(input: input, properties: Int(input[12]),
                                  dictionary: max(4096, Int(clamping: word(13))),
                                  streamOffset: 17)
            return try decoder.run(maximum: Int(declaredSize), unknown: false, allowWorkshopFooter: false)
        }
    }

    /// Offsets in a flat array of 11-bit adaptive probabilities. The state
    /// and position tables reserve 12 states and 16 positions respectively.
    enum Model {
        static let match = 0
        static let repeated = match + 12 * 16
        static let group0 = repeated + 12
        static let group1 = group0 + 12
        static let group2 = group1 + 12
        static let shortRepeat = group2 + 12
        static let slot = shortRepeat + 12 * 16
        static let distance = slot + 4 * 64
        static let align = distance + 114
        static let length = align + 16
        static let repeatLength = length + 514
        static let literal = repeatLength + 514
    }

    private struct Decoder {
        let input: UnsafeRawBufferPointer
        let dictionary: Int
        let lc, literalMask, positionMask: Int
        var probabilities: [UInt16]
        var position: Int
        var range = UInt32.max
        var code: UInt32

        init(input: UnsafeRawBufferPointer, properties: Int, dictionary: Int, streamOffset: Int = 13) {
            self.input = input
            position = streamOffset + 5
            self.dictionary = dictionary
            lc = properties % 9
            let lp = (properties / 9) % 5
            literalMask = (1 << lp) - 1
            positionMask = (1 << (properties / 45)) - 1
            // Even the largest legal property byte allocates at most 6.1 MiB.
            probabilities = Array(repeating: 1024, count: Model.literal + (768 << (lc + lp)))
            code = UInt32(bigEndian: input.loadUnaligned(fromByteOffset: streamOffset + 1, as: UInt32.self))
        }

        @inline(__always)
        mutating func normalize() throws {
            if range < 0x01000000 {
                guard position < input.count else { throw Failure.truncated }
                range <<= 8
                code = (code << 8) | UInt32(input[position])
                position += 1
            }
            guard code < range else { throw Failure.invalidStream }
        }

        @inline(__always)
        mutating func bit(_ index: Int) throws -> Int {
            let probability = probabilities[index]
            let bound = (range >> 11) * UInt32(probability)
            let result: Int
            if code < bound {
                range = bound
                probabilities[index] = probability + ((2048 - probability) >> 5)
                result = 0
            } else {
                range -= bound
                code -= bound
                probabilities[index] = probability - (probability >> 5)
                result = 1
            }
            try normalize()
            return result
        }

        mutating func tree(_ base: Int, _ count: Int, reverse: Bool = false) throws -> Int {
            var node = 1
            var result = 0
            for i in 0..<count {
                let next = try bit(base + node)
                node = (node << 1) | next
                if reverse { result |= next << i }
            }
            return reverse ? result : node - (1 << count)
        }

        mutating func length(_ base: Int, _ state: Int) throws -> Int {
            if try bit(base) == 0 { return try 2 + tree(base + 2 + state * 8, 3) }
            if try bit(base + 1) == 0 { return try 10 + tree(base + 130 + state * 8, 3) }
            return try 18 + tree(base + 258, 8)
        }

        mutating func distance(length: Int) throws -> Int {
            let slot = try tree(Model.slot + min(length - 2, 3) * 64, 6)
            if slot < 4 { return slot }
            let count = (slot >> 1) - 1
            let prefix = (2 | (slot & 1)) << count
            if slot < 14 {
                return try prefix + tree(Model.distance + prefix - slot - 1, count, reverse: true)
            }
            var direct = 0
            for _ in 0..<(count - 4) {
                range >>= 1
                direct <<= 1
                if code >= range {
                    code -= range
                    direct |= 1
                }
                try normalize()
            }
            return try prefix + (direct << 4) + tree(Model.align, 4, reverse: true)
        }

        mutating func literal(count: Int, previous: UInt8, match: UInt8?) throws -> UInt8 {
            let context = ((count & literalMask) << lc) | (Int(previous) >> (8 - lc))
            let base = Model.literal + context * 768
            var node = 1
            if let match {
                var prediction = Int(match)
                while node < 256 {
                    let expected = (prediction >> 7) & 1
                    prediction <<= 1
                    let decoded = try bit(base + (1 + expected) * 256 + node)
                    node = (node << 1) | decoded
                    if expected != decoded { break }
                }
            }
            while node < 256 {
                let decoded = try bit(base + node)
                node = (node << 1) | decoded
            }
            return UInt8(truncatingIfNeeded: node)
        }

        /// Steam legacy files append the raw byte count and a little-endian
        /// footer. Inspect only after the range stream has terminated so a
        /// coincidental suffix in compressed data is never stripped.
        func validEnd(_ count: Int, allowWorkshopFooter: Bool) -> Bool {
            if position == input.count { return true }
            guard allowWorkshopFooter, input.count - position == 8 else { return false }
            let size = UInt32(littleEndian: input.loadUnaligned(fromByteOffset: position, as: UInt32.self))
            let magic = UInt32(littleEndian: input.loadUnaligned(fromByteOffset: position + 4, as: UInt32.self))
            return magic == 0xbeef_cace && size == count
        }

        mutating func run(maximum: Int, unknown: Bool, allowWorkshopFooter: Bool = true) throws -> Data {
            guard code < range else { throw Failure.invalidStream }
            var output = Data()
            output.reserveCapacity(min(maximum, 1 << 20))
            var state = 0
            var d0 = 1, d1 = 1, d2 = 1, d3 = 1
            while true {
                // Known-size streams can legitimately finish without an end marker.
                if !unknown && output.count == maximum && code == 0 && validEnd(output.count, allowWorkshopFooter: allowWorkshopFooter) {
                    return output
                }
                let pos = output.count & positionMask
                let context = state * 16 + pos
                if try bit(Model.match + context) == 0 {
                    guard output.count < maximum else { throw unknown ? Failure.limit : Failure.sizeMismatch }
                    let byte = try literal(count: output.count, previous: output.last ?? 0,
                                           match: state < 7 ? nil : output[output.count - d0])
                    output.append(byte)
                    state = state < 4 ? 0 : (state < 10 ? state - 3 : state - 6)
                    continue
                }

                let count: Int
                if try bit(Model.repeated + state) == 0 {
                    count = try length(Model.length, pos)
                    let encoded = try distance(length: count)
                    if encoded == 0xffff_ffff {
                        guard unknown || output.count == maximum else { throw Failure.sizeMismatch }
                        guard count == 2, validEnd(output.count, allowWorkshopFooter: allowWorkshopFooter), code == 0 else { throw Failure.invalidStream }
                        return output
                    }
                    (d3, d2, d1, d0) = (d2, d1, d0, encoded + 1)
                    state = state < 7 ? 7 : 10
                } else {
                    var short = false
                    if try bit(Model.group0 + state) == 0 {
                        short = try bit(Model.shortRepeat + context) == 0
                    } else if try bit(Model.group1 + state) == 0 {
                        swap(&d0, &d1)
                    } else if try bit(Model.group2 + state) == 0 {
                        (d2, d1, d0) = (d1, d0, d2)
                    } else {
                        (d3, d2, d1, d0) = (d2, d1, d0, d3)
                    }
                    count = short ? 1 : try length(Model.repeatLength, pos)
                    state = state < 7 ? (short ? 9 : 8) : 11
                }

                guard d0 <= output.count, d0 <= dictionary else { throw Failure.invalidDistance }
                guard count <= maximum - output.count else { throw unknown ? Failure.limit : Failure.sizeMismatch }
                // LZ matches may overlap. Each copied byte is immediately
                // available to the following byte in the same match.
                for _ in 0..<count {
                    let byte = output[output.count - d0]
                    output.append(byte)
                }
            }
        }
    }
}
