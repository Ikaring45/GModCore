import Foundation

/// Optional, original short effects. The app checks mounted content before
/// requesting PCM data here and caches decoded voices on its gameplay bus.
public enum GModConstraintSound {
    public static let rope = "garryspad/constraint_rope_snap.wav"
    public static let weld = "garryspad/constraint_weld_break.wav"

    public static func fallbackWAV(
        for logicalPath: String, maximumByteCount: UInt64
    ) -> Data? {
        let isRope: Bool
        switch logicalPath.lowercased() {
        case "sound/" + rope: isRope = true
        case "sound/" + weld: isRope = false
        default: return nil
        }
        let rate = 44_100
        let samples = isRope ? rate / 4 : rate / 2
        let bytes = samples * 2
        guard UInt64(bytes + 44) <= maximumByteCount else { return nil }
        var data = Data(capacity: bytes + 44)
        func word<T: FixedWidthInteger>(_ value: T) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: "RIFF".utf8)
        word(UInt32(bytes + 36))
        data.append(contentsOf: "WAVEfmt ".utf8)
        word(UInt32(16))
        word(UInt16(1))
        word(UInt16(1))
        word(UInt32(rate))
        word(UInt32(rate * 2))
        word(UInt16(2))
        word(UInt16(16))
        data.append(contentsOf: "data".utf8)
        word(UInt32(bytes))
        var seed: UInt32 = isRope ? 0x5413 : 0x31ab
        var filtered = 0.0
        let tau = 2 * Double.pi
        for n in 0..<samples {
            let t = Double(n) / Double(rate)
            seed = 1_664_525 &* seed &+ 1_013_904_223
            let noise = Double(seed) / Double(UInt32.max) * 2 - 1
            filtered += 0.41 * (noise - filtered)
            let sample: Double
            if isRope {
                // Fraying fibres followed by a sharp snap and a rapidly
                // decaying downward recoil.
                let snap = max(0, t - 0.018)
                let crack = t < 0.018 ? 0.22 * t / 0.018 : 0.93 * exp(-145 * snap)
                let recoil = sin(tau * (138 * snap + 3.2 * (1 - exp(-95 * snap))))
                sample = crack * filtered + 0.42 * exp(-35 * snap) * recoil
            } else {
                // A tearing transient excites three inharmonic metal modes.
                let tear = 0.64 * (noise - filtered) * exp(-83 * t)
                let low = 0.33 * sin(tau * 428 * t) * exp(-21 * t)
                let high = 0.24 * sin(tau * 1367 * t) * exp(-13 * t)
                let edge = 0.13 * sin(tau * 2983 * t) * exp(-31 * t)
                sample = tear + low + high + edge
            }
            let envelope = min(1, Double(n) / 30, Double(samples - n - 1) / 120)
            word(Int16(clamping: Int(sample * envelope * 27_000)))
        }
        return data
    }
}
