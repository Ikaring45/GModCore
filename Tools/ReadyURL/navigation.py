"""Package the two NAV files as stored data so Xcode will never strip them."""
import hashlib
import json
from pathlib import Path
import zipfile

resources = Path(__file__).resolve().parents[2] / "Sources/GModGameAssets/Resources"
records = json.loads((resources / "GModGameAssetManifest.json").read_bytes())["assets"]
files = {}
for item in records:
    path = item["logicalPath"]
    if path.endswith(".nav"):
        data = (resources / "Maps" / Path(path).name).read_bytes()
        assert hashlib.sha256(data).hexdigest() == item["sha256"]
        files[path] = data
assert len(files) == 2
with zipfile.ZipFile(resources / "ReadyNavigation.zip", "w") as archive:
    for path, data in sorted(files.items()):
        entry = zipfile.ZipInfo(path)
        entry.create_system = 3
        entry.external_attr = 0o100644 << 16
        archive.writestr(entry, data, compress_type=zipfile.ZIP_STORED)
