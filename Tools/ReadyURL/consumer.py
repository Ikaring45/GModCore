"""Check the public Git URL from an isolated Xcode project on Apple runners."""
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import zipfile
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
URL = "https://github.com/Ikaring45/GModCore"
HASHES = json.loads(Path(__file__).with_name("library-hashes.json").read_bytes())
EXPECTED = {
    "GModGameAssets": "Quick/Resources.swift",
    "GModEngine": "Quick/Resources.swift",
    "GModApp": "Quick/QuickRoot.swift",
}


def run(*args, cwd=None):
    return subprocess.check_output(args, cwd=cwd, text=True).strip()


def prepare(host, revision, version=None):
    shutil.copytree(REPO / "Apps/GarrysPAD", host)
    project = host / "GarrysPAD.xcodeproj"
    pbx = project / "project.pbxproj"
    text = pbx.read_text()
    assert text.count("relativePath = ../..;") == 1
    assert re.fullmatch("[0-9a-f]{40}", revision)
    requirement = f'kind = revision; revision = "{revision}";'
    if version:
        assert re.fullmatch(r"\d+\.\d+\.\d+", version)
        requirement = f'kind = exactVersion; version = "{version}";'
    text = text.replace("XCLocalSwiftPackageReference", "XCRemoteSwiftPackageReference")
    text = text.replace('"../.."', '"GModCore"')
    text = text.replace("relativePath = ../..;", f'repositoryURL = "{URL}";\n'
                        f'            requirement = {{ {requirement} }};')
    pbx.write_text(text)
    return project


def check_graph(checkout, sdk):
    graph = json.loads(run("swift", "package", "describe", "--type", "json", cwd=checkout))
    manifest = json.loads(run("swift", "package", "dump-package", cwd=checkout))
    check_apple_targets(checkout, graph, manifest, sdk)


def check_apple_targets(checkout, graph, manifest, sdk):
    assert not graph["dependencies"]
    assert [(p["name"], p["targets"]) for p in graph["products"]] == [("GModApp", ["GModApp"])]
    assert {t["name"] for t in manifest["targets"]} == set(EXPECTED)
    assert all(t["type"] == "regular" for t in manifest["targets"])
    for forbidden in ("unsafeFlags", "PADRuntime", "binaryTarget", ".xcframework"):
        assert forbidden not in json.dumps(manifest), forbidden
    targets = {t["name"]: t for t in graph["targets"]}
    assert set(targets) == set(EXPECTED)
    for name, source in EXPECTED.items():
        target = targets[name]
        assert target["module_type"] == "SwiftTarget", name
        deps = ["GModEngine", "GModGameAssets"] if name == "GModApp" else []
        assert sorted(target.get("target_dependencies", [])) == deps, name
        assert [Path(f).as_posix() for f in target["sources"]] == [source], name
    link = f"GModCore_GModApp.bundle/{sdk}/Quick.o"
    assert link in json.dumps(manifest)
    for platform, digest in HASHES.items():
        library = checkout / "Sources/GModApp/Quick" / platform / "Quick.o"
        assert hashlib.sha256(library.read_bytes()).hexdigest() == digest
    print(f"Verified three Swift inputs, zero binary targets and {link}", flush=True)


def simulator_project(checkout, temp):
    # The simulator and iPad are both arm64 but use different Apple ABIs.
    # Change only the SDK selector in an isolated copy of the resolved revision.
    local = temp / "simulator"
    for rel in ("Apps/GarrysPAD", "Sources", "Tools/ReadyURL"):
        shutil.copytree(checkout / rel, local / rel)
    shutil.copyfile(checkout / "Package.swift", local / "Package.swift")
    subprocess.run([sys.executable, "Tools/ReadyURL/manifest.py", "simulator"], check=True, cwd=local)
    assert (local / "Package.swift").read_text() == (checkout / "Package.swift").read_text().replace(
        'let quickPlatform = "iphoneos"', 'let quickPlatform = "iphonesimulator"')
    check_graph(local, "iphonesimulator")
    return local / "Apps/GarrysPAD/GarrysPAD.xcodeproj"


def check_resources(app):
    data = app / "GModCore_GModGameAssets.bundle"
    client = json.loads((data / "GModClientContentManifest.json").read_bytes())
    maps = json.loads((data / "GModGameAssetManifest.json").read_bytes())["assets"]
    assert len(maps) == 6 and len(client["files"]) == 2162
    assert not (data / "ClientContent").exists()
    with zipfile.ZipFile(data / "ClientContent.zip") as packed:
        assert len(packed.namelist()) == len(client["files"])
        for entry in client["files"]:
            path = "garrysmod/" + entry["logicalPath"]
            assert packed.getinfo(path).compress_type == zipfile.ZIP_STORED
            raw = packed.read(path)
            assert len(raw) == entry["byteCount"] and hashlib.sha256(raw).hexdigest() == entry["sha256"], path
    for folder, items in [("Maps", maps)]:
        for entry in items:
            path = entry["logicalPath"]
            if folder == "Maps":
                path = path.split("/", 1)[1]
            if folder == "Maps" and path.endswith(".nav"):
                with zipfile.ZipFile(data / "ReadyNavigation.zip") as nav:
                    raw = nav.read(entry["logicalPath"])
            else:
                raw = (data / path if folder == "Maps" else data / folder / path).read_bytes()
            assert len(raw) == entry["byteCount"]
            assert hashlib.sha256(raw).hexdigest() == entry["sha256"], path
    ui = app / "GModCore_GModApp.bundle"
    assert (ui / "GModFonts.manifest.json").is_file() and (ui / "GarrysPADMark.png").is_file()
    assert any(ui.rglob("*.ttf"))
    assert any((app / "GModCore_GModEngine.bundle/Lua51Tests").rglob("*.lua"))
    print("Verified SwiftPM bundle names, 2162 client resources, six map files, fonts and Lua tests")


def main(sdk):
    rev = os.environ["GITHUB_SHA"]
    temp = Path(os.environ["RUNNER_TEMP"]) / "url-check"
    host = temp / "host"
    project = prepare(host, rev, os.environ.get("PLAYGROUNDS_EXACT_VERSION"))
    packages = temp / "packages"
    derived = temp / "derived"
    args = ["xcodebuild", "-quiet", "-project", str(project), "-scheme", "GarrysPAD",
            "-clonedSourcePackagesDirPath", str(packages), "-derivedDataPath", str(derived)]
    subprocess.run(args + ["-resolvePackageDependencies"], check=True, cwd=host)
    checkout, = [p for p in (packages / "checkouts").iterdir() if p.name.lower() == "gmodcore"]
    assert run("git", "rev-parse", "HEAD", cwd=checkout) == rev
    print("Resolved", URL, rev, flush=True)
    check_graph(checkout, "iphoneos")
    if sdk == "iphonesimulator":
        project = simulator_project(checkout, temp)
        host = project.parent
        args[args.index("-project") + 1] = str(project)
        print("Simulator build uses the resolved sources with the arm64 simulator library", flush=True)
    options = ["LD_GENERATE_MAP_FILE=YES", "ARCHS=arm64", "ONLY_ACTIVE_ARCH=YES", "IPHONEOS_DEPLOYMENT_TARGET=16.0",
               "-disableAutomaticPackageResolution"]
    if sdk == "iphoneos":
        config = "Release"
        options += ["build", "-destination", "generic/platform=iOS", "CODE_SIGNING_ALLOWED=NO",
                    "CODE_SIGNING_REQUIRED=NO"]
    else:
        config = "Debug"
        runtime = run("xcrun", "--sdk", "iphonesimulator", "--show-sdk-version").replace(".", "-")
        groups = json.loads(run("xcrun", "simctl", "list", "devices", "available", "-j"))["devices"]
        udid = next(d["udid"] for rt, ds in groups.items() if rt.endswith("iOS-" + runtime)
                    for d in ds if d["name"].startswith("iPad"))
        subprocess.run(["xcrun", "simctl", "bootstatus", udid, "-b"], check=True)
        options += ["test", "-destination", "platform=iOS Simulator,id=" + udid,
                    "-parallel-testing-enabled", "NO",
                    "-only-testing:GarrysPADUITests/GarrysPADLaunchTests/testRootIsAccessibleAfterLaunch"]
    subprocess.run(args + ["-configuration", config] + options, check=True, cwd=host)
    app = derived / "Build" / "Products" / f"{config}-{sdk}" / "GarrysPAD.app"
    assert run("xcrun", "lipo", "-archs", app / "GarrysPAD") == "arm64"
    check_resources(app)
    # Debug builds can place the actual app in GarrysPAD.debug.dylib.
    # Check live linker symbols in the host map, independent of stripping.
    linked = False
    for path in (derived / "Build/Intermediates.noindex").rglob("*LinkMap*.txt"):
        live = path.read_text(errors="replace").split("# Dead Stripped Symbols:", 1)[0]
        if "GarrysPAD.app/GarrysPAD" not in live or "_GarrysPADQuickRoot" not in live:
            continue
        assert f"/{sdk}/Quick.o" in live, path
        print("Quick entry point and archive verified in", path.name)
        linked = True
    assert not (app.parent / "GModLua.swiftmodule").exists()
    for name in ("GarrysPAD", "GarrysPAD.debug.dylib"):
        if (app / name).exists():
            print(name, (app / name).stat().st_size, "bytes")
            # Some Xcode versions produce a map for the debug stub only.
            if not linked and "_GarrysPADQuickRoot" in run("xcrun", "nm", "-U", app / name):
                print("Quick entry point verified in", name)
                linked = True
    assert linked, "Missing live Quick entry in both host link map and app symbols"
    # Compile the actual default Playgrounds view as a separate client, with
    # no -package-name argument or custom Swift settings from the Xcode host.
    if sdk == "iphoneos":
        for name in EXPECTED:
            assert (app.parent / (name + ".swiftmodule")).exists(), name
        subprocess.run([
            "xcrun", "swiftc", "-typecheck", "-parse-as-library", "-swift-version", "5",
            "-module-name", "AppModule", "-target", "arm64-apple-ios16.0",
            "-sdk", run("xcrun", "--sdk", sdk, "--show-sdk-path"),
            "-I", str(app.parent),
            str(checkout / "Apps/GarrysPADPlayground/ContentView.swift")
        ], check=True)
        print("Playgrounds ContentView type-checked without -package-name")


if __name__ == "__main__":
    main(sys.argv[1])
