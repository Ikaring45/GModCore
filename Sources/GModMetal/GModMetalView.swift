import SwiftUI
import MetalKit
import QuartzCore
import Foundation
import simd
import GModEngine

/// Separates UIKit's logical point viewport from Metal's physical drawable.
/// GLua/VGUI and pointer mapping use logical points; world projection uses the
/// drawable aspect so Retina scale changes never shrink UI coordinates.
public struct GModMetalViewportDimensions: Sendable, Equatable {
    public let logicalWidth: Int
    public let logicalHeight: Int
    public let drawableWidth: Int
    public let drawableHeight: Int

    public init?(logicalSize: CGSize, drawableSize: CGSize) {
        guard let logicalWidth = Self.dimension(logicalSize.width),
              let logicalHeight = Self.dimension(logicalSize.height),
              let drawableWidth = Self.dimension(drawableSize.width),
              let drawableHeight = Self.dimension(drawableSize.height) else {
            return nil
        }
        self.logicalWidth = logicalWidth
        self.logicalHeight = logicalHeight
        self.drawableWidth = drawableWidth
        self.drawableHeight = drawableHeight
    }

    public var logicalAspectRatio: Double {
        Double(logicalWidth) / Double(logicalHeight)
    }

    public var drawableAspectRatio: Double {
        Double(drawableWidth) / Double(drawableHeight)
    }

    private static func dimension(_ value: CGFloat) -> Int? {
        guard value.isFinite, value > 0, value <= CGFloat(Int.max) else {
            return nil
        }
        let rounded = value.rounded()
        guard rounded >= 1 else { return nil }
        return Int(rounded)
    }
}

public struct GModMetalFrameRequest: Sendable, Equatable {
    public let fixedTickCount: Int
    public let viewportWidth: Int
    public let viewportHeight: Int

    public init(
        fixedTickCount: Int,
        viewportWidth: Int,
        viewportHeight: Int
    ) {
        self.fixedTickCount = fixedTickCount
        self.viewportWidth = viewportWidth
        self.viewportHeight = viewportHeight
    }
}

public struct GModMetalView:
    UIViewRepresentable
{

    @Binding private var stats: String
    private let worldScene: GModMetalWorldScene?
    private let dynamicEntityScene: GModMetalDynamicEntityScene?
    private let dynamics: SourceDynamicsFrame
    private let firstPersonViewModelScene:
        GModMetalFirstPersonViewModelScene?
    private let surfaceScene: GModMetalSurfaceScene?
    private let preferredFramesPerSecond: Int
    private let transparentBackground: Bool
    private let cameraCapture: GModCameraCapture?
    private let waterFrameCopies: Bool
    private let onFrame: @Sendable (GModMetalFrameRequest) -> Void
    private let onWorldFrameEvent: @Sendable (GModMetalWorldFrameEvent) -> Void
    private let onWorldFramePresented: @Sendable (String) -> Void

    public init(
        stats: Binding<String>,
        worldScene: GModMetalWorldScene? = nil,
        dynamicEntityScene: GModMetalDynamicEntityScene? = nil,
        dynamics: SourceDynamicsFrame = .empty,
        firstPersonViewModelScene:
            GModMetalFirstPersonViewModelScene? = nil,
        surfaceScene: GModMetalSurfaceScene? = nil,
        cameraCapture: GModCameraCapture? = nil,
        waterFrameCopies: Bool = false,
        preferredFramesPerSecond: Int = 120,
        transparentBackground: Bool = false,
        onFrame: @escaping @Sendable (GModMetalFrameRequest) -> Void = { _ in },
        onWorldFrameEvent: @escaping @Sendable (GModMetalWorldFrameEvent) -> Void =
            { _ in },
        onWorldFramePresented: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self._stats = stats
        self.waterFrameCopies = waterFrameCopies
        self.worldScene = worldScene
        self.dynamicEntityScene = dynamicEntityScene
        self.dynamics = dynamics
        self.firstPersonViewModelScene = firstPersonViewModelScene
        self.surfaceScene = surfaceScene
        self.preferredFramesPerSecond = preferredFramesPerSecond <= 60 ? 60 : 120
        self.transparentBackground = transparentBackground
        self.cameraCapture = cameraCapture
        self.onFrame = onFrame
        self.onWorldFrameEvent = onWorldFrameEvent
        self.onWorldFramePresented = onWorldFramePresented
    }

    public func makeCoordinator()
        -> Coordinator
    {
        Coordinator(
            stats: $stats,
            worldScene: worldScene,
            dynamicEntityScene: dynamicEntityScene,
            dynamics: dynamics,
            firstPersonViewModelScene: firstPersonViewModelScene,
            surfaceScene: surfaceScene,
            cameraCapture: cameraCapture,
            onFrame: onFrame,
            onWorldFrameEvent: onWorldFrameEvent,
            onWorldFramePresented: onWorldFramePresented
        )
    }

    public func makeUIView(
        context: Context
    ) -> MTKView {

        guard
            let device =
                MTLCreateSystemDefaultDevice()
        else {

            if let meshIdentifier = worldScene?.meshIdentifier {
                context.coordinator.reportRendererFailure(
                    meshIdentifier: meshIdentifier,
                    reason: .metalDeviceUnavailable
                )
            }

            DispatchQueue.main.async {
                stats =
                    "Metal device unavailable"
            }

            return MTKView()
        }

        let view = MTKView(
            frame: .zero,
            device: device
        )

        let colorPixelFormat: MTLPixelFormat =
            GModMetalWorldColorSpaceContract.drawablePixelFormat

        let depthPixelFormat: MTLPixelFormat =
            .depth32Float

        if cameraCapture != nil { view.framebufferOnly = false }
        view.colorPixelFormat =
            colorPixelFormat

        view.depthStencilPixelFormat =
            depthPixelFormat
        view.depthStencilAttachmentTextureUsage = [.renderTarget, .shaderRead]

        view.clearDepth = 1.0

        view.clearColor =
            MTLClearColor(
                red: 0.015,
                green: 0.020,
                blue: 0.030,
                alpha: 1
            )
        if transparentBackground {
            view.isOpaque = false
            view.backgroundColor = .clear
            view.layer.isOpaque = false
            view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        }

        // iPadOS may cap the realized cadence to the display/device limit;
        // this is the user's real 60/120 host request, not a claimed FPS.
        view.preferredFramesPerSecond = preferredFramesPerSecond

        view.enableSetNeedsDisplay =
            false

        view.isPaused =
            false

        context.coordinator.setup(
            device: device,
            colorPixelFormat: colorPixelFormat,
            depthPixelFormat: depthPixelFormat
        )

        view.delegate =
            context.coordinator

        return view
    }

    public func updateUIView(
        _ uiView: MTKView,
        context: Context
    ) {
        context.coordinator.waterFrameCopies = waterFrameCopies
        let requestedFrameRate = preferredFramesPerSecond <= 60 ? 60 : 120
        uiView.isOpaque = !transparentBackground
        uiView.layer.isOpaque = !transparentBackground
        uiView.backgroundColor = transparentBackground ? .clear : .black
        uiView.clearColor = transparentBackground
            ? MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            : MTLClearColor(red: 0.015, green: 0.020, blue: 0.030, alpha: 1)
        if uiView.preferredFramesPerSecond != requestedFrameRate {
            uiView.preferredFramesPerSecond = requestedFrameRate
        }
        context.coordinator.reportViewport(
            logicalSize: uiView.bounds.size,
            drawableSize: uiView.drawableSize
        )
        context.coordinator.submit(
            worldScene: worldScene,
            dynamicEntityScene: dynamicEntityScene,
            dynamics: dynamics,
            firstPersonViewModelScene: firstPersonViewModelScene,
            surfaceScene: surfaceScene
        )
    }

    // MARK: - Coordinator

    public final class Coordinator:
        NSObject,
        MTKViewDelegate
    {

        @MainActor
        private final class StatsSink {
            private var stats: Binding<String>

            init(stats: Binding<String>) {
                self.stats = stats
            }

            func publish(_ message: String) {
                stats.wrappedValue = message
            }
        }

        /// Serializes the render callback and GPU completion callback without
        /// retaining the UIView coordinator in a Sendable command handler.
        private final class WorldFramePresentationSink: @unchecked Sendable {
            private let lock = NSLock()
            private let eventCallback:
                @Sendable (GModMetalWorldFrameEvent) -> Void
            private let legacyPresentationCallback: @Sendable (String) -> Void
            private var inFlightIdentifier: String?
            private var terminalIdentifiers: Set<String> = []
            private var progressByIdentifier:
                [String: GModMetalWorldTextureUploadProgress] = [:]

            init(
                eventCallback: @escaping @Sendable
                    (GModMetalWorldFrameEvent) -> Void,
                legacyPresentationCallback: @escaping @Sendable (String) -> Void
            ) {
                self.eventCallback = eventCallback
                self.legacyPresentationCallback = legacyPresentationCallback
            }

            func reserve(_ identifier: String) -> Bool {
                lock.lock()
                defer { lock.unlock() }
                guard !terminalIdentifiers.contains(identifier),
                      inFlightIdentifier != identifier else {
                    return false
                }
                inFlightIdentifier = identifier
                return true
            }

            func finish(
                _ identifier: String,
                succeeded: Bool,
                status: String,
                errorDescription: String?
            ) {
                lock.lock()
                if inFlightIdentifier == identifier {
                    inFlightIdentifier = nil
                }
                let shouldPublish = !terminalIdentifiers.contains(identifier)
                if shouldPublish {
                    terminalIdentifiers.insert(identifier)
                }
                lock.unlock()
                if shouldPublish {
                    if succeeded {
                        publish(.presented(meshIdentifier: identifier))
                    } else {
                        publish(.failed(GModMetalWorldRendererFailure(
                            meshIdentifier: identifier,
                            reason: .commandBufferFailed(
                                status: status,
                                detail: errorDescription
                            )
                        )))
                    }
                }
            }

            func publishProgress(
                _ progress: GModMetalWorldTextureUploadProgress
            ) {
                lock.lock()
                guard !terminalIdentifiers.contains(progress.meshIdentifier),
                      progressByIdentifier[progress.meshIdentifier] != progress else {
                    lock.unlock()
                    return
                }
                progressByIdentifier[progress.meshIdentifier] = progress
                lock.unlock()
                publish(.textureUploadProgress(progress))
            }

            func fail(
                meshIdentifier: String,
                reason: GModMetalWorldRendererFailureReason
            ) {
                lock.lock()
                guard !terminalIdentifiers.contains(meshIdentifier) else {
                    lock.unlock()
                    return
                }
                terminalIdentifiers.insert(meshIdentifier)
                if inFlightIdentifier == meshIdentifier {
                    inFlightIdentifier = nil
                }
                lock.unlock()
                publish(.failed(GModMetalWorldRendererFailure(
                    meshIdentifier: meshIdentifier,
                    reason: reason
                )))
            }

            private func publish(_ event: GModMetalWorldFrameEvent) {
                eventCallback(event)
                if case let .presented(meshIdentifier) = event {
                    legacyPresentationCallback(meshIdentifier)
                }
            }
        }

        private let statsSink: StatsSink

        private let onFrame:
            @Sendable (GModMetalFrameRequest) -> Void

        private let worldFramePresentationSink: WorldFramePresentationSink

        private let viewportLock = NSLock()

        private var reportedViewportDimensions:
            GModMetalViewportDimensions?

        private let engine =
            GMEngine()

        private var commandQueue:
            MTLCommandQueue?

        private var worldPipeline:
            MTLRenderPipelineState?

        private var worldTexturedPipeline:
            MTLRenderPipelineState?

        private var worldLightmappedPipeline:
            MTLRenderPipelineState?

        private var worldTexturedLightmappedPipeline:
            MTLRenderPipelineState?

        private var worldMissingMaterialPipeline:
            MTLRenderPipelineState?

        private var dynamicEntityPipelines:
            DynamicEntityRenderPipelines?

        private var firstPersonViewModelTexturedPipeline:
            MTLRenderPipelineState?
        private var viewEmissivePipeline: MTLRenderPipelineState?
        private var emissiveDepth: MTLDepthStencilState?
        private var firstPersonAlphaPipeline, firstPersonAdditivePipeline: MTLRenderPipelineState?

        private var worldSkyboxPipeline:
            MTLRenderPipelineState?

        private var worldSunSpritePipeline:
            MTLRenderPipelineState?

        private var glassPipeline, translucentGlassPipeline: MTLRenderPipelineState?
        private var alphaWorldPipeline, alphaWorldLightmappedPipeline: MTLRenderPipelineState?
        private var additiveWorldPipeline, additiveWorldLightmappedPipeline: MTLRenderPipelineState?

        private var worldWaterSolidPipeline:
            MTLRenderPipelineState?

        private var worldWaterNormalPipeline:
            MTLRenderPipelineState?

        private var worldWaterCompositeSolidPipeline:
            MTLRenderPipelineState?

        private var worldWaterCompositeNormalPipeline:
            MTLRenderPipelineState?

        private var worldSceneCopyPipeline:
            MTLRenderPipelineState?

        private var surfaceSolidPipeline:
            MTLRenderPipelineState?

        private var surfaceTexturedPipeline:
            MTLRenderPipelineState?

        private var depthState:
            MTLDepthStencilState?

        private var surfaceDepthState:
            MTLDepthStencilState?

        private var skyboxDepthState:
            MTLDepthStencilState?

        private var waterDepthState:
            MTLDepthStencilState?

        private var surfaceSamplerStates:
            [GModMetalSurfaceSamplerConfiguration: MTLSamplerState] = [:]

        private var worldSamplerState:
            MTLSamplerState?

        private var worldLightmapSamplerState:
            MTLSamplerState?

        private var skyboxSamplerState:
            MTLSamplerState?

        private var worldSamplerStates:
            [GModMetalWorldSamplerConfiguration: MTLSamplerState] = [:]

        private let pendingSceneLock = NSLock()

        private enum PendingWorldScene {
            case replace(GModMetalWorldScene)
            case clear
        }

        private enum PendingSurfaceScene {
            case replace(GModMetalSurfaceScene)
            case clear
        }

        private enum PendingDynamicEntityScene {
            case replace(GModMetalDynamicEntityScene)
            case clear
        }

        private enum PendingFirstPersonViewModelScene {
            case replace(GModMetalFirstPersonViewModelScene)
            case clear
        }

        private struct CachedWorldMesh {
            let identifier: String
            let vertexCount: Int
            let indexCount: Int
            let vertexBuffer: MTLBuffer
            let indexBuffer: MTLBuffer
        }

        private struct WorldGPUVertex {
            let position: SIMD4<Float>
            let normal: SIMD4<Float>
            let uv: SIMD2<Float>
            let lightmapUV: SIMD2<Float>
            /// Normalized displacement alpha in X; remaining lanes are
            /// reserved for future Source vertex shader inputs.
            let sourceParameters: SIMD4<Float>
        }

        private struct WorldUniforms {
            let viewProjection: simd_float4x4
            let lightDirection: SIMD4<Float>
            let directLinearRGB: SIMD4<Float>
            let ambientLinearRGB: SIMD4<Float>
            /// Metal-space plane; fragments with a negative signed distance
            /// are outside the active water render-target half-space.
            let clipPlane: SIMD4<Float>
            /// Linear fog RGB and an enabled bit in W.
            let fogColorAndEnabled: SIMD4<Float>
            /// Authored baked-space start/end, max density, radial bit.
            let fogStartEndDensityRadial: SIMD4<Float>
            let fogCameraEye: SIMD4<Float>
            let fogCameraForward: SIMD4<Float>
            /// Source Water refraction pass: surface Y, inverse fog range,
            /// enabled bit, followed by the camera ray basis used to encode
            /// `CalcWaterFogAlpha` into target alpha.
            let waterFogSurfaceInverseRangeAndEnabled: SIMD4<Float>
            let waterFogCameraEye: SIMD4<Float>
            let waterFogCameraForward: SIMD4<Float>

            init(
                viewProjection: simd_float4x4,
                lightDirection: SIMD4<Float>,
                directLinearRGB: SIMD4<Float>,
                ambientLinearRGB: SIMD4<Float>,
                clipPlane: SIMD4<Float>,
                fog: GModMetalSky3DFogUniforms? = nil,
                waterRefractionFog: GModMetalWaterRefractionFog? = nil,
                waterFogCameraEye: SIMD3<Float> = .zero,
                waterFogCameraForward: SIMD3<Float> = .zero
            ) {
                self.viewProjection = viewProjection
                self.lightDirection = lightDirection
                self.directLinearRGB = directLinearRGB
                self.ambientLinearRGB = ambientLinearRGB
                self.clipPlane = clipPlane
                if let fog {
                    fogColorAndEnabled = SIMD4<Float>(fog.linearRGB, 1)
                    fogStartEndDensityRadial = SIMD4<Float>(
                        fog.start,
                        fog.end,
                        fog.maximumDensity,
                        fog.isRadial ? 1 : 0
                    )
                    fogCameraEye = SIMD4<Float>(fog.metalCameraEye, 0)
                    fogCameraForward = SIMD4<Float>(fog.metalCameraForward, 0)
                } else {
                    fogColorAndEnabled = .zero
                    fogStartEndDensityRadial = .zero
                    fogCameraEye = SIMD4<Float>(waterFogCameraEye,0)
                    fogCameraForward = .zero
                }
                if let waterRefractionFog,
                   waterRefractionFog.fogEnd > waterRefractionFog.fogStart {
                    waterFogSurfaceInverseRangeAndEnabled = SIMD4<Float>(
                        waterRefractionFog.sourceSurfaceZ,
                        1 / (waterRefractionFog.fogEnd -
                            waterRefractionFog.fogStart),
                        1,
                        0
                    )
                    self.waterFogCameraEye = SIMD4<Float>(
                        waterFogCameraEye,
                        0
                    )
                    self.waterFogCameraForward = SIMD4<Float>(
                        waterFogCameraForward,
                        0
                    )
                } else {
                    waterFogSurfaceInverseRangeAndEnabled = .zero
                    self.waterFogCameraEye = .zero
                    self.waterFogCameraForward = .zero
                }
            }
        }

        private struct WorldWaterUniforms {
            /// Authored display-sRGB fog color and opaque fallback alpha.
            let fogColorAndAlpha: SIMD4<Float>
            /// Source's affine BUMPTRANSFORM. W stores time and BLURRY_REFRACT.
            let normalRow0, normalRow1, reflectTint, refractTint: SIMD4<Float>
            /// Authored reflect/refract dependent-UV scales and drawable size.
            let sourceAmountsAndViewport: SIMD4<Float>
            /// Metal camera eye and target-presence bits (reflect=1, refract=2).
            let cameraEyeAndTargetFlags: SIMD4<Float>
            /// Authored fog start/end, above-water bit, enabled bit.
            let fogStartEndAboveAndEnabled: SIMD4<Float>
            /// Source Water_vs20 extra coordinates use the original UVs.
            let extraNormalScrollRates: SIMD4<Float>
            /// 0 solid, 1 normal, 2/3 DuDv, 4/5 DX80 normal + DuDv.
            /// Modes 3 and 5 use Source's signed V8U8 encoding.
            let cameraForwardAndDistortionEncoding: SIMD4<Float>
            /// Start, end, fixed Fresnel (-1 for view dependent), pass (0/1/2).
            var cubeParameters = SIMD4<Float>.zero
            var cubeTint = SIMD4<Float>.zero
        }

        /// Secondary bindings used by LightmappedGeneric and
        /// WorldVertexTransition. Every field is four-float aligned so the
        /// Swift value has the same layout as its Metal counterpart.
        private struct WorldTerrainUniforms {
            let detailRow0: SIMD4<Float>
            let detailRow1: SIMD4<Float>
            let blendMaskRow0: SIMD4<Float>
            let blendMaskRow1: SIMD4<Float>
            /// Detail factor, detail mode, has-detail, has-base2.
            let controls: SIMD4<Float>
            /// Blend-modulate, displacement LOD, alpha test, unlit.
            let flags: SIMD4<Float>
            /// Normal map presence, secondary normal map, SSBump, reserved.
            let bump: SIMD4<Float>
            let emission: SIMD4<Float>
            var envTint = SIMD4<Float>.zero
            var envParams = SIMD4<Float>.zero
            var mapping = SIMD4<Float>.zero
            var base0 = SIMD4<Float>(1,0,0,0)
            var base1 = SIMD4<Float>(0,1,0,0)
            var second0 = SIMD4<Float>(1,0,0,0)
            var second1 = SIMD4<Float>(0,1,0,0)
            var normal0 = SIMD4<Float>(1,0,0,0)
            var normal1 = SIMD4<Float>(0,1,0,0)
            var aux0 = SIMD4<Float>(1,0,0,0)
            var aux1 = SIMD4<Float>(0,1,0,0)
            var outlineLimits = SIMD4<Float>.zero
            var outlineColor = SIMD4<Float>.zero
            var edge = SIMD4<Float>.zero
            var detailTint = SIMD4<Float>(1,1,1,0)
            var modulation = SIMD4<Float>(repeating: 1)
            var alphaOptions = SIMD4<Float>.zero

            static let disabled = Self(
                detailRow0: SIMD4<Float>(1, 0, 0, 0),
                detailRow1: SIMD4<Float>(0, 1, 0, 0),
                blendMaskRow0: SIMD4<Float>(1, 0, 0, 0),
                blendMaskRow1: SIMD4<Float>(0, 1, 0, 0),
                controls: .zero,
                flags: .zero, bump: .zero, emission: .zero
            )
        }

        private struct WorldSunSpriteUniforms {
            let viewProjection: simd_float4x4
            let basePosition: SIMD4<Float>
            let rightExtent: SIMD4<Float>
            let upExtent: SIMD4<Float>
            let displayRGBAndOpacity: SIMD4<Float>
            let hdrColorScale: SIMD4<Float>
        }

        private struct GlassDraw {
            let surface: GModMetalGlassView.Surface
            let targets: CachedWaterRenderTargets
        }
        private var glassTargets = [Int:CachedWaterRenderTargets]()

        private struct CachedWaterRenderTargets {
            let width: Int
            let height: Int
            let colorPixelFormat: MTLPixelFormat
            let depthPixelFormat: MTLPixelFormat
            let refractionColor: MTLTexture
            let reflectionColor: MTLTexture
            // Every clipped view clears depth. Only the two colors survive
            // until composite, so reflection and refraction share one depth.
            let depth: MTLTexture

            func clippedPass(reflecting: Bool, clearColor: MTLClearColor,
                             loadColor: Bool = false) -> MTLRenderPassDescriptor {
                // Infer dimensions from this pair. The drawable may be larger
                // and its resolve attachments do not belong to these textures.
                let pass = MTLRenderPassDescriptor()
                pass.colorAttachments[0].texture = reflecting ? reflectionColor : refractionColor
                pass.colorAttachments[0].clearColor = clearColor
                pass.colorAttachments[0].loadAction = loadColor ? .load : .clear
                pass.colorAttachments[0].storeAction = .store
                pass.depthAttachment.texture = depth
                pass.depthAttachment.clearDepth = 1
                pass.depthAttachment.loadAction = .clear
                pass.depthAttachment.storeAction = .dontCare
                return pass
            }
        }

        /// Resource-local Studio vertex. The entity pose is supplied separately
        /// so transform-only publications never rebuild or upload geometry.
        private typealias DynamicEntityGPUVertex = GModMetalDynamicEntityVertex

        private struct DynamicEntityTransformUniforms {
            var metalXAxis: SIMD4<Float>
            let metalYAxis: SIMD4<Float>
            let metalZAxis: SIMD4<Float>
            let metalTranslation: SIMD4<Float>
        }

        private struct DynamicEntityAppearanceUniforms {
            /// RGB remains authored display-sRGB until the fragment shader;
            /// alpha is the fixed Source blend amount for the selected mode.
            let displayRGBAndAlpha: SIMD4<Float>
            let positiveX, negativeX, positiveY, negativeY, positiveZ, negativeZ: SIMD4<Float>
            let flags: SIMD4<Float>

            init(displayRGBAndAlpha: SIMD4<Float>, ambient: SourceAmbientCube?, litColor: Bool = false) {
                self.displayRGBAndAlpha = displayRGBAndAlpha
                func light(_ v: SourceVector3?) -> SIMD4<Float> {
                    guard let v else { return .zero }
                    return SIMD4<Float>(v.x,v.y,v.z,0)
                }
                positiveX = light(ambient?.positiveX)
                negativeX = light(ambient?.negativeX)
                positiveY = light(ambient?.positiveY)
                negativeY = light(ambient?.negativeY)
                positiveZ = light(ambient?.positiveZ)
                negativeZ = light(ambient?.negativeZ)
                flags = SIMD4<Float>(ambient == nil ? 0 : 1, litColor ? 1 : 0, 0, 0)
            }
        }

        private struct RefractionPipelines {
            let opaque, cutout, alpha, additive, masked, reflection: MTLRenderPipelineState
            let alphaWrite, additiveWrite, maskedWrite: MTLRenderPipelineState
            let equal: MTLDepthStencilState?

            func state(_ blend: GModMetalDynamicEntityBlendMode,
                       _ effect: GModMetalStudioRefract, alphaTest: Bool) -> MTLRenderPipelineState {
                if effect.masked { return effect.forceAlphaWrite ? maskedWrite : masked }
                switch blend {
                case .opaque: return alphaTest && !effect.forceAlphaWrite ? cutout : opaque
                case .sourceAlpha: return effect.forceAlphaWrite ? alphaWrite : alpha
                case .additive: return effect.forceAlphaWrite ? additiveWrite : additive
                }
            }
        }
        private var modelRefraction, viewRefraction, rigRefraction: RefractionPipelines?
        fileprivate var waterFrameCopies = false
        private var refractionSnapshot: MTLTexture?

        private struct DynamicEntityPipelinePair {
            let textured: MTLRenderPipelineState
            let missingMaterial: MTLRenderPipelineState
        }

        private struct StudioModulatePipelines {
            let multiply, doubleMultiply: MTLRenderPipelineState

            func state(_ blend: SourceStudioModulation?, fallback: MTLRenderPipelineState)
                -> MTLRenderPipelineState {
                guard let blend else { return fallback }
                return blend == .doubleMultiply ? doubleMultiply : multiply
            }
        }

        private struct DynamicEntityRenderPipelines {
            let rigidModulate, rigModulate, foregroundModulate: StudioModulatePipelines
            let sandbox, sandboxBeam: MTLRenderPipelineState
            let toolAlpha, toolModulate, toolAdd: MTLRenderPipelineState
            let rigidEmissive, rigEmissive: MTLRenderPipelineState
            let studioOpaque, studioAlpha, studioAdditive: MTLRenderPipelineState
            let opaque: DynamicEntityPipelinePair
            let sourceAlpha: DynamicEntityPipelinePair
            let sourceColorAlpha: MTLRenderPipelineState
            let additive: DynamicEntityPipelinePair

            func pair(
                for blendMode: GModMetalDynamicEntityBlendMode
            ) -> DynamicEntityPipelinePair {
                switch blendMode {
                case .opaque: return opaque
                case .sourceAlpha: return sourceAlpha
                case .additive: return additive
                }
            }
        }

        private struct CachedDynamicEntityGeometry {
            let shadowBounds: GModMetalSourceShadow.PropBounds?
            let resourceID: GModMetalDynamicEntityResourceID
            let vertexCount: Int
            let indexCount: Int
            let byteCount: Int
            let vertexBuffer: MTLBuffer
            let indexBuffer: MTLBuffer
        }

        private struct DynamicEntityTextureKey: Hashable {
            let bitmapCacheIdentifier: String
        }

        /// The cache key belongs to the entire VMT animation (including its
        /// rate), but GPU residency is charged for one selected frame. Draws
        /// share the same clock across shadow, reflection and color passes.
        private final class CachedDynamicEntityTexture {
            let bitmap: GModMetalSurfaceBitmap
            let byteCount: Int
            private var selected: GModMetalSurfaceBitmap
            private var texture: MTLTexture

            init?(bitmap: GModMetalSurfaceBitmap, time: Float, isSRGB: Bool, device: MTLDevice, label: String) {
                let image = bitmap.frame(at:time)
                let format: MTLPixelFormat = isSRGB ? .rgba8Unorm_srgb : .rgba8Unorm
                guard let upload = Self.upload(image, device:device, format:format, label:label) else { return nil }
                self.bitmap = bitmap
                selected = image
                byteCount = image.totalByteCount
                texture = upload
            }

            func frame(at time: Float) -> MTLTexture {
                guard bitmap.animation != nil else { return texture }
                let next = bitmap.frame(at:time)
                // Never overwrite a shared texture still in a submitted command buffer.
                if selected != next, next.totalByteCount == byteCount,
                   let updated = Self.upload(next,device:texture.device,format:texture.pixelFormat,label:texture.label) {
                    selected = next
                    texture = updated
                }
                return texture
            }

            private static func upload(_ bitmap: GModMetalSurfaceBitmap, device: MTLDevice,
                                       format: MTLPixelFormat, label: String?) -> MTLTexture? {
                let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: format, width:bitmap.width, height:bitmap.height,
                    mipmapped:bitmap.mipLevels.count > 1)
                descriptor.mipmapLevelCount = bitmap.mipLevels.count
                descriptor.usage = .shaderRead
                descriptor.storageMode = .shared
                guard let texture = device.makeTexture(descriptor:descriptor) else { return nil }
                for (level, mip) in bitmap.mipLevels.enumerated() {
                    mip.premultipliedRGBA8.withUnsafeBytes { bytes in
                        guard let base = bytes.baseAddress else { return }
                        texture.replace(region:MTLRegionMake2D(0,0,mip.width,mip.height),
                                        mipmapLevel:level, withBytes:base, bytesPerRow:mip.width * 4)
                    }
                }
                texture.label = label
                return texture
            }
        }

        private struct DynamicEntityGeometryFailure {
            let resourceID: GModMetalDynamicEntityResourceID
            let reason: String
        }

        private struct DynamicEntityTextureFailure {
            let bitmap: GModMetalSurfaceBitmap
            let reason: String
        }

        private enum DynamicEntitySceneIssue: CustomStringConvertible {
            case staleGeneration(
                received: GModMetalDynamicEntitySceneGeneration,
                active: GModMetalDynamicEntitySceneGeneration
            )
            case staleRevision(received: UInt64, active: UInt64)
            case geometryCapacity(String)
            case geometryUpload(
                resourceID: GModMetalDynamicEntityResourceID,
                reason: String
            )
            case textureUpload(key: DynamicEntityTextureKey, reason: String)

            var description: String {
                switch self {
                case let .staleGeneration(received, active):
                    return "ignored stale dynamic generation " +
                        "\(Self.label(received)); active is \(Self.label(active))"
                case let .staleRevision(received, active):
                    return "ignored stale dynamic revision \(received); " +
                        "active is \(active)"
                case let .geometryCapacity(reason):
                    return reason
                case let .geometryUpload(resourceID, reason):
                    return "\(Self.resourceLabel(resourceID)): \(reason)"
                case let .textureUpload(key, reason):
                    return "texture \(key.bitmapCacheIdentifier): \(reason)"
                }
            }

            private static func label(
                _ generation: GModMetalDynamicEntitySceneGeneration
            ) -> String {
                "\(generation.application)/\(generation.lane)/" +
                    "\(generation.sourceConnection.rawValue)"
            }

            private static func resourceLabel(
                _ id: GModMetalDynamicEntityResourceID
            ) -> String {
                "\(id.normalizedModelPath)#\(id.checksum):" +
                    "body=\(id.bodyValue):skin=\(id.skinFamilyIndex)"
            }
        }

        private enum DynamicEntityGPUCachePolicy {
            static let maximumGeometryByteCount = 128 * 1_024 * 1_024
            static let maximumTextureCount = 512
            static let maximumTextureByteCount = 64 * 1_024 * 1_024
        }

        private struct DynamicEntityUploadBudget {
            static let maximumResourceCount = 1
            static let maximumByteCount = 16 * 1_024 * 1_024

            private(set) var remainingResourceCount: Int
            private(set) var remainingByteCount: Int

            init(
                maximumResourceCount: Int = Self.maximumResourceCount,
                maximumByteCount: Int = Self.maximumByteCount
            ) {
                remainingResourceCount = maximumResourceCount
                remainingByteCount = maximumByteCount
            }

            mutating func reserve(byteCount: Int) -> Bool {
                guard byteCount >= 0, remainingResourceCount > 0 else {
                    return false
                }
                if byteCount > remainingByteCount {
                    // A resource larger than the ordinary per-frame allowance
                    // is admitted alone so retained data cannot stall forever.
                    guard remainingResourceCount == Self.maximumResourceCount,
                          remainingByteCount == Self.maximumByteCount else {
                        return false
                    }
                    remainingResourceCount = 0
                    remainingByteCount = 0
                    return true
                }
                remainingResourceCount -= 1
                remainingByteCount -= byteCount
                return true
            }
        }

        private struct SurfaceGPUVertex {
            let position: SIMD2<Float>
            let uv: SIMD2<Float>
            let color: SIMD4<Float>
        }

        private struct CachedSurfaceTexture {
            let bitmap: GModMetalSurfaceBitmap
            let texture: MTLTexture
            var frameIdentifier: String? = nil
        }

        private struct CachedWorldLightmap {
            let switches: [Int:Bool]
            let identifier: String
            let width: Int
            let height: Int
            let byteCount: Int
            let texture: MTLTexture
        }

        private struct SurfaceUploadBudget {
            static let maximumTextureCount = 8
            static let maximumByteCount = 8 * 1_024 * 1_024
            static let maximumSingleTextureByteCount = 8 * 1_024 * 1_024

            var remainingTextureCount = SurfaceUploadBudget.maximumTextureCount
            var remainingByteCount = SurfaceUploadBudget.maximumByteCount
            var deferredTextureCount = 0

            mutating func reserve(byteCount: Int) -> Bool {
                guard byteCount >= 0,
                      byteCount <= Self.maximumSingleTextureByteCount,
                      remainingTextureCount > 0,
                      byteCount <= remainingByteCount else {
                    deferredTextureCount += 1
                    return false
                }
                remainingTextureCount -= 1
                remainingByteCount -= byteCount
                return true
            }
        }

        private enum SurfaceTextureCachePolicy {
            static let maximumTextureCount = 2_048
            static let maximumByteCount = 32 * 1_024 * 1_024
        }

        private enum WorldSceneError: Error, CustomStringConvertible {
            case emptyIdentifier
            case emptyVertices
            case mismatchedArrays(positions: Int, normals: Int)
            case convertedArrayMismatch
            case textureCoordinateArrayMismatch
            case lightmapTextureCoordinateArrayMismatch
            case displacementAlphaArrayMismatch
            case emptyIndices
            case incompleteTriangle(indexCount: Int)
            case invalidPosition(index: Int)
            case invalidNormal(index: Int)
            case zeroNormal(index: Int)
            case invalidIndex(index: UInt32, vertexCount: Int)
            case invalidTextureCoordinate(index: Int)
            case invalidLightmapTextureCoordinate(index: Int)
            case invalidDisplacementAlpha(index: Int)
            case invalidMaterialRange(index: Int)
            case invalidTerrainMaterialRange(index: Int)
            case invalidSkyboxRanges
            case invalidSky3DMetadata
            case invalidWaterMaterialRange(index: Int)
            case invalidEnvironmentLighting
            case invalidSunSprite(index: Int)
            case invalidCameraEye
            case invalidCameraFieldOfView
            case invalidCameraForward
            case zeroCameraForward
            case invalidCameraUp
            case degenerateCameraBasis
            case vertexBufferAllocationFailed
            case indexBufferAllocationFailed

            var description: String {
                switch self {
                case .emptyIdentifier:
                    return "mesh identifier is empty"
                case .emptyVertices:
                    return "mesh has no vertices"
                case let .mismatchedArrays(positions, normals):
                    return "position/normal counts differ (\(positions)/\(normals))"
                case .convertedArrayMismatch:
                    return "Source/Metal array counts differ"
                case .textureCoordinateArrayMismatch:
                    return "position/texture-coordinate counts differ"
                case .lightmapTextureCoordinateArrayMismatch:
                    return "position/lightmap-coordinate counts differ"
                case .displacementAlphaArrayMismatch:
                    return "position/displacement-alpha counts differ"
                case .emptyIndices:
                    return "mesh has no indices"
                case let .incompleteTriangle(indexCount):
                    return "index count \(indexCount) is not divisible by three"
                case let .invalidPosition(index):
                    return "vertex \(index) has a non-finite position"
                case let .invalidNormal(index):
                    return "vertex \(index) has a non-finite normal"
                case let .zeroNormal(index):
                    return "vertex \(index) has a zero-length normal"
                case let .invalidIndex(index, vertexCount):
                    return "index \(index) is outside 0..<\(vertexCount)"
                case let .invalidTextureCoordinate(index):
                    return "texture coordinate \(index) is non-finite"
                case let .invalidLightmapTextureCoordinate(index):
                    return "lightmap coordinate \(index) is outside finite 0...1"
                case let .invalidDisplacementAlpha(index):
                    return "displacement alpha \(index) is non-finite"
                case let .invalidMaterialRange(index):
                    return "material range \(index) is invalid or overlaps the index buffer"
                case let .invalidTerrainMaterialRange(index):
                    return "terrain material range \(index) contains invalid Source shader inputs"
                case .invalidSkyboxRanges:
                    return "skybox ranges must contain one named set of six unique faces"
                case .invalidSky3DMetadata:
                    return "3D sky ranges require finite sky_camera origin and positive scale"
                case let .invalidWaterMaterialRange(index):
                    return "water material range \(index) contains non-finite or mismatched Source inputs"
                case .invalidEnvironmentLighting:
                    return "compiled light_environment contains invalid Source world-light values"
                case let .invalidSunSprite(index):
                    return "env_sun sprite \(index) contains invalid entity-driven values"
                case .invalidCameraEye:
                    return "camera eye is non-finite"
                case .invalidCameraFieldOfView:
                    return "camera vertical field of view is outside (0, pi)"
                case .invalidCameraForward:
                    return "camera forward is non-finite"
                case .zeroCameraForward:
                    return "camera forward has zero length"
                case .invalidCameraUp:
                    return "camera up is non-finite"
                case .degenerateCameraBasis:
                    return "camera forward and up do not form a basis"
                case .vertexBufferAllocationFailed:
                    return "Metal vertex-buffer allocation failed"
                case .indexBufferAllocationFailed:
                    return "Metal index-buffer allocation failed"
                }
            }
        }

        private enum WorldLightmapTextureError: Error, CustomStringConvertible {
            case emptyIdentifier
            case invalidDimensions(width: Int, height: Int)
            case capacityExceeded(width: Int, height: Int, byteCount: Int)
            case byteCountMismatch(actual: Int, expected: Int)
            case textureAllocationFailed

            var description: String {
                switch self {
                case .emptyIdentifier:
                    return "lightmap atlas identifier is empty"
                case let .invalidDimensions(width, height):
                    return "lightmap atlas dimensions are invalid (\(width)x\(height))"
                case let .capacityExceeded(width, height, byteCount):
                    return "lightmap atlas \(width)x\(height) / \(byteCount) bytes exceeds " +
                        "the \(GModMetalWorldLightmapAtlas.maximumWidth)x" +
                        "\(GModMetalWorldLightmapAtlas.maximumHeight) / " +
                        "\(GModMetalWorldLightmapAtlas.maximumByteCount)-byte renderer cap"
                case let .byteCountMismatch(actual, expected):
                    return "lightmap atlas has \(actual) bytes; expected \(expected)"
                case .textureAllocationFailed:
                    return "Metal lightmap texture allocation failed"
                }
            }
        }

        private enum WaterRenderTargetError: Error, CustomStringConvertible {
            case invalidDimensions(width: Int, height: Int)
            case colorAllocationFailed(label: String)
            case depthAllocationFailed(label: String)

            var description: String {
                switch self {
                case let .invalidDimensions(width, height):
                    return "water target dimensions are invalid (\(width)x\(height))"
                case let .colorAllocationFailed(label):
                    return "failed to allocate \(label) water color target"
                case let .depthAllocationFailed(label):
                    return "failed to allocate \(label) water depth target"
                }
            }
        }

        private var pendingWorldScene:
            PendingWorldScene?

        private var pendingSurfaceScene:
            PendingSurfaceScene?

        private var pendingDynamics: SourceDynamicsFrame?
        private var activeDynamics: SourceDynamicsFrame = .empty
        private var pendingDynamicEntityScene:
            PendingDynamicEntityScene?

        private var pendingFirstPersonViewModelScene:
            PendingFirstPersonViewModelScene?

        /// Accessed only by MTKView's serialized draw callback.
        private let cameraCapture: GModCameraCapture?
        private var activeWorldScene:
            GModMetalWorldScene?

        /// Accessed only by MTKView's serialized draw callback.
        private var activeDynamicEntityScene:
            GModMetalDynamicEntityScene? { didSet { pruneAuthoredStudioCubes() } }

        /// Source-authored `c_*.mdl` resource rendered in its own camera-space
        /// depth lifetime after the completed world and before VGUI.
        private var activeFirstPersonViewModelScene:
            GModMetalFirstPersonViewModelScene? { didSet { pruneAuthoredStudioCubes() } }

        private var cachedFirstPersonViewModelGeometry:
            CachedDynamicEntityGeometry?
        private var cachedFirstPersonHandsGeometry: CachedDynamicEntityGeometry?

        private var cachedFirstPersonViewModelTextures:
            [DynamicEntityTextureKey: CachedDynamicEntityTexture] = [:]

        private var firstPersonViewModelIssue: String?

        private var lastFirstPersonViewModelRangeDrawCount = 0

        private var cachedDynamicEntityGeometry:
            [GModMetalDynamicEntityResourceID: CachedDynamicEntityGeometry] = [:]

        private var cachedDynamicEntityGeometryByteCount = 0

        private var dynamicEntityGeometryFailures:
            [GModMetalDynamicEntityResourceID: DynamicEntityGeometryFailure] = [:]

        private var cachedDynamicEntityTextures:
            [DynamicEntityTextureKey: CachedDynamicEntityTexture] = [:]

        private var cachedDynamicEntityTextureOrder:
            [DynamicEntityTextureKey] = []

        private var cachedDynamicEntityTextureByteCount = 0

        private var dynamicEntityTextureFailures:
            [DynamicEntityTextureKey: DynamicEntityTextureFailure] = [:]

        private var dynamicEntitySceneIssue: DynamicEntitySceneIssue?

        private var lastDynamicEntityInstanceDrawCount = 0
        private var drawnPropIDs = Set<SourceCanonicalEntityIdentity>()

        private var lastDynamicEntityRangeDrawCount = 0

        private var lastDynamicEntityCheckerRangeCount = 0

        /// Accessed only by MTKView's serialized draw callback.
        private var cachedWorldMesh:
            CachedWorldMesh?

        private var cachedWorldTextures:
            [String: CachedSurfaceTexture] = [:]

        private var lastPrunedTextureCount = 0
        private var cachedWorldLightmap:
            CachedWorldLightmap?

        /// Serialized render-callback workspace for ordinary model-zero PVS
        /// and frustum selection. Its buffers survive camera-only scenes.
        private let auxiliaryVisibilityWorkspace = GModMetalWorldVisibilityWorkspace()
        private let worldVisibilityWorkspace =
            GModMetalWorldVisibilityWorkspace()

        /// Separate cache because Source's 3D sky uses a fixed sky-camera PVS
        /// origin and scaled clip planes while sharing the ordinary view basis.
        private let sky3DVisibilityWorkspace =
            GModMetalWorldVisibilityWorkspace()

        /// Full-resolution Source water views. These are rebuilt only when the
        /// physical drawable or attachment formats change.
        private var postProcess: GModMetalPostProcess?
        private var luaRenderer: GModMetalLuaRenderer?
        private var linearScene: MTLTexture?
        private func sceneTarget(device: MTLDevice, width: Int, height: Int) -> MTLTexture? {
            if let cached = linearScene, cached.width == width && cached.height == height { return cached }
            let d = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat:GModMetalWorldColorSpaceContract.scenePixelFormat,
                width:width,height:height,mipmapped:false)
            d.storageMode = .private
            d.usage = [.renderTarget,.shaderRead]
            linearScene = device.makeTexture(descriptor:d)
            linearScene?.label = "Linear HDR world"
            return linearScene
        }
        private var cachedWaterRenderTargets:
            CachedWaterRenderTargets?
        private var requestedWaterViewport: SIMD2<Int>?

        private var worldSceneIssue:
            String?

        private var worldLightmapIssue:
            String?

        private var rendererSetupFailureReason:
            GModMetalWorldRendererFailureReason?

        private var worldTextureUploadFailureReason:
            GModMetalWorldRendererFailureReason?

        /// Accessed only by MTKView's serialized draw callback.
        private var activeSurfaceScene:
            GModMetalSurfaceScene?

        /// Accessed only by MTKView's serialized draw callback.
        private var cachedSurfaceTextures:
            [String: CachedSurfaceTexture] = [:]

        /// Least-recently-used keys, oldest first. Accessed only by the
        /// serialized MTKView draw callback.
        private var cachedSurfaceTextureOrder:
            [String] = []

        private var cachedSurfaceTextureByteCount = 0

        private var surfaceSceneIssue:
            String?

        private var lastSurfaceDrawCount = 0

        private var lastWorldTexturedRangeCount = 0

        private var lastWorldMissingMaterialRangeCount = 0

        private var lastWorldPendingTextureRangeCount = 0

        private var lastWorldLightmappedRangeCount = 0

        private var lastWorldVisibilityMetrics:
            GModMetalWorldVisibilityMetrics?

        private var lastWorldVisibilityWasFailOpen = false

        private var lastSkyboxRenderedFaceCount = 0

        private var lastSkyboxMissingFaceCount = 0

        private var lastSkyboxPendingFaceCount = 0
        private var lastSky3DTriangles = 0
        private var lastSkyPropTriangles = 0

        private var lastWaterRenderedRangeCount = 0

        private var lastWaterNormalMappedRangeCount = 0

        private var lastWaterMissingMaterialRangeCount = 0

        private var lastWaterPendingNormalRangeCount = 0

        private var lastWaterRenderTargetRangeCount = 0

        private var waterRenderTargetIssue: String?

        private var lastSurfaceDroppedDrawCount = 0

        private var lastFrameTime =
            CACurrentMediaTime()

        private var statsElapsed:
            Double = 0

        private var statsFrames:
            UInt64 = 0

        private var statsTicks:
            UInt64 = 0

        private var deviceName =
            "Unknown GPU"

        @MainActor
        init(
            stats: Binding<String>,
            worldScene: GModMetalWorldScene?,
            dynamicEntityScene: GModMetalDynamicEntityScene? = nil,
            dynamics: SourceDynamicsFrame = .empty,
            firstPersonViewModelScene:
                GModMetalFirstPersonViewModelScene? = nil,
            surfaceScene: GModMetalSurfaceScene? = nil,
            cameraCapture: GModCameraCapture? = nil,
            onFrame: @escaping @Sendable (GModMetalFrameRequest) -> Void,
            onWorldFrameEvent: @escaping @Sendable
                (GModMetalWorldFrameEvent) -> Void,
            onWorldFramePresented: @escaping @Sendable (String) -> Void
        ) {
            statsSink = StatsSink(stats: stats)
            self.cameraCapture = cameraCapture
            self.onFrame = onFrame
            worldFramePresentationSink = WorldFramePresentationSink(
                eventCallback: onWorldFrameEvent,
                legacyPresentationCallback: onWorldFramePresented
            )
            if let worldScene {
                pendingWorldScene = .replace(worldScene)
            } else {
                pendingWorldScene = .clear
            }
            if let surfaceScene {
                pendingSurfaceScene = .replace(surfaceScene)
            } else {
                pendingSurfaceScene = .clear
            }
            pendingDynamics = dynamics
            if let dynamicEntityScene {
                pendingDynamicEntityScene = .replace(dynamicEntityScene)
            } else {
                pendingDynamicEntityScene = .clear
            }
            if let firstPersonViewModelScene {
                pendingFirstPersonViewModelScene =
                    .replace(firstPersonViewModelScene)
            } else {
                pendingFirstPersonViewModelScene = .clear
            }
        }

        func setup(
            device: MTLDevice,
            colorPixelFormat: MTLPixelFormat,
            depthPixelFormat: MTLPixelFormat
        ) {

            rendererSetupFailureReason = nil

            deviceName =
                device.name

            guard
                let queue =
                    device.makeCommandQueue()
            else {

                recordRendererSetupFailure(
                    "Failed to create Metal command queue"
                )

                return
            }

            commandQueue =
                queue

            do {

                let library = try Self.shaderCache.library(for: device, source: Self.shaderSource)

                postProcess = GModMetalPostProcess(device: device, library: library)
                luaRenderer = GModMetalLuaRenderer(device: device, library: library)

                guard
                let worldVertexFunction =
                        library.makeFunction(
                            name:
                                "worldVertexMain"
                        ),

                    let shadowReceiver = library.makeFunction(name: "padShadowReceiver"),
                    let studioReceiver = library.makeFunction(name: "padStudioShadowReceiver"),
                    let worldCutout = library.makeFunction(name: "padWorldShadowCutout"),
                    let shadowCutout = library.makeFunction(name: "padShadowCutout"),
                    let propCutout = library.makeFunction(name: "padPropShadowCutout"),
                    let sandboxVertex = library.makeFunction(name:"padSandboxVertex"),
                    let sandboxFragment = library.makeFunction(name:"padSandboxFragment"),
                    let toolVertex = library.makeFunction(name:"padToolVertex"),
                    let toolFragment = library.makeFunction(name:"padToolFragment"),
                    let studioVertex = library.makeFunction(name: "padStudioVertexMain"),
                let rigRefractVertex = library.makeFunction(name:"padStudioRefractVertexMain"),
                let refractFragment = library.makeFunction(name:"padStudioRefractFragmentMain"),
                let studioFragment = library.makeFunction(name: "padStudioFragmentMain"),
                let emissiveFragment = library.makeFunction(name:"padRigidEmissiveMain"),
                let rigEmissiveFragment = library.makeFunction(name:"padRigEmissiveMain"),
                    let dynamicEntityVertexFunction =
                        library.makeFunction(
                            name:
                                "dynamicEntityVertexMain"
                        ),

                    let firstPersonViewModelVertexFunction =
                        library.makeFunction(
                            name: "firstPersonViewModelVertexMain"
                        ),

                    let glassFragmentFunction = library.makeFunction(name: "padReflectiveGlass"),
                    let worldFragmentFunction =
                        library.makeFunction(
                            name:
                                "worldFragmentMain"
                        ),

                    let worldTexturedFragmentFunction =
                        library.makeFunction(
                            name:
                                "worldTexturedFragmentMain"
                        ),

                    let firstPersonViewModelTexturedFragmentFunction =
                        library.makeFunction(
                            name: "firstPersonViewModelTexturedFragmentMain"
                        ),

                    let dynamicEntityTexturedFragmentFunction =
                        library.makeFunction(
                            name: "dynamicEntityTexturedFragmentMain"
                        ),

                    let dynamicEntityColorFragmentFunction =
                        library.makeFunction(
                            name: "dynamicEntityColorFragmentMain"
                        ),

                    let worldLightmappedFragmentFunction =
                        library.makeFunction(
                            name:
                                "worldLightmappedFragmentMain"
                        ),

                    let worldTexturedLightmappedFragmentFunction =
                        library.makeFunction(
                            name:
                                "worldTexturedLightmappedFragmentMain"
                        ),

                    let worldMissingMaterialFragmentFunction =
                        library.makeFunction(
                            name:
                                "worldMissingMaterialFragmentMain"
                        ),

                    let dynamicEntityMissingMaterialFragmentFunction =
                        library.makeFunction(
                            name: "dynamicEntityMissingMaterialFragmentMain"
                        ),

                    let worldSkyboxFragmentFunction =
                        library.makeFunction(
                            name:
                                "worldSkyboxFragmentMain"
                        ),

                    let worldSunSpriteVertexFunction =
                        library.makeFunction(
                            name: "worldSunSpriteVertexMain"
                        ),

                    let worldSunSpriteFragmentFunction =
                        library.makeFunction(
                            name: "worldSunSpriteFragmentMain"
                        ),

                    let worldWaterVertexFunction =
                        library.makeFunction(name:"worldWaterVertexMain"),

                    let worldWaterSolidFragmentFunction =
                        library.makeFunction(
                            name:
                                "worldWaterSolidFragmentMain"
                        ),

                    let worldWaterNormalFragmentFunction =
                        library.makeFunction(
                            name:
                                "worldWaterNormalFragmentMain"
                        ),

                    let worldWaterCompositeSolidFragmentFunction =
                        library.makeFunction(
                            name: "worldWaterCompositeSolidFragmentMain"
                        ),

                    let worldWaterCompositeNormalFragmentFunction =
                        library.makeFunction(
                            name: "worldWaterCompositeNormalFragmentMain"
                        ),

                    let worldSceneCopyVertexFunction =
                        library.makeFunction(name: "worldSceneCopyVertexMain"),

                    let worldSceneCopyFragmentFunction =
                        library.makeFunction(name: "worldSceneCopyFragmentMain"),

                    let surfaceVertexFunction =
                        library.makeFunction(
                            name:
                                "surfaceVertexMain"
                        ),

                    let surfaceSolidFragmentFunction =
                        library.makeFunction(
                            name:
                                "surfaceSolidFragmentMain"
                        ),

                    let surfaceTexturedFragmentFunction =
                        library.makeFunction(
                            name:
                                "surfaceTexturedFragmentMain"
                        )
                else {

                    recordRendererSetupFailure(
                        "Metal shader functions missing"
                    )

                    return
                }

                let sceneFormat = GModMetalWorldColorSpaceContract.scenePixelFormat
                let worldDescriptor =
                    MTLRenderPipelineDescriptor()

                worldDescriptor.vertexFunction =
                    worldVertexFunction

                worldDescriptor.fragmentFunction =
                    worldFragmentFunction

                worldDescriptor
                    .colorAttachments[0]
                    .pixelFormat =
                        sceneFormat

                worldDescriptor.depthAttachmentPixelFormat =
                    depthPixelFormat

                worldPipeline =
                    try device
                        .makeRenderPipelineState(
                            descriptor:
                                worldDescriptor
                        )

                let worldTexturedDescriptor =
                    MTLRenderPipelineDescriptor()
                worldTexturedDescriptor.vertexFunction = worldVertexFunction
                worldTexturedDescriptor.fragmentFunction =
                    worldTexturedFragmentFunction
                worldTexturedDescriptor.colorAttachments[0].pixelFormat =
                    sceneFormat
                worldTexturedDescriptor.depthAttachmentPixelFormat =
                    depthPixelFormat
                worldTexturedPipeline = try device.makeRenderPipelineState(
                    descriptor: worldTexturedDescriptor
                )

                let worldLightmappedDescriptor = MTLRenderPipelineDescriptor()
                worldLightmappedDescriptor.vertexFunction = worldVertexFunction
                worldLightmappedDescriptor.fragmentFunction =
                    worldLightmappedFragmentFunction
                worldLightmappedDescriptor.colorAttachments[0].pixelFormat =
                    sceneFormat
                worldLightmappedDescriptor.depthAttachmentPixelFormat =
                    depthPixelFormat
                worldLightmappedPipeline = try device.makeRenderPipelineState(
                    descriptor: worldLightmappedDescriptor
                )

                let worldTexturedLightmappedDescriptor =
                    MTLRenderPipelineDescriptor()
                worldTexturedLightmappedDescriptor.vertexFunction = worldVertexFunction
                worldTexturedLightmappedDescriptor.fragmentFunction =
                    worldTexturedLightmappedFragmentFunction
                worldTexturedLightmappedDescriptor.colorAttachments[0].pixelFormat =
                    sceneFormat
                worldTexturedLightmappedDescriptor.depthAttachmentPixelFormat =
                    depthPixelFormat
                worldTexturedLightmappedPipeline = try device.makeRenderPipelineState(
                    descriptor: worldTexturedLightmappedDescriptor
                )

                func blendedWorld(_ d: MTLRenderPipelineDescriptor, additive: Bool = false) throws -> MTLRenderPipelineState {
                    let c = d.colorAttachments[0]!
                    c.isBlendingEnabled = true
                    // BT_ADD produces alpha 1, BT_BLENDADD uses surface alpha.
                    c.sourceRGBBlendFactor = .sourceAlpha
                    c.destinationRGBBlendFactor = additive ? .one : .oneMinusSourceAlpha
                    c.sourceAlphaBlendFactor = additive ? .zero : .one
                    c.destinationAlphaBlendFactor = additive ? .one : .oneMinusSourceAlpha
                    return try device.makeRenderPipelineState(descriptor:d)
                }
                alphaWorldPipeline = try blendedWorld(worldTexturedDescriptor)
                alphaWorldLightmappedPipeline = try blendedWorld(worldTexturedLightmappedDescriptor)
                additiveWorldPipeline = try blendedWorld(worldTexturedDescriptor, additive: true)
                additiveWorldLightmappedPipeline = try blendedWorld(worldTexturedLightmappedDescriptor, additive: true)

                let glass = MTLRenderPipelineDescriptor()
                glass.vertexFunction = worldVertexFunction
                glass.fragmentFunction = glassFragmentFunction
                glass.colorAttachments[0].pixelFormat = sceneFormat
                glass.depthAttachmentPixelFormat = depthPixelFormat
                glassPipeline = try device.makeRenderPipelineState(descriptor:glass)
                let blendedGlass = glass.colorAttachments[0]!
                blendedGlass.isBlendingEnabled = true
                blendedGlass.sourceRGBBlendFactor = .sourceAlpha
                blendedGlass.destinationRGBBlendFactor = .oneMinusSourceAlpha
                blendedGlass.sourceAlphaBlendFactor = .one
                blendedGlass.destinationAlphaBlendFactor = .oneMinusSourceAlpha
                translucentGlassPipeline = try device.makeRenderPipelineState(descriptor:glass)

                let worldMissingDescriptor = MTLRenderPipelineDescriptor()
                worldMissingDescriptor.vertexFunction = worldVertexFunction
                worldMissingDescriptor.fragmentFunction =
                    worldMissingMaterialFragmentFunction
                worldMissingDescriptor.colorAttachments[0].pixelFormat =
                    sceneFormat
                worldMissingDescriptor.depthAttachmentPixelFormat =
                    depthPixelFormat
                worldMissingMaterialPipeline = try device.makeRenderPipelineState(
                    descriptor: worldMissingDescriptor
                )

                func makeDynamicEntityPipelinePair(
                    blendMode: GModMetalDynamicEntityBlendMode
                ) throws -> DynamicEntityPipelinePair {
                    let texturedDescriptor =
                        Self.makeDynamicEntityPipelineDescriptor(
                            vertexFunction: dynamicEntityVertexFunction,
                            fragmentFunction:
                                dynamicEntityTexturedFragmentFunction,
                            blendMode: blendMode,
                            colorPixelFormat: sceneFormat,
                            depthPixelFormat: depthPixelFormat
                        )
                    let missingDescriptor =
                        Self.makeDynamicEntityPipelineDescriptor(
                            vertexFunction: dynamicEntityVertexFunction,
                            fragmentFunction:
                                dynamicEntityMissingMaterialFragmentFunction,
                            blendMode: blendMode,
                            colorPixelFormat: sceneFormat,
                            depthPixelFormat: depthPixelFormat
                        )
                    return try DynamicEntityPipelinePair(
                        textured: device.makeRenderPipelineState(
                            descriptor: texturedDescriptor
                        ),
                        missingMaterial: device.makeRenderPipelineState(
                            descriptor: missingDescriptor
                        )
                    )
                }
                func studioPipeline(_ blend: GModMetalDynamicEntityBlendMode) throws -> MTLRenderPipelineState {
                    try device.makeRenderPipelineState(descriptor: Self.makeDynamicEntityPipelineDescriptor(
                        vertexFunction: studioVertex, fragmentFunction: studioFragment, blendMode: blend,
                        colorPixelFormat: sceneFormat, depthPixelFormat: depthPixelFormat))
                }
                // A depth-only Studio pipeline retains alpha-tested holes.
                // Opaque single-transform props require no fragment stage.
                let caster = MTLRenderPipelineDescriptor()
                caster.vertexFunction = studioVertex
                caster.fragmentFunction = shadowCutout
                caster.depthAttachmentPixelFormat = .depth32Float
                let studioDepth = try device.makeRenderPipelineState(descriptor:caster)
                caster.vertexFunction = dynamicEntityVertexFunction
                caster.fragmentFunction = nil
                let propDepth = try device.makeRenderPipelineState(descriptor:caster)
                caster.fragmentFunction = propCutout
                let propCutoutDepth = try device.makeRenderPipelineState(descriptor:caster)
                caster.fragmentFunction = nil
                caster.vertexFunction = worldVertexFunction
                let worldDepth = try device.makeRenderPipelineState(descriptor:caster)
                caster.fragmentFunction = worldCutout
                let maskedDepth = try device.makeRenderPipelineState(descriptor:caster)
                // OFF and sky passes still need legal Metal resource bindings.
                let dummy = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba8Unorm,
                    width:1,height:1,mipmapped:false)
                dummy.storageMode = .private
                dummy.usage = .shaderRead
                emptyCookie = device.makeTexture(descriptor:dummy)
                dummy.pixelFormat = .depth32Float
                emptyDepth = device.makeTexture(descriptor:dummy)
                guard emptyCookie != nil, emptyDepth != nil else { throw ProjectorError.allocation }
                let receiver = MTLRenderPipelineDescriptor()
                receiver.vertexFunction = worldVertexFunction
                receiver.fragmentFunction = shadowReceiver
                receiver.depthAttachmentPixelFormat = depthPixelFormat
                let modulation = receiver.colorAttachments[0]!
                modulation.pixelFormat = sceneFormat
                modulation.isBlendingEnabled = true
                modulation.sourceRGBBlendFactor = .zero
                modulation.destinationRGBBlendFactor = .sourceColor
                modulation.sourceAlphaBlendFactor = .zero
                modulation.destinationAlphaBlendFactor = .one
                let equal = MTLDepthStencilDescriptor()
                equal.depthCompareFunction = .equal
                equal.isDepthWriteEnabled = false
                if let equalState = device.makeDepthStencilState(descriptor:equal) {
                    let worldPass = try device.makeRenderPipelineState(descriptor:receiver)
                    receiver.vertexFunction = dynamicEntityVertexFunction
                    let propPass = try device.makeRenderPipelineState(descriptor:receiver)
                    receiver.vertexFunction = studioVertex
                    receiver.fragmentFunction = studioReceiver
                    let rigPass = try device.makeRenderPipelineState(descriptor:receiver)
                    shadowPipelines = ShadowPipelines(world:worldDepth,masked:maskedDepth,
                        studio:studioDepth,prop:propDepth,propCutout:propCutoutDepth,receiver:worldPass,
                        propReceiver:propPass,studioReceiver:rigPass,equalDepth:equalState)
                }

                func sandboxPipeline(_ blend: GModMetalDynamicEntityBlendMode) throws -> MTLRenderPipelineState {
                    try device.makeRenderPipelineState(descriptor: Self.makeDynamicEntityPipelineDescriptor(
                        vertexFunction:sandboxVertex,fragmentFunction:sandboxFragment,blendMode:blend,
                        colorPixelFormat:sceneFormat,depthPixelFormat:depthPixelFormat))
                }

                func toolPipeline(_ blend: GModMetalDynamicEntityBlendMode, modulate: Bool = false) throws -> MTLRenderPipelineState {
                    let descriptor = Self.makeDynamicEntityPipelineDescriptor(
                        vertexFunction: toolVertex, fragmentFunction: toolFragment, blendMode: blend,
                        colorPixelFormat: sceneFormat, depthPixelFormat: depthPixelFormat)
                    if modulate {
                        let color = descriptor.colorAttachments[0]!
                        color.sourceRGBBlendFactor = .destinationColor
                        color.destinationRGBBlendFactor = .sourceColor
                        color.sourceAlphaBlendFactor = .zero
                        color.destinationAlphaBlendFactor = .one
                    }
                    return try device.makeRenderPipelineState(descriptor: descriptor)
                }

                func refractPipelines(vertex: MTLFunction, format: MTLPixelFormat) throws -> RefractionPipelines {
                    func make(_ blend: GModMetalDynamicEntityBlendMode,
                              masked: Bool = false, write: Bool = false,
                              reflection: Bool = false) throws -> MTLRenderPipelineState {
                        let d = Self.makeDynamicEntityPipelineDescriptor(
                            vertexFunction:vertex, fragmentFunction:refractFragment, blendMode:blend,
                            colorPixelFormat:format,depthPixelFormat:depthPixelFormat)
                        let c = d.colorAttachments[0]!
                        if masked {
                            c.sourceRGBBlendFactor = .oneMinusSourceAlpha
                            c.destinationRGBBlendFactor = .sourceAlpha
                        } else if reflection {
                            c.sourceRGBBlendFactor = .one
                            c.destinationRGBBlendFactor = .one
                        }
                        if !write {
                        c.writeMask = [.red,.green,.blue]
                    } else if blend == .additive {
                        // The ordinary additive descriptor preserves destination
                        // alpha. FORCEALPHAWRITE explicitly overrides that rule.
                        c.sourceAlphaBlendFactor = .one
                        c.destinationAlphaBlendFactor = .zero
                    }
                        return try device.makeRenderPipelineState(descriptor:d)
                    }
                    return try RefractionPipelines(
                        opaque:make(.opaque,write:true), cutout:make(.opaque), alpha:make(.sourceAlpha),
                        additive:make(.additive), masked:make(.sourceAlpha,masked:true),
                        reflection:make(.additive,reflection:true),
                        alphaWrite:make(.sourceAlpha,write:true), additiveWrite:make(.additive,write:true),
                        maskedWrite:make(.sourceAlpha,masked:true,write:true),
                        equal:device.makeDepthStencilState(descriptor:equal))
                }
                rigRefraction = try refractPipelines(vertex:rigRefractVertex,format:sceneFormat)
                modelRefraction = try refractPipelines(vertex:dynamicEntityVertexFunction,format:sceneFormat)
                viewRefraction = try refractPipelines(vertex:firstPersonViewModelVertexFunction,format:colorPixelFormat)
                func emissivePipeline(_ vertex: MTLFunction, _ fragment: MTLFunction,
                                      _ format: MTLPixelFormat) throws -> MTLRenderPipelineState {
                    let d = Self.makeDynamicEntityPipelineDescriptor(vertexFunction:vertex,
                        fragmentFunction:fragment,blendMode:.additive,colorPixelFormat:format,
                        depthPixelFormat:depthPixelFormat)
                    d.colorAttachments[0].sourceRGBBlendFactor = .one
                    d.colorAttachments[0].writeMask = [.red,.green,.blue]
                    return try device.makeRenderPipelineState(descriptor:d)
                }
                viewEmissivePipeline = try emissivePipeline(firstPersonViewModelVertexFunction,
                                                            emissiveFragment,colorPixelFormat)
                func modulationPipelines(_ vertex: MTLFunction, _ fragment: MTLFunction,
                                         _ format: MTLPixelFormat) throws -> StudioModulatePipelines {
                    func make(_ twice: Bool) throws -> MTLRenderPipelineState {
                        let d = Self.makeDynamicEntityPipelineDescriptor(
                            vertexFunction: vertex, fragmentFunction: fragment, blendMode: .sourceAlpha,
                            colorPixelFormat: format, depthPixelFormat: depthPixelFormat)
                        let c = d.colorAttachments[0]!
                        c.sourceRGBBlendFactor = .destinationColor
                        c.destinationRGBBlendFactor = twice ? .sourceColor : .zero
                        c.writeMask = [.red, .green, .blue]
                        return try device.makeRenderPipelineState(descriptor: d)
                    }
                    return try StudioModulatePipelines(multiply: make(false), doubleMultiply: make(true))
                }
                dynamicEntityPipelines = try DynamicEntityRenderPipelines(
                    rigidModulate: modulationPipelines(dynamicEntityVertexFunction, dynamicEntityTexturedFragmentFunction, sceneFormat),
                    rigModulate: modulationPipelines(studioVertex, studioFragment, sceneFormat),
                    foregroundModulate: modulationPipelines(firstPersonViewModelVertexFunction, firstPersonViewModelTexturedFragmentFunction, colorPixelFormat),
                    sandbox: sandboxPipeline(.opaque),
                    sandboxBeam: sandboxPipeline(.additive),
                    toolAlpha: toolPipeline(.sourceAlpha),
                    toolModulate: toolPipeline(.sourceAlpha, modulate: true),
                    toolAdd: toolPipeline(.additive),
                    rigidEmissive: emissivePipeline(dynamicEntityVertexFunction,emissiveFragment,sceneFormat),
                    rigEmissive: emissivePipeline(studioVertex,rigEmissiveFragment,sceneFormat),
                    studioOpaque: studioPipeline(.opaque),
                    studioAlpha: studioPipeline(.sourceAlpha),
                    studioAdditive: studioPipeline(.additive),
                    opaque: makeDynamicEntityPipelinePair(
                        blendMode: .opaque
                    ),
                    sourceAlpha: makeDynamicEntityPipelinePair(
                        blendMode: .sourceAlpha
                    ),
                    sourceColorAlpha: device.makeRenderPipelineState(
                        descriptor: Self.makeDynamicEntityPipelineDescriptor(
                            vertexFunction: dynamicEntityVertexFunction,
                            fragmentFunction: dynamicEntityColorFragmentFunction,
                            blendMode: .sourceAlpha,
                            colorPixelFormat: sceneFormat,
                            depthPixelFormat: depthPixelFormat
                        )
                    ),
                    additive: makeDynamicEntityPipelinePair(
                        blendMode: .additive
                    )
                )

                let firstPersonViewModelDescriptor =
                    MTLRenderPipelineDescriptor()
                firstPersonViewModelDescriptor.vertexFunction =
                    firstPersonViewModelVertexFunction
                firstPersonViewModelDescriptor.fragmentFunction =
                    firstPersonViewModelTexturedFragmentFunction
                firstPersonViewModelDescriptor.colorAttachments[0].pixelFormat =
                    colorPixelFormat
                firstPersonViewModelDescriptor.depthAttachmentPixelFormat =
                    depthPixelFormat
                firstPersonViewModelTexturedPipeline =
                    try device.makeRenderPipelineState(
                        descriptor: firstPersonViewModelDescriptor
                    )

                func blendedViewModel(_ mode: GModMetalDynamicEntityBlendMode) throws -> MTLRenderPipelineState {
                    try device.makeRenderPipelineState(descriptor: Self.makeDynamicEntityPipelineDescriptor(
                        vertexFunction: firstPersonViewModelVertexFunction,
                        fragmentFunction: firstPersonViewModelTexturedFragmentFunction,
                        blendMode: mode, colorPixelFormat: colorPixelFormat,
                        depthPixelFormat: depthPixelFormat
                    ))
                }
                firstPersonAlphaPipeline = try blendedViewModel(.sourceAlpha)
                firstPersonAdditivePipeline = try blendedViewModel(.additive)

                let worldSkyboxDescriptor = MTLRenderPipelineDescriptor()
                worldSkyboxDescriptor.vertexFunction = worldVertexFunction
                worldSkyboxDescriptor.fragmentFunction = worldSkyboxFragmentFunction
                worldSkyboxDescriptor.colorAttachments[0].pixelFormat =
                    sceneFormat
                worldSkyboxDescriptor.depthAttachmentPixelFormat =
                    depthPixelFormat
                worldSkyboxPipeline = try device.makeRenderPipelineState(
                    descriptor: worldSkyboxDescriptor
                )

                let worldSunSpriteDescriptor =
                    Self.makeWorldSunSpritePipelineDescriptor(
                        vertexFunction: worldSunSpriteVertexFunction,
                        fragmentFunction: worldSunSpriteFragmentFunction,
                        colorPixelFormat: sceneFormat,
                        depthPixelFormat: depthPixelFormat
                    )
                worldSunSpritePipeline = try device.makeRenderPipelineState(
                    descriptor: worldSunSpriteDescriptor
                )

                let worldWaterSolidDescriptor =
                    Self.makeWorldWaterPipelineDescriptor(
                        vertexFunction: worldWaterVertexFunction,
                        fragmentFunction: worldWaterSolidFragmentFunction,
                        colorPixelFormat: sceneFormat,
                        depthPixelFormat: depthPixelFormat
                    )
                worldWaterSolidPipeline = try device.makeRenderPipelineState(
                    descriptor: worldWaterSolidDescriptor
                )

                let worldWaterNormalDescriptor =
                    Self.makeWorldWaterPipelineDescriptor(
                        vertexFunction: worldWaterVertexFunction,
                        fragmentFunction: worldWaterNormalFragmentFunction,
                        colorPixelFormat: sceneFormat,
                        depthPixelFormat: depthPixelFormat
                    )
                worldWaterNormalPipeline = try device.makeRenderPipelineState(
                    descriptor: worldWaterNormalDescriptor
                )

                let worldWaterCompositeSolidDescriptor =
                    Self.makeWorldWaterPipelineDescriptor(
                        vertexFunction: worldWaterVertexFunction,
                        fragmentFunction:
                            worldWaterCompositeSolidFragmentFunction,
                        colorPixelFormat: sceneFormat,
                        depthPixelFormat: depthPixelFormat
                    )
                worldWaterCompositeSolidPipeline =
                    try device.makeRenderPipelineState(
                        descriptor: worldWaterCompositeSolidDescriptor
                    )

                let worldWaterCompositeNormalDescriptor =
                    Self.makeWorldWaterPipelineDescriptor(
                        vertexFunction: worldWaterVertexFunction,
                        fragmentFunction:
                            worldWaterCompositeNormalFragmentFunction,
                        colorPixelFormat: sceneFormat,
                        depthPixelFormat: depthPixelFormat
                    )
                worldWaterCompositeNormalPipeline =
                    try device.makeRenderPipelineState(
                        descriptor: worldWaterCompositeNormalDescriptor
                    )

                let worldSceneCopyDescriptor = MTLRenderPipelineDescriptor()
                worldSceneCopyDescriptor.vertexFunction =
                    worldSceneCopyVertexFunction
                worldSceneCopyDescriptor.fragmentFunction =
                    worldSceneCopyFragmentFunction
                worldSceneCopyDescriptor.colorAttachments[0].pixelFormat =
                    colorPixelFormat
                worldSceneCopyDescriptor.depthAttachmentPixelFormat =
                    depthPixelFormat
                worldSceneCopyPipeline = try device.makeRenderPipelineState(
                    descriptor: worldSceneCopyDescriptor
                )

                let surfaceSolidDescriptor =
                    Self.makeSurfacePipelineDescriptor(
                        vertexFunction: surfaceVertexFunction,
                        fragmentFunction: surfaceSolidFragmentFunction,
                        colorPixelFormat: colorPixelFormat,
                        depthPixelFormat: depthPixelFormat
                    )

                surfaceSolidPipeline =
                    try device.makeRenderPipelineState(
                        descriptor: surfaceSolidDescriptor
                    )

                let surfaceTexturedDescriptor =
                    Self.makeSurfacePipelineDescriptor(
                        vertexFunction: surfaceVertexFunction,
                        fragmentFunction: surfaceTexturedFragmentFunction,
                        colorPixelFormat: colorPixelFormat,
                        depthPixelFormat: depthPixelFormat
                    )

                surfaceTexturedPipeline =
                    try device.makeRenderPipelineState(
                        descriptor: surfaceTexturedDescriptor
                    )

                let depthDescriptor =
                    MTLDepthStencilDescriptor()

                depthDescriptor.depthCompareFunction =
                    .less

                depthDescriptor.isDepthWriteEnabled =
                    true

                guard
                    let depthState =
                        device.makeDepthStencilState(
                            descriptor:
                                depthDescriptor
                        )
                else {
                    recordRendererSetupFailure(
                        "Failed to create Metal depth state"
                    )
                    return
                }

                self.depthState = depthState

                let skyboxDepthDescriptor = MTLDepthStencilDescriptor()
                skyboxDepthDescriptor.depthCompareFunction =
                    GModMetalSkyboxRenderContract.depthCompareAlwaysPasses
                        ? .always
                        : .less
                skyboxDepthDescriptor.isDepthWriteEnabled =
                    GModMetalSkyboxRenderContract.depthWritesEnabled
                guard let skyboxDepthState = device.makeDepthStencilState(
                    descriptor: skyboxDepthDescriptor
                ) else {
                    recordRendererSetupFailure(
                        "Failed to create Metal skybox depth state"
                    )
                    return
                }
                self.skyboxDepthState = skyboxDepthState

                let waterDepthDescriptor = MTLDepthStencilDescriptor()
                waterDepthDescriptor.depthCompareFunction = .less
                waterDepthDescriptor.isDepthWriteEnabled = false
                guard let waterDepthState = device.makeDepthStencilState(
                    descriptor: waterDepthDescriptor
                ) else {
                    recordRendererSetupFailure(
                        "Failed to create Metal water depth state"
                    )
                    return
                }
                self.waterDepthState = waterDepthState
                // The opaque base may already have written exactly this depth.
                let glowDepth = MTLDepthStencilDescriptor()
                glowDepth.depthCompareFunction = .lessEqual
                glowDepth.isDepthWriteEnabled = false
                guard let glowState = device.makeDepthStencilState(descriptor:glowDepth) else {
                    recordRendererSetupFailure("Failed to create emissive depth state")
                    return
                }
                emissiveDepth = glowState

                let surfaceDepthDescriptor =
                    MTLDepthStencilDescriptor()

                surfaceDepthDescriptor.depthCompareFunction =
                    .always

                surfaceDepthDescriptor.isDepthWriteEnabled =
                    false

                guard
                    let surfaceDepthState =
                        device.makeDepthStencilState(
                            descriptor: surfaceDepthDescriptor
                        )
                else {
                    recordRendererSetupFailure(
                        "Failed to create Metal surface depth state"
                    )
                    return
                }

                self.surfaceDepthState = surfaceDepthState

                var surfaceSamplerStates:
                    [GModMetalSurfaceSamplerConfiguration: MTLSamplerState] = [:]
                for configuration in
                    GModMetalSurfaceSamplerConfiguration.allSourceConfigurations {
                    let samplerDescriptor = MTLSamplerDescriptor()
                    samplerDescriptor.minFilter = configuration.minification == .point
                        ? .nearest
                        : .linear
                    samplerDescriptor.magFilter = configuration.magnification == .point
                        ? .nearest
                        : .linear
                    samplerDescriptor.mipFilter = .notMipmapped
                    samplerDescriptor.maxAnisotropy = configuration.maximumAnisotropy
                    samplerDescriptor.sAddressMode = .clampToEdge
                    samplerDescriptor.tAddressMode = .clampToEdge
                    guard let samplerState = device.makeSamplerState(
                        descriptor: samplerDescriptor
                    ) else {
                        recordRendererSetupFailure(
                            "Failed to create Metal surface sampler " +
                                "\(configuration)"
                        )
                        return
                    }
                    surfaceSamplerStates[configuration] = samplerState
                }
                self.surfaceSamplerStates = surfaceSamplerStates

                let worldSamplerDescriptor = MTLSamplerDescriptor()
                worldSamplerDescriptor.minFilter = .linear
                worldSamplerDescriptor.magFilter = .linear
                worldSamplerDescriptor.mipFilter = .notMipmapped
                worldSamplerDescriptor.sAddressMode = .repeat
                worldSamplerDescriptor.tAddressMode = .repeat
                guard let worldSamplerState = device.makeSamplerState(
                    descriptor: worldSamplerDescriptor
                ) else {
                    recordRendererSetupFailure(
                        "Failed to create Metal world sampler"
                    )
                    return
                }
                self.worldSamplerState = worldSamplerState

                let worldLightmapSamplerDescriptor = MTLSamplerDescriptor()
                worldLightmapSamplerDescriptor.minFilter = .linear
                worldLightmapSamplerDescriptor.magFilter = .linear
                worldLightmapSamplerDescriptor.mipFilter = .notMipmapped
                worldLightmapSamplerDescriptor.sAddressMode = .clampToEdge
                worldLightmapSamplerDescriptor.tAddressMode = .clampToEdge
                guard let worldLightmapSamplerState = device.makeSamplerState(
                    descriptor: worldLightmapSamplerDescriptor
                ) else {
                    recordRendererSetupFailure(
                        "Failed to create Metal world lightmap sampler"
                    )
                    return
                }
                self.worldLightmapSamplerState = worldLightmapSamplerState

                let skyboxSamplerDescriptor = MTLSamplerDescriptor()
                skyboxSamplerDescriptor.minFilter = .linear
                skyboxSamplerDescriptor.magFilter = .linear
                skyboxSamplerDescriptor.mipFilter = .notMipmapped
                skyboxSamplerDescriptor.sAddressMode = .clampToEdge
                skyboxSamplerDescriptor.tAddressMode = .clampToEdge
                guard let skyboxSamplerState = device.makeSamplerState(
                    descriptor: skyboxSamplerDescriptor
                ) else {
                    recordRendererSetupFailure(
                        "Failed to create Metal skybox sampler"
                    )
                    return
                }
                self.skyboxSamplerState = skyboxSamplerState

                engine.boot()

                lastFrameTime =
                    CACurrentMediaTime()

                publish(
                    """
                    ARM Engine booted
                    \(deviceName)
                    Fixed tick: 0.015
                    """
                )

            } catch {

                recordRendererSetupFailure(
                    "Metal pipeline creation failed: \(error)"
                )
            }
        }

        private func recordRendererSetupFailure(_ detail: String) {
            rendererSetupFailureReason = .setupFailed(detail)
            publish(detail)
        }

        public func mtkView(
            _ view: MTKView,
            drawableSizeWillChange size: CGSize
        ) {
            reportViewport(
                logicalSize: view.bounds.size,
                drawableSize: size
            )
        }

        func reportViewport(logicalSize: CGSize, drawableSize: CGSize) {
            guard let replacement = GModMetalViewportDimensions(
                logicalSize: logicalSize,
                drawableSize: drawableSize
            ) else { return }
            viewportLock.lock()
            if reportedViewportDimensions != replacement {
                reportedViewportDimensions = replacement
            }
            viewportLock.unlock()
        }

        private func currentViewportDimensions()
            -> GModMetalViewportDimensions?
        {
            viewportLock.lock()
            defer { viewportLock.unlock() }
            return reportedViewportDimensions
        }

        /// One-slot handoff from SwiftUI/MainActor state to MTKView's draw
        /// callback. Geometry upload and all active-scene mutation stay on the
        /// render callback; the callback never reaches into Lua state.
        func submit(worldScene: GModMetalWorldScene?) {
            pendingSceneLock.lock()
            if let worldScene {
                pendingWorldScene = .replace(worldScene)
            } else {
                pendingWorldScene = .clear
            }
            pendingSceneLock.unlock()
        }

        /// Atomically replaces renderer inputs so a SwiftUI update cannot pair
        /// a new world camera with an older entity or Surface publication.
        func submit(
            worldScene: GModMetalWorldScene?,
            dynamicEntityScene: GModMetalDynamicEntityScene?,
            dynamics: SourceDynamicsFrame = .empty,
            firstPersonViewModelScene:
                GModMetalFirstPersonViewModelScene?,
            surfaceScene: GModMetalSurfaceScene?
        ) {
            pendingSceneLock.lock()
            if let worldScene {
                pendingWorldScene = .replace(worldScene)
            } else {
                pendingWorldScene = .clear
            }
            if let surfaceScene {
                pendingSurfaceScene = .replace(surfaceScene)
            } else {
                pendingSurfaceScene = .clear
            }
            pendingDynamics = dynamics
            if let dynamicEntityScene {
                pendingDynamicEntityScene = .replace(dynamicEntityScene)
            } else {
                pendingDynamicEntityScene = .clear
            }
            if let firstPersonViewModelScene {
                pendingFirstPersonViewModelScene =
                    .replace(firstPersonViewModelScene)
            } else {
                pendingFirstPersonViewModelScene = .clear
            }
            pendingSceneLock.unlock()
        }

        func submit(
            worldScene: GModMetalWorldScene?,
            surfaceScene: GModMetalSurfaceScene?
        ) {
            submit(
                worldScene: worldScene,
                dynamicEntityScene: nil,
                firstPersonViewModelScene: nil,
                surfaceScene: surfaceScene
            )
        }

        /// One-slot handoff for a fully materialized surface frame. It carries
        /// no runtime/Lua references and replaces older, unconsumed frames.
        func submit(surfaceScene: GModMetalSurfaceScene?) {
            pendingSceneLock.lock()
            if let surfaceScene {
                pendingSurfaceScene = .replace(surfaceScene)
            } else {
                pendingSurfaceScene = .clear
            }
            pendingSceneLock.unlock()
        }

        private func takePendingScenes() -> (
            world: PendingWorldScene?,
            dynamicEntity: PendingDynamicEntityScene?,
            firstPersonViewModel: PendingFirstPersonViewModelScene?,
            surface: PendingSurfaceScene?
        ) {
            pendingSceneLock.lock()
            let result = (
                pendingWorldScene,
                pendingDynamicEntityScene,
                pendingFirstPersonViewModelScene,
                pendingSurfaceScene
            )
            pendingWorldScene = nil
            if let pendingDynamics { activeDynamics = pendingDynamics }
            pendingDynamics = nil
            pendingDynamicEntityScene = nil
            pendingFirstPersonViewModelScene = nil
            pendingSurfaceScene = nil
            pendingSceneLock.unlock()
            return result
        }

        private func applyPendingFirstPersonViewModelScene(
            _ pending: PendingFirstPersonViewModelScene?
        ) {
            guard let pending else { return }
            guard case let .replace(scene) = pending else {
                activeFirstPersonViewModelScene = nil
                resetFirstPersonViewModelCaches()
                firstPersonViewModelIssue = nil
                lastFirstPersonViewModelRangeDrawCount = 0
                return
            }
            guard scene.retainedGeometryByteCount <=
                    DynamicEntityGPUCachePolicy.maximumGeometryByteCount else {
                firstPersonViewModelIssue =
                    "viewmodel geometry exceeds 128 MiB renderer cap"
                return
            }
            if let active = activeFirstPersonViewModelScene {
                if active.generation == scene.generation {
                    guard scene.revision > active.revision else { return }
                } else if Self.dynamicEntityGeneration(
                    scene.generation,
                    precedes: active.generation
                ) {
                    firstPersonViewModelIssue =
                        "ignored stale first-person viewmodel generation"
                    return
                }
                // A merged hand pose is keyed by both its owner and the
                // followed weapon frame. The owner alone stays at frame zero.
                if active.resource.id != scene.resource.id || active.hands?.id != scene.hands?.id {
                    cachedFirstPersonHandsGeometry = nil
                }
                if active.hands?.id != scene.hands?.id {
                    cachedFirstPersonViewModelTextures.removeAll(keepingCapacity: true)
                }
                if active.resource.id != scene.resource.id {
                    // A new authored frame replaces only immutable geometry.
                    // Material bitmaps are appearance-owned and remain valid
                    // across sequence/frame updates for the same Studio
                    // model/body/skin/LOD.
                    cachedFirstPersonViewModelGeometry = nil
                    if !GModMetalStudioGeometryCacheContract.hasSameAppearance(
                        active.resource.id,
                        scene.resource.id
                    ) {
                        cachedFirstPersonViewModelTextures.removeAll(
                            keepingCapacity: true
                        )
                    }
                }
            } else {
                resetFirstPersonViewModelCaches()
            }
            activeFirstPersonViewModelScene = scene
            firstPersonViewModelIssue = nil
            lastFirstPersonViewModelRangeDrawCount = 0
        }

        private func applyPendingDynamicEntityScene(
            _ pending: PendingDynamicEntityScene?
        ) {
            guard let pending else { return }
            guard case let .replace(scene) = pending else {
                activeDynamicEntityScene = nil
                resetDynamicEntityCaches()
                dynamicEntitySceneIssue = nil
                lastDynamicEntityInstanceDrawCount = 0
                lastDynamicEntityRangeDrawCount = 0
                lastDynamicEntityCheckerRangeCount = 0
                return
            }
            guard scene.retainedGeometryByteCount <=
                    DynamicEntityGPUCachePolicy.maximumGeometryByteCount else {
                dynamicEntitySceneIssue =
                    .geometryCapacity(
                        "dynamic geometry publication exceeds 128 MiB renderer cap"
                    )
                return
            }

            if let active = activeDynamicEntityScene {
                if active.generation == scene.generation {
                    guard scene.revision > active.revision else {
                        if scene.revision < active.revision {
                            dynamicEntitySceneIssue = .staleRevision(
                                received: scene.revision,
                                active: active.revision
                            )
                        }
                        return
                    }
                    activeDynamicEntityScene = scene
                    pruneDynamicEntityCaches(for: scene)
                } else {
                    guard !Self.dynamicEntityGeneration(
                        scene.generation,
                        precedes: active.generation
                    ) else {
                        dynamicEntitySceneIssue = .staleGeneration(
                            received: scene.generation,
                            active: active.generation
                        )
                        return
                    }
                    resetDynamicEntityCaches()
                    activeDynamicEntityScene = scene
                }
            } else {
                resetDynamicEntityCaches()
                activeDynamicEntityScene = scene
            }
            dynamicEntitySceneIssue = nil
            lastDynamicEntityInstanceDrawCount = 0
            lastDynamicEntityRangeDrawCount = 0
            lastDynamicEntityCheckerRangeCount = 0
        }

        private static func dynamicEntityGeneration(
            _ lhs: GModMetalDynamicEntitySceneGeneration,
            precedes rhs: GModMetalDynamicEntitySceneGeneration
        ) -> Bool {
            if lhs.application != rhs.application {
                return lhs.application < rhs.application
            }
            if lhs.lane != rhs.lane { return lhs.lane < rhs.lane }
            return lhs.sourceConnection.rawValue < rhs.sourceConnection.rawValue
        }

        private func applyPendingWorldScene(
            _ pending: PendingWorldScene?,
            device: MTLDevice
        ) {
            guard let pending else { return }

            switch pending {
            case .clear:
                activeWorldScene = nil
                worldVisibilityWorkspace.reset()
                auxiliaryVisibilityWorkspace.reset()
                sky3DVisibilityWorkspace.reset()
                cachedWorldTextures.removeAll(keepingCapacity: true)
                cachedWorldLightmap = nil
                worldTextureUploadFailureReason = nil
                lastWorldTexturedRangeCount = 0
                lastWorldMissingMaterialRangeCount = 0
                lastWorldPendingTextureRangeCount = 0
                lastWorldLightmappedRangeCount = 0
                lastWorldVisibilityMetrics = nil
                lastWorldVisibilityWasFailOpen = false
                lastSkyboxRenderedFaceCount = 0
                lastSkyboxMissingFaceCount = 0
                lastSkyboxPendingFaceCount = 0
                lastSky3DTriangles = 0
                lastSkyPropTriangles = 0
                lastWaterRenderedRangeCount = 0
                lastWaterNormalMappedRangeCount = 0
                lastWaterMissingMaterialRangeCount = 0
                lastWaterPendingNormalRangeCount = 0
                worldSceneIssue = nil
                worldLightmapIssue = nil

            case let .replace(scene):
                do {
                    try Self.validateCamera(scene)

                    let cacheMatches =
                        cachedWorldMesh?.identifier == scene.meshIdentifier &&
                        cachedWorldMesh?.vertexCount == scene.metalPositions.count &&
                        cachedWorldMesh?.indexCount == scene.indices.count

                    if !cacheMatches {
                        worldVisibilityWorkspace.reset()
                        auxiliaryVisibilityWorkspace.reset()
                        sky3DVisibilityWorkspace.reset()
                        worldCubes.removeAll()
                        cachedWorldMesh = try Self.makeCachedWorldMesh(
                            scene,
                            device: device
                        )
                        cachedWorldTextures.removeAll(keepingCapacity: true)
                        cachedWorldLightmap = nil
                    }
                    pruneCachedWorldTextures(for: scene)

                    let priorLightmapIssue = worldLightmapIssue
                    if let atlas = scene.lightmapAtlas {
                        let lightmapCacheMatches =
                            cachedWorldLightmap?.identifier == atlas.identifier &&
                            cachedWorldLightmap?.width == atlas.width &&
                            cachedWorldLightmap?.height == atlas.height &&
                            cachedWorldLightmap?.byteCount ==
                                atlas.linearRGBA16Float.count
                        if !lightmapCacheMatches {
                            do {
                                cachedWorldLightmap = try Self.makeWorldLightmapTexture(
                                    atlas, switches: activeDynamics.brushes.lightStyles,
                                    device: device
                                )
                                worldLightmapIssue = nil
                            } catch {
                                cachedWorldLightmap = nil
                                let detail = String(describing: error)
                                worldLightmapIssue = detail
                                activeWorldScene = nil
                                worldFramePresentationSink.fail(
                                    meshIdentifier: scene.meshIdentifier,
                                    reason: .lightmapUploadFailed(
                                        resourceIdentifier: atlas.identifier,
                                        detail: detail
                                    )
                                )
                                publish(
                                    "WORLD LIGHTMAP UPLOAD FAILED\n\(detail)"
                                )
                                return
                            }
                        } else {
                            worldLightmapIssue = nil
                        }
                    } else {
                        cachedWorldLightmap = nil
                        worldLightmapIssue = GModMetalWorldLightmapRenderContract
                            .fallbackReason(
                                for: scene.lightmapDiagnostics.atlasStatus
                        )
                    }
                    if let worldLightmapIssue,
                       worldLightmapIssue != priorLightmapIssue {
                        publish(
                            "WORLD LIGHTMAP FALLBACK\n\(worldLightmapIssue)"
                        )
                    }

                    activeWorldScene = scene
                    worldSceneIssue = nil
                } catch {
                    activeWorldScene = nil
                    let detail = String(describing: error)
                    worldSceneIssue = detail
                    worldFramePresentationSink.fail(
                        meshIdentifier: scene.meshIdentifier,
                        reason: .sceneRejected(detail)
                    )
                    publish(
                        "WORLD SCENE REJECTED\n\(error)"
                    )
                }
            }
        }

        private func applyPendingSurfaceScene(
            _ pending: PendingSurfaceScene?
        ) {
            guard let pending else { return }

            switch pending {
            case .clear:
                activeSurfaceScene = nil
                clearCachedSurfaceTextures()
                surfaceSceneIssue = nil
                lastSurfaceDrawCount = 0
                lastSurfaceDroppedDrawCount = 0

            case let .replace(scene):
                guard scene.viewportWidth > 0, scene.viewportHeight > 0 else {
                    activeSurfaceScene = nil
                    clearCachedSurfaceTextures()
                    surfaceSceneIssue =
                        "invalid viewport \(scene.viewportWidth)x\(scene.viewportHeight)"
                    lastSurfaceDrawCount = 0
                    lastSurfaceDroppedDrawCount = 0
                    return
                }

                let retainedKeys = Set(scene.commands.compactMap {
                    command -> String? in
                    switch command {
                    case .solidRectangle:
                        return nil
                    case let .texturedRectangle(rectangle):
                        return rectangle.bitmap.frame(at:activeWorldScene?.sourceFixedTime ?? 0).cacheIdentifier
                    case let .text(text):
                        return text.glyphBitmap.cacheIdentifier
                    }
                })
                pruneCachedSurfaceTextures(retaining: retainedKeys)
                activeSurfaceScene = scene
                surfaceSceneIssue = nil
                lastSurfaceDrawCount = 0
                lastSurfaceDroppedDrawCount = 0
            }
        }

        private func resetDynamicEntityCaches() {
            propStudioCubes.removeAll(keepingCapacity: true)
            cachedDynamicEntityGeometry.removeAll(keepingCapacity: true)
            cachedDynamicEntityGeometryByteCount = 0
            dynamicEntityGeometryFailures.removeAll(keepingCapacity: true)
            cachedDynamicEntityTextures.removeAll(keepingCapacity: true)
            cachedDynamicEntityTextureOrder.removeAll(keepingCapacity: true)
            cachedDynamicEntityTextureByteCount = 0
            dynamicEntityTextureFailures.removeAll(keepingCapacity: true)
        }

        private func resetFirstPersonViewModelCaches() {
            cachedFirstPersonHandsGeometry = nil
            cachedFirstPersonViewModelGeometry = nil
            cachedFirstPersonViewModelTextures.removeAll(
                keepingCapacity: true
            )
        }

        private func pruneDynamicEntityCaches(
            for scene: GModMetalDynamicEntityScene
        ) {
            let retainedResourceIDs = Set(scene.resources.map(\.id))
            for key in Array(cachedDynamicEntityGeometry.keys) where
                !retainedResourceIDs.contains(key) {
                removeCachedDynamicEntityGeometry(for: key)
            }
            dynamicEntityGeometryFailures =
                dynamicEntityGeometryFailures.filter {
                    retainedResourceIDs.contains($0.key)
                }

            let retainedProbes = Set(scene.instances.compactMap { $0.reflection.map(ObjectIdentifier.init) })
            propStudioCubes = propStudioCubes.filter { retainedProbes.contains($0.key) }
            let retainedTextureKeys: Set<DynamicEntityTextureKey> = Set(
                scene.resources.flatMap { resource in
                    resource.studioUploads.map { map in
                        Self.dynamicEntityTextureKey(bitmap: map.bitmap, isSRGB: map.isSRGB)
                    }
                }
            )
            for key in Array(cachedDynamicEntityTextures.keys) where
                !retainedTextureKeys.contains(key) {
                removeCachedDynamicEntityTexture(for: key)
            }
            dynamicEntityTextureFailures =
                dynamicEntityTextureFailures.filter {
                    retainedTextureKeys.contains($0.key)
                }
        }

        private func removeCachedDynamicEntityGeometry(
            for resourceID: GModMetalDynamicEntityResourceID
        ) {
            guard let removed = cachedDynamicEntityGeometry.removeValue(
                forKey: resourceID
            ) else { return }
            cachedDynamicEntityGeometryByteCount = Swift.max(
                0,
                cachedDynamicEntityGeometryByteCount - removed.byteCount
            )
        }

        private func removeCachedDynamicEntityTexture(
            for key: DynamicEntityTextureKey
        ) {
            if let removed = cachedDynamicEntityTextures.removeValue(forKey: key) {
                cachedDynamicEntityTextureByteCount = Swift.max(
                    0,
                    cachedDynamicEntityTextureByteCount - removed.byteCount
                )
            }
            cachedDynamicEntityTextureOrder.removeAll { $0 == key }
        }

        private static func dynamicEntityTextureKey(
            bitmap: GModMetalSurfaceBitmap, isSRGB: Bool = true
        ) -> DynamicEntityTextureKey {
            DynamicEntityTextureKey(bitmapCacheIdentifier: (isSRGB ? "srgb:" : "linear:") + bitmap.cacheIdentifier)
        }

        private static func makeSurfacePipelineDescriptor(
            vertexFunction: MTLFunction,
            fragmentFunction: MTLFunction,
            colorPixelFormat: MTLPixelFormat,
            depthPixelFormat: MTLPixelFormat
        ) -> MTLRenderPipelineDescriptor {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = vertexFunction
            descriptor.fragmentFunction = fragmentFunction
            descriptor.colorAttachments[0].pixelFormat = colorPixelFormat
            descriptor.depthAttachmentPixelFormat = depthPixelFormat

            let color = descriptor.colorAttachments[0]!
            color.isBlendingEnabled = true
            color.rgbBlendOperation = .add
            color.alphaBlendOperation = .add
            color.sourceRGBBlendFactor = .one
            color.destinationRGBBlendFactor = .oneMinusSourceAlpha
            color.sourceAlphaBlendFactor = .one
            color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return descriptor
        }

        private static func makeDynamicEntityPipelineDescriptor(
            vertexFunction: MTLFunction,
            fragmentFunction: MTLFunction,
            blendMode: GModMetalDynamicEntityBlendMode,
            colorPixelFormat: MTLPixelFormat,
            depthPixelFormat: MTLPixelFormat
        ) -> MTLRenderPipelineDescriptor {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = vertexFunction
            descriptor.fragmentFunction = fragmentFunction
            descriptor.colorAttachments[0].pixelFormat = colorPixelFormat
            descriptor.depthAttachmentPixelFormat = depthPixelFormat

            guard blendMode != .opaque else { return descriptor }
            let color = descriptor.colorAttachments[0]!
            color.isBlendingEnabled = true
            color.rgbBlendOperation = .add
            color.alphaBlendOperation = .add
            color.sourceRGBBlendFactor = .sourceAlpha
            color.destinationRGBBlendFactor = blendMode == .additive
                ? .one
                : .oneMinusSourceAlpha
            // The drawable alpha is not a Source render target contract. Keep
            // it conventional for translucent composition and unchanged for
            // additive color accumulation.
            color.sourceAlphaBlendFactor = blendMode == .additive ? .zero : .one
            color.destinationAlphaBlendFactor = blendMode == .additive
                ? .one
                : .oneMinusSourceAlpha
            return descriptor
        }

        private static func makeWorldWaterPipelineDescriptor(
            vertexFunction: MTLFunction,
            fragmentFunction: MTLFunction,
            colorPixelFormat: MTLPixelFormat,
            depthPixelFormat: MTLPixelFormat
        ) -> MTLRenderPipelineDescriptor {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = vertexFunction
            descriptor.fragmentFunction = fragmentFunction
            descriptor.colorAttachments[0].pixelFormat = colorPixelFormat
            descriptor.depthAttachmentPixelFormat = depthPixelFormat

            // Water fragments return premultiplied fog color. They read world
            // depth but never write it, so transparent surfaces cannot hide
            // later overlays or fight their paired `_beneath` material.
            let color = descriptor.colorAttachments[0]!
            color.isBlendingEnabled = true
            color.rgbBlendOperation = .add
            color.alphaBlendOperation = .add
            color.sourceRGBBlendFactor = .one
            color.destinationRGBBlendFactor = .oneMinusSourceAlpha
            color.sourceAlphaBlendFactor = .one
            color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return descriptor
        }

        private static func makeWorldSunSpritePipelineDescriptor(
            vertexFunction: MTLFunction,
            fragmentFunction: MTLFunction,
            colorPixelFormat: MTLPixelFormat,
            depthPixelFormat: MTLPixelFormat
        ) -> MTLRenderPipelineDescriptor {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = vertexFunction
            descriptor.fragmentFunction = fragmentFunction
            descriptor.colorAttachments[0].pixelFormat = colorPixelFormat
            descriptor.depthAttachmentPixelFormat = depthPixelFormat

            // C_Sun explicitly tints an additive glow material. The sampled
            // texture alpha is folded into fragment RGB, then accumulated over
            // the completed 2D/3D sky before ordinary world geometry occludes
            // it in the following depth-cleared pass.
            let color = descriptor.colorAttachments[0]!
            color.isBlendingEnabled = true
            color.rgbBlendOperation = .add
            color.alphaBlendOperation = .add
            color.sourceRGBBlendFactor = .one
            color.destinationRGBBlendFactor = .one
            color.sourceAlphaBlendFactor = .one
            color.destinationAlphaBlendFactor = .one
            return descriptor
        }

        private static func makeCachedWorldMesh(
            _ scene: GModMetalWorldScene,
            device: MTLDevice
        ) throws -> CachedWorldMesh {
            try validateMesh(scene)

            let vertices = scene.metalPositions.indices.map { index in
                WorldGPUVertex(
                    position: SIMD4<Float>(scene.metalPositions[index], 1),
                    normal: SIMD4<Float>(scene.metalNormals[index], 0),
                    uv: scene.sourceTextureCoordinates[index],
                    lightmapUV: scene.sourceLightmapTextureCoordinates[index],
                    sourceParameters: SIMD4<Float>(
                        GModMetalDisplacementAlphaContract.normalized(
                            scene.sourceDisplacementAlphas[index]
                        ) ?? 0,
                        0,
                        0,
                        0
                    )
                )
            }

            let vertexBuffer = vertices.withUnsafeBytes {
                bytes -> MTLBuffer? in

                guard let address = bytes.baseAddress else { return nil }
                return device.makeBuffer(
                    bytes: address,
                    length: bytes.count,
                    options: .storageModeShared
                )
            }

            guard let vertexBuffer else {
                throw WorldSceneError.vertexBufferAllocationFailed
            }

            let indexBuffer = scene.indices.withUnsafeBytes {
                bytes -> MTLBuffer? in

                guard let address = bytes.baseAddress else { return nil }
                return device.makeBuffer(
                    bytes: address,
                    length: bytes.count,
                    options: .storageModeShared
                )
            }

            guard let indexBuffer else {
                throw WorldSceneError.indexBufferAllocationFailed
            }

            return CachedWorldMesh(
                identifier: scene.meshIdentifier,
                vertexCount: vertices.count,
                indexCount: scene.indices.count,
                vertexBuffer: vertexBuffer,
                indexBuffer: indexBuffer
            )
        }

        private static func makeWorldLightmapTexture(
            _ atlas: GModMetalWorldLightmapAtlas, switches: [Int:Bool],
            device: MTLDevice
        ) throws -> CachedWorldLightmap {
            guard !atlas.identifier.trimmingCharacters(
                in: .whitespacesAndNewlines
            ).isEmpty else {
                throw WorldLightmapTextureError.emptyIdentifier
            }
            guard atlas.width > 0, atlas.height > 0 else {
                throw WorldLightmapTextureError.invalidDimensions(
                    width: atlas.width,
                    height: atlas.height
                )
            }
            let pixels = atlas.width.multipliedReportingOverflow(by: atlas.height)
            let expectedBytes = pixels.partialValue.multipliedReportingOverflow(by: 8)
            let expectedByteCount = pixels.overflow || expectedBytes.overflow
                ? Int.max
                : expectedBytes.partialValue
            guard atlas.width <= GModMetalWorldLightmapAtlas.maximumWidth,
                  atlas.height <= GModMetalWorldLightmapAtlas.maximumHeight,
                  expectedByteCount <= GModMetalWorldLightmapAtlas.maximumByteCount
            else {
                throw WorldLightmapTextureError.capacityExceeded(
                    width: atlas.width,
                    height: atlas.height,
                    byteCount: expectedByteCount
                )
            }
            guard atlas.linearRGBA16Float.count == expectedByteCount else {
                throw WorldLightmapTextureError.byteCountMismatch(
                    actual: atlas.linearRGBA16Float.count,
                    expected: expectedByteCount
                )
            }

            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba16Float,
                width: atlas.width,
                height: atlas.height,
                mipmapped: false
            )
            descriptor.usage = .shaderRead
            descriptor.storageMode = .shared
            guard let texture = device.makeTexture(descriptor: descriptor) else {
                throw WorldLightmapTextureError.textureAllocationFailed
            }
            atlas.linearRGBA16Float.withUnsafeBytes { bytes in
                guard let base = bytes.baseAddress else { return }
                texture.replace(
                    region: MTLRegionMake2D(0, 0, atlas.width, atlas.height),
                    mipmapLevel: 0,
                    withBytes: base,
                    bytesPerRow: atlas.width * 8
                )
            }
            if !switches.isEmpty {
                for tile in atlas.tiles {
                    guard let pixels = tile.texels(for:switches,atlasWidth:atlas.width,atlasHeight:atlas.height) else { continue }
                    pixels.withUnsafeBytes { bytes in
                        guard let start = bytes.baseAddress else { return }
                        texture.replace(region:MTLRegionMake2D(tile.x,tile.y,tile.width,tile.height),
                                        mipmapLevel:0,withBytes:start,bytesPerRow:tile.width*8)
                    }
                }
            }
            return CachedWorldLightmap(
                switches: switches,
                identifier: atlas.identifier,
                width: atlas.width,
                height: atlas.height,
                byteCount: atlas.linearRGBA16Float.count,
                texture: texture
            )
        }

        private func waterRenderTargets(
            device: MTLDevice,
            width: Int,
            height: Int,
            colorPixelFormat: MTLPixelFormat,
            depthPixelFormat: MTLPixelFormat,
            glassSlot: Int? = nil
        ) throws -> CachedWaterRenderTargets {
            guard width > 0, height > 0 else {
                throw WaterRenderTargetError.invalidDimensions(
                    width: width,
                    height: height
                )
            }
            let cached = glassSlot.map { glassTargets[$0] } ?? cachedWaterRenderTargets
            if let cachedWaterRenderTargets = cached,
               cachedWaterRenderTargets.width == width,
               cachedWaterRenderTargets.height == height,
               cachedWaterRenderTargets.colorPixelFormat == colorPixelFormat,
               cachedWaterRenderTargets.depthPixelFormat == depthPixelFormat {
                return cachedWaterRenderTargets
            }

            func colorTexture(label: String) throws -> MTLTexture {
                let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: colorPixelFormat,
                    width: width,
                    height: height,
                    mipmapped: false
                )
                descriptor.storageMode = .private
                descriptor.usage = [.renderTarget, .shaderRead]
                guard let texture = device.makeTexture(descriptor: descriptor) else {
                    throw WaterRenderTargetError.colorAllocationFailed(label: label)
                }
                texture.label = "GMod \(label) water color"
                return texture
            }

            func depthTexture(label: String) throws -> MTLTexture {
                let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: depthPixelFormat,
                    width: width,
                    height: height,
                    mipmapped: false
                )
                descriptor.storageMode = .private
                descriptor.usage = [.renderTarget, .shaderRead]
                guard let texture = device.makeTexture(descriptor: descriptor) else {
                    throw WaterRenderTargetError.depthAllocationFailed(label: label)
                }
                texture.label = "GMod \(label) water depth"
                return texture
            }

            let targets = CachedWaterRenderTargets(
                width: width,
                height: height,
                colorPixelFormat: colorPixelFormat,
                depthPixelFormat: depthPixelFormat,
                refractionColor: try colorTexture(label: "refraction"),
                reflectionColor: try colorTexture(label: "reflection"),
                depth: try depthTexture(label: "shared")
            )
            if let glassSlot { glassTargets[glassSlot] = targets }
            else { cachedWaterRenderTargets = targets }
            return targets
        }

        private static func validateMesh(
            _ scene: GModMetalWorldScene
        ) throws {
            guard !scene.meshIdentifier.trimmingCharacters(
                in: .whitespacesAndNewlines
            ).isEmpty else {
                throw WorldSceneError.emptyIdentifier
            }
            guard !scene.sourcePositions.isEmpty else {
                throw WorldSceneError.emptyVertices
            }
            guard scene.sourcePositions.count == scene.sourceNormals.count else {
                throw WorldSceneError.mismatchedArrays(
                    positions: scene.sourcePositions.count,
                    normals: scene.sourceNormals.count
                )
            }
            guard
                scene.metalPositions.count == scene.sourcePositions.count,
                scene.metalNormals.count == scene.sourceNormals.count
            else {
                throw WorldSceneError.convertedArrayMismatch
            }
            guard scene.sourceTextureCoordinates.count == scene.sourcePositions.count else {
                throw WorldSceneError.textureCoordinateArrayMismatch
            }
            guard scene.sourceLightmapTextureCoordinates.count ==
                    scene.sourcePositions.count else {
                throw WorldSceneError.lightmapTextureCoordinateArrayMismatch
            }
            guard scene.sourceDisplacementAlphas.count ==
                    scene.sourcePositions.count else {
                throw WorldSceneError.displacementAlphaArrayMismatch
            }
            guard !scene.indices.isEmpty else {
                throw WorldSceneError.emptyIndices
            }
            guard scene.indices.count.isMultiple(of: 3) else {
                throw WorldSceneError.incompleteTriangle(
                    indexCount: scene.indices.count
                )
            }

            for index in scene.sourcePositions.indices {
                let sourcePosition = scene.sourcePositions[index]
                let metalPosition = scene.metalPositions[index]
                guard isFinite(sourcePosition), isFinite(metalPosition) else {
                    throw WorldSceneError.invalidPosition(index: index)
                }

                let sourceNormal = scene.sourceNormals[index]
                let metalNormal = scene.metalNormals[index]
                guard isFinite(sourceNormal), isFinite(metalNormal) else {
                    throw WorldSceneError.invalidNormal(index: index)
                }
                let normalLengthSquared = simd_length_squared(metalNormal)
                guard normalLengthSquared.isFinite,
                      normalLengthSquared > Float.ulpOfOne
                else {
                    throw WorldSceneError.zeroNormal(index: index)
                }
                let uv = scene.sourceTextureCoordinates[index]
                guard uv.x.isFinite, uv.y.isFinite else {
                    throw WorldSceneError.invalidTextureCoordinate(index: index)
                }
                let lightmapUV = scene.sourceLightmapTextureCoordinates[index]
                guard lightmapUV.x.isFinite, lightmapUV.y.isFinite,
                      scene.lightmapAtlas == nil || (
                        lightmapUV.x >= 0 && lightmapUV.x <= 1 &&
                        lightmapUV.y >= 0 && lightmapUV.y <= 1
                      ) else {
                    throw WorldSceneError.invalidLightmapTextureCoordinate(index: index)
                }
                let displacementAlpha = scene.sourceDisplacementAlphas[index]
                guard GModMetalDisplacementAlphaContract.normalized(
                    displacementAlpha
                ) != nil else {
                    throw WorldSceneError.invalidDisplacementAlpha(index: index)
                }
            }

            let vertexCount = scene.metalPositions.count
            for index in scene.indices where UInt64(index) >= UInt64(vertexCount) {
                throw WorldSceneError.invalidIndex(
                    index: index,
                    vertexCount: vertexCount
                )
            }
            var covered = 0
            for (index, range) in scene.materialRanges.enumerated() {
                guard range.firstIndex == covered,
                      range.indexCount > 0,
                      range.indexCount.isMultiple(of: 3),
                      range.firstIndex <= scene.indices.count,
                      range.indexCount <= scene.indices.count - range.firstIndex else {
                    throw WorldSceneError.invalidMaterialRange(index: index)
                }
                if let surface = range.waterSurface {
                    guard surface.surfaceZ.isFinite,
                          surface.minimumZ.isFinite,
                          surface.minimumZ <= surface.surfaceZ else {
                        throw WorldSceneError.invalidWaterMaterialRange(index: index)
                    }
                    if let material = range.waterMaterial {
                        guard !material.resourceIdentifier.trimmingCharacters(
                            in: .whitespacesAndNewlines
                        ).isEmpty,
                        material.fogColor.x.isFinite,
                        material.fogColor.y.isFinite,
                        material.fogColor.z.isFinite,
                        material.reflectionAmount?.isFinite ?? true,
                        material.refractionAmount?.isFinite ?? true,
                        material.fogStart?.isFinite ?? true,
                        material.fogEnd?.isFinite ?? true,
                        material.textureScrollRate?.isFinite ?? true,
                        material.textureScrollAngleDegrees?.isFinite ?? true,
                        material.scroll1.map({ $0.x.isFinite && $0.y.isFinite }) ?? true,
                        material.scroll2.map({ $0.x.isFinite && $0.y.isFinite }) ?? true else {
                            throw WorldSceneError.invalidWaterMaterialRange(index: index)
                        }
                    }
                } else if range.waterMaterial != nil {
                    throw WorldSceneError.invalidWaterMaterialRange(index: index)
                }
                if let terrain = range.terrainMaterial {
                    let detail = terrain.detail
                    let transition = terrain.vertexTransition
                    let detailTransform = detail?.textureTransform
                    let blendTransform = transition?.blendMaskTransform
                    guard detail?.blendFactor.isFinite ?? true,
                          detailTransform.map(Self.isFinite) ?? true,
                          blendTransform.map(Self.isFinite) ?? true else {
                        throw WorldSceneError.invalidTerrainMaterialRange(
                            index: index
                        )
                    }
                }
                covered += range.indexCount
            }
            guard scene.materialRanges.isEmpty || covered == scene.indices.count else {
                throw WorldSceneError.invalidMaterialRange(
                    index: scene.materialRanges.count
                )
            }
            if scene.materialRanges.contains(where: { $0.renderLayer == .sky3D }) {
                guard let sky3D = scene.sky3D,
                      isFinite(sky3D.sourceOrigin),
                      sky3D.scale.isFinite,
                      sky3D.scale > 0 else {
                    throw WorldSceneError.invalidSky3DMetadata
                }
            }
            let skyboxRanges = scene.materialRanges.filter {
                $0.skyboxFace != nil
            }
            if !skyboxRanges.isEmpty {
                let names = Set(skyboxRanges.compactMap(\.skyboxName))
                let faces = Set(skyboxRanges.compactMap(\.skyboxFace))
                guard names.count == 1,
                      skyboxRanges.count == GModMetalSkyboxFace.allCases.count,
                      faces.count == GModMetalSkyboxFace.allCases.count else {
                    throw WorldSceneError.invalidSkyboxRanges
                }
            }
            if let lighting = scene.environmentLighting {
                guard isFinite(lighting.sourceDirectionFromLight),
                      isFinite(lighting.metalDirectionToLight),
                      isFinite(lighting.directLinearRGB),
                      isFinite(lighting.ambientLinearRGB),
                      simd_length_squared(lighting.metalDirectionToLight) >
                        Float.ulpOfOne,
                      lighting.directLinearRGB.x >= 0,
                      lighting.directLinearRGB.y >= 0,
                      lighting.directLinearRGB.z >= 0,
                      lighting.ambientLinearRGB.x >= 0,
                      lighting.ambientLinearRGB.y >= 0,
                      lighting.ambientLinearRGB.z >= 0 else {
                    throw WorldSceneError.invalidEnvironmentLighting
                }
            }
            for (index, sun) in scene.sunSprites.enumerated() {
                let layers = [sun.core, sun.overlay]
                guard isFinite(sun.sourceDirectionToSun),
                      isFinite(sun.metalDirectionToSun),
                      simd_length_squared(sun.metalDirectionToSun) >
                        Float.ulpOfOne,
                      sun.hdrColorScale.isFinite,
                      sun.hdrColorScale >= 0,
                      sun.hdrColorScale <= 100,
                      layers.allSatisfy({ layer in
                          !layer.materialName.trimmingCharacters(
                              in: .whitespacesAndNewlines
                          ).isEmpty &&
                            layer.size.isFinite && layer.size > 0 &&
                            layer.displayRGB.x.isFinite &&
                            layer.displayRGB.y.isFinite &&
                            layer.displayRGB.z.isFinite &&
                            layer.displayRGB.x >= 0 && layer.displayRGB.x <= 1 &&
                            layer.displayRGB.y >= 0 && layer.displayRGB.y <= 1 &&
                            layer.displayRGB.z >= 0 && layer.displayRGB.z <= 1
                      }) else {
                    throw WorldSceneError.invalidSunSprite(index: index)
                }
            }
        }

        func reportRendererFailure(
            meshIdentifier: String,
            reason: GModMetalWorldRendererFailureReason
        ) {
            worldFramePresentationSink.fail(
                meshIdentifier: meshIdentifier,
                reason: reason
            )
        }

        private struct WorldUploadBudget {
            // All water and mirror views in a frame share the same entities.
            var uploadedDynamicEntities = false
            // Frame refreshes must not consume the initial upload needed
            // to admit a new map. Reuse one GPU slot per animated binding.
            var refreshBytes = maximumByteCount
            mutating func reserveRefresh(_ bytes: Int) -> Bool {
                guard bytes <= refreshBytes || refreshBytes == Self.maximumByteCount else { return false }
                refreshBytes = max(0,refreshBytes - bytes)
                return true
            }
            static let maximumTextureCount = 1
            static let maximumByteCount = 16 * 1_024 * 1_024

            var remainingTextureCount = maximumTextureCount
            var remainingByteCount = maximumByteCount

            mutating func reserve(byteCount: Int) -> Bool {
                guard byteCount >= 0,
                      remainingTextureCount > 0 else { return false }
                if byteCount > remainingByteCount {
                    // A retained Source bitmap larger than the ordinary
                    // per-frame budget must still make forward progress. Admit
                    // it alone; the App-side bitmap retention policy remains
                    // the hard allocation boundary.
                    guard remainingTextureCount == Self.maximumTextureCount,
                          remainingByteCount == Self.maximumByteCount else {
                        return false
                    }
                    remainingTextureCount = 0
                    remainingByteCount = 0
                    return true
                }
                remainingTextureCount -= 1
                remainingByteCount -= byteCount
                return true
            }
        }

        private struct WorldDrawResult {
            let eye: SIMD3<Float>
            let uniforms: WorldUniforms
            let drawsDynamicEntities: Bool
            let uploadedTextureCount: Int
            let requiredTextureCount: Int
            let failureReason: GModMetalWorldRendererFailureReason?

            var isReadyForPresentation: Bool {
                failureReason == nil &&
                    uploadedTextureCount == requiredTextureCount
            }
        }

        private func requiredWorldTextures(
            for scene: GModMetalWorldScene
        ) -> [String: GModMetalSurfaceBitmap] {
            var required: [String: GModMetalSurfaceBitmap] = [:]
            for range in scene.materialRanges {
                switch range.renderLayer {
                case .world:
                    break
                case .sky2D:
                    guard GModMetalSkyVisibilityRenderContract.draws2D(
                        scene.skyboxVisibility
                    ) else { continue }
                    if let stars = scene.skyPaint?.starTexture, range.skyboxName == "painted" {
                        required[Self.worldTextureKey(for: stars, isSRGB: false)] = stars
                        continue
                    }
                case .sky3D:
                    guard GModMetalSkyVisibilityRenderContract.draws3D(
                        scene.skyboxVisibility
                    ) else { continue }
                }
                if let bitmap = range.bitmap {
                    required[Self.worldTextureKey(
                        for: bitmap,
                        isSRGB: true
                    )] = bitmap
                }
                range.terrainMaterial?.pbr?.visit { bitmap, srgb in
                    required[Self.worldTextureKey(for: bitmap, isSRGB: srgb)] = bitmap
                }
                range.terrainMaterial?.forEachLinearAuxiliaryBitmap { bitmap in
                    required[Self.worldTextureKey(for: bitmap, isSRGB: false)] = bitmap
                }
                if let bitmap = range.terrainMaterial?.detail?.bitmap {
                    required[Self.worldTextureKey(
                        for: bitmap,
                        isSRGB: range.terrainMaterial?.detail?.samplesAsSRGB == true
                    )] = bitmap
                }
                if let bitmap = range.terrainMaterial?.vertexTransition?
                    .baseTexture2Bitmap {
                    required[Self.worldTextureKey(
                        for: bitmap,
                        isSRGB: true
                    )] = bitmap
                }
                if let bitmap = range.terrainMaterial?.vertexTransition?
                    .blendModulateBitmap {
                    required[Self.worldTextureKey(
                        for: bitmap,
                        isSRGB: false
                    )] = bitmap
                }
                let waterCameraZ: Float
                if range.renderLayer == .sky3D, let sky3D = scene.sky3D {
                    waterCameraZ = GModMetalSky3DProjectionContract.sourceCameraEye(
                        worldEye: scene.cameraEye,
                        sky: sky3D
                    ).z
                } else {
                    waterCameraZ = scene.cameraEye.z
                }
                if let surface = range.waterSurface,
                   let material = range.waterMaterial,
                   GModMetalWaterRenderContract.shouldRender(
                       material,
                       surface: surface,
                       cameraZ: waterCameraZ
                   ),
                   let normalBitmap = material.primaryBitmap {
                    required[Self.worldTextureKey(
                        for: normalBitmap,
                        isSRGB: false
                    )] = normalBitmap
                    if let offset = material.secondSamplerBitmap {
                        required[Self.worldTextureKey(for: offset, isSRGB: false)] = offset
                    }
                }
            }
            if GModMetalSkyVisibilityRenderContract.draws2D(
                scene.skyboxVisibility
            ) {
                for sun in scene.sunSprites {
                    for layer in [sun.core, sun.overlay] {
                        guard let bitmap = layer.bitmap else { continue }
                        required[Self.worldTextureKey(
                            for: bitmap,
                            isSRGB: true
                        )] = bitmap
                    }
                }
            }
            return required
        }

        private static func validateCamera(
            _ scene: GModMetalWorldScene
        ) throws {
            guard isFinite(scene.cameraEye), isFinite(scene.metalCameraEye) else {
                throw WorldSceneError.invalidCameraEye
            }
            guard scene.verticalFieldOfViewRadians.isFinite,
                  scene.verticalFieldOfViewRadians > 0,
                  scene.verticalFieldOfViewRadians < .pi else {
                throw WorldSceneError.invalidCameraFieldOfView
            }
            guard
                isFinite(scene.cameraForward),
                isFinite(scene.metalCameraForward)
            else {
                throw WorldSceneError.invalidCameraForward
            }
            let lengthSquared = simd_length_squared(scene.metalCameraForward)
            guard lengthSquared.isFinite,
                  lengthSquared > Float.ulpOfOne
            else {
                throw WorldSceneError.zeroCameraForward
            }
            guard isFinite(scene.cameraUp), isFinite(scene.metalCameraUp) else {
                throw WorldSceneError.invalidCameraUp
            }
            let upLengthSquared = simd_length_squared(scene.metalCameraUp)
            let rightLengthSquared = simd_length_squared(simd_cross(
                scene.metalCameraForward,
                scene.metalCameraUp
            ))
            guard upLengthSquared.isFinite,
                  upLengthSquared > Float.ulpOfOne,
                  rightLengthSquared.isFinite,
                  rightLengthSquared > Float.ulpOfOne else {
                throw WorldSceneError.degenerateCameraBasis
            }
        }

        private static func isFinite(_ value: SIMD3<Float>) -> Bool {
            value.x.isFinite && value.y.isFinite && value.z.isFinite
        }

        private static func isFinite(
            _ value: GModMetalWorldUVTransform
        ) -> Bool {
            isFinite(value.row0) && isFinite(value.row1)
        }

        public func draw(
            in view: MTKView
        ) {

            reportViewport(
                logicalSize: view.bounds.size,
                drawableSize: view.drawableSize
            )

            guard let device = view.device else {
                if let meshIdentifier = activeWorldScene?.meshIdentifier {
                    worldFramePresentationSink.fail(
                        meshIdentifier: meshIdentifier,
                        reason: .metalDeviceUnavailable
                    )
                }
                return
            }
            framePalettes.removeAll(keepingCapacity: true)
            let pendingScenes = takePendingScenes()
            applyPendingWorldScene(pendingScenes.world, device: device)
            // A button may fire with a stationary camera. Avoid writing to a
            // texture sampled by an earlier in-flight command buffer.
            if let atlas = activeWorldScene?.lightmapAtlas,
               let cached = cachedWorldLightmap, cached.switches != activeDynamics.brushes.lightStyles {
                do {
                    cachedWorldLightmap = try Self.makeWorldLightmapTexture(atlas,
                        switches:activeDynamics.brushes.lightStyles,device:device)
                    worldLightmapIssue = nil
                } catch {
                    worldLightmapIssue = String(describing:error)
                }
            }
            applyPendingDynamicEntityScene(pendingScenes.dynamicEntity)
            applyPendingFirstPersonViewModelScene(
                pendingScenes.firstPersonViewModel
            )
            applyPendingSurfaceScene(pendingScenes.surface)

            if let scene = activeWorldScene,
               let rendererSetupFailureReason {
                worldFramePresentationSink.fail(
                    meshIdentifier: scene.meshIdentifier,
                    reason: rendererSetupFailureReason
                )
                return
            }

            guard
                let commandQueue,
                let worldPipeline,
                let worldTexturedPipeline,
                let worldLightmappedPipeline,
                let worldTexturedLightmappedPipeline,
                let worldMissingMaterialPipeline,
                let dynamicEntityPipelines,
                let firstPersonViewModelTexturedPipeline,
                let worldSkyboxPipeline,
                let worldSceneCopyPipeline,
                let worldSunSpritePipeline,
                let worldWaterSolidPipeline,
                let worldWaterNormalPipeline,
                let worldWaterCompositeSolidPipeline,
                let worldWaterCompositeNormalPipeline,
                let surfaceSolidPipeline,
                let surfaceTexturedPipeline,
                let depthState,
                let skyboxDepthState,
                let waterDepthState,
                let surfaceDepthState,
                !surfaceSamplerStates.isEmpty,
                let worldSamplerState,
                let worldLightmapSamplerState,
                let skyboxSamplerState
            else {
                if let meshIdentifier = activeWorldScene?.meshIdentifier {
                    worldFramePresentationSink.fail(
                        meshIdentifier: meshIdentifier,
                        reason: .setupFailed(
                            "required Metal renderer state is unavailable"
                        )
                    )
                }
                return
            }

            // A temporarily unavailable drawable is normal while UIKit is
            // resizing/backgrounding and is not a renderer failure.
            guard let descriptor = view.currentRenderPassDescriptor,
                  let drawable = view.currentDrawable else {
                return
            }

            let now =
                CACurrentMediaTime()

            var delta =
                now - lastFrameTime

            lastFrameTime =
                now

            if delta < 0 {
                delta = 0
            }

            if delta > 0.25 {
                delta = 0.25
            }

            let ticks =
                engine.frame(
                    deltaTime:
                        delta
                )

            let viewportDimensions = currentViewportDimensions()
            let logicalViewport = SIMD2<Int>(
                viewportDimensions?.logicalWidth ?? 1,
                viewportDimensions?.logicalHeight ?? 1
            )
            let drawableViewport = SIMD2<Int>(
                drawable.texture.width,
                drawable.texture.height
            )
            onFrame(
                GModMetalFrameRequest(
                    fixedTickCount: ticks,
                    viewportWidth: logicalViewport.x,
                    viewportHeight: logicalViewport.y
                )
            )

            statsElapsed += delta
            statsFrames &+= 1
            statsTicks &+= UInt64(ticks)

            updateStatsIfNeeded()

            descriptor.depthAttachment.clearDepth = 1.0
            descriptor.depthAttachment.loadAction = .clear

            guard let commandBuffer = commandQueue.makeCommandBuffer() else {
                if let meshIdentifier = activeWorldScene?.meshIdentifier {
                    worldFramePresentationSink.fail(
                        meshIdentifier: meshIdentifier,
                        reason: .commandBufferCreationFailed
                    )
                }
                return
            }
            let worldPair: (scene: GModMetalWorldScene, mesh: CachedWorldMesh)? = {
                guard let scene = activeWorldScene,
                      let mesh = cachedWorldMesh,
                      mesh.identifier == scene.meshIdentifier,
                      mesh.vertexCount == scene.metalPositions.count,
                      mesh.indexCount == scene.indices.count else { return nil }
                return (scene, mesh)
            }()
            // Each participating view snapshots its own completed opaque scene.
            // Skip the depth store and HDR blit on water when no model qualifies.
            let needsRefraction = worldPair != nil && (
                activeDynamicEntityScene?.resources.contains {
                    $0.drawRanges.contains { $0.studioSurface?.refract != nil || $0.studioSurface?.effects.cloak?.needsFrameCopy == true }
                } == true || activeDynamics.studio.contains { pose in
                    pose.model.materials.contains { $0.projection != nil || $0.effects.cloak?.needsFrameCopy == true }
                }
            )
            if !needsRefraction { refractionSnapshot = nil }
            let replayOnWater = needsRefraction && (waterFrameCopies ||
                activeDynamicEntityScene?.resources.contains { resource in
                    GModMetalStudioView.eligibleOnWater(resource.drawRanges.lazy.map {
                        $0.studioSurface?.effects.cloak?.needsFrameCopy == true ? true : $0.studioSurface?.refract?.requestsFrameCopy
                    })
                } == true || activeDynamics.studio.contains { pose in
                    GModMetalStudioView.eligibleOnWater(pose.model.materials.lazy.map { material in
                        material.effects.cloak?.needsFrameCopy == true ? true :
                            material.projection.map { GModMetalStudioRefract.needsFrameCopy($0.document) }
                    })
                })
            func needsReplay(_ view: GModMetalStudioView) -> Bool {
                view.excludesFrameCopies(allowWaterCopies:waterFrameCopies) ? replayOnWater : needsRefraction
            }
            func replayStudio(_ result: WorldDrawResult, in pass: MTLRenderPassDescriptor,
                              view: GModMetalStudioView, viewport: MTLViewport? = nil) -> Bool {
                guard needsReplay(view), result.drawsDynamicEntities else { return true }
                guard let color = pass.colorAttachments[0].texture, let depth = pass.depthAttachment.texture else {
                    return false
                }
                return self.drawRefractiveModels(result,view:view,color:color,depth:depth,viewport:viewport,
                    pipelines:dynamicEntityPipelines,opaque:depthState,
                    translucent:waterDepthState,command:commandBuffer)
            }
            var worldUploadBudget = WorldUploadBudget()
            prepareSandbox(device:device)
            prepareFlashlight(device:device, command:commandBuffer, depth:depthState, pair:worldPair,
                              sampler:worldSamplerState, budget:&worldUploadBudget)
            let waterBatches = worldPair.map {
                $0.scene.visibleWaterBatches(aspect: Float(drawableViewport.x) / Float(max(1, drawableViewport.y)))
            } ?? []
            let targetPlans = waterBatches.filter { $0.usesTargets }.map { $0.plan }
            var waterViewport = GModMetalWaterRenderTargetContract.viewport(
                drawableViewport, targetPlaneCount: targetPlans.count
            )
            var waterTargets: CachedWaterRenderTargets?
            waterRenderTargetIssue = nil
            if !targetPlans.isEmpty {
                // Keep a successful reduced allocation for the same request
                // rather than churning between sizes every frame.
                if requestedWaterViewport == waterViewport, let cached = cachedWaterRenderTargets {
                    waterViewport = .init(cached.width, cached.height)
                } else {
                    requestedWaterViewport = waterViewport
                }
                // Encode and consume one plane at a time. A low-memory device
                // can retry with quarter-area targets before falling back.
                for attempt in 0...1 {
                    if let cached = cachedWaterRenderTargets,
                       cached.width != waterViewport.x || cached.height != waterViewport.y {
                        cachedWaterRenderTargets = nil
                    }
                    do {
                        waterTargets = try waterRenderTargets(
                            device: device,
                            width: waterViewport.x,
                            height: waterViewport.y,
                            colorPixelFormat: GModMetalWorldColorSpaceContract.scenePixelFormat,
                            depthPixelFormat: descriptor.depthAttachment.texture?.pixelFormat ?? .depth32Float
                        )
                        if requestedWaterViewport != waterViewport {
                            waterRenderTargetIssue = "Using reduced water targets after allocation failure"
                        }
                        break
                    } catch {
                        waterRenderTargetIssue = String(describing: error)
                        if attempt == 0 {
                            waterViewport = .init(max(1, waterViewport.x / 2), max(1, waterViewport.y / 2))
                        }
                    }
                }
            } else {
                cachedWaterRenderTargets = nil
            }
            // Source uses the two named water textures for glass. Encode
            // both clipped views before the main world samples them. Water
            // gets to reuse these attachments only after that draw ends.
            var glassPasses = [Int:[GlassDraw]]()
            let glassViews = worldPair.map {
                GModMetalGlassView.visible($0.scene,aspect:Float(drawableViewport.x)/Float(max(1,drawableViewport.y)),
                                           brushes:activeDynamics.brushes)
            } ?? []
            let glassSize = GModMetalGlassView.viewport(drawableViewport,planes:glassViews.count)
            prepareShadows(device:device,command:commandBuffer,depth:depthState,scene:worldPair?.scene,
                           viewport:drawableViewport,glass:glassViews,
                           water:waterTargets == nil ? [] : targetPlans,waterViewport:waterViewport)
            // All planes survive until the main world pass samples them.
            // Water runs later and can reuse slot zero when dimensions agree.
            let reuse = waterTargets != nil && glassSize == waterViewport
            glassTargets = glassTargets.filter { $0.key < glassViews.count && (!reuse || $0.key != 0) }
            for (slot,glass) in glassViews.enumerated() {
                guard let pair = worldPair, glassPipeline != nil else { break }
                do {
                    let rt: CachedWaterRenderTargets
                    if slot == 0, reuse, let waterTargets {
                        rt = waterTargets
                    } else {
                        rt = try waterRenderTargets(
                            device:device,width:glassSize.x,height:glassSize.y,
                            colorPixelFormat:GModMetalWorldColorSpaceContract.scenePixelFormat,
                            depthPixelFormat:descriptor.depthAttachment.texture?.pixelFormat ?? .depth32Float,
                            glassSlot:slot)
                    }
                    for reflection in [true,false] {
                        guard reflection ? glass.reflect : glass.refract else { continue }
                        let eye = reflection ? glass.eye : pair.scene.metalCameraEye
                        let forward = reflection ? glass.forward : pair.scene.metalCameraForward
                        let up = reflection ? glass.up : pair.scene.metalCameraUp
                        let pass = MTLRenderPassDescriptor()
                        pass.colorAttachments[0].texture = reflection ? rt.reflectionColor : rt.refractionColor
                        pass.colorAttachments[0].loadAction = .clear
                        pass.colorAttachments[0].clearColor = descriptor.colorAttachments[0].clearColor
                        pass.colorAttachments[0].storeAction = .store
                        pass.depthAttachment.texture = rt.depth
                        pass.depthAttachment.clearDepth = 1
                        pass.depthAttachment.loadAction = .clear
                        pass.depthAttachment.storeAction = .dontCare
                        guard let sky = commandBuffer.makeRenderCommandEncoder(descriptor:pass) else {
                            throw ProjectorError.allocation
                        }
                        sky.label = "Source glass sky"
                        sky.setCullMode(.none)
                        drawWorldSky(scene:pair.scene,mesh:pair.mesh,viewport:glassSize,
                            metalCameraEye:eye,metalCameraForward:forward,metalCameraUp:up,
                            draws2DSky:true,draws3DSky:true,rendersWater:false,
                            device:device,uploadBudget:&worldUploadBudget,
                            solidPipeline:worldPipeline,texturedPipeline:worldTexturedPipeline,
                            lightmappedPipeline:worldLightmappedPipeline,
                            texturedLightmappedPipeline:worldTexturedLightmappedPipeline,
                            missingMaterialPipeline:worldMissingMaterialPipeline,
                            skyboxPipeline:worldSkyboxPipeline,waterSolidPipeline:worldWaterSolidPipeline,
                            waterNormalPipeline:worldWaterNormalPipeline,worldDepthState:depthState,
                            skyboxDepthState:skyboxDepthState,waterDepthState:waterDepthState,
                            worldSampler:worldSamplerState,lightmapSampler:worldLightmapSamplerState,
                            skyboxSampler:skyboxSamplerState,encoder:sky)
                        sky.endEncoding()
                        pass.colorAttachments[0].loadAction = .load
                        if needsRefraction { pass.depthAttachment.storeAction = .store }
                        guard let viewEncoder = commandBuffer.makeRenderCommandEncoder(descriptor:pass) else {
                            throw ProjectorError.allocation
                        }
                        viewEncoder.label = reflection ? "CReflectiveGlassView" : "CRefractiveGlassView"
                        viewEncoder.setCullMode(.none)
                        let glassResult = drawWorld(scene:pair.scene,mesh:pair.mesh,viewport:glassSize,
                            metalCameraEye:eye,metalCameraForward:forward,metalCameraUp:up,
                            clipPlane:reflection ? glass.reflectionClip : glass.refractionClip,
                            rendersWater:false,drawsDynamicEntities:true,usesWorldVisibility:false,
                            recordsDiagnostics:false,device:device,uploadBudget:&worldUploadBudget,
                            solidPipeline:worldPipeline,texturedPipeline:worldTexturedPipeline,
                            lightmappedPipeline:worldLightmappedPipeline,
                            texturedLightmappedPipeline:worldTexturedLightmappedPipeline,
                            missingMaterialPipeline:worldMissingMaterialPipeline,dynamicEntityPipelines:dynamicEntityPipelines,
                            skyboxPipeline:worldSkyboxPipeline,waterSolidPipeline:worldWaterSolidPipeline,
                            waterNormalPipeline:worldWaterNormalPipeline,worldDepthState:depthState,
                            skyboxDepthState:skyboxDepthState,waterDepthState:waterDepthState,
                            worldSampler:worldSamplerState,lightmapSampler:worldLightmapSamplerState,
                            skyboxSampler:skyboxSamplerState,encoder:viewEncoder)
                        viewEncoder.endEncoding()
                        guard replayStudio(glassResult,in:pass,view:.glass) else { throw ProjectorError.allocation }
                    }
                    for surface in glass.surfaces {
                        glassPasses[surface.rangeStart,default:[]].append(.init(surface:surface,targets:rt))
                    }
                } catch {
                    waterRenderTargetIssue = "Glass render targets: " + String(describing:error)
                }
            }
            let submergedPlan = waterTargets == nil
                ? nil : worldPair?.scene.submergedWaterPlan(in: waterBatches)
            let eyeIsBelowPlannedWater = submergedPlan != nil

            // Reflection, refraction and the main scene must use the same
            // linear working space. Keep VGUI and viewmodels on the drawable.
            let skyDescriptor = descriptor.copy() as! MTLRenderPassDescriptor
            if let pair = worldPair {
                guard let target = sceneTarget(device:device,width:drawableViewport.x,height:drawableViewport.y) else {
                    worldFramePresentationSink.fail(meshIdentifier:pair.scene.meshIdentifier,
                        reason:.setupFailed("RGBA16Float world target allocation failed"))
                    return
                }
                skyDescriptor.colorAttachments[0].texture = target
            } else {
                linearScene = nil
                cachedWaterRenderTargets = nil
            }
            skyDescriptor.colorAttachments[0].storeAction = .store
            skyDescriptor.depthAttachment.storeAction = .dontCare
            var storedSkyColor = false
            if let pair = worldPair {
                worldTextureUploadFailureReason = nil
                guard let skyEncoder = commandBuffer.makeRenderCommandEncoder(
                    descriptor: skyDescriptor
                ) else {
                    worldFramePresentationSink.fail(
                        meshIdentifier: pair.scene.meshIdentifier,
                        reason: .renderEncoderCreationFailed
                    )
                    return
                }
                skyEncoder.setCullMode(.none)
                drawWorldSky(
                    scene: pair.scene,
                    mesh: pair.mesh,
                    viewport: drawableViewport,
                    metalCameraEye: pair.scene.metalCameraEye,
                    metalCameraForward: pair.scene.metalCameraForward,
                    metalCameraUp: pair.scene.metalCameraUp,
                    draws2DSky: !eyeIsBelowPlannedWater,
                    draws3DSky: !eyeIsBelowPlannedWater,
                    recordsSkyDiagnostics: true,
                    // Skybox water does not belong to the main world's batch list.
                    rendersWater: true,
                    device: device,
                    uploadBudget: &worldUploadBudget,
                    solidPipeline: worldPipeline,
                    texturedPipeline: worldTexturedPipeline,
                    lightmappedPipeline: worldLightmappedPipeline,
                    texturedLightmappedPipeline: worldTexturedLightmappedPipeline,
                    missingMaterialPipeline: worldMissingMaterialPipeline,
                    skyboxPipeline: worldSkyboxPipeline,
                    waterSolidPipeline: worldWaterSolidPipeline,
                    waterNormalPipeline: worldWaterNormalPipeline,
                    worldDepthState: depthState,
                    skyboxDepthState: skyboxDepthState,
                    waterDepthState: waterDepthState,
                    worldSampler: worldSamplerState,
                    lightmapSampler: worldLightmapSamplerState,
                    skyboxSampler: skyboxSamplerState,
                    encoder: skyEncoder
                )
                if !eyeIsBelowPlannedWater {
                    drawWorldSunSprites(
                        scene: pair.scene,
                        viewport: drawableViewport,
                        metalCameraEye: pair.scene.metalCameraEye,
                        metalCameraForward: pair.scene.metalCameraForward,
                        metalCameraUp: pair.scene.metalCameraUp,
                        device: device,
                        uploadBudget: &worldUploadBudget,
                        pipeline: worldSunSpritePipeline,
                        depthState: skyboxDepthState,
                        encoder: skyEncoder
                    )
                }
                skyEncoder.endEncoding()
                storedSkyColor = true
            } else {
                worldTextureUploadFailureReason = nil
            }

            let luaFrame = activeDynamics.sandbox.luaRender.nextPresentation()
            let worldDescriptor = skyDescriptor.copy() as! MTLRenderPassDescriptor
            if storedSkyColor {
                worldDescriptor.colorAttachments[0].loadAction = .load
            }
            worldDescriptor.colorAttachments[0].storeAction = .store
            worldDescriptor.depthAttachment.loadAction = .clear
            worldDescriptor.depthAttachment.storeAction =
                waterTargets == nil && luaFrame.commands.isEmpty && !needsRefraction ? .dontCare : .store
            guard let encoder = commandBuffer.makeRenderCommandEncoder(
                descriptor: worldDescriptor
            ) else {
                if let meshIdentifier = activeWorldScene?.meshIdentifier {
                    worldFramePresentationSink.fail(
                        meshIdentifier: meshIdentifier,
                        reason: .renderEncoderCreationFailed
                    )
                }
                return
            }
            encoder.setDepthStencilState(depthState)
            encoder.setCullMode(.none)

            var mainView: WorldDrawResult?
            var encodedWorldIdentifier: String?
            if let pair = worldPair {
                let mainClipPlane = submergedPlan.map {
                    GModMetalWaterClipPlaneContract.underwaterMain(sourceSurfaceZ: $0.sourceSurfaceZ)
                } ?? GModMetalWaterClipPlaneContract.disabled
                let drawResult = drawWorld(
                    scene: pair.scene,
                    mesh: pair.mesh,
                    viewport: drawableViewport,
                    metalCameraEye: pair.scene.metalCameraEye,
                    metalCameraForward: pair.scene.metalCameraForward,
                    metalCameraUp: pair.scene.metalCameraUp,
                    clipPlane: mainClipPlane,
                    glassPasses: glassPasses,
                    rendersWater: waterTargets == nil,
                    drawsDynamicEntities: true,
                    usesWorldVisibility: true,
                    recordsDiagnostics: true,
                    device: device,
                    uploadBudget: &worldUploadBudget,
                    solidPipeline: worldPipeline,
                    texturedPipeline: worldTexturedPipeline,
                    lightmappedPipeline: worldLightmappedPipeline,
                    texturedLightmappedPipeline: worldTexturedLightmappedPipeline,
                    missingMaterialPipeline: worldMissingMaterialPipeline,
                    dynamicEntityPipelines: dynamicEntityPipelines,
                    skyboxPipeline: worldSkyboxPipeline,
                    waterSolidPipeline: worldWaterSolidPipeline,
                    waterNormalPipeline: worldWaterNormalPipeline,
                    worldDepthState: depthState,
                    skyboxDepthState: skyboxDepthState,
                    waterDepthState: waterDepthState,
                    worldSampler: worldSamplerState,
                    lightmapSampler: worldLightmapSamplerState,
                    skyboxSampler: skyboxSamplerState,
                    encoder: encoder
                )
                mainView = drawResult
                worldFramePresentationSink.publishProgress(
                    GModMetalWorldTextureUploadProgress(
                        meshIdentifier: pair.scene.meshIdentifier,
                        uploadedTextureCount: drawResult.uploadedTextureCount,
                        requiredTextureCount: drawResult.requiredTextureCount
                    )
                )
                if let failureReason = drawResult.failureReason {
                    worldFramePresentationSink.fail(
                        meshIdentifier: pair.scene.meshIdentifier,
                        reason: failureReason
                    )
                } else if drawResult.isReadyForPresentation {
                    encodedWorldIdentifier = pair.scene.meshIdentifier
                }
            }

            encoder.endEncoding()

            // Use the same attachments for every height. Each composite ends
            // before the next clipped view overwrites the previous contents.
            for (index, batch) in waterBatches.enumerated() {
                guard let pair = worldPair, let waterTargets else { break }
                let waterPlan = batch.plan
                if waterPlan.requiresRefraction {
                    // The side of this plane decides whether to draw an
                    // out-of-water view. The main eye can belong to another leaf.
                    let eyeIsBelowWater = pair.scene.cameraEye.z < waterPlan.sourceSurfaceZ
                    if eyeIsBelowWater {
                        let refractionSkyDescriptor = waterTargets.clippedPass(
                            reflecting: false, clearColor: descriptor.colorAttachments[0].clearColor
                        )
                        guard let refractionSkyEncoder =
                            commandBuffer.makeRenderCommandEncoder(
                                descriptor: refractionSkyDescriptor
                            ) else {
                            worldFramePresentationSink.fail(
                                meshIdentifier: pair.scene.meshIdentifier,
                                reason: .renderEncoderCreationFailed
                            )
                            return
                        }
                        refractionSkyEncoder.setCullMode(.none)
                        drawWorldSky(
                            scene: pair.scene,
                            mesh: pair.mesh,
                            viewport: waterViewport,
                            metalCameraEye: pair.scene.metalCameraEye,
                            metalCameraForward: pair.scene.metalCameraForward,
                            metalCameraUp: pair.scene.metalCameraUp,
                            draws2DSky: true,
                            draws3DSky: true,
                            rendersWater: false,
                            device: device,
                            uploadBudget: &worldUploadBudget,
                            solidPipeline: worldPipeline,
                            texturedPipeline: worldTexturedPipeline,
                            lightmappedPipeline: worldLightmappedPipeline,
                            texturedLightmappedPipeline:
                                worldTexturedLightmappedPipeline,
                            missingMaterialPipeline: worldMissingMaterialPipeline,
                            skyboxPipeline: worldSkyboxPipeline,
                            waterSolidPipeline: worldWaterSolidPipeline,
                            waterNormalPipeline: worldWaterNormalPipeline,
                            worldDepthState: depthState,
                            skyboxDepthState: skyboxDepthState,
                            waterDepthState: waterDepthState,
                            worldSampler: worldSamplerState,
                            lightmapSampler: worldLightmapSamplerState,
                            skyboxSampler: skyboxSamplerState,
                            encoder: refractionSkyEncoder
                        )
                        refractionSkyEncoder.endEncoding()
                    }

                    let refractionWorldDescriptor = waterTargets.clippedPass(
                        reflecting: false, clearColor: descriptor.colorAttachments[0].clearColor,
                        loadColor: eyeIsBelowWater
                    )
                    let refractionView: GModMetalStudioView = eyeIsBelowWater ? .underwaterExit : .waterRefraction
                    if needsReplay(refractionView) { refractionWorldDescriptor.depthAttachment.storeAction = .store }
                    guard let refractionEncoder =
                        commandBuffer.makeRenderCommandEncoder(
                            descriptor: refractionWorldDescriptor
                        ) else {
                        worldFramePresentationSink.fail(
                            meshIdentifier: pair.scene.meshIdentifier,
                            reason: .renderEncoderCreationFailed
                        )
                        return
                    }
                    refractionEncoder.setCullMode(.none)
                    let refractionResult = drawWorld(
                        scene: pair.scene,
                        mesh: pair.mesh,
                        viewport: waterViewport,
                        metalCameraEye: pair.scene.metalCameraEye,
                        metalCameraForward: pair.scene.metalCameraForward,
                        metalCameraUp: pair.scene.metalCameraUp,
                        clipPlane: GModMetalWaterClipPlaneContract.refraction(
                            sourceSurfaceZ: waterPlan.sourceSurfaceZ,
                            sourceCameraZ: pair.scene.cameraEye.z
                        ),
                        waterRefractionFog: waterPlan.refractionFog,
                        studioView: refractionView,
                        rendersWater: false,
                        drawsDynamicEntities: true,
                        usesWorldVisibility: false,
                        recordsDiagnostics: false,
                        device: device,
                        uploadBudget: &worldUploadBudget,
                        solidPipeline: worldPipeline,
                        texturedPipeline: worldTexturedPipeline,
                        lightmappedPipeline: worldLightmappedPipeline,
                        texturedLightmappedPipeline:
                            worldTexturedLightmappedPipeline,
                        missingMaterialPipeline: worldMissingMaterialPipeline,
                        dynamicEntityPipelines: dynamicEntityPipelines,
                        skyboxPipeline: worldSkyboxPipeline,
                        waterSolidPipeline: worldWaterSolidPipeline,
                        waterNormalPipeline: worldWaterNormalPipeline,
                        worldDepthState: depthState,
                        skyboxDepthState: skyboxDepthState,
                        waterDepthState: waterDepthState,
                        worldSampler: worldSamplerState,
                        lightmapSampler: worldLightmapSamplerState,
                        skyboxSampler: skyboxSamplerState,
                        encoder: refractionEncoder
                    )
                    refractionEncoder.endEncoding()
                    guard replayStudio(refractionResult,in:refractionWorldDescriptor,
                                       view:refractionView) else {
                        worldFramePresentationSink.fail(meshIdentifier:pair.scene.meshIdentifier,
                                                        reason:.renderEncoderCreationFailed)
                        return
                    }
                }

                if waterPlan.requiresReflection {
                    let reflected =
                        GModMetalWaterReflectionContract.reflectedCamera(
                            eye: pair.scene.metalCameraEye,
                            forward: pair.scene.metalCameraForward,
                            up: pair.scene.metalCameraUp,
                            sourceSurfaceZ: waterPlan.sourceSurfaceZ
                        )
                    let reflectionSkyDescriptor = waterTargets.clippedPass(
                        reflecting: true, clearColor: descriptor.colorAttachments[0].clearColor
                    )
                    guard let reflectionSkyEncoder =
                        commandBuffer.makeRenderCommandEncoder(
                            descriptor: reflectionSkyDescriptor
                        ) else {
                        worldFramePresentationSink.fail(
                            meshIdentifier: pair.scene.meshIdentifier,
                            reason: .renderEncoderCreationFailed
                        )
                        return
                    }
                    reflectionSkyEncoder.setCullMode(.none)
                    drawWorldSky(
                        scene: pair.scene,
                        mesh: pair.mesh,
                        viewport: waterViewport,
                        metalCameraEye: reflected.eye,
                        // Draw the miniature world from the mirrored eye too.
                        // Do not recurse into a second water pass.
                        metalCameraForward: reflected.forward,
                        metalCameraUp: reflected.up,
                        draws2DSky: true,
                        draws3DSky: true,
                        rendersWater: false,
                        device: device,
                        uploadBudget: &worldUploadBudget,
                        solidPipeline: worldPipeline,
                        texturedPipeline: worldTexturedPipeline,
                        lightmappedPipeline: worldLightmappedPipeline,
                        texturedLightmappedPipeline:
                            worldTexturedLightmappedPipeline,
                        missingMaterialPipeline: worldMissingMaterialPipeline,
                        skyboxPipeline: worldSkyboxPipeline,
                        waterSolidPipeline: worldWaterSolidPipeline,
                        waterNormalPipeline: worldWaterNormalPipeline,
                        worldDepthState: depthState,
                        skyboxDepthState: skyboxDepthState,
                        waterDepthState: waterDepthState,
                        worldSampler: worldSamplerState,
                        lightmapSampler: worldLightmapSamplerState,
                        skyboxSampler: skyboxSamplerState,
                        encoder: reflectionSkyEncoder
                    )
                    drawWorldSunSprites(
                        scene: pair.scene,
                        viewport: waterViewport,
                        metalCameraEye: reflected.eye,
                        metalCameraForward: reflected.forward,
                        metalCameraUp: reflected.up,
                        device: device,
                        uploadBudget: &worldUploadBudget,
                        pipeline: worldSunSpritePipeline,
                        depthState: skyboxDepthState,
                        encoder: reflectionSkyEncoder
                    )
                    reflectionSkyEncoder.endEncoding()

                    let reflectionWorldDescriptor = waterTargets.clippedPass(
                        reflecting: true, clearColor: descriptor.colorAttachments[0].clearColor, loadColor: true
                    )
                    if needsReplay(.waterReflection) && waterPlan.drawsReflectedDynamicEntities {
                        reflectionWorldDescriptor.depthAttachment.storeAction = .store
                    }
                    guard let reflectionEncoder =
                        commandBuffer.makeRenderCommandEncoder(
                            descriptor: reflectionWorldDescriptor
                        ) else {
                        worldFramePresentationSink.fail(
                            meshIdentifier: pair.scene.meshIdentifier,
                            reason: .renderEncoderCreationFailed
                        )
                        return
                    }
                    reflectionEncoder.setCullMode(.none)
                    let reflectionResult = drawWorld(
                        scene: pair.scene,
                        mesh: pair.mesh,
                        viewport: waterViewport,
                        metalCameraEye: reflected.eye,
                        metalCameraForward: reflected.forward,
                        metalCameraUp: reflected.up,
                        clipPlane:
                            GModMetalWaterClipPlaneContract.reflection(
                                sourceSurfaceZ: waterPlan.sourceSurfaceZ,
                                sourceCameraZ: pair.scene.cameraEye.z
                        ),
                        studioView: .waterReflection,
                        rendersWater: false,
                        drawsDynamicEntities:
                            waterPlan.drawsReflectedDynamicEntities,
                        usesWorldVisibility: false,
                        recordsDiagnostics: false,
                        device: device,
                        uploadBudget: &worldUploadBudget,
                        solidPipeline: worldPipeline,
                        texturedPipeline: worldTexturedPipeline,
                        lightmappedPipeline: worldLightmappedPipeline,
                        texturedLightmappedPipeline:
                            worldTexturedLightmappedPipeline,
                        missingMaterialPipeline: worldMissingMaterialPipeline,
                        dynamicEntityPipelines: dynamicEntityPipelines,
                        skyboxPipeline: worldSkyboxPipeline,
                        waterSolidPipeline: worldWaterSolidPipeline,
                        waterNormalPipeline: worldWaterNormalPipeline,
                        worldDepthState: depthState,
                        skyboxDepthState: skyboxDepthState,
                        waterDepthState: waterDepthState,
                        worldSampler: worldSamplerState,
                        lightmapSampler: worldLightmapSamplerState,
                        skyboxSampler: skyboxSamplerState,
                        encoder: reflectionEncoder
                    )
                    reflectionEncoder.endEncoding()
                    guard replayStudio(reflectionResult,in:reflectionWorldDescriptor,
                                       view:.waterReflection) else {
                        worldFramePresentationSink.fail(meshIdentifier:pair.scene.meshIdentifier,
                                                        reason:.renderEncoderCreationFailed)
                        return
                    }
                }

                let compositeDescriptor = MTLRenderPassDescriptor()
                compositeDescriptor.depthAttachment.texture = descriptor.depthAttachment.texture
                compositeDescriptor.colorAttachments[0].texture = linearScene
                compositeDescriptor.colorAttachments[0].loadAction = .load
                compositeDescriptor.colorAttachments[0].storeAction = .store
                compositeDescriptor.depthAttachment.loadAction = .load
                // Later planes and Lua still test the original scene depth.
                let needsDepth = index + 1 < waterBatches.count || !luaFrame.commands.isEmpty || needsRefraction
                compositeDescriptor.depthAttachment.storeAction = needsDepth ? .store : .dontCare
                guard let compositeEncoder =
                    commandBuffer.makeRenderCommandEncoder(
                        descriptor: compositeDescriptor
                    ) else {
                    worldFramePresentationSink.fail(
                        meshIdentifier: pair.scene.meshIdentifier,
                        reason: .renderEncoderCreationFailed
                    )
                    return
                }
                compositeEncoder.setCullMode(.none)
                drawWorldWaterComposite(
                    scene: pair.scene,
                    mesh: pair.mesh,
                    batch: batch,
                    targets: waterTargets,
                    viewport: drawableViewport,
                    device: device,
                    uploadBudget: &worldUploadBudget,
                    solidPipeline: batch.usesTargets ? worldWaterCompositeSolidPipeline : worldWaterSolidPipeline,
                    normalPipeline: batch.usesTargets ? worldWaterCompositeNormalPipeline : worldWaterNormalPipeline,
                    waterDepthState: waterDepthState,
                    worldSampler: worldSamplerState,
                    encoder: compositeEncoder
                )
                compositeEncoder.endEncoding()
            }


            var viewReplayFailed = false
            if let pair = worldPair, let linearScene, let z = descriptor.depthAttachment.texture,
               !luaFrame.commands.isEmpty {
                let scene = pair.scene
                let projection = Self.makeWorldToClip(eye:scene.metalCameraEye,forward:scene.metalCameraForward,
                    up:scene.metalCameraUp,vertical:scene.verticalFieldOfViewRadians,
                    aspect:Float(drawableViewport.x)/Float(drawableViewport.y))
                luaRenderer?.encode(luaFrame,buffer:commandBuffer,color:linearScene,depth:z,
                    matrix:projection,eye:scene.metalCameraEye,forward:scene.metalCameraForward,up:scene.metalCameraUp,
                    material: { paths in
                        for key in paths {
                            guard let source = self.activeDynamics.sandbox.effectTextures[key] else { continue }
                            if let saved = self.toolImages[key], saved.source === source, !saved.linear {
                                return (saved.texture,source.additive)
                            }
                            if let texture = RigResource.texture(source.image,srgb:true,device:device) {
                                self.toolImages[key] = (source,texture,false)
                                return (texture,source.additive)
                            }
                        }
                        return nil
                    }, view: { request, viewport, pass in
                        // RenderView uses the real BSP/Studio pipelines, without recursively
                        // invoking a CLIENT hook or advancing simulation a second time.
                        let size = SIMD2(Swift.max(1,Int(viewport.width)),Swift.max(1,Int(viewport.height)))
                        func metal(_ v: SourceVector3) -> SIMD3<Float> { SIMD3(-v.y,v.z,-v.x) }
                        let eye = request.origin.map(metal) ?? scene.metalCameraEye
                        let forward = request.angles.map { metal($0.sourceBasis.forward) } ?? scene.metalCameraForward
                        let up = request.angles.map { metal($0.sourceBasis.up) } ?? scene.metalCameraUp
                        let vertical = request.fov.map { 2 * atan(tan($0 * Float.pi / 360) * 0.75) }
                            ?? scene.verticalFieldOfViewRadians
                        pass.depthAttachment.loadAction = .clear
                        guard let sky = commandBuffer.makeRenderCommandEncoder(descriptor:pass) else { return }
                        sky.setViewport(viewport)
                        sky.setCullMode(.none)
                        self.drawWorldSky(scene:scene,mesh:pair.mesh,viewport:size,
                            metalCameraEye:eye,metalCameraForward:forward,metalCameraUp:up,verticalOverride:vertical,
                            draws2DSky:true,draws3DSky:true,rendersWater:true,
                            device:device,uploadBudget:&worldUploadBudget,
                            solidPipeline:worldPipeline,texturedPipeline:worldTexturedPipeline,
                            lightmappedPipeline:worldLightmappedPipeline,
                            texturedLightmappedPipeline:worldTexturedLightmappedPipeline,
                            missingMaterialPipeline:worldMissingMaterialPipeline,skyboxPipeline:worldSkyboxPipeline,
                            waterSolidPipeline:worldWaterSolidPipeline,waterNormalPipeline:worldWaterNormalPipeline,
                            worldDepthState:depthState,skyboxDepthState:skyboxDepthState,waterDepthState:waterDepthState,
                            worldSampler:worldSamplerState,lightmapSampler:worldLightmapSamplerState,
                            skyboxSampler:skyboxSamplerState,encoder:sky)
                        sky.endEncoding()
                        guard let world = commandBuffer.makeRenderCommandEncoder(descriptor:pass) else { return }
                        world.setViewport(viewport)
                        world.setCullMode(.none)
                        world.setDepthStencilState(depthState)
                        let luaResult = self.drawWorld(scene:scene,mesh:pair.mesh,viewport:size,
                            metalCameraEye:eye,metalCameraForward:forward,metalCameraUp:up,
                            verticalOverride:vertical,nearOverride:request.near,farOverride:request.far,
                            clipPlane:GModMetalWaterClipPlaneContract.disabled,
                            rendersWater:true,drawsDynamicEntities:true,usesWorldVisibility:false,
                            recordsDiagnostics:false,device:device,uploadBudget:&worldUploadBudget,
                            solidPipeline:worldPipeline,texturedPipeline:worldTexturedPipeline,
                            lightmappedPipeline:worldLightmappedPipeline,
                            texturedLightmappedPipeline:worldTexturedLightmappedPipeline,
                            missingMaterialPipeline:worldMissingMaterialPipeline,dynamicEntityPipelines:dynamicEntityPipelines,
                            skyboxPipeline:worldSkyboxPipeline,waterSolidPipeline:worldWaterSolidPipeline,
                            waterNormalPipeline:worldWaterNormalPipeline,worldDepthState:depthState,
                            skyboxDepthState:skyboxDepthState,waterDepthState:waterDepthState,
                            worldSampler:worldSamplerState,lightmapSampler:worldLightmapSamplerState,
                            skyboxSampler:skyboxSamplerState,encoder:world)
                        world.endEncoding()
                        if !replayStudio(luaResult,in:pass,view:.lua,viewport:viewport) {
                            viewReplayFailed = true
                        }
                    })
            }

            if let pair = worldPair, let mainView,
               viewReplayFailed || !replayStudio(mainView,in:worldDescriptor,view:.main) {
                worldFramePresentationSink.fail(meshIdentifier:pair.scene.meshIdentifier,
                                                reason:.renderEncoderCreationFailed)
                return
            }

            let hdr: GModMetalPostProcess.Result?
            if let scene = worldPair?.scene, let tone = scene.toneMap, let linearScene {
                hdr = postProcess?.encode(commandBuffer, source: linearScene, mapID: scene.meshIdentifier,
                                          time: scene.sourceFixedTime,
                                          limits: SIMD4(tone.minimum, tone.maximum, tone.rate, tone.bloom),
                                          fixed: tone.fixedScale ?? 0)
            } else {
                postProcess?.reset()
                hdr = nil
            }

            // Viewmodels have a camera-space projection and a fresh depth
            // lifetime after the completed world/water image. VGUI remains
            // last and uses its depth-disabled surface contract.
            let foregroundDescriptor =
                descriptor.copy() as! MTLRenderPassDescriptor
            foregroundDescriptor.colorAttachments[0].texture = drawable.texture
            foregroundDescriptor.colorAttachments[0].loadAction = linearScene == nil ? .load : .dontCare
            foregroundDescriptor.colorAttachments[0].storeAction = .store
            foregroundDescriptor.depthAttachment.loadAction = .clear
            foregroundDescriptor.depthAttachment.storeAction = .dontCare
            guard let foregroundEncoder =
                commandBuffer.makeRenderCommandEncoder(
                    descriptor: foregroundDescriptor
                ) else {
                if let meshIdentifier = activeWorldScene?.meshIdentifier {
                    worldFramePresentationSink.fail(
                        meshIdentifier: meshIdentifier,
                        reason: .renderEncoderCreationFailed
                    )
                }
                return
            }
            if let linearScene {
                foregroundEncoder.setRenderPipelineState(worldSceneCopyPipeline)
                foregroundEncoder.setDepthStencilState(surfaceDepthState)
                foregroundEncoder.setCullMode(.none)
                // The underwater Refract pass samples the linear scene before
                // the viewmodel, VGUI and the host's touch controls are drawn.
                var warp = GModMetalWaterOverlay.Uniforms()
                var overlayTexture = linearScene
                var secondaryTexture = linearScene
                var tintTexture = linearScene
                if eyeIsBelowPlannedWater, let scene = worldPair?.scene,
                   let overlay = scene.underwaterOverlay(at: scene.cameraEye),
                   let bitmap = overlay.bitmap,
                   let texture = worldTexture(for: bitmap, device: device,
                                              uploadBudget: &worldUploadBudget, isSRGB: false) {
                    let secondary = overlay.secondaryNormal.flatMap {
                        worldTexture(for:$0,device:device,uploadBudget:&worldUploadBudget,isSRGB:false)
                    }
                    let tint = overlay.tintBitmap.flatMap {
                        worldTexture(for:$0,device:device,uploadBudget:&worldUploadBudget,isSRGB:true)
                    }
                    warp = overlay.uniforms(at:scene.sourceFixedTime,
                        hasSecondary:secondary != nil,hasTint:tint != nil)
                    overlayTexture = texture
                    secondaryTexture = secondary ?? texture
                    tintTexture = tint ?? texture
                }
                foregroundEncoder.setFragmentBytes(&warp, length: MemoryLayout<GModMetalWaterOverlay.Uniforms>.stride, index: 2)
                foregroundEncoder.setFragmentTexture(linearScene, index: 2)
                foregroundEncoder.setFragmentTexture(overlayTexture, index: 4)
                foregroundEncoder.setFragmentTexture(secondaryTexture, index: 6)
                foregroundEncoder.setFragmentTexture(tintTexture, index: 7)
                if let hdr {
                    foregroundEncoder.setFragmentBuffer(hdr.exposure, offset: 0, index: 3)
                } else {
                    var identity = SIMD4<Float>(1,0,0,0)
                    foregroundEncoder.setFragmentBytes(&identity, length: MemoryLayout<SIMD4<Float>>.stride, index: 3)
                }
                var combine = GModMetalPostProcess.FloatCombine()
                if let settings = worldPair?.scene.toneMap?.combine {
                    combine.c0 = SIMD4(settings.sharpness, settings.woodcut, 0, settings.alphaSharpenFactor)
                    combine.c1 = SIMD4(settings.bloomExponent, settings.vignetteMinBright,
                                       settings.vignettePower, settings.edgeSoftness)
                }
                combine.bind(to: foregroundEncoder)
                foregroundEncoder.setFragmentTexture(hdr?.bloom ?? linearScene, index: 5)
                foregroundEncoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                foregroundEncoder.setFragmentTexture(nil, index: 7)
                foregroundEncoder.setFragmentTexture(nil, index: 6)
                foregroundEncoder.setFragmentTexture(nil, index: 4)
                foregroundEncoder.setFragmentTexture(nil, index: 2)
            }
            if let viewModel = activeFirstPersonViewModelScene {
                drawFirstPersonViewModel(
                    scene: viewModel,
                    sourceFixedTime: activeWorldScene?.sourceFixedTime ?? 0,
                    viewport: drawableViewport,
                    device: device,
                    texturedPipeline: firstPersonViewModelTexturedPipeline,
                    depthState: depthState,
                    encoder: foregroundEncoder
                )
            } else {
                lastFirstPersonViewModelRangeDrawCount = 0
            }
            if let surfaceScene = activeSurfaceScene {
                var regions = luaFrame.commands.compactMap { command -> SIMD4<Float>? in
                    if case .hud(let rect) = command.action { return rect }
                    return nil
                }
                if regions.isEmpty { regions.append(SIMD4(0,0,1,1)) }
                lastSurfaceDrawCount = 0
                for region in regions {
                    guard let viewport = GModMetalLuaRenderer.viewport(region,drawableViewport.x,drawableViewport.y)
                    else { continue }
                    foregroundEncoder.setViewport(viewport)
                    lastSurfaceDrawCount += drawSurface(
                        scene: surfaceScene, device: device,
                        solidPipeline: surfaceSolidPipeline, texturedPipeline: surfaceTexturedPipeline,
                        depthState: surfaceDepthState, samplers: surfaceSamplerStates, encoder: foregroundEncoder)
                }
            } else {
                lastSurfaceDrawCount = 0
                lastSurfaceDroppedDrawCount = 0
            }
            foregroundEncoder.endEncoding()
            if worldPair != nil {
                cameraCapture?.encodeIfNeeded(texture: drawable.texture, commandBuffer: commandBuffer)
            }

            if let encodedWorldIdentifier,
               worldFramePresentationSink.reserve(encodedWorldIdentifier) {
                commandBuffer.addCompletedHandler {
                    [worldFramePresentationSink] completedBuffer in
                    worldFramePresentationSink.finish(
                        encodedWorldIdentifier,
                        succeeded: completedBuffer.status == .completed,
                        status: String(describing: completedBuffer.status),
                        errorDescription: completedBuffer.error.map {
                            String(describing: $0)
                        }
                    )
                }
            }

            commandBuffer.present(
                drawable
            )

            commandBuffer.commit()
        }

        /// Encodes Source's background passes into their own depth lifetime.
        /// The following ordinary-world encoder clears depth while loading the
        /// sky color, matching Source's 2D sky -> 3D sky -> world ordering.
        private func drawWorldSky(
            scene: GModMetalWorldScene,
            mesh: CachedWorldMesh,
            viewport: SIMD2<Int>,
            metalCameraEye: SIMD3<Float>,
            metalCameraForward: SIMD3<Float>,
            metalCameraUp: SIMD3<Float>,
            verticalOverride: Float? = nil,
            draws2DSky: Bool,
            draws3DSky: Bool,
            recordsSkyDiagnostics: Bool = false,
            rendersWater: Bool,
            device: MTLDevice,
            uploadBudget: inout WorldUploadBudget,
            solidPipeline: MTLRenderPipelineState,
            texturedPipeline: MTLRenderPipelineState,
            lightmappedPipeline: MTLRenderPipelineState,
            texturedLightmappedPipeline: MTLRenderPipelineState,
            missingMaterialPipeline: MTLRenderPipelineState,
            skyboxPipeline: MTLRenderPipelineState,
            waterSolidPipeline: MTLRenderPipelineState,
            waterNormalPipeline: MTLRenderPipelineState,
            worldDepthState: MTLDepthStencilState,
            skyboxDepthState: MTLDepthStencilState,
            waterDepthState: MTLDepthStencilState,
            worldSampler: MTLSamplerState,
            lightmapSampler: MTLSamplerState,
            skyboxSampler: MTLSamplerState,
            encoder: MTLRenderCommandEncoder
        ) {
            bindBrush(encoder)
            bindFlashlight(encoder, enabled:false)
            let width = Swift.max(1, viewport.x)
            let height = Swift.max(1, viewport.y)
            encoder.setVertexBuffer(mesh.vertexBuffer, offset: 0, index: 0)

            func setUniforms(
                eye: SIMD3<Float>,
                near: Float, far: Float,
                fog: GModMetalSky3DFogUniforms? = nil
            ) {
                let worldToClip = Self.makeWorldToClip(
                    eye: eye, forward: metalCameraForward, up: metalCameraUp,
                    vertical: verticalOverride ?? scene.verticalFieldOfViewRadians, aspect: Float(width) / Float(height),
                    near: near, far: far)
                let lighting = scene.environmentLighting
                let lightDirection = lighting?.metalDirectionToLight ?? .zero
                let direct = lighting?.directLinearRGB ?? .zero
                let ambient = lighting?.ambientLinearRGB ?? .zero
                var uniforms = WorldUniforms(
                    viewProjection: worldToClip,
                    lightDirection: SIMD4<Float>(
                        lightDirection.x,
                        lightDirection.y,
                        lightDirection.z,
                        lighting == nil ? 0 : 1
                    ),
                    directLinearRGB: SIMD4<Float>(
                        direct.x, direct.y, direct.z, 0
                    ),
                    ambientLinearRGB: SIMD4<Float>(
                        ambient.x, ambient.y, ambient.z, 0
                    ),
                    clipPlane: GModMetalWaterClipPlaneContract.disabled,
                    fog: fog, waterFogCameraEye: eye
                )
                withUnsafeBytes(of: &uniforms) { bytes in
                    guard let address = bytes.baseAddress else { return }
                    encoder.setVertexBytes(address, length: bytes.count, index: 1)
                    encoder.setFragmentBytes(address, length: bytes.count, index: 1)
                }
            }
            func draw(_ range: GModMetalWorldMaterialRange) {
                encoder.drawIndexedPrimitives(
                    type: .triangle,
                    indexCount: range.indexCount,
                    indexType: .uint32,
                    indexBuffer: mesh.indexBuffer,
                    indexBufferOffset: range.firstIndex * MemoryLayout<UInt32>.stride
                )
            }

            let includes2DSky = draws2DSky &&
                GModMetalSkyVisibilityRenderContract.draws2D(
                    scene.skyboxVisibility
                )
            let skyboxRanges = includes2DSky
                ? scene.materialRanges.filter { $0.renderLayer == .sky2D }
                : []
            setUniforms(
                eye: scene.metalSkyboxCameraEye,
                near: 1, far: 65_536
            )
            encoder.setDepthStencilState(skyboxDepthState)
            encoder.setFragmentSamplerState(skyboxSampler, index: 0)
            var rendered = 0
            var missing = 0
            var pending = 0
            var skyTriangles = 0
            var propTriangles = 0
            // Mirror, refraction and RenderView must not overwrite the
            // diagnostics for the player's own eye.
            defer {
                if recordsSkyDiagnostics {
                    lastSkyboxRenderedFaceCount = rendered
                    lastSkyboxMissingFaceCount = missing
                    lastSkyboxPendingFaceCount = pending
                    lastSky3DTriangles = skyTriangles
                    lastSkyPropTriangles = propTriangles
                }
            }
            let paint = includes2DSky && skyboxRanges.first?.skyboxName == "painted"
                ? scene.skyPaint : nil
            let starMap = paint?.starTexture.flatMap {
                worldTexture(for: $0, device: device, uploadBudget: &uploadBudget, isSRGB: false)
            }
            var skyUniforms = GModMetalSkyPaintUniforms(
                paint: paint, time: scene.sourceFixedTime, hasTexture: starMap != nil,
                hdr: scene.toneMap != nil
            )
            encoder.setFragmentBytes(&skyUniforms, length: MemoryLayout<GModMetalSkyPaintUniforms>.stride, index: 2)
            for range in skyboxRanges {
                // A painted sky uses a single tiling intensity map across
                // all faces. Ordinary skies retain their six clamped VTFs.
                var texture = starMap
                if texture == nil, let bitmap = range.bitmap {
                    texture = worldTexture(for: bitmap, device: device, uploadBudget: &uploadBudget)
                }
                // Until the overlay arrives the gradient uses no samples.
                // Metal still needs a legal resource bound at texture(0).
                if texture == nil, paint != nil { texture = emptyCookie }
                guard let texture else {
                    if range.bitmap == nil { missing += 1 } else { pending += 1 }
                    continue
                }
                encoder.setRenderPipelineState(skyboxPipeline)
                encoder.setFragmentTexture(texture, index: 0)
                if paint != nil {
                    encoder.setFragmentSamplerState(worldSampler, index: 0)
                } else if let configuration = range.samplerConfiguration,
                          let sampler = samplerStateForWorldTexture(for: configuration, device: device) {
                    encoder.setFragmentSamplerState(sampler, index: 0)
                } else {
                    encoder.setFragmentSamplerState(skyboxSampler, index: 0)
                }
                draw(range)
                rendered += 1
            }

            guard draws3DSky,
                  GModMetalSkyVisibilityRenderContract.draws3D(
                scene.skyboxVisibility
            ) else { return }

            let sky3DWaterRanges = scene.materialRanges.filter {
                $0.renderLayer == .sky3D && $0.waterSurface != nil
            }
            guard let sky3D = scene.sky3D else { return }
            let clipPlanes = GModMetalSky3DProjectionContract.bakedClipPlanes(
                scale: sky3D.scale
            )
            let aspect = Float(width) / Float(height)
            let appliesSky3DVisibility: Bool
            if let visibility = scene.sky3DVisibility {
                appliesSky3DVisibility = sky3DVisibilityWorkspace.update(
                    scene: scene,
                    visibility: visibility.bspVisibility,
                    renderLayer: .sky3D,
                    sourceCameraEye: visibility.sourceVisibilityOrigin,
                    metalCameraEye: metalCameraEye,
                    metalCameraForward: metalCameraForward,
                    metalCameraUp: metalCameraUp,
                    verticalFieldOfViewRadians:
                        verticalOverride ?? scene.verticalFieldOfViewRadians,
                    aspectRatio: aspect,
                    nearPlane: clipPlanes.near,
                    farPlane: clipPlanes.far
                )
            } else {
                appliesSky3DVisibility = false
            }
            let sky3DFog = sky3D.fog.flatMap {
                GModMetalSky3DFogContract.uniforms(
                    fog: $0,
                    sourceCameraForward: SIMD3<Float>(-metalCameraForward.z, -metalCameraForward.x, metalCameraForward.y),
                    metalCameraEye: metalCameraEye,
                    metalCameraForward: metalCameraForward
                )
            }
            setUniforms(
                eye: metalCameraEye,
                near: clipPlanes.near, far: clipPlanes.far,
                fog: sky3DFog
            )
            encoder.setDepthStencilState(worldDepthState)
            encoder.setFragmentSamplerState(worldSampler, index: 0)
            let lightmapTexture: MTLTexture?
            if let atlas = scene.lightmapAtlas,
               let cachedWorldLightmap,
               cachedWorldLightmap.identifier == atlas.identifier,
               cachedWorldLightmap.width == atlas.width,
               cachedWorldLightmap.height == atlas.height,
               cachedWorldLightmap.byteCount == atlas.linearRGBA16Float.count {
                lightmapTexture = cachedWorldLightmap.texture
            } else {
                lightmapTexture = nil
            }
            encoder.setFragmentTexture(lightmapTexture, index: 1)
            encoder.setFragmentSamplerState(
                lightmapTexture == nil ? nil : lightmapSampler,
                index: 1
            )
            let batches = GModMetalSky3DDrawBatch.ordered(
                ranges: scene.materialRanges,
                visibleSpans: appliesSky3DVisibility ? sky3DVisibilityWorkspace.visibleDrawSpans : nil
            ) { first, count in
                var center = SIMD3<Float>.zero
                for i in first..<(first + count) {
                    center += scene.metalPositions[Int(scene.indices[i])]
                }
                return ((center / Float(count) - metalCameraEye) * metalCameraForward).sum()
            }
            var blending = false
            for batch in batches {
                let range = scene.materialRanges[batch.materialRangeIndex]
                if batch.blend != .opaque && !blending {
                    encoder.setDepthStencilState(waterDepthState)
                    blending = true
                }
                if let bitmap = range.bitmap,
                   let texture = worldTexture(
                       for: bitmap,
                       device: device,
                       uploadBudget: &uploadBudget
                   ) {
                    let baked = lightmapTexture != nil && !range.isSkyStaticProp &&
                        range.terrainMaterial?.lighting?.unlit != true
                    let pipeline: MTLRenderPipelineState?
                    switch batch.blend {
                    case .opaque: pipeline = baked ? texturedLightmappedPipeline : texturedPipeline
                    case .alpha: pipeline = baked ? alphaWorldLightmappedPipeline : alphaWorldPipeline
                    case .additive: pipeline = baked ? additiveWorldLightmappedPipeline : additiveWorldPipeline
                    }
                    guard let pipeline else { continue }
                    encoder.setRenderPipelineState(pipeline)
                    encoder.setFragmentTexture(texture, index: 0)
                    // Never inherit a previous range's clamp or wrap mode.
                    encoder.setFragmentSamplerState(worldSampler, index: 0)
                    if let configuration = range.samplerConfiguration,
                       let sampler = samplerStateForWorldTexture(
                           for: configuration,
                           device: device
                       ) {
                        encoder.setFragmentSamplerState(sampler, index: 0)
                    }
                    bindWorldTerrainMaterial(
                        range: range,
                        fallbackTexture: texture,
                        device: device,
                        uploadBudget: &uploadBudget,
                        defaultSampler: worldSampler,
                        encoder: encoder
                    )
                } else if range.isSkyStaticProp || batch.blend != .opaque {
                    // A pending tree or skyline texture must not turn into
                    // an opaque rectangle that obscures the sky.
                    continue
                } else if range.bitmap != nil {
                    encoder.setRenderPipelineState(
                        lightmapTexture == nil
                            ? solidPipeline
                            : lightmappedPipeline
                    )
                    encoder.setFragmentTexture(nil, index: 0)
                } else if range.materialName != nil {
                    encoder.setRenderPipelineState(missingMaterialPipeline)
                    encoder.setFragmentTexture(nil, index: 0)
                } else {
                    encoder.setRenderPipelineState(
                        lightmapTexture == nil
                            ? solidPipeline
                            : lightmappedPipeline
                    )
                    encoder.setFragmentTexture(nil, index: 0)
                }
                if let spans = batch.visibleSpans {
                    for index in spans {
                        let span = sky3DVisibilityWorkspace.visibleDrawSpans[index]
                        skyTriangles += span.indexCount / 3
                        if range.isSkyStaticProp { propTriangles += span.indexCount / 3 }
                        encoder.drawIndexedPrimitives(
                            type: .triangle,
                            indexCount: span.indexCount,
                            indexType: .uint32,
                            indexBuffer: mesh.indexBuffer,
                            indexBufferOffset: span.firstIndex *
                                MemoryLayout<UInt32>.stride
                        )
                    }
                } else {
                    skyTriangles += range.indexCount / 3
                    if range.isSkyStaticProp { propTriangles += range.indexCount / 3 }
                    draw(range)
                }
            }

            guard rendersWater else { return }
            let skyCameraZ = GModMetalSky3DProjectionContract.sourceCameraEye(
                worldEye: scene.cameraEye,
                sky: sky3D
            ).z
            encoder.setDepthStencilState(waterDepthState)
            encoder.setFragmentSamplerState(worldSampler, index: 0)
            for range in sky3DWaterRanges {
                guard let surface = range.waterSurface,
                      let material = range.waterMaterial,
                      GModMetalWaterRenderContract.shouldRender(
                        material,
                        surface: surface,
                        cameraZ: skyCameraZ
                      ), material.hasSurfacePass else { continue }
                let normalUV = material.normalUV(at: scene.sourceFixedTime)
                let targetFlags: Float =
                    (material.reflectionAmount == nil ? 0 : 1) +
                    (material.refractionAmount == nil ? 0 : 2)
                let hasValidWaterFog = material.fogEnabled == true &&
                    material.fogStart != nil && material.fogEnd != nil &&
                    material.fogEnd! > material.fogStart!
                var uniforms = WorldWaterUniforms(
                    fogColorAndAlpha: SIMD4<Float>(
                        material.fogColor,
                        1
                    ),
                    normalRow0: SIMD4<Float>(normalUV.row0,scene.sourceFixedTime),
                    normalRow1: SIMD4<Float>(normalUV.row1,material.optics.blur ? 1 : 0),
                    reflectTint: SIMD4<Float>(material.optics.reflect,1),
                    refractTint: SIMD4<Float>(material.optics.refract,material.shaderWaterMode),
                    sourceAmountsAndViewport: SIMD4<Float>(
                        material.reflectionAmount ?? 0,
                        material.refractionAmount ?? 0,
                        Float(width),
                        Float(height)
                    ),
                    cameraEyeAndTargetFlags: SIMD4<Float>(
                        metalCameraEye,
                        targetFlags
                    ),
                    fogStartEndAboveAndEnabled: SIMD4<Float>(
                        material.fogStart ?? 0,
                        material.fogEnd ?? 0,
                        material.isAboveWater ? 1 : 0,
                        hasValidWaterFog ? 1 : 0
                    ),
                    extraNormalScrollRates: material.extraNormalScrollRates,
                    cameraForwardAndDistortionEncoding: SIMD4<Float>(
                        metalCameraForward,
                        material.shaderDistortionMode
                    )
                )
                bindWaterEnvironment(material,uniforms:&uniforms,encoder:encoder,device:device)
                withUnsafeBytes(of: &uniforms) { bytes in
                    guard let address = bytes.baseAddress else { return }
                    encoder.setFragmentBytes(
                        address,
                        length: bytes.count,
                        index: 2
                    )
                }
                if let normalBitmap = material.primaryBitmap,
                   let normalTexture = worldTexture(
                    for: normalBitmap,
                    device: device,
                    uploadBudget: &uploadBudget,
                    isSRGB: false
                   ) {
                    encoder.setRenderPipelineState(waterNormalPipeline)
                    encoder.setFragmentTexture(normalTexture, index: 0)
                    let configuration = GModMetalWorldSamplerConfiguration(
                        bitmap: normalBitmap,
                        renderLayer: .sky3D
                    )
                    if let sampler = samplerStateForWorldTexture(
                        for: configuration,
                        device: device
                    ) {
                        encoder.setFragmentSamplerState(sampler, index: 0)
                    }
                } else {
                    encoder.setRenderPipelineState(waterSolidPipeline)
                    encoder.setFragmentTexture(nil, index: 0)
                }
                draw(range)
            }
        }

        /// Draws Source's two directional `env_sun` glow layers after the
        /// completed 2D/3D sky. The next ordinary-world pass clears depth and
        /// overwrites these pixels with BSP/Studio geometry, reproducing the
        /// sky-only obstruction boundary without a fabricated screen position.
        private func drawWorldSunSprites(
            scene: GModMetalWorldScene,
            viewport: SIMD2<Int>,
            metalCameraEye: SIMD3<Float>,
            metalCameraForward: SIMD3<Float>,
            metalCameraUp: SIMD3<Float>,
            device: MTLDevice,
            uploadBudget: inout WorldUploadBudget,
            pipeline: MTLRenderPipelineState,
            depthState: MTLDepthStencilState,
            encoder: MTLRenderCommandEncoder
        ) {
            guard GModMetalSkyVisibilityRenderContract.draws2D(
                scene.skyboxVisibility
            ), !scene.sunSprites.isEmpty else { return }
            let width = Swift.max(1, viewport.x)
            let height = Swift.max(1, viewport.y)
            let viewProjection = Self.makeWorldToClip(
                eye: metalCameraEye, forward: metalCameraForward, up: metalCameraUp,
                vertical: scene.verticalFieldOfViewRadians, aspect: Float(width) / Float(height))
            encoder.setRenderPipelineState(pipeline)
            encoder.setDepthStencilState(depthState)

            for sun in scene.sunSprites {
                for (layer, role) in [
                    (sun.core, GModMetalSunSpriteLayerRole.core),
                    (sun.overlay, GModMetalSunSpriteLayerRole.overlay),
                ] {
                    guard let bitmap = layer.bitmap,
                          let parameters =
                            GModMetalSunSpriteRenderContract.parameters(
                                sun: sun,
                                layer: layer,
                                role: role,
                                cameraEye: metalCameraEye,
                                cameraForward: metalCameraForward
                            ),
                          let texture = worldTexture(
                            for: bitmap,
                            device: device,
                            uploadBudget: &uploadBudget
                          ) else { continue }
                    let configuration = GModMetalWorldSamplerConfiguration(
                        bitmap: bitmap,
                        renderLayer: .sky2D
                    )
                    guard let sampler = samplerStateForWorldTexture(
                        for: configuration,
                        device: device
                    ) else { continue }
                    var uniforms = WorldSunSpriteUniforms(
                        viewProjection: viewProjection,
                        basePosition: SIMD4<Float>(parameters.basePosition, 1),
                        rightExtent: SIMD4<Float>(parameters.rightExtent, 0),
                        upExtent: SIMD4<Float>(parameters.upExtent, 0),
                        displayRGBAndOpacity: SIMD4<Float>(
                            parameters.displayRGB,
                            parameters.opacity
                        ),
                        hdrColorScale: SIMD4<Float>(
                            parameters.hdrColorScale,
                            0,
                            0,
                            0
                        )
                    )
                    withUnsafeBytes(of: &uniforms) { bytes in
                        guard let address = bytes.baseAddress else { return }
                        encoder.setVertexBytes(
                            address,
                            length: bytes.count,
                            index: 1
                        )
                        encoder.setFragmentBytes(
                            address,
                            length: bytes.count,
                            index: 1
                        )
                    }
                    encoder.setFragmentTexture(texture, index: 0)
                    encoder.setFragmentSamplerState(sampler, index: 0)
                    encoder.drawPrimitives(
                        type: .triangleStrip,
                        vertexStart: 0,
                        vertexCount: 4
                    )
                }
            }
        }

        private func drawWorld(
            scene: GModMetalWorldScene,
            mesh: CachedWorldMesh,
            viewport: SIMD2<Int>,
            metalCameraEye: SIMD3<Float>,
            metalCameraForward: SIMD3<Float>,
            metalCameraUp: SIMD3<Float>,
            verticalOverride: Float? = nil, nearOverride: Float = 1, farOverride: Float = 65_536,
            clipPlane: SIMD4<Float>,
            waterRefractionFog: GModMetalWaterRefractionFog? = nil,
            studioView: GModMetalStudioView = .main,
            glassPasses: [Int:[GlassDraw]] = [:],
            rendersWater: Bool,
            drawsDynamicEntities: Bool,
            usesWorldVisibility: Bool,
            recordsDiagnostics: Bool,
            device: MTLDevice,
            uploadBudget: inout WorldUploadBudget,
            solidPipeline: MTLRenderPipelineState,
            texturedPipeline: MTLRenderPipelineState,
            lightmappedPipeline: MTLRenderPipelineState,
            texturedLightmappedPipeline: MTLRenderPipelineState,
            missingMaterialPipeline: MTLRenderPipelineState,
            dynamicEntityPipelines: DynamicEntityRenderPipelines,
            skyboxPipeline: MTLRenderPipelineState,
            waterSolidPipeline: MTLRenderPipelineState,
            waterNormalPipeline: MTLRenderPipelineState,
            worldDepthState: MTLDepthStencilState,
            skyboxDepthState: MTLDepthStencilState,
            waterDepthState: MTLDepthStencilState,
            worldSampler: MTLSamplerState,
            lightmapSampler: MTLSamplerState,
            skyboxSampler: MTLSamplerState,
            encoder: MTLRenderCommandEncoder
        ) -> WorldDrawResult {
            bindBrush(encoder)
            bindFlashlight(encoder, enabled:true)
            let width = Swift.max(1, viewport.x)
            let height = Swift.max(1, viewport.y)
            let aspect = Float(width) / Float(height)

            encoder.setVertexBuffer(
                mesh.vertexBuffer,
                offset: 0,
                index: 0
            )
            let ranges = scene.materialRanges.isEmpty
                ? [
                    GModMetalWorldMaterialRange(
                        materialName: nil,
                        firstIndex: 0,
                        indexCount: mesh.indexCount,
                        bitmap: nil
                    )
                ]
                : scene.materialRanges
            let worldVisibilityWorkspace = usesWorldVisibility
                ? self.worldVisibilityWorkspace : auxiliaryVisibilityWorkspace
            let appliesWorldVisibility = scene.worldVisibility != nil &&
                worldVisibilityWorkspace.update(
                    scene: scene,
                    sourceCameraEye: scene.cameraEye,
                    metalCameraEye: metalCameraEye,
                    metalCameraForward: metalCameraForward,
                    metalCameraUp: metalCameraUp,
                    verticalFieldOfViewRadians: verticalOverride ?? scene.verticalFieldOfViewRadians,
                    aspectRatio: aspect,
                    nearPlane: nearOverride,
                    farPlane: farOverride,
                    auxiliaryClip: usesWorldVisibility ? nil : clipPlane
                )
            if recordsDiagnostics {
                lastWorldVisibilityMetrics = appliesWorldVisibility
                    ? worldVisibilityWorkspace.metrics
                    : nil
                lastWorldVisibilityWasFailOpen = usesWorldVisibility &&
                    scene.worldVisibility != nil &&
                    !appliesWorldVisibility
            }

            func makeUniforms(eye: SIMD3<Float>) -> WorldUniforms {
                let worldToClip = Self.makeWorldToClip(
                    eye: eye, forward: metalCameraForward, up: metalCameraUp,
                    vertical: verticalOverride ?? scene.verticalFieldOfViewRadians, aspect: aspect,
                    near: nearOverride, far: farOverride)
                let lighting = scene.environmentLighting
                let lightDirection = lighting?.metalDirectionToLight ?? .zero
                let direct = lighting?.directLinearRGB ?? .zero
                let ambient = lighting?.ambientLinearRGB ?? .zero
                return WorldUniforms(
                    viewProjection: worldToClip,
                    lightDirection: SIMD4<Float>(
                        lightDirection.x,
                        lightDirection.y,
                        lightDirection.z,
                        lighting == nil ? 0 : 1
                    ),
                    directLinearRGB: SIMD4<Float>(
                        direct.x, direct.y, direct.z, 0
                    ),
                    ambientLinearRGB: SIMD4<Float>(
                        ambient.x, ambient.y, ambient.z, 0
                    ),
                    clipPlane: clipPlane,
                    fog: scene.worldFog.flatMap {
                        GModMetalSky3DFogContract.uniforms(
                            fog: $0,
                            sourceCameraForward: SIMD3<Float>(
                                -metalCameraForward.z, -metalCameraForward.x, metalCameraForward.y
                            ),
                            metalCameraEye: eye,
                            metalCameraForward: metalCameraForward
                        )
                    },
                    waterRefractionFog: waterRefractionFog,
                    waterFogCameraEye: eye,
                    waterFogCameraForward: metalCameraForward
                )
            }
            // Geometry and projected materials must agree on the exact reflected
            // basis, near/far, clip plane and both fog paths for this view.
            let viewUniforms = makeUniforms(eye:metalCameraEye)
            func setUniforms() {
                withUnsafeBytes(of: viewUniforms) { bytes in
                    guard let address = bytes.baseAddress else { return }
                    encoder.setVertexBytes(
                        address,
                        length: bytes.count,
                        index: 1
                    )
                    encoder.setFragmentBytes(
                        address,
                        length: bytes.count,
                        index: 1
                    )
                }
            }

            func draw(firstIndex: Int, indexCount: Int) {
                encoder.drawIndexedPrimitives(
                    type: .triangle,
                    indexCount: indexCount,
                    indexType: .uint32,
                    indexBuffer: mesh.indexBuffer,
                    indexBufferOffset: firstIndex * MemoryLayout<UInt32>.stride
                )
            }

            func draw(_ range: GModMetalWorldMaterialRange) {
                draw(firstIndex: range.firstIndex, indexCount: range.indexCount)
            }

            setUniforms()
            encoder.setDepthStencilState(worldDepthState)
            encoder.setFragmentSamplerState(worldSampler, index: 0)
            let lightmapTexture: MTLTexture?
            if let atlas = scene.lightmapAtlas,
               let cachedWorldLightmap,
               cachedWorldLightmap.identifier == atlas.identifier,
               cachedWorldLightmap.width == atlas.width,
               cachedWorldLightmap.height == atlas.height,
               cachedWorldLightmap.byteCount == atlas.linearRGBA16Float.count {
                lightmapTexture = cachedWorldLightmap.texture
            } else {
                lightmapTexture = nil
            }
            encoder.setFragmentTexture(lightmapTexture, index: 1)
            encoder.setFragmentSamplerState(
                lightmapTexture == nil ? nil : lightmapSampler,
                index: 1
            )
            var texturedRangeCount = 0
            var missingRangeCount = 0
            var pendingRangeCount = 0
            var lightmappedRangeCount = 0
            func drawGlass(_ pass: GlassDraw) {
                guard let glassPipeline else { return }
                let material = pass.surface.material
                encoder.setRenderPipelineState(material.translucent ? (translucentGlassPipeline ?? glassPipeline) : glassPipeline)
                var params = material.uniforms(at:scene.sourceFixedTime)
                var eye = SIMD4<Float>(metalCameraEye,lightmapTexture == nil ? 0 : 1)
                encoder.setFragmentBytes(&params,length:MemoryLayout<GModMetalReflectiveGlass.Uniforms>.stride,index:8)
                encoder.setFragmentTexture(lightmapTexture ?? pass.targets.reflectionColor,index:1)
                encoder.setFragmentSamplerState(lightmapSampler,index:1)
                for (index,bitmap) in [material.bump,material.base,material.mask].enumerated() {
                    let texture = bitmap.flatMap {
                        worldTexture(for:$0,device:device,uploadBudget:&uploadBudget,isSRGB:index == 1)
                    }
                    encoder.setFragmentTexture(texture ?? pass.targets.reflectionColor,index:2+index)
                }
                encoder.setFragmentBytes(&eye,length:MemoryLayout<SIMD4<Float>>.stride,index:9)
                encoder.setFragmentTexture(pass.targets.reflectionColor,index:10)
                encoder.setFragmentTexture(pass.targets.refractionColor,index:11)
                draw(firstIndex:pass.surface.firstIndex,indexCount:pass.surface.indexCount)
                encoder.setFragmentTexture(lightmapTexture,index:1)
                bindFlashlight(encoder,enabled:true)
            }
            typealias AlphaSurface = (range:GModMetalWorldMaterialRange,first:Int,count:Int,pass:GlassDraw?,depth:Float)
            var translucent = [AlphaSurface]()
            func deferSurface(_ range: GModMetalWorldMaterialRange, _ first: Int, _ count: Int, _ pass: GlassDraw?) {
                guard count > 0, first >= 0, first <= scene.indices.count-count else { return }
                let matrix = GModMetalBrushTransform(activeDynamics.brushes,model:range.movingModel)
                var center = SIMD3<Float>.zero
                for i in first..<(first+count) { center += scene.metalPositions[Int(scene.indices[i])] }
                let p = SIMD4<Float>(center / Float(count),1)
                let position = SIMD3<Float>((matrix.x*p).sum(),(matrix.y*p).sum(),(matrix.z*p).sum())
                let depth = ((position-metalCameraEye)*metalCameraForward).sum()
                translucent.append((range,first,count,pass,depth))
            }
            let overrideGlass = !activeDynamics.brushes.mirrors.isEmpty && ranges.contains { $0.glass != nil }
            func isGlass(_ range: GModMetalWorldMaterialRange) -> Bool {
                range.glass != nil || (overrideGlass && activeDynamics.brushes.mirrors.contains(range.movingModel ?? -1))
            }
            var visibleDrawSpanCursor = 0
            for (materialRangeIndex, range) in ranges.enumerated() where
                range.renderLayer == .world && range.waterSurface == nil {
                var firstVisibleDrawSpan = visibleDrawSpanCursor
                // Static BSP leaf spans describe the rest pose only.
                let moving = activeDynamics.brushes.isMoving(range.movingModel)
                if moving { bindBrush(encoder,model:range.movingModel) }
                defer { if moving { bindBrush(encoder) } }
                if appliesWorldVisibility && !moving {
                    while visibleDrawSpanCursor <
                            worldVisibilityWorkspace.visibleDrawSpans.count,
                          worldVisibilityWorkspace.visibleDrawSpans[
                            visibleDrawSpanCursor
                          ].materialRangeIndex < materialRangeIndex {
                        visibleDrawSpanCursor += 1
                    }
                    firstVisibleDrawSpan = visibleDrawSpanCursor
                    while visibleDrawSpanCursor <
                            worldVisibilityWorkspace.visibleDrawSpans.count,
                          worldVisibilityWorkspace.visibleDrawSpans[
                            visibleDrawSpanCursor
                          ].materialRangeIndex == materialRangeIndex {
                        visibleDrawSpanCursor += 1
                    }
                    guard firstVisibleDrawSpan < visibleDrawSpanCursor else {
                        continue
                    }
                }
                if isGlass(range) {
                    // Auxiliary passes omit mirrors to avoid texture feedback.
                    guard let passes = glassPasses[range.firstIndex] else { continue }
                    for pass in passes {
                        let face = pass.surface
                        if face.material.translucent {
                            deferSurface(range,face.firstIndex,face.indexCount,pass)
                        } else {
                            drawGlass(pass)
                        }
                    }
                    texturedRangeCount += 1
                    continue
                }
                if range.terrainMaterial?.translucent == true, range.bitmap != nil {
                    if appliesWorldVisibility && !moving {
                        for index in firstVisibleDrawSpan..<visibleDrawSpanCursor {
                            let span = worldVisibilityWorkspace.visibleDrawSpans[index]
                            deferSurface(range,span.firstIndex,span.indexCount,nil)
                        }
                    } else {
                        deferSurface(range,range.firstIndex,range.indexCount,nil)
                    }
                    continue
                }
                if let bitmap = range.bitmap {
                    if let texture = worldTexture(
                        for: bitmap,
                        device: device,
                        uploadBudget: &uploadBudget
                    ) {
                        encoder.setRenderPipelineState(
                            lightmapTexture == nil
                                ? texturedPipeline
                                : texturedLightmappedPipeline
                        )
                        encoder.setFragmentTexture(texture, index: 0)
                        if let configuration = range.samplerConfiguration,
                           let sampler = samplerStateForWorldTexture(
                               for: configuration,
                               device: device
                           ) {
                            encoder.setFragmentSamplerState(sampler, index: 0)
                        }
                        bindWorldTerrainMaterial(
                            range: range,
                            fallbackTexture: texture,
                            device: device,
                            uploadBudget: &uploadBudget,
                            defaultSampler: worldSampler,
                            encoder: encoder
                        )
                        texturedRangeCount += 1
                        if lightmapTexture != nil {
                            lightmappedRangeCount += 1
                        }
                    } else {
                        // Upload deferral is temporary and is not reported as a
                        // missing Source asset.
                        encoder.setRenderPipelineState(
                            lightmapTexture == nil
                                ? solidPipeline
                                : lightmappedPipeline
                        )
                        encoder.setFragmentTexture(nil, index: 0)
                        pendingRangeCount += 1
                        if lightmapTexture != nil {
                            lightmappedRangeCount += 1
                        }
                    }
                } else if range.materialName != nil {
                    encoder.setRenderPipelineState(missingMaterialPipeline)
                    encoder.setFragmentTexture(nil, index: 0)
                    missingRangeCount += 1
                } else {
                    encoder.setRenderPipelineState(
                        lightmapTexture == nil
                            ? solidPipeline
                            : lightmappedPipeline
                    )
                    encoder.setFragmentTexture(nil, index: 0)
                    if lightmapTexture != nil {
                        lightmappedRangeCount += 1
                    }
                }
                if appliesWorldVisibility && !moving {
                    for index in firstVisibleDrawSpan..<visibleDrawSpanCursor {
                        let span = worldVisibilityWorkspace.visibleDrawSpans[index]
                        draw(
                            firstIndex: span.firstIndex,
                            indexCount: span.indexCount
                        )
                    }
                } else {
                    draw(range)
                }
            }

            // Reuse exactly the BSP visibility spans already written to depth.
            // Keep sky, water, the viewmodel and masked pixels out of this pass.
            if drawsDynamicEntities, let shadowPipelines, bindShadows(encoder) {
                encoder.setRenderPipelineState(shadowPipelines.receiver)
                for range in ranges where activeDynamics.brushes.isMoving(range.movingModel) && range.renderLayer == .world &&
                    range.waterSurface == nil && !isGlass(range) && range.terrainMaterial?.translucent != true {
                    bindBrush(encoder,model:range.movingModel)
                    draw(range)
                    bindBrush(encoder)
                }
                if appliesWorldVisibility {
                    for span in worldVisibilityWorkspace.visibleDrawSpans {
                        let range = ranges[span.materialRangeIndex]
                        if !activeDynamics.brushes.isMoving(range.movingModel) && range.renderLayer == .world && range.waterSurface == nil && !isGlass(range) && range.terrainMaterial?.translucent != true {
                            draw(firstIndex:span.firstIndex,indexCount:span.indexCount)
                        }
                    }
                } else {
                    for range in ranges where !activeDynamics.brushes.isMoving(range.movingModel) && range.renderLayer == .world && range.waterSurface == nil && !isGlass(range) && range.terrainMaterial?.translucent != true {
                        draw(range)
                    }
                }
                encoder.setFragmentTexture(nil,index:7)
                encoder.setDepthStencilState(worldDepthState)
            }

            if drawsDynamicEntities {
                let sandbox = activeDynamics.sandbox
                if !sandbox.props.isEmpty {
                    drawSandboxProps(encoder,eye:metalCameraEye,pipeline:dynamicEntityPipelines.sandbox,
                                     depth:worldDepthState)
                }
                if !sandbox.lines.isEmpty {
                    drawSandboxLines(encoder,eye:metalCameraEye,beam:false,
                                     pipeline:dynamicEntityPipelines.sandbox,depth:worldDepthState)
                }
                encoder.setVertexBuffer(mesh.vertexBuffer,offset:0,index:0)
            }

            // The water exclusion applies to the renderable, including its
            // standard materials in this pass, not only the replay below.
            let excludeCopies = studioView.excludesFrameCopies(allowWaterCopies:waterFrameCopies)
            if drawsDynamicEntities && (!activeDynamics.studio.isEmpty || !rigMeshes.isEmpty) {
                drawDynamics(device: device, pipelines: dynamicEntityPipelines, eye: metalCameraEye,
                             opaque: worldDepthState, translucent: waterDepthState, encoder: encoder,
                             excludeCopies: excludeCopies)
                encoder.setVertexBuffer(mesh.vertexBuffer, offset: 0, index: 0)
            }

            // Fixed-mode Source entities draw after opaque BSP. Normal models
            // write world depth; supported translucent/additive models only
            // test it. Water remains a later, separately composited pass.
            if drawsDynamicEntities, let dynamicScene = activeDynamicEntityScene {
                drawDynamicEntities(
                    scene: dynamicScene,
                    uploadResources: !uploadBudget.uploadedDynamicEntities,
                    recordsDiagnostics: recordsDiagnostics,
                    device: device,
                    eye: metalCameraEye,
                    pipelines: dynamicEntityPipelines,
                    opaqueDepthState: worldDepthState,
                    translucentDepthState: waterDepthState,
                    encoder: encoder, excludeCopies: excludeCopies
                )
                uploadBudget.uploadedDynamicEntities = true
                // Water ranges are indexed against the BSP-local buffers.
                encoder.setVertexBuffer(mesh.vertexBuffer, offset: 0, index: 0)
            } else if recordsDiagnostics {
                lastDynamicEntityInstanceDrawCount = 0
                lastDynamicEntityRangeDrawCount = 0
                lastDynamicEntityCheckerRangeCount = 0
            }

            if drawsDynamicEntities {
                setUniforms()
                drawToolEffects(scene, encoder: encoder, eye: metalCameraEye, device: device,
                                pipelines: dynamicEntityPipelines, depth: waterDepthState)
                encoder.setVertexBuffer(mesh.vertexBuffer, offset: 0, index: 0)
                encoder.setDepthStencilState(worldDepthState)
            }

            if drawsDynamicEntities && activeDynamics.sandbox.lines.contains(where: { $0.kind == .beam || $0.kind == .tracer }) {
                drawSandboxLines(encoder,eye:metalCameraEye,beam:true,
                                 pipeline:dynamicEntityPipelines.sandboxBeam,depth:waterDepthState)
                encoder.setVertexBuffer(mesh.vertexBuffer,offset:0,index:0)
                encoder.setDepthStencilState(worldDepthState)
            }

            // Source translucent brush pass. Restore the BSP bindings after
            // Studio rendering and only test depth. Sort in this view's space.
            if !translucent.isEmpty {
                setUniforms()
                bindFlashlight(encoder,enabled:true)
                encoder.setDepthStencilState(waterDepthState)
                encoder.setFragmentTexture(lightmapTexture,index:1)
                encoder.setFragmentSamplerState(lightmapSampler,index:1)
                for item in translucent.sorted(by:{ $0.depth > $1.depth }) {
                    let range = item.range
                    bindBrush(encoder,model:range.movingModel)
                    if let pass = item.pass {
                        drawGlass(pass)
                        continue
                    }
                    let additive = range.terrainMaterial?.lighting?.additive == true
                    let unbaked = additive ? additiveWorldPipeline : alphaWorldPipeline
                    let baked = additive ? additiveWorldLightmappedPipeline : alphaWorldLightmappedPipeline
                    guard let pipeline = lightmapTexture == nil ? unbaked : baked,
                          let image = range.bitmap,
                          let texture = worldTexture(for:image,device:device,uploadBudget:&uploadBudget) else {
                        pendingRangeCount += 1
                        continue
                    }
                    encoder.setRenderPipelineState(pipeline)
                    encoder.setFragmentTexture(texture,index:0)
                    let baseSampler = range.samplerConfiguration.flatMap {
                        samplerStateForWorldTexture(for:$0,device:device)
                    } ?? worldSampler
                    encoder.setFragmentSamplerState(baseSampler,index:0)
                    bindWorldTerrainMaterial(range:range,fallbackTexture:texture,device:device,
                        uploadBudget:&uploadBudget,defaultSampler:worldSampler,encoder:encoder)
                    draw(firstIndex:item.first,indexCount:item.count)
                    texturedRangeCount += 1
                    if lightmapTexture != nil { lightmappedRangeCount += 1 }
                }
                bindBrush(encoder)
                encoder.setDepthStencilState(worldDepthState)
            }

            var waterRenderedRangeCount = 0
            var waterNormalMappedRangeCount = 0
            var waterMissingMaterialRangeCount = 0
            var waterPendingNormalRangeCount = 0
            if rendersWater {
                encoder.setDepthStencilState(waterDepthState)
                encoder.setFragmentSamplerState(worldSampler, index: 0)
                for range in ranges where
                    range.renderLayer == .world && range.waterSurface != nil {
                guard let surface = range.waterSurface,
                      let material = range.waterMaterial else {
                    waterMissingMaterialRangeCount += 1
                    continue
                }
                guard GModMetalWaterRenderContract.shouldRender(
                    material,
                    surface: surface,
                    cameraZ: scene.cameraEye.z
                ) else {
                    continue
                }

                guard material.hasSurfacePass else {
                    waterMissingMaterialRangeCount += 1
                    continue
                }
                let normalUV = material.normalUV(at: scene.sourceFixedTime)
                let targetFlags: Float =
                    (material.reflectionAmount == nil ? 0 : 1) +
                    (material.refractionAmount == nil ? 0 : 2)
                let hasValidWaterFog = material.fogEnabled == true &&
                    material.fogStart != nil && material.fogEnd != nil &&
                    material.fogEnd! > material.fogStart!
                var uniforms = WorldWaterUniforms(
                    fogColorAndAlpha: SIMD4<Float>(
                        material.fogColor,
                        1
                    ),
                    normalRow0: SIMD4<Float>(normalUV.row0,scene.sourceFixedTime),
                    normalRow1: SIMD4<Float>(normalUV.row1,material.optics.blur ? 1 : 0),
                    reflectTint: SIMD4<Float>(material.optics.reflect,1),
                    refractTint: SIMD4<Float>(material.optics.refract,material.shaderWaterMode),
                    sourceAmountsAndViewport: SIMD4<Float>(
                        material.reflectionAmount ?? 0,
                        material.refractionAmount ?? 0,
                        Float(width),
                        Float(height)
                    ),
                    cameraEyeAndTargetFlags: SIMD4<Float>(
                        metalCameraEye,
                        targetFlags
                    ),
                    fogStartEndAboveAndEnabled: SIMD4<Float>(
                        material.fogStart ?? 0,
                        material.fogEnd ?? 0,
                        material.isAboveWater ? 1 : 0,
                        hasValidWaterFog ? 1 : 0
                    ),
                    extraNormalScrollRates: material.extraNormalScrollRates,
                    cameraForwardAndDistortionEncoding: SIMD4<Float>(
                        metalCameraForward,
                        material.shaderDistortionMode
                    )
                )
                bindWaterEnvironment(material,uniforms:&uniforms,encoder:encoder,device:device)
                withUnsafeBytes(of: &uniforms) { bytes in
                    guard let address = bytes.baseAddress else { return }
                    encoder.setFragmentBytes(
                        address,
                        length: bytes.count,
                        index: 2
                    )
                }

                if let normalBitmap = material.primaryBitmap {
                    if let normalTexture = worldTexture(
                        for: normalBitmap,
                        device: device,
                        uploadBudget: &uploadBudget,
                        isSRGB: false
                    ) {
                        encoder.setRenderPipelineState(waterNormalPipeline)
                        encoder.setFragmentTexture(normalTexture, index: 0)
                        let configuration = GModMetalWorldSamplerConfiguration(
                            bitmap: normalBitmap,
                            renderLayer: range.renderLayer
                        )
                        if let sampler = samplerStateForWorldTexture(
                            for: configuration,
                            device: device
                        ) {
                            encoder.setFragmentSamplerState(sampler, index: 0)
                        }
                        waterNormalMappedRangeCount += 1
                    } else {
                        encoder.setRenderPipelineState(waterSolidPipeline)
                        encoder.setFragmentTexture(nil, index: 0)
                        waterPendingNormalRangeCount += 1
                    }
                } else {
                    encoder.setRenderPipelineState(waterSolidPipeline)
                    encoder.setFragmentTexture(nil, index: 0)
                }
                draw(range)
                waterRenderedRangeCount += 1
            }
            }
            if recordsDiagnostics {
                lastWorldTexturedRangeCount = texturedRangeCount
                lastWorldMissingMaterialRangeCount = missingRangeCount
                lastWorldPendingTextureRangeCount = pendingRangeCount
                lastWorldLightmappedRangeCount = lightmappedRangeCount
                lastWaterRenderedRangeCount = waterRenderedRangeCount
                lastWaterNormalMappedRangeCount = waterNormalMappedRangeCount
                // The composite only receives drawable ranges. Account for
                // missing bindings once in the main pass, not once per height.
                if !rendersWater {
                    for range in ranges where range.renderLayer == .world {
                        guard let surface = range.waterSurface else { continue }
                        guard let material = range.waterMaterial else {
                            waterMissingMaterialRangeCount += 1
                            continue
                        }
                        if !material.hasSurfacePass && GModMetalWaterRenderContract.shouldRender(
                            material, surface: surface, cameraZ: scene.cameraEye.z
                        ) { waterMissingMaterialRangeCount += 1 }
                    }
                }
                lastWaterMissingMaterialRangeCount = waterMissingMaterialRangeCount
                lastWaterPendingNormalRangeCount = waterPendingNormalRangeCount
                lastWaterRenderTargetRangeCount = 0
            }

            let requiredTextures = requiredWorldTextures(for: scene)
            // PVS-hidden ranges no longer reach the draw loop, but the
            // established presentation contract still waits for every
            // retained texture in the immutable scene. Use any remaining
            // one-texture frame budget to make those uploads progress.
            for (key, bitmap) in requiredTextures {
                if let cached = cachedWorldTextures[key],
                   cached.bitmap == bitmap {
                    continue
                }
                _ = worldTexture(
                    for: bitmap,
                    device: device,
                    uploadBudget: &uploadBudget,
                    isSRGB: key.hasPrefix("srgb:")
                )
            }
            let uploadedTextureCount = requiredTextures.reduce(into: 0) {
                count, entry in
                if let cached = cachedWorldTextures[entry.key],
                   cached.bitmap == entry.value {
                    count += 1
                }
            }
            return WorldDrawResult(
                eye:metalCameraEye, uniforms:viewUniforms, drawsDynamicEntities:drawsDynamicEntities,
                uploadedTextureCount: uploadedTextureCount,
                requiredTextureCount: requiredTextures.count,
                failureReason: worldTextureUploadFailureReason
            )
        }

        private func drawWorldWaterComposite(
            scene: GModMetalWorldScene,
            mesh: CachedWorldMesh,
            batch: GModMetalWaterBatch,
            targets: CachedWaterRenderTargets,
            viewport: SIMD2<Int>,
            device: MTLDevice,
            uploadBudget: inout WorldUploadBudget,
            solidPipeline: MTLRenderPipelineState,
            normalPipeline: MTLRenderPipelineState,
            waterDepthState: MTLDepthStencilState,
            worldSampler: MTLSamplerState,
            encoder: MTLRenderCommandEncoder
        ) {
            let width = Swift.max(1, viewport.x)
            let height = Swift.max(1, viewport.y)
            let worldToClip = Self.makeWorldToClip(
                eye: scene.metalCameraEye, forward: scene.metalCameraForward, up: scene.metalCameraUp,
                vertical: scene.verticalFieldOfViewRadians, aspect: Float(width) / Float(height))
            let lighting = scene.environmentLighting
            let lightDirection = lighting?.metalDirectionToLight ?? .zero
            let direct = lighting?.directLinearRGB ?? .zero
            let ambient = lighting?.ambientLinearRGB ?? .zero
            var worldUniforms = WorldUniforms(
                viewProjection: worldToClip,
                lightDirection: SIMD4<Float>(
                    lightDirection.x,
                    lightDirection.y,
                    lightDirection.z,
                    lighting == nil ? 0 : 1
                ),
                directLinearRGB: SIMD4<Float>(direct.x, direct.y, direct.z, 0),
                ambientLinearRGB: SIMD4<Float>(ambient.x, ambient.y, ambient.z, 0),
                clipPlane: GModMetalWaterClipPlaneContract.disabled,
                fog: scene.worldFog.flatMap {
                    GModMetalSky3DFogContract.uniforms(
                        fog: $0,
                        sourceCameraForward: scene.cameraForward,
                        metalCameraEye: scene.metalCameraEye,
                        metalCameraForward: scene.metalCameraForward
                    )
                }
            )
            withUnsafeBytes(of: &worldUniforms) { bytes in
                guard let address = bytes.baseAddress else { return }
                encoder.setVertexBytes(address, length: bytes.count, index: 1)
                encoder.setFragmentBytes(address, length: bytes.count, index: 1)
            }
            bindBrush(encoder)
            encoder.setVertexBuffer(mesh.vertexBuffer, offset: 0, index: 0)
            encoder.setDepthStencilState(waterDepthState)
            let plan = batch.plan
            if batch.usesTargets {
                encoder.setFragmentTexture(plan.requiresRefraction ? targets.refractionColor : targets.reflectionColor,
                                           index: 2)
                encoder.setFragmentTexture(plan.requiresReflection ? targets.reflectionColor : targets.refractionColor,
                                           index: 3)
            }

            var rendered = 0
            var normalMapped = 0
            var pendingNormal = 0
            for index in batch.rangeIndices {
                let range = scene.materialRanges[index]
                guard let material = range.waterMaterial else { continue }
                let reflectionAmount = material.reflectionAmount ?? 0
                let refractionAmount = material.refractionAmount ?? 0
                let normalUV = material.normalUV(at: scene.sourceFixedTime)
                let targetFlags = Float(plan.targetFlags(for: material))
                if targetFlags != 0 { lastWaterRenderTargetRangeCount += 1 }
                let hasAuthoredWaterFog = material.fogEnabled == true &&
                    material.fogStart != nil && material.fogEnd != nil &&
                    material.fogEnd! > material.fogStart!
                let hasRenderableWaterFog = hasAuthoredWaterFog &&
                    (!material.isAboveWater || plan.refractionFog != nil)
                var waterUniforms = WorldWaterUniforms(
                    fogColorAndAlpha: SIMD4<Float>(
                        material.fogColor,
                        1
                    ),
                    normalRow0: SIMD4<Float>(normalUV.row0,scene.sourceFixedTime),
                    normalRow1: SIMD4<Float>(normalUV.row1,material.optics.blur ? 1 : 0),
                    reflectTint: SIMD4<Float>(material.optics.reflect,1),
                    refractTint: SIMD4<Float>(material.optics.refract,material.shaderWaterMode),
                    sourceAmountsAndViewport: SIMD4<Float>(
                        reflectionAmount,
                        refractionAmount,
                        Float(width),
                        Float(height)
                    ),
                    cameraEyeAndTargetFlags: SIMD4<Float>(
                        scene.metalCameraEye,
                        targetFlags
                    ),
                    fogStartEndAboveAndEnabled: SIMD4<Float>(
                        material.fogStart ?? 0,
                        material.fogEnd ?? 0,
                        material.isAboveWater ? 1 : 0,
                        hasRenderableWaterFog ? 1 : 0
                    ),
                    extraNormalScrollRates: material.extraNormalScrollRates,
                    cameraForwardAndDistortionEncoding: SIMD4<Float>(
                        scene.metalCameraForward,
                        material.shaderDistortionMode
                    )
                )
                bindWaterEnvironment(material,uniforms:&waterUniforms,encoder:encoder,device:device)
                withUnsafeBytes(of: &waterUniforms) { bytes in
                    guard let address = bytes.baseAddress else { return }
                    encoder.setFragmentBytes(
                        address,
                        length: bytes.count,
                        index: 2
                    )
                }

                if let normalBitmap = material.primaryBitmap {
                    let secondary = material.secondSamplerBitmap
                    let offsetTexture = secondary.flatMap { bitmap in
                        worldTexture(for: bitmap, device: device, uploadBudget: &uploadBudget, isSRGB: false)
                    }
                    if secondary == nil || offsetTexture != nil,
                       let normalTexture = worldTexture(
                            for: normalBitmap, device: device, uploadBudget: &uploadBudget, isSRGB: false
                       ) {
                        encoder.setRenderPipelineState(normalPipeline)
                        encoder.setFragmentTexture(normalTexture, index: 0)
                        // Bind a valid texture in both slots even with dynamic branching.
                        encoder.setFragmentTexture(offsetTexture ?? normalTexture, index: 4)
                        let offsetSampler = secondary.flatMap {
                            samplerStateForWorldTexture(
                                for: GModMetalWorldSamplerConfiguration(bitmap: $0, renderLayer: range.renderLayer),
                                device: device
                            )
                        }
                        encoder.setFragmentSamplerState(offsetSampler ?? worldSampler, index: 1)
                        let configuration = GModMetalWorldSamplerConfiguration(
                            bitmap: normalBitmap,
                            renderLayer: range.renderLayer
                        )
                        if let sampler = samplerStateForWorldTexture(
                            for: configuration,
                            device: device
                        ) {
                            encoder.setFragmentSamplerState(sampler, index: 0)
                        } else {
                            encoder.setFragmentSamplerState(worldSampler, index: 0)
                        }
                        normalMapped += 1
                    } else {
                        encoder.setRenderPipelineState(solidPipeline)
                        encoder.setFragmentTexture(nil, index: 0)
                        pendingNormal += 1
                    }
                } else {
                    encoder.setRenderPipelineState(solidPipeline)
                    encoder.setFragmentTexture(nil, index: 0)
                }
                encoder.drawIndexedPrimitives(
                    type: .triangle,
                    indexCount: range.indexCount,
                    indexType: .uint32,
                    indexBuffer: mesh.indexBuffer,
                    indexBufferOffset:
                        range.firstIndex * MemoryLayout<UInt32>.stride
                )
                rendered += 1
            }
            lastWaterRenderedRangeCount += rendered
            lastWaterNormalMappedRangeCount += normalMapped
            lastWaterPendingNormalRangeCount += pendingNormal
        }

        private func drawFirstPersonViewModel(
            scene: GModMetalFirstPersonViewModelScene,
            sourceFixedTime: Float,
            viewport: SIMD2<Int>,
            device: MTLDevice,
            texturedPipeline: MTLRenderPipelineState,
            depthState: MTLDepthStencilState,
            encoder: MTLRenderCommandEncoder
        ) {
            lastFirstPersonViewModelRangeDrawCount = 0
            // The viewmodel is drawn in an independent camera-space pass.
            // Its vertices must not sample projectors at world origin.
            bindFlashlight(encoder, enabled: false)
            func draw(_ resource: GModMetalDynamicEntityResource, hands: Bool) {
                drawFirstPersonStudioResource(
                    resource: resource, hands: hands, scene: scene,
                    sourceFixedTime: sourceFixedTime, viewport: viewport, device: device,
                    texturedPipeline: texturedPipeline, depthState: depthState, encoder: encoder)
            }
            draw(scene.resource, hands: false)
            if let hands = scene.hands { draw(hands, hands: true) }
        }

        private func drawFirstPersonStudioResource(
            resource: GModMetalDynamicEntityResource,
            hands: Bool,
            scene: GModMetalFirstPersonViewModelScene,
            sourceFixedTime: Float,
            viewport: SIMD2<Int>,
            device: MTLDevice,
            texturedPipeline: MTLRenderPipelineState,
            depthState: MTLDepthStencilState,
            encoder: MTLRenderCommandEncoder
        ) {
            var current = hands ? cachedFirstPersonHandsGeometry : cachedFirstPersonViewModelGeometry
            if let cached = current,
               !GModMetalStudioGeometryCacheContract.canReuseGeometry(
                   cachedID: cached.resourceID,
                   cachedVertexCount: cached.vertexCount,
                   cachedIndexCount: cached.indexCount,
                   publishedID: resource.id,
                   publishedVertexCount: resource.vertices.count,
                   publishedIndexCount: resource.indices.count
               ) {
                current = nil
            }
            if current == nil {
                current =
                    makeFirstPersonViewModelGeometry(
                        resource: resource,
                        device: device
                    )
                if hands { cachedFirstPersonHandsGeometry = current }
                else { cachedFirstPersonViewModelGeometry = current }
            }
            uploadNextFirstPersonViewModelTexture(
                resource: resource,
                device: device
            )
            guard let geometry = current,
                  GModMetalStudioGeometryCacheContract.canReuseGeometry(
                      cachedID: geometry.resourceID,
                      cachedVertexCount: geometry.vertexCount,
                      cachedIndexCount: geometry.indexCount,
                      publishedID: resource.id,
                      publishedVertexCount: resource.vertices.count,
                      publishedIndexCount: resource.indices.count
                  ),
                  let verticalFOV =
                    GModMetalFirstPersonViewModelRenderContract
                        .verticalFieldOfViewRadians(for: scene) else {
                return
            }

            let width = Swift.max(1, viewport.x)
            let height = Swift.max(1, viewport.y)
            let projection = Self.makePerspectiveMatrix(
                verticalFieldOfViewRadians: verticalFOV,
                aspect: Float(width) / Float(height),
                near: 1,
                far: 65_536
            )
            let lighting = activeWorldScene?.environmentLighting
            let skylight = GModMetalFirstPersonViewModelRenderContract.localSkylight(
                upward: activeDynamics.viewModelAmbient?.positiveZ,
                lighting: lighting,
                visibility: activeWorldScene?.skyboxVisibility ?? .notVisible
            )
            // Geometry stays in camera space. Rotate only its normals into
            // world axes to sample the same sun and BSP ambient cube as props.
            var cameraToWorld = matrix_identity_float4x4
            if let world = activeWorldScene {
                cameraToWorld = Self.makeViewMatrix(eye: .zero, forward: world.metalCameraForward,
                                                    up: world.metalCameraUp).transpose
            }
            encoder.setVertexBytes(&cameraToWorld, length: MemoryLayout<simd_float4x4>.stride, index: 3)
            var uniforms = WorldUniforms(
                viewProjection: projection,
                lightDirection: SIMD4<Float>(lighting?.metalDirectionToLight ?? .zero, lighting == nil ? 0 : 1),
                directLinearRGB: SIMD4<Float>(skylight.direct, skylight.reflectionOcclusion),
                ambientLinearRGB: SIMD4<Float>(lighting?.ambientLinearRGB ?? .zero, 0),
                clipPlane: GModMetalWaterClipPlaneContract.disabled
            )
            withUnsafeBytes(of: &uniforms) { bytes in
                guard let address = bytes.baseAddress else { return }
                encoder.setVertexBytes(address, length: bytes.count, index: 1)
                encoder.setFragmentBytes(address, length: bytes.count, index: 1)
            }
            encoder.setVertexBuffer(geometry.vertexBuffer, offset: 0, index: 0)
            encoder.setDepthStencilState(depthState)
            encoder.setCullMode(.none)

            var drawnRanges = 0
            for blend in GModMetalDynamicEntityBlendMode.allCases {
                let pipeline: MTLRenderPipelineState
                switch blend {
                case .opaque: pipeline = texturedPipeline
                case .sourceAlpha: pipeline = firstPersonAlphaPipeline ?? texturedPipeline
                case .additive: pipeline = firstPersonAdditivePipeline ?? texturedPipeline
                }
                encoder.setDepthStencilState(blend == .opaque ? depthState : (waterDepthState ?? depthState))
                encoder.setRenderPipelineState(pipeline)
                for range in resource.drawRanges where range.blendMode(for: .opaque) == blend {
                    guard case let .resolved(_, bitmap) =
                            range.materialResolution,
                          bitmap.alphaRepresentation == .straight else {
                        // Missing Source materials remain absent. The first-person
                        // path never substitutes the dynamic-prop checker.
                        continue
                    }
                    let key = Self.dynamicEntityTextureKey(bitmap: bitmap, isSRGB: range.baseTextureIsSRGB)
                    guard let cached = cachedFirstPersonViewModelTextures[key],
                          cached.bitmap == bitmap else { continue }
                    let baseTexture = cached.frame(at:sourceFixedTime)
                    encoder.setFragmentTexture(baseTexture, index: 0)
                    let multiplier = range.usesPlayerWeaponColor
                        ? GModMetalFirstPersonViewModelRenderContract
                            .playerWeaponColorMultiplier(
                                weaponColor: scene.weaponColor,
                                sourceFixedTime: sourceFixedTime
                            ) ?? SIMD3<Float>(repeating: 1)
                        : SIMD3<Float>(repeating: 1)
                    var appearance = DynamicEntityAppearanceUniforms(
                        displayRGBAndAlpha: .init(repeating: 1), ambient: activeDynamics.viewModelAmbient,
                        litColor: range.studioSurface?.halfLambert == true
                    )
                    encoder.setFragmentBytes(&appearance, length: MemoryLayout<DynamicEntityAppearanceUniforms>.stride, index: 2)
                    if range.studioSurface?.effects.cloak?.hidden == true { continue }
                    if range.studioSurface?.refract != nil {
                        if let linearScene, drawStudioRefraction(range,background:StudioInput(linearScene),
                            foreground:true,blend:blend,eye:.zero,color:SIMD4(multiplier,1),
                            probe:nil,base:baseTexture,device:device,encoder:encoder,
                            depth:depthState,noWrite:waterDepthState ?? depthState,indices:geometry.indexBuffer) {
                            drawnRanges += 1
                        }
                        encoder.setDepthStencilState(blend == .opaque ? depthState : (waterDepthState ?? depthState))
                        encoder.setRenderPipelineState(pipeline)
                        continue
                    }
                    encoder.setRenderPipelineState(dynamicEntityPipelines?.foregroundModulate.state(
                        range.studioSurface?.effects.modulationBlend, fallback: pipeline) ?? pipeline)
                    guard let resident = bindStudioSurface(range, fallback: baseTexture, firstPerson: true,
                                            eye: .zero, modulation: multiplier, alpha: 1,
                                            playerColor: hands ? scene.playerColor : nil,
                                            weaponColor: hands ? nil : scene.weaponColor, device: device,
                                            encoder: encoder) else { continue }
                    let sampler = samplerStateForWorldTexture(
                        for: GModMetalWorldSamplerConfiguration(
                            bitmap: bitmap,
                            renderLayer: .world
                        ),
                        device: device
                    )
                    encoder.setFragmentSamplerState(sampler, index: 0)
                    if let effects = range.studioSurface?.effects, let cloak = effects.cloak, cloak.needsFrameCopy,
                       let linearScene, let shaders = viewRefraction {
                        drawCloak(cloak,effects:effects,hasNormal:resident & 2 != 0,eye:.zero,
                            base:baseTexture,background:StudioInput(linearScene),foreground:true,shaders:shaders,
                            depth:depthState,normalDepth:blend == .opaque ? depthState : (waterDepthState ?? depthState),
                            encoder:encoder,indices:geometry.indexBuffer,first:range.firstIndex,count:range.indexCount)
                        encoder.setRenderPipelineState(pipeline)
                        drawnRanges += 1
                        continue
                    }
                    let writeZ = range.studioSurface?.effects.writesModulationDepth == true
                    if writeZ { encoder.setDepthStencilState(depthState) }
                    encoder.drawIndexedPrimitives(
                        type: .triangle,
                        indexCount: range.indexCount,
                        indexType: .uint32,
                        indexBuffer: geometry.indexBuffer,
                        indexBufferOffset:
                            range.firstIndex * MemoryLayout<UInt32>.stride
                    )
                    if writeZ { encoder.setDepthStencilState(waterDepthState ?? depthState) }
                    if let surface = range.studioSurface, let fx = surface.emissiveBlend,
                       let viewEmissivePipeline {
                        drawEmissive(fx,actor:nil,maps:blendTextures(surface,foreground:true),
                            pipeline:viewEmissivePipeline,restore:pipeline,
                            depth:blend == .opaque ? depthState : (waterDepthState ?? depthState),
                            encoder:encoder,indices:geometry.indexBuffer,first:range.firstIndex,count:range.indexCount)
                    }
                    drawnRanges += 1
                }
            }
            encoder.setDepthStencilState(depthState)
            lastFirstPersonViewModelRangeDrawCount += drawnRanges
        }

        private func makeFirstPersonViewModelGeometry(
            resource: GModMetalDynamicEntityResource,
            device: MTLDevice
        ) -> CachedDynamicEntityGeometry? {
            let vertices = resource.vertices
            let vertexBytes = vertices.count.multipliedReportingOverflow(
                by: MemoryLayout<DynamicEntityGPUVertex>.stride
            )
            let indexBytes = resource.indices.count.multipliedReportingOverflow(
                by: MemoryLayout<UInt32>.stride
            )
            let total = vertexBytes.partialValue.addingReportingOverflow(
                indexBytes.partialValue
            )
            guard !vertexBytes.overflow, !indexBytes.overflow, !total.overflow,
                  total.partialValue == resource.geometryByteCount,
                  total.partialValue <=
                    DynamicEntityGPUCachePolicy.maximumGeometryByteCount else {
                firstPersonViewModelIssue =
                    "viewmodel geometry violates the 128 MiB GPU cap"
                return nil
            }
            let vertexBuffer = vertices.withUnsafeBytes { bytes -> MTLBuffer? in
                guard let address = bytes.baseAddress else { return nil }
                return device.makeBuffer(
                    bytes: address,
                    length: bytes.count,
                    options: .storageModeShared
                )
            }
            let indexBuffer = resource.indices.withUnsafeBytes {
                bytes -> MTLBuffer? in
                guard let address = bytes.baseAddress else { return nil }
                return device.makeBuffer(
                    bytes: address,
                    length: bytes.count,
                    options: .storageModeShared
                )
            }
            guard let vertexBuffer, let indexBuffer else {
                firstPersonViewModelIssue =
                    "viewmodel Metal buffer allocation failed"
                return nil
            }
            let label = Self.dynamicEntityResourceLabel(resource.id)
            vertexBuffer.label = "First-person viewmodel vertices \(label)"
            indexBuffer.label = "First-person viewmodel indices \(label)"
            firstPersonViewModelIssue = nil
            return CachedDynamicEntityGeometry(
                shadowBounds: nil,
                resourceID: resource.id,
                vertexCount: vertices.count,
                indexCount: resource.indices.count,
                byteCount: total.partialValue,
                vertexBuffer: vertexBuffer,
                indexBuffer: indexBuffer
            )
        }

        private func uploadNextFirstPersonViewModelTexture(
            resource: GModMetalDynamicEntityResource,
            device: MTLDevice
        ) {
            for (bitmap, isSRGB) in resource.studioUploads {
                guard bitmap.alphaRepresentation == .straight else { continue }
                let key = Self.dynamicEntityTextureKey(bitmap: bitmap, isSRGB: isSRGB)
                if let cached = cachedFirstPersonViewModelTextures[key],
                   cached.bitmap == bitmap { continue }
                let time = activeWorldScene?.sourceFixedTime ?? 0
                guard bitmap.frame(at:time).totalByteCount <= DynamicEntityGPUCachePolicy.maximumTextureByteCount else {
                    firstPersonViewModelIssue = "viewmodel texture exceeds 64 MiB GPU cap"
                    continue
                }
                guard let cached = CachedDynamicEntityTexture(
                    bitmap:bitmap, time:time, isSRGB:isSRGB, device:device,
                    label:"First-person viewmodel texture " + Self.dynamicEntityResourceLabel(resource.id)
                ) else {
                    firstPersonViewModelIssue = "viewmodel Metal texture allocation failed"
                    return
                }
                cachedFirstPersonViewModelTextures[key] = cached
                firstPersonViewModelIssue = nil
                return
            }
        }

        // One private layer per caster. Encoded once before any camera or
        // reflection view. Commands on the same queue reuse this allocation.
        private struct ShadowPipelines {
            let world, masked, studio, prop, propCutout, receiver: MTLRenderPipelineState
            let propReceiver, studioReceiver: MTLRenderPipelineState
            let equalDepth: MTLDepthStencilState
        }
        private enum ShadowCaster {
            case sandbox(SourceSandboxProp,SandboxGeometry)
            case studio(SourceStudioRigPose,RigResource)
            case prop(GModMetalDynamicEntityInstance,CachedDynamicEntityGeometry)
        }
        private var shadowPipelines: ShadowPipelines?
        private var shadowAtlas: MTLTexture?
        private var shadowProjections: [GModMetalSourceShadow] = []
        private var shadowModulation = SIMD4<Float>.zero
        private struct StudioInstance: Hashable {
            let model: ObjectIdentifier
            let entity: SourceCanonicalEntityIdentity?
            init(_ pose: SourceStudioRigPose) {
                model = ObjectIdentifier(pose.model)
                entity = pose.entity
            }
        }
        private var studioLayers: [StudioInstance:Int32] = [:]
        private var framePalettes: [StudioInstance:GModMetalStudioRig.Palette] = [:]

        private func bindRig(_ pose: SourceStudioRigPose, encoder: MTLRenderCommandEncoder) -> Bool {
            let instance = StudioInstance(pose)
            if let palette = framePalettes[instance], pose.palette == palette.matrices {
                palette.bind(encoder)
                return true
            }
            guard let palette = GModMetalStudioRig.Palette(pose, device:encoder.device) else { return false }
            framePalettes[instance] = palette
            palette.bind(encoder)
            return true
        }
        private var propLayers: [UInt32:Int32] = [:]

        // Bind the same projection set used for the BSP. A receiver ignores
        // its own layer even if a nearer caster changes the sorted order.
        private func bindShadows(_ encoder: MTLRenderCommandEncoder, excluding own: Int32? = nil) -> Bool {
            guard let shadowPipelines, let page = shadowAtlas,
                  shadowProjections.count > (own == nil ? 0 : 1) else { return false }
            encoder.setDepthStencilState(shadowPipelines.equalDepth)
            encoder.setFragmentTexture(page,index:7)
            shadowProjections.withUnsafeBytes {
                encoder.setFragmentBytes($0.baseAddress!,length:$0.count,index:4)
            }
            var control = shadowModulation
            var skip = own ?? -1
            encoder.setFragmentBytes(&control,length:MemoryLayout<SIMD4<Float>>.stride,index:5)
            encoder.setFragmentBytes(&skip,length:MemoryLayout<Int32>.stride,index:6)
            return true
        }

        private enum ProjectorError: Error { case allocation }
        private var emptyCookie, emptyDepth: MTLTexture?
        private final class ProjectorSlot {
            var cookie: SourceFlashlight.Cookie?
            var image, depth: MTLTexture?
            var parameters = GModMetalFlashlight(nil,shadows:false)
        }
        private let projectorSlots = (0..<SourceFlashlight.maximumLights).map { _ in ProjectorSlot() }

        private func bindBrush(_ encoder: MTLRenderCommandEncoder, model: Int? = nil) {
            var matrix = GModMetalBrushTransform(activeDynamics.brushes,model:model)
            encoder.setVertexBytes(&matrix,length:MemoryLayout<GModMetalBrushTransform>.stride,index:5)
        }

        private func bindFlashlight(_ encoder: MTLRenderCommandEncoder, enabled: Bool) {
            let off = GModMetalFlashlight(nil,shadows:false)
            let parameters = projectorSlots.map { enabled ? $0.parameters : off }
            parameters.withUnsafeBufferPointer { buffer in
                encoder.setFragmentBytes(buffer.baseAddress!,length:buffer.count * MemoryLayout<GModMetalFlashlight>.stride,index:7)
            }
            for (i,slot) in projectorSlots.enumerated() {
                encoder.setFragmentTexture(slot.image ?? emptyCookie,index:8+i)
                encoder.setFragmentTexture(slot.depth ?? emptyDepth,index:12+i)
            }
        }

        private func prepareFlashlight(device: MTLDevice, command: MTLCommandBuffer, depth: MTLDepthStencilState,
                                        pair: (scene:GModMetalWorldScene,mesh:CachedWorldMesh)?,
                                        sampler: MTLSamplerState, budget: inout WorldUploadBudget) {
            let lights = activeDynamics.activeProjectors
            for (i,slot) in projectorSlots.enumerated() {
                slot.parameters = GModMetalFlashlight(nil,shadows:false)
                guard let pair, i < lights.count else {
                    slot.depth = nil
                    slot.image = nil
                    slot.cookie = nil
                    continue
                }
                let light = lights[i]
                if slot.cookie !== light.cookie {
                    let shared = projectorSlots.first { $0.cookie === light.cookie && $0.image != nil }
                    slot.image = shared?.image ?? light.cookie.flatMap { RigResource.texture($0.image,srgb:true,device:device) }
                    slot.cookie = slot.image == nil ? nil : light.cookie
                }
                slot.parameters = GModMetalFlashlight(light,shadows:false,hasImage:slot.image != nil)
                guard light.castsShadows else { slot.depth = nil; continue }
                renderProjector(slot,light:light,device:device,command:command,depth:depth,
                                pair:pair,sampler:sampler,budget:&budget)
            }
        }

        /// Each projection needs its own depth surface until all views finish.
        /// Render the full light frustum independently of the eye PVS.
        private func renderProjector(_ slot: ProjectorSlot, light: SourceFlashlight, device: MTLDevice,
                                     command: MTLCommandBuffer, depth: MTLDepthStencilState,
                                     pair: (scene:GModMetalWorldScene,mesh:CachedWorldMesh),
                                     sampler: MTLSamplerState, budget: inout WorldUploadBudget) {
            let hasImage = slot.image != nil
            guard let pipelines = shadowPipelines else { return }
            if slot.depth == nil {
                let size = GModMetalFlashlight.resolution
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.depth32Float,
                    width:size,height:size,mipmapped:false)
                d.storageMode = .private
                d.usage = [.renderTarget,.shaderRead]
                slot.depth = device.makeTexture(descriptor:d)
                slot.depth?.label = "Source projector depth"
            }
            guard let target = slot.depth else { return }
            let pass = MTLRenderPassDescriptor()
            pass.depthAttachment.texture = target
            pass.depthAttachment.loadAction = .clear
            pass.depthAttachment.storeAction = .store
            pass.depthAttachment.clearDepth = 1
            guard let encoder = command.makeRenderCommandEncoder(descriptor:pass) else { return }
            encoder.label = "Source flashlight shadow map"
            let p = GModMetalFlashlight(light, shadows:true, hasImage:hasImage)
            let matrix = simd_float4x4(columns:(p.x,p.y,p.z,p.w)).transpose
            var u = WorldUniforms(viewProjection:matrix,lightDirection:.zero,directLinearRGB:.zero,
                                  ambientLinearRGB:.zero,clipPlane:.zero)
            encoder.setVertexBytes(&u,length:MemoryLayout<WorldUniforms>.stride,index:1)
            encoder.setDepthStencilState(depth)
            encoder.setCullMode(.none)
            // The constant D3D depth offset is subtracted from the receiver.
            encoder.setDepthBias(0,slopeScale:16,clamp:0)
            let mesh = pair.mesh
            bindBrush(encoder)
            encoder.setVertexBuffer(mesh.vertexBuffer,offset:0,index:0)
            func draw(_ first: Int, _ count: Int) {
                encoder.drawIndexedPrimitives(type:.triangle,indexCount:count,indexType:.uint32,
                    indexBuffer:mesh.indexBuffer,indexBufferOffset:first * MemoryLayout<UInt32>.stride)
            }
            if pair.scene.materialRanges.isEmpty {
                encoder.setRenderPipelineState(pipelines.world)
                draw(0,mesh.indexCount)
            }
            for range in pair.scene.materialRanges where range.renderLayer == .world && range.waterSurface == nil {
                if range.terrainMaterial?.translucent == true &&
                    range.terrainMaterial?.lighting?.alphaTest == nil { continue }
                if range.terrainMaterial?.lighting?.alphaTest != nil, let bitmap = range.bitmap,
                   let texture = worldTexture(for:bitmap,device:device,uploadBudget:&budget) {
                    encoder.setRenderPipelineState(pipelines.masked)
                    encoder.setFragmentTexture(texture,index:0)
                    let baseSampler = range.samplerConfiguration.flatMap {
                        samplerStateForWorldTexture(for:$0,device:device)
                    } ?? sampler
                    encoder.setFragmentSamplerState(baseSampler,index:0)
                    bindWorldTerrainMaterial(range:range,fallbackTexture:texture,device:device,
                                             uploadBudget:&budget,defaultSampler:sampler,encoder:encoder)
                } else {
                    encoder.setRenderPipelineState(pipelines.world)
                }
                if let model = range.movingModel { bindBrush(encoder,model:model) }
                draw(range.firstIndex,range.indexCount)
                if range.movingModel != nil { bindBrush(encoder) }
            }
            for prop in activeDynamics.sandbox.props {
                if let geometry = sandboxMeshes[.prop(prop.kind)] {
                    encodeCaster(.sandbox(prop,geometry),layer:nil,pipelines:pipelines,encoder:encoder)
                }
            }
            for pose in activeDynamics.studio {
                let key = ObjectIdentifier(pose.model)
                if rigMeshes[key] == nil { rigMeshes[key] = RigResource(device:device,model:pose.model) }
                if let resource = rigMeshes[key] {
                    encodeCaster(.studio(pose,resource),layer:nil,pipelines:pipelines,encoder:encoder)
                }
            }
            if let entities = activeDynamicEntityScene {
                for prop in entities.instances {
                    guard case .draw(.opaque,_) = GModMetalDynamicEntityRenderContract.disposition(for:prop.renderMode),
                          let geometry = cachedDynamicEntityGeometry[prop.resourceID] else { continue }
                    encodeCaster(.prop(prop,geometry),layer:nil,pipelines:pipelines,encoder:encoder)
                }
            }
            encoder.endEncoding()
            slot.parameters = p
        }

        private func prepareShadows(device: MTLDevice, command: MTLCommandBuffer,
                                    depth: MTLDepthStencilState, scene: GModMetalWorldScene?,
                                    viewport: SIMD2<Int>, glass: [GModMetalGlassView],
                                    water: [GModMetalWaterRenderTargetPlan], waterViewport: SIMD2<Int>) {
            shadowProjections.removeAll(keepingCapacity: true)
            sandboxLayers.removeAll(keepingCapacity:true)
            studioLayers.removeAll(keepingCapacity:true)
            propLayers.removeAll(keepingCapacity:true)
            guard let scene, let pipelines = shadowPipelines,
                  let control = scene.shadowControl ?? activeDynamics.shadowControl, control.enabled else {
                shadowAtlas = nil
                return
            }
            var jobs: [(SourceShadowProjection,ShadowCaster)] = []
            for pose in activeDynamics.studio {
                guard let projection = SourceShadowProjection(pose: pose, control: control) else { continue }
                let key = ObjectIdentifier(pose.model)
                if rigMeshes[key] == nil { rigMeshes[key] = RigResource(device:device, model:pose.model) }
                if let resource = rigMeshes[key] { jobs.append((projection,.studio(pose,resource))) }
            }
            if let entities = activeDynamicEntityScene {
                for prop in entities.instances {
                    guard case .draw(.opaque,_) = GModMetalDynamicEntityRenderContract.disposition(for:prop.renderMode)
                        else { continue }
                    guard let geometry = cachedDynamicEntityGeometry[prop.resourceID],
                          let box = geometry.shadowBounds,
                          let p = SourceShadowProjection(transform:prop.sourceTransform,
                                    minimum:box.low, maximum:box.high, control:control) else { continue }
                    jobs.append((p,.prop(prop,geometry)))
                }
            }
            for prop in activeDynamics.sandbox.props {
                guard let geometry = sandboxMeshes[.prop(prop.kind)],
                      let p = SourceShadowProjection(transform:prop.transform,minimum:-prop.halfSize,
                                                     maximum:prop.halfSize,control:control) else { continue }
                jobs.append((p,.sandbox(prop,geometry)))
            }
            typealias View = GModMetalShadowAtlas.View
            let vertical = scene.verticalFieldOfViewRadians
            var views = [View(eye:scene.metalCameraEye,forward:scene.metalCameraForward,
                              up:scene.metalCameraUp,pixels:viewport,verticalFOV:vertical)]
            for glass in glass where glass.reflect {
                views.append(View(eye:glass.eye,forward:glass.forward,up:glass.up,pixels:viewport,verticalFOV:vertical))
            }
            for water in water where water.requiresReflection && water.drawsReflectedDynamicEntities {
                let reflected = GModMetalWaterReflectionContract.reflectedCamera(
                    eye:scene.metalCameraEye,forward:scene.metalCameraForward,up:scene.metalCameraUp,
                    sourceSurfaceZ:water.sourceSurfaceZ)
                views.append(View(eye:reflected.eye,forward:reflected.forward,up:reflected.up,
                                  pixels:waterViewport,verticalFOV:vertical))
            }
            let layout = GModMetalShadowAtlas.layout(jobs.map { $0.0 },views:views)
            guard !layout.isEmpty else { return }
            if shadowAtlas == nil {
                let size = GModMetalShadowAtlas.width
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.depth32Float,
                    width:size,height:size,mipmapped:false)
                d.storageMode = .private
                d.usage = [.renderTarget,.shaderRead]
                shadowAtlas = device.makeTexture(descriptor:d)
                shadowAtlas?.label = "Source shadow atlas"
            }
            guard let page = shadowAtlas else { return }
            let pass = MTLRenderPassDescriptor()
            pass.depthAttachment.texture = page
            pass.depthAttachment.loadAction = .clear
            pass.depthAttachment.storeAction = .store
            pass.depthAttachment.clearDepth = 1
            guard let encoder = command.makeRenderCommandEncoder(descriptor:pass) else { return }
            encoder.label = "Source render-to-texture shadows"
            for (i,tile) in layout {
                let (projection,job) = jobs[i]
                encoder.setViewport(MTLViewport(originX:Double(tile.x),originY:Double(tile.y),
                    width:Double(tile.size),height:Double(tile.size),znear:0,zfar:1))
                encoder.setScissorRect(MTLScissorRect(x:tile.x,y:tile.y,width:tile.size,height:tile.size))
                let parameters = GModMetalSourceShadow(projection,tile:tile)
                let r = parameters.clipRows
                let matrix = simd_float4x4(columns:(r[0],r[1],r[2],r[3])).transpose
                var uniforms = WorldUniforms(viewProjection:matrix,lightDirection:.zero,directLinearRGB:.zero,
                                             ambientLinearRGB:.zero,clipPlane:.zero)
                encoder.setVertexBytes(&uniforms,length:MemoryLayout<WorldUniforms>.stride,index:1)
                encoder.setDepthStencilState(depth)
                encoder.setCullMode(.none)
                encodeCaster(job, layer:Int32(shadowProjections.count), pipelines:pipelines, encoder:encoder)
                shadowProjections.append(parameters)
            }
            encoder.endEncoding()
            shadowModulation = .init(control.color.x,control.color.y,control.color.z,Float(shadowProjections.count))
        }

        private func encodeCaster(_ job: ShadowCaster, layer: Int32?, pipelines: ShadowPipelines,
                                  encoder: MTLRenderCommandEncoder) {
            switch job {
            case let .sandbox(prop,geometry):
                if let layer { sandboxLayers[prop.id] = layer }
                encoder.setRenderPipelineState(pipelines.prop)
                geometry.draw(sandboxTransform(prop),encoder:encoder)
            case let .studio(pose,resource):
                if let layer { studioLayers[StudioInstance(pose)] = layer }
                encoder.setRenderPipelineState(pipelines.studio)
                encoder.setVertexBuffer(resource.vertices,offset:0,index:0)
                guard bindRig(pose, encoder: encoder) else { return }
                for (i,m) in pose.model.materials.enumerated() where !m.effects.noShadow && !m.translucent {
                    bindStudioWarp(pose,m,encoder)
                    var uv = GModMetalStudioRig.Coordinates(m.effects, time: activeWorldScene?.sourceFixedTime ?? 0)
                    encoder.setFragmentBytes(&uv,length:MemoryLayout<GModMetalStudioRig.Coordinates>.stride,index:0)
                    encoder.setFragmentTexture(resource.textures[i].base.frame(at:activeWorldScene?.sourceFixedTime ?? 0),index:0)
                    encoder.drawIndexedPrimitives(type:.triangle,indexCount:m.count,indexType:.uint32,
                        indexBuffer:resource.indices,indexBufferOffset:m.firstIndex * MemoryLayout<UInt32>.stride)
                }
            case let .prop(instance,g):
                if let layer { propLayers[instance.identity.handle.rawValue] = layer }
                let t = instance.metalTransform
                encoder.setRenderPipelineState(pipelines.prop)
                encoder.setVertexBuffer(g.vertexBuffer,offset:0,index:0)
                var transform = DynamicEntityTransformUniforms(
                    metalXAxis:.init(t.metalXAxis,0),metalYAxis:.init(t.metalYAxis,0),
                    metalZAxis:.init(t.metalZAxis,0),metalTranslation:.init(t.metalTranslation,1))
                encoder.setVertexBytes(&transform,length:MemoryLayout<DynamicEntityTransformUniforms>.stride,index:2)
                guard let resource = activeDynamicEntityScene?.resources.first(where: { $0.id == instance.resourceID })
                else { return }
                for range in resource.drawRanges where range.blendMode(for: .opaque) == .opaque &&
                    range.studioSurface?.effects.noShadow != true {
                    bindPropWarp(range,&transform,encoder)
                    if let effects = range.studioSurface?.effects, effects.alphaTest != nil {
                        guard let bitmap = range.materialResolution.bitmap,
                              let cached = cachedDynamicEntityTextures[Self.dynamicEntityTextureKey(bitmap: bitmap, isSRGB: range.baseTextureIsSRGB)],
                              cached.bitmap == bitmap else { continue }
                        encoder.setRenderPipelineState(pipelines.propCutout)
                        var uv = GModMetalStudioRig.Coordinates(effects, time: activeWorldScene?.sourceFixedTime ?? 0)
                        encoder.setFragmentBytes(&uv, length: MemoryLayout<GModMetalStudioRig.Coordinates>.stride, index: 0)
                        encoder.setFragmentTexture(cached.frame(at:activeWorldScene?.sourceFixedTime ?? 0), index: 0)
                    } else {
                        encoder.setRenderPipelineState(pipelines.prop)
                    }
                    encoder.drawIndexedPrimitives(type:.triangle,indexCount:range.indexCount,indexType:.uint32,
                        indexBuffer:g.indexBuffer,indexBufferOffset:range.firstIndex * MemoryLayout<UInt32>.stride)
                }
            }
        }

        /// Rigs already own mip-zero RGBA images. Upload only when a new
        /// VTF index becomes visible, never on every palette update.
        private final class RigSampler {
            private let animation: SourceStudioRig.AnimatedTexture?
            private var selected: Int?
            private var texture: MTLTexture

            init(_ texture: MTLTexture, _ animation: SourceStudioRig.AnimatedTexture?) {
                self.texture = texture
                self.animation = animation
            }

            func frame(at time: Float) -> MTLTexture {
                guard let animation else { return texture }
                let index = animation.frameIndex(at:time)
                if selected != index, let next = RigResource.texture(
                    animation.images[index], srgb:texture.pixelFormat == .rgba8Unorm_srgb, device:texture.device
                ) {
                    selected = index
                    texture = next
                }
                return texture
            }
        }
        private struct ProjectedRigMaterial {
            let effect: GModMetalStudioRefract
            let samplers: [Int:RigSampler]

            init?(device: MTLDevice, projection: SourceStudioRig.Projection) {
                effect = .init(projection.document, signedDuDv:projection.signedDuDv)
                var uploaded = [Int:RigSampler]()
                for (slot,image) in projection.images {
                    guard let texture = RigResource.texture(image,srgb:slot == 5,device:device) else { return nil }
                    uploaded[slot] = RigSampler(texture,projection.animations[slot])
                }
                samplers = uploaded
            }

            func bind(to encoder: MTLRenderCommandEncoder, fallback: MTLTexture, time: Float) -> UInt32 {
                var resident: UInt32 = 0
                for slot in [1,2,3,5,6,7] {
                    let image = samplers[slot]?.frame(at:time)
                    if image != nil { resident |= 1 << slot }
                    encoder.setFragmentTexture(image ?? fallback,index:slot)
                }
                return resident
            }
        }
        private struct EmissiveTextures {
            let base, flow, light: MTLTexture
        }
        private struct StudioTextures {
            let blend: EmissiveTextures?
            let projection: ProjectedRigMaterial?
            let base, normal: RigSampler
            let exponent: MTLTexture
            let mask: RigSampler
            let emission: MTLTexture
            let detail: RigSampler
            let lightWarp, phongWarp: MTLTexture
        }
        private struct RigResource {
            // Retain identity until the command encoder no longer refers to it.
            let model: SourceStudioRig
            let vertices, indices: MTLBuffer
            let textures: [StudioTextures]

            static func texture(_ image: SourceVTFDecodedImage, srgb: Bool, device: MTLDevice) -> MTLTexture? {
                let w = image.width, h = image.height
                guard w > 0, h > 0, image.rgbaBytes.count == w*h*4 else { return nil }
                let d = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: srgb ? .rgba8Unorm_srgb : .rgba8Unorm,
                    width: w, height: h, mipmapped: false)
                d.usage = .shaderRead
                d.storageMode = .shared
                guard let result = device.makeTexture(descriptor: d) else { return nil }
                image.rgbaBytes.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                    result.replace(region: MTLRegionMake2D(0,0,w,h), mipmapLevel: 0,
                                   withBytes: bytes.baseAddress!, bytesPerRow: w*4)
                }
                return result
            }

            init?(device: MTLDevice, model: SourceStudioRig) {
                func upload<Element>(_ values: [Element]) -> MTLBuffer? {
                    values.withUnsafeBytes { data -> MTLBuffer? in
                        guard let p = data.baseAddress, !data.isEmpty else { return nil }
                        return device.makeBuffer(bytes: p, length: data.count, options: .storageModeShared)
                    }
                }
                func texture(_ image: SourceVTFDecodedImage, srgb: Bool) -> MTLTexture? {
                    Self.texture(image, srgb:srgb, device:device)
                }
                guard let vb = upload(model.vertices.map(GModMetalStudioRig.Vertex.init)),
                      let ib = upload(model.indices) else { return nil }
                var maps: [StudioTextures] = []
                for m in model.materials {
                    guard let base = texture(m.base, srgb: m.effects.modulationBlend == nil) else { return nil }
                    // Bind a valid texture even when the shader branch is disabled.
                    var normal = base, exponent = base
                    if let bump = m.bump {
                        guard let value = texture(bump, srgb: false) else { return nil }
                        normal = value
                    }
                    if let exp = m.exponent {
                        guard let value = texture(exp, srgb: false) else { return nil }
                        exponent = value
                    }
                    var mask = base
                    if let image = m.environmentSphere ?? m.environmentMask {
                        guard let value = texture(image, srgb: m.environmentSphere != nil) else { return nil }
                        mask = value
                    }
                    var emission = base, detail = base
                    if let image = m.effects.emissionMask {
                        guard let value = texture(image, srgb: m.effects.pbr != nil) else { return nil }
                        emission = value
                    }
                    if let image = m.effects.detail {
                        guard let value = texture(image, srgb: m.effects.detailIsSRGB) else { return nil }
                        detail = value
                    }
                    var lightWarp = base, phongWarp = base
                    if let image = m.effects.lightWarp {
                        guard let value = texture(image,srgb:false) else { return nil }
                        lightWarp = value
                    }
                    if let image = m.effects.phongWarp {
                        guard let value = texture(image,srgb:false) else { return nil }
                        phongWarp = value
                    }
                    let projection = m.projection.flatMap { ProjectedRigMaterial(device:device,projection:$0) }
                    guard m.projection == nil || projection != nil else { return nil }
                    let glow = m.emissiveLayer.flatMap { layer -> EmissiveTextures? in
                        guard let a = texture(layer.base,srgb:true), let b = texture(layer.flow,srgb:false),
                              let c = texture(layer.texture,srgb:!layer.effect.linearLightMap) else { return nil }
                        return EmissiveTextures(base:a,flow:b,light:c)
                    }
                    maps.append(.init(blend:glow,projection:projection,base:RigSampler(base,m.animations[.base]),
                                      normal:RigSampler(normal,m.animations[.normal]), exponent:exponent,
                                      mask:RigSampler(mask,m.animations[.environmentMask]), emission:emission,
                                      detail:RigSampler(detail,m.animations[.detail]),
                                      lightWarp:lightWarp,phongWarp:phongWarp))
                }
                self.model = model
                vertices = vb
                indices = ib
                textures = maps
            }
        }

        private typealias StudioParameters = GModMetalStudioRig.Parameters

        private struct StudioCubeTexture {
            let sample: SourceStudioCube?
            let texture: MTLTexture

            init?(device: MTLDevice, sample: SourceStudioCube?) {
                let n = sample?.faces.first?.width ?? 1
                let levels = sample?.mipFaces.count ?? 1
                let bpp = sample?.bytesPerPixel ?? 4
                let d = MTLTextureDescriptor.textureCubeDescriptor(
                    pixelFormat:sample?.isHDR == true ? .rgba16Float : .rgba8Unorm_srgb,
                    size:n,mipmapped:levels > 1)
                d.mipmapLevelCount = levels
                d.storageMode = .shared
                d.usage = .shaderRead
                guard let texture = device.makeTexture(descriptor:d) else { return nil }
                for level in 0..<levels {
                    let side = max(1,n >> level)
                    for i in 0..<6 {
                        let data = sample?.mipFaces[level][i].rgbaBytes ?? Data(count:4)
                        guard data.count == side*side*bpp else { return nil }
                        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                            texture.replace(region:MTLRegionMake2D(0,0,side,side),mipmapLevel:level,slice:i,
                                withBytes:bytes.baseAddress!,bytesPerRow:side*bpp,bytesPerImage:side*side*bpp)
                        }
                    }
                }
                self.sample = sample
                self.texture = texture
            }
        }
        private var worldCubes: [ObjectIdentifier:StudioCubeTexture] = [:]
        private var emptyWorldCube: StudioCubeTexture?

        private func worldCubeTexture(_ sample: SourceStudioCube?, device: MTLDevice) -> StudioCubeTexture? {
            if emptyWorldCube == nil { emptyWorldCube = StudioCubeTexture(device:device,sample:nil) }
            guard let sample else { return nil }
            let key = ObjectIdentifier(sample)
            if worldCubes[key] == nil { worldCubes[key] = StudioCubeTexture(device:device,sample:sample) }
            return worldCubes[key]
        }

        private func bindWaterEnvironment(
            _ material: GModMetalWorldWaterMaterial, uniforms: inout WorldWaterUniforms,
            encoder: MTLRenderCommandEncoder, device: MTLDevice
        ) {
            let cube = worldCubeTexture(material.environmentProbe, device:device)
            encoder.setFragmentTexture(cube?.texture ?? emptyWorldCube?.texture,index:7)
            if cube != nil, let environment = material.optics.environment {
                uniforms.cubeParameters = .init(environment.start,environment.end,
                    environment.fixedFresnel ?? -1,environment.standalone ? 1 : 2)
                uniforms.cubeTint = .init(environment.tint,1)
            }
            // All four water pipelines share the same vertex stage, even
            // when a cube is not resident or no projected target is bound.
            encoder.setVertexBytes(&uniforms, length:MemoryLayout<WorldWaterUniforms>.stride,index:2)
        }

        private var studioCubes: [StudioCubeTexture] = []
        private var eyeStudioCube: StudioCubeTexture?
        private var propStudioCubes: [ObjectIdentifier: StudioCubeTexture] = [:]
        private var authoredStudioCubes: [ObjectIdentifier: StudioCubeTexture] = [:]

        private func pruneAuthoredStudioCubes() {
            guard !authoredStudioCubes.isEmpty else { return }
            var live = Set<ObjectIdentifier>()
            func retain(_ resource: GModMetalDynamicEntityResource) {
                for range in resource.drawRanges {
                    if let cube = range.studioSurface?.effects.environmentProbe {
                        live.insert(ObjectIdentifier(cube))
                    }
                }
            }
            if let scene = activeFirstPersonViewModelScene {
                retain(scene.resource)
                if let hands = scene.hands { retain(hands) }
            }
            for resource in activeDynamicEntityScene?.resources ?? [] { retain(resource) }
            authoredStudioCubes = authoredStudioCubes.filter { live.contains($0.key) }
        }

        /// The pose path and the single-transform paths feed the same shader.
        /// Missing optional maps use a legal binding and an inactive flag.
        private func bindStudioSurface(
            _ range: GModMetalDynamicEntityDrawRange,
            fallback: MTLTexture, firstPerson: Bool, objectProbe: SourceStudioCube? = nil,
            eye: SIMD3<Float>, modulation: SIMD3<Float>, alpha: Float,
            playerColor: SourceVector3? = nil, actor: SourceVortFade? = nil,
            weaponColor: SourceVector3? = nil,
            device: MTLDevice, encoder: MTLRenderCommandEncoder
        ) -> UInt32? {
            let surface = range.studioSurface
            let probe = activeDynamics.viewModelReflection
            if eyeStudioCube?.sample != probe { eyeStudioCube = nil }
            var selected: StudioCubeTexture?
            if let cube = surface?.effects.environmentProbe {
                let key = ObjectIdentifier(cube)
                if authoredStudioCubes[key] == nil {
                    authoredStudioCubes[key] = StudioCubeTexture(device: device, sample: cube)
                }
                selected = authoredStudioCubes[key]
            } else if let surface, surface.environmentTint != .zero {
                if let objectProbe, objectProbe !== probe {
                    let key = ObjectIdentifier(objectProbe)
                    if propStudioCubes[key] == nil && propStudioCubes.count < 2 {
                        propStudioCubes[key] = StudioCubeTexture(device: device, sample: objectProbe)
                    }
                    selected = propStudioCubes[key]
                }
                if selected == nil, let probe {
                    if eyeStudioCube == nil { eyeStudioCube = StudioCubeTexture(device: device, sample: probe) }
                    selected = eyeStudioCube
                }
            }
            if emptyWorldCube == nil { emptyWorldCube = StudioCubeTexture(device: device, sample: nil) }
            guard let cube = selected?.texture ?? emptyWorldCube?.texture else { return nil }
            encoder.setFragmentTexture(cube, index: 4)
            var resident: UInt32 = 0
            for slot in GModMetalStudioSurface.Slot.allCases where slot.rawValue <= 16 {
                var texture = fallback
                if let map = surface?.maps.first(where: { $0.slot == slot }) {
                    let key = Self.dynamicEntityTextureKey(bitmap: map.bitmap, isSRGB: map.isSRGB)
                    let uploaded = firstPerson ? cachedFirstPersonViewModelTextures[key] : cachedDynamicEntityTextures[key]
                    if let uploaded, uploaded.bitmap == map.bitmap {
                        texture = uploaded.frame(at:activeWorldScene?.sourceFixedTime ?? 0)
                        resident |= 1 << slot.rawValue
                    }
                }
                encoder.setFragmentTexture(texture, index: slot.rawValue)
            }
            var params = StudioParameters(range: range, resident: resident, eye: eye,
                                          modulation: modulation, alpha: alpha,
                                          time: activeWorldScene?.sourceFixedTime ?? 0, playerColor: playerColor,
                                          actor: actor, weaponColor: weaponColor)
            encoder.setFragmentBytes(&params, length: MemoryLayout<StudioParameters>.stride, index: 3)
            return resident
        }
        private func blendTextures(_ surface: GModMetalStudioSurface, foreground: Bool) -> EmissiveTextures? {
            func lookup(_ slot: GModMetalStudioSurface.Slot) -> MTLTexture? {
                guard let map = surface.maps.first(where: { $0.slot == slot }) else { return nil }
                let key = Self.dynamicEntityTextureKey(bitmap:map.bitmap,isSRGB:map.isSRGB)
                let entry = foreground ? cachedFirstPersonViewModelTextures[key] : cachedDynamicEntityTextures[key]
                guard let entry, entry.bitmap == map.bitmap else { return nil }
                return entry.frame(at:0)
            }
            guard let a = lookup(.blendBase), let b = lookup(.blendFlow), let c = lookup(.blendLight) else { return nil }
            return .init(base:a,flow:b,light:c)
        }

        private func drawEmissive(_ fx: SourceStudioEmissiveBlend, actor: SourceVortFade?,
                                  maps: @autoclosure () -> EmissiveTextures?,
                                  pipeline: MTLRenderPipelineState, restore: MTLRenderPipelineState,
                                  depth: MTLDepthStencilState, encoder: MTLRenderCommandEncoder,
                                  indices: MTLBuffer, first: Int, count: Int) {
            let time = activeWorldScene?.sourceFixedTime ?? 0
            let weight = fx.weight(at:time,actor:actor)
            guard weight > 0, let emissiveDepth, let textures = maps() else { return }
            let uv = fx.scroll(at:time)
            var constants = (SIMD4<Float>(fx.tint,weight),SIMD4<Float>(uv.x,uv.y,0,0))
            encoder.setDepthStencilState(emissiveDepth)
            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentBytes(&constants,length:32,index:3)
            encoder.setFragmentTexture(textures.base,index:0)
            encoder.setFragmentTexture(textures.flow,index:1)
            encoder.setFragmentTexture(textures.light,index:2)
            encoder.drawIndexedPrimitives(type:.triangle,indexCount:count,indexType:.uint32,
                indexBuffer:indices,indexBufferOffset:first * MemoryLayout<UInt32>.stride)
            encoder.setRenderPipelineState(restore)
            encoder.setDepthStencilState(depth)
        }

        private var rigMeshes: [ObjectIdentifier: RigResource] = [:]

        // All procedural stock shares one immutable mesh per catalogue kind.
        // Endpoints, tool state and body poses travel as small inline uniforms.
        private struct ToolDecalMesh {
            let texture: SourceToolTexture
            let buffer: MTLBuffer?
            let count: Int
        }
        private var decalMeshes = [UInt64: ToolDecalMesh]()
        private var toolImages = [String: (source: SourceToolTexture, texture: MTLTexture, linear: Bool)]()

        private func drawToolEffects(_ world: GModMetalWorldScene, encoder: MTLRenderCommandEncoder,
                                     eye: SIMD3<Float>, device: MTLDevice,
                                     pipelines: DynamicEntityRenderPipelines, depth: MTLDepthStencilState) {
            typealias V = SIMD3<Float>
            let frame = activeDynamics.sandbox
            if frame.effectTextures.isEmpty {
                if !decalMeshes.isEmpty { decalMeshes.removeAll() }
                if !toolImages.isEmpty { toolImages.removeAll() }
                return
            }
            let live = Set(frame.decals.map(\.id))
            decalMeshes = decalMeshes.filter { live.contains($0.key) }
            toolImages = toolImages.filter { frame.effectTextures[$0.key] === $0.value.source }
            func metal(_ v: SourceVector3) -> V { V(-v.y, v.z, -v.x) }
            func texture(_ key: String, _ source: SourceToolTexture, linear: Bool) -> MTLTexture? {
                if let cached = toolImages[key], cached.source === source, cached.linear == linear { return cached.texture }
                guard let image = RigResource.texture(source.image, srgb: !linear, device: device) else { return nil }
                toolImages[key] = (source, image, linear)
                return image
            }
            func buffer(_ vertices: [SourceToolVertex]) -> MTLBuffer? {
                vertices.withUnsafeBytes { bytes in
                    guard !bytes.isEmpty, let base = bytes.baseAddress else { return nil }
                    return device.makeBuffer(bytes: base, length: bytes.count, options: .storageModeShared)
                }
            }
            func bind(_ pose: GModMetalDynamicEntityTransform?, _ mode: UInt32) {
                var transform = DynamicEntityTransformUniforms(
                    metalXAxis: SIMD4<Float>(pose?.metalXAxis ?? V(1,0,0), 0),
                    metalYAxis: SIMD4<Float>(pose?.metalYAxis ?? V(0,1,0), 0),
                    metalZAxis: SIMD4<Float>(pose?.metalZAxis ?? V(0,0,1), 0),
                    metalTranslation: SIMD4<Float>(pose?.metalTranslation ?? V.zero, 1))
                encoder.setVertexBytes(&transform, length: MemoryLayout<DynamicEntityTransformUniforms>.stride, index: 2)
                var flags = mode
                encoder.setFragmentBytes(&flags, length: MemoryLayout<UInt32>.stride, index: 3)
            }
            encoder.setCullMode(.none)
            encoder.setDepthStencilState(depth)
            encoder.setDepthBias(-1, slopeScale: -0.8, clamp: 0)
            var builds = 0
            for mark in frame.decals {
                guard let source = frame.effectTextures[mark.material],
                      let image = texture(mark.material, source, linear: mark.modulate) else { continue }
                let item = mark.entity.flatMap { id in activeDynamicEntityScene?.instances.first { $0.identity == id } }
                if mark.entity != nil && item == nil { continue }
                let pose = item?.metalTransform
                if decalMeshes[mark.id]?.texture !== source {
                    guard builds < 4 else { continue }
                    builds += 1
                    let center = metal(mark.localPosition)
                    let normal = metal(mark.localNormal)
                    let tangent = metal(mark.localTangent)
                    let mesh: [SourceToolVertex]
                    if let item {
                        guard let resource = activeDynamicEntityScene?.resources.first(where: { $0.id == item.resourceID }) else { continue }
                        mesh = SourceToolGeometry.decal(center:center,normal:normal,tangent:tangent,
                            size:mark.size,uvMin:mark.uvMin,uvMax:mark.uvMax,depth:4,
                            indices:resource.indices,vertexCount:resource.vertices.count,
                            point:{ resource.vertices[$0].metalLocalPosition })
                    } else {
                        mesh = SourceToolGeometry.decal(center:center,normal:normal,tangent:tangent,
                            size:mark.size,uvMin:mark.uvMin,uvMax:mark.uvMax,depth:1.5,
                            indices:world.decalIndex.candidates(center:center, size:mark.size, depth:1.5),
                            vertexCount:world.metalPositions.count,
                            point:{ world.metalPositions[$0] })
                    }
                    let uploaded = buffer(mesh)
                    if !mesh.isEmpty && uploaded == nil { continue }
                    decalMeshes[mark.id] = ToolDecalMesh(texture:source,buffer:uploaded,count:mesh.count)
                }
                guard let mesh = decalMeshes[mark.id], let vertices = mesh.buffer else { continue }
                bind(pose, mark.modulate ? 1 : 0)
                encoder.setRenderPipelineState(mark.modulate ? pipelines.toolModulate : pipelines.toolAlpha)
                encoder.setVertexBuffer(vertices,offset:0,index:0)
                encoder.setFragmentTexture(image,index:0)
                encoder.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:mesh.count)
            }
            encoder.setDepthBias(0,slopeScale:0,clamp:0)
            bind(nil,2)
            func strip(_ points: [SourceToolVertex], material: String, source: SourceToolTexture, additive: Bool) {
                guard points.count >= 4, let vertices = buffer(points),
                      let image = texture(material, source, linear:false) else { return }
                encoder.setRenderPipelineState(additive || source.additive ? pipelines.toolAdd : pipelines.toolAlpha)
                encoder.setVertexBuffer(vertices,offset:0,index:0)
                encoder.setFragmentTexture(image,index:0)
                encoder.drawPrimitives(type:.triangleStrip,vertexStart:0,vertexCount:points.count)
            }
            for line in frame.lines {
                guard let rope = line.rope, let source = frame.effectTextures[rope.material] else { continue }
                strip(SourceToolGeometry.cable(line,eye:eye,textureHeight:source.image.height),
                      material:rope.material,source:source,additive:false)
            }
            for trail in frame.trails {
                guard let source = frame.effectTextures[trail.material] else { continue }
                strip(SourceToolGeometry.ribbon(trail,eye:eye), material:trail.material,source:source,additive:trail.additive)
            }
            encoder.setFragmentTexture(nil,index:0)
        }

        private struct SandboxGeometry {
            let buffer: MTLBuffer
            let count: Int

            init?(device: MTLDevice, key: GModDynamicsMesh.Key) {
                let mesh = GModDynamicsMesh(sandbox:key)
                guard !mesh.vertices.isEmpty,
                      let buffer = mesh.vertices.withUnsafeBytes({ bytes -> MTLBuffer? in
                          guard let base = bytes.baseAddress else { return nil }
                          return device.makeBuffer(bytes:base,length:bytes.count,options:.storageModeShared)
                      }) else { return nil }
                buffer.label = "Construction \(key)"
                self.buffer = buffer
                count = mesh.vertices.count
            }

            func draw(_ model: DynamicEntityTransformUniforms, encoder: MTLRenderCommandEncoder) {
                var transform = model
                encoder.setVertexBuffer(buffer,offset:0,index:0)
                encoder.setVertexBytes(&transform,length:MemoryLayout<DynamicEntityTransformUniforms>.stride,index:2)
                encoder.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:count)
            }
        }

        private var sandboxMeshes = [GModDynamicsMesh.Key:SandboxGeometry]()
        private var sandboxLayers = [Int:Int32]()

        private func prepareSandbox(device: MTLDevice) {
            func prepare(_ key: GModDynamicsMesh.Key) {
                if sandboxMeshes[key] == nil {
                    sandboxMeshes[key] = SandboxGeometry(device:device,key:key)
                }
            }
            let frame = activeDynamics.sandbox
            for prop in frame.props { prepare(.prop(prop.kind)) }
            guard !frame.lines.isEmpty else { return }
            if frame.lines.contains(where: { $0.kind == .beam || $0.kind == .tracer }) {
                prepare(.ribbon)
            }
            if frame.lines.contains(where: { $0.kind != .beam && $0.kind != .tracer }) {
                prepare(.pin)
                prepare(.cable)
            }
        }

        private func sandboxTransform(_ prop: SourceSandboxProp) -> DynamicEntityTransformUniforms {
            let t = GModMetalDynamicEntityTransform(sourceTransform:prop.transform)
            return .init(metalXAxis:.init(t.metalXAxis,0),metalYAxis:.init(t.metalYAxis,0),
                         metalZAxis:.init(t.metalZAxis,0),metalTranslation:.init(t.metalTranslation,1))
        }

        private struct SandboxStyle {
            let eyeAndLength: SIMD4<Float>
            let halfSizeAndShape: SIMD4<Float>
        }

        private func bindSandbox(_ encoder: MTLRenderCommandEncoder, eye: SIMD3<Float>,
                                 color: SIMD4<Float>, probe: SourceAmbientCube? = nil,
                                 bounds: SIMD4<Float> = .zero, length: Float = 0) {
            var appearance = DynamicEntityAppearanceUniforms(displayRGBAndAlpha:color,ambient:probe,litColor:true)
            var style = SandboxStyle(eyeAndLength:.init(eye,length),halfSizeAndShape:bounds)
            encoder.setFragmentBytes(&appearance,length:MemoryLayout<DynamicEntityAppearanceUniforms>.stride,index:2)
            encoder.setFragmentBytes(&style,length:MemoryLayout<SandboxStyle>.stride,index:3)
        }

        private func drawSandboxProps(_ encoder: MTLRenderCommandEncoder, eye: SIMD3<Float>,
                                      pipeline: MTLRenderPipelineState, depth: MTLDepthStencilState) {
            let frame = activeDynamics.sandbox
            encoder.setCullMode(.none)
            encoder.setDepthStencilState(depth)
            for prop in frame.props {
                guard let mesh = sandboxMeshes[.prop(prop.kind)] else { continue }
                let accent: SIMD4<Float>
                if prop.id == frame.heldID { accent = .init(0.14,0.92,1,1) }
                else if prop.id == frame.anchorID { accent = .init(0.81,0.46,1,1) }
                else if prop.id == frame.aimedID { accent = .init(1,0.76,0.20,0.82) }
                else if prop.frozen { accent = .init(0.36,0.68,1,0.64) }
                else { accent = .zero }
                let h = prop.halfSize
                let shape: Float = prop.kind == .drum ? 1 : 0
                let bounds = SIMD4<Float>(h.y,h.z,h.x,shape + (prop.frozen ? 2 : 0))
                bindSandbox(encoder,eye:eye,color:accent,probe:prop.ambient,bounds:bounds)
                let model = sandboxTransform(prop)
                encoder.setRenderPipelineState(pipeline)
                mesh.draw(model,encoder:encoder)
                if let shadowPipelines, bindShadows(encoder,excluding:sandboxLayers[prop.id]) {
                    encoder.setRenderPipelineState(shadowPipelines.propReceiver)
                    mesh.draw(model,encoder:encoder)
                    encoder.setDepthStencilState(depth)
                }
            }
        }

        private func drawSandboxLines(_ encoder: MTLRenderCommandEncoder, eye: SIMD3<Float>,
                                      beam: Bool, pipeline: MTLRenderPipelineState, depth: MTLDepthStencilState) {
            typealias V = SIMD3<Float>
            func metal(_ p: SourceVector3) -> V { V(-p.y,p.z,-p.x) }
            func transform(_ p: V, _ x: V, _ y: V, _ z: V) -> DynamicEntityTransformUniforms {
                .init(metalXAxis:.init(x,0),metalYAxis:.init(y,0),metalZAxis:.init(z,0),metalTranslation:.init(p,1))
            }
            func physgunMuzzle() -> V? {
                guard let world = activeWorldScene, let scene = activeFirstPersonViewModelScene,
                      scene.weaponClassName == "weapon_physgun", let point = scene.muzzlePosition,
                      let fov = GModMetalFirstPersonViewModelRenderContract.verticalFieldOfViewRadians(for: scene),
                      let offset = GModMetalPhysgunBeam.muzzleOffset(point, viewModelFOV: fov,
                                                                    worldFOV: world.verticalFieldOfViewRadians)
                else { return nil }
                let basis = Self.makeViewMatrix(eye: .zero, forward: world.metalCameraForward,
                                                 up: world.metalCameraUp).transpose
                let delta = basis * SIMD4<Float>(offset, 0)
                return world.metalCameraEye + V(delta.x, delta.y, delta.z)
            }
            func drawPhysgun(_ ray: GModMetalPhysgunBeam) {
                guard let ribbon = sandboxMeshes[.ribbon] else { return }
                let delta = ray.end - ray.start
                let distance = simd_length(delta)
                guard distance.isFinite, distance > 0.001 else { return }
                let dir = delta / distance
                let facing = simd_normalize(eye - ray.end)
                let reference = abs(facing.y) > 0.95 ? V(0,0,1) : V(0,1,0)
                let across = simd_normalize(simd_cross(facing, reference))
                let up = simd_cross(across, facing)
                var side = simd_cross(dir, facing)
                if simd_length_squared(side) < 1e-8 { side = across }
                else { side = simd_normalize(side) }
                let time = activeWorldScene?.sourceFixedTime ?? 0
                bindSandbox(encoder, eye: eye, color: ray.tint, bounds: .init(1,time,distance,0))
                var strip = transform(ray.start, side * ray.startRadius, delta, simd_cross(side, dir))
                // Width changes in the vertex shader, keeping the strip thin
                // next to the weapon and readable at long pickup distances.
                strip.metalXAxis.w = ray.endRadius / ray.startRadius
                ribbon.draw(strip, encoder: encoder)

                bindSandbox(encoder, eye: eye, color: ray.tint, bounds: .init(2,time,0,0))
                let extent = up * ray.glowRadius
                ribbon.draw(transform(ray.glowCenter - extent, across * ray.glowRadius,
                                      extent * 2, facing), encoder: encoder)
            }
            encoder.setCullMode(.none)
            encoder.setDepthStencilState(depth)
            encoder.setRenderPipelineState(pipeline)
            for line in activeDynamics.sandbox.lines where (line.kind == .beam || line.kind == .tracer) == beam {
                if line.isPhysgunBeam {
                    if let ray = GModMetalPhysgunBeam(line, eye: eye, muzzle: physgunMuzzle(),
                                                      weaponColor: activeFirstPersonViewModelScene?.weaponColor) {
                        drawPhysgun(ray)
                    }
                    continue
                }
                // Textured ropes use the camera-facing strip pass.
                if let rope = line.rope, activeDynamics.sandbox.effectTextures[rope.material] != nil {
                    continue
                }
                let a = metal(line.start), b = metal(line.end), axis = b-a
                let length = simd_length(axis)
                guard length.isFinite else { continue }
                var color: SIMD4<Float>
                switch line.kind {
                case .rope:
                    color = line.rope?.material.hasPrefix("cable/cable") == true
                        ? .init(0.25,0.26,0.27,1) : .init(0.93,0.67,0.36,1)
                    if let tint = line.rope?.color {
                        color *= SIMD4<Float>(Float(tint.red),Float(tint.green),Float(tint.blue),Float(tint.alpha)) / 255
                    }
                case .beam: color = .init(0.10,0.64,1,1)
                case .weld: color = .init(1,0.56,0.17,1)
                case .axis: color = .init(0.38,0.95,0.66,1)
                case .slider: color = .init(0.25,0.76,1,1)
                case .socket: color = .init(0.81,0.46,1,1)
                case .tracer: color = .init(1,0.84,0.61,0.52)
                case .projectile: color = .init(0.94,0.67,0.22,1)
                case .explosion: color = .init(1,0.37,0.04,1)
                case .tripwire: color = .init(1,0.08,0.05,1)
                case .spore: color = .init(0.73,1,0.22,1)
                }
                let radius: Float
                switch line.kind {
                case .beam: radius = 1.2
                case .tracer: radius = 0.12
                case .rope: radius = (line.rope?.width ?? 0.88) * 0.5
                case .projectile: radius = 1.25
                case .explosion: radius = 0.8
                default: radius = 0.22
                }
                var transported: V?
                func span(_ from: V, _ to: V) {
                    let delta = to-from
                    let distance = simd_length(delta)
                    guard distance.isFinite, distance > 0.001 else { return }
                    bindSandbox(encoder,eye:eye,color:color,length:line.kind == .rope ? distance : 0)
                    let dir = delta/distance
                    let reference = abs(dir.y) > 0.95 ? V(0,0,1) : V(0,1,0)
                    var side = simd_cross(dir,beam ? eye-from : reference)
                    if let previous = transported { side = previous - dir * simd_dot(dir, previous) }
                    if simd_length_squared(side) < 1e-8 { side = simd_cross(dir,reference) }
                    side = simd_normalize(side)
                    let normal = simd_cross(side,dir)
                    let model = transform(from,side*radius,delta,normal*radius)
                    sandboxMeshes[beam ? .ribbon : .cable]?.draw(model,encoder:encoder)
                    // Carry the three-strand braid's terminal phase across
                    // bends instead of restarting the pattern at every node.
                    if line.kind == .rope {
                        let turn = -distance * 4.9 / 3
                        transported = side * cos(turn) + normal * sin(turn)
                    }
                }
                var start = a
                if let rope = line.rope {
                    for p in rope.interior {
                        let end = metal(p)
                        span(start, end)
                        start = end
                    }
                }
                span(start, b)
                // Attachment spheres belong to physical constraints. In a
                // first person shot the near pin would cover the muzzle.
                if line.kind == .tracer || line.kind == .beam { continue }
                bindSandbox(encoder,eye:eye,color:color)
                // Keep coincident joint anchors visible even for a zero-length link.
                let r: Float = beam ? 0.7 : 0.95
                func pin(_ p: V) {
                    let model = transform(p,V(r,0,0),V(0,r,0),V(0,0,r))
                    sandboxMeshes[.pin]?.draw(model,encoder:encoder)
                }
                if !beam && length > 0.001 { pin(a) }
                pin(b)
            }
        }

        // The same vertex deformation has to run for depth, lighting, glow and shadows.
        private func bindStudioWarp(_ pose: SourceStudioRigPose, _ material: SourceStudioRig.Material,
                                    _ encoder: MTLRenderCommandEncoder) {
            let origin = pose.origin
            var warp = SIMD4<Float>(-origin.y,origin.z,-origin.x,material.effects.warpParameter ?? 1)
            encoder.setVertexBytes(&warp,length:MemoryLayout<SIMD4<Float>>.stride,index:3)
        }

        private func bindPropWarp(_ range: GModMetalDynamicEntityDrawRange,
                                  _ transform: inout DynamicEntityTransformUniforms,
                                  _ encoder: MTLRenderCommandEncoder) {
            // Pack the displacement weight into the unused fourth axis component.
            let t = 1 - (range.studioSurface?.effects.warpParameter ?? 1)
            guard transform.metalXAxis.w != t else { return }
            transform.metalXAxis.w = t
            encoder.setVertexBytes(&transform,length:MemoryLayout<DynamicEntityTransformUniforms>.stride,index:2)
        }

        private func drawDynamics(
            device: MTLDevice, pipelines: DynamicEntityRenderPipelines, eye: SIMD3<Float>,
            opaque: MTLDepthStencilState, translucent: MTLDepthStencilState, encoder: MTLRenderCommandEncoder,
            excludeCopies: Bool = false, refractionSource: StudioInput? = nil
        ) {
            let poses = activeDynamics.studio
            studioCubes.removeAll { cube in
                !poses.contains { pose in
                    pose.reflection == cube.sample || (cube.sample != nil && pose.model.materials.contains {
                        $0.effects.environmentProbe == cube.sample
                    })
                }
            }
            if !rigMeshes.isEmpty {
                rigMeshes = rigMeshes.filter { item in poses.contains { $0.model === item.value.model } }
            }
            guard !poses.isEmpty else { return }
            encoder.setCullMode(.none)
            for blended in [false,true] {
                encoder.setDepthStencilState(blended ? translucent : opaque)
                for pose in poses {
                    let model = pose.model
                    func visible(_ m: SourceStudioRig.Material) -> Bool {
                        let copy = m.projection != nil || m.effects.cloak?.needsFrameCopy == true
                        return m.effects.cloak?.hidden != true && m.translucent == blended && copy == (refractionSource != nil)
                    }
                    guard model.materials.contains(where:visible) else { continue }
                    let key = ObjectIdentifier(model)
                    if rigMeshes[key] == nil { rigMeshes[key] = RigResource(device: device, model: model) }
                    guard let resource = rigMeshes[key] else { continue }
                    if (excludeCopies || refractionSource?.excludesFrameCopies == true) &&
                        (resource.textures.contains(where: { $0.projection?.effect.requestsFrameCopy == true }) ||
                         model.materials.contains(where: { $0.effects.cloak?.needsFrameCopy == true })) { continue }
                    encoder.setVertexBuffer(resource.vertices, offset: 0, index: 0)
                    guard bindRig(pose, encoder: encoder) else { continue }
                    for (i,m) in model.materials.enumerated() where visible(m) {
                        bindStudioWarp(pose,m,encoder)
                        let sample = m.effects.environmentProbe ?? pose.reflection
                        if !studioCubes.contains(where: { $0.sample == sample }),
                           let cube = StudioCubeTexture(device: device, sample: sample) {
                            studioCubes.append(cube)
                        }
                        guard let cube = studioCubes.first(where: { $0.sample == sample }) else { continue }
                        encoder.setFragmentTexture(cube.texture, index: 4)
                        let t = resource.textures[i]
                        let time = activeWorldScene?.sourceFixedTime ?? 0
                        if let refractionSource, let shaders = rigRefraction, let projection = t.projection {
                            let base = t.base.frame(at:time)
                            let resident = projection.bind(to:encoder, fallback:base, time:time)
                            let blend: GModMetalDynamicEntityBlendMode = m.effects.additive
                                ? .additive : (blended ? .sourceAlpha : .opaque)
                            encodeProjectedMaterial(effect:projection.effect,effects:m.effects,
                                environment:m.environmentTint,shaders:shaders,resident:resident,
                                background:refractionSource,base:base,foreground:false,blend:blend,
                                eye:eye,color:.init(repeating:1),encoder:encoder,depth:opaque,noWrite:translucent,
                                indices:resource.indices,first:m.firstIndex,count:m.count)
                            continue
                        }
                        let basePipeline = m.effects.additive ? pipelines.studioAdditive :
                            (blended ? pipelines.studioAlpha : pipelines.studioOpaque)
                        let surfacePipeline = pipelines.rigModulate.state(m.effects.modulationBlend, fallback: basePipeline)
                        encoder.setRenderPipelineState(surfacePipeline)
                        encoder.setFragmentTexture(t.emission, index: 5)
                        encoder.setFragmentTexture(t.detail.frame(at:time), index: 6)
                        encoder.setFragmentTexture(t.lightWarp, index: 7)
                        encoder.setFragmentTexture(t.phongWarp, index: 16)
                        encoder.setFragmentTexture(t.base.frame(at:time), index: 0)
                        encoder.setFragmentTexture(t.normal.frame(at:time), index: 1)
                        encoder.setFragmentTexture(t.exponent, index: 2)
                        encoder.setFragmentTexture(t.mask.frame(at:time), index: 3)
                        var a = DynamicEntityAppearanceUniforms(displayRGBAndAlpha: SIMD4<Float>(repeating: 1),
                                                               ambient: pose.ambient, litColor: m.halfLambert)
                        var params = StudioParameters(m, eye: eye, time:time)
                        encoder.setFragmentBytes(&a, length: MemoryLayout<DynamicEntityAppearanceUniforms>.stride, index: 2)
                        encoder.setFragmentBytes(&params, length: MemoryLayout<StudioParameters>.stride, index: 3)
                        if let cloak = m.effects.cloak, let refractionSource, let shaders = rigRefraction {
                            drawCloak(cloak,effects:m.effects,hasNormal:m.bump != nil,eye:eye,
                                base:t.base.frame(at:time),background:refractionSource,foreground:false,shaders:shaders,
                                depth:opaque,normalDepth:blended ? translucent : opaque,encoder:encoder,
                                indices:resource.indices,first:m.firstIndex,count:m.count)
                            continue
                        }
                        let writeZ = m.effects.writesModulationDepth
                        if writeZ { encoder.setDepthStencilState(opaque) }
                        encoder.drawIndexedPrimitives(type: .triangle, indexCount: m.count, indexType: .uint32,
                            indexBuffer: resource.indices, indexBufferOffset: m.firstIndex * MemoryLayout<UInt32>.stride)
                        if writeZ { encoder.setDepthStencilState(translucent) }
                        if let layer = m.emissiveLayer {
                            drawEmissive(layer.effect,actor:nil,maps:t.blend,pipeline:pipelines.rigEmissive,
                                restore:basePipeline,depth:blended ? translucent : opaque,encoder:encoder,
                                indices:resource.indices,first:m.firstIndex,count:m.count)
                        }
                    }
                    if refractionSource == nil, !blended, let shadowPipelines, bindShadows(encoder, excluding:studioLayers[StudioInstance(pose)]) {
                        encoder.setRenderPipelineState(shadowPipelines.studioReceiver)
                        for m in model.materials where visible(m) {
                            bindStudioWarp(pose,m,encoder)
                            encoder.drawIndexedPrimitives(type:.triangle,indexCount:m.count,indexType:.uint32,
                                indexBuffer:resource.indices,indexBufferOffset:m.firstIndex * MemoryLayout<UInt32>.stride)
                        }
                        encoder.setDepthStencilState(opaque)
                    }
                }
            }
            encoder.setDepthStencilState(opaque)
        }

        /// Draw the lit model against the destination only after the view has
        /// been copied. The cloak then refracts the scene behind that model.
        private func drawCloak(_ cloak: SourceStudioCloak, effects: SourceStudioEffects,
                               hasNormal: Bool, eye: SIMD3<Float>, base: MTLTexture,
                               background: StudioInput, foreground: Bool, shaders: RefractionPipelines,
                               depth: MTLDepthStencilState, normalDepth: MTLDepthStencilState,
                               encoder: MTLRenderCommandEncoder, indices: MTLBuffer, first: Int, count: Int) {
            func draw() {
                encoder.drawIndexedPrimitives(type:.triangle,indexCount:count,indexType:.uint32,
                    indexBuffer:indices,indexBufferOffset:first * MemoryLayout<UInt32>.stride)
            }
            if cloak.drawsBase {
                encoder.setDepthStencilState(normalDepth)
                draw()
            }
            var constants = GModMetalStudioRefractionPass(cloak:cloak,effects:effects,hasNormal:hasNormal,
                eye:eye,time:activeWorldScene?.sourceFixedTime ?? 0,foreground:foreground,
                region:background.region(for:background.background))
            encoder.setRenderPipelineState(shaders.alpha)
            // Reuse the base depth only if the first draw actually wrote it.
            encoder.setDepthStencilState(cloak.drawsBase && normalDepth === depth ? (shaders.equal ?? depth) : depth)
            encoder.setFragmentBytes(&constants,length:MemoryLayout<GModMetalStudioRefractionPass>.stride,index:4)
            encoder.setFragmentTexture(background.background,index:0)
            encoder.setFragmentTexture(base,index:2)
            draw()
            encoder.setDepthStencilState(normalDepth)
        }

        /// The main HDR target is still attached for writing. Only read
        /// the immutable copy, a distinct Lua render target, or an authored
        /// base texture. The viewmodel pass already has a different destination.
        private func drawStudioRefraction(
            _ range: GModMetalDynamicEntityDrawRange, background: StudioInput,
            foreground: Bool, blend: GModMetalDynamicEntityBlendMode,
            eye: SIMD3<Float>, color: SIMD4<Float>, probe: SourceStudioCube?,
            base: MTLTexture, device: MTLDevice, encoder: MTLRenderCommandEncoder,
            depth: MTLDepthStencilState, noWrite: MTLDepthStencilState,
            indices: MTLBuffer
        ) -> Bool {
            guard let surface = range.studioSurface, let effect = surface.refract,
                  let shaders = foreground ? viewRefraction : modelRefraction,
                  let resident = bindStudioSurface(range, fallback:base, firstPerson:foreground,
                      objectProbe:probe,eye:eye,modulation:.init(repeating:1),alpha:color.w,
                      device:device,encoder:encoder) else { return false }
            encodeProjectedMaterial(effect:effect,effects:surface.effects,environment:surface.environmentTint,
                shaders:shaders,resident:resident,background:background,base:base,foreground:foreground,
                blend:blend,eye:eye,color:color,encoder:encoder,depth:depth,noWrite:noWrite,
                indices:indices,first:range.firstIndex,count:range.indexCount)
            return true
        }

        private func encodeProjectedMaterial(
            effect: GModMetalStudioRefract, effects: SourceStudioEffects, environment: SourceVector3,
            shaders: RefractionPipelines, resident: UInt32, background: StudioInput, base: MTLTexture,
            foreground: Bool, blend: GModMetalDynamicEntityBlendMode, eye: SIMD3<Float>, color: SIMD4<Float>,
            encoder: MTLRenderCommandEncoder, depth: MTLDepthStencilState, noWrite: MTLDepthStencilState,
            indices: MTLBuffer, first: Int, count: Int
        ) {
            // A RenderView can be writing _rt_Camera itself. Both MonitorScreen
            // inputs must observe the completed copy, never a writable attachment.
            func resolve(_ name: String?) -> MTLTexture {
                guard let name, let image = luaRenderer?.colorTarget(named:name),
                      image !== background.destination else { return background.background }
                return image
            }
            let source = effect.usesSceneColor ? resolve(effect.renderTarget) : base
            var slots = resident
            var layerRect = SIMD4<Float>(0,0,1,1)
            if let target = effect.monitorLayerTarget {
                let layer = resolve(target)
                layerRect = background.region(for:layer).sampleRect
                encoder.setFragmentTexture(layer,index:5)
                slots |= 1 << 5
            }
            encoder.setFragmentTexture(source,index:0)
            func block(_ reflection: Bool) -> GModMetalStudioRefractionPass {
                GModMetalStudioRefractionPass(
                    effect:effect,effects:effects,environment:environment,resident:slots,eye:eye,
                    time:activeWorldScene?.sourceFixedTime ?? 0,
                    width:source.width,height:source.height,foreground:foreground,color:color,
                    reflection:reflection,region:background.region(for:source),monitorLayerRect:layerRect,
                    blended:blend != .opaque)
            }
            func draw(_ pipeline: MTLRenderPipelineState, _ state: MTLDepthStencilState, reflection: Bool = false) {
                var constants = block(reflection)
                encoder.setRenderPipelineState(pipeline)
                encoder.setDepthStencilState(state)
                encoder.setFragmentBytes(&constants, length:MemoryLayout<GModMetalStudioRefractionPass>.stride,index:4)
                encoder.drawIndexedPrimitives(type:.triangle,indexCount:count,
                    indexType:.uint32,indexBuffer:indices,indexBufferOffset:first * MemoryLayout<UInt32>.stride)
            }
            draw(shaders.state(blend,effect,alphaTest:effects.alphaTest != nil),effect.writeDepth ? depth : noWrite)
            if effect.isCore || effect.isDX80, environment != .zero {
                draw(shaders.reflection,effect.writeDepth ? (shaders.equal ?? noWrite) : noWrite,reflection:true)
            }
        }

        private struct StudioInput {
            let background: MTLTexture
            let destination: MTLTexture?
            let viewport: MTLViewport
            let view: GModMetalStudioView
            let excludesFrameCopies: Bool

            init(_ source: MTLTexture, destination: MTLTexture? = nil, viewport: MTLViewport? = nil,
                 view: GModMetalStudioView = .main, allowWaterCopies: Bool = false) {
                self.background = source
                self.destination = destination
                self.view = view
                self.viewport = viewport ?? MTLViewport(originX:0,originY:0,
                    width:Double(destination?.width ?? source.width),
                    height:Double(destination?.height ?? source.height),znear:0,zfar:1)
                excludesFrameCopies = view.excludesFrameCopies(allowWaterCopies:allowWaterCopies)
            }

            func region(for image: MTLTexture) -> GModMetalStudioRegion {
                .init(origin:.init(Float(viewport.originX),Float(viewport.originY)),
                      extent:.init(Float(viewport.width),Float(viewport.height)),
                      snapshotSize:image === background ? SIMD2(image.width,image.height) : nil)
            }
        }

        /// Called only after the producing encoder has ended. The copy is consumed
        /// by this view before another plane can overwrite the scratch texture.
        /// No world recursion, Lua hook or simulation step is executed here.
        private func drawRefractiveModels(
            _ result: WorldDrawResult, view: GModMetalStudioView,
            color: MTLTexture, depth: MTLTexture, viewport: MTLViewport?,
            pipelines: DynamicEntityRenderPipelines, opaque: MTLDepthStencilState,
            translucent: MTLDepthStencilState, command: MTLCommandBuffer
        ) -> Bool {
            guard result.drawsDynamicEntities else { return true }
            if (refractionSnapshot?.width ?? 0) < color.width ||
                (refractionSnapshot?.height ?? 0) < color.height ||
                refractionSnapshot?.pixelFormat != color.pixelFormat {
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:color.pixelFormat,
                    width:color.width,height:color.height,mipmapped:false)
                d.storageMode = .private
                d.usage = .shaderRead
                refractionSnapshot = color.device.makeTexture(descriptor:d)
                refractionSnapshot?.label = "Studio refraction source"
            }
            guard let snapshot = refractionSnapshot,
                  let copy = command.makeBlitCommandEncoder() else { return false }
            let origin = MTLOrigin(x:0,y:0,z:0)
            copy.copy(from:color,sourceSlice:0,sourceLevel:0,sourceOrigin:origin,
                sourceSize:MTLSize(width:color.width,height:color.height,depth:1),
                to:snapshot,destinationSlice:0,destinationLevel:0,destinationOrigin:origin)
            copy.endEncoding()
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = color
            pass.colorAttachments[0].loadAction = .load
            pass.colorAttachments[0].storeAction = .store
            pass.depthAttachment.texture = depth
            pass.depthAttachment.loadAction = .load
            pass.depthAttachment.storeAction = view.preserveDepth ? .store : .dontCare
            guard let encoder = command.makeRenderCommandEncoder(descriptor:pass) else { return false }
            defer { encoder.endEncoding() }
            encoder.label = "Studio projected materials (\(view))"
            let input = StudioInput(snapshot,destination:color,viewport:viewport,
                                    view:view,allowWaterCopies:waterFrameCopies)
            encoder.setViewport(input.viewport)
            var uniforms = result.uniforms
            encoder.setVertexBytes(&uniforms,length:MemoryLayout<WorldUniforms>.stride,index:1)
            encoder.setFragmentBytes(&uniforms,length:MemoryLayout<WorldUniforms>.stride,index:1)
            // Cloak can replay the normal lit shader before its own overlay.
            bindFlashlight(encoder,enabled:true)
            if !activeDynamics.studio.isEmpty {
                drawDynamics(device:color.device,pipelines:pipelines,eye:result.eye,opaque:opaque,
                             translucent:translucent,encoder:encoder,refractionSource:input)
            }
            if let models = activeDynamicEntityScene {
                drawDynamicEntities(scene:models,uploadResources:false,recordsDiagnostics:false,
                    device:color.device,eye:result.eye,pipelines:pipelines,opaqueDepthState:opaque,
                    translucentDepthState:translucent,encoder:encoder,refractionSource:input)
            }
            return true
        }

        private func drawDynamicEntities(
            scene: GModMetalDynamicEntityScene,
            uploadResources: Bool,
            recordsDiagnostics: Bool,
            device: MTLDevice,
            eye: SIMD3<Float>,
            pipelines: DynamicEntityRenderPipelines,
            opaqueDepthState: MTLDepthStencilState,
            translucentDepthState: MTLDepthStencilState,
            encoder: MTLRenderCommandEncoder,
            excludeCopies: Bool = false, refractionSource: StudioInput? = nil
        ) {
            let renderableInstances: [(
                instance: GModMetalDynamicEntityInstance,
                blendMode: GModMetalDynamicEntityBlendMode,
                fragmentMode: GModMetalDynamicEntityFragmentMode
            )] = scene.instances.compactMap { instance in
                guard case let .draw(blendMode, fragmentMode) =
                        GModMetalDynamicEntityRenderContract.disposition(
                            for: instance.renderMode
                        ) else {
                    return nil
                }
                return (instance, blendMode, fragmentMode)
            }
            if uploadResources {
                let geometryResourceIDs = Set(
                    renderableInstances.map { $0.instance.resourceID }
                )
                let textureResourceIDs = Set(
                    renderableInstances.compactMap {
                        $0.fragmentMode == .material
                            ? $0.instance.resourceID
                            : nil
                    }
                )
                let geometryUploadLimits =
                    GModMetalStudioGeometryUploadContract.limits(
                        for: geometryResourceIDs
                    )
                var geometryUploadBudget = DynamicEntityUploadBudget(
                    maximumResourceCount:
                        geometryUploadLimits.maximumResourceCount,
                    maximumByteCount: geometryUploadLimits.maximumByteCount
                )
                var textureUploadBudget = DynamicEntityUploadBudget()
                uploadNextDynamicEntityGeometry(
                    scene: scene,
                    referencedResourceIDs: geometryResourceIDs,
                    device: device,
                    uploadBudget: &geometryUploadBudget
                )
                uploadNextDynamicEntityTexture(
                    scene: scene,
                    referencedResourceIDs: textureResourceIDs,
                    device: device,
                    uploadBudget: &textureUploadBudget
                )

            }
            let resources = Dictionary(
                uniqueKeysWithValues: scene.resources.map { ($0.id, $0) }
            )
            if recordsDiagnostics { drawnPropIDs.removeAll(keepingCapacity:true) }
            var rangeDrawCount = 0
            var checkerRangeCount = 0
            encoder.setCullMode(.none)

            // Source places opaque entities before translucent render groups.
            // The supported translucent/additive routes depth-test against the
            // completed opaque world but cannot occlude a later transparent
            // range through a depth write.
            for blendMode in GModMetalDynamicEntityBlendMode.allCases {
                encoder.setDepthStencilState(
                    blendMode == .opaque
                        ? opaqueDepthState
                        : translucentDepthState
                )
                let pipelinePair = pipelines.pair(for: blendMode)
                for item in renderableInstances {
                    let instance = item.instance
                    guard let resource = resources[instance.resourceID],
                          let geometry = cachedDynamicEntityGeometry[
                            instance.resourceID
                          ],
                          GModMetalStudioGeometryCacheContract.canReuseGeometry(
                              cachedID: geometry.resourceID,
                              cachedVertexCount: geometry.vertexCount,
                              cachedIndexCount: geometry.indexCount,
                              publishedID: resource.id,
                              publishedVertexCount: resource.vertices.count,
                              publishedIndexCount: resource.indices.count
                          ) else {
                        continue
                    }

                    if (excludeCopies || refractionSource?.excludesFrameCopies == true) &&
                        resource.drawRanges.contains(where: { $0.studioSurface?.refract?.requestsFrameCopy == true ||
                            $0.studioSurface?.effects.cloak?.needsFrameCopy == true }) { continue }
                    guard resource.drawRanges.contains(where: {
                        item.fragmentMode == .constantColor ? item.blendMode == blendMode :
                            $0.blendMode(for: item.blendMode) == blendMode
                    }) else { continue }

                    // The scene's identity is a complete EHANDLE (entry + serial).
                    // It deliberately remains distinct when an entry is reused.
                    _ = instance.identity.handle.rawValue
                    let transform = instance.metalTransform
                    var transformUniforms = DynamicEntityTransformUniforms(
                        metalXAxis: SIMD4<Float>(transform.metalXAxis, 0),
                        metalYAxis: SIMD4<Float>(transform.metalYAxis, 0),
                        metalZAxis: SIMD4<Float>(transform.metalZAxis, 0),
                        metalTranslation: SIMD4<Float>(
                            transform.metalTranslation,
                            1
                        )
                    )
                    encoder.setVertexBuffer(
                        geometry.vertexBuffer,
                        offset: 0,
                        index: 0
                    )
                    withUnsafeBytes(of: &transformUniforms) { bytes in
                        guard let address = bytes.baseAddress else { return }
                        encoder.setVertexBytes(
                            address,
                            length: bytes.count,
                            index: 2
                        )
                    }
                    var appearanceUniforms = DynamicEntityAppearanceUniforms(
                        displayRGBAndAlpha:
                            GModMetalDynamicEntityRenderContract
                                .displayRGBAndAlpha(
                                    color: instance.colorModulation,
                                    blendMode: item.blendMode
                                ),
                        ambient: instance.ambient
                    )
                    withUnsafeBytes(of: &appearanceUniforms) { bytes in
                        guard let address = bytes.baseAddress else { return }
                        encoder.setFragmentBytes(
                            address,
                            length: bytes.count,
                            index: 2
                        )
                    }
                    // The value survives into the renderer scene, but
                    // unverified time-varying RenderFX is not synthesized.
                    _ = instance.renderFX

                    if item.fragmentMode == .constantColor && refractionSource != nil { continue }
                    if item.fragmentMode == .constantColor {
                        encoder.setRenderPipelineState(
                            pipelines.sourceColorAlpha
                        )
                        encoder.setFragmentTexture(nil, index: 0)
                        encoder.setFragmentSamplerState(nil, index: 0)
                    }
                    var drewInstance = false
                    for range in resource.drawRanges {
                        if item.fragmentMode == .material, range.blendMode(for: item.blendMode) != blendMode { continue }
                        let cloak = item.fragmentMode == .material ? range.studioSurface?.effects.cloak : nil
                        if cloak?.hidden == true { continue }
                        let refractive = item.fragmentMode == .material &&
                            (range.studioSurface?.refract != nil || cloak?.needsFrameCopy == true)
                        if refractive != (refractionSource != nil) { continue }
                        bindPropWarp(range,&transformUniforms,encoder)
                        var drawsChecker = item.fragmentMode == .material
                        if drawsChecker,
                           case let .resolved(_, bitmap) =
                            range.materialResolution,
                           bitmap.alphaRepresentation == .straight {
                            let key = Self.dynamicEntityTextureKey(
                                bitmap: bitmap, isSRGB: range.baseTextureIsSRGB
                            )
                            if let cached = cachedDynamicEntityTextures[key],
                               cached.bitmap == bitmap {
                                let baseTexture = cached.frame(at:activeWorldScene?.sourceFixedTime ?? 0)
                                if let refractionSource, range.studioSurface?.refract != nil {
                                    if drawStudioRefraction(range,background:refractionSource,
                                        foreground:false,blend:blendMode,eye:eye,color:appearanceUniforms.displayRGBAndAlpha,
                                        probe:instance.reflection,base:baseTexture,device:device,encoder:encoder,
                                        depth:opaqueDepthState,noWrite:translucentDepthState,indices:geometry.indexBuffer) {
                                        rangeDrawCount += 1
                                        drewInstance = true
                                    }
                                    continue
                                }
                                encoder.setRenderPipelineState(pipelines.rigidModulate.state(
                                    range.studioSurface?.effects.modulationBlend, fallback: pipelinePair.textured))
                                encoder.setFragmentTexture(baseTexture,index:0)
                                let configuration =
                                    GModMetalWorldSamplerConfiguration(
                                        bitmap: bitmap,
                                        renderLayer: .world
                                    )
                                encoder.setFragmentSamplerState(
                                    samplerStateForWorldTexture(
                                        for: configuration,
                                        device: device
                                    ),
                                    index: 0
                                )
                                var appearance = DynamicEntityAppearanceUniforms(
                                    displayRGBAndAlpha: appearanceUniforms.displayRGBAndAlpha,
                                    ambient: instance.ambient, litColor: range.studioSurface?.halfLambert == true
                                )
                                encoder.setFragmentBytes(&appearance, length: MemoryLayout<DynamicEntityAppearanceUniforms>.stride, index: 2)
                                guard let resident = bindStudioSurface(
                                    range, fallback: baseTexture, firstPerson: false, objectProbe: instance.reflection,
                                    eye: eye, modulation: .init(repeating: 1),
                                    alpha: appearance.displayRGBAndAlpha.w, actor: instance.vortFade, device: device, encoder: encoder
                                ) else { continue }
                                if let cloak, let effects = range.studioSurface?.effects,
                                   let refractionSource, let shaders = modelRefraction {
                                    drawCloak(cloak,effects:effects,hasNormal:resident & 2 != 0,eye:eye,
                                        base:baseTexture,background:refractionSource,foreground:false,shaders:shaders,
                                        depth:opaqueDepthState,normalDepth:blendMode == .opaque ? opaqueDepthState : translucentDepthState,
                                        encoder:encoder,indices:geometry.indexBuffer,first:range.firstIndex,count:range.indexCount)
                                    rangeDrawCount += 1
                                    drewInstance = true
                                    continue
                                }
                                drawsChecker = false
                            }
                        }
                        if drawsChecker {
                            // Missing, failed, unsupported-alpha, and
                            // upload-pending materials remain checkered.
                            encoder.setRenderPipelineState(
                                pipelinePair.missingMaterial
                            )
                            encoder.setFragmentTexture(nil, index: 0)
                            encoder.setFragmentSamplerState(nil, index: 0)
                            checkerRangeCount += 1
                        }
                        let writeZ = !drawsChecker && range.studioSurface?.effects.writesModulationDepth == true
                        if writeZ { encoder.setDepthStencilState(opaqueDepthState) }
                        encoder.drawIndexedPrimitives(
                            type: .triangle,
                            indexCount: range.indexCount,
                            indexType: .uint32,
                            indexBuffer: geometry.indexBuffer,
                            indexBufferOffset:
                                range.firstIndex * MemoryLayout<UInt32>.stride
                        )
                        if writeZ { encoder.setDepthStencilState(translucentDepthState) }
                        if !drawsChecker, item.fragmentMode == .material, let surface = range.studioSurface,
                           let fx = surface.emissiveBlend {
                            drawEmissive(fx,actor:instance.vortFade,maps:blendTextures(surface,foreground:false),
                                pipeline:pipelines.rigidEmissive,restore:pipelinePair.textured,
                                depth:blendMode == .opaque ? opaqueDepthState : translucentDepthState,
                                encoder:encoder,indices:geometry.indexBuffer,first:range.firstIndex,count:range.indexCount)
                        }
                        rangeDrawCount += 1
                        drewInstance = true
                    }
                    if refractionSource == nil && drewInstance && blendMode == .opaque, let shadowPipelines,
                       bindShadows(encoder,excluding:propLayers[instance.identity.handle.rawValue]) {
                        encoder.setRenderPipelineState(shadowPipelines.propReceiver)
                        if resource.drawRanges.contains(where: { $0.studioSurface?.effects.warpParameter != nil ||
                            $0.studioSurface?.effects.cloak != nil }) {
                            for range in resource.drawRanges where range.blendMode(for:item.blendMode) == .opaque &&
                                range.studioSurface?.effects.cloak?.hidden != true &&
                                range.studioSurface?.effects.cloak?.needsFrameCopy != true {
                                bindPropWarp(range,&transformUniforms,encoder)
                                encoder.drawIndexedPrimitives(type:.triangle,indexCount:range.indexCount,indexType:.uint32,
                                    indexBuffer:geometry.indexBuffer,indexBufferOffset:range.firstIndex * MemoryLayout<UInt32>.stride)
                            }
                        } else {
                            encoder.drawIndexedPrimitives(type:.triangle,indexCount:geometry.indexCount,indexType:.uint32,
                                indexBuffer:geometry.indexBuffer,indexBufferOffset:0)
                        }
                        encoder.setDepthStencilState(opaqueDepthState)
                    }
                    if drewInstance && (recordsDiagnostics || refractionSource?.view.countsDraws == true) { drawnPropIDs.insert(instance.identity) }
                }
            }

            if refractionSource?.view.countsDraws == true {
                lastDynamicEntityRangeDrawCount += rangeDrawCount
                lastDynamicEntityCheckerRangeCount += checkerRangeCount
                lastDynamicEntityInstanceDrawCount = drawnPropIDs.count
            } else if recordsDiagnostics {
                lastDynamicEntityInstanceDrawCount = drawnPropIDs.count
                lastDynamicEntityRangeDrawCount = rangeDrawCount
                lastDynamicEntityCheckerRangeCount = checkerRangeCount
            }
        }

        private func uploadNextDynamicEntityGeometry(
            scene: GModMetalDynamicEntityScene,
            referencedResourceIDs: Set<GModMetalDynamicEntityResourceID>,
            device: MTLDevice,
            uploadBudget: inout DynamicEntityUploadBudget
        ) {
            for resource in scene.resources where
                referencedResourceIDs.contains(resource.id) {
                if cachedDynamicEntityGeometry[resource.id] != nil { continue }
                if dynamicEntityGeometryFailures[resource.id] != nil { continue }

                let vertexBytes = resource.vertices.count
                    .multipliedReportingOverflow(
                        by: MemoryLayout<DynamicEntityGPUVertex>.stride
                    )
                let indexBytes = resource.indices.count
                    .multipliedReportingOverflow(
                        by: MemoryLayout<UInt32>.stride
                    )
                let totalBytes = vertexBytes.partialValue
                    .addingReportingOverflow(indexBytes.partialValue)
                guard !vertexBytes.overflow, !indexBytes.overflow,
                      !totalBytes.overflow,
                      totalBytes.partialValue == resource.geometryByteCount,
                      totalBytes.partialValue <=
                        DynamicEntityGPUCachePolicy.maximumGeometryByteCount,
                      cachedDynamicEntityGeometryByteCount <=
                        DynamicEntityGPUCachePolicy.maximumGeometryByteCount -
                            totalBytes.partialValue else {
                    recordDynamicEntityGeometryFailure(
                        resourceID: resource.id,
                        reason: "geometry byte count violates 128 MiB GPU cap"
                    )
                    continue
                }
                guard uploadBudget.reserve(byteCount: totalBytes.partialValue) else {
                    return
                }

                let vertices = resource.vertices
                let vertexBuffer = vertices.withUnsafeBytes { bytes -> MTLBuffer? in
                    guard let address = bytes.baseAddress else { return nil }
                    return device.makeBuffer(
                        bytes: address,
                        length: bytes.count,
                        options: .storageModeShared
                    )
                }
                let indexBuffer = resource.indices.withUnsafeBytes {
                    bytes -> MTLBuffer? in
                    guard let address = bytes.baseAddress else { return nil }
                    return device.makeBuffer(
                        bytes: address,
                        length: bytes.count,
                        options: .storageModeShared
                    )
                }
                guard let vertexBuffer, let indexBuffer else {
                    recordDynamicEntityGeometryFailure(
                        resourceID: resource.id,
                        reason: "Metal resource-local buffer allocation failed"
                    )
                    return
                }
                let label = Self.dynamicEntityResourceLabel(resource.id)
                vertexBuffer.label = "Dynamic prop vertices \(label)"
                indexBuffer.label = "Dynamic prop indices \(label)"
                cachedDynamicEntityGeometry[resource.id] =
                    CachedDynamicEntityGeometry(
                        shadowBounds: .init(resource.vertices),
                        resourceID: resource.id,
                        vertexCount: vertices.count,
                        indexCount: resource.indices.count,
                        byteCount: totalBytes.partialValue,
                        vertexBuffer: vertexBuffer,
                        indexBuffer: indexBuffer
                    )
                cachedDynamicEntityGeometryByteCount += totalBytes.partialValue
            }
        }

        private func uploadNextDynamicEntityTexture(
            scene: GModMetalDynamicEntityScene,
            referencedResourceIDs: Set<GModMetalDynamicEntityResourceID>,
            device: MTLDevice,
            uploadBudget: inout DynamicEntityUploadBudget
        ) {
            var visited = Set<DynamicEntityTextureKey>()
            for resource in scene.resources where
                referencedResourceIDs.contains(resource.id) {
                for (bitmap, isSRGB) in resource.studioUploads {
                    let key = Self.dynamicEntityTextureKey(bitmap: bitmap, isSRGB: isSRGB)
                    guard visited.insert(key).inserted else { continue }
                    if let cached = cachedDynamicEntityTextures[key],
                       cached.bitmap == bitmap {
                        continue
                    }
                    if cachedDynamicEntityTextures[key] != nil {
                        removeCachedDynamicEntityTexture(for: key)
                    }
                    if let failure = dynamicEntityTextureFailures[key],
                       failure.bitmap == bitmap {
                        continue
                    }
                    dynamicEntityTextureFailures.removeValue(forKey: key)

                    guard bitmap.alphaRepresentation == .straight else {
                        recordDynamicEntityTextureFailure(
                            key: key,
                            bitmap: bitmap,
                            reason: "dynamic Source bitmap is not straight-alpha"
                        )
                        continue
                    }
                    let time = activeWorldScene?.sourceFixedTime ?? 0
                    let byteCount = bitmap.frame(at:time).totalByteCount
                    guard byteCount <=
                            DynamicEntityGPUCachePolicy.maximumTextureByteCount else {
                        recordDynamicEntityTextureFailure(
                            key: key,
                            bitmap: bitmap,
                            reason: "dynamic texture exceeds 64 MiB GPU cache cap"
                        )
                        continue
                    }
                    guard uploadBudget.reserve(byteCount: byteCount) else { return }
                    makeRoomForDynamicEntityTexture(byteCount: byteCount)

                    guard let cached = CachedDynamicEntityTexture(
                        bitmap:bitmap, time:time, isSRGB:isSRGB, device:device,
                        label:"Dynamic prop texture \(Self.dynamicEntityResourceLabel(resource.id))"
                    ) else {
                        recordDynamicEntityTextureFailure(
                            key: key, bitmap: bitmap, reason: "Metal dynamic texture allocation failed"
                        )
                        return
                    }
                    cachedDynamicEntityTextures[key] = cached
                    cachedDynamicEntityTextureOrder.append(key)
                    cachedDynamicEntityTextureByteCount += byteCount
                    return
                }
            }
        }

        private func makeRoomForDynamicEntityTexture(byteCount: Int) {
            while !cachedDynamicEntityTextureOrder.isEmpty &&
                (cachedDynamicEntityTextures.count >=
                    DynamicEntityGPUCachePolicy.maximumTextureCount ||
                 cachedDynamicEntityTextureByteCount >
                    DynamicEntityGPUCachePolicy.maximumTextureByteCount -
                        byteCount) {
                removeCachedDynamicEntityTexture(
                    for: cachedDynamicEntityTextureOrder[0]
                )
            }
        }

        private func recordDynamicEntityGeometryFailure(
            resourceID: GModMetalDynamicEntityResourceID,
            reason: String
        ) {
            dynamicEntityGeometryFailures[resourceID] =
                DynamicEntityGeometryFailure(
                    resourceID: resourceID,
                    reason: reason
                )
            dynamicEntitySceneIssue = .geometryUpload(
                resourceID: resourceID,
                reason: reason
            )
        }

        private func recordDynamicEntityTextureFailure(
            key: DynamicEntityTextureKey,
            bitmap: GModMetalSurfaceBitmap,
            reason: String
        ) {
            dynamicEntityTextureFailures[key] = DynamicEntityTextureFailure(
                bitmap: bitmap,
                reason: reason
            )
            dynamicEntitySceneIssue = .textureUpload(key: key, reason: reason)
        }

        private static func dynamicEntityResourceLabel(
            _ id: GModMetalDynamicEntityResourceID
        ) -> String {
            let geometry: String
            switch id.geometryIdentity {
            case .bindPose:
                geometry = "bind"
            case let .animated(sequence, blend, animation, frame, fraction):
                geometry =
                    "seq=\(sequence):blend=\(blend):anim=\(animation):" +
                    "frame=\(frame):fraction=\(fraction.value.bitPattern)"
            }
            return "\(id.normalizedModelPath)#\(id.checksum):" +
                "lod=\(id.lodIndex):body=\(id.bodyValue):" +
                "skin=\(id.skinFamilyIndex):\(geometry)"
        }

        private func worldTexture(
            for bitmap: GModMetalSurfaceBitmap,
            device: MTLDevice,
            uploadBudget: inout WorldUploadBudget,
            isSRGB: Bool = true
        ) -> MTLTexture? {
            let key = Self.worldTextureKey(for: bitmap, isSRGB: isSRGB)
            let image = bitmap.frame(at:activeWorldScene?.sourceFixedTime ?? 0)
            let byteCount = image.totalByteCount
            if let cached = cachedWorldTextures[key], cached.bitmap == bitmap {
                guard cached.frameIdentifier != image.cacheIdentifier,
                      uploadBudget.reserveRefresh(byteCount) else { return cached.texture }
            } else if !uploadBudget.reserve(byteCount:byteCount) { return nil }
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: isSRGB ? .rgba8Unorm_srgb : .rgba8Unorm,
                width: bitmap.width,
                height: bitmap.height,
                mipmapped: bitmap.mipLevels.count > 1
            )
            descriptor.mipmapLevelCount = bitmap.mipLevels.count
            descriptor.usage = .shaderRead
            descriptor.storageMode = .shared
            guard let texture = device.makeTexture(descriptor: descriptor) else {
                worldTextureUploadFailureReason = .textureUploadFailed(
                    resourceIdentifier: bitmap.resourceIdentifier,
                    byteCount: byteCount,
                    detail: "MTLDevice.makeTexture returned nil"
                )
                return nil
            }
            for (level, mip) in image.mipLevels.enumerated() {
                mip.premultipliedRGBA8.withUnsafeBytes { bytes in
                    guard let base = bytes.baseAddress else { return }
                    texture.replace(
                        region: MTLRegionMake2D(0, 0, mip.width, mip.height),
                        mipmapLevel: level,
                        withBytes: base,
                        bytesPerRow: mip.width * 4
                    )
                }
            }
            cachedWorldTextures[key] = CachedSurfaceTexture(
                bitmap: bitmap,
                texture: texture, frameIdentifier: image.cacheIdentifier
            )
            return texture
        }

        private func pruneCachedWorldTextures(
            for scene: GModMetalWorldScene
        ) {
            // Camera-only snapshots share the same immutable arrays. Recheck
            // membership on any new upload or resource change, including
            // animated material frames and streamed sky layers.
            if let prior = activeWorldScene,
               cachedWorldTextures.count == lastPrunedTextureCount,
               scene.materialRanges == prior.materialRanges,
               scene.sunSprites == prior.sunSprites,
               scene.skyPaint?.starTexture == prior.skyPaint?.starTexture {
                return
            }
            let staleKeys = GModMetalWorldTextureCacheContract.staleKeys(
                cachedKeys: Set(cachedWorldTextures.keys),
                for: scene
            )
            for key in staleKeys {
                cachedWorldTextures.removeValue(forKey: key)
            }
            lastPrunedTextureCount = cachedWorldTextures.count
        }

        private static func worldTextureKey(
            for bitmap: GModMetalSurfaceBitmap,
            isSRGB: Bool
        ) -> String {
            GModMetalWorldTextureCacheContract.key(
                for: bitmap,
                isSRGB: isSRGB
            )
        }

        private func samplerStateForWorldTexture(
            for configuration: GModMetalWorldSamplerConfiguration,
            device: MTLDevice
        ) -> MTLSamplerState? {
            if let cached = worldSamplerStates[configuration] {
                return cached
            }
            let descriptor = MTLSamplerDescriptor()
            descriptor.minFilter = configuration.minFilter == .nearest
                ? .nearest
                : .linear
            descriptor.magFilter = configuration.magFilter == .nearest
                ? .nearest
                : .linear
            switch configuration.mipFilter {
            case .notMipmapped: descriptor.mipFilter = .notMipmapped
            case .nearest: descriptor.mipFilter = .nearest
            case .linear: descriptor.mipFilter = .linear
            }
            descriptor.sAddressMode = configuration.sAddressMode == .clampToEdge
                ? .clampToEdge
                : .repeat
            descriptor.tAddressMode = configuration.tAddressMode == .clampToEdge
                ? .clampToEdge
                : .repeat
            descriptor.maxAnisotropy = configuration.maximumAnisotropy
            guard let sampler = device.makeSamplerState(descriptor: descriptor)
            else { return nil }
            worldSamplerStates[configuration] = sampler
            return sampler
        }

        /// Binds the optional secondary Source material textures without
        /// inventing pixels when an authored VTF is absent or still waiting
        /// for the bounded upload lane. Declared Metal resources always get a
        /// valid fallback binding; feature bits decide whether they contribute.
        private func bindWorldTerrainMaterial(
            range: GModMetalWorldMaterialRange,
            fallbackTexture: MTLTexture,
            device: MTLDevice,
            uploadBudget: inout WorldUploadBudget,
            defaultSampler: MTLSamplerState,
            encoder: MTLRenderCommandEncoder
        ) {
            var base2Texture = fallbackTexture
            var detailTexture = fallbackTexture
            var blendTexture = fallbackTexture
            var base2Sampler = defaultSampler
            var detailSampler = defaultSampler
            var blendSampler = defaultSampler
            var hasBase2 = false
            var hasDetail = false
            var hasBlendModulate = false

            let pbrMaps = range.terrainMaterial?.pbr
            if let bitmap = pbrMaps?.emission?.bitmap ?? range.terrainMaterial?.vertexTransition?.baseTexture2Bitmap,
               let texture = worldTexture(
                    for: bitmap,
                    device: device,
                    uploadBudget: &uploadBudget
               ) {
                base2Texture = texture
                hasBase2 = true
                let configuration = GModMetalWorldSamplerConfiguration(
                    bitmap: bitmap,
                    renderLayer: range.renderLayer,
                    usage: range.textureUsage
                )
                base2Sampler = samplerStateForWorldTexture(
                    for: configuration,
                    device: device
                ) ?? defaultSampler
            }
            if let bitmap = pbrMaps?.specular?.bitmap ?? range.terrainMaterial?.detail?.bitmap,
               let texture = worldTexture(
                    for: bitmap,
                    device: device,
                    uploadBudget: &uploadBudget,
                    isSRGB: pbrMaps != nil || range.terrainMaterial?.detail?.samplesAsSRGB == true
               ) {
                detailTexture = texture
                hasDetail = true
                let configuration = GModMetalWorldSamplerConfiguration(
                    bitmap: bitmap,
                    renderLayer: range.renderLayer,
                    usage: range.textureUsage
                )
                detailSampler = samplerStateForWorldTexture(
                    for: configuration,
                    device: device
                ) ?? defaultSampler
            }
            if hasBase2,
               let bitmap = range.terrainMaterial?.vertexTransition?
                .blendModulateBitmap,
               let texture = worldTexture(
                    for: bitmap,
                    device: device,
                    uploadBudget: &uploadBudget,
                    isSRGB: false
               ) {
                blendTexture = texture
                hasBlendModulate = true
                let configuration = GModMetalWorldSamplerConfiguration(
                    bitmap: bitmap,
                    renderLayer: range.renderLayer,
                    usage: range.textureUsage
                )
                blendSampler = samplerStateForWorldTexture(
                    for: configuration,
                    device: device
                ) ?? defaultSampler
            }

            let layer = range.terrainMaterial
            let emission = layer?.lighting?.selfIllumTint
            func bindNormal(_ value: GModMetalWorldMaterialResolution?, _ index: Int) -> Float {
                var texture = fallbackTexture
                var sampler = defaultSampler
                var loaded: Float = 0
                if let bitmap = value?.bitmap,
                   let normal = worldTexture(for:bitmap,device:device,uploadBudget:&uploadBudget,isSRGB:false) {
                    texture = normal
                    let configuration = GModMetalWorldSamplerConfiguration(bitmap:bitmap,
                        renderLayer:range.renderLayer,usage:range.textureUsage)
                    sampler = samplerStateForWorldTexture(for:configuration,device:device) ?? defaultSampler
                    loaded = 1
                }
                encoder.setFragmentTexture(texture,index:index)
                encoder.setFragmentSamplerState(sampler,index:index)
                return loaded
            }
            // DX9 has mutually exclusive DETAILTEXTURE, BUMPMASK and
            // WARPLIGHTING combos. Reuse the detail binding for the latter two.
            var special: Float = 0
            if !hasDetail, let bitmap = layer?.bumpMaskOrWarp?.bitmap,
               let texture = worldTexture(for:bitmap,device:device,uploadBudget:&uploadBudget,isSRGB:false) {
                detailTexture = texture
                special = layer?.lighting?.bumpMask == nil ? 2 : 1
                let configuration = GModMetalWorldSamplerConfiguration(bitmap:bitmap,
                    renderLayer:range.renderLayer,usage:range.textureUsage)
                detailSampler = samplerStateForWorldTexture(for:configuration,device:device) ?? defaultSampler
            }
            let bump = bindNormal(layer?.bump,5)
            // ENVMAPMASK and BUMPMAP2 are mutually exclusive in the DX9 shader.
            let aux = bindNormal(pbrMaps?.mrao ?? layer?.bump2 ?? layer?.mask,6)
            let bump2: Float = layer?.bump2 != nil ? aux : 0
            let cube = worldCubeTexture(layer?.probe, device:device)
            encoder.setFragmentTexture(cube?.texture ?? emptyWorldCube?.texture,index:7)
            let uv = layer?.coordinates(at: activeWorldScene?.sourceFixedTime ?? 0)
            let detailTransform = uv?.detail ?? .identity
            let blendTransform = uv?.blend ?? .identity
            var uniforms = WorldTerrainUniforms(
                // UV transforms consume xyz. Keep the projected detail mode
                // independent of the baked pass's automatic SSBump override.
                detailRow0: SIMD4<Float>(detailTransform.row0, Float(layer?.detail?.flashlightBlendMode ?? 0)),
                detailRow1: SIMD4<Float>(detailTransform.row1, layer?.detail?.flashlightScale ?? 1),
                blendMaskRow0: SIMD4<Float>(blendTransform.row0, 0),
                blendMaskRow1: SIMD4<Float>(blendTransform.row1, 0),
                controls: SIMD4<Float>(
                    range.terrainMaterial?.detail?.blendFactor ?? 0,
                    Float(range.terrainMaterial?.detail?.blendMode ?? 0),
                    hasDetail && pbrMaps == nil ? 1 : 0,
                    hasBase2 && pbrMaps == nil ? 1 : 0
                ),
                flags: SIMD4<Float>(
                    hasBlendModulate ? (layer?.lighting?.maskedBlending == true ? 2 : 1) : 0,
                    range.textureUsage == .displacementTerrain ? 1 : 0,
                    layer?.lighting?.alphaTest ?? -1, layer?.lighting?.unlit == true ? 1 : 0
                ),
                bump: .init(layer?.lighting?.diffuseBump == false ? bump*2 : bump,bump2,
                            layer?.lighting?.selfShadowed == true ? 1 : 0,
                            layer?.lighting?.noFog == true ? 1 : 0),
                emission: .init(emission?.x ?? 0,emission?.y ?? 0,emission?.z ?? 0,emission == nil ? 0 : 1)
            )
            if let uv, let fx = layer?.lighting {
                uniforms.modulation = fx.modulation
                uniforms.alphaOptions = .init(fx.usesTextureAlpha ? 1 : 0, fx.additive ? 1 : 0,
                                              fx.maskedBlending ? 1 : 0, Float(fx.layerShader.rawValue))
                uniforms.outlineLimits = fx.outlineLimits
                uniforms.outlineColor = fx.outlineColor
                uniforms.edge = fx.edge
                uniforms.detailTint = .init(fx.detailTint,layer?.translucent == true ? 1 : 0)
                uniforms.base0 = .init(uv.base.row0,0)
                uniforms.base1 = .init(uv.base.row1,0)
                uniforms.second0 = .init(uv.second.row0,0)
                uniforms.second1 = .init(uv.second.row1,0)
                uniforms.normal0 = .init(uv.normal.row0,0)
                uniforms.normal1 = .init(uv.normal.row1,0)
                uniforms.aux0 = .init(uv.aux.row0,0)
                uniforms.aux1 = .init(uv.aux.row1,0)
                uniforms.mapping = .init(fx.seamlessScale,fx.noEnvBase ? 0 : 1,fx.noEnvSecond ? 0 : 1,special)
                var mask: Float = fx.normalAlphaMask ? 1 : (fx.baseAlphaMask ? 2 : (fx.mask != nil ? 3 : 0))
                // BUMPMASK supplies its own alpha. With NORMALMAPALPHAENVMAPMASK
                // the shader multiplies it by the first bump's alpha as well.
                if special == 1 && bump2 != 0 { mask = fx.normalAlphaMask ? 4 : 1 }
                if cube != nil && (mask != 3 || aux != 0) && (mask != 1 || bump != 0) {
                    uniforms.envTint = .init(fx.envTint.x,fx.envTint.y,fx.envTint.z,1)
                    uniforms.envParams = .init(fx.contrast,fx.saturation,fx.fresnel,mask)
                }
                if fx.layerShader == .shatteredGlass {
                    uniforms.mapping.y = fx.unlitFactor
                    uniforms.mapping.z = fx.baseAlphaMask ? 1 : 0
                    if cube != nil && fx.mask != nil && aux > 0 {
                        uniforms.envParams.w = fx.baseAlphaMask ? 5 : 3
                    }
                }
                if let pbr = fx.pbr {
                    // PBR skips the generic layer/outline code. Keep controls
                    // zero for the shadow pass and reuse the spare registers.
                    uniforms.mapping = .init(0,0,0,3)
                    uniforms.envParams = .init(bump > 0 ? pbr.parallaxDepth : 0,pbr.parallaxCenter,
                                               pbr.useEnvironmentAmbient ? 1 : 0,cube == nil ? 0 : 1)
                    uniforms.outlineColor = .init(aux,hasBase2 ? 1 : 0,hasDetail ? 1 : 0,0)
                }
            }
            withUnsafeBytes(of: &uniforms) { bytes in
                guard let address = bytes.baseAddress else { return }
                encoder.setFragmentBytes(
                    address,
                    length: bytes.count,
                    index: 2
                )
            }
            encoder.setFragmentTexture(base2Texture, index: 2)
            encoder.setFragmentTexture(detailTexture, index: 3)
            encoder.setFragmentTexture(blendTexture, index: 4)
            encoder.setFragmentSamplerState(base2Sampler, index: 2)
            encoder.setFragmentSamplerState(detailSampler, index: 3)
            encoder.setFragmentSamplerState(blendSampler, index: 4)
        }

        private func drawSurface(
            scene: GModMetalSurfaceScene,
            device: MTLDevice,
            solidPipeline: MTLRenderPipelineState,
            texturedPipeline: MTLRenderPipelineState,
            depthState: MTLDepthStencilState,
            samplers: [GModMetalSurfaceSamplerConfiguration: MTLSamplerState],
            encoder: MTLRenderCommandEncoder
        ) -> Int {
            var viewport = SIMD2<Float>(
                Float(scene.viewportWidth),
                Float(scene.viewportHeight)
            )
            guard viewport.x.isFinite, viewport.y.isFinite,
                  viewport.x > 0, viewport.y > 0
            else {
                lastSurfaceDroppedDrawCount = 0
                surfaceSceneIssue = "surface viewport cannot be represented by Metal"
                return 0
            }

            surfaceSceneIssue = nil
            encoder.setDepthStencilState(depthState)
            encoder.setCullMode(.none)

            var drawn = 0
            var uploadBudget = SurfaceUploadBudget()
            let drawAdmission = GModMetalSurfaceDrawCommandBudget()
                .admission(for: scene.commands.count)
            lastSurfaceDroppedDrawCount = drawAdmission.droppedCommandCount
            for command in scene.commands.prefix(
                drawAdmission.admittedCommandCount
            ) {
                switch command {
                case let .solidRectangle(rectangle):
                    drawSurfaceQuad(
                        geometry: rectangle.geometry,
                        frame: rectangle.frame,
                        uv: GModMetalSurfaceRect(
                            x: 0,
                            y: 0,
                            width: 1,
                            height: 1
                        ),
                        color: rectangle.color,
                        viewport: &viewport,
                        pipeline: solidPipeline,
                        texture: nil,
                        encoder: encoder
                    )
                    drawn += 1

                case let .texturedRectangle(rectangle):
                    guard let texture = surfaceTexture(
                        for: rectangle.bitmap,
                        device: device,
                        uploadBudget: &uploadBudget
                    ) else { continue }
                    let samplerConfiguration =
                        GModMetalSurfaceSamplerConfiguration.source(
                            minification: rectangle.minificationFilter,
                            magnification: rectangle.magnificationFilter
                        )
                    guard let sampler = samplers[samplerConfiguration] else {
                        surfaceSceneIssue =
                            "surface sampler configuration was not prepared: " +
                            "\(samplerConfiguration)"
                        continue
                    }
                    encoder.setFragmentSamplerState(sampler, index: 0)
                    drawSurfaceQuad(
                        geometry: rectangle.geometry,
                        frame: rectangle.frame,
                        uv: rectangle.uv,
                        color: rectangle.color,
                        viewport: &viewport,
                        pipeline: texturedPipeline,
                        texture: texture,
                        encoder: encoder
                    )
                    drawn += 1

                case let .text(text):
                    guard let texture = surfaceTexture(
                        for: text.glyphBitmap,
                        device: device,
                        uploadBudget: &uploadBudget
                    ) else { continue }
                    let samplerConfiguration =
                        GModMetalSurfaceSamplerConfiguration.source(
                            minification: nil,
                            magnification: nil
                        )
                    guard let sampler = samplers[samplerConfiguration] else {
                        surfaceSceneIssue =
                            "default surface sampler configuration was not prepared"
                        continue
                    }
                    encoder.setFragmentSamplerState(sampler, index: 0)
                    drawSurfaceQuad(
                        frame: text.frame,
                        uv: text.uv,
                        color: text.color,
                        viewport: &viewport,
                        pipeline: texturedPipeline,
                        texture: texture,
                        encoder: encoder
                    )
                    drawn += 1
                }
            }
            var issues: [String] = []
            if let surfaceSceneIssue { issues.append(surfaceSceneIssue) }
            if drawAdmission.droppedCommandCount > 0 {
                issues.append(
                    "dropped \(drawAdmission.droppedCommandCount) surface " +
                        "draw command(s); render limit is " +
                        "\(GModMetalSurfaceDrawCommandBudget.defaultMaximumCommandCount)"
                )
            }
            if uploadBudget.deferredTextureCount > 0 {
                issues.append(
                    "deferred \(uploadBudget.deferredTextureCount) new surface " +
                    "texture upload(s); per-frame budget is " +
                    "\(SurfaceUploadBudget.maximumTextureCount) textures / " +
                    "\(SurfaceUploadBudget.maximumByteCount) bytes"
                )
            }
            surfaceSceneIssue = issues.isEmpty
                ? nil
                : issues.joined(separator: "; ")
            return drawn
        }

        private func drawSurfaceQuad(
            geometry: SourceVGUIGeometry? = nil,
            frame: GModMetalSurfaceRect,
            uv: GModMetalSurfaceRect,
            color: GModMetalSurfaceColor,
            viewport: inout SIMD2<Float>,
            pipeline: MTLRenderPipelineState,
            texture: MTLTexture?,
            encoder: MTLRenderCommandEncoder
        ) {
            let x0 = frame.x
            let y0 = frame.y
            let x1 = frame.x + frame.width
            let y1 = frame.y + frame.height
            let u0 = uv.x
            let v0 = uv.y
            let u1 = uv.x + uv.width
            let v1 = uv.y + uv.height
            let tint = SIMD4<Float>(
                color.red,
                color.green,
                color.blue,
                color.alpha
            )
            encoder.setRenderPipelineState(pipeline)
            withUnsafeBytes(of: &viewport) { bytes in
                guard let address = bytes.baseAddress else { return }
                encoder.setVertexBytes(
                    address,
                    length: bytes.count,
                    index: 1
                )
            }
            encoder.setFragmentTexture(texture, index: 0)
            if let geometry {
                // 120 vertices fit in Metal's inline buffer limit and
                // always end at a complete triangle or line.
                for start in stride(from:0,to:geometry.vertices.count,by:120) {
                    let batch = geometry.vertices[start..<min(start+120,geometry.vertices.count)].map {
                        SurfaceGPUVertex(position:.init($0.x,$0.y),uv:.init($0.z,$0.w),color:tint)
                    }
                    batch.withUnsafeBytes { bytes in
                        guard let pointer = bytes.baseAddress else { return }
                        encoder.setVertexBytes(pointer,length:bytes.count,index:0)
                    }
                    encoder.drawPrimitives(type:geometry.lines ? .line : .triangle,vertexStart:0,vertexCount:batch.count)
                }
                return
            }
            let vertices = [
                SurfaceGPUVertex(
                    position: SIMD2<Float>(x0, y0),
                    uv: SIMD2<Float>(u0, v0),
                    color: tint
                ),
                SurfaceGPUVertex(
                    position: SIMD2<Float>(x1, y0),
                    uv: SIMD2<Float>(u1, v0),
                    color: tint
                ),
                SurfaceGPUVertex(
                    position: SIMD2<Float>(x0, y1),
                    uv: SIMD2<Float>(u0, v1),
                    color: tint
                ),
                SurfaceGPUVertex(
                    position: SIMD2<Float>(x1, y1),
                    uv: SIMD2<Float>(u1, v1),
                    color: tint
                )
            ]

            vertices.withUnsafeBytes { bytes in
                guard let address = bytes.baseAddress else { return }
                encoder.setVertexBytes(
                    address,
                    length: bytes.count,
                    index: 0
                )
            }
            encoder.drawPrimitives(
                type: .triangleStrip,
                vertexStart: 0,
                vertexCount: vertices.count
            )
        }

        private func surfaceTexture(
            for source: GModMetalSurfaceBitmap,
            device: MTLDevice,
            uploadBudget: inout SurfaceUploadBudget
        ) -> MTLTexture? {
            let bitmap = source.frame(at:activeWorldScene?.sourceFixedTime ?? 0)
            if let cached = cachedSurfaceTextures[bitmap.cacheIdentifier],
               cached.bitmap == bitmap {
                touchCachedSurfaceTexture(bitmap.cacheIdentifier)
                return cached.texture
            }

            let byteCount = bitmap.totalByteCount
            guard byteCount <= SurfaceUploadBudget.maximumSingleTextureByteCount
            else {
                surfaceSceneIssue =
                    "surface texture exceeds the upload limit: " +
                    "\(bitmap.resourceIdentifier) (\(byteCount) bytes)"
                return nil
            }
            guard uploadBudget.reserve(byteCount: byteCount) else {
                return nil
            }

            prepareSurfaceTextureCacheInsertion(
                key: bitmap.cacheIdentifier,
                byteCount: byteCount
            )

            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba8Unorm,
                width: bitmap.width,
                height: bitmap.height,
                mipmapped: false
            )
            descriptor.mipmapLevelCount =
                GModMetalSurfaceTextureUploadContract.mipmapLevelCount
            descriptor.storageMode = .shared
            descriptor.usage = [.shaderRead]
            guard let texture = device.makeTexture(descriptor: descriptor) else {
                surfaceSceneIssue =
                    "Metal texture allocation failed for \(bitmap.resourceIdentifier)"
                return nil
            }

            let uploaded = bitmap.premultipliedRGBA8.withUnsafeBytes {
                bytes -> Bool in
                guard let address = bytes.baseAddress else { return false }
                texture.replace(
                    region: MTLRegionMake2D(0, 0, bitmap.width, bitmap.height),
                    mipmapLevel: 0,
                    withBytes: address,
                    bytesPerRow: bitmap.width * 4
                )
                return true
            }
            guard uploaded else {
                surfaceSceneIssue =
                    "Metal texture upload failed for \(bitmap.resourceIdentifier)"
                return nil
            }

            cachedSurfaceTextures[bitmap.cacheIdentifier] = CachedSurfaceTexture(
                bitmap: bitmap,
                texture: texture
            )
            cachedSurfaceTextureOrder.append(bitmap.cacheIdentifier)
            cachedSurfaceTextureByteCount += byteCount
            return texture
        }

        private func clearCachedSurfaceTextures() {
            cachedSurfaceTextures.removeAll(keepingCapacity: true)
            cachedSurfaceTextureOrder.removeAll(keepingCapacity: true)
            cachedSurfaceTextureByteCount = 0
        }

        private func pruneCachedSurfaceTextures(
            retaining retainedKeys: Set<String>
        ) {
            let keysToRemove = cachedSurfaceTextureOrder.filter {
                !retainedKeys.contains($0)
            }
            for key in keysToRemove {
                removeCachedSurfaceTexture(key)
            }
        }

        private func touchCachedSurfaceTexture(_ key: String) {
            cachedSurfaceTextureOrder.removeAll { $0 == key }
            cachedSurfaceTextureOrder.append(key)
        }

        private func removeCachedSurfaceTexture(_ key: String) {
            if let removed = cachedSurfaceTextures.removeValue(forKey: key) {
                cachedSurfaceTextureByteCount -=
                    removed.bitmap.totalByteCount
            }
            cachedSurfaceTextureOrder.removeAll { $0 == key }
            cachedSurfaceTextureByteCount = max(0, cachedSurfaceTextureByteCount)
        }

        private func prepareSurfaceTextureCacheInsertion(
            key: String,
            byteCount: Int
        ) {
            removeCachedSurfaceTexture(key)
            while !cachedSurfaceTextureOrder.isEmpty,
                  cachedSurfaceTextures.count >=
                    SurfaceTextureCachePolicy.maximumTextureCount ||
                  cachedSurfaceTextureByteCount + byteCount >
                    SurfaceTextureCachePolicy.maximumByteCount {
                removeCachedSurfaceTexture(cachedSurfaceTextureOrder[0])
            }
        }

        private static func makeWorldToClip(
            eye: SIMD3<Float>, forward: SIMD3<Float>, up: SIMD3<Float>,
            vertical: Float, aspect: Float, near: Float = 1, far: Float = 65_536
        ) -> simd_float4x4 {
            if let camera = SourceNativeView.fromMetal(eye: eye, forward: forward, up: up,
                    verticalRadians: vertical, aspect: aspect, near: near, far: far) {
                let m = camera.worldToClip.forMetalVertices
                return simd_float4x4(columns: (m.x, m.y, m.z, m.w))
            }
            return simd_mul(makePerspectiveMatrix(verticalFieldOfViewRadians: vertical,
                                aspect: aspect, near: near, far: far),
                            makeViewMatrix(eye: eye, forward: forward, up: up))
        }

        private static func makeViewMatrix(
            eye: SIMD3<Float>,
            forward rawForward: SIMD3<Float>,
            up rawUp: SIMD3<Float>
        ) -> simd_float4x4 {
            let forward = simd_normalize(rawForward)
            let projectedUp = rawUp - forward * simd_dot(rawUp, forward)
            let upSeed = simd_normalize(projectedUp)
            let right = simd_normalize(simd_cross(forward, upSeed))
            let up = simd_cross(right, forward)
            let backward = -forward

            return simd_float4x4(columns: (
                SIMD4<Float>(right.x, up.x, backward.x, 0),
                SIMD4<Float>(right.y, up.y, backward.y, 0),
                SIMD4<Float>(right.z, up.z, backward.z, 0),
                SIMD4<Float>(
                    -simd_dot(right, eye),
                    -simd_dot(up, eye),
                    -simd_dot(backward, eye),
                    1
                )
            ))
        }

        /// Right-handed Metal projection with a [0, 1] depth range.
        private static func makePerspectiveMatrix(
            verticalFieldOfViewRadians fieldOfView: Float,
            aspect: Float,
            near: Float,
            far: Float
        ) -> simd_float4x4 {
            // First-person geometry is already in view space.
            if let camera = SourceNativeView(eye: .zero, forward: .init(1,0,0), up: .init(0,0,1),
                    verticalRadians: fieldOfView, aspect: aspect, near: near, far: far) {
                let m = camera.projection
                return simd_float4x4(columns: (m.x, m.y, m.z, m.w))
            }
            let yScale = 1 / tan(fieldOfView * 0.5)
            let xScale = yScale / Swift.max(aspect, Float.ulpOfOne)
            let zScale = far / (near - far)
            let zTranslation = near * far / (near - far)

            return simd_float4x4(columns: (
                SIMD4<Float>(xScale, 0, 0, 0),
                SIMD4<Float>(0, yScale, 0, 0),
                SIMD4<Float>(0, 0, zScale, -1),
                SIMD4<Float>(0, 0, zTranslation, 0)
            ))
        }

        private func updateStatsIfNeeded() {

            guard
                statsElapsed >= 1.0
            else {
                return
            }

            let fps =
                Double(statsFrames)
                / statsElapsed

            let ticksPerSecond =
                Double(statsTicks)
                / statsElapsed

            let numericStats =
                String(
                    format:
                    """
                    FPS: %.1f
                    Tick/s: %.2f
                    TickCount: %llu
                    CurTime: %.3f
                    Fixed interval: %.3f
                    """,
                    fps,
                    ticksPerSecond,
                    engine.tickCount,
                    engine.curTime,
                    GMEngine.tickInterval
                )

            let rendererStats: String
            if let scene = activeWorldScene,
               let mesh = cachedWorldMesh,
               mesh.identifier == scene.meshIdentifier
            {
                let diagnostics = scene.materialDiagnostics
                let opaqueWorldRangeCount = Swift.max(
                    0,
                    diagnostics.worldMaterialRangeCount -
                        diagnostics.waterMaterialRangeCount
                )
                let missingPreview = diagnostics.unresolvedWorldMaterialNames
                    .prefix(3)
                    .joined(separator: ", ")
                let lightmapDiagnostics = scene.lightmapDiagnostics
                let lightmapSummary: String
                if let atlas = scene.lightmapAtlas,
                   let cachedWorldLightmap,
                   cachedWorldLightmap.identifier == atlas.identifier {
                    lightmapSummary =
                        "lightmap \(lastWorldLightmappedRangeCount)/" +
                        "\(opaqueWorldRangeCount) opaque ranges from " +
                        "\(atlas.width)x\(atlas.height) RGBA16F"
                } else if let worldLightmapIssue {
                    lightmapSummary = "lightmap fallback: \(worldLightmapIssue)"
                } else {
                    lightmapSummary = "lightmap unavailable"
                }
                let visibilitySummary: String
                if let metrics = lastWorldVisibilityMetrics {
                    visibilitySummary =
                        "PVS/frustum \(metrics.visibleIndexCount / 3)/" +
                        "\(metrics.sourceIndexCount / 3) triangles in " +
                        "\(metrics.drawSpanCount) draws"
                } else if lastWorldVisibilityWasFailOpen {
                    visibilitySummary = "PVS/frustum fail-open"
                } else {
                    visibilitySummary = "PVS/frustum unavailable"
                }
                let sourceRevision = SourceNativeRuntime.revision.map { "Source " + $0 + " | " } ?? ""
                rendererStats = sourceRevision +
                    "World: \(scene.meshIdentifier) (\(mesh.indexCount / 3) triangles; " +
                    "\(visibilitySummary); " +
                    "textures \(lastWorldTexturedRangeCount)/" +
                    "\(opaqueWorldRangeCount), " +
                    "missing \(lastWorldMissingMaterialRangeCount), " +
                    "upload pending \(lastWorldPendingTextureRangeCount); " +
                    "\(lightmapSummary), ignored styles " +
                    "\(lightmapDiagnostics.ignoredAdditionalLightStyleFaceCount), " +
                    "ignored bump \(lightmapDiagnostics.ignoredBumpLightFaceCount), " +
                    "clamped channels \(lightmapDiagnostics.clampedChannelCount); " +
                    "sky \(lastSkyboxRenderedFaceCount)/" +
                    "\(diagnostics.skyboxFaceRangeCount), " +
                    "sky missing \(lastSkyboxMissingFaceCount), " +
                    "sky pending \(lastSkyboxPendingFaceCount); " +
                    "3D sky \(lastSky3DTriangles) triangles (props \(lastSkyPropTriangles)); " +
                    "water \(lastWaterRenderedRangeCount)/" +
                    "\(diagnostics.waterMaterialRangeCount), normal " +
                    "\(lastWaterNormalMappedRangeCount), missing " +
                    "\(lastWaterMissingMaterialRangeCount), normal pending " +
                    "\(lastWaterPendingNormalRangeCount), RT " +
                    "\(lastWaterRenderTargetRangeCount), unsupported bump " +
                    "\(diagnostics.unsupportedWaterBumpTextureNames.count))" +
                    (waterRenderTargetIssue.map { "; water RT: \($0)" } ?? "") +
                    (missingPreview.isEmpty ? "" : "; unresolved: \(missingPreview)")
            } else if let worldSceneIssue {
                rendererStats =
                    "World unavailable: \(worldSceneIssue)"
            } else {
                rendererStats =
                    "World loading"
            }

            let dynamicEntityStats: String
            if let scene = activeDynamicEntityScene {
                dynamicEntityStats =
                    "Props: \(lastDynamicEntityInstanceDrawCount)/" +
                    "\(scene.instances.count) instances, " +
                    "\(lastDynamicEntityRangeDrawCount) ranges, " +
                    "checker \(lastDynamicEntityCheckerRangeCount); " +
                    "GPU geometry \(cachedDynamicEntityGeometry.count) / " +
                    "\(cachedDynamicEntityGeometryByteCount) bytes, textures " +
                    "\(cachedDynamicEntityTextures.count)/" +
                    "\(DynamicEntityGPUCachePolicy.maximumTextureCount) / " +
                    "\(cachedDynamicEntityTextureByteCount) bytes" +
                    (dynamicEntitySceneIssue.map { "; issue: \($0)" } ?? "")
            } else if let dynamicEntitySceneIssue {
                dynamicEntityStats = "Props rejected: \(dynamicEntitySceneIssue)"
            } else {
                dynamicEntityStats = "Props: no publication"
            }

            let viewModelStats: String
            if let scene = activeFirstPersonViewModelScene {
                viewModelStats =
                    "ViewModel: \(scene.weaponClassName) " +
                    "\(lastFirstPersonViewModelRangeDrawCount)/" +
                    "\(scene.resource.drawRanges.count) ranges; Source FOV " +
                    "\(scene.sourceFieldOfViewDegrees); textures " +
                    "\(cachedFirstPersonViewModelTextures.count)" +
                    (firstPersonViewModelIssue.map { "; issue: \($0)" } ?? "")
            } else if let firstPersonViewModelIssue {
                viewModelStats =
                    "ViewModel rejected: \(firstPersonViewModelIssue)"
            } else {
                viewModelStats = "ViewModel: none"
            }

            let surfaceStats: String
            if let scene = activeSurfaceScene {
                let diagnostics = scene.diagnostics
                let summary =
                    "UI: \(lastSurfaceDrawCount)/\(diagnostics.resolvedCommandCount) " +
                    "rendered (solid \(diagnostics.solidRectangleCount), " +
                    "PNG \(diagnostics.texturedRectangleCount), " +
                    "text \(diagnostics.textCount)); " +
                    "unresolved \(diagnostics.unresolvedCommands.count); " +
                    "dropped capture " +
                    "\(diagnostics.captureDiagnostics.droppedCommandCount), " +
                    "scene \(diagnostics.droppedSnapshotCommandCount), " +
                    "draw \(lastSurfaceDroppedDrawCount); " +
                    "scene bitmaps \(diagnostics.retainedBitmapCount) / " +
                    "\(diagnostics.retainedBitmapByteCount) bytes; " +
                    "GPU cache \(cachedSurfaceTextures.count) textures / " +
                    "\(cachedSurfaceTextureByteCount) bytes"
                if let surfaceSceneIssue {
                    surfaceStats = summary + "; issue: \(surfaceSceneIssue)"
                } else {
                    surfaceStats = summary
                }
            } else if let surfaceSceneIssue {
                surfaceStats = "UI rejected: \(surfaceSceneIssue)"
            } else {
                surfaceStats = "UI: none"
            }

            publish(
                """
                ARM64 Swift + Metal
                GPU: \(deviceName)
                \(rendererStats)
                \(dynamicEntityStats)
                \(viewModelStats)
                \(surfaceStats)
                \(numericStats)
                """
            )

            statsElapsed = 0
            statsFrames = 0
            statsTicks = 0
        }

        private func publish(
            _ message: String
        ) {

            DispatchQueue.main.async { [statsSink] in
                statsSink.publish(message)
            }
        }

        // MARK: - Metal shader

        // Keep immutable shader code across menu and world view recreation.
        // Encoders, frame resources and pipelines remain bound to their own views.
        private final class ShaderCache: @unchecked Sendable {
            private let lock = NSLock()
            private var cached: MTLLibrary?

            func library(for device: MTLDevice, source: String) throws -> MTLLibrary {
                lock.lock()
                defer { lock.unlock() }
                if let cached, cached.device === device { return cached }
                let library = try device.makeLibrary(source: source, options: nil)
                cached = library
                return library
            }
        }
        private static let shaderCache = ShaderCache()
        private static let shaderSource =
        """
        #include <metal_stdlib>

        using namespace metal;

        """ + GModMetalWorldColorSpaceContract.metalShaderSupport +
        """

        struct PADLuaVertex {
            float4 position;
            float4 uv;
            float4 tint;
        };
        struct PADLuaStyle {
            float4x4 viewProjection;
            float4 flags;   // screen, clip count, fog mode, missing material
            float4 eye;
            float4 modulation;
            float4 fog;
            float4 ranges;  // fog start/end, depth range
            float4 planes[6];
        };
        struct PADLuaVaryings {
            float4 position [[position]];
            float3 source;
            float2 uv;
            float4 tint;
        };
        vertex PADLuaVaryings padLuaVertex(uint id [[vertex_id]],
            const device PADLuaVertex *vertices [[buffer(0)]],
            constant PADLuaStyle &s [[buffer(1)]]) {
            PADLuaVertex v = vertices[id];
            PADLuaVaryings o;
            o.source = v.position.xyz;
            o.position = s.flags.x > 0.0f ? v.position
                : s.viewProjection * float4(-v.position.y, v.position.z, -v.position.x, 1.0f);
            o.position.z = mix(s.ranges.z * o.position.w, s.ranges.w * o.position.w,
                               o.position.z / max(o.position.w, 1.0e-7f));
            o.tint = v.tint * s.modulation;
            o.uv = v.uv.xy;
            return o;
        }
        fragment float4 padLuaFragment(PADLuaVaryings v [[stage_in]],
            constant PADLuaStyle &s [[buffer(1)]], texture2d<float> tex [[texture(0)]]) {
            constexpr sampler wrap(filter::linear, address::repeat);
            constexpr sampler clampEdge(filter::linear, address::clamp_to_edge);
            float4 c = s.flags.x > 0.0f ? tex.sample(clampEdge,v.uv) : tex.sample(wrap,v.uv);
            if (s.flags.w > 0.0f) {
                float2 tile = floor(v.uv * 8.0f);
                c = fmod(abs(tile.x+tile.y),2.0f) > 0.0f ? float4(1,0,1,1) : float4(0,0,0,1);
            }
            c.rgb *= gmodDecodeDisplaySRGB(saturate(v.tint.rgb)) * max(v.tint.rgb, float3(1));
            c.a *= saturate(v.tint.a);
            if (s.flags.x < 0.5f) {
                for (uint i = 0; i < uint(s.flags.y); i++) {
                    if (dot(s.planes[i],float4(v.source,1)) < 0.0f) discard_fragment();
                }
                if (s.flags.z > 0.0f) {
                    float dist = length(v.source - s.eye.xyz);
                    if (s.flags.z > 1.5f) {
                        float lo = min(v.source.z,s.eye.z), hi = max(v.source.z,s.eye.z);
                        dist *= hi <= 0.0f ? 1.0f : saturate(-lo / max(hi-lo, 0.0001f));
                    }
                    float t = saturate((dist - s.ranges.x) / max(s.ranges.y - s.ranges.x,0.001f));
                    c.rgb = mix(c.rgb,gmodDecodeDisplaySRGB(s.fog.rgb),min(t,s.fog.a));
                }
            }
            return c;
        }

        // Rescale attachments in linear light. Use independent input and output
        // textures for each horizontal/vertical pass to avoid feedback hazards.
        kernel void padLuaCopy(texture2d<float> src [[texture(0)]],
                               texture2d<float,access::write> dst [[texture(1)]],
                               constant float4 &region [[buffer(0)]],
                               constant float4 &params [[buffer(1)]],
                               uint2 p [[thread_position_in_grid]]) {
            if (p.x >= dst.get_width() || p.y >= dst.get_height()) return;
            constexpr sampler s(filter::linear, address::clamp_to_edge);
            float2 uv = region.xy + region.zw*(float2(p)+0.5f)/float2(dst.get_width(),dst.get_height());
            float2 stepUV = params.xy / float2(src.get_width(),src.get_height());
            float4 c = src.sample(s,uv,level(0));
            if (any(stepUV != 0.0f)) {
                c = 0.375f*c + 0.25f*(src.sample(s,uv-stepUV,level(0)) + src.sample(s,uv+stepUV,level(0)))
                    + 0.0625f*(src.sample(s,uv-2.0f*stepUV,level(0)) + src.sample(s,uv+2.0f*stepUV,level(0)));
            }
            if (params.z > 0.5f) {
                c.rgb = gmodEncodeLinearSDR(c.rgb);
                if (params.w < 0.5f) c.a = 1;
            }
            dst.write(c,p);
        }
        struct PADLuaDepthResult { float z [[depth(any)]]; };
        struct PADLuaDepthPosition { float4 position [[position]]; };
        vertex PADLuaDepthPosition padLuaDepthVertex(uint id [[vertex_id]]) {
            PADLuaDepthPosition o;
            o.position = float4(id == 1 ? 3.0f : -1.0f, id == 2 ? 3.0f : -1.0f, 0.0f, 1.0f);
            return o;
        }
        fragment PADLuaDepthResult padLuaDepthFragment(float4 pos [[position]],
            depth2d<float,access::read> depth [[texture(0)]]) {
            PADLuaDepthResult o;
            o.z = depth.read(uint2(pos.xy));
            return o;
        }
        kernel void padLuaDepth(depth2d<float,access::read> depth [[texture(0)]],
                                texture2d<float,access::write> dst [[texture(1)]],
                                uint2 p [[thread_position_in_grid]]) {
            if (p.x >= dst.get_width() || p.y >= dst.get_height()) return;
            float value = depth.read(p);
            dst.write(float4(value,value,value,1.0f),p);
        }

        struct WorldVertex
        {
            float4 position;
            float4 normal;
            float2 uv;
            float2 lightmapUV;
            float4 sourceParameters;
        };

        struct PADBrush { float4 x, y, z; };

        struct DynamicEntityVertex
        {
            float4 positionSign;
            float4 normalTangentZ;
            float4 uvTangentXY;
        };

        struct DynamicEntityTransform
        {
            float4 metalXAxis;
            float4 metalYAxis;
            float4 metalZAxis;
            float4 metalTranslation;
        };

        struct DynamicEntityAppearance
        {
            float4 displayRGBAndAlpha;
            float4 positiveX, negativeX, positiveY, negativeY, positiveZ, negativeZ;
            float4 flags;
        };

        struct WorldUniforms
        {
            float4x4 viewProjection;
            float4 lightDirection;
            float4 directLinearRGB;
            float4 ambientLinearRGB;
            float4 clipPlane;
            float4 fogColorAndEnabled;
            float4 fogStartEndDensityRadial;
            float4 fogCameraEye;
            float4 fogCameraForward;
            float4 waterFogSurfaceInverseRangeAndEnabled;
            float4 waterFogCameraEye;
            float4 waterFogCameraForward;
        };

        struct WorldWaterUniforms
        {
            float4 fogColorAndAlpha;
            float4 normalRow0, normalRow1, reflectTint, refractTint;
            float4 sourceAmountsAndViewport;
            float4 cameraEyeAndTargetFlags;
            float4 fogStartEndAboveAndEnabled;
            float4 extraNormalScrollRates;
            float4 cameraForwardAndDistortionEncoding;
            float4 cubeParameters, cubeTint;
        };

        struct WorldTerrainUniforms
        {
            float4 detailRow0;
            float4 detailRow1;
            float4 blendMaskRow0;
            float4 blendMaskRow1;
            float4 controls;
            float4 flags;
            float4 bump;
            float4 emission;
            float4 envTint, envParams, mapping;
            float4 base0, base1, second0, second1, normal0, normal1, aux0, aux1;
            float4 outlineLimits, outlineColor, edge, detailTint;
            float4 modulation, alphaOptions;
        };

        struct WorldSunSpriteUniforms
        {
            float4x4 viewProjection;
            float4 basePosition;
            float4 rightExtent;
            float4 upExtent;
            float4 displayRGBAndOpacity;
            float4 hdrColorScale;
        };

        struct WorldVertexOutput
        {
            float4 position [[position]];
            float3 worldPosition;
            float3 normal;
            float2 uv;
            float2 lightmapUV;
            float displacementAlpha;
            float3 seamlessWeights;
            float3 studioTangent, studioBinormal;
        };

        inline WorldVertexOutput padBrushVertex(constant PADBrush &brush,
            const device WorldVertex *vertices, constant WorldUniforms &uniforms, uint vertexID)
        {
            WorldVertexOutput output;
            WorldVertex sourceVertex = vertices[vertexID];
            float4 point = sourceVertex.position;
            sourceVertex.position.x = dot(brush.x,point);
            sourceVertex.position.y = dot(brush.y,point);
            sourceVertex.position.z = dot(brush.z,point);
            output.position =
                uniforms.viewProjection * sourceVertex.position;
            output.worldPosition = sourceVertex.position.xyz;
            output.normal.x = dot(brush.x.xyz,sourceVertex.normal.xyz);
            output.normal.y = dot(brush.y.xyz,sourceVertex.normal.xyz);
            output.normal.z = dot(brush.z.xyz,sourceVertex.normal.xyz);
            #ifdef PAD_SOURCE_COMMON
            output.seamlessWeights = PADSeamlessWeights(output.normal.zxy);
            #else
            output.seamlessWeights = float3(0.0f);
            #endif
            output.uv = sourceVertex.uv;
            output.lightmapUV = sourceVertex.lightmapUV;
            output.displacementAlpha = sourceVertex.sourceParameters.x;
            output.studioTangent = float3(0.0f);
            output.studioBinormal = float3(0.0f);
            return output;
        }

        vertex WorldVertexOutput worldVertexMain(
            constant PADBrush &brush [[buffer(5)]],
            const device WorldVertex *vertices
                [[buffer(0)]],

            constant WorldUniforms &uniforms
                [[buffer(1)]],

            uint vertexID
                [[vertex_id]]
        )
        {
            return padBrushVertex(brush,vertices,uniforms,vertexID);
        }

        // water_vs11 / watercheap_vs11 / watercheap_vs14 put the *unclamped*
        // distance ramp in a screen-linearly interpolated vertex color.
        inline float padWaterDX8Distance(float dist, float start, float end) {
            float width = end - start;
            return abs(width) > 1.0e-6f ? (dist - start) / width : (dist >= end ? 1.0f : 0.0f);
        }

        vertex WorldVertexOutput worldWaterVertexMain(
            constant PADBrush &brush [[buffer(5)]],
            const device WorldVertex *vertices [[buffer(0)]],
            constant WorldUniforms &uniforms [[buffer(1)]],
            constant WorldWaterUniforms &water [[buffer(2)]],
            uint vertexID [[vertex_id]]
        ) {
            WorldVertexOutput output = padBrushVertex(brush,vertices,uniforms,vertexID);
            // Water has no lightmap. Carry ramp*w and w to cancel the
            // perspective correction of this shared interpolator.
            output.lightmapUV = float2(0.0f,1.0f);
            if (water.refractTint.w > 1.5f && water.cubeParameters.w > 1.5f) {
                float dist = length(water.cameraEyeAndTargetFlags.xyz - output.worldPosition);
                float fade = padWaterDX8Distance(dist,water.cubeParameters.x,water.cubeParameters.y);
                output.lightmapUV = float2(fade,1.0f) * output.position.w;
            }
            return output;
        }

        // common_vs_fxc / skin_vs20 form the handed S,T basis per vertex.
        // Zero VVD tangents on collapsed UVs must interpolate as zero; crossing
        // the interpolated S with N would erase mirrored seams and magnitudes.
        inline float3 padStudioUnit(float3 v) {
            float length2 = dot(v,v);
            return length2 > 1.0e-20f ? v * rsqrt(length2) : float3(0.0f);
        }

        // Core_vs11 interpolates the normalized chord across the triangle.
        // Studio vertices have no lightmap, so reuse the spare varying.
        inline float padLegacyCoreChord(float3 eye, float3 point) {
            float3 origin = eye - float3(-12139.0f,5170.0f,-2688.0f);
            float3 ray = point - eye;
            float axis = dot(ray,ray);
            if (axis <= 1.0e-12f) return 0.0f;
            float3 perpendicular = cross(origin,ray);
            float distance2 = dot(perpendicular,perpendicular) / axis;
            return sqrt(saturate(1.0f - distance2 / (265.0f*265.0f)));
        }

        // vortwarp_vs20_helper: the horizontal cubic has control points (0,1,0,0).
        // The original parameterization uses absolute Source Z (Metal Y).
        inline float3 padVortWarp(float3 p, float3 origin, float inversePhase) {
            if (inversePhase <= 0.0f) return p;
            float t = saturate(p.y / 72.0f);
            float width = 3.0f*t*(1.0f-t)*(1.0f-t);
            float3 target = origin + (p-origin) * float3(width,1,width);
            target.y += 5.0f*(1.0f+sin(p.y));
            float k = inversePhase*inversePhase;
            k *= k;
            return mix(p,target,k*k);
        }

        vertex WorldVertexOutput dynamicEntityVertexMain(
            const device DynamicEntityVertex *vertices
                [[buffer(0)]],

            constant WorldUniforms &uniforms
                [[buffer(1)]],

            constant DynamicEntityTransform &model
                [[buffer(2)]],

            uint vertexID
                [[vertex_id]]
        )
        {
            DynamicEntityVertex sourceVertex = vertices[vertexID];
            float3 worldPosition = model.metalTranslation.xyz
                + model.metalXAxis.xyz * sourceVertex.positionSign.x
                + model.metalYAxis.xyz * sourceVertex.positionSign.y
                + model.metalZAxis.xyz * sourceVertex.positionSign.z;
            worldPosition = padVortWarp(worldPosition,model.metalTranslation.xyz,model.metalXAxis.w);
            float3 worldNormal = normalize(
                model.metalXAxis.xyz * sourceVertex.normalTangentZ.x
                + model.metalYAxis.xyz * sourceVertex.normalTangentZ.y
                + model.metalZAxis.xyz * sourceVertex.normalTangentZ.z
            );
            WorldVertexOutput output;
            output.position = uniforms.viewProjection
                * float4(worldPosition, 1.0);
            output.worldPosition = worldPosition;
            output.normal = worldNormal;
            output.studioTangent = padStudioUnit(
                model.metalXAxis.xyz * sourceVertex.uvTangentXY.z
                + model.metalYAxis.xyz * sourceVertex.uvTangentXY.w
                + model.metalZAxis.xyz * sourceVertex.normalTangentZ.w);
            output.studioBinormal = padStudioUnit(cross(worldNormal, output.studioTangent)) * sourceVertex.positionSign.w;
            output.uv = sourceVertex.uvTangentXY.xy;
            bool ocular = sourceVertex.positionSign.w > 1.5f;
            output.lightmapUV = ocular ? sourceVertex.uvTangentXY.zw :
                float2(padLegacyCoreChord(uniforms.fogCameraEye.xyz,output.worldPosition),0.0f);
            if (ocular) { output.studioTangent = float3(0); output.studioBinormal = float3(0); }
            output.seamlessWeights = -model.metalZAxis.xyz;
            output.displacementAlpha = ocular ? 1.0f : 0.0f;
            return output;
        }

        vertex WorldVertexOutput firstPersonViewModelVertexMain(
            const device DynamicEntityVertex *vertices
                [[buffer(0)]],
            constant float4x4 &cameraToWorld [[buffer(3)]],

            constant WorldUniforms &uniforms
                [[buffer(1)]],

            uint vertexID
                [[vertex_id]]
        )
        {
            // Studio c_*.mdl coordinates are authored in Source camera space.
            // CPU conversion already maps +X forward/+Y left/+Z up to Metal's
            // -Z forward/+X right/+Y up, so no world camera/entity transform
            // belongs in this pass.
            DynamicEntityVertex sourceVertex = vertices[vertexID];
            WorldVertexOutput output;
            output.position = uniforms.viewProjection * float4(sourceVertex.positionSign.xyz, 1.0f);
            // Preserve the camera-space projection but evaluate the view ray,
            // tangent frame and cube lookup in the same axes as the normals.
            output.worldPosition = (cameraToWorld * float4(sourceVertex.positionSign.xyz,0.0f)).xyz;
            output.normal = normalize((cameraToWorld * float4(sourceVertex.normalTangentZ.xyz, 0.0f)).xyz);
            float4 tangent = float4(sourceVertex.uvTangentXY.zw, sourceVertex.normalTangentZ.w, 0.0f);
            output.studioTangent = padStudioUnit((cameraToWorld * tangent).xyz);
            output.studioBinormal = padStudioUnit(cross(output.normal, output.studioTangent)) * sourceVertex.positionSign.w;
            output.uv = sourceVertex.uvTangentXY.xy;
            bool ocular = sourceVertex.positionSign.w > 1.5f;
            output.lightmapUV = ocular ? sourceVertex.uvTangentXY.zw :
                float2(padLegacyCoreChord(uniforms.fogCameraEye.xyz,output.worldPosition),0.0f);
            if (ocular) { output.studioTangent = float3(0); output.studioBinormal = float3(0); }
            output.seamlessWeights = -cameraToWorld[2].xyz;
            output.displacementAlpha = ocular ? 1.0f : 0.0f;
            return output;
        }

        float3 gmodWorldEnvironmentLight(
            float3 normal,
            constant WorldUniforms &uniforms
        )
        {
            // No compiled environment is an explicit unlit fallback. This
            // keeps the base material visible without inventing a sun vector.
            if (uniforms.lightDirection.w < 0.5)
            {
                return float3(1.0);
            }
            float3 light = normalize(uniforms.lightDirection.xyz);
            float diffuse = max(dot(normalize(normal), light), 0.0);
            return uniforms.ambientLinearRGB.xyz
                + uniforms.directLinearRGB.xyz * diffuse;
        }

        void gmodApplyWorldClip(
            WorldVertexOutput input,
            constant WorldUniforms &uniforms
        )
        {
            if (dot(float4(input.worldPosition, 1.0), uniforms.clipPlane) < 0.0)
            {
                discard_fragment();
            }
        }

        float gmodWorldFogFactor(
            WorldVertexOutput input,
            constant WorldUniforms &uniforms
        )
        {
            if (uniforms.fogColorAndEnabled.w < 0.5) return 0.0f;
            float3 eyeDelta = input.worldPosition - uniforms.fogCameraEye.xyz;
            float fogDistance = uniforms.fogStartEndDensityRadial.w > 0.5
                ? length(eyeDelta)
                : max(dot(eyeDelta, uniforms.fogCameraForward.xyz), 0.0);
            float start = uniforms.fogStartEndDensityRadial.x;
            float end = uniforms.fogStartEndDensityRadial.y;
            float maximumDensity = uniforms.fogStartEndDensityRadial.z;
            #ifdef PAD_SOURCE_COMMON
            float inverseRange = 1.0f / (end - start);
            return CalcRangeFog(fogDistance, start * inverseRange, maximumDensity, inverseRange);
            #else
            float factor = saturate(min(maximumDensity, (fogDistance - start) / (end - start)));
            return factor * factor;
            #endif
        }

        float3 gmodApplyWorldFog(
            WorldVertexOutput input,
            constant WorldUniforms &uniforms,
            float3 linearRGB
        )
        {
            float factor = gmodWorldFogFactor(input,uniforms);
            #ifdef PAD_SOURCE_COMMON
            return BlendPixelFog(linearRGB, factor, uniforms.fogColorAndEnabled.rgb, PIXEL_FOG_TYPE_RANGE);
            #else
            return mix(linearRGB, uniforms.fogColorAndEnabled.rgb, factor);
            #endif
        }

        float4 gmodWorldFogOutput(
            WorldVertexOutput input,
            constant WorldUniforms &uniforms,
            float3 linearRGB,
            float alpha
        )
        {
            float outputAlpha = alpha;
            if (uniforms.waterFogSurfaceInverseRangeAndEnabled.z > 0.5)
            {
                constexpr float nearPlane = 1.0;
                constexpr float farPlane = 65536.0;
                float forwardDistance = dot(
                    input.worldPosition - uniforms.waterFogCameraEye.xyz,
                    uniforms.waterFogCameraForward.xyz
                );
                float projectedDepth = (
                    forwardDistance * farPlane - nearPlane * farPlane
                ) / (farPlane - nearPlane);
                float depthFromEye = uniforms.waterFogCameraEye.y
                    - input.worldPosition.y;
                #ifdef PAD_SOURCE_COMMON
                outputAlpha = abs(depthFromEye) > 1.0e-7f
                    ? CalcWaterFogAlpha(
                        uniforms.waterFogSurfaceInverseRangeAndEnabled.x,
                        uniforms.waterFogCameraEye.y, input.worldPosition.y,
                        projectedDepth, uniforms.waterFogSurfaceInverseRangeAndEnabled.y)
                    : 0.0f;
                #else
                float fractionBelowWater = 0.0;
                if (abs(depthFromEye) > 1.0e-7)
                {
                    fractionBelowWater = saturate(
                        (uniforms.waterFogSurfaceInverseRangeAndEnabled.x
                            - input.worldPosition.y) / depthFromEye
                    );
                }
                // Source `CalcWaterFogAlpha`: the above-water refraction
                // target carries water depth in alpha for the later Water
                // shader. Source Z is Metal world Y.
                outputAlpha = saturate(
                    fractionBelowWater * projectedDepth *
                        uniforms.waterFogSurfaceInverseRangeAndEnabled.y
                );
                #endif
            }
            return float4(gmodApplyWorldFog(input,uniforms,linearRGB),saturate(outputAlpha));
        }

        float2 gmodTerrainUV(
            float2 uv,
            float4 row0,
            float4 row1
        )
        {
            float3 homogeneous = float3(uv, 1.0);
            return float2(
                dot(row0.xyz, homogeneous),
                dot(row1.xyz, homogeneous)
            );
        }

        float4 gmodApplyDetailBeforeLighting(
            float4 baseColor,
            float4 detailColor,
            int mode,
            float factor
        )
        {
            #ifdef PAD_SOURCE_COMMON
            return TextureCombine(baseColor, detailColor, mode, factor);
            #else
            switch (mode)
            {
                case 0:
                    baseColor.rgb *= mix(
                        float3(1.0),
                        2.0 * detailColor.rgb,
                        factor
                    );
                    break;
                case 1:
                    baseColor.rgb += factor * detailColor.rgb;
                    break;
                case 2:
                    baseColor.rgb = mix(
                        baseColor.rgb,
                        detailColor.rgb,
                        factor * detailColor.a
                    );
                    break;
                case 3:
                    baseColor = mix(baseColor, detailColor, factor);
                    break;
                case 4:
                    baseColor.rgb = mix(
                        baseColor.rgb,
                        detailColor.rgb,
                        factor * (1.0 - baseColor.a)
                    );
                    baseColor.a = detailColor.a;
                    break;
                case 7:
                {
                    float monochrome = mix(
                        detailColor.r,
                        detailColor.a,
                        baseColor.a
                    );
                    baseColor.rgb *= mix(
                        float3(1.0),
                        float3(2.0 * monochrome),
                        factor
                    );
                    break;
                }
                case 8:
                    baseColor = mix(
                        baseColor,
                        baseColor * detailColor,
                        factor
                    );
                    break;
                case 9:
                    baseColor.a = mix(
                        baseColor.a,
                        baseColor.a * detailColor.a,
                        factor
                    );
                    break;
                case 11:
                    baseColor.rgb *= dot(
                        detailColor.rgb,
                        float3(2.0 / 3.0)
                    );
                    break;
                default:
                    // Modes 5 and 6 operate after lighting. Mode 10
                    // weights the three directional lightmap samples.
                    break;
            }
            return baseColor;
            #endif
        }

        float4 gmodSampleTerrainTexture(
            texture2d<float> sourceTexture,
            sampler sourceSampler,
            float2 uv,
            bool usesDisplacementLOD
        )
        {
            if (usesDisplacementLOD)
            {
                // Perspective interpolation makes these screen-space UV
                // gradients grow with camera distance and grazing angle. The
                // authored VTF mip chain and sampler then select/filter the
                // footprint without an invented world-distance threshold.
                return sourceTexture.sample(
                    sourceSampler,
                    uv,
                    gradient2d(dfdx(uv), dfdy(uv))
                );
            }
            return sourceTexture.sample(sourceSampler, uv);
        }

        inline float4 padMappedTexture(WorldVertexOutput input, float scale, float4 row0, float4 row1,
            texture2d<float> tex, sampler state, bool lod)
        {
            #ifdef PAD_SOURCE_COMMON
            if (scale != 0.0f) {
                float3 p = input.worldPosition;
                float3 v = float3(-p.z,-p.x,p.y)*scale;
                return PADSeamlessBlend(input.seamlessWeights,
                    gmodSampleTerrainTexture(tex,state,v.zy,lod),
                    gmodSampleTerrainTexture(tex,state,v.xz,lod),
                    gmodSampleTerrainTexture(tex,state,v.xy,lod));
            }
            #endif
            return gmodSampleTerrainTexture(tex,state,gmodTerrainUV(input.uv,row0,row1),lod);
        }

        inline float3 padLayerAlbedo(float3 base, float4 layer, int shader)
        {
            if (shader == 1 || shader == 4 || shader == 6) return base * layer.rgb;
            if (shader == 5) return 2.0f * base * layer.rgb;
            if (shader == 3) {
                float3 mask = saturate(saturate(2.0f * base) * layer.a + (1.0f - layer.a));
                return layer.rgb * mask;
            }
            return mix(base,layer.rgb,layer.a);
        }

        inline float padBumpSpecularMask(float maskAlpha, float firstAlpha, bool useNormalAlpha)
        {
            return maskAlpha * (useNormalAlpha ? firstAlpha : 1.0f);
        }

        // LightmappedGeneric: FANCY_BLENDING is disabled in the height
        // fog and self-illumination variants. MASKEDBLENDING still starts
        // from 0.5 rather than from the vertex displacement alpha.
        inline float padTransitionWeight(float weight, float center, float width, bool masked)
        {
            if (masked) return center;
            float lo = saturate(center-width), hi = saturate(center+width);
            if (lo >= hi) return weight >= hi ? 1.0f : 0.0f;
            return smoothstep(lo,hi,weight);
        }

        // PC flashlight_ps2x gets the vertex alpha directly. The blend-mask
        // smoothstep and the modulation/illumination of the baked pass must
        // not be applied to its additive contribution.
        inline float3 padFlashAlbedo(float3 first, float3 second, float vertexAlpha)
        {
            return mix(second,first,1.0f - vertexAlpha);
        }

        inline float3 padFlashDetail(float3 base, float3 detail, float factor, bool additive)
        {
            if (additive) return base + factor * detail;
            return base * mix(float3(1.0f),2.0f * detail,factor);
        }

        float4 gmodSampleTerrainBase(
            WorldVertexOutput input,
            bool heightFog,
            constant WorldTerrainUniforms &terrain,
            texture2d<float> baseTexture,
            texture2d<float> baseTexture2,
            texture2d<float> detailTexture,
            texture2d<float> blendModulateTexture,
            sampler baseSampler,
            sampler baseSampler2,
            sampler detailSampler,
            sampler blendModulateSampler,
            thread float &blendFactor,
            thread float &reflectionAlpha,
            bool projectedPass,
            thread float3 &projectedAlbedo
        )
        {
            blendFactor = 0.0f;
            bool usesDisplacementLOD = terrain.flags.y > 0.5;
            float4 baseColor = padMappedTexture(input,terrain.mapping.x,terrain.base0,terrain.base1,
                                                  baseTexture,baseSampler,usesDisplacementLOD);
            projectedAlbedo = baseColor.rgb;
            #ifdef PAD_SOURCE_COMMON
            baseColor = PADLMEdge(baseColor,terrain.outlineLimits,terrain.outlineColor,terrain.edge);
            #endif
            // LightmappedGeneric keeps the first base alpha for the cutout
            // and self illumination. Only the inverted reflection mask uses
            // the two bases' blended alpha, before any detail operation.
            float baseAlpha = baseColor.a;
            reflectionAlpha = baseAlpha;
            int layerShader = int(terrain.alphaOptions.w);
            if (layerShader == 1) {
                float4 second = float4(1.0f);
                if (terrain.controls.w > 0.5f)
                    second = padMappedTexture(input,0.0f,terrain.second0,terrain.second1,
                        baseTexture2,baseSampler2,usesDisplacementLOD);
                return float4(padLayerAlbedo(baseColor.rgb,second,layerShader),1.0f);
            }
            if (terrain.controls.w > 0.5)
            {
                blendFactor = terrain.alphaOptions.z > 0.5f ? 0.5f : saturate(input.displacementAlpha);
                if (terrain.flags.x > 0.5 && terrain.emission.w < 0.5f && !heightFog)
                {
                    float2 blendUV = gmodTerrainUV(
                        input.uv,
                        terrain.blendMaskRow0,
                        terrain.blendMaskRow1
                    );
                    float2 modulate = gmodSampleTerrainTexture(
                        blendModulateTexture,
                        blendModulateSampler,
                        blendUV,
                        usesDisplacementLOD
                    ).gr;
                    blendFactor = padTransitionWeight(blendFactor, modulate.x, modulate.y,
                                                       terrain.flags.x > 1.5f);
                }
                float4 secondColor = padMappedTexture(input,terrain.mapping.x,terrain.second0,terrain.second1,
                                                        baseTexture2,baseSampler2,usesDisplacementLOD);
                if (projectedPass) {
                    // In the PC projector shader both base layers use TEXCOORD1.
                    // Reuse the second read unless it has a distinct transform.
                    float3 flashSecond = secondColor.rgb;
                    if (any(terrain.base0.xyz != terrain.second0.xyz) || any(terrain.base1.xyz != terrain.second1.xyz))
                        flashSecond = padMappedTexture(input,terrain.mapping.x,terrain.base0,terrain.base1,
                                                       baseTexture2,baseSampler2,usesDisplacementLOD).rgb;
                    projectedAlbedo = padFlashAlbedo(projectedAlbedo,flashSecond,input.displacementAlpha);
                }
                baseColor.rgb = mix(baseColor.rgb,secondColor.rgb,blendFactor);
                reflectionAlpha = mix(baseAlpha,secondColor.a,blendFactor);
            }
            if (terrain.controls.z > 0.5)
            {
                float2 detailUV = gmodTerrainUV(
                    input.uv,
                    terrain.detailRow0,
                    terrain.detailRow1
                );
                float4 detailColor = gmodSampleTerrainTexture(
                    detailTexture,
                    detailSampler,
                    detailUV,
                    usesDisplacementLOD
                );
                if (layerShader == 4 || layerShader == 6) {
                    float a = layerShader == 4 && terrain.mapping.z>0.5f ? 1.0f : baseAlpha;
                    return float4(padLayerAlbedo(baseColor.rgb,detailColor,layerShader),a*detailColor.a);
                }
                if (layerShader >= 2)
                    return float4(padLayerAlbedo(baseColor.rgb,detailColor,layerShader),baseAlpha);
                if (projectedPass) {
                    bool addDetail = terrain.detailRow0.w > 0.5f;
                    float3 flashDetail = detailColor.rgb;
                    // SetFlashlightVertexShaderConstants sets c8/c9 from
                    // BASETEXTURETRANSFORM scaled by DETAILSCALE. A custom
                    // detail matrix or proxy can make this a separate read.
                    float scale = terrain.detailRow1.w;
                    if (any(terrain.detailRow0.xyz != terrain.base0.xyz * scale) ||
                        any(terrain.detailRow1.xyz != terrain.base1.xyz * scale)) {
                        float2 uv = gmodTerrainUV(input.uv,terrain.base0,terrain.base1) * scale;
                        flashDetail = gmodSampleTerrainTexture(detailTexture,detailSampler,uv,
                                                               usesDisplacementLOD).rgb;
                    }
                    // Mode 1 already has hardware sRGB decode. Higher baked
                    // combos share linear samples but clamp to 1 here.
                    if (addDetail && int(terrain.controls.y) != 1)
                        flashDetail = gmodDecodeDisplaySRGB(flashDetail);
                    projectedAlbedo = padFlashDetail(projectedAlbedo,flashDetail * terrain.detailTint.rgb,
                                                     terrain.controls.x,addDetail);
                }
        #ifdef PAD_SOURCE_COMMON
                detailColor = PADLMTint(detailColor,float4(terrain.detailTint.rgb,1.0f));
                #endif
                baseColor = gmodApplyDetailBeforeLighting(
                    baseColor,
                    detailColor,
                    int(terrain.controls.y),
                    terrain.controls.x
                );
            }
            baseColor.a = baseAlpha;
            return baseColor;
        }

        inline float padWorldOpacity(float baseAlpha, constant WorldTerrainUniforms &terrain)
        {
            float textureAlpha = terrain.alphaOptions.x > 0.5f ? baseAlpha : 1.0f;
            return saturate(textureAlpha * terrain.modulation.a);
        }

        inline float4 padCloudColor(WorldVertexOutput input, constant WorldUniforms &uniforms,
                                    float4 color, bool additive) {
            // Cloud uses the remaining linear visibility for opacity only.
            float visibility = 1.0f;
            if (uniforms.fogColorAndEnabled.w>0.5f) {
                float distanceZ = dot(input.worldPosition-uniforms.fogCameraEye.xyz,uniforms.fogCameraForward.xyz);
                float3 fog = uniforms.fogStartEndDensityRadial.xyz;
                visibility = max(1.0f-fog.z,(fog.y-distanceZ)/max(fog.y-fog.x,0.0001f));
            }
            color.a = additive ? 1.0f : saturate(color.a*2.0f*smoothstep(0.3f,0.6f,visibility));
            return color;
        }

        inline float4 padWorldSurfaceOutput(WorldVertexOutput input, constant WorldUniforms &uniforms,
                                           constant WorldTerrainUniforms &terrain, float3 color, float alpha)
        {
            if (terrain.bump.w > 0.5f) return float4(color,alpha);
            if (terrain.alphaOptions.y > 0.5f) {
                // Additive surfaces fade to black, without adding fog colour.
                return float4(color * (1.0f - gmodWorldFogFactor(input,uniforms)),alpha);
            }
            return gmodWorldFogOutput(input,uniforms,color,alpha);
        }

        float3 gmodApplyDetailAfterLighting(
            WorldVertexOutput input,
            constant WorldTerrainUniforms &terrain,
            texture2d<float> detailTexture,
            sampler detailSampler,
            float3 litColor
        )
        {
            if (terrain.controls.z < 0.5)
            {
                return litColor;
            }
            int mode = int(terrain.controls.y);
            if (mode != 5 && mode != 6)
            {
                return litColor;
            }
            float2 detailUV = gmodTerrainUV(
                input.uv,
                terrain.detailRow0,
                terrain.detailRow1
            );
            float3 detailColor = gmodSampleTerrainTexture(
                detailTexture,
                detailSampler,
                detailUV,
                terrain.flags.y > 0.5
            ).rgb;
            float factor = terrain.controls.x;
            #ifdef PAD_SOURCE_COMMON
            detailColor *= terrain.detailTint.rgb;
            return TextureCombinePostLighting(litColor, float4(detailColor, 1.0f),
                                              mode, factor);
            #else
            if (mode == 5)
            {
                return litColor + factor * detailColor;
            }
            float multiplier = factor >= 0.5
                ? 1.0 / factor
                : 4.0 * factor;
            float additive = factor >= 0.5
                ? 1.0 - multiplier
                : -0.5 * multiplier;
            return litColor + saturate(
                multiplier * detailColor + additive
            );
            #endif
        }

        struct PADFlashlight {
            float4 x, y, z, w;
            float4 originAndFar, attenuation, options, tintAndWorld;
        };
        struct PADProjectors { PADFlashlight lights[4]; };

        // BaseVSShader::DrawFlashlight_dx90 binds the camera to the pixel
        // shader's eye constant and the projector origin to the vertex shader.
        // flashlight_ps2x places the range fade inside the attenuation clamp.
        inline float padWorldFlashAttenuation(float3 eyeDelta, float farZ, float3 attenuation,
                                               float visibility, float shadowAttenuation)
        {
            if (farZ <= 0.0f) return 0.0f;
            float d2 = max(dot(eyeDelta,eyeDelta),1.0e-12f);
            float d = sqrt(d2);
            float fade = saturate((d - farZ) / (0.6f * farZ - farZ));
            float a = saturate(fade * dot(attenuation,float3(1.0f,1.0f/d,1.0f/d2)));
            float soft = mix(visibility,1.0f,shadowAttenuation);
            return a * saturate(mix(soft,visibility,a));
        }

        inline float3 padEvaluateProjector(float3 position, float3 normal, float ssLambert,
            constant PADFlashlight &light, texture2d<float> cookie, depth2d<float> depth,
            bool worldPass, float3 eye)
        {
            #ifdef PAD_SOURCE_COMMON
            if (light.options.x == 0.0f) return float3(0.0f);
            float4 point4 = float4(position,1.0f);
            float w = dot(light.w,point4);
            if (w <= 0.0f) return float3(0.0f);
            float z = dot(light.z,point4) / w;
            float2 xy = float2(dot(light.x,point4),-dot(light.y,point4)) / w;
            if (z < 0.0f || z >= 1.0f || any(xy <= -1.0f) || any(xy >= 1.0f)) return float3(0.0f);
            float2 uv = xy * 0.5f + 0.5f;
            constexpr sampler beam(coord::normalized,address::clamp_to_zero,filter::linear);
            float3 color = light.options.y > 0.5f ? cookie.sample(beam,uv,level(0.0f)).rgb :
                float3(saturate((1.0f-dot(xy,xy))*1.8f));
            float visibility = 1.0f;
            if (light.options.z > 0.5f) {
                constexpr sampler pcf(coord::normalized,address::clamp_to_edge,filter::linear,compare_func::less_equal);
                visibility = 0.0f;
                for (int i=0; i<9; ++i) {
                    float3 tap = PADFlashlightTap(i);
                    visibility += tap.z * depth.sample_compare(pcf,uv+tap.xy*light.options.w,z-0.0005f);
                }
            }
            if (worldPass) {
                float3 delta = light.originAndFar.xyz - position;
                float cosine = ssLambert >= 0.0f ? ssLambert :
                    saturate(dot(delta,normal) * rsqrt(max(1.0e-12f,dot(delta,delta))));
                float attenuation = padWorldFlashAttenuation(eye-position,light.originAndFar.w,
                    light.attenuation.xyz,visibility,light.attenuation.w);
                return color * light.tintAndWorld.rgb * (cosine * attenuation);
            }
            if (ssLambert >= 0.0f) color *= ssLambert;
            return PADFlashlightLighting(light.originAndFar.xyz,position,normal,ssLambert < 0.0f,
                light.originAndFar.w,light.attenuation.xyz,color*light.tintAndWorld.xyz,visibility,light.attenuation.w);
            #else
            return float3(0.0f);
            #endif
        }

        inline float3 padProjectedLight(float3 position, float3 normal, float ssLambert,
            constant PADFlashlight &light, texture2d<float> cookie, depth2d<float> depth)
        {
            return padEvaluateProjector(position,normal,ssLambert,light,cookie,depth,false,float3(0.0f));
        }

        inline bool padTangentFrame(WorldVertexOutput input, float3 n, thread float3 &t, thread float3 &b)
        {
            float3 dpdx = dfdx(input.worldPosition), dpdy = dfdy(input.worldPosition);
            float2 duvdx = dfdx(input.uv), duvdy = dfdy(input.uv);
            float determinant = duvdx.x*duvdy.y - duvdx.y*duvdy.x;
            float3 tangent = (dpdx*duvdy.y - dpdy*duvdx.y) * sign(determinant);
            float3 bitangent = (dpdy*duvdx.x - dpdx*duvdy.x) * sign(determinant);
            tangent -= n * dot(n,tangent);
            if (dot(tangent,tangent) <= 1e-16f || dot(bitangent,bitangent) <= 1e-16f) return false;
            t = normalize(tangent);
            b = cross(n,t);
            b *= dot(b,bitangent) < 0.0f ? -1.0f : 1.0f;
            return true;
        }

        // PBR shares one BRDF across rigid, skinned and BSP fragments.
        // The normal map's alpha is height. Only the albedo supplies opacity.
        struct PADPBRPixel {
            float3 albedo, f0, normal, localNormal, view, emission;
            float metal, rough, ao, alpha;
        };

        inline float3 padPBRFresnel(float3 f0, float cosine) {
            float x = 1.0f - saturate(cosine);
            return f0 + (1.0f-f0) * (x*x*x*x*x);
        }

        inline float3 padPBRDirect(PADPBRPixel p, float3 light) {
            float nl = saturate(dot(p.normal,light));
            if (nl <= 0.0f) return float3(0);
            float nv = saturate(dot(p.normal,p.view));
            float3 halfway = padStudioUnit(light+p.view);
            float nh = saturate(dot(p.normal,halfway));
            float3 f = padPBRFresnel(p.f0,dot(halfway,p.view));
            float a = max(0.0025f,p.rough*p.rough);
            float d = (1.0f-nh*nh) + nh*nh*a*a;
            float ggx = (a*a) / (3.14159265f*d*d);
            float k = (p.rough+1.0f)*(p.rough+1.0f)*0.125f;
            float geometry = (nl/(nl*(1.0f-k)+k))*(nv/(nv*(1.0f-k)+k));
            float3 spec = f * (ggx * geometry / max(0.00001f,4.0f*nl*nv));
            return nl * (spec + (1.0f-f)*(1.0f-p.metal)*p.albedo);
        }

        inline float2 padPBRHeightUV(float2 uv, float3 ray, float2 height,
                                     texture2d<float> normalMap, sampler normalFilter) {
            float2 dx = dfdx(uv), dy = dfdy(uv);
            if (height.x == 0.0f || abs(ray.z) < 0.0001f) return uv;
            float2 travel = ray.xy * (height.x / ray.z);
            float last = 0.0f;
            for (int j=1; j<=20; ++j) {
                float depth = float(j)*0.05f;
                float h = normalMap.sample(normalFilter,uv-travel*depth,gradient2d(dx,dy)).a;
                float gap = (1.0f-depth) - (height.y+h);
                if (gap < 0.0f) {
                    float fraction = last / max(0.000001f,last-gap);
                    return uv - travel * (depth-0.05f + fraction*0.05f);
                }
                last = gap;
            }
            return uv-travel;
        }

        inline void padPBRMaterialTerms(thread PADPBRPixel &p, bool hasMRAO, float3 mrao,
                                        bool hasSpecular, float3 specular) {
            // The default dev VTF can be absent from a mount or still waiting
            // for upload. White implies fully rough metal and loses all baked
            // diffuse light. Use an unoccluded dielectric until it is resident.
            if (!hasMRAO) mrao = float3(0,1,1);
            p.rough = mrao.g;
            p.ao = mrao.b;
            p.metal = hasSpecular ? 0.0f : mrao.r;
            p.f0 = hasSpecular ? specular : mix(float3(0.04f),p.albedo,p.metal);
        }

        inline float3 padPBRLightmapNormal(float3 localNormal, float3 normal, float3 dx, float3 dy) {
            // pbr_ps30 corrects the tangent-space Y only for the three baked
            // lightmap lobes. The reflection and direct light keep the original.
            if (dot(dy,cross(normal,dx)) > 0.0f) localNormal.y = -localNormal.y;
            return localNormal;
        }

        inline PADPBRPixel padPBRRead(WorldVertexOutput input, float2 uv, float3 eye,
            float3 tint, float2 height, bool hasNormal, float3 maps,
            texture2d<float> albedo, texture2d<float> normals, texture2d<float> packedMap,
            texture2d<float> glow, texture2d<float> specular,
            sampler baseFilter, sampler normalFilter, sampler packedFilter, sampler glowFilter, sampler specFilter) {
            PADPBRPixel p;
            p.view = padStudioUnit(eye-input.worldPosition);
            p.normal = padStudioUnit(input.normal);
            p.localNormal = float3(0,0,1);
            input.uv = uv;
            float3 t,b;
            if (hasNormal && padTangentFrame(input,p.normal,t,b)) {
                float3 ray = float3(dot(t,p.view),dot(b,p.view),dot(p.normal,p.view));
                uv = padPBRHeightUV(uv,ray,height,normals,normalFilter);
                float3 ts = normals.sample(normalFilter,uv).xyz*2.0f-1.0f;
                if (dot(ts,ts)>1.0e-10f) {
                    p.localNormal = normalize(ts);
                    p.normal = padStudioUnit(t*ts.x + b*ts.y + p.normal*ts.z);
                }
            }
            float4 base = albedo.sample(baseFilter,uv);
            p.albedo = base.rgb*tint;
            p.alpha = base.a;
            bool hasMRAO = maps.x > 0.5f, hasSpecular = maps.z > 0.5f;
            float3 mrao = hasMRAO ? packedMap.sample(packedFilter,uv).rgb : float3(0);
            float3 f0 = hasSpecular ? specular.sample(specFilter,uv).rgb : float3(0);
            padPBRMaterialTerms(p,hasMRAO,mrao,hasSpecular,f0);
            p.emission = maps.y > 0.5f ? glow.sample(glowFilter,uv).rgb : float3(0);
            return p;
        }

        inline float3 padPBRProbeAmbient(float3 dir, texturecube<float> probe) {
            constexpr sampler probeFilter(coord::normalized,address::clamp_to_edge,filter::linear,mip_filter::linear);
            float3 v = float3(-dir.z,-dir.x,dir.y);
            float3 side = select(float3(-1),float3(1),v>=0.0f);
            return v.x*v.x*probe.sample(probeFilter,float3(side.x,0,0),level(12.0f)).rgb
                 + v.y*v.y*probe.sample(probeFilter,float3(0,side.y,0),level(12.0f)).rgb
                 + v.z*v.z*probe.sample(probeFilter,float3(0,0,side.z),level(12.0f)).rgb;
        }

        inline float3 padPBRAmbient(PADPBRPixel p, float nv, float3 ambient, float3 high, float3 reflectedAmbient) {
            // Integrated GGX environment BRDF approximation.
            float4 coeff = float4(1,0.0425f,1.04f,-0.04f) +
                           p.rough * float4(-1,-0.0275f,-0.572f,0.022f);
            float curve = min(coeff.x*coeff.x,exp2(-9.28f*nv))*coeff.x+coeff.y;
            float2 ab = coeff.zw + float2(-1.04f,1.04f)*curve;
            float3 spec = mix(high,reflectedAmbient,p.rough*p.rough) * (p.f0*ab.x+ab.y);
            float3 kd = (1.0f-padPBRFresnel(p.f0,nv))*(1.0f-p.metal);
            return (ambient*p.albedo*kd + spec)*p.ao + p.emission;
        }

        inline float3 padPBRLighting(PADPBRPixel p, float3 position, bool world, bool baked,
            float3 ambient, float3 reflectedAmbient, bool useEnvAmbient, bool hasProbe, texturecube<float> probe,
            constant WorldUniforms &uniforms, constant PADProjectors &projector,
            array<texture2d<float>,4> cookies, array<depth2d<float>,4> depths) {
            constexpr sampler filterCube(coord::normalized,address::clamp_to_edge,filter::linear,mip_filter::linear);
            float nv = saturate(dot(p.normal,p.view));
            float3 r = 2.0f*nv*p.normal-p.view;
            float3 high = float3(0);
            if (hasProbe) {
                float lod = p.rough*clamp(float(probe.get_num_mip_levels())-1.0f,4.0f,12.0f);
                high = probe.sample(filterCube,float3(-r.z,-r.x,r.y),level(lod)).rgb;
                if (useEnvAmbient) {
                    if (!baked) ambient = padPBRProbeAmbient(p.normal,probe);
                    reflectedAmbient = padPBRProbeAmbient(r,probe);
                }
            }
            float3 color = padPBRAmbient(p,nv,ambient,high,reflectedAmbient);
            if (!baked && uniforms.lightDirection.w > 0.5f)
                color += padPBRDirect(p,padStudioUnit(uniforms.lightDirection.xyz))*uniforms.directLinearRGB.xyz;
            for (int i=0;i<4;++i) {
                if (projector.lights[i].options.x == 0.0f) break;
                if (world && projector.lights[i].tintAndWorld.w < 0.5f) continue;
                float3 incident = padProjectedLight(position,p.normal,1.0f,projector.lights[i],cookies[i],depths[i]);
                float3 l = padStudioUnit(projector.lights[i].originAndFar.xyz-position);
                color += padPBRDirect(p,l)*incident;
            }
            return color;
        }

        inline float4 padWorldNormalSample(WorldVertexOutput input, constant WorldTerrainUniforms &terrain,
            float blendFactor, texture2d<float> bumpMap, texture2d<float> bumpMap2, sampler s1, sampler s2,
            texture2d<float> third, sampler s3)
        {
            bool lod = terrain.flags.y > 0.5f;
            float4 raw = padMappedTexture(input,terrain.mapping.x,terrain.normal0,terrain.normal1,bumpMap,s1,lod);
            raw.a *= terrain.mapping.y;
            if (terrain.bump.y > 0.5f) {
                bool maskCombo = terrain.mapping.w == 1.0f;
                float4 second = padMappedTexture(input,terrain.mapping.x,
                    maskCombo ? terrain.aux0 : terrain.normal0,
                    maskCombo ? terrain.aux1 : terrain.normal1,bumpMap2,s2,lod);
                second.a *= terrain.mapping.z;
                #ifdef PAD_SOURCE_COMMON
                if (terrain.mapping.w == 1.0f) {
                    float4 m = padMappedTexture(input,0.0f,terrain.base0,terrain.base1,third,s3,lod);
                    m.rgb = m.rgb * 2.0f - 1.0f;
                    raw.rgb = PADBumpMask(raw.rgb*2.0f-1.0f,second.rgb*2.0f-1.0f,m)*0.5f+0.5f;
                    raw.a = padBumpSpecularMask(m.a,raw.a,terrain.envParams.w == 4.0f);
                    return raw;
                }
                #endif
                raw.rgb = mix(raw.rgb,second.rgb,blendFactor);
                if (terrain.flags.x > 0.5f) raw.a = mix(raw.a,second.a,blendFactor);
            }
            return raw;
        }

        inline float3 padWorldProbe(WorldVertexOutput input, constant WorldTerrainUniforms &terrain,
            float3 eye, float4 raw, float alpha, texturecube<float> envCube,
            texture2d<float> maskTexture, sampler state)
        {
            #ifdef PAD_SOURCE_COMMON
            if (terrain.envTint.w == 0.0f) return float3(0.0f);
            float3 n = normalize(input.normal);
            float3 t,b;
            if (terrain.bump.x > 0.5f && padTangentFrame(input,n,t,b)) {
                float3 a = raw.xyz*2.0f-1.0f;
                if (terrain.bump.z > 0.5f && dot(raw.xyz,raw.xyz)>1e-8f) a = PADSSBumpNormal(raw.xyz);
                if (dot(a,a) > 1e-8f) n = normalize(t*a.x+b*a.y+n*a.z);
            }
            float3 factor = float3(1.0f);
            if (terrain.envParams.w == 1.0f || terrain.envParams.w == 4.0f) factor *= raw.a;
            if (terrain.envParams.w == 2.0f || terrain.envParams.w == 5.0f) factor *= 1.0f-alpha;
            if (terrain.envParams.w == 3.0f || terrain.envParams.w == 5.0f)
                factor *= padMappedTexture(input,0.0f,terrain.aux0,terrain.aux1,maskTexture,state,terrain.flags.y>0.5f).rgb;
            constexpr sampler probeFilter(coord::normalized,address::clamp_to_edge,filter::linear,mip_filter::linear);
            float3 view = eye-input.worldPosition;
            if (dot(view,view) <= 1e-12f) return float3(0.0f);
            float3 r = reflect(-normalize(view),n);
            float3 probe = envCube.sample(probeFilter,float3(-r.z,-r.x,r.y)).rgb;
            return PADWorldReflection(probe,factor,terrain.envTint.rgb,terrain.envParams.x,
                terrain.envParams.y,terrain.envParams.z,n,view,terrain.flags.x>0.5f);
            #else
            return float3(0.0f);
            #endif
        }

        inline float3 padFlashNormal(WorldVertexOutput input, constant WorldTerrainUniforms &terrain,
            float3 baked, texture2d<float> bumpMap, texture2d<float> bumpMap2,
            sampler s1, sampler s2)
        {
            // flashlight_ps2x samples the primary bump at base UV and
            // enables its second normal only with a second albedo.
            bool pair = terrain.bump.y > 0.5f;
            bool second = pair && terrain.controls.w > 0.5f;
            bool shareUV = all(terrain.base0.xyz == terrain.normal0.xyz) &&
                           all(terrain.base1.xyz == terrain.normal1.xyz);
            bool simpleBlend = terrain.flags.x < 0.5f && terrain.alphaOptions.z < 0.5f;
            if (shareUV && (!pair || (second && simpleBlend))) return baked;
            bool lod = terrain.flags.y > 0.5f;
            float3 primary = padMappedTexture(input,terrain.mapping.x,terrain.base0,terrain.base1,
                                              bumpMap,s1,lod).rgb;
            if (!second) return primary;
            float3 other = padMappedTexture(input,terrain.mapping.x,terrain.normal0,terrain.normal1,
                                            bumpMap2,s2,lod).rgb;
            return padFlashAlbedo(primary,other,input.displacementAlpha);
        }

        // Compute the world tangent frame from the original BSP UVs.
        // Degenerate axes retain the authored face normal.
        inline float3 padTerrainFlashlight(WorldVertexOutput input, float3 raw, bool hasBump, bool ssbump,
            bool worldPass, float3 eye,
            constant PADFlashlight &light, texture2d<float> cookie, depth2d<float> depth)
        {
            float3 n = normalize(input.normal);
            float weighted = -1.0f;
            #ifdef PAD_SOURCE_COMMON
            if (light.options.x > 0.5f && hasBump) {
                float3 t,b;
                if (padTangentFrame(input,n,t,b)) {
                    if (ssbump) {
                        float3 v = normalize(light.originAndFar.xyz - input.worldPosition);
                        weighted = PADFlashlightSSBump(raw,float3(dot(t,v),dot(b,v),dot(n,v)));
                    } else {
                        float3 ts = raw*2.0f - 1.0f;
                        n = normalize(t * ts.x + b * ts.y + n * ts.z);
                    }
                }
            }
            #endif
            return padEvaluateProjector(input.worldPosition,n,weighted,light,cookie,depth,worldPass,eye);
        }

        inline float3 padProjectors(float3 position, float3 normal, bool world,
            constant PADProjectors &p, array<texture2d<float>,4> cookies, array<depth2d<float>,4> depths)
        {
            float3 sum = float3(0.0f);
            for (int i=0; i<4; ++i) {
                if (p.lights[i].options.x == 0.0f) break;
                if (!world || p.lights[i].tintAndWorld.w > 0.5f)
                    sum += padProjectedLight(position,normal,-1.0f,p.lights[i],cookies[i],depths[i]);
            }
            return sum;
        }

        fragment void padWorldShadowCutout(
            WorldVertexOutput input [[stage_in]],

            constant WorldTerrainUniforms &terrain
                [[buffer(2)]],

            texture2d<float> baseTexture [[texture(0)]],

            texture2d<float> baseTexture2 [[texture(2)]],

            texture2d<float> detailTexture [[texture(3)]],

            texture2d<float> blendModulateTexture [[texture(4)]],

            sampler baseSampler [[sampler(0)]],

            sampler baseSampler2 [[sampler(2)]],

            sampler detailSampler [[sampler(3)]],

            sampler blendModulateSampler [[sampler(4)]]
        )
        {
            float blendFactor, reflectionAlpha;
            float3 ignored;
            float4 sample = gmodSampleTerrainBase(
                input,
                false,
                terrain,
                baseTexture,
                baseTexture2,
                detailTexture,
                blendModulateTexture,
                baseSampler,
                baseSampler2,
                detailSampler,
                blendModulateSampler, blendFactor, reflectionAlpha, false, ignored
            );
            if (padWorldOpacity(sample.a,terrain) < terrain.flags.z) discard_fragment();
        }

        struct PADGlassMaterial {
            float4 reflection, refraction, fresnel, amounts;
            float4 bump0, bump1, base0, base1;
        };

        fragment float4 padReflectiveGlass(
            WorldVertexOutput input [[stage_in]],
            constant WorldUniforms &uniforms [[buffer(1)]],
            constant PADGlassMaterial &glass [[buffer(8)]],
            constant float4 &eye [[buffer(9)]],
            texture2d<float> baked [[texture(1)]],
            texture2d<float> normals [[texture(2)]],
            texture2d<float> underlay [[texture(3)]],
            texture2d<float> maskMap [[texture(4)]],
            sampler lightSampler [[sampler(1)]],
            texture2d<float> reflected [[texture(10)]],
            texture2d<float> refracted [[texture(11)]])
        {
            gmodApplyWorldClip(input,uniforms);
            constexpr sampler glassSampler(coord::normalized,address::clamp_to_edge,filter::linear);
            float4 clip = uniforms.viewProjection * float4(input.worldPosition,1.0f);
            #ifdef PAD_SOURCE_COMMON
            constexpr sampler glassSurface(coord::normalized,address::repeat,filter::linear,mip_filter::linear);
            float3 n = normalize(input.normal);
            float3 view = normalize(eye.xyz-input.worldPosition);
            float4 texel = float4(0.5f,0.5f,1.0f,1.0f);
            float3 localN = float3(0.0f,0.0f,1.0f);
            float3 t,b;
            if (glass.fresnel.w > 0.5f && padTangentFrame(input,n,t,b)) {
                texel = normals.sample(glassSurface,gmodTerrainUV(input.uv,glass.bump0,glass.bump1));
                float3 xyz = texel.xyz*2.0f-1.0f;
                if (dot(xyz,xyz)>1.e-12f) localN = normalize(xyz);
                n = normalize(t*localN.x+b*localN.y+n*localN.z);
            }
            float4 uv = PADGlassUV(clip) + PADGlassOffset(localN,texel,glass.amounts.xxyy);
            bool reflectEnabled = glass.reflection.w > 0.5f;
            bool refractEnabled = glass.refraction.w > 0.5f;
            float3 r = reflectEnabled ? reflected.sample(glassSampler,uv.xy).rgb : float3(0.0f);
            float3 f = refractEnabled ? refracted.sample(glassSampler,uv.zw).rgb : float3(0.0f);
            float3 combined = PADReflectiveGlass(r,f,glass.reflection.rgb,glass.refraction.rgb,view,n,glass.fresnel.xyz);
            bool hasBase = glass.amounts.z > 0.5f;
            float3 diffuse = float3(0.0f), mask = float3(1.0f);
            float alpha = 1.0f;
            if (hasBase) {
                float2 baseUV = gmodTerrainUV(input.uv,glass.base0,glass.base1);
                float4 paint = underlay.sample(glassSurface,baseUV);
                if (glass.amounts.w > 0.5f) mask = maskMap.sample(glassSurface,baseUV).rgb;
                float4 atlas = eye.w > 0.5f ? baked.sample(lightSampler,input.lightmapUV) : float4(1.0f);
                float3 light = atlas.rgb;
                if (atlas.a > 0.0f && atlas.a < 0.5f) {
                    float2 stepUV = float2(atlas.a,0.0f);
                    float3 c1 = baked.sample(lightSampler,input.lightmapUV+stepUV,level(0.0f)).rgb;
                    float3 c2 = baked.sample(lightSampler,input.lightmapUV+2.0f*stepUV,level(0.0f)).rgb;
                    float3 c3 = baked.sample(lightSampler,input.lightmapUV+3.0f*stepUV,level(0.0f)).rgb;
                    light = PADBumpedLight(localN,false,c1,c2,c3,float3(1.0f),false);
                }
                diffuse = paint.rgb * light;
                alpha = paint.a;
            }
            float3 color = PADGlassLayers(reflectEnabled,refractEnabled,hasBase,r*glass.reflection.rgb,
                                          f*glass.refraction.rgb,combined,mask,diffuse);
            #else
            float3 color = reflected.sample(glassSampler,0.5f-0.5f*clip.xy/clip.w).rgb;
            float alpha = 1.0f;
            #endif
            return gmodWorldFogOutput(input,uniforms,color,alpha);
        }

        fragment float4 worldFragmentMain(
            constant PADProjectors &projector [[buffer(7)]],
            array<texture2d<float>,4> flashCookie [[texture(8)]],
            array<depth2d<float>,4> flashDepth [[texture(12)]],
            WorldVertexOutput input [[stage_in]],

            constant WorldUniforms &uniforms
                [[buffer(1)]]
        )
        {
            gmodApplyWorldClip(input, uniforms);
            float3 baseLinear = gmodDecodeDisplaySRGB(
                float3(0.48, 0.61, 0.72)
            );
            return gmodWorldFogOutput(
                input,
                uniforms,
                baseLinear * (gmodWorldEnvironmentLight(input.normal, uniforms) +
                    padProjectors(input.worldPosition,normalize(input.normal),true,projector,flashCookie,flashDepth)),
                1.0
            );
        }

        fragment float4 worldTexturedFragmentMain(
            texture2d<float> bumpMap [[texture(5)]],
            texture2d<float> bumpMap2 [[texture(6)]],
            texturecube<float> worldProbe [[texture(7)]],
            sampler normalSampler [[sampler(5)]],
            sampler normalSampler2 [[sampler(6)]],
            constant PADProjectors &projector [[buffer(7)]],
            array<texture2d<float>,4> flashCookie [[texture(8)]],
            array<depth2d<float>,4> flashDepth [[texture(12)]],
            WorldVertexOutput input [[stage_in]],

            constant WorldUniforms &uniforms
                [[buffer(1)]],

            constant WorldTerrainUniforms &terrain
                [[buffer(2)]],

            texture2d<float> baseTexture [[texture(0)]],

            texture2d<float> baseTexture2 [[texture(2)]],

            texture2d<float> detailTexture [[texture(3)]],

            texture2d<float> blendModulateTexture [[texture(4)]],

            sampler baseSampler [[sampler(0)]],

            sampler baseSampler2 [[sampler(2)]],

            sampler detailSampler [[sampler(3)]],

            sampler blendModulateSampler [[sampler(4)]]
        )
        {
            gmodApplyWorldClip(input, uniforms);
            if (terrain.mapping.w == 3.0f) {
                float2 uv = gmodTerrainUV(input.uv,terrain.base0,terrain.base1);
                PADPBRPixel p = padPBRRead(input,uv,uniforms.fogCameraEye.xyz,terrain.modulation.rgb,
                    terrain.envParams.xy,terrain.bump.x>0.5f,terrain.outlineColor.xyz,
                    baseTexture,bumpMap,bumpMap2,baseTexture2,detailTexture,
                    baseSampler,normalSampler,normalSampler2,baseSampler2,detailSampler);
                float opacity = padWorldOpacity(p.alpha,terrain);
                if (opacity < terrain.flags.z) discard_fragment();
                float3 ambient = uniforms.lightDirection.w>0.5f ? uniforms.ambientLinearRGB.rgb : float3(1);
                float3 color = padPBRLighting(p,input.worldPosition,true,false,ambient,float3(0),
                    terrain.envParams.z>0.5f,terrain.envParams.w>0.5f,worldProbe,
                    uniforms,projector,flashCookie,flashDepth);
                return padWorldSurfaceOutput(input,uniforms,terrain,color,opacity);
            }
            float blendFactor, reflectionAlpha;
            bool worldPass = projector.lights[0].options.x > 0.5f &&
                             terrain.flags.w < 0.5f && terrain.alphaOptions.w == 0.0f;
            float3 projectedAlbedo;
            float4 sample = gmodSampleTerrainBase(
                input,
                uniforms.waterFogSurfaceInverseRangeAndEnabled.z > 0.5f,
                terrain,
                baseTexture,
                baseTexture2,
                detailTexture,
                blendModulateTexture,
                baseSampler,
                baseSampler2,
                detailSampler,
                blendModulateSampler, blendFactor, reflectionAlpha, worldPass, projectedAlbedo
            );
            if (terrain.alphaOptions.w == 6.0f)
                return padCloudColor(input,uniforms,sample,terrain.alphaOptions.y>0.5f);
            if (padWorldOpacity(sample.a,terrain) < terrain.flags.z) discard_fragment();
            bool hasBump = terrain.bump.x > 0.5f;
            bool ssbump = terrain.bump.z > 0.5f;
            float4 normalSample = float4(0.5f,0.5f,1.0f,1.0f);
            if (hasBump && (terrain.envTint.w > 0.5f || projector.lights[0].options.x > 0.5f))
                normalSample = padWorldNormalSample(input,terrain,blendFactor,bumpMap,bumpMap2,normalSampler,
                                                    normalSampler2,detailTexture,detailSampler);
            float3 flashNormal = normalSample.rgb;
            if (worldPass && hasBump)
                flashNormal = padFlashNormal(input,terrain,flashNormal,bumpMap,bumpMap2,
                                             normalSampler,normalSampler2);
            float3 projected = float3(0.0f);
            for (int i=0; i<4; ++i) {
                if (projector.lights[i].options.x == 0.0f) break;
                if (projector.lights[i].tintAndWorld.w > 0.5f)
                    projected += padTerrainFlashlight(input,flashNormal,hasBump,ssbump,worldPass,
                        uniforms.fogCameraEye.xyz,projector.lights[i],flashCookie[i],flashDepth[i]);
            }
            float3 irradiance = terrain.flags.w > 0.5f ? float3(1.0f) :
                gmodWorldEnvironmentLight(input.normal, uniforms) + (worldPass ? float3(0.0f) : projected);
            if (terrain.alphaOptions.w == 4.0f) irradiance = mix(irradiance,float3(1),terrain.mapping.y);
            float3 litColor = sample.rgb * terrain.modulation.rgb * irradiance;
            if (terrain.emission.w > 0.5f)
                litColor = mix(litColor,terrain.emission.rgb * sample.rgb *
                    (terrain.alphaOptions.w >= 2.0f ? terrain.modulation.rgb : float3(1.0f)),sample.a);
            litColor += padWorldProbe(input,terrain,uniforms.fogCameraEye.xyz,normalSample,reflectionAlpha,
                                      worldProbe,bumpMap2,normalSampler2);
            litColor = gmodApplyDetailAfterLighting(
                input,
                terrain,
                detailTexture,
                detailSampler,
                litColor
            );
            // Fold ONE + ONE into the same pass, after the base material's
            // self illumination and post-light detail and before common fog.
            if (worldPass) litColor += projectedAlbedo * projected;
            float opacity = terrain.detailTint.w > 0.5f ? padWorldOpacity(sample.a,terrain) : 1.0f;
            return padWorldSurfaceOutput(input,uniforms,terrain,litColor,opacity);
        }

        fragment float4 worldLightmappedFragmentMain(
            constant PADProjectors &projector [[buffer(7)]],
            array<texture2d<float>,4> flashCookie [[texture(8)]],
            array<depth2d<float>,4> flashDepth [[texture(12)]],
            WorldVertexOutput input [[stage_in]],

            constant WorldUniforms &uniforms
                [[buffer(1)]],

            texture2d<float> lightmapTexture [[texture(1)]],

            sampler lightmapSampler [[sampler(1)]]
        )
        {
            gmodApplyWorldClip(input, uniforms);
            float3 baseLinear = gmodDecodeDisplaySRGB(
                float3(0.48, 0.61, 0.72)
            );
            float3 bakedLight = lightmapTexture.sample(
                lightmapSampler,
                input.lightmapUV
            ).rgb;
            return gmodWorldFogOutput(
                input,
                uniforms,
                baseLinear * (bakedLight + padProjectors(input.worldPosition,normalize(input.normal),true,projector,flashCookie,flashDepth)),
                1.0
            );
        }

        fragment float4 worldTexturedLightmappedFragmentMain(
            constant PADProjectors &projector [[buffer(7)]],
            array<texture2d<float>,4> flashCookie [[texture(8)]],
            array<depth2d<float>,4> flashDepth [[texture(12)]],
            WorldVertexOutput input [[stage_in]],

            constant WorldUniforms &uniforms
                [[buffer(1)]],

            constant WorldTerrainUniforms &terrain
                [[buffer(2)]],

            texture2d<float> baseTexture [[texture(0)]],

            texture2d<float> lightmapTexture [[texture(1)]],

            texture2d<float> baseTexture2 [[texture(2)]],

            texture2d<float> detailTexture [[texture(3)]],

            texture2d<float> blendModulateTexture [[texture(4)]],

            sampler baseSampler [[sampler(0)]],

            sampler lightmapSampler [[sampler(1)]],
            texture2d<float> bumpMap [[texture(5)]],
            texture2d<float> bumpMap2 [[texture(6)]],
            texturecube<float> worldProbe [[texture(7)]],
            sampler normalSampler [[sampler(5)]],
            sampler normalSampler2 [[sampler(6)]],

            sampler baseSampler2 [[sampler(2)]],

            sampler detailSampler [[sampler(3)]],

            sampler blendModulateSampler [[sampler(4)]]
        )
        {
            gmodApplyWorldClip(input, uniforms);
            if (terrain.mapping.w == 3.0f) {
                float2 uv = gmodTerrainUV(input.uv,terrain.base0,terrain.base1);
                PADPBRPixel p = padPBRRead(input,uv,uniforms.fogCameraEye.xyz,terrain.modulation.rgb,
                    terrain.envParams.xy,terrain.bump.x>0.5f,terrain.outlineColor.xyz,
                    baseTexture,bumpMap,bumpMap2,baseTexture2,detailTexture,
                    baseSampler,normalSampler,normalSampler2,baseSampler2,detailSampler);
                #ifdef PAD_SOURCE_COMMON
                float3 lightmapNormal = padPBRLightmapNormal(p.localNormal,input.normal,
                    dfdx(input.worldPosition),dfdy(input.worldPosition));
                #endif
                float opacity = padWorldOpacity(p.alpha,terrain);
                if (opacity < terrain.flags.z) discard_fragment();
                float4 lm = lightmapTexture.sample(lightmapSampler,input.lightmapUV);
                float3 ambient = lm.rgb;
                #ifdef PAD_SOURCE_COMMON
                if (lm.a>0.0f && lm.a<0.5f) {
                    float2 offset = float2(lm.a,0);
                    float3 a = lightmapTexture.sample(lightmapSampler,input.lightmapUV+offset,level(0.0f)).rgb;
                    float3 b = lightmapTexture.sample(lightmapSampler,input.lightmapUV+offset*2.0f,level(0.0f)).rgb;
                    float3 c = lightmapTexture.sample(lightmapSampler,input.lightmapUV+offset*3.0f,level(0.0f)).rgb;
                    ambient = PADBumpedLight(lightmapNormal,false,a,b,c,float3(1),false);
                }
                #endif
                float3 color = padPBRLighting(p,input.worldPosition,true,true,ambient,float3(0),
                    terrain.envParams.z>0.5f,terrain.envParams.w>0.5f,worldProbe,
                    uniforms,projector,flashCookie,flashDepth);
                return padWorldSurfaceOutput(input,uniforms,terrain,color,opacity);
            }
            float blendFactor, reflectionAlpha;
            bool worldPass = projector.lights[0].options.x > 0.5f &&
                             terrain.flags.w < 0.5f && terrain.alphaOptions.w == 0.0f;
            float3 projectedAlbedo;
            float4 base = gmodSampleTerrainBase(
                input,
                uniforms.waterFogSurfaceInverseRangeAndEnabled.z > 0.5f,
                terrain,
                baseTexture,
                baseTexture2,
                detailTexture,
                blendModulateTexture,
                baseSampler,
                baseSampler2,
                detailSampler,
                blendModulateSampler, blendFactor, reflectionAlpha, worldPass, projectedAlbedo
            );
            if (terrain.alphaOptions.w == 6.0f)
                return padCloudColor(input,uniforms,base,terrain.alphaOptions.y>0.5f);
            if (padWorldOpacity(base.a,terrain) < terrain.flags.z) discard_fragment();
            float4 atlas = lightmapTexture.sample(lightmapSampler,input.lightmapUV);
            float3 bakedLight = atlas.rgb;
            float4 normalSample = float4(0.5f,0.5f,1.0f,1.0f);
            float3 raw = normalSample.xyz;
            bool ssbump = terrain.bump.z > 0.5f;
            bool hasBump = terrain.bump.x > 0.5f;
            #ifdef PAD_SOURCE_COMMON
            // The base plane's alpha encodes the exact horizontal distance
            // between filtered HDR planes. Non-bump and white texels use 1.
            bool bakedBump = atlas.a > 0.0f && atlas.a < 0.5f;
            if (hasBump && (bakedBump || terrain.envTint.w > 0.5f || projector.lights[0].options.x > 0.5f)) {
                normalSample = padWorldNormalSample(input,terrain,blendFactor,bumpMap,bumpMap2,normalSampler,
                                                    normalSampler2,detailTexture,detailSampler);
                raw = normalSample.xyz;
            }
            if (hasBump && bakedBump && terrain.bump.x < 1.5f) {
                bool lod = terrain.flags.y > 0.5f;
                float3 n = ssbump ? raw : raw * 2.0f - 1.0f;
                float2 stepUV = float2(atlas.a,0.0f);
                float3 c1 = lightmapTexture.sample(lightmapSampler,input.lightmapUV+stepUV,level(0.0f)).rgb;
                float3 c2 = lightmapTexture.sample(lightmapSampler,input.lightmapUV+2.0f*stepUV,level(0.0f)).rgb;
                float3 c3 = lightmapTexture.sample(lightmapSampler,input.lightmapUV+3.0f*stepUV,level(0.0f)).rgb;
                float3 detail = float3(1.0f);
                if (terrain.controls.z > 0.5f && int(terrain.controls.y) == TCOMBINE_SSBUMP_BUMP) {
                    float2 detailUV = gmodTerrainUV(input.uv,terrain.detailRow0,terrain.detailRow1);
                    detail = 2.0f*terrain.detailTint.rgb*gmodSampleTerrainTexture(detailTexture,detailSampler,detailUV,lod).rgb;
                }
                bakedLight = PADBumpedLight(n,ssbump,c1,c2,c3,detail,terrain.alphaOptions.w >= 2.0f);
            }
            if (terrain.mapping.w == 2.0f) {
                float coordinate = PADWarpCoordinate(bakedLight);
                bakedLight *= 2.0f * detailTexture.sample(detailSampler,float2(coordinate,0.0f)).rgb;
            }
            #endif
            float3 flashNormal = normalSample.rgb;
            if (worldPass && hasBump)
                flashNormal = padFlashNormal(input,terrain,flashNormal,bumpMap,bumpMap2,
                                             normalSampler,normalSampler2);
            float3 projected = float3(0.0f);
            for (int i=0; i<4; ++i) {
                if (projector.lights[i].options.x == 0.0f) break;
                if (projector.lights[i].tintAndWorld.w > 0.5f)
                    projected += padTerrainFlashlight(input,flashNormal,hasBump,ssbump,worldPass,
                        uniforms.fogCameraEye.xyz,projector.lights[i],flashCookie[i],flashDepth[i]);
            }
            float3 irradiance = terrain.flags.w > 0.5f ? float3(1.0f) :
                bakedLight + (worldPass ? float3(0.0f) : projected);
            if (terrain.alphaOptions.w == 4.0f) irradiance = mix(irradiance,float3(1),terrain.mapping.y);
            float3 litColor = base.rgb * terrain.modulation.rgb * irradiance;
            if (terrain.emission.w > 0.5f)
                litColor = mix(litColor,terrain.emission.rgb * base.rgb *
                    (terrain.alphaOptions.w >= 2.0f ? terrain.modulation.rgb : float3(1.0f)),base.a);
            litColor += padWorldProbe(input,terrain,uniforms.fogCameraEye.xyz,normalSample,reflectionAlpha,
                                      worldProbe,bumpMap2,normalSampler2);
            litColor = gmodApplyDetailAfterLighting(
                input,
                terrain,
                detailTexture,
                detailSampler,
                litColor
            );
            // Fold ONE + ONE into the same pass, after the base material's
            // self illumination and post-light detail and before common fog.
            if (worldPass) litColor += projectedAlbedo * projected;
            float opacity = terrain.detailTint.w > 0.5f ? padWorldOpacity(base.a,terrain) : 1.0f;
            return padWorldSurfaceOutput(input,uniforms,terrain,litColor,opacity);
        }

        fragment float4 worldMissingMaterialFragmentMain(
            WorldVertexOutput input [[stage_in]],

            constant WorldUniforms &uniforms
                [[buffer(1)]]
        )
        {
            gmodApplyWorldClip(input, uniforms);
            float2 tile = floor(input.uv * 8.0);
            bool alternate = fmod(tile.x + tile.y, 2.0) != 0.0;
            float3 displayColor = alternate
                ? float3(0.92, 0.05, 0.72)
                : float3(0.06, 0.01, 0.05);
            return gmodWorldFogOutput(
                input,
                uniforms,
                gmodDecodeDisplaySRGB(displayColor),
                1.0
            );
        }

        float3 padStudioLight(float3 normal, constant WorldUniforms &uniforms,
                             constant DynamicEntityAppearance &a);

        float3 padStudioLight(float3 normal, constant WorldUniforms &uniforms,
                              constant DynamicEntityAppearance &a)
        {
            #ifdef PAD_SOURCE_COMMON
            float3 n = normalize(normal);
            float3 ambient = uniforms.ambientLinearRGB.xyz;
            if (a.flags.x > 0.5f) {
                // Metal world coordinates are (-sourceY, sourceZ, -sourceX).
                ambient = PADStudioAmbient(float3(-n.z,-n.x,n.y),
                    a.positiveX.xyz,a.negativeX.xyz,a.positiveY.xyz,a.negativeY.xyz,
                    a.positiveZ.xyz,a.negativeZ.xyz);
            }
            if (uniforms.lightDirection.w < 0.5f)
                return a.flags.x > 0.5f ? ambient : float3(1.0f);
            float diffuse = PADStudioCosine(n, normalize(uniforms.lightDirection.xyz), a.flags.y > 0.5f);
            return ambient + uniforms.directLinearRGB.xyz * diffuse;
            #else
            return gmodWorldEnvironmentLight(normal, uniforms);
            #endif
        }

        struct PADStudioVertex
        {
            float4 position, normal, tangent, weights;
            uint4 joints;
            float2 uv;
        };
        struct PADStudioOutput
        {
            float4 position [[position]];
            float3 worldPosition;
            float3 normal;
            float3 tangent, binormal;
            float2 uv, iris;
            float3 modelForward;
        };
        struct PADStudioCoordinates {
            float4 base0, base1, detail0, detail1;
        };

        inline float2 padStudioUV(float2 uv, float4 row0, float4 row1) {
            float3 p = float3(uv, 1.0f);
            return float2(dot(row0.xyz, p), dot(row1.xyz, p));
        }

        struct PADStudioParameters
        {
            float4 eyeAndAlpha, phong, fresnel, tint, environment, rim;
            float4 surfaceFlags, emission, glow, envControl, specular, detailParams, warps, detailTint;
            PADStudioCoordinates coordinates;
        };

        inline float3 padStudioTransform(float4 x, float4 y, float4 z, float4 value)
        {
            return float3(-dot(y,value),dot(z,value),-dot(x,value));
        }

        inline PADStudioOutput padSkinStudioVertex(
            const device PADStudioVertex *src, constant WorldUniforms &uniforms,
            constant float4 *bones, uint index)
        {
            PADStudioVertex v = src[index];
            uint3 j = v.joints.xyz * 3u;
            float4 r[3];
            for (uint k=0; k<3; ++k) {
                #ifdef PAD_SOURCE_COMMON
                r[k] = PADStudioBlendRow(bones[j.x+k],bones[j.y+k],bones[j.z+k],v.weights.xyz);
                #else
                r[k] = bones[j.x+k]*v.weights.x + bones[j.y+k]*v.weights.y + bones[j.z+k]*v.weights.z;
                #endif
            }
            PADStudioOutput o;
            o.worldPosition = padStudioTransform(r[0],r[1],r[2],v.position);
            o.position = uniforms.viewProjection * float4(o.worldPosition,1);
            o.normal = padStudioUnit(padStudioTransform(r[0],r[1],r[2],v.normal));
            o.tangent = padStudioUnit(padStudioTransform(r[0],r[1],r[2],float4(v.tangent.xyz,0)));
            o.binormal = padStudioUnit(cross(o.normal,o.tangent)) * v.tangent.w;
            o.uv = v.uv;
            o.iris = v.tangent.w > 1.5f ? v.tangent.xy : v.uv;
            o.modelForward = padStudioTransform(r[0],r[1],r[2],float4(1,0,0,0));
            if (v.tangent.w > 1.5f) { o.tangent = float3(0); o.binormal = float3(0); }
            return o;
        }

        vertex PADStudioOutput padStudioVertexMain(
            const device PADStudioVertex *src [[buffer(0)]],
            constant WorldUniforms &uniforms [[buffer(1)]],
            constant float4 *bones [[buffer(2)]],
            constant float4 &warp [[buffer(3)]],
            uint index [[vertex_id]])
        {
            PADStudioOutput result = padSkinStudioVertex(src,uniforms,bones,index);
            result.worldPosition = padVortWarp(result.worldPosition,warp.xyz,1.0f-warp.w);
            result.position = uniforms.viewProjection * float4(result.worldPosition,1);
            return result;
        }
        vertex WorldVertexOutput padStudioRefractVertexMain(
            const device PADStudioVertex *src [[buffer(0)]],
            constant WorldUniforms &uniforms [[buffer(1)]],
            constant float4 *bones [[buffer(2)]],
            uint index [[vertex_id]])
        {
            PADStudioOutput skin = padSkinStudioVertex(src,uniforms,bones,index);
            WorldVertexOutput output = {};
            output.position = skin.position;
            output.worldPosition = skin.worldPosition;
            output.lightmapUV.x = padLegacyCoreChord(uniforms.fogCameraEye.xyz,skin.worldPosition);
            output.normal = skin.normal;
            output.seamlessWeights = skin.modelForward;
            output.studioTangent = skin.tangent;
            output.studioBinormal = skin.binormal;
            output.uv = skin.uv;
            return output;
        }
        // eye_refract_ps2x: the cornea map occupies twice the width of
        // the iris UVs. The blue channel drives the signed parallax offset.
        inline float3 padModulateColor(float4 sampleColor, float4 vertexColor, float fog, bool twice) {
            float4 c = saturate(sampleColor * vertexColor);
            // The supplied DX9 shader uploads grey for both MOD2X permutations.
            float3 tint = mix(float3(0.5f),c.rgb,c.a);
            return mix(tint,float3(twice ? 0.5f : 1.0f),saturate(fog));
        }
        inline float padTeethAttenuation(float3 geometricNormal, float3 forward, float factor) {
            return factor * saturate(dot(geometricNormal,forward));
        }
        inline float padTeethExponent(float exponent, float normalAlpha) {
            return exponent == 0.0f ? mix(1.0f,150.0f,normalAlpha) : exponent;
        }

        inline float2 padEyeParallax(float3 ray, float depth, float strength) {
            float2 shift = ray.xy * (depth * strength) / max(1.0f-ray.z,1.0e-6f);
            return float2(-shift.x, shift.y);
        }
        inline float2 padPupilUV(float2 uv, float dilation) {
            float2 d = uv - 0.5f;
            float border = saturate(length(d) / 0.2f);
            return 0.5f + d * mix(1.0f,border,saturate(dilation)*2.5f-1.25f);
        }
        inline float padIrisResponse(float3 irisN, float3 light) {
            float3 l = normalize(float3(light.xy*0.5f,max(-light.z,0.5f)));
            float cone = 1.0f - saturate((-light.z-0.25f)/0.75f);
            return 0.5f * pow(abs(dot(irisN,l)),6.0f) * pow(cone,4.0f);
        }

        inline float4 padShadeStudio(sampler surface,
            constant PADProjectors &projector,
            array<texture2d<float>,4> flashCookie,
            array<depth2d<float>,4> flashDepth,
            PADStudioOutput studio,
            constant WorldUniforms &uniforms,
            constant DynamicEntityAppearance &appearance,
            constant PADStudioParameters &params,
            texture2d<float> albedo,
            texture2d<float> bump,
            texture2d<float> gloss,
            texture2d<float> envMask,
            texturecube<float> envCube,
            texture2d<float> selfIllumMap,
            texture2d<float> detailMap,
            texture2d<float> diffuseRamp,
            texture2d<float> phongRamp)
        {
            WorldVertexOutput input = {};
            input.position = studio.position;
            input.worldPosition = studio.worldPosition;
            input.normal = studio.normal;
            input.uv = studio.uv;
            input.lightmapUV = float2(0);
            input.displacementAlpha = 0;
            gmodApplyWorldClip(input,uniforms);
            float2 baseUV = padStudioUV(studio.uv, params.coordinates.base0, params.coordinates.base1);
            if (params.detailTint.w == 6.0f) {
                float3 tint = params.tint.rgb * gmodDecodeDisplaySRGB(appearance.displayRGBAndAlpha.rgb);
                float3 maps = float3(params.phong.w,params.detailTint.y,params.detailTint.x);
                PADPBRPixel p = padPBRRead(input,baseUV,params.eyeAndAlpha.xyz,tint,params.detailParams.xy,
                    params.phong.z>0.5f,maps,albedo,bump,gloss,selfIllumMap,detailMap,
                    surface,surface,surface,surface,surface);
                if (p.alpha < params.surfaceFlags.x) discard_fragment();
                float3 ambient = uniforms.lightDirection.w>0.5f ? uniforms.ambientLinearRGB.rgb : float3(1);
                float3 reflected = ambient;
                #ifdef PAD_SOURCE_COMMON
                if (appearance.flags.x > 0.5f) {
                    float3 n = p.normal;
                    float3 r = reflect(-p.view,n);
                    ambient = PADStudioAmbient(float3(-n.z,-n.x,n.y),
                        appearance.positiveX.xyz,appearance.negativeX.xyz,appearance.positiveY.xyz,
                        appearance.negativeY.xyz,appearance.positiveZ.xyz,appearance.negativeZ.xyz);
                    reflected = PADStudioAmbient(float3(-r.z,-r.x,r.y),
                        appearance.positiveX.xyz,appearance.negativeX.xyz,appearance.positiveY.xyz,
                        appearance.negativeY.xyz,appearance.positiveZ.xyz,appearance.negativeZ.xyz);
                }
                #endif
                float3 color = padPBRLighting(p,input.worldPosition,false,false,ambient,reflected,
                    params.detailTint.z>0.5f,any(params.environment.rgb>0.0f),envCube,
                    uniforms,projector,flashCookie,flashDepth);
                float alpha = params.surfaceFlags.y * (params.eyeAndAlpha.w>0.5f ? p.alpha : 1.0f);
                if (params.coordinates.base1.w>0.5f) return float4(color,alpha);
                return gmodWorldFogOutput(input,uniforms,color,alpha);
            }
            float4 base = albedo.sample(surface,baseUV);
            // unlittwotexture_ps2x multiplies both sRGB-decoded samples and
            // diffuse modulation. Its output alpha is one on DX9.
            bool twoTexture = params.coordinates.detail1.w > 0.5f;
            float4 detailColor = float4(1);
            if (params.detailTint.w == 5.0f) {
                // Modulate uses raw texture and vertex multipliers in both passes.
                float4 tint = float4(params.tint.rgb * appearance.displayRGBAndAlpha.rgb, params.surfaceFlags.y);
                if (base.a * tint.a < params.surfaceFlags.x) discard_fragment();
                float fog = params.detailParams.y > 0.5f ? 0.0f : gmodWorldFogFactor(input,uniforms);
                return float4(padModulateColor(base,tint,fog,params.detailParams.x > 1.5f),1);
            }
            bool teeth = params.detailTint.w > 3.5f;
            bool eye = params.detailTint.w > 0.5f && !teeth;
            if (!eye && params.detailParams.w > 0.5f) {
                float2 uv = padStudioUV(studio.uv, params.coordinates.detail0, params.coordinates.detail1);
                detailColor = detailMap.sample(surface,uv * params.detailParams.x);
                if (twoTexture) {
                    base.rgb *= detailColor.rgb;
                }
                #ifdef PAD_SOURCE_COMMON
                else {
                    detailColor = PADVertexDetail(detailColor,params.detailTint.rgb);
                    base = TextureCombine(base,detailColor,int(params.detailParams.y),params.detailParams.z);
                }
                #endif
            }
            if (base.a < params.surfaceFlags.x) discard_fragment();
            float3 n = padStudioUnit(studio.normal);
            float mask = 1.0f;
            if (!eye && params.phong.z > 0.5f && (params.warps.w < 0.5f || params.fresnel.w < 0.5f)) {
                float4 texel = bump.sample(surface,baseUV);
                mask = texel.a;
                float3 ts = 2.0f*texel.rgb-1.0f;
                float3 mapped = ts.x*studio.tangent + ts.y*studio.binormal + ts.z*studio.normal;
                if (dot(mapped,mapped) > 1.0e-20f) n = normalize(mapped);
            }
            float3 toEye = params.eyeAndAlpha.xyz - studio.worldPosition;
            float3 view = toEye * rsqrt(max(dot(toEye,toEye),1.0e-12f));
            float3 modulation = params.tint.rgb * gmodDecodeDisplaySRGB(appearance.displayRGBAndAlpha.rgb);
            float3 diffuse = base.rgb * modulation;
            #ifdef PAD_SOURCE_COMMON
            if (params.surfaceFlags.w > 0.5f)
                diffuse = PADBlendTint(base, modulation, params.specular.w);
            #endif
            float3 projected = float3(0.0f);
            float3 perLight[4] = {};
            for (int i=0; i<4; ++i) {
                if (params.surfaceFlags.z > 0.5f || params.environment.w < -0.5f ||
                    projector.lights[i].options.x == 0.0f) break;
                float lambert = params.coordinates.detail0.w > 0.5f ? 1.0f : -1.0f;
                perLight[i] = padProjectedLight(studio.worldPosition,n,lambert,projector.lights[i],flashCookie[i],flashDepth[i]);
                projected += perLight[i];
            }
            float3 lightTerm = padStudioLight(n,uniforms,appearance);
            if (teeth) {
                // teeth_vs20 and teeth_bump_vs20 use the unperturbed normal
                // for mouth closure. Bump alpha only drives the exponent if
                // the material explicitly supplies a zero exponent.
                float3 forward = params.detailParams.z > 0.5f ? padStudioUnit(studio.modelForward)
                                                              : params.detailTint.xyz;
                float mouth = padTeethAttenuation(padStudioUnit(studio.normal),forward,params.detailParams.x);
                float3 gloss = float3(0);
                bool bumped = params.phong.z > 0.5f;
                if (bumped && uniforms.lightDirection.w > 0.5f) {
                    float3 light = padStudioUnit(uniforms.lightDirection.xyz);
                    float power = padTeethExponent(params.detailParams.y,mask);
                    float response = pow(saturate(dot(reflect(-view,n),light)),power);
                    gloss = uniforms.directLinearRGB.xyz * (response * base.a);
                }
                float3 result = mouth * (gloss + diffuse * (lightTerm + projected));
                return gmodWorldFogOutput(input,uniforms,result,bumped ? 1.0f : base.a);
            }
            if (eye) {
                constexpr sampler ocularSampler(coord::normalized,address::clamp_to_edge,filter::linear,mip_filter::linear);
                // Static and skinned vertices share a projected coordinate.
                // Recover the socket axes from the projected mesh instead
                // of using the unrelated ambient occlusion texture frame.
                float2 dx = dfdx(studio.iris), dy = dfdy(studio.iris);
                float3 px = dfdx(studio.worldPosition), py = dfdy(studio.worldPosition);
                float handed = dx.x*dy.y-dx.y*dy.x < 0.0f ? -1.0f : 1.0f;
                float3 up = padStudioUnit((px*dy.x - py*dx.x)*handed);
                float3 side = padStudioUnit((py*dx.y - px*dy.y)*handed);
                float3 color;
                float alpha = params.surfaceFlags.y;
                if (params.detailTint.w < 1.5f) {
                    float4 iris = detailMap.sample(ocularSampler,studio.iris);
                    float3 bent = padStudioUnit(n - 0.5f*dot(n,up)*up);
                    color = mix(base.rgb,iris.rgb,iris.a) * (padStudioLight(bent,uniforms,appearance)+projected);
                    alpha *= base.a;
                } else {
                    float3 tangent = padStudioUnit(cross(up,n));
                    float3 bitangent = padStudioUnit(cross(n,tangent));
                    float3x3 frame = float3x3(tangent,bitangent,n);
                    float3 ray = -view * frame;
                    float4 cornea = bump.sample(ocularSampler,studio.iris);
                    float2 shift = padEyeParallax(ray,cornea.b,params.detailParams.x);
                    float2 sphere = studio.iris*0.5f + 0.25f;
                    float noise = albedo.sample(ocularSampler,sphere + shift*0.5f).a;
                    float2 pupil = padPupilUV(sphere-shift,params.detailParams.z);
                    float3 iris = albedo.sample(ocularSampler,pupil).rgb + noise*0.1f;
                    float3 localN = normalize(float3((cornea.rg-0.5f)*params.detailParams.y + noise*0.1f,1.0f));
                    float3 irisN = float3(-2.5f*localN.xy,localN.z);
                    float3 reflected = reflect(-view,padStudioUnit(frame * localN));
                    float3 bent = padStudioUnit(n - 0.5f*dot(n,side)*side);
                    float3 lighting = padStudioLight(bent,uniforms,appearance) + projected;
                    float3 ao = params.detailTint.w > 2.5f ? detailMap.sample(ocularSampler,studio.uv).rgb : float3(1);
                    lighting *= mix(params.detailTint.rgb,float3(1.0f),ao);
                    float3 reflection = float3(0);
                    if (any(params.environment.rgb > 0.0f)) {
                        reflection = envCube.sample(ocularSampler,float3(-reflected.z,-reflected.x,reflected.y)).rgb *
                                     params.detailParams.w;
                    }
                    float ambient = dot(uniforms.ambientLinearRGB.rgb,float3(1.0f/3.0f));
                    float3 caustic = float3(0.5f*saturate(dot(irisN,-ray))*ambient);
                    float3 highlight = float3(0);
                    for (int k=0;k<5;k++) {
                        float3 L, energy;
                        if (k==0) {
                            if (uniforms.lightDirection.w < 0.5f) continue;
                            L = padStudioUnit(uniforms.lightDirection.xyz);
                            energy = uniforms.directLinearRGB.rgb;
                        } else {
                            if (!any(perLight[k-1] > 0.0f)) continue;
                            L = padStudioUnit(projector.lights[k-1].originAndFar.xyz-studio.worldPosition);
                            energy = perLight[k-1];
                        }
                        caustic += energy * padIrisResponse(irisN,L*frame);
                        highlight += energy * pow(saturate(dot(reflected,L)),128.0f);
                    }
                    color = iris*(lighting + caustic*cornea.a) + reflection*lighting + highlight;
                }
                return gmodWorldFogOutput(input,uniforms,color*modulation,alpha);
            }
            #ifdef PAD_SOURCE_COMMON
            constexpr sampler ramp(coord::normalized,address::clamp_to_edge,filter::linear);
            float fresnel = PADStudioFresnel(n,view,params.fresnel.xyz);
            float specMask = params.fresnel.w > 0.5f ? base.a : mask;
            if (params.warps.x > 0.5f && uniforms.lightDirection.w > 0.5f) {
                float3 direct = normalize(uniforms.lightDirection.xyz);
                float coordinate = PADSkinWarpCoordinate(n,direct,appearance.flags.y>0.5f);
                float3 warped = 2.0f * diffuseRamp.sample(ramp,float2(coordinate,0.0f)).rgb;
                lightTerm += uniforms.directLinearRGB.xyz * (warped - PADStudioCosine(n,direct,appearance.flags.y>0.5f));
            }
            #endif
            float3 color = params.surfaceFlags.z > 0.5f ? diffuse : diffuse * lightTerm;
            #ifdef PAD_SOURCE_COMMON
            if (params.emission.w > 3.5f) {
                color = PADEnvMaskEmission(color,diffuse,params.emission.rgb,envMask.sample(surface,baseUV));
            } else if (params.emission.w > 2.5f) {
                color = PADSelfIllumFresnel(color,base,diffuse,padStudioUnit(studio.normal),view,
                                              params.glow,params.emission.rgb);
            } else if (params.emission.w > 0.5f) {
                float3 m = params.emission.w > 1.5f ? selfIllumMap.sample(surface,baseUV).rgb : base.aaa;
                color = PADSelfIllum(color,params.emission.rgb,diffuse,m);
            }
            if (!twoTexture && params.detailParams.w > 0.5f)
                color = TextureCombinePostLighting(color,detailColor,int(params.detailParams.y),params.detailParams.z);
            #endif
            // A projected light is a separate additive pass. Self-illumination
            // and post-lighting detail must not attenuate its contribution.
            color += diffuse * projected;
            if (params.environment.w < -0.5f) {
                // vertexlit_and_unlit_generic_ps2x uses Source reflection XY
                // directly, without a [0,1] remap, color mask or cube tint.
                float3 r = padStudioUnit(reflect(-view,n));
                float3 sphere = envMask.sample(surface,float2(-r.z,-r.x)).rgb;
                float3 lit = params.surfaceFlags.z > 0.5f ? float3(1) : lightTerm;
                color += 0.5f * sphere * modulation * lit;
            } else if (any(params.environment.rgb > 0.0f)) {
                float3 r = reflect(-view,n);
                constexpr sampler probeFilter(coord::normalized,address::clamp_to_edge,filter::linear,mip_filter::linear);
                float3 reflection = envCube.sample(probeFilter,float3(-r.z,-r.x,r.y)).rgb;
                float3 m = params.environment.w > 0.5f ? envMask.sample(surface,baseUV).rgb : float3(1.0f);
                if (params.tint.w > 0.5f) m *= mask;
                if (params.envControl.z > 0.5f) m *= 1.0f - base.a;
                #ifdef PAD_SOURCE_COMMON
                if (params.warps.w > 0.5f) {
                    m = float3(PADSkinEnvironment(base.a,specMask,params.tint.w,params.envControl.w,
                        params.emission.w == 3.0f,params.warps.z,fresnel));
                }
                #endif
                float3 reflected = params.environment.rgb * reflection * m;
                #ifdef PAD_SOURCE_COMMON
                if (params.warps.w < 0.5f)
                    reflected = PADEnvMapAdjust(reflected,params.envControl.x,params.envControl.y);
                #endif
                // Only the foreground pass supplies reflection occlusion in w.
                // Keep self-illumination, unlit overlays and projected lights independent.
                if (params.surfaceFlags.z < 0.5f) reflected *= 1.0f - uniforms.directLinearRGB.w;
                color += reflected;
            }
            #ifdef PAD_SOURCE_COMMON
            if (params.phong.x > 0.0f || params.rim.x > 0.0f) {
                // Skin binds TEXTURE_WHITE when no exponent map is present.
                // FASTPATH_NOBUMP alone takes max(constantExponent, 0).
                float4 ex = params.phong.w > 0.5f ? gloss.sample(surface,baseUV) : float4(1);
                float power = params.phong.y;
                bool fastNoBump = params.rim.w > 0.5f;
                if (!fastNoBump && power <= 0.0f) power = 1.0f + 149.0f * ex.r;
                bool doWarp = params.warps.y > 0.5f;
                float multiplier = specMask * params.phong.x * (doWarp ? 1.0f : fresnel);
                float rim = PADStudioRimFresnel(n,view) * (params.rim.z > 0.5f ? ex.a : 1.0f);
                float3 spec = float3(0);
                if (uniforms.lightDirection.w > 0.5f) {
                    float3 light = normalize(uniforms.lightDirection.xyz);
                    float3 direct = uniforms.directLinearRGB.xyz;
                    spec = PADStudioSpecular(n,light,max(power,0.0f),view,direct) * multiplier;
                    if (doWarp) {
                        float exponent = PADFlashlightSpecular(n,light,max(power,0.0f),view);
                        spec *= phongRamp.sample(ramp,float2(exponent,fresnel)).rgb;
                    }
                    if (params.rim.x > 0.0f)
                        spec = max(spec,PADStudioSpecular(n,light,params.rim.y,view,direct)*rim);
                }
                if (params.rim.x > 0.0f && appearance.flags.x > 0.5f) {
                    float3 rimAmbient = PADStudioAmbient(float3(-view.z,-view.x,view.y),
                        appearance.positiveX.xyz,appearance.negativeX.xyz,
                        appearance.positiveY.xyz,appearance.negativeY.xyz,
                        appearance.positiveZ.xyz,appearance.negativeZ.xyz);
                    spec += rimAmbient * params.rim.x * saturate(rim*n.y);
                }
                for (int i=0; i<4; ++i) {
                    if (!any(perLight[i] > 0.0f)) continue;
                    float3 L = normalize(projector.lights[i].originAndFar.xyz - studio.worldPosition);
                    float exponent = PADFlashlightSpecular(n,L,max(power,0.0001f),view);
                    float3 term = perLight[i] * exponent;
                    if (doWarp) term *= phongRamp.sample(ramp,float2(exponent,fresnel)).rgb;
                    spec += term * multiplier;
                }
                color += spec * PADPhongTint(base,ex,params.specular.rgb);
            }
            #endif
            float alpha = twoTexture ? 1.0f : params.surfaceFlags.y * (params.eyeAndAlpha.w > 0.5f ? base.a : 1.0f);
            float4 result = gmodWorldFogOutput(input,uniforms,color,alpha);
            if (params.coordinates.base1.w > 0.5f) result.rgb = color;
            return result;
        }

        // emissive_scroll_blended_pass_ps2x reads raw mesh UVs. The flow
        // map stores unsigned absolute coordinates, not normal displacements.
        struct PADEmissive { float4 tintStrength, scroll; };
        inline float4 padEmissiveScroll(float2 uv, constant PADEmissive &fx,
            texture2d<float> base, texture2d<float> flow, texture2d<float> light) {
            constexpr sampler tile(coord::normalized, address::repeat, filter::linear, mip_filter::linear);
            float2 coord = flow.sample(tile,uv).xy + fx.scroll.xy;
            float3 rgb = base.sample(tile,uv).rgb * light.sample(tile,coord).rgb;
            return float4(rgb * fx.tintStrength.rgb * fx.tintStrength.a, 0.0f);
        }

        fragment float4 padRigidEmissiveMain(WorldVertexOutput input [[stage_in]],
            constant PADEmissive &fx [[buffer(3)]], texture2d<float> base [[texture(0)]],
            texture2d<float> flow [[texture(1)]], texture2d<float> light [[texture(2)]]) {
            return padEmissiveScroll(input.uv,fx,base,flow,light);
        }

        fragment float4 padRigEmissiveMain(PADStudioOutput input [[stage_in]],
            constant PADEmissive &fx [[buffer(3)]], texture2d<float> base [[texture(0)]],
            texture2d<float> flow [[texture(1)]], texture2d<float> light [[texture(2)]]) {
            return padEmissiveScroll(input.uv,fx,base,flow,light);
        }

        fragment float4 padStudioFragmentMain(
            constant PADProjectors &projector [[buffer(7)]],
            array<texture2d<float>,4> flashCookie [[texture(8)]],
            array<depth2d<float>,4> flashDepth [[texture(12)]],
            PADStudioOutput studio [[stage_in]],
            constant WorldUniforms &uniforms [[buffer(1)]],
            constant DynamicEntityAppearance &appearance [[buffer(2)]],
            constant PADStudioParameters &params [[buffer(3)]],
            texture2d<float> albedo [[texture(0)]],
            texture2d<float> bump [[texture(1)]],
            texture2d<float> gloss [[texture(2)]],
            texture2d<float> envMask [[texture(3)]],
            texturecube<float> envCube [[texture(4)]],
            texture2d<float> selfIllumMap [[texture(5)]],
            texture2d<float> detailMap [[texture(6)]],
            texture2d<float> diffuseRamp [[texture(7)]],
            texture2d<float> phongRamp [[texture(16)]])
        {
            constexpr sampler surface(coord::normalized,address::repeat,filter::linear);
            return padShadeStudio(surface, projector, flashCookie, flashDepth, studio,
                uniforms, appearance, params, albedo, bump, gloss, envMask, envCube,
                selfIllumMap, detailMap, diffuseRamp, phongRamp);
        }

        inline PADStudioOutput padSingleBoneSurface(WorldVertexOutput input)
        {
            PADStudioOutput studio;
            studio.worldPosition = input.worldPosition;
            studio.normal = input.normal;
            studio.modelForward = input.seamlessWeights;
            studio.position = input.position;
            studio.uv = input.uv;
            studio.iris = input.displacementAlpha > 0.5f ? input.lightmapUV : input.uv;
            studio.tangent = input.studioTangent;
            studio.binormal = input.studioBinormal;
            return studio;
        }

        struct PADStudioRefraction {
            float4 tintAmount, environmentContrast, eyeSaturation, flowTime;
            float4 primary0, primary1, secondary0, secondary1;
            float4 viewport, modulation, options, sampleRect;
        };

        // Core DX9 traces the camera ray through its map-space sphere.
        // y is coverage. Clamp the discriminant before sqrt on a miss.
        inline float2 padCoreThickness(float3 sourceEye, float3 sourcePoint) {
            float3 center = float3(2688.0f,12139.0f,5170.0f);
            float3 local = sourcePoint - center;
            float3 ray = sourcePoint - sourceEye;
            float3 origin = sourceEye - center;
            float axis = dot(ray,ray);
            if (axis <= 1.0e-12f) return float2(0.0f);
            float3 perpendicular = cross(origin,ray);
            float chord = 1.1025f * dot(local,local) - dot(perpendicular,perpendicular) / axis;
            return float2(sqrt(max(chord,0.0f)) / 215.0f, chord >= 0.0f ? 1.0f : 0.0f);
        }

        inline float3 padRefractProbe(float3 reflection, float3 tint, float alpha,
                                      float contrast, float saturation) {
            float3 light = reflection * tint * alpha;
            light = mix(light,light * light,contrast);
            float gray = dot(light,float3(0.299f,0.587f,0.114f));
            return mix(float3(gray),light,saturation);
        }

        // Map view-local UVs into the portion copied by this pass. Clamp each
        // linear tap to the first/last texel center so blur and displacement
        // cannot read another viewport or a previous, larger render target.
        inline float4 padRefractTap(texture2d<float> image, float2 uv, float4 rect) {
            constexpr sampler screen(coord::normalized,address::clamp_to_edge,filter::linear);
            float2 texel = 0.5f / float2(image.get_width(),image.get_height());
            float2 margin = min(texel,rect.zw * 0.5f);
            return image.sample(screen,rect.xy + clamp(uv * rect.zw,margin,rect.zw-margin));
        }

        inline float3 padRefractBackground(texture2d<float> image, float2 p, float4 rect, bool blur) {
            if (!blur) return padRefractTap(image,p,rect).rgb;
            float2 d = float2(-0.5f,1.0f) / 512.0f;
            return (4.0f * padRefractTap(image,p+d.xx,rect).rgb +
                    2.0f * padRefractTap(image,p+d.yx,rect).rgb +
                    2.0f * padRefractTap(image,p+d.xy,rect).rgb +
                           padRefractTap(image,p+d.yy,rect).rgb) / 9.0f;
        }

        inline float2 padDuDv(float2 value, bool signedUV) {
            return signedUV ? max((value * 255.0f - 128.0f)/127.0f,float2(-1.0f))
                            : value * 2.0f - 1.0f;
        }

        inline float4 padProjectedFog(WorldVertexOutput input, constant WorldUniforms &uniforms,
                                      constant PADStudioRefraction &fx, float3 rgb, float alpha) {
            float4 color = gmodWorldFogOutput(input,uniforms,rgb,alpha);
            if (fx.secondary1.w > 0.5f) color.a = saturate(alpha);
            return color;
        }

        // Both Cloak variants and Aftershock sample the projected scene
        // through the same bounded footprint. Standalone Cloak uses seven taps.
        inline float3 padProjectedBlur(texture2d<float> background, float2 center, float4 rect,
                                       float radius, bool seven) {
            constexpr float2 taps[] = {
                float2(-0.0876f,0.9703f), float2(0.4802f,0.5651f),
                float2(0.1851f,0.1580f), float2(-0.2616f,-0.0617f),
                float2(-0.5477f,-0.6603f), float2(-0.5325f,0.0711f),
                float2(-0.0751f,-0.8954f), float2(0.6384f,0.4054f)
            };
            float3 rgb = padRefractTap(background,center,rect).rgb;
            uint count = seven ? 6u : 8u;
            for (uint i=0; i<count; ++i)
                rgb += padRefractTap(background,center+taps[i]*radius,rect).rgb;
            return rgb / float(count+1u);
        }

        inline float4 padCloakComposite(float3 scene, float3 tint, float fresnel, float factor, bool standalone) {
            float mask = 1.0f - smoothstep(0.4f,0.425f,mix(1.0f,fresnel-1.35f,factor));
            if (standalone) {
                float tintWeight = smoothstep(0.4f,0.425f,mix(1.0f,fresnel-1.1f,factor));
                scene *= mix(float3(1),tint,0.7f*tintWeight);
            } else {
                scene *= mix(fresnel*0.4f+0.8f,1.0f,factor*factor);
                scene *= mix(tint,float3(1),saturate((factor-0.75f)*4.0f));
            }
            return float4(scene,mask);
        }

        fragment float4 padStudioRefractFragmentMain(
            WorldVertexOutput input [[stage_in]],
            constant WorldUniforms &uniforms [[buffer(1)]],
            constant PADStudioRefraction &fx [[buffer(4)]],
            texture2d<float> background [[texture(0)]],
            texture2d<float> normalMap [[texture(1)]],
            texture2d<float> secondary [[texture(2)]],
            texture2d<float> displacement [[texture(3)]],
            texturecube<float> envCube [[texture(4)]],
            texture2d<float> tintMap [[texture(5)]],
            texture2d<float> flowMap [[texture(6)]],
            texture2d<float> coreColor [[texture(7)]])
        {
            gmodApplyWorldClip(input,uniforms);
            constexpr sampler repeatMap(coord::normalized,address::repeat,filter::linear,mip_filter::linear);
            constexpr sampler probeSampler(coord::normalized,address::clamp_to_edge,filter::linear,mip_filter::linear);
            uint mode = uint(fx.options.x);
            uint maps = uint(fx.options.y);
            bool core = mode == 2u || mode == 3u;
            bool flow = core && (maps & 64u) != 0u;
            float alphaTest = fx.secondary0.w;
            bool foreground = fx.viewport.z > 0.5f;
            float2 projected = (input.position.xy - float2(fx.primary0.w,fx.primary1.w)) * fx.viewport.xy;
            float2 st = padStudioUV(input.uv,fx.primary0,fx.primary1);
            if (mode == 20u || mode == 21u) {
                bool standalone = mode == 20u;
                float factor = saturate(fx.eyeSaturation.w);
                float3 n = padStudioUnit(input.normal);
                float3 warped = n;
                if ((maps & 2u) != 0u) {
                    float3 local = normalMap.sample(repeatMap,st).xyz*2.0f-1.0f;
                    float3 world = local.x*input.studioTangent + local.y*input.studioBinormal + local.z*n;
                    if (dot(world,world) > 1.0e-10f) warped = normalize(world);
                }
                float3 eye = padStudioUnit(fx.eyeSaturation.xyz-input.worldPosition);
                float fresnel = 1.0f - saturate(dot(standalone ? warped : n,eye));
                float2 offset = (uniforms.viewProjection*float4(warped,0.0f)).xy;
                float2 center = projected + offset*(fx.tintAmount.w*(1.0f-factor));
                float3 scene = padProjectedBlur(background,center,fx.sampleRect,0.05f*(1.0f-factor),standalone);
                float3 tint = fx.tintAmount.rgb;
                if (standalone) {
                    float2 uv = padStudioUV(input.uv,fx.secondary0,fx.secondary1);
                    tint = secondary.sample(repeatMap,uv).rgb;
                }
                float4 color = padCloakComposite(scene,tint,fresnel,factor,standalone);
                return foreground ? gmodWorldOutput(color.rgb,color.a) : color;
            }
            if (mode == 7u || mode == 8u) {
                // Refract_ps11 / Core_ps11 use texbem. Normal-map alpha
                // changes the blend only, never the displacement matrix.
                float2 delta = float2(0.0f);
                if ((maps & 8u) != 0u) {
                    delta = padDuDv(displacement.sample(repeatMap,st).rg,fx.viewport.w > 0.5f);
                }
                float4 sampleColor = padRefractTap(background,projected + delta * fx.tintAmount.w,fx.sampleRect);
                if (mode == 7u && (maps & 32u) != 0u) {
                    sampleColor *= 2.0f * tintMap.sample(repeatMap,st);
                }
                sampleColor.rgb *= fx.tintAmount.rgb;
                if (mode == 8u && (maps & 128u) != 0u) {
                    float2 lookup = float2(input.lightmapUV.x,saturate(fx.flowTime.w));
                    float4 layer = coreColor.sample(repeatMap,lookup);
                    sampleColor.rgb = mix(sampleColor.rgb,layer.rgb,layer.a);
                } else if (mode == 7u && fx.options.z > 0.5f && (maps & 2u) != 0u) {
                    sampleColor.a = normalMap.sample(repeatMap,st).a;
                }
                if (sampleColor.a < alphaTest) discard_fragment();
                return foreground ? gmodWorldOutput(sampleColor.rgb,sampleColor.a)
                    : padProjectedFog(input,uniforms,fx,sampleColor.rgb,sampleColor.a);
            }
            if (mode == 6u) {
                // MonitorScreen uses two independent model-space transforms.
                float4 composite = padRefractTap(background,fract(st),fx.sampleRect) * fx.modulation;
                if ((maps & 32u) != 0u) {
                    float2 otherUV = padStudioUV(input.uv,fx.secondary0,fx.secondary1);
                    composite *= padRefractTap(tintMap,fract(otherUV),fx.flowTime);
                }
                if (composite.a < alphaTest) discard_fragment();
                float3 enhanced = mix(composite.rgb,composite.rgb*composite.rgb,fx.environmentContrast.w);
                float intensity = dot(enhanced,float3(0.33333f));
                float3 rgb = mix(float3(intensity),enhanced,fx.eyeSaturation.w) * fx.tintAmount.rgb;
                return foreground ? gmodWorldOutput(rgb,composite.a) : padProjectedFog(input,uniforms,fx,rgb,composite.a);
            }
            if (mode == 5u) {
                // Aftershock uses two scrolling, dependent normal reads and a
                // view-dependent silhouette. Source world Z is Metal world Y.
                float3 n = padStudioUnit(input.normal);
                float3 eye = padStudioUnit(fx.eyeSaturation.xyz-input.worldPosition);
                float mask = saturate(dot(eye,n) * (2.0f-fx.environmentContrast.w));
                float span = fx.flowTime.y-fx.flowTime.x;
                float ground = abs(span) > 1.0e-6f ? saturate((n.y-fx.flowTime.x)/span)
                                                     : (n.y >= fx.flowTime.x ? 1.0f : 0.0f);
                mask *= ground*ground*(3.0f-2.0f*ground);
                mask *= mask;
                if (mask < alphaTest) discard_fragment();
                float rim = saturate(4.0f*mask*(1.0f-mask));
                float3 normal = n;
                if ((maps & 2u) != 0u) {
                    float2 scroll = float2(0.0f,-fx.flowTime.z * 0.1f);
                    float2 a = normalMap.sample(repeatMap,input.uv * 3.0f + scroll).rg;
                    float2 b = normalMap.sample(repeatMap,input.uv * 16.0f + scroll).rg;
                    float3 axis = normalMap.sample(repeatMap,input.uv + a*0.03f).xyz * 2.0f - 1.0f;
                    axis += normalMap.sample(repeatMap,input.uv * 8.0f + b*0.03f).xyz - 0.5f;
                    normal = axis.x*input.studioTangent + axis.y*input.studioBinormal + axis.z*n;
                }
                float2 shift = (uniforms.viewProjection * float4(normal,0.0f)).xy;
                float2 center = projected + shift * (fx.tintAmount.w*mask);
                float blur = fx.flowTime.w*mask;
                float3 rgb = padProjectedBlur(background,center,fx.sampleRect,blur,false);
                rgb *= mix(float3(1.0f),fx.tintAmount.rgb,mask);
                rgb *= 1.0f + fx.environmentContrast.rgb * (rim*rim*rim);
                return foreground ? gmodWorldOutput(rgb,mask) : float4(rgb,mask);
            }
            if (mode == 4u) {
                // Rift DX6/8 projects the camera but animates the overlay in model UV.
                if ((maps & 32u) == 0u) discard_fragment();
                float4 layer = tintMap.sample(repeatMap,st) * fx.modulation;
                if (layer.a < alphaTest) discard_fragment();
                float3 rgb = padRefractTap(background,projected,fx.sampleRect).rgb * layer.rgb;
                return foreground ? gmodWorldOutput(rgb,layer.a) : padProjectedFog(input,uniforms,fx,rgb,layer.a);
            }
            float2 thickness = float2(1.0f);
            float3 view = padStudioUnit(fx.eyeSaturation.xyz-input.worldPosition);
            if (flow) {
                float3 eye = float3(-fx.eyeSaturation.z,-fx.eyeSaturation.x,fx.eyeSaturation.y);
                float3 world = float3(-input.worldPosition.z,-input.worldPosition.x,input.worldPosition.y);
                thickness = padCoreThickness(eye,world);
                float3 radial = padStudioUnit(world - float3(2688.0f,12139.0f,5170.0f));
                float3 coord = radial * 0.5f + 0.5f;
                float3 weight = abs(radial);
                st = flowMap.sample(repeatMap,coord.xy).rg * weight.z
                   + flowMap.sample(repeatMap,coord.xz).rg * weight.y
                   + flowMap.sample(repeatMap,coord.yz).rg * weight.x
                   + fx.flowTime.xy * fx.flowTime.z;
            }
            float3 tangent = float3(0.0f,0.0f,1.0f);
            float alpha = 1.0f;
            if ((maps & 2u) != 0u) {
                float4 n = normalMap.sample(repeatMap,st);
                tangent = n.xyz * 2.0f - 1.0f;
                alpha = n.a;
                if (!core && (maps & 4u) != 0u) {
                    float2 st2 = padStudioUV(input.uv,fx.secondary0,fx.secondary1);
                    tangent = padStudioUnit(tangent + secondary.sample(repeatMap,st2).xyz * 2.0f - 1.0f);
                }
            } else if ((maps & 8u) != 0u) {
                float2 d = displacement.sample(repeatMap,st).rg;
                tangent.xy = padDuDv(d,fx.viewport.w > 0.5f);
            }
            float2 offset = tangent.xy * (fx.tintAmount.w * alpha * thickness.x * fx.modulation.w);
            float2 displaced = projected + offset;
            if (mode == 1u) {
                float4 masked = padRefractTap(background,displaced,fx.sampleRect);
                if (masked.a < alphaTest) discard_fragment();
                return foreground ? gmodWorldOutput(masked.rgb,masked.a) : padProjectedFog(input,uniforms,fx,masked.rgb,masked.a);
            }
            float3 geometricNormal = padStudioUnit(input.normal);
            float3 result = float3(0.0f);
            float outputAlpha = alpha * fx.modulation.w;
            // Core renders the cube in a separate additive pass with equal depth.
            if (mode != 3u) {
                float3 tint = fx.tintAmount.rgb * fx.modulation.rgb;
                if (!core && (maps & 32u) != 0u) tint *= 2.0f * tintMap.sample(repeatMap,st).rgb;
                result = padRefractBackground(background,displaced,fx.sampleRect,fx.options.w > 0.5f) * tint;
                if (!core && fx.options.z > 0.5f) {
                    float face = saturate(dot(view,geometricNormal));
                    result = mix(padRefractTap(background,projected,fx.sampleRect).rgb,result,face*face*face);
                }
                if (flow && (maps & 128u) != 0u) {
                    float4 color = coreColor.sample(repeatMap,offset+float2(thickness.x,fx.flowTime.w));
                    result = mix(result,color.rgb,color.a);
                    outputAlpha = thickness.y;
                }
            }
            if (outputAlpha < alphaTest) discard_fragment();
            if (mode != 2u && any(fx.environmentContrast.rgb > 0.0f)) {
                float3 n = padStudioUnit(tangent.x * input.studioTangent +
                                         tangent.y * input.studioBinormal + tangent.z * geometricNormal);
                float3 r = reflect(-view,n);
                float3 reflection = envCube.sample(probeSampler,float3(-r.z,-r.x,r.y)).rgb;
                result += padRefractProbe(reflection,fx.environmentContrast.rgb,alpha,
                                         fx.environmentContrast.w,fx.eyeSaturation.w);
            }
            if (foreground) return gmodWorldOutput(result,outputAlpha);
            if (mode == 3u) return float4(result * (1.0f-gmodWorldFogFactor(input,uniforms)),0.0f);
            return padProjectedFog(input,uniforms,fx,result,outputAlpha);
        }

        fragment float4 firstPersonViewModelTexturedFragmentMain(
            constant PADProjectors &projector [[buffer(7)]],
            array<texture2d<float>,4> flashCookie [[texture(8)]],
            array<depth2d<float>,4> flashDepth [[texture(12)]],
            WorldVertexOutput input [[stage_in]],
            sampler surface [[sampler(0)]],
            constant WorldUniforms &uniforms [[buffer(1)]],
            constant DynamicEntityAppearance &appearance [[buffer(2)]],
            constant PADStudioParameters &params [[buffer(3)]],
            texture2d<float> albedo [[texture(0)]],
            texture2d<float> bump [[texture(1)]],
            texture2d<float> gloss [[texture(2)]],
            texture2d<float> envMask [[texture(3)]],
            texturecube<float> envCube [[texture(4)]],
            texture2d<float> selfIllumMap [[texture(5)]],
            texture2d<float> detailMap [[texture(6)]],
            texture2d<float> diffuseRamp [[texture(7)]],
            texture2d<float> phongRamp [[texture(16)]])
        {
            PADStudioOutput studio = padSingleBoneSurface(input);
            // The foreground pass runs after the world's HDR/SDR resolve.
            // Encode its linear material result exactly once for the drawable.
            float4 shaded = padShadeStudio(surface, projector, flashCookie, flashDepth, studio,
                uniforms, appearance, params, albedo, bump, gloss, envMask, envCube,
                selfIllumMap, detailMap, diffuseRamp, phongRamp);
            if (params.detailTint.w == 5.0f) return shaded;
            return gmodWorldOutput(shaded.rgb,shaded.a);
        }

        fragment float4 dynamicEntityTexturedFragmentMain(
            constant PADProjectors &projector [[buffer(7)]],
            array<texture2d<float>,4> flashCookie [[texture(8)]],
            array<depth2d<float>,4> flashDepth [[texture(12)]],
            WorldVertexOutput input [[stage_in]],
            sampler surface [[sampler(0)]],
            constant WorldUniforms &uniforms [[buffer(1)]],
            constant DynamicEntityAppearance &appearance [[buffer(2)]],
            constant PADStudioParameters &params [[buffer(3)]],
            texture2d<float> albedo [[texture(0)]],
            texture2d<float> bump [[texture(1)]],
            texture2d<float> gloss [[texture(2)]],
            texture2d<float> envMask [[texture(3)]],
            texturecube<float> envCube [[texture(4)]],
            texture2d<float> selfIllumMap [[texture(5)]],
            texture2d<float> detailMap [[texture(6)]],
            texture2d<float> diffuseRamp [[texture(7)]],
            texture2d<float> phongRamp [[texture(16)]])
        {
            PADStudioOutput studio = padSingleBoneSurface(input);
            return padShadeStudio(surface, projector, flashCookie, flashDepth, studio,
                uniforms, appearance, params, albedo, bump, gloss, envMask, envCube,
                selfIllumMap, detailMap, diffuseRamp, phongRamp);
        }

        fragment void padPropShadowCutout(
            WorldVertexOutput input [[stage_in]],
            constant PADStudioCoordinates &coordinates [[buffer(0)]],
            texture2d<float> albedo [[texture(0)]])
        {
            constexpr sampler surface(coord::normalized,address::repeat,filter::linear,mip_filter::linear);
            float2 uv = padStudioUV(input.uv, coordinates.base0, coordinates.base1);
            if (albedo.sample(surface,uv).a < coordinates.base0.w) discard_fragment();
        }

        fragment void padShadowCutout(
            PADStudioOutput input [[stage_in]],
            constant PADStudioCoordinates &coordinates [[buffer(0)]],
            texture2d<float> albedo [[texture(0)]])
        {
            constexpr sampler surface(coord::normalized,address::repeat,filter::linear);
            float2 uv = padStudioUV(input.uv, coordinates.base0, coordinates.base1);
            if (coordinates.base0.w >= 0.0f && albedo.sample(surface,uv).a < coordinates.base0.w) discard_fragment();
        }

        struct PADShadowProjection {
            float4 s, t, z, fade, rect;
        };

        inline float padShadowTap(depth2d<float> atlas, float4 rect, float2 uv, float depth)
        {
            constexpr sampler point(coord::normalized,address::clamp_to_edge,filter::nearest);
            // Clamp each tap in local space before applying the half-texel inset.
            float2 pageUV = rect.xy + saturate(uv) * rect.zw;
            float caster = atlas.sample(point,pageUV,level(0.0f));
            return depth > caster ? 1.0f : 0.0f;
        }

        inline float4 padShadowResponse(WorldVertexOutput input, constant WorldUniforms &uniforms,
            constant PADShadowProjection *projections, float4 colorAndCount, int exclude,
            depth2d<float> atlas)
        {
            gmodApplyWorldClip(input,uniforms);
            float4 p = float4(input.worldPosition,1.0f);
            float3 result = float3(1.0f);
            float3 modulation = gmodDecodeDisplaySRGB(colorAndCount.xyz);
            float fog = gmodWorldFogFactor(input,uniforms);
            for (uint i=0; i<uint(colorAndCount.w); ++i) {
                if (int(i) == exclude) continue;
                PADShadowProjection q = projections[i];
                float2 uv = float2(dot(q.s,p),dot(q.t,p));
                float z = dot(q.z,p);
                if (any(uv < 0.0f) || any(uv > 1.0f) || z <= 0.0f || z >= 1.0f) continue;
                float fade = saturate((z-q.fade.x)*q.fade.y);
                float2 j0 = float2(q.fade.w,q.fade.w);
                float2 j1 = float2(q.fade.w,-q.fade.w);
                float d = z-q.fade.z;
                float s0 = padShadowTap(atlas,q.rect,uv,d);
                float s1 = padShadowTap(atlas,q.rect,uv+j0,d);
                float s2 = padShadowTap(atlas,q.rect,uv-j0,d);
                float s3 = padShadowTap(atlas,q.rect,uv+j1,d);
                float s4 = padShadowTap(atlas,q.rect,uv-j1,d);
                #ifdef PAD_SOURCE_COMMON
                result *= PADShadowBlend(s0,s1,s2,s3,s4,fade,modulation,fog);
                #else
                float coverage = saturate((s0+s1+s2+s3+s4)*0.2f-fade);
                result *= mix(float3(1.0f),modulation,coverage*pow(1.0f-fog,4.0f));
                #endif
            }
            return float4(result,1.0f);
        }

        fragment float4 padShadowReceiver(
            WorldVertexOutput input [[stage_in]],
            constant WorldUniforms &uniforms [[buffer(1)]],
            constant PADShadowProjection *projections [[buffer(4)]],
            constant float4 &colorAndCount [[buffer(5)]],
            constant int &exclude [[buffer(6)]],
            depth2d<float> atlas [[texture(7)]])
        {
            return padShadowResponse(input,uniforms,projections,colorAndCount,exclude,atlas);
        }

        fragment float4 padStudioShadowReceiver(
            PADStudioOutput studio [[stage_in]],
            constant WorldUniforms &uniforms [[buffer(1)]],
            constant PADShadowProjection *projections [[buffer(4)]],
            constant float4 &colorAndCount [[buffer(5)]],
            constant int &exclude [[buffer(6)]],
            depth2d<float> atlas [[texture(7)]])
        {
            WorldVertexOutput input = {};
            input.worldPosition = studio.worldPosition;
            return padShadowResponse(input,uniforms,projections,colorAndCount,exclude,atlas);
        }

        // The first two fields and 48-byte stride also serve the existing
        // dynamic-entity depth and projected-shadow pipelines.
        struct PADSandboxVertex { float4 position, normal, surface; };
        struct PADSandboxStyle { float4 eyeAndLength, halfSizeAndShape; };
        struct PADSandboxVarying
        {
            float4 position [[position]];
            float3 worldPosition, normal, modelPosition;
            float4 surface;
        };

        struct PADToolPoint { float4 position; float4 uv; float4 color; };
        struct PADToolVarying {
            float4 position [[position]];
            float3 worldPosition;
            float2 uv;
            float4 color;
        };
        vertex PADToolVarying padToolVertex(
            const device PADToolPoint *src [[buffer(0)]],
            constant WorldUniforms &uniforms [[buffer(1)]],
            constant DynamicEntityTransform &model [[buffer(2)]], uint index [[vertex_id]])
        {
            PADToolPoint v = src[index];
            PADToolVarying o;
            o.worldPosition = model.metalTranslation.xyz + model.metalXAxis.xyz * v.position.x
                + model.metalYAxis.xyz * v.position.y + model.metalZAxis.xyz * v.position.z;
            o.position = uniforms.viewProjection * float4(o.worldPosition,1.0f);
            o.uv = v.uv.xy;
            o.color = v.color;
            return o;
        }
        fragment float4 padToolFragment(PADToolVarying v [[stage_in]],
            constant WorldUniforms &uniforms [[buffer(1)]], constant uint &mode [[buffer(3)]],
            texture2d<float> image [[texture(0)]])
        {
            WorldVertexOutput input = {};
            input.position = v.position;
            input.worldPosition = v.worldPosition;
            gmodApplyWorldClip(input, uniforms);
            constexpr sampler repeatV(coord::normalized, s_address::clamp_to_edge, t_address::repeat, filter::linear);
            constexpr sampler clamped(coord::normalized, address::clamp_to_edge, filter::linear);
            float4 texel = mode == 2 ? image.sample(repeatV, v.uv) : image.sample(clamped, v.uv);
            float fade = 1.0f - gmodWorldFogFactor(input, uniforms);
            if (mode == 1) return float4(mix(float3(0.5f), texel.rgb, fade), 1.0f);
            return float4(texel.rgb * gmodDecodeDisplaySRGB(v.color.rgb), texel.a * v.color.a * fade);
        }

        vertex PADSandboxVarying padSandboxVertex(
            const device PADSandboxVertex *src [[buffer(0)]],
            constant WorldUniforms &uniforms [[buffer(1)]],
            constant DynamicEntityTransform &model [[buffer(2)]],
            uint index [[vertex_id]])
        {
            PADSandboxVertex v = src[index];
            PADSandboxVarying o;
            o.modelPosition = v.position.xyz;
            float width = model.metalXAxis.w > 0.0f ? mix(1.0f, model.metalXAxis.w, v.position.y) : 1.0f;
            o.worldPosition = model.metalTranslation.xyz
                + model.metalXAxis.xyz * (v.position.x * width)
                + model.metalYAxis.xyz * v.position.y
                + model.metalZAxis.xyz * v.position.z;
            o.position = uniforms.viewProjection * float4(o.worldPosition,1.0f);
            o.normal = normalize(model.metalXAxis.xyz * v.normal.x
                               + model.metalYAxis.xyz * v.normal.y
                               + model.metalZAxis.xyz * v.normal.z);
            o.surface = v.surface;
            if (model.metalXAxis.w > 0.0f) {
                // Interpolate the signed offset and width independently, so
                // the core stays on the axis across the trapezoid diagonal.
                o.modelPosition.x *= width;
                o.surface.x = width;
            }
            return o;
        }

        fragment float4 padSandboxFragment(
            PADSandboxVarying v [[stage_in]],
            constant WorldUniforms &uniforms [[buffer(1)]],
            constant DynamicEntityAppearance &appearance [[buffer(2)]],
            constant PADSandboxStyle &style [[buffer(3)]],
            constant PADProjectors &projector [[buffer(7)]],
            array<texture2d<float>,4> flashCookie [[texture(8)]],
            array<depth2d<float>,4> flashDepth [[texture(12)]])
        {
            WorldVertexOutput input = {};
            input.position = v.position;
            input.worldPosition = v.worldPosition;
            input.normal = v.normal;
            gmodApplyWorldClip(input,uniforms);
            float3 accent = gmodDecodeDisplaySRGB(appearance.displayRGBAndAlpha.rgb);
            int finish = int(v.surface.w + 0.5f);
            float3 p = v.modelPosition;
            if (finish == 6) {
                float4 fx = style.halfSizeAndShape;
                if (fx.x > 0.5f) {
                    float fade = 1.0f - gmodWorldFogFactor(input, uniforms);
                    float pulse = 0.93f + 0.07f * sin(fx.y * 16.0f);
                    if (fx.x > 1.5f) {
                        // Soft radial contact sprite on a camera-facing quad.
                        float2 q = float2(p.x, p.y * 2.0f - 1.0f);
                        float r2 = dot(q, q);
                        float glow = exp2(-5.0f * r2) * (1.0f - smoothstep(0.6f, 1.0f, r2));
                        float hot = exp2(-48.0f * r2);
                        return float4(accent * (1.18f * glow) + float3(hot * 1.25f), fade * pulse);
                    }
                    // A narrow core inside a broader blue falloff. Modulate
                    // brightness along the ray without moving its endpoints.
                    p.x /= max(v.surface.x, 0.0001f);
                    float travel = p.y * fx.z * 0.12f - fx.y * 14.0f;
                    float flow = 0.9f + 0.1f * cos(travel) * (1.0f - smoothstep(1.0f,3.0f,fwidth(travel)));
                    float w = clamp(fwidth(p.x), 0.01f, 1.0f);
                    float core = 1.0f - smoothstep(0.05f, 0.19f + w * 0.5f, abs(p.x));
                    float glow = exp2(-5.2f * p.x * p.x) * (1.0f - smoothstep(0.72f, 1.0f, abs(p.x)));
                    float3 light = accent * (glow * flow + core * 0.65f) + float3(0.75f * core);
                    return float4(light, fade * pulse);
                }
                // Camera-facing ribbon. Soft shoulders fade towards both
                // ends and do not write a solid surface at either endpoint.
                float x = abs(p.x);
                float core = 1.0f - smoothstep(0.02f,0.23f,x);
                float glow = (1.0f-x)*(1.0f-x);
                float3 color = accent*1.45f + float3(core*0.94f);
                float ends = smoothstep(0.0f,0.08f,min(p.y,1.0f-p.y));
                return float4(color,appearance.displayRGBAndAlpha.a*ends*glow*(1.0f-gmodWorldFogFactor(input,uniforms)));
            }

            float3 n = normalize(v.normal);
            float3 eye = style.eyeAndLength.xyz - v.worldPosition;
            float3 view = eye * rsqrt(max(dot(eye,eye),1e-8f));
            float rim = 1.0f-saturate(abs(dot(view,n)));
            float3 albedo = gmodDecodeDisplaySRGB(v.surface.rgb);
            float3 emission = float3(0.0f);
            if (finish == 1) {
                // Grain stays in model space as the prop tumbles.
                float g = p.x + 0.29f*sin(p.z*0.37f+p.y*0.51f) + p.y*0.68f;
                float grain = sin(6.4f*g + 1.5f*sin(1.2f*g));
                albedo *= 0.93f + 0.12f*grain*(1.0f-smoothstep(0.10f,0.65f,fwidth(g)));
            } else if (finish == 3) {
                float3 cell = floor(3.6f*p);
                float stone = fract(dot(cell,float3(0.256f,0.697f,0.414f)) * 17.19f);
                float footprint = length(fwidth(p));
                albedo *= 1.0f + 0.24f*(stone-0.5f)*(1.0f-smoothstep(0.18f,0.45f,footprint));
            } else if (finish == 4) {
                albedo = accent;
                if (style.eyeAndLength.w > 0.0f) {
                    float along = p.y*style.eyeAndLength.w;
                    float braid = cos(atan2(p.z,p.x)*3.0f+along*4.9f);
                    albedo *= 0.78f + 0.21f*braid*(1.0f-smoothstep(0.16f,1.2f,fwidth(along)));
                } else {
                    emission = accent*0.54f;
                }
            } else if (finish == 5) {
                albedo = accent*0.48f;
                emission = accent*(0.63f + 0.6f*rim);
            }

            float3 light = padStudioLight(n,uniforms,appearance);
            // The unlit construction scene may lack both map probes and
            // light_environment. Retain a readable upper/lower hemisphere.
            if (uniforms.lightDirection.w < 0.5f && appearance.flags.x < 0.5f)
                light = float3(0.68f + 0.30f*n.y - 0.13f*n.x);
            light += padProjectors(v.worldPosition,n,false,projector,flashCookie,flashDepth);
            if (finish <= 3) {
                float3 extent = style.halfSizeAndShape.xyz;
                float flags = style.halfSizeAndShape.w;
                if (flags >= 2.0f)
                    albedo = mix(albedo,float3(0.16f,0.45f,0.78f),0.32f);
                if (finish == 2 || finish == 0) {
                    float gloss = finish == 2 ? 0.18f : 0.055f;
                    emission += gloss * rim*rim * light;
                }
                if (appearance.displayRGBAndAlpha.a > 0.0f) {
                    // Trace a narrow border along actual box edges or drum
                    // rims, so selection remains readable face-on as well.
                    float3 d = extent-abs(p);
                    float edge = min(max(d.x,d.y),min(max(d.y,d.z),max(d.x,d.z)));
                    if (fmod(flags,2.0f) > 0.5f)
                        edge = max(extent.x-length(p.xz),d.y);
                    float line = 1.0f-smoothstep(0.45f,1.1f,edge);
                    emission += accent * appearance.displayRGBAndAlpha.a
                        * (0.12f + 0.83f*max(line,rim*rim));
                }
            }
            return gmodWorldFogOutput(input,uniforms,albedo*light+emission,1.0f);
        }

        fragment float4 dynamicEntityColorFragmentMain(
            constant PADProjectors &projector [[buffer(7)]],
            array<texture2d<float>,4> flashCookie [[texture(8)]],
            array<depth2d<float>,4> flashDepth [[texture(12)]],
            WorldVertexOutput input [[stage_in]],

            constant WorldUniforms &uniforms
                [[buffer(1)]],

            constant DynamicEntityAppearance &appearance
                [[buffer(2)]]
        )
        {
            gmodApplyWorldClip(input, uniforms);
            return gmodWorldFogOutput(
                input,
                uniforms,
                gmodDecodeDisplaySRGB(appearance.displayRGBAndAlpha.rgb) *
                    (appearance.flags.y > 0.5f ? padStudioLight(input.normal, uniforms, appearance) +
                     padProjectors(input.worldPosition,normalize(input.normal),false,projector,flashCookie,flashDepth) : float3(1.0f)),
                appearance.displayRGBAndAlpha.a
            );
        }

        fragment float4 dynamicEntityMissingMaterialFragmentMain(
            WorldVertexOutput input [[stage_in]],

            constant WorldUniforms &uniforms
                [[buffer(1)]],

            constant DynamicEntityAppearance &appearance
                [[buffer(2)]]
        )
        {
            gmodApplyWorldClip(input, uniforms);
            float2 tile = floor(input.uv * 8.0);
            bool alternate = fmod(tile.x + tile.y, 2.0) != 0.0;
            float3 displayColor = alternate
                ? float3(0.92, 0.05, 0.72)
                : float3(0.06, 0.01, 0.05);
            float3 modulation = gmodDecodeDisplaySRGB(
                appearance.displayRGBAndAlpha.rgb
            );
            return gmodWorldFogOutput(
                input,
                uniforms,
                gmodDecodeDisplaySRGB(displayColor) * modulation,
                appearance.displayRGBAndAlpha.a
            );
        }

        struct PADSkyPaint {
            float4 topFade;
            float4 bottomHDR;
            float4 sunDirectionSize;
            float4 sunColorEnabled;
            float4 duskColorScale;
            float4 starParameters;
            float4 controls;
        };

        fragment float4 worldSkyboxFragmentMain(
            WorldVertexOutput input [[stage_in]],
            constant PADSkyPaint &paint [[buffer(2)]],

            texture2d<float> skyTexture [[texture(0)]],

            sampler skySampler [[sampler(0)]]
        )
        {
            if (paint.sunColorEnabled.w < 0.5f) {
                return float4(skyTexture.sample(skySampler, input.uv).rgb, 1.0f);
            }
            // The cube is centred at the origin. Project its interpolated ray,
            // never the separate UVs of the six faces, into Source Z-up space.
            float3 ray = normalize(float3(-input.worldPosition.z, -input.worldPosition.x,
                                          input.worldPosition.y));
            float elevation = saturate(abs(ray.z));
            float fade = pow(elevation, max(0.05f, paint.topFade.w));
            float3 color = mix(paint.bottomHDR.rgb, paint.topFade.rgb, fade);
            float alignment = saturate(dot(ray, paint.sunDirectionSize.xyz));
            float dusk = paint.duskColorScale.w * pow(alignment, max(0.01f, paint.controls.x))
                       * (1.0f - elevation);
            color = mix(color, paint.duskColorScale.rgb, saturate(dusk));
            if (paint.sunDirectionSize.w > 0.0f) {
                float edge = cos(paint.sunDirectionSize.w * 0.01745329252f);
                color += paint.sunColorEnabled.rgb * smoothstep(edge, 1.0f, alignment);
            }
            // The authored overlay can be an I8 cloud layer or an RGB star
            // field. Map continuously across face edges, including the pole.
            float2 uv = ray.xy * paint.starParameters.x / (1.0f + elevation);
            float2 cs = paint.starParameters.zw;
            float weight = paint.starParameters.y * smoothstep(0.0f, 0.18f, elevation);
            for (int layer = 0; layer < int(paint.controls.y); ++layer) {
                uv = float2(uv.x*cs.x - uv.y*cs.y, uv.y*cs.x + uv.x*cs.y);
                color += weight * skyTexture.sample(skySampler, uv + 0.5f).rgb;
                uv *= 2.0f;
                weight *= 0.5f;
            }
            return float4(max(float3(0.0f), color * paint.bottomHDR.w), 1.0f);
        }

        struct WorldSunSpriteVertexOutput
        {
            float4 position [[position]];
            float2 uv;
        };

        vertex WorldSunSpriteVertexOutput worldSunSpriteVertexMain(
            constant WorldSunSpriteUniforms &sun [[buffer(1)]],
            uint vertexID [[vertex_id]]
        )
        {
            const float2 signs[4] = {
                float2(-1.0,  1.0),
                float2( 1.0,  1.0),
                float2(-1.0, -1.0),
                float2( 1.0, -1.0)
            };
            const float2 textureCoordinates[4] = {
                float2(0.0, 1.0),
                float2(1.0, 1.0),
                float2(0.0, 0.0),
                float2(1.0, 0.0)
            };
            float2 sign = signs[vertexID];
            float3 position = sun.basePosition.xyz
                + sun.rightExtent.xyz * sign.x
                + sun.upExtent.xyz * sign.y;
            WorldSunSpriteVertexOutput output;
            output.position = sun.viewProjection * float4(position, 1.0);
            output.uv = textureCoordinates[vertexID];
            return output;
        }

        fragment float4 worldSunSpriteFragmentMain(
            WorldSunSpriteVertexOutput input [[stage_in]],
            constant WorldSunSpriteUniforms &sun [[buffer(1)]],
            texture2d<float> spriteTexture [[texture(0)]],
            sampler spriteSampler [[sampler(0)]]
        )
        {
            float4 sample = spriteTexture.sample(spriteSampler, input.uv);
            float fade = sun.displayRGBAndOpacity.a;
            float opacity = fade * sample.a;
            float3 modulation = gmodDecodeDisplaySRGB(
                sun.displayRGBAndOpacity.rgb
            );
            // World bitmaps retain straight alpha. Source's additive sun
            // material uses the texture alpha as the source contribution.
            float3 linear = sample.rgb * sample.a * modulation * fade
                * sun.hdrColorScale.x;
            return float4(linear,opacity);
        }

        float3 gmodWaterWorldNormal(
            WorldVertexOutput input,
            float3 tangentNormal
        )
        {
            float3 surfaceNormal = normalize(input.normal);
            float3 positionDX = dfdx(input.worldPosition);
            float3 positionDY = dfdy(input.worldPosition);
            float2 uvDX = dfdx(input.uv);
            float2 uvDY = dfdy(input.uv);
            float3 perpendicularDY = cross(positionDY, surfaceNormal);
            float3 perpendicularDX = cross(surfaceNormal, positionDX);
            float3 tangent = perpendicularDY * uvDX.x
                + perpendicularDX * uvDY.x;
            float3 bitangent = perpendicularDY * uvDX.y
                + perpendicularDX * uvDY.y;
            float maximumLengthSquared = max(
                dot(tangent, tangent),
                dot(bitangent, bitangent)
            );
            if (maximumLengthSquared <= 1.0e-12)
            {
                return surfaceNormal;
            }
            float inverseLength = rsqrt(maximumLengthSquared);
            return normalize(
                tangent * (tangentNormal.x * inverseLength)
                + bitangent * (tangentNormal.y * inverseLength)
                + surfaceNormal * tangentNormal.z
            );
        }

        inline float4 padWaterNormalTexel(WorldVertexOutput input, constant WorldWaterUniforms &water,
            texture2d<float> normalTexture, sampler normalSampler, float2 animatedUV, uint mode)
        {
            float sourceTime = water.normalRow0.w;
            float4 texel = normalTexture.sample(normalSampler, animatedUV);
            float4 rates = water.extraNormalScrollRates;
            if (mode == 1u && abs(rates.x) > 0.0)
            {
                // Water_vs20 uses rotated, then transposed, untransformed UVs.
                float2 a = 0.1 * float2(input.uv.x + input.uv.y, input.uv.y - input.uv.x);
                float2 b = 0.45 * input.uv.yx;
                float4 extraA = normalTexture.sample(normalSampler, a + rates.xy * sourceTime);
                float4 extraB = normalTexture.sample(normalSampler, b + rates.zw * sourceTime);
                texel = (texel + extraA + extraB) * 0.33;
            }

            return texel;
        }

        // waterreflect_ps11: the projected normal controls the reflection
        // blend. waterrefract_ps11 multiplies the independent refraction
        // sample by its tint before the second pass.
        inline float padWaterDX80Fresnel(float eyeDotNormal) {
            float grazing = 1.0f - saturate(eyeDotNormal);
            float squared = grazing * grazing;
            return squared * squared * grazing;
        }

        inline float3 padWaterDX80Blend(float3 refraction, float3 tint,
                                       float3 reflection, float eyeDotNormal) {
            return mix(refraction*tint,reflection,padWaterDX80Fresnel(eyeDotNormal));
        }

        inline float padWaterDX8CubeWeight(float eyeDotNormal, float vertexFade,
            float fixedFactor, bool blend, bool ps14)
        {
            float base = fixedFactor < 0.0f ? padWaterDX80Fresnel(eyeDotNormal) : fixedFactor;
            if (!blend) return base;
            // waterrefractfresnel_ps11 writes destination alpha with a
            // single add_sat. The other variants mov_sat v0.a first.
            float fade = (ps14 || fixedFactor >= 0.0f) ? saturate(vertexFade) : vertexFade;
            return saturate(base + fade);
        }

        inline float padCheapWaterWeight(float eyeDotNormal, float distanceToEye,
            float4 parameters, float shoreDepth, bool blend)
        {
            float f = 1.0f - saturate(eyeDotNormal);
            float fresnel = parameters.z < 0.0f ? f * f * f * f * f : parameters.z;
            if (!blend) return fresnel;
            float width = parameters.y - parameters.x;
            float fade = abs(width) > 1.0e-6f ? saturate((distanceToEye - parameters.x) / width)
                : (distanceToEye >= parameters.y ? 1.0f : 0.0f);
            return saturate(fresnel + fade) * saturate((shoreDepth - 0.05f) * 20.0f);
        }

        inline float3 padCheapWater(WorldVertexOutput input, constant WorldWaterUniforms &water,
            float3 tangentNormal, texturecube<float> envCube, float3 underlay, float shoreDepth, bool refracting)
        {
            if (water.cubeParameters.w < 0.5f) return underlay;
            float3 eye = water.cameraEyeAndTargetFlags.xyz - input.worldPosition;
            float dist = length(eye);
            float3 view = eye / max(dist,1.0e-6f);
            float3 n = gmodWaterWorldNormal(input,tangentNormal);
            float3 r = reflect(-view,n);
            constexpr sampler filterCube(coord::normalized,address::clamp_to_edge,filter::linear,mip_filter::linear);
            float3 reflected = envCube.sample(filterCube,float3(-r.z,-r.x,r.y)).rgb * water.cubeTint.rgb;
            bool blend = refracting && water.cubeParameters.w > 1.5f;
            float weight;
            if (water.refractTint.w > 1.5f) {
                float fade = input.lightmapUV.x / max(input.lightmapUV.y,1.0e-6f);
                weight = padWaterDX8CubeWeight(dot(view,n),fade,water.cubeParameters.z,
                                               blend,water.refractTint.w > 2.5f);
            } else {
                weight = padCheapWaterWeight(dot(view,n),dist,water.cubeParameters,shoreDepth,blend);
            }
            return mix(underlay,reflected,weight);
        }

        fragment float4 worldWaterSolidFragmentMain(
            WorldVertexOutput input [[stage_in]],
            constant WorldUniforms &uniforms [[buffer(1)]],
            constant WorldWaterUniforms &water [[buffer(2)]],
            texturecube<float> envCube [[texture(7)]]
        )
        {
            float3 fog = water.refractTint.w > 1.5f ? water.fogColorAndAlpha.rgb
                                                   : gmodDecodeDisplaySRGB(water.fogColorAndAlpha.rgb);
            float3 color = padCheapWater(input,water,float3(0,0,1),envCube,fog,1.0f,false);
            return gmodWorldFogOutput(input,uniforms,color,water.fogColorAndAlpha.a);
        }

        fragment float4 worldWaterNormalFragmentMain(
            WorldVertexOutput input [[stage_in]],
            constant WorldUniforms &uniforms [[buffer(1)]],
            constant WorldWaterUniforms &water [[buffer(2)]],
            texturecube<float> envCube [[texture(7)]],
            texture2d<float> normalTexture [[texture(0)]],
            sampler normalSampler [[sampler(0)]]
        )
        {
            float3 fog = water.refractTint.w > 1.5f ? water.fogColorAndAlpha.rgb
                                                   : gmodDecodeDisplaySRGB(water.fogColorAndAlpha.rgb);
            float3 n = float3(0,0,1);
            uint mode = uint(water.cameraForwardAndDistortionEncoding.w + 0.5f);
            if (water.cubeParameters.w > 0.5f && (mode == 1u || mode >= 4u)) {
                float2 uv = water.refractTint.w > 1.5f
                    ? gmodTerrainUV(input.uv,water.normalRow0,water.normalRow1) : input.uv;
                n = padWaterNormalTexel(input,water,normalTexture,normalSampler,uv,mode).rgb * 2.0f - 1.0f;
            }
            float3 color = padCheapWater(input,water,n,envCube,fog,1.0f,false);
            return gmodWorldFogOutput(input,uniforms,color,water.fogColorAndAlpha.a);
        }

        // viewpostprocess: sixteen nonlinear luminance ranges, measured in
        // the central 90% x 85%. A single threadgroup owns the reduction.
        float padBrightBorder(threadgroup uint *bins, float fraction, float snap)
        {
            float remaining = 4096.0f * fraction;
            for (int i = 15; i >= 0; --i) {
                float n = float(bins[i]);
                if (n > 0.0f && n >= remaining) {
                    float lo = pow(float(i) * 0.0625f, 1.5f);
                    float hi = pow(float(i + 1) * 0.0625f, 1.5f);
                    if (lo <= snap && snap <= hi) return snap;
                    return mix(hi, lo, saturate(remaining / n));
                }
                remaining -= n;
            }
            return 0.0f;
        }

        struct PADExposureState {
            float4 output;
            float targets[10];
            uint count;
        };

        // SetToneMapScale uses the newest target until all ten slots are
        // valid. Its weights are proportional to distance from slot five.
        inline float padToneMapGoal(device PADExposureState &state, float next, float2 bounds) {
            if (state.count < 10u) {
                state.targets[state.count] = next;
                state.count += 1u;
                if (state.count < 10u) return next;
            } else {
                for (uint i = 1u; i < 10u; ++i) state.targets[i-1u] = state.targets[i];
                state.targets[9] = next;
            }
            float sum = 0.0f, weights = 0.0f;
            for (int i = 0; i < 10; ++i) {
                float weight = float(abs(i - 5)) * 0.2f;
                sum += weight * state.targets[i];
                weights += weight;
            }
            return clamp(sum * (1.0f / weights), bounds.x, bounds.y);
        }

        kernel void padExposureMeter(texture2d<float, access::read> image [[texture(0)]],
                                      device PADExposureState &state [[buffer(0)]],
                                      constant float4 &limits [[buffer(1)]],
                                      constant float2 &timing [[buffer(2)]],
                                      uint lane [[thread_index_in_threadgroup]])
        {
            threadgroup uint bins[128 * 16];
            float previous = state.output.x;
            for (uint j = 0; j < 16; ++j) bins[16*lane+j] = 0u;
            float2 size = float2(image.get_width(), image.get_height());
            for (uint i = lane; i < 4096; i += 128) {
                float2 uv = (float2(i % 64u, i / 64u) + 0.5f) / 64.0f;
                uv = (uv - 0.5f) * float2(0.90f, 0.85f) + 0.5f;
                float3 rgb = image.read(uint2(uv * size)).rgb;
                float luma = dot(rgb, float3(0.2125f,0.7154f,0.0721f)) * previous;
                uint bin = min(15u, uint(16.0f * pow(saturate(luma), 2.0f / 3.0f)));
                bins[16*lane+bin] += 1u;
            }
            threadgroup_barrier(mem_flags::mem_threadgroup);
            if (lane < 16u) {
                uint count = 0;
                for (uint i = lane; i < 2048; i += 16) count += bins[i];
                bins[lane] = count;
            }
            threadgroup_barrier(mem_flags::mem_threadgroup);
            if (lane == 0) {
                float bright = padBrightBorder(bins, 0.02f, 0.60f);
                float median = padBrightBorder(bins, 0.50f, -1.0f);
                float change = max(0.60f / max(bright, 0.0001f), 0.03f / max(median, 0.0001f));
                float goal = clamp(max(0.001f, previous * change), limits.x, limits.y);
                if (timing.y <= 0.0f) goal = padToneMapGoal(state, goal, limits.xy);
                float rate = 2.0f * limits.z * (1.0f + 2.0f * saturate((previous-goal)/1.5f));
                float alpha = rate == 0.0f ? 1.0f : min(1.0f/64.0f, rate*timing.x);
                float exposure = timing.y > 0.0f ? timing.y : mix(previous, goal, alpha);
                state.output = float4(exposure, limits.w, bright, median);
            }
        }

        kernel void padBloomDownsample(texture2d<float> image [[texture(0)]],
                                       texture2d<float, access::write> dst [[texture(1)]],
                                       uint2 p [[thread_position_in_grid]])
        {
            if (p.x >= dst.get_width() || p.y >= dst.get_height()) return;
            constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
            float2 uv = (float2(p) + 0.5f) / float2(dst.get_width(),dst.get_height());
            float2 d = 1.0f / float2(image.get_width(),image.get_height());
            float2 e = float2(d.x,-d.y);
            float4 sum = image.sample(s,uv-d,level(0)) + image.sample(s,uv-e,level(0))
                       + image.sample(s,uv+e,level(0)) + image.sample(s,uv+d,level(0));
            dst.write(float4(0.25f * sum.rgb, 1.0f), p);
        }

        kernel void padBloomBlur(texture2d<float> image [[texture(0)]],
                                texture2d<float, access::write> dst [[texture(1)]],
                                constant float2 &axis [[buffer(0)]],
                                uint2 p [[thread_position_in_grid]])
        {
            if (p.x >= dst.get_width() || p.y >= dst.get_height()) return;
            constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
            float2 uv = (float2(p) + 0.5f) / float2(dst.get_width(),dst.get_height());
            const float offsets[] = {1.3366f,3.4295f,5.4264f,7.4359f,9.4436f,11.4401f};
            const float weights[] = {0.2185f,0.0821f,0.0461f,0.0262f,0.0162f,0.0102f};
            float4 c = image.sample(s,uv,level(0)) * 0.2013f;
            for (uint i = 0; i < 6; ++i) {
                float2 d = axis * offsets[i];
                c += weights[i] * (image.sample(s,uv+d,level(0)) + image.sample(s,uv-d,level(0)));
            }
            dst.write(c,p);
        }

        struct WorldSceneCopyVertexOutput
        {
            float4 position [[position]];
        };

        vertex WorldSceneCopyVertexOutput worldSceneCopyVertexMain(
            uint vertexID [[vertex_id]]
        )
        {
            const float2 positions[3] = {
                float2(-1.0, -1.0),
                float2( 3.0, -1.0),
                float2(-1.0,  3.0)
            };
            WorldSceneCopyVertexOutput output;
            output.position = float4(positions[vertexID], 0.0, 1.0);
            return output;
        }

        inline float4 padFloatCombine(float4 scene, float4 glow, float2 uv, float exposure,
                                      float4 settings, float4 lens) {
            float2 offset = (uv - 0.5f) * 2.0f;
            float radius = saturate(1.0f - 0.5f * dot(offset,offset));
            float vig = lens.z == 0.0f ? 1.0f : pow(radius, lens.z);
            scene = mix(scene, glow, (1.0f - vig) * lens.w);
            scene = mix(glow, scene, settings.x + settings.w * scene.a * lens.w);
            float3 cut = select(float3(0.0f), float3(1.0f), glow.rgb < scene.rgb);
            scene.rgb = mix(scene.rgb, cut, settings.y);
            glow.rgb = min(glow.rgb * sqrt(exposure), float3(1.0f));
            float lum = saturate(dot(glow.rgb, float3(0.30f,0.59f,0.11f)));
            float weight = lens.x == 0.0f ? 1.0f : pow(lum, lens.x);
            scene.rgb *= exposure;
            scene += (settings.z * weight) * glow;
            scene.rgb *= max(lens.y, vig);
            return scene;
        }

        fragment float4 worldSceneCopyFragmentMain(
            WorldSceneCopyVertexOutput input [[stage_in]],
            texture2d<float> sceneColor [[texture(2)]],
            texture2d<float> warpMap [[texture(4)]],
            texture2d<float> glow [[texture(5)]],
            constant float4 &hdr [[buffer(3)]],
            constant float4 *combine [[buffer(4)]],
            texture2d<float> secondaryMap [[texture(6)]],
            texture2d<float> refractTintMap [[texture(7)]],
            constant float4 *overlay [[buffer(2)]]
        )
        {
            constexpr sampler sceneSampler(coord::normalized, address::clamp_to_edge, filter::linear);
            constexpr sampler bumpSampler(coord::normalized, address::repeat, filter::linear, mip_filter::linear);
            float2 size = float2(sceneColor.get_width(), sceneColor.get_height());
            float2 uv = input.position.xy / size;
            float4 warp = overlay[0];
            uint mode = uint(warp.w) & 3u;
            float4 scene = sceneColor.sample(sceneSampler, uv);
            if (mode != 0u)
            {
                float3 st = float3(uv, 1.0);
                float2 normalUV = float2(dot(overlay[2].xyz, st), dot(overlay[3].xyz, st));
                float4 n = warpMap.sample(bumpSampler, normalUV);
                float2 shift = mode == 3u
                    ? max((n.rg * 255.0 - 128.0) / 127.0, float2(-1.0))
                    : n.rg * 2.0 - 1.0;
                // Refract DX9 combines the decoded normals before distortion.
                // Only the primary alpha scales the offset, never the tint.
                if (warp.x > 0.0) {
                    float2 secondUV = float2(dot(overlay[4].xyz, st), dot(overlay[5].xyz, st));
                    float3 second = secondaryMap.sample(bumpSampler, secondUV).xyz;
                    float3 sum = (n.xyz + second) * 2.0 - 2.0;
                    shift = sum.xy * rsqrt(max(dot(sum, sum), 1.0e-12f));
                }
                float strength = mode == 1u ? n.a : 1.0;
                float2 p = uv + shift * (strength * warp.z);
                float3 warped;
                if (warp.w >= 4.0)
                {
                    // Refract DX9 BLUR=1: four bilinear taps cover the 3x3 kernel.
                    float2 d = float2(-0.5, 1.0) / 512.0;
                    warped = (4.0 * sceneColor.sample(sceneSampler, p + d.xx).rgb +
                              2.0 * sceneColor.sample(sceneSampler, p + d.yx).rgb +
                              2.0 * sceneColor.sample(sceneSampler, p + d.xy).rgb +
                                    sceneColor.sample(sceneSampler, p + d.yy).rgb) / 9.0;
                }
                else { warped = sceneColor.sample(sceneSampler, p).rgb; }
                float3 tint = overlay[1].rgb;
                if (overlay[1].w > 0.0) {
                    tint *= 2.0 * refractTintMap.sample(bumpSampler, normalUV).rgb;
                }
                scene.rgb = warped * tint;
            }
            if (hdr.y > 0.0f) {
                // screenspaceeffect_vs20 offsets the bloom UV by one small-FB texel.
                float2 bloomUV = uv + 1.0f / float2(glow.get_width(), glow.get_height());
                float4 settings = combine[0];
                settings.z = hdr.y;
                scene = padFloatCombine(scene, glow.sample(sceneSampler, bloomUV), uv,
                                        hdr.x, settings, combine[1]);
            } else {
                // HDRFinal_Float_NoBloom uses floattoscreen, skipping all lens effects.
                scene.rgb *= hdr.x;
            }
            return gmodWorldOutput(scene.rgb, scene.a);
        }

        float4 gmodWaterRenderTargetComposite(
            WorldVertexOutput input,
            constant WorldUniforms &uniforms,
            constant WorldWaterUniforms &water,
            float3 tangentNormal,
            float3 cubeNormal,
            float2 distortionOffset,
            float distortionAlpha,
            texture2d<float> refractionColor,
            texture2d<float> reflectionColor,
            texturecube<float> envCube
        )
        {
            constexpr sampler sceneSampler(
                coord::normalized,
                address::clamp_to_edge,
                filter::linear
            );
            float2 viewport = max(
                water.sourceAmountsAndViewport.zw,
                float2(1.0)
            );
            float2 baseUV = input.position.xy / viewport;
            uint targetFlags = uint(
                max(water.cameraEyeAndTargetFlags.w, 0.0) + 0.5
            );
            bool hasReflection = (targetFlags & 1u) != 0u;
            bool hasRefraction = (targetFlags & 2u) != 0u;
            bool isAboveWater = water.fogStartEndAboveAndEnabled.z > 0.5;
            bool hasWaterFog = water.fogStartEndAboveAndEnabled.w > 0.5;
            // PS 1.1 uses texbem with independent DuDv, PS 1.4 scales
            // normal.xy by mip alpha. Neither reads DX9 shore depth or blur.
            if (water.refractTint.w > 1.5f) {
                bool ps14 = water.refractTint.w > 2.5f;
                float2 offset = ps14 ? tangentNormal.xy * distortionAlpha
                    : (water.cameraForwardAndDistortionEncoding.w >= 2.0f ? distortionOffset : float2(0.0f));
                float3 color = water.fogColorAndAlpha.rgb;
                if (hasRefraction) {
                    float2 r = baseUV + offset * water.sourceAmountsAndViewport.y;
                    color = refractionColor.sample(sceneSampler,r).rgb;
                }
                if (hasReflection) {
                    float2 v = float2(baseUV.x,1.0f-baseUV.y) + offset * water.sourceAmountsAndViewport.x;
                    float3 reflected = reflectionColor.sample(sceneSampler,v).rgb * water.reflectTint.rgb;
                    if (hasRefraction) {
                        float3 eye = padStudioUnit(water.cameraEyeAndTargetFlags.xyz - input.worldPosition);
                        float3 normal = gmodWaterWorldNormal(input,tangentNormal);
                        color = padWaterDX80Blend(color,water.refractTint.rgb,reflected,dot(eye,normal));
                    } else {
                        color = reflected;
                    }
                } else {
                    if (hasRefraction) color *= water.refractTint.rgb;
                    color = padCheapWater(input,water,cubeNormal,envCube,color,1.0f,hasRefraction);
                }
                return gmodWorldFogOutput(input,uniforms,color,1.0f);
            }
            float waterFogDepthValue = 1.0;
            if (isAboveWater && hasRefraction && hasWaterFog)
            {
                waterFogDepthValue = refractionColor.sample(
                    sceneSampler,
                    baseUV
                ).a;
            }
            // WaterCheap uses the shore depth before the expensive pass distorts its UVs.
            float shoreDepth = waterFogDepthValue;
            float2 amounts = water.sourceAmountsAndViewport.xy;
            // `water_ps2x_helper.h` scales both dependent UV amounts by the
            // unwarped depth target for Water materials without `$basetexture`.
            bool blurred = hasRefraction && water.normalRow1.w > 0.5f;
            if (!blurred) amounts *= waterFogDepthValue;
            float2 normalOffset = distortionOffset * distortionAlpha;
            float2 reflectionBase = float2(baseUV.x, 1.0 - baseUV.y);
            float2 reflectionUV = reflectionBase + normalOffset * amounts.x;
            float2 refractionUV = baseUV + normalOffset * amounts.y;
            float4 refractedSample = float4(0.0f);
            if (blurred) {
                // Water ps_2_b averages both colour and the depth in alpha
                // at fixed normalised offsets, independent of the viewport.
                for (int y = -2; y <= 2; ++y) {
                    for (int x = -2; x <= 2; ++x) {
                        float2 tap = refractionUV + float2(float(x),float(y)) * 0.005f;
                        refractedSample += refractionColor.sample(sceneSampler,tap,level(0.0f));
                    }
                }
                refractedSample *= 0.04f;
                refractedSample.rgb *= water.refractTint.rgb;
            } else {
                refractedSample = refractionColor.sample(sceneSampler,refractionUV);
            }
            if (isAboveWater && hasRefraction && hasWaterFog)
            {
                waterFogDepthValue = refractedSample.a;
            }
            float3 refracted = refractedSample.rgb;
            float3 reflected = reflectionColor.sample(sceneSampler,reflectionUV).rgb * water.reflectTint.rgb;
            float3 fog = gmodDecodeDisplaySRGB(water.fogColorAndAlpha.rgb);
            if (hasRefraction && hasWaterFog)
            {
                float fogFactor;
                if (isAboveWater)
                {
                    fogFactor = saturate(waterFogDepthValue - 0.05);
                }
                else
                {
                    constexpr float nearPlane = 1.0;
                    constexpr float farPlane = 65536.0;
                    float forwardDistance = dot(
                        input.worldPosition -
                            water.cameraEyeAndTargetFlags.xyz,
                            water.cameraForwardAndDistortionEncoding.xyz
                    );
                    float projectedDepth = (
                        forwardDistance * farPlane - nearPlane * farPlane
                    ) / (farPlane - nearPlane);
                    fogFactor = saturate(
                        (projectedDepth -
                            water.fogStartEndAboveAndEnabled.x) /
                        (water.fogStartEndAboveAndEnabled.y -
                            water.fogStartEndAboveAndEnabled.x)
                    );
                }
                refracted = mix(refracted, fog, fogFactor);
            }
            float3 composed = fog;
            if (hasReflection && hasRefraction)
            {
                float3 worldNormal = gmodWaterWorldNormal(
                    input,
                    tangentNormal
                );
                float3 eyeVector = normalize(
                    water.cameraEyeAndTargetFlags.xyz - input.worldPosition
                );
                #ifdef PAD_SOURCE_COMMON
                float fresnel = PADWaterFresnel(eyeVector, worldNormal, waterFogDepthValue, hasWaterFog);
                #else
                float normalDotEye = saturate(dot(worldNormal, eyeVector));
                float fresnel = pow(1.0 - normalDotEye, 5.0);
                if (hasWaterFog)
                {
                    fresnel *= saturate(
                        (waterFogDepthValue - 0.05) * 20.0
                    );
                }
                #endif
                composed = mix(refracted, reflected, fresnel);
            }
            else if (hasReflection)
            {
                composed = reflected;
            }
            else if (hasRefraction)
            {
                composed = refracted;
            }
            composed = padCheapWater(input,water,cubeNormal,envCube,composed,shoreDepth,hasRefraction);
            return float4(composed,1.0f);
        }

        fragment float4 worldWaterCompositeSolidFragmentMain(
            WorldVertexOutput input [[stage_in]],
            constant WorldUniforms &uniforms [[buffer(1)]],
            constant WorldWaterUniforms &water [[buffer(2)]],
            texture2d<float> refractionColor [[texture(2)]],
            texture2d<float> reflectionColor [[texture(3)]],
            texturecube<float> envCube [[texture(7)]]
        )
        {
            return gmodWaterRenderTargetComposite(
                input,
                uniforms,
                water,
                float3(0.0, 0.0, 1.0),
                float3(0.0, 0.0, 1.0),
                float2(0.0),
                1.0,
                refractionColor,
                reflectionColor, envCube
            );
        }

        fragment float4 worldWaterCompositeNormalFragmentMain(
            WorldVertexOutput input [[stage_in]],
            constant WorldUniforms &uniforms [[buffer(1)]],
            constant WorldWaterUniforms &water [[buffer(2)]],
            texture2d<float> normalTexture [[texture(0)]],
            texture2d<float> uvTexture [[texture(4)]],
            sampler uvSampler [[sampler(1)]],
            sampler normalSampler [[sampler(0)]],
            texture2d<float> refractionColor [[texture(2)]],
            texture2d<float> reflectionColor [[texture(3)]],
            texturecube<float> envCube [[texture(7)]]
        )
        {
            float2 animatedUV = gmodTerrainUV(input.uv,water.normalRow0,water.normalRow1);
            uint mode = uint(max(water.cameraForwardAndDistortionEncoding.w, 0.0) + 0.5);
            float4 texel = padWaterNormalTexel(input,water,normalTexture,normalSampler,animatedUV,mode);
            bool onlyDuDv = mode == 2u || mode == 3u;
            float3 normal = onlyDuDv ? float3(0, 0, 1) : texel.rgb * 2.0 - 1.0;
            float2 offset = normal.xy;
            float alpha = texel.a;
            if (mode >= 2u)
            {
                float2 rg = onlyDuDv ? texel.rg : uvTexture.sample(uvSampler, animatedUV).rg;
                // Decode biased V8U8 after linear filtering. Zero is 128/255.
                offset = mode == 3u || mode == 5u
                    ? max((rg * 255.0 - 128.0) / 127.0, float2(-1.0))
                    : rg * 2.0 - 1.0;
                alpha = 1.0;
            }
            // WaterCheap_vs20 deliberately bypasses BUMPTRANSFORM for the
            // first sample. It still uses the two scrolling extra samples.
            float3 cubeNormal = normal;
            if (water.refractTint.w < 1.5f && water.cubeParameters.w > 0.5f && mode == 1u) {
                cubeNormal = padWaterNormalTexel(input,water,normalTexture,normalSampler,input.uv,mode).rgb
                    * 2.0f - 1.0f;
            }
            return gmodWaterRenderTargetComposite(
                input, uniforms, water, normal, cubeNormal, offset, alpha, refractionColor, reflectionColor, envCube
            );
        }

        struct SurfaceVertex
        {
            float2 position;
            float2 uv;
            float4 color;
        };

        struct SurfaceVertexOutput
        {
            float4 position [[position]];
            float2 uv;
            float4 color;
        };

        vertex SurfaceVertexOutput surfaceVertexMain(
            const device SurfaceVertex *vertices
                [[buffer(0)]],

            constant float2 &viewport
                [[buffer(1)]],

            uint vertexID
                [[vertex_id]]
        )
        {
            SurfaceVertex sourceVertex = vertices[vertexID];
            float2 normalized = sourceVertex.position / viewport;
            SurfaceVertexOutput output;
            output.position = float4(
                normalized.x * 2.0 - 1.0,
                1.0 - normalized.y * 2.0,
                0.0,
                1.0
            );
            output.uv = sourceVertex.uv;
            output.color = sourceVertex.color;
            return output;
        }

        fragment float4 surfaceSolidFragmentMain(
            SurfaceVertexOutput input [[stage_in]]
        )
        {
            return float4(
                input.color.rgb * input.color.a,
                input.color.a
            );
        }

        fragment float4 surfaceTexturedFragmentMain(
            SurfaceVertexOutput input [[stage_in]],

            texture2d<float> bitmap [[texture(0)]],

            sampler bitmapSampler [[sampler(0)]]
        )
        {
            float4 sample = bitmap.sample(bitmapSampler, input.uv);
            return float4(
                sample.rgb * input.color.rgb * input.color.a,
                sample.a * input.color.a
            );
        }
        """
    }
}
