import Metal
import Foundation

/// The same implementation is linked into the macOS pixel readback test.
/// All successive frames use one ordered command queue. Adaptation stays
/// on the GPU and the CPU never waits for the previous frame's histogram.
final class GModMetalPostProcess {
    struct Result {
        let exposure: MTLBuffer
        let bloom: MTLTexture
    }

    // First two PS constants from floatcombine.cpp. Bloom amount is
    // supplied by the exposure pass so c0.z is overwritten in the fragment.
    struct FloatCombine {
        var c0 = SIMD4<Float>(1,0,0,0)
        var c1 = SIMD4<Float>(2,1,4,0)

        func bind(to encoder: MTLRenderCommandEncoder) {
            var constants = self
            encoder.setFragmentBytes(&constants, length: MemoryLayout<Self>.stride, index: 4)
        }
    }

    private let meter, downsample, blur: MTLComputePipelineState
    private var state: MTLBuffer?
    private var map: String?
    private var lastTime: Float = 0
    private var bloomAmount: Float = 1
    private var pair: (MTLTexture, MTLTexture)?

    init?(device: MTLDevice, library: MTLLibrary) {
        func pipeline(_ name: String) -> MTLComputePipelineState? {
            guard let fn = library.makeFunction(name: name) else { return nil }
            return try? device.makeComputePipelineState(function: fn)
        }
        guard let m = pipeline("padExposureMeter"), m.maxTotalThreadsPerThreadgroup >= 128,
              let d = pipeline("padBloomDownsample"), let b = pipeline("padBloomBlur") else { return nil }
        meter = m
        downsample = d
        blur = b
    }

    func reset() {
        state = nil
        pair = nil
        map = nil
    }

    private func targets(_ device: MTLDevice, _ source: MTLTexture) -> (MTLTexture, MTLTexture)? {
        let w = max(1, source.width / 4), h = max(1, source.height / 4)
        if let pair, pair.0.width == w, pair.0.height == h { return pair }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
        desc.storageMode = .private
        desc.usage = [.shaderRead, .shaderWrite]
        guard let a = device.makeTexture(descriptor: desc), let b = device.makeTexture(descriptor: desc)
        else { return nil }
        pair = (a,b)
        return pair
    }

    func encode(_ command: MTLCommandBuffer, source: MTLTexture, mapID: String,
                time: Float, limits: SIMD4<Float>, fixed: Float = 0,
                bloomRate: Float = 0.05) -> Result? {
        guard time.isFinite else { return nil }
        if mapID != map || time < lastTime {
            // PADExposureState stores the current float4, ten past targets
            // and their count in a 16-byte aligned allocation.
            var initial = SIMD16<Float>(repeating: 0)
            initial[0] = 1
            state = command.device.makeBuffer(bytes: &initial, length: MemoryLayout<SIMD16<Float>>.stride,
                                              options: .storageModeShared)
            bloomAmount = 1
            lastTime = time
            map = mapID
        }
        guard let state else { return nil }
        // viewpostprocess updates mat_bloomamount_rate per rendered frame.
        let nextBloom = limits.w * bloomRate + (1 - bloomRate) * bloomAmount
        let bloom = nextBloom > 0 ? targets(command.device, source) : nil
        var parameters = limits
        parameters.w = bloom == nil ? 0 : nextBloom
        var clock = SIMD2<Float>(max(0, time - lastTime), fixed)
        guard let meterPass = command.makeComputeCommandEncoder() else { return nil }
        meterPass.label = "HDR exposure"
        meterPass.setComputePipelineState(meter)
        meterPass.setTexture(source, index: 0)
        meterPass.setBuffer(state, offset: 0, index: 0)
        meterPass.setBytes(&parameters, length: MemoryLayout<SIMD4<Float>>.stride, index: 1)
        meterPass.setBytes(&clock, length: MemoryLayout<SIMD2<Float>>.stride, index: 2)
        meterPass.dispatchThreadgroups(MTLSize(width: 1, height: 1, depth: 1),
                                       threadsPerThreadgroup: MTLSize(width: 128, height: 1, depth: 1))
        meterPass.endEncoding()
        lastTime = time
        bloomAmount = nextBloom

        if let (a,b) = bloom {
            func filter(_ pipeline: MTLComputePipelineState, _ input: MTLTexture,
                        _ output: MTLTexture, _ axis: SIMD2<Float>? = nil) -> Bool {
                guard let pass = command.makeComputeCommandEncoder() else { return false }
                pass.label = axis == nil ? "Bloom downsample" : "Bloom blur"
                pass.setComputePipelineState(pipeline)
                pass.setTexture(input, index: 0)
                pass.setTexture(output, index: 1)
                if var axis { pass.setBytes(&axis, length: MemoryLayout<SIMD2<Float>>.stride, index: 0) }
                pass.dispatchThreadgroups(MTLSize(width: (output.width+7)/8, height: (output.height+7)/8, depth: 1),
                                          threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
                pass.endEncoding()
                return true
            }
            // BlurFilterY.cpp uses the source width for dY
            // as well. The difference is visible on a non-square target.
            let texel = 1 / Float(a.width)
            guard filter(downsample, source, a),
                  filter(blur, a, b, SIMD2(texel, 0)),
                  filter(blur, b, a, SIMD2(0, texel)) else { return nil }
        }
        return Result(exposure: state, bloom: bloom?.0 ?? source)
    }
}
