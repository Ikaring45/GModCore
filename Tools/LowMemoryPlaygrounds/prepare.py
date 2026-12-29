"""Change the build schedule only. Leave the shipped app code and data intact."""
from pathlib import Path
import copy
import hashlib
import json
import sys
from zipfile import ZipFile

SOURCE_HASH = "4a3dce20d0e246260ff77fbc0fbd366335174792890f3f0c5775ce2a71f70012"
ROOT = "Garry's PAD Local.swiftpm/"
MANIFEST = ROOT + "Package.swift"
MODULES = ["GModGameAssets", "GModLua", "GModEngine", "GModGameSession", "GModMetal", "GModApp"]


def settings(text, profile):
    text = text.replace('name: "GModLua",\n            path:',
                        'name: "GModLua",\n            dependencies: ["GModGameAssets"],\n            path:')
    text = text.replace('name: "GModMetal",\n            dependencies: [\n                "GModEngine"',
                        'name: "GModMetal",\n            dependencies: [\n                "GModGameSession",\n                "GModEngine"')
    for name in MODULES:
        start = text.index(f'        .target(\n            name: "{name}",')
        end = text.index('\n        )', start)
        target = text[start:end]
        flags = ["-j1", "-Xfrontend", "-gnone"]
        batch = ["-enable-batch-mode", "-driver-batch-count", "1"]
        if profile == "Compact":
            flags[1:1] = batch
        elif name != "GModEngine":
            flags.extend(batch)
        line = "            swiftSettings: [.unsafeFlags(" + json.dumps(flags) + ")]"
        key = "            linkerSettings:"
        if key in target:
            target = target.replace(key, line + ",\n" + key)
        else:
            target += ",\n" + line
        text = text[:start] + target + text[end:]
    assert text.count(".unsafeFlags(") == len(MODULES)
    return text


def make(source, dest, profile):
    folder = dest / profile
    archive = dest / f"GarrysPAD-0.2.0-{profile}.swiftpm.zip"
    with ZipFile(archive, "x") as z:
        for entry in source.infolist():
            data = source.read(entry)
            if entry.filename == MANIFEST:
                data = settings(data.decode(), profile).encode()
            z.writestr(copy.copy(entry), data, compresslevel=6)
    with ZipFile(archive) as z:
        assert z.testzip() is None and z.namelist() == source.namelist()
        assert [n for n in z.namelist() if source.read(n) != z.read(n)] == [MANIFEST]
        z.extractall(folder)
    (folder / ROOT).rename(folder / "app")
    manifest = folder / "app/Package.swift"
    text = manifest.read_text(encoding="utf-8")
    (folder / "apple-manifest.swift").write_bytes(manifest.read_bytes())
    # CLI SwiftPM does not expose the AppleProductTypes Playgrounds application.
    # The verification copy retains all of the actual target definitions.
    text = text.replace("import AppleProductTypes", "")
    text = (text[:text.index("    products: [")] +
            '    products: [.executable(name:"GarrysPAD",targets:["AppModule"])],\n' +
            text[text.index("    targets: [\n        .executableTarget("):])
    manifest.write_bytes(text.encode())
    print(hashlib.sha256(archive.read_bytes()).hexdigest(), archive.name)


if __name__ == "__main__":
    src, dest = map(Path, sys.argv[1:])
    if hashlib.sha256(src.read_bytes()).hexdigest() != SOURCE_HASH:
        raise ValueError("Expected the unmodified 0.2.0 Sources archive")
    dest.mkdir()
    with ZipFile(src) as source:
        for profile in ["Compact", "Balanced"]:
            make(source, dest, profile)
