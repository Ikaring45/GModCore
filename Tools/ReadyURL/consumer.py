"""Check the public Git URL from an isolated Xcode project on Apple runners."""
import hashlib
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
import zipfile
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
URL = "https://github.com/Ikaring45/GModCore"
LIB_HASHES = json.loads(Path(__file__).with_name("library-hashes.json").read_bytes())
EXPECTED = {
    "GModGameAssets": ["ReadyResources.swift"],
    "GModEngine": ["ReadyResources.swift"],
    "GModApp": ["ReadyRoot.swift"],
    "PADRuntime": [],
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
    binary = checkout / "Binaries/PADRuntime.xcframework"
    info = plistlib.loads((binary / "Info.plist").read_bytes())
    assert set(LIB_HASHES) == {"ios-arm64", "ios-arm64-simulator"}
    assert {lib["LibraryIdentifier"] for lib in info["AvailableLibraries"]} == set(LIB_HASHES)
    for lib in info["AvailableLibraries"]:
        assert lib["SupportedPlatform"] == "ios"
        assert lib["SupportedArchitectures"] == ["arm64"]
        library = binary / lib["LibraryIdentifier"] / lib["LibraryPath"]
        assert hashlib.sha256(library.read_bytes()).hexdigest() == LIB_HASHES[lib["LibraryIdentifier"]]
        assert (library.parent / "Headers/module.modulemap").is_file()
    variant = "simulator" if sdk == "iphonesimulator" else None
    assert any(lib.get("SupportedPlatformVariant") == variant for lib in info["AvailableLibraries"])
    graph = json.loads(run("swift", "package", "describe", "--type", "json", cwd=checkout))
    assert not graph["dependencies"]
    assert [(p["name"], p["targets"]) for p in graph["products"]] == [("GModApp", ["GModApp"])]
    files = {t["name"]: t.get("sources", []) for t in graph["targets"]}
    assert files == EXPECTED, files
    print("URL target sources", files, flush=True)


def check_resources(app):
    data = app / "GModCore_GModGameAssets.bundle"
    client = json.loads((data / "GModClientContentManifest.json").read_bytes())
    maps = json.loads((data / "GModGameAssetManifest.json").read_bytes())["assets"]
    assert len(maps) == 6 and len(client["files"]) == 2162
    for folder, items in [("ClientContent", client["files"]), ("Maps", maps)]:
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
    project = prepare(host, rev, os.environ.get("READY_EXACT_VERSION"))
    packages = temp / "packages"
    derived = temp / "derived"
    args = ["xcodebuild", "-project", str(project), "-scheme", "GarrysPAD",
            "-clonedSourcePackagesDirPath", str(packages), "-derivedDataPath", str(derived)]
    subprocess.run(args + ["-resolvePackageDependencies"], check=True, cwd=host)
    checkout, = [p for p in (packages / "checkouts").iterdir() if p.name.lower() == "gmodcore"]
    assert run("git", "rev-parse", "HEAD", cwd=checkout) == rev
    print("Resolved", URL, rev, flush=True)
    check_graph(checkout, sdk)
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
        # Xcode has already staged PADRuntime under Products/include.
        assert (app.parent / "include/module.modulemap").is_file()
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
