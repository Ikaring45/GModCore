import Darwin
import Foundation
import Metal

/// Compiles the exact shader extracted from `GModMetalView` and creates
/// representative production render pipelines. Exit 78 means the CI host exposes
/// no Metal device; all other Metal failures are hard validation failures.
@main
enum MetalPipelineSmoke {
    static func main() {
        do {
            guard CommandLine.arguments.count == 2 else {
                throw SmokeError.invalidArguments
            }
            let shaderSource = try String(
                contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]),
                encoding: .utf8
            )

            guard let device = MTLCreateSystemDefaultDevice() else {
                writeStandardError("GMOD_METAL_DEVICE_UNAVAILABLE\n")
                Darwin.exit(78)
            }
            guard let commandQueue = device.makeCommandQueue() else {
                throw SmokeError.commandQueueCreationFailed
            }


            let library = try device.makeLibrary(source: shaderSource, options: nil)
            try checkWaterPixels(device: device, queue: commandQueue, library: library)
            let worldVertex = try function(named: "worldVertexMain", in: library)
            let dynamicEntityVertex = try function(
                named: "dynamicEntityVertexMain",
                in: library
            )
            let sandboxVertex = try function(named: "padSandboxVertex", in: library)
            let sandboxFragment = try function(named: "padSandboxFragment", in: library)
            let luaVertex = try function(named: "padLuaVertex", in: library)
            let luaFragment = try function(named: "padLuaFragment", in: library)
            for name in ["padLuaCopy", "padLuaDepth"] {
                _ = try device.makeComputePipelineState(function: function(named: name, in: library))
            }
            for format in [MTLPixelFormat.depth32Float, .depth32Float_stencil8] {
                let transfer = MTLRenderPipelineDescriptor()
                transfer.vertexFunction = try function(named: "padLuaDepthVertex", in: library)
                transfer.fragmentFunction = try function(named: "padLuaDepthFragment", in: library)
                transfer.depthAttachmentPixelFormat = format
                if format == .depth32Float_stencil8 { transfer.stencilAttachmentPixelFormat = format }
                _ = try device.makeRenderPipelineState(descriptor:transfer)
            }
            for stencil in [MTLPixelFormat.invalid, .depth32Float_stencil8] {
                for blend in [BlendMode.straightAlpha, .straightAdditive] {
                    try makePipeline(device:device, vertex:luaVertex, fragment:luaFragment,
                                     blendMode:blend, colorPixelFormat:.rgba16Float, stencilPixelFormat:stencil)
                }
            }
            let worldFragment = try function(named: "worldFragmentMain", in: library)
            let worldTextured = try function(
                named: "worldTexturedFragmentMain",
                in: library
            )
            let dynamicEntityTextured = try function(
                named: "dynamicEntityTexturedFragmentMain",
                in: library
            )
            let dynamicEntityColor = try function(
                named: "dynamicEntityColorFragmentMain",
                in: library
            )
            let worldLightmapped = try function(
                named: "worldLightmappedFragmentMain",
                in: library
            )
            let worldTexturedLightmapped = try function(
                named: "worldTexturedLightmappedFragmentMain",
                in: library
            )
            let worldMissingMaterial = try function(
                named: "worldMissingMaterialFragmentMain",
                in: library
            )
            let dynamicEntityMissingMaterial = try function(
                named: "dynamicEntityMissingMaterialFragmentMain",
                in: library
            )
            let worldSkybox = try function(
                named: "worldSkyboxFragmentMain",
                in: library
            )
            let worldSunSpriteVertex = try function(
                named: "worldSunSpriteVertexMain",
                in: library
            )
            let worldSunSprite = try function(
                named: "worldSunSpriteFragmentMain",
                in: library
            )
            let worldWaterSolid = try function(
                named: "worldWaterSolidFragmentMain",
                in: library
            )
            let worldWaterNormal = try function(
                named: "worldWaterNormalFragmentMain",
                in: library
            )
            let worldWaterCompositeSolid = try function(
                named: "worldWaterCompositeSolidFragmentMain",
                in: library
            )
            let worldWaterCompositeNormal = try function(
                named: "worldWaterCompositeNormalFragmentMain",
                in: library
            )
            let worldSceneCopyVertex = try function(
                named: "worldSceneCopyVertexMain",
                in: library
            )
            let worldSceneCopy = try function(
                named: "worldSceneCopyFragmentMain",
                in: library
            )
            let surfaceVertex = try function(named: "surfaceVertexMain", in: library)
            let surfaceSolid = try function(
                named: "surfaceSolidFragmentMain",
                in: library
            )
            let surfaceTextured = try function(
                named: "surfaceTexturedFragmentMain",
                in: library
            )

            try makePipeline(
                device: device,
                vertex: worldVertex,
                fragment: worldFragment,
                blendMode: .none
            )
            try makePipeline(
                device: device,
                vertex: worldVertex,
                fragment: worldTextured,
                blendMode: .none
            )
            try makePipeline(
                device: device,
                vertex: worldVertex,
                fragment: worldLightmapped,
                blendMode: .none
            )
            try makePipeline(
                device: device,
                vertex: worldVertex,
                fragment: worldTexturedLightmapped,
                blendMode: .none
            )
            try makePipeline(
                device: device,
                vertex: worldVertex,
                fragment: worldMissingMaterial,
                blendMode: .none
            )
            try makePipeline(
                device: device,
                vertex: dynamicEntityVertex,
                fragment: dynamicEntityTextured,
                blendMode: .none
            )
            try makePipeline(
                device: device,
                vertex: dynamicEntityVertex,
                fragment: dynamicEntityMissingMaterial,
                blendMode: .none
            )
            // Props and tool beams share the linear scene target. Match
            // GModMetalWorldColorSpaceContract.scenePixelFormat for both.
            for blendMode in [BlendMode.none, .straightAdditive] {
                try makePipeline(
                    device: device,
                    vertex: sandboxVertex,
                    fragment: sandboxFragment,
                    blendMode: blendMode,
                    colorPixelFormat: .rgba16Float
                )
            }
            for blendMode in [BlendMode.straightAlpha, .straightAdditive] {
                try makePipeline(
                    device: device,
                    vertex: dynamicEntityVertex,
                    fragment: dynamicEntityTextured,
                    blendMode: blendMode
                )
                try makePipeline(
                    device: device,
                    vertex: dynamicEntityVertex,
                    fragment: dynamicEntityMissingMaterial,
                    blendMode: blendMode
                )
            }
            try makePipeline(
                device: device,
                vertex: dynamicEntityVertex,
                fragment: dynamicEntityColor,
                blendMode: .straightAlpha
            )
            try makePipeline(
                device: device,
                vertex: worldVertex,
                fragment: worldSkybox,
                blendMode: .none
            )
            try makePipeline(
                device: device,
                vertex: worldSunSpriteVertex,
                fragment: worldSunSprite,
                blendMode: .additive
            )
            try makePipeline(
                device: device,
                vertex: worldVertex,
                fragment: worldWaterSolid,
                blendMode: .premultiplied
            )
            try makePipeline(
                device: device,
                vertex: worldVertex,
                fragment: worldWaterNormal,
                blendMode: .premultiplied
            )
            try makePipeline(
                device: device,
                vertex: worldVertex,
                fragment: worldWaterCompositeSolid,
                blendMode: .premultiplied
            )
            try makePipeline(
                device: device,
                vertex: worldVertex,
                fragment: worldWaterCompositeNormal,
                blendMode: .premultiplied
            )
            try makePipeline(
                device: device,
                vertex: worldSceneCopyVertex,
                fragment: worldSceneCopy,
                blendMode: .none
            )
            try makePipeline(
                device: device,
                vertex: surfaceVertex,
                fragment: surfaceSolid,
                blendMode: .premultiplied
            )
            try makePipeline(
                device: device,
                vertex: surfaceVertex,
                fragment: surfaceTextured,
                blendMode: .premultiplied
            )

            print(
                "Runtime Metal library and twenty-three render pipelines passed on "
                    + device.name
            )
        } catch {
            writeStandardError("Metal runtime pipeline smoke failed: \(error)\n")
            Darwin.exit(1)
        }
    }

    private static func function(
        named name: String,
        in library: MTLLibrary
    ) throws -> MTLFunction {
        guard let function = library.makeFunction(name: name) else {
            throw SmokeError.missingFunction(name)
        }
        return function
    }

    private static func makePipeline(
        device: MTLDevice,
        vertex: MTLFunction,
        fragment: MTLFunction,
        blendMode: BlendMode,
        colorPixelFormat: MTLPixelFormat = .bgra8Unorm,
        stencilPixelFormat: MTLPixelFormat = .invalid
    ) throws {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.colorAttachments[0].pixelFormat = colorPixelFormat
        descriptor.depthAttachmentPixelFormat = stencilPixelFormat == .invalid ? .depth32Float : stencilPixelFormat
        descriptor.stencilAttachmentPixelFormat = stencilPixelFormat

        if blendMode != .none {
            guard let color = descriptor.colorAttachments[0] else {
                throw SmokeError.missingColorAttachment
            }
            color.isBlendingEnabled = true
            color.rgbBlendOperation = .add
            color.alphaBlendOperation = .add
            switch blendMode {
            case .none:
                preconditionFailure("handled above")
            case .premultiplied:
                color.sourceRGBBlendFactor = .one
                color.destinationRGBBlendFactor = .oneMinusSourceAlpha
                color.sourceAlphaBlendFactor = .one
                color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            case .additive:
                color.sourceRGBBlendFactor = .one
                color.destinationRGBBlendFactor = .one
                color.sourceAlphaBlendFactor = .one
                color.destinationAlphaBlendFactor = .one
            case .straightAlpha:
                color.sourceRGBBlendFactor = .sourceAlpha
                color.destinationRGBBlendFactor = .oneMinusSourceAlpha
                color.sourceAlphaBlendFactor = .one
                color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            case .straightAdditive:
                color.sourceRGBBlendFactor = .sourceAlpha
                color.destinationRGBBlendFactor = .one
                color.sourceAlphaBlendFactor = .zero
                color.destinationAlphaBlendFactor = .one
            }
        }

        _ = try device.makeRenderPipelineState(descriptor: descriptor)
    }

    private enum BlendMode {
        case none
        case premultiplied
        case additive
        case straightAlpha
        case straightAdditive
    }

    /// Render the production Refract pass. Compare against its own unwarped
    /// output so the test remains independent of the display transfer curve.
    private static func checkWaterPixels(
        device: MTLDevice, queue: MTLCommandQueue, library: MTLLibrary
    ) throws {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = try function(named: "worldSceneCopyVertexMain", in: library)
        descriptor.fragmentFunction = try function(named: "worldSceneCopyFragmentMain", in: library)
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        let pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: 16, height: 4, mipmapped: false
        )
        desc.storageMode = device.hasUnifiedMemory ? .shared : .managed
        desc.usage = .shaderRead
        guard let color = device.makeTexture(descriptor: desc),
              let normal = device.makeTexture(descriptor: desc) else { throw SmokeError.waterPixels }
        desc.pixelFormat = .bgra8Unorm
        desc.usage = .renderTarget
        guard let target = device.makeTexture(descriptor: desc) else { throw SmokeError.waterPixels }
        let area = MTLRegionMake2D(0, 0, 16, 4)
        var row = [UInt8]()
        for x in 0..<16 { row += [UInt8(16 * x), 0, 0, 255] }
        let gradient = Array(repeating: row, count: 4).flatMap { $0 }
        gradient.withUnsafeBytes {
            color.replace(region: area, mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: 64)
        }
        guard let post = GModMetalPostProcess(device: device, library: library) else {
            throw SmokeError.waterPixels
        }
        func render(_ u: UInt8, _ mode: Float, scale: Float = 1, bloom: Float = 0,
                    bounds: SIMD2<Float> = SIMD2(0.3,6), time: Float = 0,
                    rate: Float = 0) throws -> [Int] {
            let pixel: [UInt8] = [u, 128, 0, 255]
            let offsets = Array(repeating: pixel, count: 64).flatMap { $0 }
            offsets.withUnsafeBytes {
                normal.replace(region: area, mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: 64)
            }
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = target
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            guard let command = queue.makeCommandBuffer(),
                  let result = post.encode(command, source: color, mapID: "test", time: time,
                                           limits: SIMD4(bounds.x, bounds.y, rate, bloom), fixed: scale),
                  let encoder = command.makeRenderCommandEncoder(descriptor: pass) else {
                throw SmokeError.waterPixels
            }
            var warp = SIMD4<Float>(0, 0, 0.125, mode)
            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentBytes(&warp, length: MemoryLayout<SIMD4<Float>>.stride, index: 2)
            encoder.setFragmentTexture(color, index: 2)
            encoder.setFragmentTexture(normal, index: 4)
            encoder.setFragmentBuffer(result.exposure, offset: 0, index: 3)
            encoder.setFragmentTexture(result.bloom, index: 5)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
            if target.storageMode == .managed {
                guard let sync = command.makeBlitCommandEncoder() else { throw SmokeError.waterPixels }
                sync.synchronize(resource: target)
                sync.endEncoding()
            }
            command.commit()
            command.waitUntilCompleted()
            guard command.status == .completed else { throw SmokeError.waterPixels }
            var bytes = [UInt8](repeating: 0, count: 256)
            bytes.withUnsafeMutableBytes {
                target.getBytes($0.baseAddress!, bytesPerRow: 64, from: area, mipmapLevel: 0)
            }
            return (0..<16).map { Int(bytes[64 + $0 * 4 + 2]) }
        }
        let reference = try render(128, 0)
        guard reference[10] > reference[6],
              try render(128, 3) == reference,
              abs(try render(1, 3)[8] - reference[6]) <= 2,
              abs(try render(255, 3)[8] - reference[10]) <= 2,
              abs(try render(255, 5)[8] - reference[10]) <= 2 else {
            throw SmokeError.waterPixels
        }
        print("Water pixel readback passed for neutral, negative, positive UV88 and blurred normal")
        // The input gradient is linear red. Verify gain, histogram, map
        // bounds, paused time and the two blur dispatches in the actual pass.
        let half = try render(128, 0, scale: 0.5)
        let auto = try render(128, 0, scale: 0, bounds: SIMD2(0.7,1.8))
        let clamped = try render(128, 0, scale: 1.8)
        let paused = try render(128, 0, scale: 0, rate: 0.2)
        let glow = try render(128, 0, bloom: 1)
        guard abs(half[8] - reference[4]) <= 1, auto == clamped, paused == clamped,
              clamped[6] > reference[6], glow[0] > reference[0], glow[4] > reference[4] else {
            throw SmokeError.waterPixels
        }
        print("HDR pixel readback passed: gain, 16-bin metering, limits, pause, downsample and two-axis bloom")
    }

    private static func writeStandardError(_ message: String) {
        FileHandle.standardError.write(Data(message.utf8))
    }

    private enum SmokeError: Error, CustomStringConvertible {
        case waterPixels
        case invalidArguments
        case commandQueueCreationFailed
        case missingFunction(String)
        case missingColorAttachment

        var description: String {
            switch self {
            case .waterPixels: return "Refract GPU readback failed"
            case .invalidArguments:
                return "expected the extracted Metal source path"
            case .commandQueueCreationFailed:
                return "MTLDevice could not create a command queue"
            case let .missingFunction(name):
                return "Metal function is missing: \(name)"
            case .missingColorAttachment:
                return "render pipeline color attachment 0 is missing"
            }
        }
    }
}
