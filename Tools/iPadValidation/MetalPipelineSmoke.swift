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


            // A single constant view ray exercises the production sky fragment
            // without requiring a BSP or shipping a map texture to the runner.
            let probeVertex = """

            vertex WorldVertexOutput probeSkyVertex(uint id [[vertex_id]],
                                                     constant float4 &ray [[buffer(0)]]) {
                WorldVertexOutput result = {};
                result.position = float4(id == 1u ? 3.0f : -1.0f,
                                         id == 2u ? 3.0f : -1.0f, 0.5f, 1.0f);
                result.worldPosition = ray.xyz;
                result.normal = float3(0,1,0);
                result.studioTangent = float3(1,0,0);
                result.studioBinormal = float3(0,0,-1);
                result.uv = float2(0.5f);
                return result;
            }

            kernel void probeWorldMath(device float4 *pixels [[buffer(0)]]) {
                float3 base = float3(0.25f,0.5f,0.875f);
                float4 layer = float4(0.8f,0.4f,0.2f,0.25f);
                float4 curve = float4(500.0f,1000.0f,-1.0f,2.0f);
                pixels[0] = float4(padLayerAlbedo(base,layer,1),
                    padCheapWaterWeight(0.5f,750.0f,curve,1.0f,false));
                pixels[1] = float4(padLayerAlbedo(base,layer,2),
                    padCheapWaterWeight(0.5f,750.0f,curve,1.0f,true));
                curve.z = 0.25f;
                pixels[2] = float4(padLayerAlbedo(base,layer,3),
                    padCheapWaterWeight(0.0f,400.0f,curve,0.075f,true));
                float3 n = float3(0.6f,0.0f,0.8f);
                float3 x = float3(1,0,0), y = float3(0,1,0), z = float3(0,0,1);
                pixels[3] = float4(PADBumpedLight(n,false,x,y,z,float3(1.0f),true),
                    padCheapWaterWeight(1.0f,1100.0f,curve,1.0f,true));
                curve.y = curve.x;
                pixels[4] = float4(PADBumpedLight(n,false,x,y,z,float3(1.0f),false),
                    padCheapWaterWeight(1.0f,500.0f,curve,0.0f,true));
                pixels[5] = float4(padBumpSpecularMask(0.75f,0.25f,true),
                                   padBumpSpecularMask(0.75f,0.25f,false),
                                   padTransitionWeight(0.375f,0.5f,0.25f,false),
                                   padTransitionWeight(0.375f,0.75f,0.25f,true));
                pixels[6] = float4(padTransitionWeight(0.25f,0.25f,0.75f,false),
                                   padTransitionWeight(0.75f,0.75f,0.75f,false),
                                   padTransitionWeight(0.5f,0.5f,0.0f,false),
                                   padTransitionWeight(0.4f,0.5f,0.0f,false));
                pixels[7] = float4(padWaterDX80Blend(float3(0.5f),float3(0.5f,1,0),float3(1),0.5f),
                                   padWaterDX80Fresnel(-0.25f));
                float ramp = padWaterDX8Distance(750.0f,500.0f,1000.0f);
                float before = padWaterDX8Distance(450.0f,500.0f,1000.0f);
                pixels[8] = float4(padWaterDX8CubeWeight(0.5f,ramp,-1.0f,true,false),
                                   padWaterDX8CubeWeight(0.5f,ramp,0.25f,true,false),
                                   padWaterDX8CubeWeight(0.5f,ramp,0.25f,false,false),
                                   padWaterDX8CubeWeight(0.5f,ramp,-1.0f,false,true));
                pixels[9] = float4(padWaterDX8CubeWeight(0.5f,before,-1.0f,true,false),
                                   padWaterDX8CubeWeight(0.5f,before,-1.0f,true,true),
                                   padWaterDX8CubeWeight(0.5f,before,0.25f,true,false),
                                   padWaterDX8CubeWeight(0.0f,ramp,-1.0f,true,true));
                float3 flash = padFlashAlbedo(float3(0.25f,0.5f,0.75f),float3(1,0,0.25f),0.25f);
                float3 detailSample = float3(0.5f,0.25f,1);
                pixels[10] = float4(padFlashDetail(flash,detailSample,0.5f,false),
                                    padWorldFlashAttenuation(float3(80,0,0),100,float3(0,200,0),0.25f,0.5f));
                pixels[11] = float4(padFlashDetail(flash,detailSample,0.5f,true),
                                    padWorldFlashAttenuation(float3(80,0,0),100,float3(0,80,0),0.25f,0.5f));
                pixels[12] = float4(padEyeParallax(float3(0.5f,-0.25f,-0.5f),0.75f,0.25f),
                                    padPupilUV(float2(0.6f,0.5f),0.75f));
                pixels[13] = float4(padPupilUV(float2(0.4f,0.5f),0.25f),
                                    padIrisResponse(float3(0,0,1),float3(0,0,1)),
                                    padIrisResponse(float3(0,0,1),float3(0,0,-1)));
                pixels[14] = float4(padTeethAttenuation(float3(0,0,1),float3(0,0,0.5f),0.75f),
                                    padTeethAttenuation(float3(0,1,0),float3(0,-1,0),1.0f),
                                    padTeethExponent(0.0f,0.5f), padTeethExponent(100.0f,0.25f));
                pixels[15] = float4(padModulateColor(float4(0.1f,0.5f,0.9f,0.5f),float4(1),0,true),
                                    padModulateColor(float4(0),float4(1),1,false).x);
                pixels[16] = float4(padVortWarp(float3(5,0,6),float3(1,9,2),1),
                                    padVortWarp(float3(8,36,7),float3(0),1).x);
                PADPBRPixel p = {};
                p.normal = z;
                p.view = z;
                p.albedo = base;
                p.rough = 1.0f;
                p.f0 = float3(0.04f);
                pixels[17] = float4(padPBRDirect(p,z),padPBRDirect(p,-z).x);
                p.metal = 1.0f;
                p.f0 = base;
                pixels[18] = float4(padPBRDirect(p,z),padPBRFresnel(p.f0,0.0f).z);
                pixels[19] = float4(padLayerAlbedo(base,layer,5),padLayerAlbedo(base,layer,4).r);
                // Simulate a missing dev/pbr_mraotexture with a white fallback
                // bound. A baked brush without a probe must still show albedo.
                padPBRMaterialTerms(p,false,float3(1),false,float3(0));
                pixels[20] = float4(padPBRAmbient(p,1.0f,float3(1),float3(0),float3(0)),p.metal);
                padPBRMaterialTerms(p,true,float3(1,0.25f,0.75f),false,float3(0));
                pixels[21] = float4(p.metal,p.rough,p.ao,p.f0.z);
                padPBRMaterialTerms(p,true,float3(1,0.5f,0.25f),true,float3(0.125f));
                pixels[22] = float4(p.metal,p.rough,p.ao,p.f0.z);
                pixels[23] = float4(padPBRLightmapNormal(base,z,x,y),
                                    padPBRLightmapNormal(base,z,x,-y).y);
                pixels[24] = padCloakComposite(float3(1),base,0.0f,0.25f,true);
                pixels[25] = padCloakComposite(float3(1),base,1.0f,0.25f,false);
                pixels[26] = padCloakComposite(float3(1),base,0.5f,0.875f,false);
            }
            """
            let library = try device.makeLibrary(source: shaderSource + "\n" + probeVertex, options: nil)
            try checkWorldMath(device: device, queue: commandQueue, library: library)
            try checkSkyPixels(device: device, queue: commandQueue, library: library)
            try checkWaterPixels(device: device, queue: commandQueue, library: library)
            let worldVertex = try function(named: "worldVertexMain", in: library)
            let dynamicEntityVertex = try function(
                named: "dynamicEntityVertexMain",
                in: library
            )
            let firstPersonVertex = try function(named: "firstPersonViewModelVertexMain", in: library)
            let refraction = try function(named:"padStudioRefractFragmentMain",in:library)
            try makePipeline(device:device,vertex:dynamicEntityVertex,fragment:refraction,
                             blendMode:.straightAlpha,colorPixelFormat:.rgba16Float)
            try makePipeline(device:device,vertex:firstPersonVertex,fragment:refraction,blendMode:.none)
            try checkStudioRefraction(device:device,queue:commandQueue,library:library)
            let firstPersonFragment = try function(named: "firstPersonViewModelTexturedFragmentMain", in: library)
            let rigProjection = try function(named:"padStudioRefractVertexMain",in:library)
            try makePipeline(device:device,vertex:rigProjection,fragment:refraction,
                             blendMode:.straightAlpha,colorPixelFormat:.rgba16Float)
            let rigVertex = try function(named: "padStudioVertexMain", in: library)
            let rigFragment = try function(named: "padStudioFragmentMain", in: library)
            let rigidGlow = try function(named:"padRigidEmissiveMain",in:library)
            let rigGlow = try function(named:"padRigEmissiveMain",in:library)
            try makePipeline(device:device,vertex:dynamicEntityVertex,fragment:rigidGlow,
                             blendMode:.straightAdditive,colorPixelFormat:.rgba16Float)
            try makePipeline(device:device,vertex:firstPersonVertex,fragment:rigidGlow,blendMode:.straightAdditive)
            try makePipeline(device:device,vertex:rigVertex,fragment:rigGlow,
                             blendMode:.straightAdditive,colorPixelFormat:.rgba16Float)
            for blend in [BlendMode.none, .straightAlpha, .straightAdditive] {
                try makePipeline(device: device, vertex: firstPersonVertex, fragment: firstPersonFragment,
                                 blendMode: blend)
                try makePipeline(device: device, vertex: rigVertex, fragment: rigFragment,
                                 blendMode: blend, colorPixelFormat: .rgba16Float)
            }
            let propShadow = MTLRenderPipelineDescriptor()
            propShadow.vertexFunction = dynamicEntityVertex
            propShadow.fragmentFunction = try function(named: "padPropShadowCutout", in: library)
            propShadow.depthAttachmentPixelFormat = .depth32Float
            _ = try device.makeRenderPipelineState(descriptor: propShadow)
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
            let worldWaterVertex = try function(named:"worldWaterVertexMain",in:library)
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
                vertex: worldWaterVertex,
                fragment: worldWaterSolid,
                blendMode: .premultiplied
            )
            try makePipeline(
                device: device,
                vertex: worldWaterVertex,
                fragment: worldWaterNormal,
                blendMode: .premultiplied
            )
            try makePipeline(
                device: device,
                vertex: worldWaterVertex,
                fragment: worldWaterCompositeSolid,
                blendMode: .premultiplied
            )
            try makePipeline(
                device: device,
                vertex: worldWaterVertex,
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
                "Runtime Metal library and render pipelines including Studio and cutout shadows passed on "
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

    private static func checkSkyPixels(
        device: MTLDevice, queue: MTLCommandQueue, library: MTLLibrary
    ) throws {
        let pipeline = MTLRenderPipelineDescriptor()
        pipeline.vertexFunction = try function(named: "probeSkyVertex", in: library)
        pipeline.fragmentFunction = try function(named: "worldSkyboxFragmentMain", in: library)
        pipeline.colorAttachments[0].pixelFormat = .rgba8Unorm
        let state = try device.makeRenderPipelineState(descriptor: pipeline)
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false
        )
        desc.storageMode = device.hasUnifiedMemory ? .shared : .managed
        desc.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: desc),
              let sampler = device.makeSamplerState(descriptor: MTLSamplerDescriptor()) else {
            throw SmokeError.skyPixels
        }
        let area = MTLRegionMake2D(0, 0, 1, 1)
        let pixel: [UInt8] = [32, 64, 96, 255]
        pixel.withUnsafeBytes {
            texture.replace(region: area, mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: 4)
        }
        desc.usage = .renderTarget
        guard let target = device.makeTexture(descriptor: desc) else { throw SmokeError.skyPixels }
        typealias Row = SIMD4<Float>
        func check(_ direction: Row, painted: Float = 1, layers: Float = 0,
                   hdr: Float = 1, expected: [Int]) throws {
            let uniforms: [Row] = [
                Row(0, 0.25, 0.5, 0.5), Row(0.75, 0.5, 0.25, hdr),
                Row(0, 0, 1, 0), Row(0, 0, 0, painted), .zero,
                Row(1, 0.5, 1, 0), Row(1, layers, 0, 0)
            ]
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = target
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            guard let command = queue.makeCommandBuffer(),
                  let encoder = command.makeRenderCommandEncoder(descriptor: pass) else {
                throw SmokeError.skyPixels
            }
            var ray = direction
            encoder.setRenderPipelineState(state)
            encoder.setVertexBytes(&ray, length: MemoryLayout<Row>.stride, index: 0)
            uniforms.withUnsafeBytes {
                encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 2)
            }
            encoder.setFragmentTexture(texture, index: 0)
            encoder.setFragmentSamplerState(sampler, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
            if target.storageMode == .managed {
                guard let sync = command.makeBlitCommandEncoder() else { throw SmokeError.skyPixels }
                sync.synchronize(resource: target)
                sync.endEncoding()
            }
            command.commit()
            command.waitUntilCompleted()
            guard command.status == .completed else { throw SmokeError.skyPixels }
            var bytes = [UInt8](repeating: 0, count: 4)
            bytes.withUnsafeMutableBytes {
                target.getBytes($0.baseAddress!, bytesPerRow: 4, from: area, mipmapLevel: 0)
            }
            for i in expected.indices where abs(Int(bytes[i]) - expected[i]) > 2 {
                print("Sky readback mismatch", direction, layers, bytes, expected)
                throw SmokeError.skyPixels
            }
        }
        let zenith = Row(0, 1, 0, 0)
        try check(zenith, painted: 0, expected: [32, 64, 96, 255])
        try check(zenith, expected: [0, 64, 128, 255])
        try check(Row(0, 0, -1, 0), layers: 1, expected: [191, 128, 64, 255])
        try check(zenith, layers: 1, expected: [16, 96, 176, 255])
        try check(zenith, layers: 2, hdr: 0.5, expected: [12, 56, 100, 255])
        print("Sky pixel readback passed: static VTF, zenith, horizon, overlay, two layers and HDR")
    }

    /// Render the production Refract pass. Compare against its own unwarped
    /// output so the test remains independent of the display transfer curve.
    /// Call the production helpers so sampler-independent regressions are
    /// observable even on hosts without a mounted game content pack.
    private static func checkWorldMath(device: MTLDevice, queue: MTLCommandQueue, library: MTLLibrary) throws {
        let expected: [SIMD4<Float>] = [
            .init(0.2,0.2,0.175,0.03125), .init(0.3875,0.475,0.70625,0.53125),
            .init(0.7,0.4,0.2,0.125), .init(0.686887,0.156557,0.156557,1),
            .init(0.905882,0.047059,0.047059,0),
            .init(0.1875,0.75,0.15625,0.75), .init(0.15625,0.84375,1,0),
            .init(0.2734375,0.515625,0.03125,1),
            .init(0.53125,0.75,0.25,0.03125), .init(0,0.03125,0.25,1),
            .init(0.4375,0.28125,0.9375,0.25), .init(0.6875,0.5,1.125,0.21875),
            .init(-0.0625,-0.03125,0.56875,0.5), .init(0.36875,0.5,0.5,0),
            .init(0.375,0,75.5,100), .init(0.3,0.5,0.7,1), .init(1,5,2,3),
            .init(0.2431831,0.4831831,0.8431831,0), .init(0.0198944,0.0397887,0.0696303,1),
            .init(0.4,0.4,0.35,0.2),
            .init(0.24,0.48,0.84,0), .init(1,0.25,0.75,0.875),
            .init(0,0.5,0.25,0.125), .init(0.25,-0.5,0.875,0.5),
            .init(0.475,0.65,0.9125,0.5), .init(0.296875,0.59375,1.0390625,0),
            .init(0.625,0.75,0.9375,1)
        ]
        let kernel = try function(named:"probeWorldMath",in:library)
        let pipeline = try device.makeComputePipelineState(function:kernel)
        guard let buffer = device.makeBuffer(length:expected.count * MemoryLayout<SIMD4<Float>>.stride,
                                             options:.storageModeShared),
              let command = queue.makeCommandBuffer(), let encoder = command.makeComputeCommandEncoder()
        else { throw SmokeError.worldMath }
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(buffer,offset:0,index:0)
        let one = MTLSize(width:1,height:1,depth:1)
        encoder.dispatchThreadgroups(one,threadsPerThreadgroup:one)
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else { throw SmokeError.worldMath }
        let output = buffer.contents().bindMemory(to:SIMD4<Float>.self,capacity:expected.count)
        for i in expected.indices {
            for lane in 0..<4 {
                guard abs(output[i][lane] - expected[i][lane]) < 0.0001 else { throw SmokeError.worldMath }
            }
        }
        print("World layers, bump weights and cheap water GPU math passed")
    }

    /// Sample the production Refract/Core/Rift fragment against known linear
    /// inputs. No BSP, game assets or display transfer function are involved.
    private static func checkStudioRefraction(device: MTLDevice, queue: MTLCommandQueue,
                                              library: MTLLibrary) throws {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = try function(named:"probeSkyVertex",in:library)
        descriptor.fragmentFunction = try function(named:"padStudioRefractFragmentMain",in:library)
        descriptor.colorAttachments[0].pixelFormat = .rgba8Unorm
        let pipeline = try device.makeRenderPipelineState(descriptor:descriptor)
        descriptor.vertexFunction = try function(named:"padStudioRefractVertexMain",in:library)
        let skinnedPipeline = try device.makeRenderPipelineState(descriptor:descriptor)
        let storage: MTLStorageMode = device.hasUnifiedMemory ? .shared : .managed
        func image(_ rgba: [UInt8], width: Int = 1, cube: Bool = false) throws -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba8Unorm,width:width,height:1,mipmapped:false)
            if cube { d.textureType = .typeCube }
            d.storageMode = storage
            d.usage = .shaderRead
            guard let t = device.makeTexture(descriptor:d) else { throw SmokeError.studioRefraction }
            rgba.withUnsafeBytes { src in
                for i in 0..<(cube ? 6 : 1) {
                    t.replace(region:MTLRegionMake2D(0,0,width,1),mipmapLevel:0,slice:i,
                              withBytes:src.baseAddress!,bytesPerRow:width*4,bytesPerImage:width*4)
                }
            }
            return t
        }
        var stripe = [UInt8]()
        for i in 0..<16 { stripe += [UInt8(i * 16),0,0,255] }
        let scene = try image(stripe,width:16)
        let normal = try image([255,128,0,255]), tint = try image([64,128,128,255])
        let halfNormal = try image([255,128,0,128])
        let cube = try image([64,128,0,255],cube:true)
        let color = try image([210,10,20,255])
        let targetDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba8Unorm,width:16,height:1,mipmapped:false)
        targetDesc.storageMode = storage
        targetDesc.usage = .renderTarget
        guard let target = device.makeTexture(descriptor:targetDesc) else { throw SmokeError.studioRefraction }
        func sample(_ mode: Float, _ maps: Float, blur: Float = 0, skinned: Bool = false,
                    cutoff: Float = 0, origin: Float = 0, width: Float = 16, named: Bool = false,
                    waterAlpha: Bool? = nil, cloakFactor: Float = 1, readAlpha: Bool = false) throws -> Int {
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = target
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            guard let buffer = queue.makeCommandBuffer(), let encoder = buffer.makeRenderCommandEncoder(descriptor:pass)
            else { throw SmokeError.studioRefraction }
            encoder.setRenderPipelineState(skinned ? skinnedPipeline : pipeline)
            var world = [SIMD4<Float>](repeating:.zero,count:16)
            for i in 0..<4 { world[i][i] = 1 }
            if waterAlpha != nil {
                // Camera 215 units above the sample, half that path under water.
                world[12] = .init(5492.5,1 / 428,1,0)
                world[13] = .init(-12139,5600,-2688,0)
                world[14] = .init(0,-1,0,0)
            }
            if skinned {
                // Joint translations of -2 and -6 must average to -4. The test pixel
                // is outside both unblended triangles and inside their weighted pose.
                typealias V = SIMD4<Float>
                var vertices = [V]()
                for p in [V(-0.5,5,-1,1),V(-0.5,1,-1,1),V(-0.5,5,3,1)] {
                    vertices += [p,V(0,0,1,0),V(0,-1,0,1),V(0.5,0.5,0,0),
                                 V(0,Float(bitPattern:1),0,0),V(0.5,0.5,0,0)]
                }
                let bones = [V(1,0,0,0),V(0,1,0,-2),V(0,0,1,0),
                             V(1,0,0,0),V(0,1,0,-6),V(0,0,1,0)]
                vertices.withUnsafeBytes { encoder.setVertexBytes($0.baseAddress!,length:$0.count,index:0) }
                world.withUnsafeBytes { encoder.setVertexBytes($0.baseAddress!,length:$0.count,index:1) }
                bones.withUnsafeBytes { encoder.setVertexBytes($0.baseAddress!,length:$0.count,index:2) }
            } else {
                var point = SIMD4<Float>(-12139,5385,-2688,1)
                encoder.setVertexBytes(&point,length:16,index:0)
            }
            world.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!,length:$0.count,index:1) }
            let env: Float = mode == 3 ? 1 : 0
            encoder.setViewport(MTLViewport(originX:Double(origin),originY:0,width:Double(width),height:1,
                                            znear:0,zfar:1))
            let rect = named ? SIMD4<Float>(0,0,1,1) : SIMD4<Float>(origin/16,0,width/16,1)
            let flow = mode == 6 ? SIMD4<Float>(0,0,1,1) : SIMD4<Float>(-0.3,-0.1,0,0)
            let fx: [SIMD4<Float>] = [
                .init(1,1,1,0.125),.init(env,env,env,0),.init(-12139,5600,-2688,cloakFactor),flow,
                .init(1,0,0,origin),.init(0,1,0,0),.init(1,0,0,cutoff),.init(0,1,0,waterAlpha == true ? 1 : 0),
                .init(1/width,1,0,0),.init(repeating:1),.init(mode,maps,0,blur),rect
            ]
            fx.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!,length:$0.count,index:4) }
            let inputs: [MTLTexture] = [scene,cutoff > 0 ? halfNormal : normal,normal,normal,cube,tint,tint,color]
            for (index,t) in inputs.enumerated() { encoder.setFragmentTexture(t,index:index) }
            encoder.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3)
            encoder.endEncoding()
            if storage == .managed {
                guard let sync = buffer.makeBlitCommandEncoder() else { throw SmokeError.studioRefraction }
                sync.synchronize(resource:target)
                sync.endEncoding()
            }
            buffer.commit()
            buffer.waitUntilCompleted()
            guard buffer.status == .completed else { throw SmokeError.studioRefraction }
            var bytes = [UInt8](repeating:0,count:64)
            bytes.withUnsafeMutableBytes {
                target.getBytes($0.baseAddress!,bytesPerRow:64,from:MTLRegionMake2D(0,0,16,1),mipmapLevel:0)
            }
            return Int(bytes[waterAlpha == nil && !readAlpha ? 32 : 35])
        }
        let tests: [(Float,Float,Float,Int)] = [
            (0,0,0,128), (0,2,0,160), (0,6,0,151), (0,34,1,80),
            (1,34,0,160), (2,194,0,210), (3,2,0,64), (4,32,0,32), (5,2,0,176), (6,32,0,30),
            (7,10,0,160), (7,42,0,80), (8,138,0,210)
        ]
        for (mode,maps,blur,expected) in tests {
            let red = try sample(mode,maps,blur:blur)
            guard abs(red-expected) <= 2 else { throw SmokeError.studioRefraction }
        }
        // Screen-space stripe readback through both cloak kernels, including
        // the posed rig vertex path and the transition midpoint at N.V = 1.
        let directCloak = try sample(20,0,skinned:true,cloakFactor:0.5)
        let cloakMask = try sample(21,0,cloakFactor:0.25,readAlpha:true)
        let blendedCloak = try sample(21,0,cloakFactor:0.5)
        let warpedCloak = try sample(21,2,cloakFactor:0.5)
        guard abs(directCloak-127) <= 2, abs(cloakMask-128) <= 2,
              abs(blendedCloak-109) <= 2, abs(warpedCloak-118) <= 2 else {
            throw SmokeError.studioRefraction
        }
        // DX80 uses the DuDv read even when a half-alpha normal is bound.
        let legacy = try sample(7,10,cutoff:0.25)
        guard abs(legacy-160) <= 2 else { throw SmokeError.studioRefraction }
        let cropped = try sample(0,2,origin:4,width:6)
        let clamped = try sample(0,2,blur:1,origin:4,width:5)
        let named = try sample(0,0,origin:4,width:6,named:true)
        guard abs(cropped-140) <= 2, abs(clamped-128) <= 2, abs(named-184) <= 2 else {
            throw SmokeError.studioRefraction
        }
        let depthAlpha = try sample(0,2,cutoff:0.25,waterAlpha:false)
        let materialAlpha = try sample(0,2,cutoff:0.25,waterAlpha:true)
        guard abs(depthAlpha-64) <= 2, abs(materialAlpha-128) <= 2 else {
            throw SmokeError.studioRefraction
        }
        let skinnedRed = try sample(0,2,skinned:true)
        let clipped = try sample(0,2,cutoff:0.75)
        let retained = try sample(0,2,cutoff:0.25)
        guard abs(skinnedRed-160) <= 2, clipped == 0, abs(retained-144) <= 2 else {
            throw SmokeError.studioRefraction
        }
        // Use the real shader on an unsigned flow read. Sample the stripe at
        // x=0.25 + 0.28125, close to its ninth texel centre (128). At half
        // strength, adding it to red 32 should produce 96 and preserve alpha.
        let glow = MTLRenderPipelineDescriptor()
        glow.vertexFunction = try function(named:"probeSkyVertex",in:library)
        glow.fragmentFunction = try function(named:"padRigidEmissiveMain",in:library)
        let attachment = glow.colorAttachments[0]!
        attachment.pixelFormat = .rgba8Unorm
        attachment.isBlendingEnabled = true
        attachment.sourceRGBBlendFactor = .one
        attachment.destinationRGBBlendFactor = .one
        attachment.writeMask = [.red,.green,.blue]
        let glowPipeline = try device.makeRenderPipelineState(descriptor:glow)
        let glowPass = MTLRenderPassDescriptor()
        glowPass.colorAttachments[0].texture = target
        glowPass.colorAttachments[0].loadAction = .clear
        glowPass.colorAttachments[0].storeAction = .store
        glowPass.colorAttachments[0].clearColor = MTLClearColorMake(32.0/255.0,0,0,0.25)
        guard let buffer = queue.makeCommandBuffer(), let encoder = buffer.makeRenderCommandEncoder(descriptor:glowPass)
        else { throw SmokeError.studioRefraction }
        encoder.setRenderPipelineState(glowPipeline)
        var ray = SIMD4<Float>(0,0,1,0)
        encoder.setVertexBytes(&ray,length:16,index:0)
        let effect: [SIMD4<Float>] = [.init(1,1,1,0.5),.init(0.28125,0,0,0)]
        effect.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!,length:$0.count,index:3) }
        encoder.setFragmentTexture(normal,index:0)
        encoder.setFragmentTexture(tint,index:1)
        encoder.setFragmentTexture(scene,index:2)
        encoder.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3)
        encoder.endEncoding()
        if storage == .managed {
            guard let sync = buffer.makeBlitCommandEncoder() else { throw SmokeError.studioRefraction }
            sync.synchronize(resource:target)
            sync.endEncoding()
        }
        buffer.commit()
        buffer.waitUntilCompleted()
        guard buffer.status == .completed else { throw SmokeError.studioRefraction }
        var result = [UInt8](repeating:0,count:64)
        result.withUnsafeMutableBytes {
            target.getBytes($0.baseAddress!,bytesPerRow:64,from:MTLRegionMake2D(0,0,16,1),mipmapLevel:0)
        }
        guard abs(Int(result[32])-96) <= 2, abs(Int(result[35])-64) <= 1 else {
            throw SmokeError.studioRefraction
        }
        print("Studio projected materials, emissive blend, subviews and skinned readback passed")
        try checkLegacyWater(device:device,queue:queue,library:library,scene:scene,target:target,
                             normal:halfNormal,duDv:normal,cube:cube)
    }

    // Reuse the 16-pixel red gradient and the constant cube from the Studio
    // probe. This path draws the production water vertex and fragment pair.
    private static func checkLegacyWater(device: MTLDevice, queue: MTLCommandQueue,
        library: MTLLibrary, scene: MTLTexture, target: MTLTexture,
        normal: MTLTexture, duDv: MTLTexture, cube: MTLTexture) throws {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = try function(named:"worldWaterVertexMain",in:library)
        descriptor.fragmentFunction = try function(named:"worldWaterCompositeNormalFragmentMain",in:library)
        descriptor.colorAttachments[0].pixelFormat = target.pixelFormat
        let pipeline = try device.makeRenderPipelineState(descriptor:descriptor)
        guard let sampler = device.makeSamplerState(descriptor:MTLSamplerDescriptor())
        else { throw SmokeError.waterPixels }
        typealias V = SIMD4<Float>
        let brush = [V(1,0,0,0),V(0,1,0,0),V(0,0,1,0)]
        var world = [V](repeating:.zero,count:16)
        for i in 0..<4 { world[i][i] = 1 }
        var vertices = [V]()
        for point in [V(-1,-1,0.5,1),V(3,-1,0.5,1),V(-1,3,0.5,1)] {
            vertices += [point,V(0,0,1,0),V(point.x,point.y,0,0),.zero]
        }
        // $refractamount=1/4. PS 1.1 displaces by four texels from UV88.
        // PS 1.4 uses the half-alpha normal to displace by two texels.
        // At 750 units, the cube weight is 0.5 in distance plus 0.25 fixed.
        let cases: [(Float,Float,Int)] = [(2,0,192),(3,0,160),(2,2,96),(3,2,88)]
        for (mode,environment,expected) in cases {
            let water: [V] = [
                V(0,0,0,1),V(1,0,0,0),V(0,1,0,0),V(repeating:1),V(1,1,1,mode),
                V(0,0.25,16,1),V(0,0,750.5,2),V(0,0,1,1),.zero,
                V(0,0,-1,mode == 2 ? 5 : 1),V(500,1000,0.25,environment),V(repeating:1)
            ]
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = target
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            guard let command = queue.makeCommandBuffer(),
                  let encoder = command.makeRenderCommandEncoder(descriptor:pass)
            else { throw SmokeError.waterPixels }
            encoder.setRenderPipelineState(pipeline)
            vertices.withUnsafeBytes { encoder.setVertexBytes($0.baseAddress!,length:$0.count,index:0) }
            brush.withUnsafeBytes { encoder.setVertexBytes($0.baseAddress!,length:$0.count,index:5) }
            for (slot,rows) in [(1,world),(2,water)] {
                rows.withUnsafeBytes {
                    encoder.setVertexBytes($0.baseAddress!,length:$0.count,index:slot)
                    encoder.setFragmentBytes($0.baseAddress!,length:$0.count,index:slot)
                }
            }
            encoder.setFragmentTexture(normal,index:0)
            encoder.setFragmentTexture(scene,index:2)
            encoder.setFragmentTexture(scene,index:3)
            encoder.setFragmentTexture(duDv,index:4)
            encoder.setFragmentTexture(cube,index:7)
            encoder.setFragmentSamplerState(sampler,index:0)
            encoder.setFragmentSamplerState(sampler,index:1)
            encoder.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3)
            encoder.endEncoding()
            if target.storageMode == .managed {
                guard let sync = command.makeBlitCommandEncoder() else { throw SmokeError.waterPixels }
                sync.synchronize(resource:target)
                sync.endEncoding()
            }
            command.commit()
            command.waitUntilCompleted()
            guard command.status == .completed else { throw SmokeError.waterPixels }
            var bytes = [UInt8](repeating:0,count:64)
            bytes.withUnsafeMutableBytes {
                target.getBytes($0.baseAddress!,bytesPerRow:64,from:MTLRegionMake2D(0,0,16,1),mipmapLevel:0)
            }
            guard abs(Int(bytes[32])-expected) <= 2 else {
                print("Water DX8 readback mismatch",mode,environment,bytes[32],expected)
                throw SmokeError.waterPixels
            }
        }
        print("Water DX80 DuDv, DX81 mip alpha and distance blending passed")
    }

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
        typealias Combine = GModMetalPostProcess.FloatCombine
        var measured = SIMD4<Float>.zero
        func render(_ u: UInt8, _ mode: Float, scale: Float = 1, bloom: Float = 0,
                    bounds: SIMD2<Float> = SIMD2(0.3,6), time: Float = 0,
                    rate: Float = 0, tint: Float = 1, map: Bool = false,
                    secondary: Bool = false, alpha: UInt8 = 255,
                    combine: Combine = .init(), bloomRate: Float = 1) throws -> [Int] {
            let pixel: [UInt8] = [u, 128, 0, alpha]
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
                                           limits: SIMD4(bounds.x, bounds.y, rate, bloom), fixed: scale,
                                           bloomRate: bloomRate),
                  let encoder = command.makeRenderCommandEncoder(descriptor: pass) else {
                throw SmokeError.waterPixels
            }
            let warp: [SIMD4<Float>] = [
                .init(secondary ? 1 : 0, 0, 0.125, mode), .init(tint,1,1,map ? 1 : 0),
                .init(1,0,0,0), .init(0,1,0,0), .init(1,0,0,0), .init(0,1,0,0)
            ]
            encoder.setRenderPipelineState(pipeline)
            warp.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 2) }
            encoder.setFragmentTexture(normal, index: 6)
            encoder.setFragmentTexture(normal, index: 7)
            encoder.setFragmentTexture(color, index: 2)
            encoder.setFragmentTexture(normal, index: 4)
            encoder.setFragmentBuffer(result.exposure, offset: 0, index: 3)
            combine.bind(to: encoder)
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
            measured = result.exposure.contents().load(as: SIMD4<Float>.self)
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
              abs(try render(255, 5)[8] - reference[10]) <= 2,
              abs(try render(255, 1, tint:0.5, alpha:0)[8] - reference[4]) <= 2,
              abs(try render(255, 1, tint:0.5, map:true)[8] - reference[10]) <= 2,
              // Two copies of (1,0,-1) normalize to x = 1/sqrt(2).
              try render(255, 1, secondary:true)[8] < reference[10],
              try render(255, 1, secondary:true)[8] > reference[9] else {
            throw SmokeError.waterPixels
        }
        print("Water pixel readback passed for neutral, negative, positive UV88, blur, tint, secondary normal and alpha")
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
        let cubic = try render(128, 0, bloom: 1, combine: Combine(c1: SIMD4(3,1,1,0)))
        let soft = try render(128, 0, bloom: 1, combine: Combine(c0: SIMD4(0,0,0,0)))
        let wood = try render(128, 0, bloom: 1, combine: Combine(c0: SIMD4(1,1,0,0)))
        let lens = Combine(c1: SIMD4(2,0.1,4,0))
        let vignette = try render(128, 0, bloom: 1, combine: lens)
        let edge = SIMD4<Float>(2,1,4,0.5)
        let feather = try render(128, 0, bloom: 1, combine: Combine(c1: edge))
        let sharpen = try render(128, 0, bloom: 1, combine: Combine(c0: SIMD4(1,0,0,1), c1: edge))
        // The 16x4 red ramp resolves to a 4x1 bloom texture. FloatCombine's
        // one-texel offset puts a nonzero bloom sample at the black edge.
        guard abs(glow[0] - 14) <= 2, abs(cubic[0] - 2) <= 2,
              abs(soft[0] - 165) <= 2, wood[15] > glow[15],
              abs(vignette[15] - 88) <= 2, feather[0] > sharpen[0],
              sharpen[0] > glow[0], try render(128, 0, combine: lens) == reference else {
            throw SmokeError.waterPixels
        }
        // Lock the first nine goals to 0.5. The tenth sample is 1.8, at
        // weight 0.8 of 5; on the eleventh the preceding weight is 0.6.
        post.reset()
        for _ in 0..<9 { _ = try render(128, 0, scale: 0, bounds: SIMD2(0.5,0.5)) }
        _ = try render(128, 0, scale: 0, bounds: SIMD2(0.3,1.8))
        guard abs(measured.x - 0.708) < 0.001 else { throw SmokeError.waterPixels }
        _ = try render(128, 0, scale: 0, bounds: SIMD2(0.3,1.8))
        guard abs(measured.x - 0.864) < 0.001 else { throw SmokeError.waterPixels }
        post.reset()
        _ = try render(128, 0, bloom: 0.2, bloomRate: 0.05)
        guard abs(measured.y - 0.96) < 0.001 else { throw SmokeError.waterPixels }
        print("HDR pixel readback passed for exposure history, bloom filtering, FloatCombine and lens effects")
    }

    private static func writeStandardError(_ message: String) {
        FileHandle.standardError.write(Data(message.utf8))
    }

    private enum SmokeError: Error, CustomStringConvertible {
        case skyPixels
        case waterPixels
        case studioRefraction
        case worldMath
        case invalidArguments
        case commandQueueCreationFailed
        case missingFunction(String)
        case missingColorAttachment

        var description: String {
            switch self {
            case .skyPixels: return "Sky GPU readback failed"
            case .worldMath: return "World shader math readback failed"
            case .studioRefraction: return "Studio Refract/Core/Rift GPU readback failed"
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
