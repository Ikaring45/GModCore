import CoreGraphics
import Foundation
import GModEngine
import ImageIO
import Metal
import UniformTypeIdentifiers
import simd

/// Consumes immutable CLIENT operations between the world/water pass and
/// tone mapping. The world projection, camera and decoded VTFs are shared with
/// the main renderer. Scratch targets are private to this view.
final class GModMetalLuaRenderer {
    private struct Vertex {
        let position, uv, tint: SIMD4<Float>
    }
    private struct Uniforms {
        let viewProjection: simd_float4x4
        let flags, eye, modulation, fog, ranges: SIMD4<Float>
        var p0 = SIMD4<Float>.zero, p1 = SIMD4<Float>.zero, p2 = SIMD4<Float>.zero
        var p3 = SIMD4<Float>.zero, p4 = SIMD4<Float>.zero, p5 = SIMD4<Float>.zero
    }
    private struct DepthKey: Hashable {
        let ignore, write: Bool
        let stencil: GMLuaRenderStencil
    }
    private let device: MTLDevice
    private let library: MTLLibrary
    private var pipelines = [Int:MTLRenderPipelineState]()
    private var depthStates = [DepthKey:MTLDepthStencilState]()
    private var targets = [String:MTLTexture]()

    // Do not allocate an uninitialized texture just because a VMT refers
    // to a target. Lua's render pass owns its contents and resolution.
    func colorTarget(named name: String) -> MTLTexture? {
        let key = "c:" + name
        return targets[key] ?? targets.first {
            $0.key.caseInsensitiveCompare(key) == .orderedSame
        }?.value
    }
    private var touched = Set<String>()
    private var white: MTLTexture?
    private var copyPipeline, depthPipeline: MTLComputePipelineState?
    // Apple mobile GPUs support separate depth and stencil attachments. A
    // Mac or Simulator requires a packed attachment for passes using both.
    #if os(macOS) || targetEnvironment(simulator) || targetEnvironment(macCatalyst)
    private let packed = true
    #else
    private let packed = false
    #endif
    private var depthTransfers = [MTLPixelFormat:MTLRenderPipelineState]()

    init(device: MTLDevice, library: MTLLibrary) {
        self.device = device
        self.library = library
    }

    private func pipeline(additive: Bool, multiply: Bool, stencil: Bool) -> MTLRenderPipelineState? {
        let key = (additive ? 1 : 0) | (stencil ? 2 : 0) | (multiply ? 4 : 0)
        if let found = pipelines[key] { return found }
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = library.makeFunction(name:"padLuaVertex")
        d.fragmentFunction = library.makeFunction(name:"padLuaFragment")
        d.depthAttachmentPixelFormat = .depth32Float
        if stencil {
            d.stencilAttachmentPixelFormat = packed ? .depth32Float_stencil8 : .stencil8
            if packed { d.depthAttachmentPixelFormat = .depth32Float_stencil8 }
        }
        guard let color = d.colorAttachments[0] else { return nil }
        color.pixelFormat = .rgba16Float
        color.isBlendingEnabled = true
        color.sourceRGBBlendFactor = multiply ? .zero : .sourceAlpha
        color.destinationRGBBlendFactor = multiply ? .sourceColor : (additive ? .one : .oneMinusSourceAlpha)
        color.sourceAlphaBlendFactor = .one
        color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        pipelines[key] = try? device.makeRenderPipelineState(descriptor:d)
        return pipelines[key]
    }

    private func depthState(_ style: GMLuaRenderStyle) -> MTLDepthStencilState? {
        let s = style.stencil
        let key = DepthKey(ignore:style.ignoreZ,write:style.writeZ,stencil:s)
        if let found = depthStates[key] { return found }
        let d = MTLDepthStencilDescriptor()
        d.depthCompareFunction = style.ignoreZ ? .always : .lessEqual
        d.isDepthWriteEnabled = style.writeZ
        if s.enabled {
            let operations: [MTLStencilOperation] = [.keep,.zero,.replace,.incrementClamp,.decrementClamp,
                                                      .invert,.incrementWrap,.decrementWrap]
            let functions: [MTLCompareFunction] = [.never,.less,.equal,.lessEqual,.greater,.notEqual,.greaterEqual,.always]
            let test = MTLStencilDescriptor()
            test.stencilCompareFunction = functions[s.comparison-1]
            test.stencilFailureOperation = operations[s.fail-1]
            test.depthFailureOperation = operations[s.depthFail-1]
            test.depthStencilPassOperation = operations[s.pass-1]
            test.readMask = s.readMask
            test.writeMask = s.writeMask
            d.frontFaceStencil = test
            d.backFaceStencil = test
        }
        if depthStates.count >= 128 { depthStates.removeAll(keepingCapacity:true) }
        depthStates[key] = device.makeDepthStencilState(descriptor:d)
        return depthStates[key]
    }

    private func texture(_ key: String, _ w: Int, _ h: Int, _ format: MTLPixelFormat,
                         _ buffer: MTLCommandBuffer) -> MTLTexture? {
        if let t = targets[key], t.width == w, t.height == h, t.pixelFormat == format {
            touched.insert(key)
            return t
        }
        let cap = 192 * 1024 * 1024
        let size = w*h*(format == .stencil8 ? 1 : (format == .depth32Float ? 4 : 8))
        guard w > 0, h > 0, w <= 8192, h <= 8192, size <= cap else { return nil }
        targets[key] = nil
        var used = targets.values.reduce(0) { $0 + $1.allocatedSize }
        if used + size > cap || targets.count >= 64 {
            for old in targets.keys.sorted() where !touched.contains(old) {
                if let unused = targets.removeValue(forKey:old) { used -= unused.allocatedSize }
                if used + size <= cap && targets.count < 64 { break }
            }
        }
        guard used + size <= cap, targets.count < 64 else { return nil }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:format,width:w,height:h,mipmapped:false)
        d.storageMode = .private
        d.usage = [.renderTarget]
        if format != .stencil8 { d.usage.insert(.shaderRead) }
        if format == .rgba16Float { d.usage.insert(.shaderWrite) }
        guard let t = device.makeTexture(descriptor:d) else { return nil }
        t.label = "CLIENT " + key
        // Explicit initialization also covers a target sampled before its first write.
        let pass = MTLRenderPassDescriptor()
        if format == .depth32Float || format == .depth32Float_stencil8 {
            pass.depthAttachment.texture = t
            pass.depthAttachment.loadAction = .clear
            pass.depthAttachment.clearDepth = 1
            pass.depthAttachment.storeAction = .store
            if format == .depth32Float_stencil8 {
                pass.stencilAttachment.texture = t
                pass.stencilAttachment.loadAction = .clear
                pass.stencilAttachment.storeAction = .store
            }
        } else if format == .stencil8 {
            pass.stencilAttachment.texture = t
            pass.stencilAttachment.loadAction = .clear
            pass.stencilAttachment.storeAction = .store
        } else {
            pass.colorAttachments[0].texture = t
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = MTLClearColorMake(0,0,0,0)
            pass.colorAttachments[0].storeAction = .store
        }
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor:pass) else { return nil }
        encoder.endEncoding()
        targets[key] = t
        touched.insert(key)
        return t
    }

    @discardableResult
    private func transferDepth(_ buffer: MTLCommandBuffer, from input: MTLTexture, to output: MTLTexture) -> Bool {
        let key = output.pixelFormat
        if depthTransfers[key] == nil {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name:"padLuaDepthVertex")
            d.fragmentFunction = library.makeFunction(name:"padLuaDepthFragment")
            d.depthAttachmentPixelFormat = key
            if key == .depth32Float_stencil8 { d.stencilAttachmentPixelFormat = key }
            depthTransfers[key] = try? device.makeRenderPipelineState(descriptor:d)
        }
        let pass = MTLRenderPassDescriptor()
        pass.depthAttachment.texture = output
        pass.depthAttachment.loadAction = .dontCare
        pass.depthAttachment.storeAction = .store
        if key == .depth32Float_stencil8 {
            pass.stencilAttachment.texture = output
            pass.stencilAttachment.loadAction = .load
            pass.stencilAttachment.storeAction = .store
        }
        let d = MTLDepthStencilDescriptor()
        d.depthCompareFunction = .always
        d.isDepthWriteEnabled = true
        guard let pipeline = depthTransfers[key], let state = device.makeDepthStencilState(descriptor:d),
              let encoder = buffer.makeRenderCommandEncoder(descriptor:pass) else { return false }
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(state)
        encoder.setFragmentTexture(input,index:0)
        encoder.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3)
        encoder.endEncoding()
        return true
    }

    private func fillTexture() -> MTLTexture? {
        if let white { return white }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba8Unorm,width:1,height:1,mipmapped:false)
        d.storageMode = .shared
        d.usage = .shaderRead
        white = device.makeTexture(descriptor:d)
        var texel = UInt32.max
        white?.replace(region:MTLRegionMake2D(0,0,1,1),mipmapLevel:0,withBytes:&texel,bytesPerRow:4)
        return white
    }

    @discardableResult
    private func filter(_ buffer: MTLCommandBuffer, _ input: MTLTexture, _ output: MTLTexture,
                        region: SIMD4<Float> = SIMD4(0,0,1,1), options: SIMD4<Float> = .zero) -> Bool {
        let depth = input.pixelFormat == .depth32Float
        if depth, depthPipeline == nil, let f = library.makeFunction(name:"padLuaDepth") {
            depthPipeline = try? device.makeComputePipelineState(function:f)
        }
        if !depth, copyPipeline == nil, let f = library.makeFunction(name:"padLuaCopy") {
            copyPipeline = try? device.makeComputePipelineState(function:f)
        }
        guard input !== output, let pipeline = depth ? depthPipeline : copyPipeline,
              let encoder = buffer.makeComputeCommandEncoder() else { return false }
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(input,index:0)
        encoder.setTexture(output,index:1)
        if !depth {
            var rect = region, params = options
            encoder.setBytes(&rect,length:16,index:0)
            encoder.setBytes(&params,length:16,index:1)
        }
        encoder.dispatchThreadgroups(MTLSize(width:(output.width+7)/8,height:(output.height+7)/8,depth:1),
                                     threadsPerThreadgroup:MTLSize(width:8,height:8,depth:1))
        encoder.endEncoding()
        return true
    }

    static func viewport(_ rect: SIMD4<Float>, _ width: Int, _ height: Int) -> MTLViewport? {
        let x = max(0,Double(rect.x)), y = max(0,Double(rect.y))
        let w = min(1,Double(rect.x+rect.z))-x, h = min(1,Double(rect.y+rect.w))-y
        guard w > 0 && h > 0 else { return nil }
        return MTLViewport(originX:x*Double(width),originY:y*Double(height),
                           width:w*Double(width),height:h*Double(height),znear:0,zfar:1)
    }

    func encode(_ frame: GMLuaRenderFrame, buffer: MTLCommandBuffer, color: MTLTexture, depth: MTLTexture,
                matrix: simd_float4x4, eye: SIMD3<Float>, forward: SIMD3<Float>, up: SIMD3<Float>,
                material: ([String]) -> (MTLTexture,Bool)?,
                view: (GMLuaRenderView,MTLViewport,MTLRenderPassDescriptor) -> Void) {
        guard !frame.commands.isEmpty else { return }
        touched.removeAll(keepingCapacity:true)
        let source: (SIMD3<Float>) -> SourceVector3 = { SourceVector3(-$0.z,-$0.x,$0.y) }
        let position = source(eye)
        let right = simd_normalize(simd_cross(forward,up))
        let vertical = simd_normalize(simd_cross(right, forward))
        var resolvedDepth: MTLTexture?
        var stencilClear = Set<String>()
        func target(_ t: GMLuaRenderTarget) -> MTLTexture? {
            if t.depthOnly, let resolvedDepth { return resolvedDepth }
            let w = t.fullSize ? color.width : t.width, h = t.fullSize ? color.height : t.height
            guard let result = texture("c:"+t.name,w,h,.rgba16Float,buffer) else { return nil }
            if t.depthOnly {
                guard filter(buffer,depth,result) else { return nil }
                resolvedDepth = result
            }
            return result
        }

        for command in frame.commands {
            let s = command.style
            let c: MTLTexture
            if let destination = s.destination {
                guard let image = target(destination) else { continue }
                c = image
            } else { c = color }
            switch command.action {
            case .copy(let output):
                if let to = target(output) { filter(buffer,c,to) }
                continue
            case let .blur(t,amount,passes):
                guard let image = target(t),
                      let scratch = texture("blur",image.width,image.height,.rgba16Float,buffer) else { continue }
                for _ in 0..<passes {
                    guard filter(buffer,image,scratch,options:SIMD4(amount.x,0,0,0)) else { break }
                    filter(buffer,scratch,image,options:SIMD4(0,amount.y,0,0))
                }
                continue
            case .capture(let request,let mailbox):
                capture(request,mailbox,texture:c,buffer:buffer)
                continue
            case .hud: continue // Composited on the foreground pass using the actual VGUI snapshot.
            default: break
            }
            let name = s.destination?.name ?? ""
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = c
            pass.colorAttachments[0].loadAction = .load
            pass.colorAttachments[0].storeAction = .store
            guard let d = s.destination == nil ? depth : texture("z:"+name,c.width,c.height,.depth32Float,buffer),
                  let viewport = Self.viewport(s.viewport,c.width,c.height) else { continue }
            pass.depthAttachment.texture = d
            pass.depthAttachment.loadAction = .load
            pass.depthAttachment.storeAction = .store
            pass.depthAttachment.clearDepth = 1
            if case .view(let request) = command.action {
                // A Metal depth clear covers the whole attachment, even for a
                // small viewport. Keep the main scene for subsequent depth
                // reads, tests and the projected Studio pass.
                if s.destination == nil {
                    guard let scratch = texture("viewZ",c.width,c.height,.depth32Float,buffer) else { continue }
                    pass.depthAttachment.texture = scratch
                }
                view(request,viewport,pass)
                continue
            }
            let clearStencil: Bool
            if case let .clear(rgba,z,stencil) = command.action {
                clearStencil = stencil
                if let rgba {
                    pass.colorAttachments[0].loadAction = .clear
                    let decode: (Float) -> Float = GModMetalWorldColorSpaceContract.decodeDisplaySRGB
                    pass.colorAttachments[0].clearColor = MTLClearColorMake(
                        Double(decode(rgba.x)),Double(decode(rgba.y)),Double(decode(rgba.z)),Double(rgba.w))
                }
                if z {
                    pass.depthAttachment.loadAction = .clear
                    resolvedDepth = nil
                }
            } else { clearStencil = false }
            var restoreDepth: MTLTexture?
            if s.stencil.enabled || clearStencil {
                let format: MTLPixelFormat = packed ? .depth32Float_stencil8 : .stencil8
                guard let stencil = texture("s:"+name,c.width,c.height,format,buffer) else { continue }
                if packed {
                    let cleared = pass.depthAttachment.loadAction == .clear
                    guard cleared || transferDepth(buffer,from:d,to:stencil) else { continue }
                    if cleared || s.writeZ { restoreDepth = stencil }
                    pass.depthAttachment.texture = stencil
                }
                pass.stencilAttachment.texture = stencil
                let first = stencilClear.insert(name).inserted
                pass.stencilAttachment.loadAction = clearStencil || first ? .clear : .load
                pass.stencilAttachment.storeAction = .store
            }
            defer {
                if let restoreDepth { transferDepth(buffer,from:restoreDepth,to:d) }
            }
            guard case let .draw(geometry) = command.action else {
                buffer.makeRenderCommandEncoder(descriptor:pass)?.endEncoding()
                continue
            }
            let image: MTLTexture
            var additive = false, missing = false
            if let t = s.texture {
                guard let output = target(t), output !== c else { continue }
                image = output
            } else if !s.materials.isEmpty, let (tex,add) = material(s.materials) {
                image = tex
                additive = add
            } else {
                guard let white = fillTexture() else { continue }
                image = white
                missing = !s.materials.isEmpty
            }
            let primitive: MTLPrimitiveType
            let screen: Bool
            switch geometry {
            case .beam: primitive = .triangleStrip; screen = false
            case .lines: primitive = .line; screen = false
            case .screen: primitive = .triangle; screen = true
            default: primitive = .triangle; screen = false
            }
            let verts = geometry.vertices(eye:position,right:source(right),up:source(vertical)).map { v in
                Vertex(position:SIMD4(v.position.x,v.position.y,v.position.z,1),
                       uv:SIMD4(v.uv.x,v.uv.y,0,0),tint:v.color)
            }
            let planes = s.clipping ? s.planes : []
            var uniforms = Uniforms(viewProjection:matrix,
                flags:SIMD4(screen ? 1:0,Float(planes.count),Float(s.fogMode),missing ? 1:0),
                eye:SIMD4(position.x,position.y,position.z,1), modulation:s.modulation, fog:s.fog,
                ranges:SIMD4(s.fogRange.x,s.fogRange.y,s.depth.x,s.depth.y))
            for (i,plane) in planes.enumerated() {
                switch i {
                case 0: uniforms.p0 = plane
                case 1: uniforms.p1 = plane
                case 2: uniforms.p2 = plane
                case 3: uniforms.p3 = plane
                case 4: uniforms.p4 = plane
                default: uniforms.p5 = plane
                }
            }
            guard !verts.isEmpty,
                  let pipeline = pipeline(additive: additive || s.screenBlend == .add,
                                          multiply: s.screenBlend == .multiply, stencil: s.stencil.enabled),
                  let state = depthState(s), let encoder = buffer.makeRenderCommandEncoder(descriptor:pass) else { continue }
            defer { encoder.endEncoding() }
            encoder.label = "CLIENT render"
            encoder.setViewport(viewport)
            encoder.setRenderPipelineState(pipeline)
            encoder.setDepthStencilState(state)
            encoder.setStencilReferenceValue(s.stencil.reference)
            if case .triangles = geometry {
                encoder.setFrontFacing(s.cull == 0 ? .clockwise : .counterClockwise)
                encoder.setCullMode(.back)
            } else { encoder.setCullMode(.none) }
            encoder.setVertexBytes(&uniforms,length:MemoryLayout<Uniforms>.stride,index:1)
            encoder.setFragmentBytes(&uniforms,length:MemoryLayout<Uniforms>.stride,index:1)
            encoder.setFragmentTexture(image,index:0)
            verts.withUnsafeBytes { bytes in
                guard let base = bytes.baseAddress else { return }
                if bytes.count <= 4096 {
                    encoder.setVertexBytes(base,length:bytes.count,index:0)
                } else if let uploaded = device.makeBuffer(bytes:base,length:bytes.count,options:.storageModeShared) {
                    encoder.setVertexBuffer(uploaded,offset:0,index:0)
                } else { return }
                encoder.drawPrimitives(type:primitive,vertexStart:0,vertexCount:verts.count)
            }
            if s.writeZ { resolvedDepth = nil }
        }
    }

    private func capture(_ request: GMLuaRenderCapture, _ mailbox: GMLuaRenderReadback,
                         texture: MTLTexture, buffer: MTLCommandBuffer) {
        let r = request.rect
        let w = r.z, h = r.w
        guard w > 0, h > 0, w <= 8192, h <= 8192, w*h <= 8_388_608, mailbox.reserve() else { return }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba8Unorm,width:w,height:h,mipmapped:false)
        descriptor.storageMode = .shared
        descriptor.usage = .shaderWrite
        let x = Float(request.size.x), y = Float(request.size.y)
        let region = SIMD4(Float(r.x)/x,Float(r.y)/y,Float(r.z)/x,Float(r.w)/y)
        guard let image = device.makeTexture(descriptor:descriptor),
              filter(buffer,texture,image,region:region,options:SIMD4(0,0,1,request.alpha && request.png ? 1:0)) else {
            mailbox.complete(request,data:nil)
            return
        }
        let pixels = CaptureImage(texture:image)
        buffer.addCompletedHandler { command in
            guard command.status == .completed else {
                mailbox.complete(request,data:nil)
                return
            }
            DispatchQueue.global(qos:.utility).async {
                let data = autoreleasepool { pixels.encoded(request) }
                mailbox.complete(request,data:data)
            }
        }
    }

    private struct CaptureImage: @unchecked Sendable {
        let texture: MTLTexture
        func encoded(_ request: GMLuaRenderCapture) -> Data? {
            let width = texture.width, height = texture.height, stride = width*4
            var bytes = Data(count:stride*height)
            bytes.withUnsafeMutableBytes { (b: UnsafeMutableRawBufferPointer) in
                guard let destination = b.baseAddress else { return }
                texture.getBytes(destination,bytesPerRow:stride,from:MTLRegionMake2D(0,0,width,height),mipmapLevel:0)
            }
            let output = NSMutableData()
            let codec = request.png ? UTType.png : UTType.jpeg
            let alpha: CGImageAlphaInfo = request.png && request.alpha ? .last : .noneSkipLast
            guard let provider = CGDataProvider(data:bytes as CFData),
                  let space = CGColorSpace(name:CGColorSpace.sRGB),
                  let image = CGImage(width:width,height:height,bitsPerComponent:8,bitsPerPixel:32,
                    bytesPerRow:stride,space:space,bitmapInfo:CGBitmapInfo(rawValue:alpha.rawValue),
                    provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent),
                  let destination = CGImageDestinationCreateWithData(output as CFMutableData,codec.identifier as CFString,1,nil)
            else { return nil }
            CGImageDestinationAddImage(destination,image,[
                kCGImageDestinationLossyCompressionQuality:Double(request.quality)/100
            ] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { return nil }
            return output as Data
        }
    }
}
