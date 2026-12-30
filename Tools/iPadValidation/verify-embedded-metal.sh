#!/usr/bin/env bash

set -euo pipefail

repo_root="${1:-$(pwd -P)}"
source_file="$repo_root/Sources/GModMetal/GModMetalView.swift"
color_contract_file="$repo_root/Sources/GModMetal/GModMetalWorldColorSpaceContract.swift"

if [[ ! -f "$source_file" ]]; then
  echo "GModMetalView.swift was not found at: $source_file" >&2
  exit 1
fi

if [[ ! -f "$color_contract_file" ]]; then
  echo "GModMetalWorldColorSpaceContract.swift was not found at: $color_contract_file" >&2
  exit 1
fi

temp_parent="${RUNNER_TEMP:-${TMPDIR:-/tmp}}"
work_dir="$(mktemp -d "$temp_parent/gmod-ipados-metal.XXXXXX")"

cleanup() {
  case "$work_dir" in
    "$temp_parent"/gmod-ipados-metal.*)
      rm -rf -- "$work_dir"
      ;;
    *)
      echo "Refusing to remove unexpected temporary path: $work_dir" >&2
      ;;
  esac
}
trap cleanup EXIT

metal_source="$work_dir/GModMetalViewShaders.metal"
metal_air="$work_dir/GModMetalViewShaders.air"
metal_library="$work_dir/GModMetalViewShaders.metallib"

python3 - "$source_file" "$color_contract_file" "$metal_source" <<'PY'
import pathlib
import re
import sys

source_path = pathlib.Path(sys.argv[1])
contract_path = pathlib.Path(sys.argv[2])
output_path = pathlib.Path(sys.argv[3])
swift_source = source_path.read_text(encoding="utf-8")
contract_source = contract_path.read_text(encoding="utf-8")

marker = "private static let shaderSource"
marker_index = swift_source.find(marker)
if marker_index < 0:
    raise SystemExit(f"Embedded Metal marker not found in {source_path}")

opening_index = swift_source.find('"""', marker_index + len(marker))
if opening_index < 0:
    raise SystemExit("Embedded Metal source has no opening triple quote")
closing_index = swift_source.find('"""', opening_index + 3)
if closing_index < 0:
    raise SystemExit("Embedded Metal source has no closing triple quote")

contract_marker = "static let metalShaderSupport"
contract_marker_index = contract_source.find(contract_marker)
if contract_marker_index < 0:
    raise SystemExit(f"Metal color support marker not found in {contract_path}")
contract_opening = contract_source.find('"""', contract_marker_index)
contract_closing = contract_source.find('"""', contract_opening + 3)
if contract_opening < 0 or contract_closing < 0:
    raise SystemExit("Metal color support has an invalid triple-quoted string")

suffix_opening = swift_source.find('"""', closing_index + 3)
suffix_closing = swift_source.find('"""', suffix_opening + 3)
if suffix_opening < 0 or suffix_closing < 0:
    raise SystemExit("Embedded Metal source has no concatenated shader suffix")

source_support = (source_path.parent.parent / 'GModEngine' / 'SourceMetalCommon.swift').read_text(encoding='utf-8')
common = re.search(r'let text = #\"\"\"\n(.*)\n\"\"\"#', source_support, re.DOTALL)
if not common or '#define PAD_SOURCE_COMMON 1' not in common.group(1):
    raise SystemExit('Missing Source Metal helpers in Swift runtime')
metal = (
    swift_source[opening_index + 3 : closing_index]
    + common.group(1)
    + contract_source[contract_opening + 3 : contract_closing]
    + swift_source[suffix_opening + 3 : suffix_closing]
)
# An MSL compile does not detect a stale CPU layout. All fields of these
# two buffers are four-float vectors; compare names in declaration order.
for name in ("WorldWaterUniforms", "WorldTerrainUniforms"):
    swift = re.search(r"private struct " + name + r"\s*\{([^}]+)\}", swift_source)
    gpu = re.search(r"struct " + name + r"\s*\{([^}]+)\}", metal)
    if not swift or not gpu:
        raise SystemExit(f"Missing {name} declaration")
    host_fields = []
    fields = re.sub(r"static let disabled = Self\(.*?\n\s*\)", "", swift[1], flags=re.S)
    for line in fields.splitlines():
        line = line.split("//", 1)[0].strip()
        if not line:
            continue
        field = re.fullmatch(r"(?:let|var)\s+([\w, ]+?)\s*[:=]\s*SIMD4<Float>.*", line)
        if not field:
            raise SystemExit(f"Unsupported {name} field: {line}")
        host_fields.extend(item.strip() for item in field[1].split(","))
    gpu_fields = []
    for declaration in gpu[1].split(";"):
        if not declaration.strip():
            continue
        field = re.fullmatch(r"float4\s+([\w, ]+)", declaration.strip())
        if not field:
            raise SystemExit(f"Unsupported Metal {name} field: {declaration}")
        gpu_fields.extend(item.strip() for item in field[1].split(","))
    if not host_fields or host_fields != gpu_fields:
        raise SystemExit(f"{name} layout mismatch: {host_fields} vs {gpu_fields}")
    print(f"{name}: {len(host_fields) * 16} bytes, matching field order")

# Studio shares one parameter block across the palette, prop and camera
# pipelines. Compare the nested UV block too, including the shadow pass.
studio_sizes = {}
for host_file, host_name, gpu_name, expected in [
    ("GModMetalStudioRefractionPass.swift", "GModMetalStudioRefractionPass", "PADStudioRefraction", 192),
    ("GModMetalSourceShadow.swift", "Coordinates", "PADStudioCoordinates", 64),
    ("GModMetalSourceShadow.swift", "Parameters", "PADStudioParameters", 288),
    ("GModMetalDynamicEntityScene.swift", "GModMetalDynamicEntityVertex", "DynamicEntityVertex", 48),
]:
    host = (source_path.parent / host_file).read_text(encoding="utf-8")
    decl = re.search(r"struct " + host_name + r"\b[^{]*\{(.*?)\n\s*(?:init\(|private static func )", host, re.S)
    shader = re.search(r"struct " + gpu_name + r"\s*\{([^}]+)\}", metal)
    if not decl or not shader:
        raise SystemExit(f"Missing {gpu_name} declaration")
    host_fields, shader_fields = [], []
    for field in re.sub(r"//[^\n]*", "", decl[1]).splitlines():
        if not field.strip():
            continue
        parsed = re.fullmatch(r"\s*(?:private )?let ([\w, ]+): (SIMD4<Float>|Coordinates)\s*", field)
        if not parsed:
            raise SystemExit(f"Unsupported Swift {host_name} field: {field}")
        kind = "float4" if parsed[2] == "SIMD4<Float>" else "PADStudioCoordinates"
        host_fields.extend((name.strip(), kind) for name in parsed[1].split(","))
    for field in shader[1].split(";"):
        if not field.strip():
            continue
        kind, names = field.split(maxsplit=1)
        shader_fields.extend((name.strip(), kind) for name in names.split(","))
    if host_fields != shader_fields:
        raise SystemExit(f"{gpu_name} layout mismatch: {host_fields} vs {shader_fields}")
    size = sum(16 if kind == "float4" else studio_sizes[kind] for _, kind in shader_fields)
    if size != expected:
        raise SystemExit(f"{gpu_name} expected {expected} bytes, got {size}")
    studio_sizes[gpu_name] = size
    print(f"{gpu_name}: {size} bytes, matching field order")

expected_functions = {
    "worldVertexMain",
    "worldWaterVertexMain",
    "padStudioVertexMain",
    "padStudioFragmentMain",
    "padStudioRefractVertexMain",
    "padStudioRefractFragmentMain",
    "padSandboxVertex",
    "padToolVertex",
    "padLuaVertex",
    "padLuaFragment",
    "padLuaCopy",
    "padLuaDepth",
    "padLuaDepthVertex",
    "padLuaDepthFragment",
    "padToolFragment",
    "padSandboxFragment",
    "padShadowCutout",
    "padPropShadowCutout",
    "firstPersonViewModelVertexMain",
    "firstPersonViewModelTexturedFragmentMain",
    "padShadowReceiver",
    "padStudioShadowReceiver",
    "dynamicEntityVertexMain",
    "dynamicEntityTexturedFragmentMain",
    "dynamicEntityColorFragmentMain",
    "dynamicEntityMissingMaterialFragmentMain",
    "worldFragmentMain",
    "worldTexturedFragmentMain",
    "worldLightmappedFragmentMain",
    "worldTexturedLightmappedFragmentMain",
    "worldMissingMaterialFragmentMain",
    "worldSkyboxFragmentMain",
    "worldSunSpriteVertexMain",
    "worldSunSpriteFragmentMain",
    "worldWaterSolidFragmentMain",
    "worldWaterNormalFragmentMain",
    "worldWaterCompositeSolidFragmentMain",
    "worldWaterCompositeNormalFragmentMain",
    "worldSceneCopyVertexMain",
    "worldSceneCopyFragmentMain",
    "surfaceVertexMain",
    "surfaceSolidFragmentMain",
    "surfaceTexturedFragmentMain",
}
declared_functions = set(
    re.findall(r"\b(?:vertex|fragment|kernel)\s+\w+(?:<[^>]+>)?\s+(\w+)\s*\(", metal)
)
missing_functions = sorted(expected_functions - declared_functions)
if missing_functions:
    raise SystemExit(
        "Embedded Metal source is missing functions: "
        + ", ".join(missing_functions)
    )

# The compute pass writes a 16-byte aligned block and the final fragment
# aliases its first float4. Verify both its storage and the PS constant slots.
post = (source_path.parent / "GModMetalPostProcess.swift").read_text(encoding="utf-8")
state = re.search(r"struct PADExposureState\s*\{([^}]+)\}", metal)
if not state or re.sub(r"\s+", "", state[1]) != "float4output;floattargets[10];uintcount;":
    raise SystemExit("Unexpected HDR exposure state layout")
if "length: MemoryLayout<SIMD16<Float>>.stride" not in post:
    raise SystemExit("HDR exposure state requires a 64-byte allocation")
if not re.search(r"setFragmentBytes\(&constants,\s*length: MemoryLayout<Self>.stride,\s*index: 4\)", post):
    raise SystemExit("Missing FloatCombine constants at fragment slot 4")
print("HDR exposure state: 64 bytes, FloatCombine fragment constants at slot 4")

normalized_swift = re.sub(r"\s+", " ", swift_source)
required_pipeline_contract = {
    "let colorPixelFormat: MTLPixelFormat = GModMetalWorldColorSpaceContract.drawablePixelFormat",
    "let depthPixelFormat: MTLPixelFormat = .depth32Float",
    "view.colorPixelFormat = colorPixelFormat",
    "view.depthStencilPixelFormat = depthPixelFormat",
    "color.isBlendingEnabled = true",
    "color.rgbBlendOperation = .add",
    "color.alphaBlendOperation = .add",
    "color.sourceRGBBlendFactor = .one",
    "color.sourceRGBBlendFactor = .sourceAlpha",
    "color.destinationRGBBlendFactor = .oneMinusSourceAlpha",
    "color.sourceAlphaBlendFactor = .one",
    "color.destinationAlphaBlendFactor = .oneMinusSourceAlpha",
    "worldDescriptor.colorAttachments[0].loadAction = .load",
    "descriptor.depthAttachment.loadAction = .clear",
    "descriptor.mipmapLevelCount = bitmap.mipLevels.count",
    "for (level, mip) in bitmap.mipLevels.enumerated()",
    "GModMetalSky3DProjectionContract.bakedClipPlanes",
    "GModMetalSky3DFogContract.uniforms(",
    "float3 gmodApplyWorldFog(",
    "GModMetalSurfaceTextureUploadContract.mipmapLevelCount",
    "for index in scene.passIndices.sky3DWater { let range = scene.materialRanges[index] guard let surface = range.waterSurface,",
    "private let dynamicEntityScene: GModMetalDynamicEntityScene?",
    "case clear",
    "static let maximumGeometryByteCount = 128 * 1_024 * 1_024",
    "static let maximumTextureCount = 512",
    "static let maximumTextureByteCount = 64 * 1_024 * 1_024",
    "private struct DynamicEntityUploadBudget",
    "static let maximumResourceCount = 1",
    "static let maximumByteCount = 16 * 1_024 * 1_024",
    "bitmap.alphaRepresentation == .straight",
    "GModMetalWorldSamplerConfiguration(",
    "renderLayer: .world",
    "resourceID: GModMetalDynamicEntityResourceID",
    "instance.identity.handle.rawValue",
    "constant DynamicEntityTransform &model [[buffer(2)]]",
    "constant DynamicEntityAppearance &appearance [[buffer(2)]]",
    "var worldUploadBudget = WorldUploadBudget()",
    "clipPlane: GModMetalWaterClipPlaneContract.disabled",
    "metalCameraForward: reflected.forward, metalCameraUp: reflected.up, "
    "draws2DSky: true, draws3DSky: true, rendersWater: false,",
    "draws2DSky: !eyeIsBelowPlannedWater, draws3DSky: !eyeIsBelowPlannedWater,",
    "constant PADSkyPaint &paint [[buffer(2)]]",
    "encoder.setFragmentBytes(&skyUniforms, length: MemoryLayout<GModMetalSkyPaintUniforms>.stride, index: 2)",
    "compositeDescriptor.colorAttachments[0].loadAction = .load",
    "float fresnel = pow(1.0 - normalDotEye, 5.0)",
    "amounts *= waterFogDepthValue",
    "float2 normalOffset = distortionOffset * distortionAlpha",
    "float2 reflectionBase = float2(baseUV.x, 1.0 - baseUV.y)",
    "float2 reflectionUV = reflectionBase + normalOffset * amounts.x",
    "float2 refractionUV = baseUV + normalOffset * amounts.y",
    "float2 pupil = padPupilUV(sphere-shift,params.detailParams.z);",
    "float2 shift = padEyeParallax(ray,cornea.b,params.detailParams.x);",
    "float4 iris = detailMap.sample(ocularSampler,studio.iris);",
    "fragment float4 padRigidEmissiveMain(",
    "fragment float4 padRigEmissiveMain(",
    "float2 coord = flow.sample(tile,uv).xy + fx.scroll.xy;",
    "bool onlyDuDv = mode == 2u || mode == 3u",
    "inline float3 padWaterDX80Blend(",
    "inline float padWaterDX8CubeWeight(",
    "inline float padWaterDX8Distance(",
    "inline float padLegacyCoreChord(",
    "mode == 7u || mode == 8u",
    "max((rg * 255.0 - 128.0) / 127.0, float2(-1.0))",
    "uvTexture.sample(uvSampler, animatedUV).rg",
    "texel = (texel + extraA + extraB) * 0.33",
    "scene.underwaterOverlay(at: scene.cameraEye)",
    "postProcess?.encode(commandBuffer, source: linearScene, mapID: scene.meshIdentifier,",
    "foregroundEncoder.setFragmentBuffer(hdr.exposure, offset: 0, index: 3)",
    "combine.bind(to: foregroundEncoder)",
    "constant float4 *combine [[buffer(4)]]",
    "scene = padFloatCombine(scene, glow.sample(sceneSampler, bloomUV), uv,",
    "foregroundEncoder.setFragmentTexture(hdr?.bloom ?? linearScene, index: 5)",
    "float2 d = float2(-0.5, 1.0) / 512.0",
    "usesWorldVisibility: true",
    "usesWorldVisibility: false",
    "worldVisibilityWorkspace.update(",
    "firstIndex: span.firstIndex",
    "indexCount: span.indexCount",
}
# The renderer precomputes these indices once when the world is loaded.
# Check the selection at its source as well as the draw loop above.
world_source = source_path.with_name("GModMetalWorldScene.swift").read_text(encoding="utf-8")
world = re.sub(r"\s+", " ", world_source)
if not all(phrase in world for phrase in (
    "for (index, range) in materialRanges.enumerated() { switch range.renderLayer {",
    "case .sky3D: if range.waterSurface != nil { passes.sky3DWater.append(index) }",
    "self.passIndices = passes",
)):
    raise SystemExit("World pass index construction no longer selects 3D sky water surfaces")

missing_contract = sorted(
    phrase for phrase in required_pipeline_contract if phrase not in normalized_swift
)
if missing_contract:
    raise SystemExit(
        "GModMetalView pipeline contract changed; update the exact smoke helper: "
        + ", ".join(missing_contract)
    )

texture_key_match = re.search(
    r"private struct DynamicEntityTextureKey: Hashable \{([^}]*)\}",
    swift_source,
    re.DOTALL,
)
if texture_key_match is None:
    raise SystemExit("Dynamic texture digest key declaration is missing")
if "resourceID" in texture_key_match.group(1):
    raise SystemExit(
        "Dynamic textures must deduplicate by bitmap digest, not resource ID"
    )

if swift_source.count("WorldUploadBudget()") != 1:
    raise SystemExit(
        "World texture upload budget must be created exactly once per frame"
    )
if "compositeEncoder.setRenderPipelineState(worldSceneCopyPipeline)" in normalized_swift:
    raise SystemExit(
        "Water targets must not replace the ordinary drawable scene"
    )

opaque_loop = normalized_swift.find(
    "for (materialRangeIndex, range) in ranges.enumerated() where "
    "range.renderLayer == .world && "
    "range.waterSurface == nil"
)
dynamic_draw = normalized_swift.find(
    "drawDynamicEntities(",
    opaque_loop if opaque_loop >= 0 else 0,
)
water_pass = normalized_swift.find(
    "encoder.setDepthStencilState(waterDepthState)",
    dynamic_draw if dynamic_draw >= 0 else 0,
)
if not (0 <= opaque_loop < dynamic_draw < water_pass):
    raise SystemExit(
        "Dynamic prop pass must remain after opaque BSP and before water"
    )
world_call = normalized_swift.find("let drawResult = drawWorld(")
surface_pass = normalized_swift.find(
    "if let surfaceScene = activeSurfaceScene",
    world_call if world_call >= 0 else 0,
)
if not (0 <= world_call < surface_pass):
    raise SystemExit("Surface pass must remain after the world composite pass")

output_path.write_text(metal, encoding="utf-8", newline="\n")
print(f"Extracted {len(metal.encode('utf-8'))} bytes from {source_path}")
print("Embedded Metal functions:", ", ".join(sorted(expected_functions)))
PY

if [[ "${GMOD_METAL_STATIC_ONLY:-0}" == "1" ]]; then
  echo "Embedded Metal static contract passed (Apple compile intentionally skipped)"
  exit 0
fi

xcrun --sdk iphoneos metal \
  -Werror \
  -target air64-apple-ios16.0 \
  -c "$metal_source" \
  -o "$metal_air"
xcrun --sdk iphoneos metallib \
  "$metal_air" \
  -o "$metal_library"

if [[ ! -s "$metal_library" ]]; then
  echo "iphoneos metallib output is empty: $metal_library" >&2
  exit 1
fi

echo "iphoneos Metal compile and metallib link passed"

runtime_source="$repo_root/Tools/iPadValidation/MetalPipelineSmoke.swift"
runtime_binary="$work_dir/MetalPipelineSmoke"

if [[ ! -f "$runtime_source" ]]; then
  echo "Metal runtime smoke helper was not found at: $runtime_source" >&2
  exit 1
fi

xcrun --sdk macosx swiftc \
  -parse-as-library \
  -strict-concurrency=complete \
  -warnings-as-errors \
  -framework Foundation \
  -framework Metal \
  "$repo_root/Sources/GModMetal/GModMetalPostProcess.swift" "$runtime_source" \
  -o "$runtime_binary"

set +e
"$runtime_binary" "$metal_source"
runtime_status=$?
set -e

case "$runtime_status" in
  0)
    echo "Runtime Metal pipeline smoke passed"
    ;;
  78)
    echo "::notice::No Metal device is exposed by this macOS runner; iphoneos MSL compilation passed, but runtime pipeline creation remains a physical Apple-device gate."
    ;;
  *)
    echo "Runtime Metal pipeline smoke failed with exit code $runtime_status" >&2
    exit "$runtime_status"
    ;;
esac
