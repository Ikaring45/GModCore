"""Build a one-target iPad project with a local, statically linked Swift game."""
from pathlib import Path
from zipfile import ZipFile, ZipInfo, ZIP_DEFLATED
import hashlib
import json
import plistlib
import shutil
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
sys.path.insert(0, str(REPO / "Tools/ReadyURL"))
from client import PACK, package
from starter import BASE_HASH, BUILD, CACHE, ROOT, VERSION, sha

BUNDLES = ["GModCore_" + n + ".bundle" for n in ("GModApp", "GModGameAssets", "GModEngine")]
LINK = '''.unsafeFlags(["-L./Libraries"]),
                .linkedLibrary("GarrysPAD"),
                .linkedLibrary("sqlite3"),
                .linkedFramework("CoreFoundation"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreText"),
                .linkedFramework("ImageIO")'''
HOST = """import SwiftUI

@MainActor
@_silgen_name("GarrysPADQuickRoot")
private func createGameView() -> UnsafeMutableRawPointer

@MainActor
public struct ContentView: View {
    private let root: AnyView

    public init() {
        let view = Unmanaged<AnyObject>.fromOpaque(createGameView()).takeRetainedValue()
        root = view as! AnyView
    }

    public var body: some View { root }
}
"""


def check_library(lib, sdk):
    # Publish exactly the same build as the URL package for this platform.
    pins = json.loads((REPO / "Tools/ReadyURL/library-hashes.json").read_bytes())
    if sdk not in ("iphoneos", "iphonesimulator"):
        raise ValueError(f"Unknown Quick SDK: {sdk}")
    archive = lib.read_bytes()
    if not archive.startswith(b"!<arch>\n") or b"_GarrysPADQuickRoot" not in archive:
        raise ValueError(f"Invalid Quick library for {sdk}")
    installed = REPO / "Sources/GModApp/Quick" / sdk / "Quick.o"
    if sha(archive) != pins[sdk] or archive != installed.read_bytes():
        raise ValueError(f"Quick library differs from the pinned {sdk} URL runtime for {VERSION}")
    print("Verified Quick and URL library", sdk, pins[sdk])


def make_document(src, temp, template, sdk):
    check_library(src / "libGarrysPAD.a", sdk)
    assert sha(template.read_bytes()) == BASE_HASH
    dest = temp / "GarrysPAD-Quick.swiftpm"
    dest.mkdir()
    with ZipFile(template) as host:
        for item in host.namelist():
            if not item.startswith(ROOT) or item.endswith("/"):
                continue
            rel = item[len(ROOT):]
            if rel.startswith(("Assets.xcassets/", ".swiftpm/playgrounds/")) and item != CACHE:
                (dest / rel).parent.mkdir(exist_ok=True, parents=True)
                (dest / rel).write_bytes(host.read(item))
        metadata = plistlib.loads(host.read(CACHE))
        text = host.read(ROOT + "Package.swift").decode()
    shutil.copyfile(REPO / "Tools/PrebuiltPlaygrounds/Host/MyApp.swift", dest / "MyApp.swift")
    (dest / "ContentView.swift").write_bytes(HOST.encode())
    (dest / "Libraries").mkdir()
    lib = dest / "Libraries/libGarrysPAD.a"
    shutil.copyfile(src / lib.name, lib)
    shutil.copytree(REPO / "Notices/Source", dest / "Notices/Source")
    # Keep the module bundle names emitted by Xcode. The two maps are
    # already required by GarrysPADContentPack.requiredPlayablePaths.
    def skip(folder, names):
        return [n for n in names if n == "ClientContent" or n.endswith((".nav", ".bsp"))]
    for name in BUNDLES:
        shutil.copytree(src / "Resources" / name, dest / "Resources" / name, ignore=skip)
    data = dest / "Resources" / BUNDLES[1]
    assert package() == PACK.read_bytes()
    shutil.copyfile(PACK, data / PACK.name)
    for name in ["ReadyNavigation.zip", "GModClientContentManifest.json", "GModGameAssetManifest.json",
                 "GModSourceMaterialAllowlist.json"]:
        assert (data / name).read_bytes() == (PACK.parent / name).read_bytes()
    for graph in ("gm_construct.ain", "gm_flatgrass.ain"):
        assert (data / "graphs" / graph).read_bytes() == (PACK.parent / "Maps/graphs" / graph).read_bytes()
    # The app target processes its resources into a flat bundle. The engine
    # target copies its resource tree with relative paths intact.
    for index, module in [(0, "GModApp"), (2, "GModEngine")]:
        resources = REPO / "Sources" / module / "Resources"
        bundle = dest / "Resources" / BUNDLES[index]
        for original in resources.rglob("*"):
            if original.is_file():
                rel = original.name if index == 0 else original.relative_to(resources)
                assert (bundle / rel).read_bytes() == original.read_bytes(), rel

    text = text[:text.index("    dependencies: [")]
    text = text.replace("Garry’s PAD", "Garry’s PAD Quick")
    text = text.replace('displayVersion: "1.0"', f'displayVersion: "{VERSION}"')
    text = text.replace('bundleVersion: "1"', f'bundleVersion: "{BUILD}"')
    resources = ",\n                ".join(f'.copy("Resources/{name}")' for name in BUNDLES)
    text += f'''    targets: [
        .executableTarget(
            name: "AppModule",
            path: ".",
            exclude: ["Libraries", "Notices"],
            resources: [
                {resources}
            ],
            swiftSettings: [.enableUpcomingFeature("BareSlashRegexLiterals")],
            linkerSettings: [
                {LINK}
            ]
        )
    ]
)
'''
    manifest = text.encode()
    (dest / "Package.swift").write_bytes(manifest)
    # Only the validation copy substitutes an executable for AppleProductTypes.
    cli = text.replace("import AppleProductTypes", "").replace('.iOS("26.0")', '.iOS(.v16)')
    cli = (cli[:cli.index("    products: [")] +
           '    products: [.executable(name: "Quick", targets: ["AppModule"])],\n' +
           cli[cli.index("    targets: [\n        .executableTarget("):])
    with tempfile.TemporaryDirectory(dir=temp) as td:
        (Path(td) / "Package.swift").write_bytes(cli.encode())
        tool = shutil.which("swift-package") or subprocess.check_output(
            ["xcrun", "--find", "swift-package"], text=True).strip()
        graph = json.loads(subprocess.check_output([tool, "--package-path", td, "dump-package"]))
    assert not graph["dependencies"] and len(graph["targets"]) == 1
    target, = graph["targets"]
    assert target["type"] == "executable" and not target["dependencies"]
    for entry in target["resources"]:
        entry["path"] = entry["path"].replace("\\", "/")
    cache = metadata["CachedManifest"]
    model = json.loads(cache["manifestData"])
    model["dependencies"] = []
    model["displayName"] = graph["name"]
    model["targets"] = [target]
    model["targetMap"] = {target["name"]: target}
    product, = model["products"]
    product["name"] = graph["name"]
    for item in product["settings"]:
        if "displayVersion" in item:
            item["displayVersion"] = [VERSION]
        if "bundleVersion" in item:
            item["bundleVersion"] = [BUILD]
    cache["manifestHash"] = hashlib.sha256(manifest).digest()
    cache["manifestData"] = json.dumps(model, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode()
    assert b"PADRuntime" not in cache["manifestData"] and b"github.com" not in cache["manifestData"]
    (dest / CACHE[len(ROOT):]).write_bytes(plistlib.dumps(metadata, fmt=plistlib.FMT_BINARY, sort_keys=False))
    assert len(list(dest.rglob("*.swift"))) == 3
    archive = temp / f"GarrysPAD-{VERSION}-Quick.swiftpm.zip"
    with ZipFile(archive, "x", ZIP_DEFLATED, compresslevel=6) as z:
        for f in sorted(dest.rglob("*")):
            if f.is_file():
                assert not f.is_symlink()
                item = ZipInfo(f.relative_to(temp).as_posix(), (2026, 12, 29, 0, 0, 0))
                item.create_system = 3
                item.external_attr = 0o100644 << 16
                z.writestr(item, f.read_bytes(), compress_type=ZIP_DEFLATED, compresslevel=6)
    with ZipFile(archive) as z:
        assert z.testzip() is None
        root = dest.name + "/"
        saved = z.read(root + "Package.swift")
        cached = plistlib.loads(z.read(root + CACHE[len(ROOT):]))["CachedManifest"]
        assert saved == manifest and cached["manifestHash"] == hashlib.sha256(saved).digest()
        saved_model = json.loads(cached["manifestData"])
        assert saved_model["targets"] == [target] and saved_model["targetMap"] == {target["name"]: target}
        for setting, value in (("displayVersion", VERSION), ("bundleVersion", BUILD)):
            assert f'{setting}: "{value}"'.encode() in saved
            assert {setting: [value]} in saved_model["products"][0]["settings"]
        z.extractall(temp / "verify")
        print("Verified", len(z.namelist()), "files, 1 Swift target, 2 Swift sources, no package dependencies")
    print(archive.name, archive.stat().st_size, hashlib.sha256(archive.read_bytes()).hexdigest())
    return temp / "verify" / dest.name, cli


def host_probe(app, temp, sdk):
    root = temp / ("probe-" + sdk)
    project = root / "Apps/GarrysPAD"
    shutil.copytree(REPO / "Apps/GarrysPAD", project)
    (project / "App/GarrysPADApp.swift").write_text("import GModApp\n" + (app / "MyApp.swift").read_text())
    (root / "Host").mkdir()
    shutil.copyfile(app / "ContentView.swift", root / "Host/ContentView.swift")
    # The Xcode host's project directory plays the role of the app document.
    shutil.copytree(app / "Libraries", project / "Libraries")
    (root / "Package.swift").write_text(f"""// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "GModCore", platforms: [.iOS(.v16)],
    products: [.library(name: "GModApp", targets: ["GModApp"])],
    targets: [.target(name: "GModApp", path: "Host", linkerSettings: [{LINK}])])
""")
    pbx = project / "GarrysPAD.xcodeproj/project.pbxproj"
    lines = []
    for line in pbx.read_text().splitlines():
        lines.append(line)
        if "Assets.xcassets" in line and ("A10000000000000000000003" in line or
                                         "B10000000000000000000002" in line):
            for n, name in enumerate(BUNDLES, 1):
                lines.append(line.replace("Assets.xcassets", name)
                             .replace("folder.assetcatalog", "wrapper.cfbundle")
                             .replace("A10000000000000000000003", f"AA{n:022d}")
                             .replace("B10000000000000000000002", f"BB{n:022d}"))
    pbx.write_text("\n".join(lines) + "\n")
    for name in BUNDLES:
        assert pbx.read_text().count(name) == 6
        shutil.copytree(app / "Resources" / name, project / "Resources" / name)


if __name__ == "__main__":
    temp, template, sdk = Path(sys.argv[1]).resolve(), Path(sys.argv[2]), sys.argv[3]
    app, cli = make_document(temp / "Quick", temp, template, sdk)
    host_probe(app, temp, sdk)
    (app / "Package.swift").write_bytes(cli.encode())
