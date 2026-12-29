"""Install the two Quick build artifacts and pin the exact link inputs."""
import hashlib
import json
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[2]
OUTPUT = ROOT / "Sources/GModApp/Quick"
HASHES = Path(__file__).with_name("library-hashes.json")
SDKS = ("iphoneos", "iphonesimulator")


def validate(archive):
    if not archive.startswith(b"!<arch>\n") or b"_GarrysPADQuickRoot" not in archive:
        raise ValueError("Expected a static library built with PAD_QUICK=1")
    return hashlib.sha256(archive).hexdigest()


def install(device, simulator):
    inputs = dict(zip(SDKS, (device.read_bytes(), simulator.read_bytes())))
    hashes = {sdk: validate(data) for sdk, data in inputs.items()}
    if len(set(hashes.values())) != len(SDKS):
        raise ValueError("Device and simulator archives must be different")
    for sdk, data in inputs.items():
        folder = OUTPUT / sdk
        folder.mkdir(parents=True, exist_ok=True)
        # Keep the original archive intact. The .o suffix selects ld's exact
        # name lookup in the build products directory with no extra -L flags.
        (folder / "Quick.o").write_bytes(data)
    HASHES.write_bytes((json.dumps(hashes, indent=2) + "\n").encode())


def check():
    expected = json.loads(HASHES.read_bytes())
    assert set(expected) == set(SDKS) and len(set(expected.values())) == 2
    for sdk in SDKS:
        assert validate((OUTPUT / sdk / "Quick.o").read_bytes()) == expected[sdk], sdk


if __name__ == "__main__":
    if len(sys.argv) == 3:
        install(Path(sys.argv[1]), Path(sys.argv[2]))
    elif len(sys.argv) != 1:
        raise SystemExit("Usage: quick.py [device/libGarrysPAD.a simulator/libGarrysPAD.a]")
    check()
