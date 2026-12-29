"""Create the small URL starter from the released iPad document and a pinned revision."""
import copy
import hashlib
import json
import plistlib
import re
import sys
from pathlib import Path
from zipfile import ZipFile

ROOT = "Garry's PAD.swiftpm/"
URL = "https://github.com/Ikaring45/GModCore"
BASE_HASH = "cb1f7f156dece1af2ca30e2cb3fb0ed7ff4b2ba94640cdf42a716a9e4c70091d"
CACHE = ROOT + ".swiftpm/playgrounds/CachedManifest.plist"
VERSION = "0.2.2"
BUILD = "202"


def sha(data):
    return hashlib.sha256(data).hexdigest()


def create(template, revision, dest):
    if sha(template.read_bytes()) != BASE_HASH or not re.fullmatch("[0-9a-f]{40}", revision):
        raise ValueError("Use the original 0.2.0 Playgrounds ZIP and a full commit ID")
    dest.mkdir(parents=True, exist_ok=True)
    archive = dest / "GarrysPAD-0.2.2-Playgrounds.swiftpm.zip"
    view = dest / "ContentView.swift"
    with ZipFile(template) as src:
        manifest = src.read(ROOT + "Package.swift")
        plist = plistlib.loads(src.read(CACHE))
        cache = plist["CachedManifest"]
        assert cache["manifestHash"] == hashlib.sha256(manifest).digest()
        model = json.loads(cache["manifestData"])
        dep = model["dependencies"][0]["sourceControl"][0]
        assert dep["location"]["remote"][0]["urlString"] == URL
        bounds = dep["requirement"]["range"][0]
        settings = model["products"][0]["settings"]
        manifest = manifest.replace(b'"0.1.79"..<"1.0.0"', b'"0.2.2"..<"0.2.3"')
        manifest = manifest.replace(b'displayVersion: "1.0"', b'displayVersion: "0.2.2"')
        manifest = manifest.replace(b'bundleVersion: "1"', b'bundleVersion: "202"')
        assert b'"0.2.2"..<"0.2.3"' in manifest and b'product(name: "GModApp"' in manifest
        bounds.update(lowerBound=VERSION, upperBound="0.2.3")
        for item in settings:
            if "displayVersion" in item:
                item["displayVersion"] = [VERSION]
            if "bundleVersion" in item:
                item["bundleVersion"] = [BUILD]
        cache["manifestHash"] = hashlib.sha256(manifest).digest()
        cache["manifestData"] = json.dumps(model, ensure_ascii=False, separators=(",", ":")).encode()
        lock = json.loads(src.read(ROOT + "Package.resolved"))
        assert lock["pins"][0]["location"] == URL and len(lock["pins"]) == 1
        lock["pins"][0]["state"] = {"revision": revision, "version": VERSION}
        changes = {
            ROOT + "Package.swift": manifest,
            CACHE: plistlib.dumps(plist, fmt=plistlib.FMT_BINARY, sort_keys=False),
            ROOT + "Package.resolved": (json.dumps(lock, indent=2) + "\n").encode(),
        }
        with ZipFile(archive, "x") as output:
            for entry in src.infolist():
                output.writestr(copy.copy(entry), changes.get(entry.filename, src.read(entry)), compresslevel=6)
        with ZipFile(archive) as check:
            assert check.testzip() is None and check.namelist() == src.namelist()
            assert {n for n in check.namelist() if check.read(n) != src.read(n)} == set(changes)
            assert plistlib.loads(check.read(CACHE))["CachedManifest"]["manifestHash"] == hashlib.sha256(manifest).digest()
            content = check.read(ROOT + "ContentView.swift")
            assert b"import GModApp" in content and b"GModMainView()" in content
            view.write_bytes(content)
    sums = "".join(f"{sha(p.read_bytes())}  {p.name}\n" for p in (archive, view))
    (dest / "SHA256SUMS.txt").write_bytes(sums.encode())
    print("Verified starter and ContentView for", revision)
    print(sums)


if __name__ == "__main__":
    create(Path(sys.argv[1]), sys.argv[2], Path(sys.argv[3]))
