"""Pack read-only client resources in the format used by the built-in ZIP reader."""
from pathlib import Path
from io import BytesIO
import hashlib
import json
import zipfile

ROOT = Path(__file__).resolve().parents[2]
ASSETS = ROOT / "Sources/GModGameAssets/Resources"
PACK = ASSETS / "ClientContent.zip"


def package():
    manifest = json.loads((ASSETS / "GModClientContentManifest.json").read_bytes())
    raw = BytesIO()
    names = set()
    with zipfile.ZipFile(raw, "w") as z:
        for item in sorted(manifest["files"], key=lambda f: f["logicalPath"]):
            name = item["logicalPath"]
            assert name.lower() not in names and not name.startswith("/") and ".." not in name.split("/")
            names.add(name.lower())
            data = (ASSETS / "ClientContent" / name).read_bytes()
            assert len(data) == item["byteCount"] and hashlib.sha256(data).hexdigest() == item["sha256"], name
            info = zipfile.ZipInfo("garrysmod/" + name)
            info.create_system = 3
            info.external_attr = 0o100644 << 16
            z.writestr(info, data, compress_type=zipfile.ZIP_STORED)
    assert len(names) == manifest["fileCount"] == 2162
    return raw.getvalue()


if __name__ == "__main__":
    import sys
    data = package()
    if sys.argv[1:] == ["--write"]:
        PACK.write_bytes(data)
    assert PACK.read_bytes() == data, "Regenerate ClientContent.zip with --write"
    print("Verified all client content", len(data), hashlib.sha256(data).hexdigest())
