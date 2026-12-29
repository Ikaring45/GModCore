import Foundation
import GModLua

/// Per-CLIENT state on the session lane. Only finishFrame's value types (and
/// the capture mailbox) cross to the GPU. Never retain or execute Lua on Metal.
public final class GMLuaRenderCommandState {
    public var resolveModel: ((String, Int) throws -> GMLuaRenderModel?)? {
        didSet { selectedModel = nil }
    }
    // CLIENT halo redraws the same selection on every frame. Retain one
    // immutable bind mesh, never the entity's pose or a temporary Lua handle.
    private var selectedModel: (path: String, skin: Int, mesh: GMLuaRenderModel)?
    public var lighting: ((SourceVector3, SourceVector3?) -> SourceVector3?)?
    public var presentIntermediateFrame: ((GMLuaRenderFrame) throws -> Void)?

    private let metrics: GMLuaScreenMetrics
    private let types: GMLuaTypeSystem
    private let resources: GMLuaResourceRegistry
    private unowned let state: LuaState
    private var frame = GMLuaRenderFrame()
    private var style = GMLuaRenderStyle()
    private var targetValue: LuaValue = .nilValue
    private var stack = [(LuaValue,GMLuaRenderTarget?,SIMD4<Float>)]()
    private var beam: [GMLuaRenderBeamPoint]?
    private var override: GMLuaMaterialDescriptor?
    private var material: GMLuaMaterialDescriptor?
    private var ambient = SourceVector3(1,1,1)
    private var suppressLighting = false
    private var lightOrigin: SourceVector3?
    private var lights = [Int:SourceVector3]()
    private var vertexCount = 0
    private var effects = 0
    private var models = 0
    private var cameras: [(is2D: Bool, ignoreZ: Bool)] = []
    private var cameraIgnoreZ = false
    var inCamera2D: Bool { cameras.last?.is2D == true }
    private let captures = GMLuaRenderReadback()
    private let presentation = GMLuaRenderPresentation()

    private init(_ state: LuaState, _ types: GMLuaTypeSystem, _ metrics: GMLuaScreenMetrics, _ resources: GMLuaResourceRegistry) {
        self.state = state
        self.types = types
        self.metrics = metrics
        self.resources = resources
    }

    private static let names = """
        GetDXLevel SupportsPixelShaders_1_4 SupportsPixelShaders_2_0 SupportsVertexShaders_2_0 SupportsHDR
        SetMaterial SetColorMaterial SetColorMaterialIgnoreZ MaterialOverride SetColorModulation SetBlend
        GetColorModulation GetBlend SuppressEngineLighting SetLightingOrigin SetModelLighting ResetModelLighting ComputeLighting
        DrawLine DrawBeam StartBeam AddBeam EndBeam DrawBox DrawWireframeBox DrawQuadEasy DrawSprite Model
        DrawScreenQuad DrawScreenQuadEx DrawTextureToScreen DrawTextureToScreenRect
        CullMode DepthRange EnableClipping PushCustomClipPlane PopCustomClipPlane
        FogMode FogColor FogMaxDensity FogStart FogEnd SetStencilEnable SetStencilCompareFunction
        SetStencilWriteMask SetStencilTestMask SetStencilReferenceValue SetStencilPassOperation
        SetStencilFailOperation SetStencilZFailOperation ClearStencil
        GetRenderTarget SetRenderTarget PushRenderTarget PopRenderTarget Clear ClearDepth
        CopyRenderTargetToTexture UpdateScreenEffectTexture UpdateRefractTexture GetResolvedFullFrameDepth
        BlurRenderTarget RenderView RenderHUD Capture Spin
        """

    public static func install(into state: LuaState, typeSystem: GMLuaTypeSystem,
                               metrics: GMLuaScreenMetrics, resources: GMLuaResourceRegistry?,
                               entities: GMLuaEntityRegistry? = nil) throws -> GMLuaRenderCommandState {
        guard let resources, case let .table(table) = state.getGlobal("render") else {
            throw LuaError.runtime("render requires CLIENT resources")
        }
        let renderer = GMLuaRenderCommandState(state,typeSystem,metrics,resources)
        for token in names.split(whereSeparator: { $0.isWhitespace }) {
            let name = String(token)
            let function = LuaNativeFunctionBox({ [renderer] args in
                try renderer.invoke(name,args)
            }, debugName: "render." + name, gcReferences: { [weak renderer] in
                guard let renderer else { return [] }
                return [renderer.targetValue] + renderer.stack.map { $0.0 }
            })
            try state.setRawTableValue(.nativeFunction(function), for: .string(LuaString(name)), in: table)
        }
        for (prefix,tokens) in [
            ("STENCILCOMPARISONFUNCTION_", ["NEVER","LESS","EQUAL","LESSEQUAL","GREATER","NOTEQUAL","GREATEREQUAL","ALWAYS"]),
            ("STENCILOPERATION_", ["KEEP","ZERO","REPLACE","INCRSAT","DECRSAT","INVERT","INCR","DECR"])
        ] {
            for (i,name) in tokens.enumerated() {
                for p in [prefix,"STENCIL_"] { state.setGlobal(p+name, value:.number(Double(i+1))) }
            }
        }
        for (name,n) in ["MATERIAL_CULLMODE_CCW":0,"MATERIAL_CULLMODE_CW":1,
                         "MATERIAL_FOG_NONE":0,"MATERIAL_FOG_LINEAR":1,"MATERIAL_FOG_LINEAR_BELOW_FOG_Z":2] {
            state.setGlobal(name,value:.number(Double(n)))
        }
        let cam = LuaTable()
        for name in ["Start3D", "Start2D", "End3D", "End2D", "IgnoreZ"] {
            let function = LuaNativeFunctionBox({ [renderer] args in
                try renderer.camera(name, args)
                return []
            }, debugName: "cam." + name)
            try state.setRawTableValue(.nativeFunction(function), for: .string(LuaString(name)), in: cam)
        }
        state.setGlobal("cam", value: .table(cam))
        if let entities, let meta = typeSystem.metatable(named: "Entity") {
            let draw = LuaNativeFunctionBox({ [renderer, weak entities] args in
                guard let entity = args.first, let snapshot = entities?.canonicalSnapshot(for: entity),
                      let path = snapshot.model?.path, !path.isEmpty, renderer.models < 16 else { return [] }
                renderer.models += 1
                guard let mesh = try renderer.entityMesh(path: path, skin: snapshot.skin) else { return [] }
                try renderer.drawModel(mesh, transform: snapshot.transform)
                return []
            }, debugName: "Entity:DrawModel")
            try state.setRawTableValue(.nativeFunction(draw), for: .string("DrawModel"), in: meta)
        }
        return renderer
    }

    func entityMesh(path: String, skin: Int) throws -> GMLuaRenderModel? {
        if let selectedModel, selectedModel.path == path, selectedModel.skin == skin {
            return selectedModel.mesh
        }
        guard let mesh = try resolveModel?(path, skin) else { return nil }
        if mesh.vertices.count <= 65_536 && mesh.indices.count <= 262_144 && mesh.parts.count <= 512 {
            selectedModel = (path, skin, mesh)
        }
        return mesh
    }

    /// Stock halo.Render nests a screen-space stencil fill inside the current
    /// world camera. The mask must remain in the same command stream as the
    /// Studio geometry, rather than being replayed as a foreground HUD panel.
    private func camera(_ name: String, _ args: [LuaValue]) throws {
        if name == "IgnoreZ" {
            guard case .boolean(let enabled)? = args.first else { throw LuaError.runtime("cam.IgnoreZ expected a boolean") }
            cameraIgnoreZ = enabled
            return
        }
        let is2D = name.hasSuffix("2D")
        if name.hasPrefix("Start") {
            guard args.isEmpty, cameras.count < 16 else {
                throw LuaError.runtime("cam requires a current-view camera and at most 16 scopes")
            }
            cameras.append((is2D, cameraIgnoreZ))
        } else {
            guard let top = cameras.last, top.is2D == is2D else { throw LuaError.runtime("unmatched camera end") }
            cameraIgnoreZ = top.ignoreZ
            cameras.removeLast()
        }
    }

    func drawCameraRectangle(_ values: [Double], color: GMLuaSurfaceColor) throws {
        let size = metrics.viewport
        let w = Double(style.destination?.width ?? size.width)
        let h = Double(style.destination?.height ?? size.height)
        guard w > 0, h > 0, values[2] > 0, values[3] > 0 else { return }
        let rect = SIMD4(Float(values[0] / w), Float(values[1] / h),
                         Float(values[2] / w), Float(values[3] / h))
        guard rect.x.isFinite, rect.y.isFinite, rect.z.isFinite, rect.w.isFinite else { return }
        var s = style
        s.ignoreZ = true
        s.writeZ = false
        s.modulation = SIMD4(Float(color.red), Float(color.green), Float(color.blue), Float(color.alpha)) / 255
        try submit(.draw(.screen(rect)), style: s, vertices: 6)
    }

    public func beginFrame(ambient: SourceVector3 = SourceVector3(1,1,1)) {
        style = .init()
        targetValue = .nilValue
        stack.removeAll(keepingCapacity:true)
        cameras.removeAll(keepingCapacity: true)
        cameraIgnoreZ = false
        beam = nil
        material = nil
        override = nil
        self.ambient = ambient
        suppressLighting = false
        lights.removeAll(keepingCapacity:true)
        lightOrigin = nil
    }

    /// A failed post effect can otherwise leave the drawable cleared or a
    /// camera on the stack, obscuring the world and the next panel pass.
    func scopedPostEffects(_ invoke: () -> String?) {
        let start = frame.commands.count
        let counts = (vertexCount, effects, models)
        let depth = cameras.count
        let failure = invoke()
        guard failure != nil || cameras.count != depth else { return }
        frame.commands.removeSubrange(start...)
        (vertexCount, effects, models) = counts
        beginFrame(ambient: ambient)
    }

    public func finishFrame() -> GMLuaRenderFrame {
        defer {
            frame = .init()
            vertexCount = 0
            effects = 0
            models = 0
            beginFrame(ambient:ambient)
        }
        var result = frame
        result.presentation = presentation
        return result
    }

    private static func path(_ value: String) throws -> String {
        var path = value.lowercased().replacingOccurrences(of:"\\", with:"/")
        if path.hasPrefix("materials/") { path.removeFirst(10) }
        if path.hasSuffix(".vmt") || path.hasSuffix(".vtf") { path.removeLast(4) }
        guard !path.isEmpty, path.utf8.count <= 260, !path.hasPrefix("/"),
              !path.contains(".."), !path.contains(":"), !path.contains("\0") else {
            throw LuaError.runtime("render invalid material path")
        }
        return path
    }

    private func texture(_ value: LuaValue, readable: Bool = false) throws -> GMLuaRenderTarget {
        guard let texture = GMLuaResourceRegistry.textureDescriptor(from:value) else {
            throw LuaError.runtime("render expected an ITexture render target")
        }
        let name = try Self.path(texture.name.utf8String)
        let depth = name == "_rt_resolvedfulldepth"
        guard readable || !depth else { throw LuaError.runtime("render cannot write to resolved depth") }
        let size = metrics.viewport
        var width = size.width, height = size.height, full = true
        switch texture.kind {
        case .materialBaseTexture:
            throw LuaError.runtime("render cannot bind a file texture as a render target")
        case .renderTarget(let request):
            if request.sizeMode != 4 {
                width = request.width
                height = request.height
                full = false
            }
        case .engineRenderTarget where name.hasPrefix("_rt_smallfb"):
            width = max(1,width/4)
            height = max(1,height/4)
            full = false
        default: break
        }
        guard (1...8192).contains(width), (1...8192).contains(height), width*height <= 16_777_216 else {
            throw LuaError.runtime("render target exceeds image budget")
        }
        return .init(name:name,width:width,height:height,fullSize:full,depthOnly:depth)
    }

    private func configured(_ material: GMLuaMaterialDescriptor?) throws -> GMLuaRenderStyle {
        var s = style
        guard let material else { return s }
        let name = try Self.path((material.surfaceTexturePath ?? material.path).utf8String)
        s.ignoreZ = name == "color_ignorez"
        if let value = resources.boundTexture(parameter:"$basetexture", for:material),
           let bound = GMLuaResourceRegistry.textureDescriptor(from:value) {
            if case let .materialBaseTexture(path,_) = bound.kind {
                s.materials = [try Self.path(path.utf8String)]
            } else {
                s.texture = try texture(value, readable:true)
            }
        } else if !["color","color_ignorez","models/debug/debugwhite","debug/debugwhite"].contains(name) {
            s.materials = [name]
        }
        return s
    }

    private func submit(_ action: GMLuaRenderAction, style custom: GMLuaRenderStyle? = nil,
                        vertices: Int = 0, cost: Int = 0) throws {
        guard frame.commands.count < 2048, vertices <= 262_144 - vertexCount, cost <= 64 - effects else {
            throw LuaError.runtime("render frame command, geometry or effect budget exhausted")
        }
        var s = custom ?? style
        if cameraIgnoreZ { s.ignoreZ = true; s.writeZ = false }
        if let texture = s.texture, texture == s.destination {
            throw LuaError.runtime("render cannot sample its active render target")
        }
        frame.commands.append(.init(style:s,action:action))
        vertexCount += vertices
        effects += cost
    }

    private func invoke(_ name: String, _ args: [LuaValue]) throws -> [LuaValue] {
        let function = "render." + name
        func error(_ description: String) -> LuaError { .runtime(function + " " + description) }
        func value(_ index: Int) -> LuaValue { args.indices.contains(index) ? args[index] : .nilValue }
        func field(_ table: LuaValue, _ key: String) throws -> LuaValue {
            guard case .table(let data) = table else { throw error("expected a table") }
            return try state.rawTableValue(for:.string(LuaString(key)), in:data)
        }
        func scalar(_ v: LuaValue, _ fallback: Float? = nil) throws -> Float {
            if case .nilValue = v, let fallback { return fallback }
            guard case .number(let n) = v, n.isFinite, abs(n) <= 1e8 else { throw error("expected a finite number") }
            return Float(n)
        }
        func number(_ i: Int, _ fallback: Float? = nil) throws -> Float { try scalar(value(i), fallback) }
        func int(_ i: Int, _ limits: ClosedRange<Int>, _ fallback: Int? = nil) throws -> Int {
            let x = try number(i, fallback.map { Float($0) })
            guard let n = Int(exactly:x), limits.contains(n) else { throw error("integer out of range") }
            return n
        }
        func mask() throws -> UInt32 {
            guard case .number(let n) = value(0), let m = Int64(exactly:n) else { throw error("expected an integer mask") }
            return UInt32(truncatingIfNeeded:m) & 255
        }
        func bool(_ i: Int, _ fallback: Bool? = nil) throws -> Bool {
            if case .nilValue = value(i), let fallback { return fallback }
            guard case .boolean(let flag) = value(i) else { throw error("expected a boolean") }
            return flag
        }
        func vector(_ v: LuaValue) throws -> SourceVector3 {
            let (x,y,z) = try GMLuaVectorAngle.networkVectorComponents(from:v,function:function)
            return try SourceVector3(scalar(.number(x)),scalar(.number(y)),scalar(.number(z)))
        }
        func angles(_ v: LuaValue) throws -> SourceQAngle {
            let (x,y,z) = try GMLuaVectorAngle.networkAngleComponents(from:v,function:function)
            return try .init(pitch:scalar(.number(x)),yaw:scalar(.number(y)),roll:scalar(.number(z)))
        }
        func rgb(_ i: Int) throws -> SourceVector3 { try SourceVector3(number(i),number(i+1),number(i+2)) }
        func unit(_ value: Float) -> Float { min(1,max(0,value)) }
        func color(_ i: Int) throws -> SIMD4<Float> {
            let c = value(i)
            if case .nilValue = c { return .init(repeating:1) }
            func channel(_ key: String) throws -> Float { try unit(scalar(field(c,key),255)/255) }
            return try SIMD4(channel("r"),channel("g"),channel("b"),channel("a"))
        }
        func dimensions(_ target: GMLuaRenderTarget?) -> SIMD2<Int> {
            let size = metrics.viewport
            return SIMD2(target?.width ?? size.width,target?.height ?? size.height)
        }
        func rect(_ offset: Int, _ target: GMLuaRenderTarget?) throws -> SIMD4<Float> {
            let size = dimensions(target)
            let w = Float(size.x), h = Float(size.y)
            return try SIMD4(number(offset,0)/w, number(offset+1,0)/h,
                             number(offset+2,w)/w, number(offset+3,h)/h)
        }
        func draw(_ geometry: GMLuaRenderGeometry, _ count: Int, _ config: GMLuaRenderStyle? = nil) throws {
            try submit(.draw(geometry), style:config ?? configured(material), vertices:count)
        }
        func copy(_ target: GMLuaRenderTarget) throws {
            guard target != style.destination else { throw error("source and destination are identical") }
            try submit(.copy(to:target),cost:1)
        }
        func beamPoint(_ i: Int, _ width: Int, _ uv: Int, _ c: Int) throws -> GMLuaRenderBeamPoint {
            try .init(point:vector(value(i)),width:number(width),coordinate:number(uv),color:color(c))
        }
        switch name {
        case "GetDXLevel": return [.number(95)]
        case "SupportsPixelShaders_1_4","SupportsPixelShaders_2_0","SupportsVertexShaders_2_0","SupportsHDR":
            return [.boolean(true)]
        case "SetMaterial","MaterialOverride":
            if name == "MaterialOverride", case .nilValue = value(0) { override = nil; break }
            guard let m = GMLuaResourceRegistry.materialDescriptor(from:value(0)) else { throw error("expected IMaterial") }
            if name == "SetMaterial" {
                material = m
                style.ignoreZ = false
            } else { override = m }
        case "SetColorMaterial","SetColorMaterialIgnoreZ":
            material = nil
            style.ignoreZ = name.hasSuffix("IgnoreZ")
        case "SetColorModulation":
            let c = try rgb(0)
            style.modulation = SIMD4(c.x,c.y,c.z,style.modulation.w)
        case "GetColorModulation":
            return (0..<3).map { .number(Double(style.modulation[$0])) }
        case "SetBlend": style.modulation.w = try unit(number(0))
        case "GetBlend": return [.number(Double(style.modulation.w))]
        case "SuppressEngineLighting": suppressLighting = try bool(0)
        case "SetLightingOrigin": lightOrigin = try vector(value(0))
        case "ResetModelLighting":
            let c = try rgb(0)
            for i in 0..<6 { lights[i] = c }
        case "SetModelLighting":
            let i = try int(0,0...5)
            lights[i] = try rgb(1)
        case "ComputeLighting":
            let p = try vector(value(0))
            var normal: SourceVector3?
            if case .nilValue = value(1) {} else { normal = try vector(value(1)) }
            let c = lighting?(p,normal) ?? ambient
            return [try GMLuaVectorAngle.makeNetworkVector(Double(c.x),Double(c.y),Double(c.z),typeSystem:types)]
        case "SetStencilEnable": style.stencil.enabled = try bool(0)
        case "SetStencilCompareFunction": style.stencil.comparison = try int(0,1...8)
        case "SetStencilFailOperation": style.stencil.fail = try int(0,1...8)
        case "SetStencilZFailOperation": style.stencil.depthFail = try int(0,1...8)
        case "SetStencilPassOperation": style.stencil.pass = try int(0,1...8)
        case "SetStencilTestMask": style.stencil.readMask = try mask()
        case "SetStencilWriteMask": style.stencil.writeMask = try mask()
        case "SetStencilReferenceValue": style.stencil.reference = try mask()
        case "CullMode": style.cull = try int(0,0...1)
        case "DepthRange": style.depth = try SIMD2(unit(number(0)),unit(number(1)))
        case "FogMode": style.fogMode = try int(0,0...2)
        case "FogColor":
            let c = try rgb(0)
            style.fog = SIMD4(unit(c.x/255),unit(c.y/255),unit(c.z/255),style.fog.w)
        case "FogStart": style.fogRange.x = try number(0)
        case "FogEnd": style.fogRange.y = try number(0)
        case "FogMaxDensity": style.fog.w = try unit(number(0))
        case "EnableClipping":
            let old = style.clipping
            style.clipping = try bool(0)
            return [.boolean(old)]
        case "PushCustomClipPlane":
            guard style.planes.count < 6 else { throw error("exceeded six clip planes") }
            let n = try vector(value(0))
            guard n.lengthSquared > 0 else { throw error("zero plane normal") }
            style.planes.append(try SIMD4(n.x,n.y,n.z,-number(1)))
        case "PopCustomClipPlane":
            guard style.planes.popLast() != nil else { throw error("unmatched clip plane pop") }
        case "DrawLine":
            var s = style
            s.writeZ = try bool(3,false)
            s.ignoreZ = !s.writeZ
            let c = try color(2)
            try draw(.lines([.init(vector(value(0)),.zero,c),.init(vector(value(1)),.zero,c)]),2,s)
        case "StartBeam":
            guard beam == nil else { throw error("beam already open") }
            _ = try int(0,2...4096)
            beam = []
        case "AddBeam":
            guard let count = beam?.count, count < 4096 else { throw error("missing StartBeam or beam too long") }
            let p = try beamPoint(0,1,2,3)
            beam?.append(p)
        case "EndBeam":
            defer { beam = nil }
            guard let beam, beam.count >= 2 else { throw error("expected at least two beam points") }
            try draw(.beam(beam),beam.count*2)
        case "DrawBeam":
            try draw(.beam([beamPoint(0,2,3,5),beamPoint(1,2,4,5)]),4)
        case "DrawSprite":
            try draw(.sprite(vector(value(0)),SIMD2(number(1),number(2)),color(3)),6)
        case "DrawQuadEasy":
            let p = try vector(value(0)), n = try vector(value(1)).renderUnit(or:.zero)
            guard n != .zero else { throw error("zero quad normal") }
            let reference = abs(n.z) > 0.999 ? SourceVector3(0,1,0) : SourceVector3(0,0,1)
            let r = reference.renderCross(n).renderUnit(or:SourceVector3(1,0,0))
            let u = n.renderCross(r)
            let a = try number(5,0) * .pi/180
            let right = (r*cos(a)+u*sin(a)) * (try number(2)/2)
            let up = (u*cos(a)-r*sin(a)) * (try number(3)/2)
            try draw(.triangles(GMLuaRenderGeometry.quad(center:p,right:right,up:up,color:color(4))),6)
        case "DrawBox","DrawWireframeBox":
            let wire = name == "DrawWireframeBox"
            var s = try wire ? style : configured(material)
            s.writeZ = try wire ? bool(5,false) : true
            if wire { s.ignoreZ = !s.writeZ }
            let mesh = try box(position:vector(value(0)),basis:angles(value(1)).sourceBasis,
                               minimum:vector(value(2)),maximum:vector(value(3)),color:color(4),wire:wire)
            try draw(mesh,wire ? 24 : 36,s)
        case "DrawScreenQuad","DrawScreenQuadEx","DrawTextureToScreen","DrawTextureToScreenRect":
            let direct = name.hasPrefix("DrawTexture")
            var s = try direct ? style : configured(material)
            if direct { s.texture = try texture(value(0),readable:true) }
            if !direct, let material {
                let path = try Self.path(material.path.utf8String)
                if path == "pp/add" { s.screenBlend = .add }
                if path == "pp/sub" { s.screenBlend = .multiply }
                let parameters = resources.screenStrings(for: material)
                if let alpha = parameters["$alpha"], let value = Float(alpha.utf8String), value.isFinite {
                    s.modulation.w *= unit(value)
                }
                if let color = parameters["$color"] {
                    let parts = color.utf8String.split(whereSeparator: { $0 == " " || $0 == "[" || $0 == "]" })
                    if parts.count == 3 {
                        for i in 0..<3 {
                            if let component = Float(parts[i]), component.isFinite { s.modulation[i] *= component }
                        }
                    }
                }
            }
            s.ignoreZ = true
            let region = try name.hasSuffix("Ex") || name.hasSuffix("Rect")
                ? rect(direct ? 1 : 0,style.destination) : SIMD4<Float>(0,0,1,1)
            try draw(.screen(region),6,s)

        case "GetRenderTarget": return [targetValue]
        case "SetRenderTarget","PushRenderTarget":
            let push = name == "PushRenderTarget"
            let v = value(0)
            var target: GMLuaRenderTarget?
            if case .nilValue = v {} else { target = try texture(v) }
            let view = try rect(1,target)
            guard view.z > 0 && view.w > 0 else { throw error("viewport must be positive") }
            if push {
                guard stack.count < 32 else { throw error("render target stack overflow") }
                stack.append((targetValue,style.destination,style.viewport))
            }
            targetValue = v
            style.destination = target
            style.viewport = view
        case "PopRenderTarget":
            guard let previous = stack.popLast() else { throw error("unmatched render target pop") }
            targetValue = previous.0
            style.destination = previous.1
            style.viewport = previous.2
        case "Clear":
            let c = try rgb(0)
            let rgba = try SIMD4(unit(c.x/255),unit(c.y/255),unit(c.z/255),unit(number(3,255)/255))
            try submit(.clear(rgba,depth:bool(4,false),stencil:bool(5,false)),cost:1)
        case "ClearDepth": try submit(.clear(nil,depth:true,stencil:bool(0,false)),cost:1)
        case "ClearStencil": try submit(.clear(nil,depth:false,stencil:true),cost:1)
        case "CopyRenderTargetToTexture": try copy(texture(value(0)))
        case "UpdateScreenEffectTexture","UpdateRefractTexture":
            let index = try name == "UpdateRefractTexture" ? 0 : int(0,0...3,0)
            // Updating refraction must not overwrite GetScreenEffectTexture(0),
            // which still contains the original world during the halo pass.
            let targetName = name == "UpdateRefractTexture" ? "_rt_refracttexture" :
                "_rt_fullframefb" + (index == 0 ? "" : String(index))
            let target = GMLuaRenderTarget(name:targetName,
                                          width:metrics.viewport.width, height:metrics.viewport.height,
                                          fullSize:true,depthOnly:false)
            try copy(target)
        case "GetResolvedFullFrameDepth":
            return [try resources.engineRenderTarget(name:"_rt_ResolvedFullDepth")]
        case "BlurRenderTarget":
            let amount = try SIMD2(number(1),number(2))
            let passes = try int(3,0...15,0)+1
            try submit(.blur(texture(value(0)),amount,passes),cost:2*passes)
        case "RenderView":
            var s = style
            var origin: SourceVector3?, rotation: SourceQAngle?, fov: Float?
            var near: Float = 1, far: Float = 65_536
            let options = value(0)
            if case .nilValue = options {} else {
                func parameter(_ key: String) throws -> LuaValue { try field(options,key) }
                if case .nilValue = try parameter("origin") {} else { origin = try vector(parameter("origin")) }
                if case .nilValue = try parameter("angles") {} else { rotation = try angles(parameter("angles")) }
                if case .nilValue = try parameter("fov") {} else {
                    let angle = try scalar(parameter("fov"))
                    guard angle >= 1 && angle < 179 else { throw error("invalid field of view") }
                    fov = angle
                }
                near = try scalar(parameter("znear"),1)
                far = try scalar(parameter("zfar"),65_536)
                guard near > 0 && far > near else { throw error("invalid clipping range") }
                let size = dimensions(s.destination)
                let w = Float(size.x), h = Float(size.y)
                s.viewport = try SIMD4(scalar(parameter("x"),0)/w,scalar(parameter("y"),0)/h,
                                       scalar(parameter("w"),w)/w,scalar(parameter("h"),h)/h)
                guard s.viewport.z > 0 && s.viewport.w > 0 else { throw error("invalid viewport") }
            }
            try submit(.view(.init(origin:origin,angles:rotation,fov:fov,near:near,far:far)),style:s,cost:16)
        case "RenderHUD":
            guard style.destination == nil else { throw error("HUD replay currently requires the display target") }
            let region = try rect(0,nil)
            guard region.z > 0 && region.w > 0 else { throw error("invalid viewport") }
            try submit(.hud(region),cost:8)
        case "Capture":
            let size = dimensions(style.destination)
            let options = value(0)
            func parameter(_ key: String) throws -> LuaValue { try field(options,key) }
            let format: String
            switch try parameter("format") {
            case .nilValue: format = "jpeg"
            case .string(let s): format = s.utf8String.lowercased()
            default: throw error("expected image format")
            }
            guard ["jpg","jpeg","png"].contains(format) else { throw error("unsupported capture format") }
            let region = try SIMD4(Int(scalar(parameter("x"),0)),Int(scalar(parameter("y"),0)),
                                   Int(scalar(parameter("w"),Float(size.x))),Int(scalar(parameter("h"),Float(size.y))))
            guard region.x >= 0, region.y >= 0, region.z > 0, region.w > 0,
                  region.x+region.z <= size.x, region.y+region.w <= size.y else {
                throw error("capture region outside the render target")
            }
            let alpha: Bool
            if case .boolean(let enabled) = try parameter("alpha") { alpha = enabled } else { alpha = true }
            let request = try GMLuaRenderCapture(rect:region,size:size,target:style.destination,
                png:format == "png",alpha:alpha,quality:min(100,max(0,Int(scalar(parameter("quality"),90)))))
            try submit(.capture(request,captures),cost:16)
            if let data = captures.take(request) { return [.string(LuaString(bytes:Array(data)))] }
            return [.nilValue]
        case "Spin":
            if let presentIntermediateFrame {
                try presentIntermediateFrame(frame)
            } else if !presentation.submit(frame.commands) {
                throw error("intermediate presentation queue full")
            }
        case "Model":
            let options = value(0)
            guard case .string(let path) = try field(options,"model"), path.count <= 260 else {
                throw error("expected a model path")
            }
            let skin = try Int(scalar(field(options,"skin"),0))
            guard models < 16, (0..<256).contains(skin) else { throw error("model limit or invalid skin") }
            var transform = SourceEntityTransform.identity
            let pos = try field(options,"pos"), ang = try field(options,"angle")
            if case .nilValue = pos {} else { transform.origin = try vector(pos) }
            if case .nilValue = ang {} else { transform.angles = try angles(ang) }
            models += 1
            guard let mesh = try resolveModel?(path.utf8String,skin) else { throw error("Studio model unavailable") }
            try drawModel(mesh,transform:transform)
        default: throw error("unavailable")
        }
        return []
    }

    private func box(position: SourceVector3, basis: SourceAngleBasis, minimum: SourceVector3, maximum: SourceVector3,
                     color: SIMD4<Float>, wire: Bool) -> GMLuaRenderGeometry {
        var corners = [SourceVector3]()
        for i in 0..<8 {
            let x = i & 1 == 0 ? minimum.x : maximum.x
            let y = i & 2 == 0 ? minimum.y : maximum.y
            let z = i & 4 == 0 ? minimum.z : maximum.z
            corners.append(position + basis.forward*x - basis.right*y + basis.up*z)
        }
        var result = [GMLuaRenderVertex]()
        if wire {
            for i in 0..<8 {
                for bit in [1,2,4] where i & bit == 0 {
                    result.append(.init(corners[i],.zero,color))
                    result.append(.init(corners[i | bit],.zero,color))
                }
            }
            return .lines(result)
        }
        let uv: [SIMD2<Float>] = [SIMD2(0,0),SIMD2(1,0),SIMD2(1,1),SIMD2(0,1)]
        for face in [[0,1,3,2],[6,7,5,4],[0,4,5,1],[2,3,7,6],[0,2,6,4],[1,5,7,3]] {
            for i in [0,1,2,0,2,3] { result.append(.init(corners[face[i]],uv[i],color)) }
        }
        return .triangles(result)
    }

    private func drawModel(_ model: GMLuaRenderModel, transform: SourceEntityTransform) throws {
        let base = try configured(override)
        let basis = transform.angles.sourceBasis
        func rotate(_ p: SourceVector3) -> SourceVector3 { basis.forward*p.x - basis.right*p.y + basis.up*p.z }
        let sample = lighting?(lightOrigin ?? transform.origin,nil) ?? ambient
        let illumination = suppressLighting ? SourceVector3.zero : sample
        var pending = [GMLuaRenderCommand]()
        var count = 0
        for part in model.parts {
            guard part.start >= 0, part.count >= 0, part.count % 3 == 0, part.start <= model.indices.count,
                  part.count <= model.indices.count - part.start, part.count <= 262_144 - vertexCount - count,
                  pending.count < 2048 - frame.commands.count else {
                throw LuaError.runtime("render.Model invalid or excessive Studio geometry")
            }
            var s = base
            if cameraIgnoreZ { s.ignoreZ = true }
            s.writeZ = s.modulation.w >= 1 && !s.ignoreZ && !s.stencil.enabled
            if override == nil { s.materials = try part.candidates.prefix(8).map(Self.path) }
            var vertices = [GMLuaRenderVertex]()
            vertices.reserveCapacity(part.count)
            for i in part.start..<(part.start + part.count) {
                let index = Int(model.indices[i])
                guard model.vertices.indices.contains(index) else { throw LuaError.runtime("render.Model invalid Studio index") }
                let v = model.vertices[index]
                let n = rotate(v.normal).renderUnit(or:SourceVector3(0,0,1))
                var c = SourceVector3.zero
                for axis in 0..<3 {
                    let value = n[axis]
                    let light = lights[axis*2+(value < 0 ? 1 : 0)] ?? illumination
                    c += light * (value*value)
                }
                vertices.append(.init(transform.origin + rotate(v.position),v.uv,SIMD4(c.x,c.y,c.z,1)))
            }
            pending.append(.init(style:s,action:.draw(.triangles(vertices))))
            count += part.count
        }
        frame.commands.append(contentsOf:pending)
        vertexCount += count
    }
}
