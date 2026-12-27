"""Build a self-contained iPad Swift playground with no Clang or remote targets."""
from pathlib import Path
from textwrap import dedent, indent
import hashlib
import json
import shutil
import subprocess
import sys
import zipfile

v = Path(__file__).resolve().parents[2]
if len(sys.argv) != 2:
    raise SystemExit("usage: playgrounds.py <new output directory>")
p = Path(sys.argv[1]).resolve()
p.mkdir(exist_ok=True, parents=True)
name = "GarrysPAD-0.1.86-Sources.swiftpm"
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
    displayVersion: "0.1.86",
    bundleVersion: "86",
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
man=(v/'Package.swift').read_text()
first=man.split('var targets: [Target] = platformImageDecodeTargets + [')[1].split('    .executableTarget(')[0]
first=first.replace('dependencies: engineDependencies,','dependencies: ["GModLua"],')
apple=man.split('targets.insert(\n    contentsOf: [')[1].split('        .testTarget(')[0]
manifest=app+'''let package = Package(
    name: "GarrysPAD",
    platforms: [.iOS(.v16)],
    products: [app],
    targets: ['''+indent(first.rstrip(), '    ')+indent(dedent(apple.rstrip()),'        ')+'''
        .executableTarget(
            name: "AppModule",
            dependencies: ["GModApp"],
            path: "AppModule",
            resources: [.process("Assets.xcassets")]
        )
    ]
)'''
assert manifest.count('.target(')==6 and '.binaryTarget(' not in manifest and 'PADIVP' not in manifest
files={}
files['Package.swift']=manifest.encode()+b'\n'
# The executable owns AppIcon. Reuse the iPad host's original catalog.
catalog = v / "Apps/GarrysPAD/Resources/Assets.xcassets"
for entry in ["Contents.json", "AppIcon.appiconset/Contents.json", "AppIcon.appiconset/AppIcon.png"]:
    files["AppModule/Assets.xcassets/" + entry] = (catalog / entry).read_bytes()
mark = "Sources/GModApp/Resources/GarrysPADMark.png"
files[mark] = (v / mark).read_bytes()
files["AppModule/ContentView.swift"] = (v/"Apps/GarrysPADPlayground/ContentView.swift").read_bytes()
files["AppModule/MyApp.swift"] = b"""import SwiftUI

@main
struct GarrysPADApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}
"""
dirs=['GModEngine','GModLua','GModGameSession','GModApp','GModMetal','GModGameAssets']
paths=subprocess.check_output(['git','ls-files','-z','--','Notices/Source']+['Sources/'+x for x in dirs],cwd=v).decode().strip('\0').split('\0')
paths=sorted(paths)
assert "Sources/GModEngine/SourceSwiftIVPArticulation.swift" in paths
for rel in paths:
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
    raise SystemExit("swift-package is required to verify the manifest")
raw=subprocess.check_output([str(Path(swift).resolve()),'--package-path',str(dest),'dump-package'])
graph=json.loads(raw)
assert len(graph['targets'])==7 and not graph['dependencies']
assert {a['name'] for a in graph['targets']}==set(dirs+['AppModule'])
assert not [a for a in graph['targets'] if a['type'] not in ('regular','executable')]
(p/'swiftpm-graph.json').write_bytes(raw)
z=p/(name+'.zip')
with zipfile.ZipFile(z,'w',compression=zipfile.ZIP_DEFLATED,compresslevel=5) as output:
    for rel,data in sorted(files.items()):
        info=zipfile.ZipInfo(name+'/'+rel,(2026,12,27,0,0,0))
        info.external_attr=0o100644 << 16
        output.writestr(info,data,compress_type=zipfile.ZIP_DEFLATED,compresslevel=5)
with zipfile.ZipFile(z) as chk:
    assert not chk.testzip()
    for rel,data in files.items():assert chk.read(name+'/'+rel)==data
digest=hashlib.sha256(z.read_bytes()).hexdigest()
(p/'SHA256SUMS.txt').write_text(digest+'  '+z.name+'\n',encoding='ascii')
print(len(files),'files',len(graph['targets']),'Swift targets',z.stat().st_size,digest)
