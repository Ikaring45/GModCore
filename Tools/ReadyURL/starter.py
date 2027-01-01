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
VERSION = "0.2.8"
UPPER = "0.3.0"
BUILD = "208"
REPO = Path(__file__).resolve().parents[2]


def sha(data):
    return hashlib.sha256(data).hexdigest()


def create(template, revision, dest):
    if sha(template.read_bytes()) != BASE_HASH or not re.fullmatch("[0-9a-f]{40}", revision):
        raise ValueError("Use the original 0.2.0 Playgrounds ZIP and a full commit ID")
    dest.mkdir(parents=True, exist_ok=True)
    archive = dest / f"GarrysPAD-{VERSION}-Playgrounds.swiftpm.zip"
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
        requirement = f'"{VERSION}"..<"{UPPER}"'.encode()
        manifest = manifest.replace(b'"0.1.79"..<"1.0.0"', requirement)
        manifest = manifest.replace(b'displayVersion: "1.0"', f'displayVersion: "{VERSION}"'.encode())
        manifest = manifest.replace(b'bundleVersion: "1"', f'bundleVersion: "{BUILD}"'.encode())
        assert requirement in manifest and b'product(name: "GModApp"' in manifest
        bounds.update(lowerBound=VERSION, upperBound=UPPER)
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
        code = (REPO / "Apps/GarrysPADPlayground/ContentView.swift").read_text(encoding="utf8")
        for document in ["README.md", "Apps/GarrysPADPlayground/README.md", f"RELEASE_NOTES_{VERSION}.md"]:
            assert f"```swift\n{code.strip()}\n```" in (REPO / document).read_text(encoding="utf8")
        changes = {
            ROOT + "ContentView.swift": code.encode(),
            ROOT + "Package.swift": manifest,
            CACHE: plistlib.dumps(plist, fmt=plistlib.FMT_BINARY, sort_keys=False),
            ROOT + "Package.resolved": (json.dumps(lock, indent=2) + "\n").encode(),
        }
        with ZipFile(archive, "x") as output:
            for entry in src.infolist():
                output.writestr(copy.copy(entry), changes.get(entry.filename, src.read(entry)), compresslevel=6)
        with ZipFile(archive) as check:
            assert check.testzip() is None and check.namelist() == src.namelist()
            assert {n for n in check.namelist() if check.read(n) != src.read(n)} == {
                path for path, raw in changes.items() if src.read(path) != raw
            }
            assert plistlib.loads(check.read(CACHE))["CachedManifest"]["manifestHash"] == hashlib.sha256(manifest).digest()
            content = check.read(ROOT + "ContentView.swift")
            assert b"import GModApp" in content and b"GModMainView()" in content
            view.write_bytes(content)
    artifacts = [archive, view]
    for edition in ("Quick", "Compact"):
        document = dest / f"GarrysPAD-{VERSION}-{edition}.swiftpm.zip"
        if document.exists():
            artifacts.append(document)
    sums = "".join(f"{sha(p.read_bytes())}  {p.name}\n" for p in artifacts)
    (dest / "SHA256SUMS.txt").write_bytes(sums.encode())
    print("Verified starter and ContentView for", revision)
    print(sums)


if __name__ == "__main__":
    create(Path(sys.argv[1]), sys.argv[2], Path(sys.argv[3]))
