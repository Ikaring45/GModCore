import Foundation
import XCTest
@testable import GModEngine
import GModLua
import GModGameSession

final class GMLuaRenderTests: XCTestCase {
    func testLiveHookProbeTracksSparseTablesAndRemovalsWithoutMetamethods() throws {
        let client = GMLuaRuntime(realm: .client, logger: { _ in })
        defer { _ = client.close() }
        try client.execute("""
            local events = { HUDPaint = setmetatable({}, {
                __index = function() error("index") end, __pairs = function() error("pairs") end
            }), DrawOverlay = {} }
            hook = { GetTable = function() return events end }
            """)
        XCTAssertFalse(client.hasRegisteredSurfaceHooks)
        try client.execute("hook.GetTable().HUDPaint['live'] = function() end")
        XCTAssertTrue(client.hasRegisteredSurfaceHooks)
        try client.execute("hook.GetTable().DrawOverlay[5000] = function() end")
        XCTAssertEqual(client.registeredSurfaceHooks(), ["HUDPaint", "DrawOverlay"])
        try client.execute("hook.GetTable().HUDPaint.live = nil")
        XCTAssertEqual(client.registeredSurfaceHooks(), ["DrawOverlay"])
        try client.execute("hook.GetTable().DrawOverlay[5000] = nil")
        XCTAssertFalse(client.hasRegisteredSurfaceHooks)
    }

    private func renderer(_ client: GMLuaRuntime) throws -> GMLuaRenderCommandState {
        try client.execute("assert(type(render.DrawSprite)=='function' and render.GetDXLevel() >= 90)")
        return try XCTUnwrap(client.renderCommandState)
    }

    func testBillboardsBeamAndTransformedBoxSurviveSnapshotAndReset() throws {
        let client = GMLuaRuntime(realm:.client,logger:{ _ in })
        let server = GMLuaRuntime(realm:.server,logger:{ _ in })
        XCTAssertNil(server.renderCommandState)
        let r = try renderer(client)
        try client.execute("""
            local color = {r=255,g=64,b=0,a=128}
            render.SetColorMaterialIgnoreZ()
            render.DrawSprite(Vector(10,5,4),8,2,color)
            color.r=0
            """)
        // A VGUI submission can precede the frame's world hooks.
        r.beginFrame()
        try client.execute("""
            render.SetMaterial(Material("cable/rope"))
            render.StartBeam(3)
            render.AddBeam(Vector(10,0,1),4,0,{r=255})
            render.AddBeam(Vector(10,0,5),8,0.5,{g=255})
            render.AddBeam(Vector(10,0,7),2,1,{b=255})
            render.EndBeam()
            render.DrawWireframeBox(Vector(100,0,0),Angle(0,90,0),Vector(-1,-2,-3),Vector(1,2,3),nil,true)
            render.DrawBox(Vector(),Angle(),Vector(),Vector(1,2,3))
            render.DrawQuadEasy(Vector(),Vector(0,0,1),20,10,nil,90)
            """)
        let frame = r.finishFrame()
        XCTAssertEqual(frame.commands.count,5)
        XCTAssertEqual(frame.materialPaths,["cable/rope"])
        guard case .draw(let sprite) = frame.commands[0].action,
              case .draw(let beam) = frame.commands[1].action,
              case .draw(.lines(let box)) = frame.commands[2].action,
              case .draw(.triangles(let solid)) = frame.commands[3].action,
              case .draw(.triangles(let quad)) = frame.commands[4].action else { return XCTFail("missing geometry") }
        let s = sprite.vertices(eye:.zero,right:.init(0,-1,0),up:.init(0,0,1))
        XCTAssertEqual(s.count,6)
        XCTAssertEqual(s.first?.position,.init(10,9,5))
        XCTAssertEqual(s.first?.color.x,1)
        XCTAssertTrue(frame.commands[0].style.ignoreZ)
        XCTAssertFalse(frame.commands[1].style.ignoreZ)
        let b = beam.vertices(eye:.zero,right:.init(0,-1,0),up:.init(0,0,1))
        XCTAssertEqual(b.count,6)
        XCTAssertEqual(b[2].uv.y,0.5)
        XCTAssertEqual((b[2].position-b[3].position).length,8,accuracy:0.001)
        XCTAssertEqual(box.count,24)
        XCTAssertEqual(box[0].position.x,102,accuracy:0.0001)
        XCTAssertEqual(box[0].position.y,-1,accuracy:0.0001)
        XCTAssertEqual(solid.count,36)
        XCTAssertEqual(quad.count,6)
        XCTAssertTrue(r.finishFrame().commands.isEmpty)
    }

    func testTargetIdentityScreenCopyAndCaptureReadback() throws {
        let client = GMLuaRuntime(realm:.client,logger:{ _ in })
        let r = try renderer(client)
        try client.execute("""
            local a = GetRenderTarget("first",128,64)
            local b = GetRenderTarget("second",64,64)
            assert(render.GetRenderTarget()==nil)
            render.PushRenderTarget(a,32,0,64,32)
            assert(render.GetRenderTarget()==a)
            render.Clear(255,0,32,255,true,true)
            render.CopyRenderTargetToTexture(b)
            render.PushRenderTarget(b)
            render.ClearDepth()
            render.PopRenderTarget()
            assert(render.GetRenderTarget()==a)
            render.PopRenderTarget()
            assert(render.GetRenderTarget()==nil)
            render.BlurRenderTarget(b,2,4,1)
            local m = Material("pp/motionblur")
            m:SetTexture("$basetexture",b)
            render.SetMaterial(m)
            render.DrawScreenQuadEx(0,0,128,64)
            render.UpdateScreenEffectTexture(1)
            render.UpdateRefractTexture()
            assert(render.GetResolvedFullFrameDepth()==render.GetResolvedFullFrameDepth())
            render.RenderView({origin=Vector(1,2,3),angles=Angle(0,90,0),fov=70,w=100,h=80})
            render.RenderHUD(0,0,128,64)
            capture={x=5,y=6,w=30,h=22,format="png",alpha=false}
            assert(render.Capture(capture)==nil)
            """)
        let f = r.finishFrame()
        XCTAssertEqual(f.commands.count,10)
        XCTAssertEqual(f.commands[0].style.viewport,SIMD4(0.25,0,0.5,0.5))
        XCTAssertEqual(f.commands[0].style.destination?.name,"first")
        XCTAssertEqual(f.commands[4].style.texture?.name,"second")
        guard case let .copy(target) = f.commands[5].action,
              case let .view(view) = f.commands[7].action,
              case let .capture(request,box) = f.commands[9].action else { return XCTFail("unexpected pass order") }
        XCTAssertEqual(target.name,"_rt_fullframefb1")
        XCTAssertEqual(view.origin,.init(1,2,3))
        XCTAssertEqual(view.angles?.yaw,90)
        XCTAssertEqual(request.rect,SIMD4(5,6,30,22))
        XCTAssertTrue(request.png)
        XCTAssertFalse(request.alpha)
        XCTAssertTrue(box.reserve())
        XCTAssertFalse(box.reserve())
        box.complete(request,data:Data("pixel bytes".utf8))
        try client.execute("assert(render.Capture(capture)=='pixel bytes' and render.Capture(capture)==nil)")
    }

    func testBeamLineAndScreenQuadOnExplicitTarget() throws {
        let client = GMLuaRuntime(realm:.client,logger:{ _ in })
        let r = try renderer(client)
        try client.execute("""
            assert(render.SupportsHDR() and render.SupportsPixelShaders_1_4())
            assert(render.SupportsPixelShaders_2_0() and render.SupportsVertexShaders_2_0())
            local rt = GetRenderTarget("client-probe",128,128)
            render.SetRenderTarget(rt)
            assert(render.GetRenderTarget()==rt)
            local p, q = Vector(0,0,64), Vector(10,0,64)
            render.SetColorMaterial()
            render.DrawLine(p,q,{r=255},true)
            render.DrawBeam(p,q,4,0,1,{b=255})
            render.SetRenderTarget(nil)
            assert(render.GetRenderTarget()==nil)
            render.DrawScreenQuad()
            """)
        let commands = r.finishFrame().commands
        XCTAssertEqual(commands.count,3)
        XCTAssertNotNil(commands[0].style.destination)
        XCTAssertNotNil(commands[1].style.destination)
        XCTAssertNil(commands[2].style.destination)
    }

    func testStudioMaterialLightingStateAndFrameBoundary() throws {
        let client = GMLuaRuntime(realm:.client,logger:{ _ in })
        let r = try renderer(client)
        r.resolveModel = { path, skin in
            XCTAssertEqual(path,"models/probe.mdl")
            XCTAssertEqual(skin,2)
            let up = SourceVector3(0,0,1)
            return .init(vertices:[.init(.zero,up,.zero),.init(.init(1,0,0),up,.init(1,0)),
                                   .init(.init(0,1,0),up,.init(0,1))],
                         indices:[0,1,2],parts:[.init(0,3,["materials/props/test.vmt"])])
        }
        r.lighting = { p,n in .init(p.x,n?.z ?? 0,0.25) }
        var intermediate = 0
        r.presentIntermediateFrame = { intermediate = $0.commands.count }
        try client.execute("""
            local c = render.ComputeLighting(Vector(2,0,0),Vector(0,0,1))
            assert(c.x == 2 and c.y == 1 and c.z == 0.25)
            render.MaterialOverride(Material("Models/Test.vmt"))
            render.SetLightingOrigin(Vector(4,0,1))
            render.SuppressEngineLighting(true)
            render.ResetModelLighting(0.1,0.1,0.1)
            render.SetModelLighting(4,2,1,0.5)
            render.SetBlend(0.5)
            render.SetColorModulation(0.25,0.5,0.75)
            render.SetStencilEnable(true)
            render.SetStencilReferenceValue(31)
            render.SetStencilWriteMask(1)
            render.SetStencilTestMask(255)
            render.SetStencilFailOperation(1)
            render.SetStencilZFailOperation(1)
            render.CullMode(0)
            render.SetStencilPassOperation(STENCIL_REPLACE)
            render.SetStencilCompareFunction(STENCIL_ALWAYS)
            assert(render.EnableClipping(true)==false)
            render.PushCustomClipPlane(Vector(0,0,1),15)
            render.DepthRange(0,0.1)
            render.FogMode(MATERIAL_FOG_LINEAR)
            render.FogColor(255,0,0)
            render.FogStart(10)
            render.FogEnd(128)
            render.FogMaxDensity(0.5)
            render.Model({model="models/probe.mdl",skin=2,pos=Vector(1,2,3),angle=Angle(0,90,0)})
            render.Spin()
            render.MaterialOverride()
            render.SetStencilEnable(false)
            render.PopCustomClipPlane()
            render.Model({model="models/probe.mdl",skin=2})
            """)
        let f = r.finishFrame()
        XCTAssertEqual(intermediate,1)
        XCTAssertEqual(f.materialPaths,["models/test","props/test"])
        let style = f.commands[0].style
        XCTAssertEqual(style.stencil.reference,31)
        XCTAssertEqual(style.stencil.pass,3)
        XCTAssertEqual(style.modulation,SIMD4(0.25,0.5,0.75,0.5))
        XCTAssertEqual(style.planes,[SIMD4(0,0,1,-15)])
        XCTAssertEqual(style.fogRange,SIMD2(10,128))
        XCTAssertFalse(f.commands[1].style.stencil.enabled)
        guard case .draw(.triangles(let v)) = f.commands[0].action else { return XCTFail("missing model") }
        XCTAssertEqual(v[1].position.y,3,accuracy:0.001)
        XCTAssertEqual(v[1].color,SIMD4(2,1,0.5,1))
        try client.execute("assert(render.GetBlend()==1)")
    }

    func testSelectionReusesBindMeshUntilSkinOrMountChanges() throws {
        let client = GMLuaRuntime(realm: .client, logger: { _ in })
        let r = try renderer(client)
        var lookups = 0
        r.resolveModel = { _, _ in
            lookups += 1
            return .init(vertices: [], indices: [], parts: [])
        }
        for _ in 0..<3 {
            XCTAssertNotNil(try r.entityMesh(path: "models/test.mdl", skin: 0))
            _ = r.finishFrame()
        }
        XCTAssertEqual(lookups, 1)
        XCTAssertNotNil(try r.entityMesh(path: "models/test.mdl", skin: 1))
        XCTAssertEqual(lookups, 2)
        r.resolveModel = nil
        XCTAssertNil(try r.entityMesh(path: "models/test.mdl", skin: 1))
    }

    func testStockSandboxHaloAndLiveClientLanguage() throws {
        let game = try GModPlayableSession(configuration: .init(map: .flatgrass,
            languageCode: "en", languagePhrases: ["weapon_pistol": "Pistol"]), logger: { _, _ in })
        defer { _ = try? game.close() }
        _ = try game.runFixedTick()
        let client = game.clientRuntime
        let r = try renderer(client)
        try client.execute("""
            assert(language.GetPhrase("#weapon_pistol") == "Pistol")
            language.Add("addon.phrase", "Addon")
            assert(type(halo.Render) == "function")
            """)
        try game.updateClientLanguage(code: "ja", phrases: ["weapon_pistol": "ピストル"])
        try client.execute("""
            assert(GetConVar("gmod_language"):GetString() == "ja")
            assert(language.GetPhrase("#weapon_pistol") == "ピストル")
            assert(language.GetPhrase("addon.phrase") == "Addon")
            local p = LocalPlayer()
            assert(IsValid(p) and type(p.DrawModel) == "function")
            halo.Render({ Ents = { p }, Color = Color(255, 30, 0, 255), IgnoreZ = true,
                          Additive = true, BlurX = 2, BlurY = 2, DrawPasses = 1 })
            """)
        let frame = r.finishFrame()
        XCTAssertFalse(r.inCamera2D)
        XCTAssertTrue(frame.commands.contains { $0.style.screenBlend == .add && $0.style.stencil.enabled })
        XCTAssertTrue(frame.commands.contains { $0.style.texture?.name == "_rt_fullframefb" })
    }

    func testNestedCameraStencilFillAndScreenTexturesStayOrdered() throws {
        let client = GMLuaRuntime(realm: .client, logger: { _ in })
        let r = try renderer(client)
        try client.execute("""
            local original, mask = render.GetScreenEffectTexture(0), render.GetScreenEffectTexture(1)
            render.CopyRenderTargetToTexture(original)
            render.Clear(0,0,0,255,false,true)
            render.UpdateRefractTexture()
            cam.Start3D()
            cam.IgnoreZ(true)
            render.SetStencilEnable(true)
            render.SetStencilCompareFunction(STENCIL_EQUAL)
            cam.Start2D()
            surface.SetDrawColor(255,0,0,255)
            surface.DrawRect(0,0,ScrW(),ScrH())
            cam.End2D()
            render.SetStencilEnable(false)
            cam.End3D()
            local copy = Material("pp/copy")
            copy:SetTexture("$basetexture", original)
            copy:SetString("$color","1 1 1")
            copy:SetString("$alpha","1")
            assert(copy:GetString("$alpha") == "1")
            render.SetMaterial(copy)
            render.DrawScreenQuad()
            local add = Material("pp/add")
            add:SetTexture("$basetexture", mask)
            render.SetMaterial(add)
            render.DrawScreenQuad()
            assert(not pcall(cam.End3D))
            """)
        let frame = r.finishFrame()
        guard frame.commands.count == 6, case let .copy(store) = frame.commands[0].action,
              case let .copy(refraction) = frame.commands[2].action,
              case let .draw(.screen(rect)) = frame.commands[3].action else {
            return XCTFail("missing or unordered mask passes")
        }
        XCTAssertNotEqual(store, refraction)
        XCTAssertEqual(rect, SIMD4<Float>(0,0,1,1))
        XCTAssertEqual(frame.commands[3].style.modulation, SIMD4<Float>(1,0,0,1))
        XCTAssertTrue(frame.commands[3].style.stencil.enabled)
        XCTAssertEqual(frame.commands[4].style.texture, store)
        XCTAssertEqual(frame.commands[5].style.screenBlend, .add)
        XCTAssertFalse(r.inCamera2D)
    }

    func testFailedPostEffectCannotClearEarlierDrawsOrCaptureNextPanel() throws {
        let client = GMLuaRuntime(realm: .client, logger: { _ in })
        let r = try renderer(client)
        try client.execute("render.DrawLine(Vector(),Vector(1,0,0))")
        r.scopedPostEffects {
            try? client.execute("render.Clear(0,0,0,255) cam.Start2D()")
            return "interrupted"
        }
        XCTAssertFalse(r.inCamera2D)
        XCTAssertEqual(r.finishFrame().commands.count, 1)
    }

    func testSpinPublishesOnePrefixPerDrawable() throws {
        let client = GMLuaRuntime(realm:.client,logger:{ _ in })
        let r = try renderer(client)
        try client.execute("""
            render.Clear(1,2,3,255)
            render.Spin()
            render.DrawLine(Vector(),Vector(4,5,6))
            render.Spin()
            render.DrawScreenQuad()
            """)
        let frame = r.finishFrame()
        XCTAssertEqual(frame.nextPresentation().commands.count,1)
        XCTAssertEqual(frame.nextPresentation().commands.count,2)
        XCTAssertEqual(frame.nextPresentation().commands.count,3)
        XCTAssertEqual(frame.nextPresentation().commands.count,3)
    }

    func testRejectsInvalidOrUnboundedClientCommands() throws {
        let client = GMLuaRuntime(realm:.client,logger:{ _ in })
        let r = try renderer(client)
        try client.execute("""
            assert(not pcall(render.PopRenderTarget))
            assert(not pcall(render.PopCustomClipPlane))
            assert(not pcall(render.EndBeam))
            assert(not pcall(render.StartBeam,99999))
            assert(not pcall(render.SetStencilCompareFunction,9))
            assert(not pcall(render.SetBlend,0/0))
            assert(not pcall(render.DrawSprite,Angle(),2,2))
            assert(not pcall(render.SetMaterial,{}))
            for i=1,8 do render.Spin() end
            assert(not pcall(render.Spin))
            assert(not pcall(render.Capture,{x=-1,w=12,h=10}))
            assert(not pcall(render.RenderView,{w=10,h=0}))
            local rt=GetRenderTarget("loop",16,16)
            render.PushRenderTarget(rt)
            assert(not pcall(render.CopyRenderTargetToTexture,rt))
            render.PopRenderTarget()
            for i=1,2048 do render.DrawLine(Vector(),Vector(1,0,0)) end
            assert(not pcall(render.DrawLine,Vector(),Vector()))
            """)
        XCTAssertEqual(r.finishFrame().commands.count,2048)
    }
}
