"""Switch between the public Quick package and the developer source build."""
from pathlib import Path
import sys

MANIFEST = Path(__file__).resolve().parents[2] / "Package.swift"
PUBLIC = "#if os(Windows) || os(Linux) // Developer tools and tests"
DEVELOPER = "#if true // Developer tools and tests"


PHONE = 'let quickPlatform = "iphoneos"'
SIMULATOR = 'let quickPlatform = "iphonesimulator"'


def update(mode):
    current = MANIFEST.read_bytes()
    text = current.decode("utf8")
    if text.count(PUBLIC) + text.count(DEVELOPER) != 1:
        raise SystemExit("Unexpected Package.swift layout")
    if text.count(PHONE) + text.count(SIMULATOR) != 1:
        raise SystemExit("Unexpected Quick library selection")
    if mode == "check":
        if PHONE not in text or PUBLIC not in text or any(s in text for s in (
            "Context.", "FileManager", "#filePath", "ProcessInfo", "import Foundation",
            "binaryTarget", "PADRuntime", ".xcframework"
        )):
            raise SystemExit("Restore the public Quick package before publishing")
        return
    if mode == "developer":
        text = text.replace(PUBLIC, DEVELOPER)
    elif mode in ("public", "simulator"):
        text = text.replace(DEVELOPER, PUBLIC).replace(SIMULATOR, PHONE)
        if mode == "simulator":
            text = text.replace(PHONE, SIMULATOR)
    else:
        raise SystemExit("Use check, developer, simulator or public")
    if text.encode() != current:
        MANIFEST.write_bytes(text.encode())


if __name__ == "__main__":
    update(sys.argv[1])
