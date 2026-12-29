import Foundation

/// VTEX's 2D normaltodudv path for a missing displacement map. The caller
/// selects the frame and supplies mip zero of the matching normal texture.
/// Never replace an authored DuDv or a different material's asset.
public enum SourceDuDv {
    public static func matches(normal: String, duDv: String) -> Bool {
        func stem(_ name: String, suffix: String) -> Substring? {
            var path = name.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\\", with: "/").lowercased()[...]
            if path.hasPrefix("materials/") { path = path.dropFirst("materials/".count) }
            if path.hasSuffix(".vtf") { path = path.dropLast(4) }
            guard path.hasSuffix(suffix) else { return nil }
            let base = path.dropLast(suffix.count)
            guard !base.isEmpty, base.split(separator: "/", omittingEmptySubsequences: false)
                .allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
            return base
        }
        guard let key = stem(normal, suffix: "_normal") else { return false }
        return key == stem(duDv, suffix: "_dudv")
    }

    /// ImageLoader::ConvertNormalMapRGBA8888ToDUDVMapUV88 writes two
    /// signed chars. The subtraction is 127, including 255 -> 0x80.
    public static func encodeUV88(
        _ normal: SourceVTFDecodedImage,
        allocationLimits: SourceVTFAllocationLimits = .default
    ) throws -> Data {
        try validate(normal, mipCount: 1, limits: allocationLimits)
        let count = normal.width * normal.height
        var packed = Data(count: count * 2)
        packed.withUnsafeMutableBytes { output in
            normal.rgbaBytes.withUnsafeBytes { input in
                let dst = output.bindMemory(to: UInt8.self)
                let src = input.bindMemory(to: UInt8.self)
                for i in 0..<count {
                    dst[2*i] = src[4*i] &- 127
                    dst[2*i+1] = src[4*i+1] &- 127
                }
            }
        }
        return packed
    }

    /// Returns the same biased RG transport as a resident signed UV88 map.
    /// VTEX generates its own displacement mips before packing UV88. Using
    /// the normal texture's smaller mips would renormalize and erase decay.
    public static func generate(
        from normal: SourceVTFDecodedImage, mipCount: Int = 1,
        clampS: Bool = false, clampT: Bool = false,
        allocationLimits: SourceVTFAllocationLimits = .default
    ) throws -> [SourceVTFDecodedImage] {
        try validate(normal, mipCount: mipCount, limits: allocationLimits)
        var result = [SourceVTFDecodedImage]()
        var sources = [SourceVTFDecodedImage?](repeating: nil, count: 4)
        for level in 0..<mipCount {
            let image: SourceVTFDecodedImage
            if level == 0 {
                image = normal
            } else {
                // CVTFTexture::GenerateMipmaps limits the filter ratio to 16.
                let source = sources[level % 4] ?? normal
                image = resample(source, width: max(1, normal.width >> level),
                                 height: max(1, normal.height >> level),
                                 level: level, clampS: clampS, clampT: clampT)
            }
            if level + 4 < mipCount { sources[level % 4] = image }
            let encoded = try encodeUV88(image, allocationLimits: allocationLimits)
            result.append(try SourceWaterDuDvTextureDecoder.decodeUV88(
                data: encoded, width: image.width, height: image.height,
                allocationLimits: allocationLimits))
        }
        return result
    }

    private static func validate(
        _ image: SourceVTFDecodedImage, mipCount: Int, limits: SourceVTFAllocationLimits
    ) throws {
        let w = image.width, h = image.height
        guard w > 0, h > 0, mipCount <= 1 || (w.nonzeroBitCount == 1 && h.nonzeroBitCount == 1) else {
            throw SourceVTFError.invalidDimensions(width: w, height: h, depth: 1)
        }
        let maximum = Int.bitWidth - max(w, h).leadingZeroBitCount
        guard mipCount > 0, mipCount <= maximum else {
            throw SourceVTFError.invalidMipCount(mipCount, maximum: maximum)
        }
        var bytes = 0
        for level in 0..<mipCount {
            let (count, overflow) = max(1, w >> level).multipliedReportingOverflow(by: max(1, h >> level))
            guard !overflow, count <= (Int.max - bytes) / 4 else {
                throw SourceVTFError.arithmeticOverflow("DuDv mip bytes")
            }
            guard count <= limits.maximumPixelCount else {
                throw SourceVTFError.allocationLimitExceeded(
                    context: "DuDv pixel count", limit: limits.maximumPixelCount, actual: count)
            }
            guard count * 2 <= limits.maximumEncodedBytes else {
                throw SourceVTFError.allocationLimitExceeded(
                    context: "DuDv encoded bytes", limit: limits.maximumEncodedBytes, actual: count * 2)
            }
            bytes += count * 4
        }
        guard bytes <= limits.maximumDecodedBytes else {
            throw SourceVTFError.allocationLimitExceeded(
                context: "DuDv mip bytes", limit: limits.maximumDecodedBytes, actual: bytes)
        }
        guard image.rgbaBytes.count == w * h * 4 else {
            throw SourceWaterDuDvDecodeError.invalidEncodedByteCount(
                expected: w * h * 4, actual: image.rgbaBytes.count)
        }
    }

    /// ImageLoader::GenerateNiceFilter. This is a radial 2D sinc window,
    /// accumulated in scanline order, with the origin at a texel center.
    private static func weights(_ sx: Int, _ sy: Int) -> [Float] {
        var values = [Float](repeating: 0, count: 36 * sx * sy)
        var total: Float = 0
        for y in 0..<(6 * sy) {
            let dy = (Float(y) + 0.5) / Float(sy) - 3
            for x in 0..<(6 * sx) {
                let dx = (Float(x) + 0.5) / Float(sx) - 3
                let distance = (dx * dx + dy * dy).squareRoot()
                guard distance <= 3 else { continue }
                let t = Float(Double.pi * Double(distance))
                let weight = t == 0 ? 1 : (sin(t) / t) * (3 * sin(t / 3) / t)
                values[y * 6 * sx + x] = weight
                total += weight
            }
        }
        let scale: Float = total == 0 ? 1 : 1 / total
        return values.map { $0 * scale }
    }

    private static func resample(
        _ source: SourceVTFDecodedImage, width: Int, height: Int, level: Int,
        clampS: Bool, clampT: Bool
    ) -> SourceVTFDecodedImage {
        let sw = source.width, sh = source.height
        let sx = sw / width, sy = sh / height
        let kernel = weights(sx, sy)
        let startX = sx / 2 - 3 * sx, startY = sy / 2 - 3 * sy
        let decay = 1 / Float(1 << level)
        var pixels = Data(count: 4 * width * height)
        pixels.withUnsafeMutableBytes { output in
            source.rgbaBytes.withUnsafeBytes { input in
                let src = input.bindMemory(to: UInt8.self), dst = output.bindMemory(to: UInt8.self)
                for y in 0..<height {
                    for x in 0..<width {
                        var u: Float = 0, v: Float = 0
                        for j in 0..<(6 * sy) {
                            let yy = y * sy + startY + j
                            let row = sw * (clampT ? min(sh-1, max(0, yy)) : yy & (sh-1))
                            for i in 0..<(6 * sx) {
                                let factor = kernel[j * (6 * sx) + i]
                                if factor == 0 { continue }
                                let xx = x * sx + startX + i
                                let p = 4 * (row + (clampS ? min(sw-1, max(0, xx)) : xx & (sw-1)))
                                u += factor * Float(src[p])
                                v += factor * Float(src[p+1])
                            }
                        }
                        // RESAMPLE_NORMALMAP uses linear bytes and a goal of
                        // 127. Only R and G survive the final UV88 packing.
                        let p = 4 * (y * width + x)
                        dst[p] = UInt8(clamping: Int((127 + decay * (u - 127)) + 0.5))
                        dst[p+1] = UInt8(clamping: Int((127 + decay * (v - 127)) + 0.5))
                    }
                }
            }
        }
        return .init(width: width, height: height, rgbaBytes: pixels)
    }
}
