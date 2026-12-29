"""Join the two one-platform XCFrameworks from the Ready rebuild workflow."""
import hashlib
import json
import plistlib
import shutil
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
OUTPUT = ROOT / "Binaries/PADRuntime.xcframework"


def collect(folder, simulator):
    info = plistlib.loads((folder / "Info.plist").read_bytes())
    lib, = info["AvailableLibraries"]
    identifier = "ios-arm64" + ("-simulator" if simulator else "")
    assert lib["LibraryIdentifier"] == identifier
    assert lib["SupportedArchitectures"] == ["arm64"]
    assert lib["SupportedPlatform"] == "ios"
    assert lib.get("SupportedPlatformVariant") == ("simulator" if simulator else None)
    assert lib["HeadersPath"] == "Headers" and lib["LibraryPath"] == "libPADRuntime.a"
    src = folder / identifier
    for name in ("PADRuntime.h", "module.modulemap"):
        header = (src / "Headers" / name).read_bytes()
        assert header == (ROOT / "Tools/PrebuiltPlaygrounds/Headers" / name).read_bytes()
    archive = (src / lib["LibraryPath"]).read_bytes()
    assert archive.startswith(b"!<arch>\n")
    return info, src, hashlib.sha256(archive).hexdigest()


def assemble(device, simulator):
    combined = None
    hashes = {}
    for info, src, sha in [collect(device, False), collect(simulator, True)]:
        if combined is None:
            combined = info
        else:
            assert info["XCFrameworkFormatVersion"] == combined["XCFrameworkFormatVersion"]
            combined["AvailableLibraries"].extend(info["AvailableLibraries"])
        hashes[src.name] = sha
        shutil.copytree(src, OUTPUT / src.name, dirs_exist_ok=True)
    (OUTPUT / "Info.plist").write_bytes(plistlib.dumps(combined, sort_keys=False))
    (Path(__file__).parent / "library-hashes.json").write_bytes((json.dumps(hashes, indent=2) + "\n").encode())
    print(hashes)


if __name__ == "__main__":
    assemble(Path(sys.argv[1]), Path(sys.argv[2]))
