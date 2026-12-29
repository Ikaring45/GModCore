"""Build a self-contained iPad Swift playground with no Clang or remote targets."""
from pathlib import Path
from textwrap import dedent, indent
import argparse
import hashlib
import json
import plistlib
import shutil
import sys
import subprocess
import tempfile
import zipfile

v = Path(__file__).resolve().parents[2]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("output", type=Path, help="New output directory")
parser.add_argument("--ipad-host", type=Path, help="Use a Garry's PAD app ZIP saved by Playgrounds on iPadOS 26")
parser.add_argument("--compact", action="store_true", help="Build the low-concurrency local source app")
args = parser.parse_args()
if args.compact and not args.ipad_host:
    parser.error("--compact needs --ipad-host")
p = args.output.resolve()
p.mkdir(exist_ok=True, parents=True)
name = "GarrysPAD-Compact.swiftpm" if args.ipad_host else "GarrysPAD-0.2.5-Sources.swiftpm"
dest = p/name
if dest.exists() or (p/(name+".zip")).exists():
    raise SystemExit("Pick a new destination for this build")
app = """// swift-tools-version: 5.9
import PackageDescription
#if canImport(AppleProductTypes)
import AppleProductTypes

let app: Product = .iOSApplication(
    name: "GarrysPAD",
    targets: ["AppModule"],
    bundleIdentifier: "org.example.GarrysPAD.SwiftIVP",
    displayVersion: "0.2.5",
    bundleVersion: "205",
    appIcon: .asset("AppIcon"),
    accentColor: .presetColor(.blue),
    supportedDeviceFamilies: [.pad],
    supportedInterfaceOrientations: [.landscapeLeft, .landscapeRight, .portrait, .portraitUpsideDown]
)
#else
// For reading the graph with swift package dump-package outside Apple SDKs.
// SwiftUI and Metal are still required to build the app.
let app: Product = .executable(name: "GarrysPAD", targets: ["AppModule"])
#endif

"""
man=(v/'Package.swift').read_text(encoding="utf-8")
def target_block(name):
    # Reuse the library definitions from the public dependency. The generated
    # offline app has the same target order and no portable image decoder.
    start = f"    // BEGIN {name} libraries\n"
    end = f"    // END {name} libraries"
    assert man.count(start) == man.count(end) == 1
    body = man.split(start,1)[1].split(end,1)[0]
    body = body.replace(".copy(clientResource)", '.copy("Resources/ClientContent.zip")')
    body = body.replace(', unusedClientResource]', ']')
    body = body.replace('        exclude: ["Quick"],\n', "").replace('"Quick", "Resources/Maps', '"Resources/Maps')
    return indent(body.replace("dependencies: engineDependencies,", 'dependencies: ["GModLua"],'), "    ")

libraries = "\n" + target_block("shared") + target_block("Apple")
manifest=app+'''let package = Package(
    name: "GarrysPAD",
    platforms: [.iOS(.v16)],
    products: [app],
    targets: ['''+libraries+'''
        .executableTarget(
            name: "AppModule",
            dependencies: ["GModApp"],
            path: "AppModule",
            resources: [.process("Assets.xcassets")]
        )
    ]
)'''
files = {}
icons = ["Contents.json", "AppIcon.appiconset/Contents.json", "AppIcon.appiconset/AppIcon.png"]
if args.ipad_host:
    # Import only the app, icon and presentation from the iPad document.
    # Never carry over its URL dependency, lock file or old target graph.
    if not args.ipad_host.is_file() or not zipfile.is_zipfile(args.ipad_host):
        raise SystemExit("--ipad-host expects an iPad app ZIP")
    with zipfile.ZipFile(args.ipad_host) as host:
        roots = [n[:-len("Package.swift")] for n in host.namelist()
                 if n.count("/") == 1 and n.endswith(".swiftpm/Package.swift")]
        if len(roots) != 1:
            raise SystemExit("Expected one top-level .swiftpm app in the iPad ZIP")
        for path in ["ContentView.swift", "MyApp.swift"] + ["Assets.xcassets/" + icon for icon in icons]:
            if host.namelist().count(roots[0] + path) != 1:
                raise SystemExit(f"Expected one {path} at the root of the iPad .swiftpm app")
            entry = host.getinfo(roots[0] + path)
            if entry.file_size > 16 * 1024 * 1024:
                raise SystemExit(f"Unexpected iPad host file size: {path}")
            files[path] = host.read(entry)
        if args.compact:
            # Use the known iPadOS 26 template for the cache format. Other
            # user hosts can still build without an editor cache.
            from_template = hashlib.sha256(args.ipad_host.read_bytes()).hexdigest() == (
                "cb1f7f156dece1af2ca30e2cb3fb0ed7ff4b2ba94640cdf42a716a9e4c70091d")
            if from_template:
                editor = ".swiftpm/playgrounds/"
                for leaf in ("Workspace.plist", "DocumentThumbnail.plist", "DocumentThumbnail.png"):
                    files[editor + leaf] = host.read(roots[0] + editor + leaf)
                cache_path = editor + "CachedManifest.plist"
                template = plistlib.loads(host.read(roots[0] + cache_path))
    if b"import GModApp" not in files["ContentView.swift"] or b"@main" not in files["MyApp.swift"]:
        raise SystemExit("Expected the Garry's PAD iPad host")
    files["ContentView.swift"] = (v/"Apps/GarrysPADPlayground/ContentView.swift").read_bytes()
    (dest/"Resources").mkdir(parents=True)
    manifest = """// swift-tools-version: 5.9

// Local build with embedded Swift modules. No remote packages.

import PackageDescription
import AppleProductTypes

let package = Package(
    name: "Garry’s PAD Compact",
    platforms: [
        .iOS("26.0")
    ],
    products: [
        .iOSApplication(
            name: "Garry’s PAD Compact",
            targets: ["AppModule"],
            displayVersion: "0.2.5",
            bundleVersion: "205",
            appIcon: .asset("AppIcon"),
            accentColor: .presetColor(.blue),
            supportedDeviceFamilies: [
                .pad,
                .phone
            ],
            supportedInterfaceOrientations: [
                .portrait,
                .landscapeRight,
                .landscapeLeft,
                .portraitUpsideDown(.when(deviceFamilies: [.pad]))
            ]
        )
    ],
    targets: [
        .executableTarget(
            name: "AppModule",
            dependencies: ["GModApp"],
            path: ".",
            exclude: ["Sources", "Notices"],
            resources: [
                .process("Resources")
            ],
            swiftSettings: [
                .enableUpcomingFeature("BareSlashRegexLiterals")
            ]
        ),
""" + libraries.strip("\n").rstrip(",") + "\n    ]\n)"
else:
    # The executable owns AppIcon. Reuse the iPad host's original catalog.
    catalog = v / "Apps/GarrysPAD/Resources/Assets.xcassets"
    for entry in icons:
        files["AppModule/Assets.xcassets/" + entry] = (catalog / entry).read_bytes()
    files["AppModule/ContentView.swift"] = (v/"Apps/GarrysPADPlayground/ContentView.swift").read_bytes()
    files["AppModule/MyApp.swift"] = dedent("""\
    import SwiftUI

    @main
    struct GarrysPADApp: App {
        var body: some Scene {
            WindowGroup { ContentView() }
        }
    }
    """).encode()
if args.compact:
    sys.path.insert(0, str(v / "Tools/LowMemoryPlaygrounds"))
    from prepare import settings
    manifest = settings(manifest, "Compact")
    # The packed meshes are the only navigation resources in this app.
    manifest = "\n".join(line for line in manifest.split("\n")
                         if 'exclude: ["Resources/Maps/gm_construct.nav"' not in line
                         and not line.strip().endswith('.bsp"),'))
    assert "ReadyNavigation.zip" in manifest and "binaryTarget" not in manifest
    assert "PADRuntime" not in manifest and "gm_construct.nav" not in manifest
assert manifest.count('.target(')==6 and '.binaryTarget(' not in manifest and 'PADIVP' not in manifest
files['Package.swift']=manifest.encode()+b'\n'
dirs=['GModEngine','GModLua','GModGameSession','GModApp','GModMetal','GModGameAssets']
# This resource must be present even when its host app uses an external icon.
mark = "Sources/GModApp/Resources/GarrysPADMark.png"
files[mark] = (v / mark).read_bytes()
paths=subprocess.check_output(['git','ls-files','-z','--','Notices/Source']+['Sources/'+x for x in dirs],cwd=v).decode().strip('\0').split('\0')
paths=sorted(paths)
# Reject partial archives when new Swift source files are still untracked.
untracked = {f.relative_to(v).as_posix() for folder in dirs for f in (v/"Sources"/folder).rglob("*.swift")} - set(paths)
if untracked:
    raise SystemExit(f"Swift files missing from the package index: {sorted(untracked)}")
assert "Sources/GModEngine/SourceSwiftIVPArticulation.swift" in paths
for rel in paths:
    if "/Quick/" in rel:
        continue
    if rel.startswith("Sources/GModGameAssets/Resources/ClientContent/"):
        continue
    if args.compact and rel.endswith((".nav", ".bsp")):
        continue
    f=v/rel
    assert f.is_file(),rel
    assert f.suffix.lower() not in ['.cpp','.h','.c','.a','.dylib','.mm','.m','.hpp','.cxx','.so'],rel
    files[rel]=f.read_bytes()
for rel, data in files.items():
    file=dest/rel
    file.parent.mkdir(parents=True,exist_ok=True)
    if not file.exists() or file.read_bytes()!=data:file.write_bytes(data)
swift = shutil.which("swift-package")
if not swift:
    swift = subprocess.check_output(["xcrun", "--find", "swift-package"], text=True).strip()
def dump_package(directory):
    return subprocess.check_output([str(Path(swift).resolve()), '--package-path', str(directory), 'dump-package'])

if args.ipad_host:
    # Validate the same targets on Windows. Never evaluate a manifest
    # from the input archive. The shipped app always uses AppleProductTypes.
    check = manifest.replace("import AppleProductTypes", "")
    check = (check[:check.index("    products: [")]
             + '    products: [.executable(name: "Local", targets: ["AppModule"])],\n'
             + check[check.index("    targets: [\n        .executableTarget("):])
    with tempfile.TemporaryDirectory(dir=p) as scratch:
        (Path(scratch)/"Package.swift").write_text(check, encoding="utf-8")
        raw = dump_package(scratch)
else:
    raw = dump_package(dest)
graph=json.loads(raw)
assert len(graph['targets'])==7 and not graph['dependencies']
assert {a['name'] for a in graph['targets']}==set(dirs+['AppModule'])
assert not [a for a in graph['targets'] if a['type'] not in ('regular','executable')]
(p/'swiftpm-graph.json').write_bytes(raw)
if args.compact and from_template:
    # Rebuild the editor model from SwiftPM's actual offline target graph.
    # The command-line executable substitute has no Apple product settings.
    # Keep those from the matching host, with this app's name and version.
    cache = template["CachedManifest"]
    model = json.loads(cache["manifestData"])
    assert model["platforms"] == graph["platforms"]
    assert model["toolsVersion"] == graph["toolsVersion"]
    model["displayName"] = graph["name"]
    product, = model["products"]
    product["name"] = graph["name"]
    for entry in product["settings"]:
        for key in ("displayVersion", "bundleVersion"):
            if key in entry:
                entry[key] = [manifest.split(key + ': "', 1)[1].split('"', 1)[0]]
    model["dependencies"] = []
    targets = graph["targets"]
    for target in targets:
        # Normalize Windows resource paths to iPad paths.
        for resource in target["resources"]:
            resource["path"] = resource["path"].replace("\\", "/")
        for dep in target["dependencies"]:
            assert dep["byName"][0] in dirs
    model["targets"] = targets
    model["targetMap"] = {target["name"]: target for target in targets}
    cache["manifestData"] = json.dumps(model, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode()
    cache["manifestHash"] = hashlib.sha256(files["Package.swift"]).digest()
    assert b"github.com" not in cache["manifestData"] and b"PADRuntime" not in cache["manifestData"]
    files[cache_path] = plistlib.dumps(template, fmt=plistlib.FMT_BINARY, sort_keys=False)
    (dest/cache_path).write_bytes(files[cache_path])
    restored = plistlib.loads((dest/cache_path).read_bytes())["CachedManifest"]
    assert restored["manifestHash"] == hashlib.sha256((dest/"Package.swift").read_bytes()).digest()
    assert json.loads(restored["manifestData"]) == model
    assert not (dest/"Package.resolved").exists()

z=p/("GarrysPAD-0.2.5-Compact.swiftpm.zip" if args.compact else name+".zip")
with zipfile.ZipFile(z,'w',compression=zipfile.ZIP_DEFLATED,compresslevel=5) as output:
    if args.ipad_host:
        folders = ["", "Resources/", "Sources/", "Notices/", "Assets.xcassets/"]
        folders += [f"Sources/{module}/Resources/" for module in dirs
                    if (dest/"Sources"/module/"Resources").is_dir()]
        for folder in folders:
            directory = zipfile.ZipInfo(name + "/" + folder, (2026,12,27,0,0,0))
            directory.create_system = 3
            directory.external_attr = (0o40755 << 16) | 0x10
            output.writestr(directory, b"")
    for rel,data in sorted(files.items()):
        info=zipfile.ZipInfo(name+'/'+rel,(2026,12,27,0,0,0))
        if args.ipad_host:
            info.create_system = 3
        info.external_attr=0o100644 << 16
        output.writestr(info,data,compress_type=zipfile.ZIP_DEFLATED,compresslevel=5)
with zipfile.ZipFile(z) as chk:
    assert not chk.testzip()
    for rel,data in files.items():assert chk.read(name+'/'+rel)==data
digest=hashlib.sha256(z.read_bytes()).hexdigest()
(p/'SHA256SUMS.txt').write_text(digest+'  '+z.name+'\n',encoding='ascii')
print(len(files),'files',len(graph['targets']),'Swift targets',z.stat().st_size,digest)
