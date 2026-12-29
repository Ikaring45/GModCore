"""Select the source graph in a developer checkout without any host API in Package.swift."""
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[2]
MANIFEST = ROOT / "Package.swift"
READY = "#if os(Windows) || os(Linux) // Full Swift sources"
SOURCE = "#if true // Full Swift sources"


def exclusions(module):
    folder = ROOT / "Sources" / module
    names = sorted(p.name for p in folder.glob("*.swift")
                   if p.name not in ("ReadyRoot.swift", "ReadyResources.swift"))
    if module == "GModGameAssets":
        names += ["Resources/Maps/gm_construct.nav", "Resources/Maps/gm_flatgrass.nav"]
    return "\n".join(f'            "{name}",' for name in names)


def update(mode):
    current = MANIFEST.read_bytes()
    text = current.decode().replace("\r\n", "\n")
    if text.count(READY) + text.count(SOURCE) != 1:
        raise SystemExit("Unknown Package.swift layout")
    if mode in ("ready", "source"):
        text = text.replace(READY, SOURCE) if mode == "source" else text.replace(SOURCE, READY)
    elif mode in ("check", "refresh"):
        for module in ("GModApp", "GModEngine", "GModGameAssets"):
            start = f"// Ready exclusions for {module}\n"
            end = "        ],\n        sources:"
            lead, marker, body = text.partition(start)
            if not marker or end not in body:
                raise SystemExit(f"Missing exclusion list for {module}")
            text = lead + marker + exclusions(module) + "\n" + end + body.split(end, 1)[1]
        if mode == "check":
            if READY not in text or any(s in text for s in (
                "Context.", "FileManager", "#filePath", "ProcessInfo", "import Foundation"
            )):
                raise SystemExit("Keep the public package manifest static for Swift Playgrounds")
            if text != current.decode().replace("\r\n", "\n"):
                raise SystemExit("Run python3 Tools/ReadyURL/manifest.py refresh")
            return
    else:
        raise SystemExit("Use check, refresh, source or ready")
    if b"\r\n" in current:
        text = text.replace("\n", "\r\n")
    if text.encode() != current:
        MANIFEST.write_bytes(text.encode())


if __name__ == "__main__":
    update(sys.argv[1])
