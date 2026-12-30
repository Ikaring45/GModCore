"""Index supplied Source shaders and the Metal ports without copying shader bodies.
Run with python Tools/iPadValidation/source-shader-inventory.py source.zip output.csv
"""
import csv
from pathlib import Path
import re
import sys
import zipfile

# Family matches identify where to review the implementation. A branch name
# match cannot establish pixel parity or the state of every static combo.
families = [
    ("^cloak(?!_blended_pass_dx8)", "drawCloak,padCloakComposite,padStudioRefractFragmentMain"),
    ("^pbr_", "padPBRRead,padPBRLighting,padPBRDirect"),
    ("^cloud(_dx9|_[pv]s20|[.])", "padLayerAlbedo,padCloudColor"),
    ("^shatteredglass(?!_dx[78])", "gmodSampleTerrainBase,padWorldProbe"),
    ("^lightmappedtwotexture", "padLayerAlbedo,worldTexturedLightmappedFragmentMain"),
    ("^unlittwotexture(?!_dx[68])", "padLayerAlbedo,padShadeStudio"),
    ("^teeth(?!_dx[68])", "padShadeStudio,padTeethAttenuation,padTeethExponent"),
    ("^vortwarp(?!_dx[78])", "padVortWarp,padEmissiveScroll"),
    ("^modulate(?!_dx6)", "padModulateColor"),
    ("^flashlight_ps2x|^lightmappedgeneric_flashlight_vs20", "padWorldFlashAttenuation,padTerrainFlashlight,padFlashAlbedo"),
    ("^eyes_(dx9|vs20|ps2x)|^eye_refract", "padShadeStudio,padPupilUV,padIrisResponse"),
    ("lightmappedgeneric|worldvertextransition|lightmappedreflective|worldtwotexture", "worldTexturedLightmappedFragmentMain"),
    ("vertexlitgeneric|skin(_|$)|phong|vertexlit_and_unlit", "padStudioFragmentMain"),
    ("^refract|^core_|^rift_|^aftershock|^monitorscreen", "padStudioRefractFragmentMain"),
    ("^emissive_scroll_blended_pass_(?!dx8)", "padEmissiveScroll,padRigidEmissiveMain,padRigEmissiveMain"),
    ("water", "worldWaterVertexMain,worldWaterCompositeNormalFragmentMain,worldSceneCopyFragmentMain"),
    ("sky", "worldSkyboxFragmentMain"),
    ("flashlight", "padProjectedLight"),
    ("shadow", "padShadowReceiver"),
    ("^floatcombine", "padFloatCombine"),
    ("bloom|blurfilter|downsample|floattoscreen|luminance_compare", "padExposureMeter,padBloomBlur,worldSceneCopyFragmentMain"),
    ("unlitgeneric", "surfaceTexturedFragmentMain"),
    ("common_", "SourceMetalCommon.swift"),
]


def entry_points(stem):
    return next((points for regex, points in families if re.search(regex, stem.lower())), "")


def index(archive, destination):
    rows = []
    with zipfile.ZipFile(archive) as sdk:
        for path in sorted(sdk.namelist(), key=str.casefold):
            if "/materialsystem/stdshaders/" not in "/" + path.lower():
                continue
            name = path.split("/")[-1]
            if not name.lower().endswith((".cpp", ".fxc")):
                continue
            source = sdk.read(path).decode("latin1")
            declarations = re.findall(r"^\s*BEGIN_(?:VS_)?SHADER(?:_FLAGS)?\s*\(\s*(\w+)", source, re.M)
            variants = re.findall(r'^\s*//\s*(?:STATIC|DYNAMIC)\s*:\s*"(\w+)"', source, re.M)
            targets = entry_points(name)
            rows.append((name, "|".join(declarations), "|".join(sorted(set(variants))), targets,
                         "related path only" if targets else "unclassified"))
    if not rows:
        raise ValueError("No Source stdshaders found")
    with Path(destination).open("w", newline="", encoding="utf-8") as out:
        writer = csv.writer(out, lineterminator="\n")
        writer.writerow(["file", "shader_names", "combo_axes", "related_swift_metal", "review"])
        writer.writerows(rows)
    print(len(rows), "files,", sum(bool(r[3]) for r in rows), "with family leads,",
          sum(not r[3] for r in rows), "unclassified")


if __name__ == "__main__":
    index(*sys.argv[1:])
