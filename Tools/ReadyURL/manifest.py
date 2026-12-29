"""Keep developer tooling out of the static Swift Playgrounds dependency."""
from pathlib import Path
import sys

MANIFEST = Path(__file__).resolve().parents[2] / "Package.swift"
PUBLIC = "#if os(Windows) || os(Linux) // Developer tools and tests"
DEVELOPER = "#if true // Developer tools and tests"


def update(mode):
    current = MANIFEST.read_bytes()
    text = current.decode("utf8")
    if text.count(PUBLIC) + text.count(DEVELOPER) != 1:
        raise SystemExit("Unexpected Package.swift layout")
    if mode == "check":
        if PUBLIC not in text or "#if true // Loose client resources" in text or any(s in text for s in (
            "Context.", "FileManager", "#filePath", "ProcessInfo", "import Foundation",
            "binaryTarget", "PADRuntime", ".xcframework"
        )):
            raise SystemExit("Restore the static Swift-only public app graph before publishing")
        return
    if mode == "developer":
        text = text.replace(PUBLIC, DEVELOPER)
    elif mode == "public":
        text = text.replace(DEVELOPER, PUBLIC)
    else:
        raise SystemExit("Use check, developer or public")
    loose = "#if os(Windows) || os(Linux) // Loose client resources"
    dev_loose = "#if true // Loose client resources"
    if text.count(loose) + text.count(dev_loose) != 1:
        raise SystemExit("Unexpected client resource configuration")
    if mode == "developer":
        text = text.replace(loose, dev_loose)
    elif mode == "public":
        text = text.replace(dev_loose, loose)
    if text.encode() != current:
        MANIFEST.write_bytes(text.encode())


if __name__ == "__main__":
    update(sys.argv[1])
