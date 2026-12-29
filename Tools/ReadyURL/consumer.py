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
EXPECTED = {
    "GModGameAssets": [],
    "GModLua": ["GModGameAssets"],
    "GModEngine": ["GModLua"],
    "GModGameSession": ["GModEngine", "GModGameAssets", "GModLua"],
    "GModMetal": ["GModGameSession", "GModEngine"],
    "GModApp": ["GModEngine", "GModLua", "GModMetal", "GModGameAssets", "GModGameSession"],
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


def check_graph(checkout):
    graph = json.loads(run("swift", "package", "describe", "--type", "json", cwd=checkout))
    manifest = json.loads(run("swift", "package", "dump-package", cwd=checkout))
    check_apple_targets(checkout, graph, manifest)


def check_apple_targets(checkout, graph, manifest):
    assert not graph["dependencies"]
    assert [(p["name"], p["targets"]) for p in graph["products"]] == [("GModApp", ["GModApp"])]
    assert {t["name"] for t in manifest["targets"]} == set(EXPECTED)
    assert all(t["type"] == "regular" for t in manifest["targets"])
    for forbidden in ("unsafeFlags", "PADRuntime", "binaryTarget", ".xcframework"):
        assert forbidden not in json.dumps(manifest), forbidden
    targets = {t["name"]: t for t in graph["targets"]}
    assert set(targets) == set(EXPECTED)
    count = 0
    for name, deps in EXPECTED.items():
        target = targets[name]
        assert target["module_type"] == "SwiftTarget", name
        assert sorted(target.get("target_dependencies", [])) == sorted(deps), name
        files = sorted(target["sources"])
        assert files and all(f.endswith(".swift") for f in files)
        assert all(f not in ("ReadyRoot.swift", "ReadyResources.swift") for f in files)
        assert files == sorted(p.name for p in (checkout / "Sources" / name).glob("*.swift")), name
        count += len(files)
    assert "GModMainView.swift" in targets["GModApp"]["sources"]
    assert not (checkout / "Binaries/PADRuntime.xcframework").exists()
    print(f"Verified {len(targets)} Swift-only libraries and {count} source files with no external targets", flush=True)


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
    check_graph(checkout)
    options = ["ARCHS=arm64", "ONLY_ACTIVE_ARCH=YES", "IPHONEOS_DEPLOYMENT_TARGET=16.0",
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
