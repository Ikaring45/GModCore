"""Create the local iPad document and a separate Xcode consumer for link tests."""
from pathlib import Path
import hashlib
import json
import plistlib
import shutil
import subprocess
import sys
import zipfile

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
BUNDLES = ["GModCore_" + name + ".bundle" for name in ("GModApp", "GModGameAssets", "GModEngine")]
DEVICE = "iphoneos"
SIM = "iphonesimulator"
XC = "Frameworks/PADRuntime.xcframework"


def check_resources(resources):
    base = resources / BUNDLES[1]
    client = json.loads((base / "GModClientContentManifest.json").read_bytes())
    maps = json.loads((base / "GModGameAssetManifest.json").read_bytes())["assets"]
    assert len(maps) == 6 and len(client["files"]) == client["fileCount"] == 2162
    for folder, items in [("ClientContent", client["files"]), ("Maps", maps)]:
        for item in items:
            name = item["logicalPath"]
            if folder == "Maps":
                name = name.split("/", 1)[1]
            path = base / folder / name
            assert path.stat().st_size == item["byteCount"], path
            assert hashlib.sha256(path.read_bytes()).hexdigest() == item["sha256"], path
    assert (resources / BUNDLES[0] / "GarrysPADMark.png").is_file()
    assert (resources / BUNDLES[0] / "GModFonts.manifest.json").is_file()
    assert (resources / BUNDLES[2] / "Lua51Tests").is_dir()
    print("Checked 2,162 client files, all six map resources, font manifest, mark and Lua tests")


def framework(temp, dest, sdks):
    args = ["xcodebuild", "-create-xcframework"]
    for sdk in sdks:
        args.extend(["-library", temp / sdk / "libPADRuntime.a", "-headers", HERE / "Headers"])
    dest.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run(args + ["-output", dest], check=True)
    libraries = plistlib.loads((dest / "Info.plist").read_bytes())["AvailableLibraries"]
    assert len(libraries) == len(sdks)
    for lib in libraries:
        assert lib["SupportedPlatform"] == "ios" and lib["SupportedArchitectures"] == ["arm64"]
        leaf = dest / lib["LibraryIdentifier"]
        assert (leaf / lib["HeadersPath"] / "module.modulemap").is_file()
        sdk = SIM if lib.get("SupportedPlatformVariant") == "simulator" else DEVICE
        assert sdk in sdks
        assert (leaf / lib["LibraryPath"]).read_bytes() == (temp / sdk / "libPADRuntime.a").read_bytes()


def package(temp):
    app = temp / "Garry's PAD Ready.swiftpm"
    app.mkdir()
    for file in ("MyApp.swift", "ContentView.swift", "Package.swift.template"):
        shutil.copyfile(HERE / "Host" / file, app / file.removesuffix(".template"))
    icons = REPO / "Apps/GarrysPAD/Resources/Assets.xcassets"
    shutil.copytree(icons, app / icons.name)
    shutil.copytree(REPO / "Notices/Source", app / "Notices/Source")
    for bundle in BUNDLES:
        shutil.copytree(temp / DEVICE / bundle, app / "Resources" / bundle)
    check_resources(app / "Resources")
    framework(temp, app / XC, [DEVICE])
    assert len(list(app.rglob("*.swift"))) == 3  # Two host files and Package.swift.
    archive = temp / "GarrysPAD-0.2.0-Ready.swiftpm.zip"
    with zipfile.ZipFile(archive, "w", zipfile.ZIP_DEFLATED, compresslevel=6) as z:
        for file in sorted(app.rglob("*")):
            if file.is_file():
                assert not file.is_symlink()
                z.write(file, file.relative_to(temp))
    with zipfile.ZipFile(archive) as z:
        assert z.testzip() is None
        z.extractall(temp / "extracted")
    print(archive.name, archive.stat().st_size, hashlib.sha256(archive.read_bytes()).hexdigest())
    return temp / "extracted" / app.name


def probe(temp, app, sdk):
    # Xcode 16 does not provide the Playgrounds iOS 26 app manifest on its CLI.
    # Consume the archive with the existing iOS 16 Xcode shell, using its UI test.
    root = temp / ("probe-" + sdk)
    project = root / "Apps/GarrysPAD"
    shutil.copytree(REPO / "Apps/GarrysPAD", project)
    if sdk == DEVICE:
        shutil.copytree(app / XC, root / XC)
    else:
        framework(temp, root / XC, [SIM])
    (root / "Host").mkdir()
    shutil.copyfile(app / "ContentView.swift", root / "Host/ContentView.swift")
    (project / "App/GarrysPADApp.swift").write_text(
        "import GModApp\n" + (app / "MyApp.swift").read_text())
    manifest = (app / "Package.swift").read_text()
    binary = next(line.strip() for line in manifest.splitlines() if ".binaryTarget(" in line)
    linker = manifest.split("linkerSettings: [", 1)[1].split("]", 1)[0]
    (root / "Package.swift").write_text(f"""// swift-tools-version: 5.9
import PackageDescription
let package = Package(
    name: "GModCore", platforms: [.iOS(.v16)],
    products: [.library(name: "GModApp", targets: ["GModApp"])],
    targets: [
        .target(name: "GModApp", dependencies: ["PADRuntime"], path: "Host",
                linkerSettings: [{linker}]),
        {binary}
    ]
)
""")
    # Mirror the three app resources declared with .copy in the document.
    pbx = project / "GarrysPAD.xcodeproj/project.pbxproj"
    lines = pbx.read_text().splitlines()
    result = []
    for line in lines:
        result.append(line)
        if "Assets.xcassets" in line and ("A10000000000000000000003" in line or
                                         "B10000000000000000000002" in line):
            for n, name in enumerate(BUNDLES, 1):
                result.append(line.replace("Assets.xcassets", name)
                              .replace("folder.assetcatalog", "wrapper.plug-in")
                              .replace("A10000000000000000000003", f"AA{n:022d}")
                              .replace("B10000000000000000000002", f"BB{n:022d}"))
    pbx.write_text("\n".join(result) + "\n")
    for name in BUNDLES:
        assert ' .copy("Resources/' + name + '")' in manifest and pbx.read_text().count(name) == 6
        shutil.copytree(app / "Resources" / name, project / "Resources" / name)


if __name__ == "__main__":
    temp = Path(sys.argv[1]).resolve()
    app = package(temp)
    for sdk in (DEVICE, SIM):
        probe(temp, app, sdk)
