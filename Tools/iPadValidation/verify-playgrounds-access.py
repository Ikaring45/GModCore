"""Check iPad sources with plain swiftc after building the Xcode host.

SwiftPM and Xcode usually pass -package-name. An iPad Playgrounds build can
omit it, so repeat type checking outside both drivers. Reuse the built modules
and real resource accessors for Bundle.module.
"""
import json
from pathlib import Path
import subprocess
import sys


def main():
    root = Path(__file__).resolve().parents[2]
    build = Path(sys.argv[1]).resolve() / "Build"
    variant = sys.argv[2] if len(sys.argv) > 2 else "Debug"
    products = build / "Products" / f"{variant}-iphoneos"
    generated = list((build / "Intermediates.noindex").rglob("resource_bundle_accessor.swift"))
    sdk = subprocess.check_output(["xcrun", "--sdk", "iphoneos", "--show-sdk-path"], text=True).strip()
    command = [
        "xcrun", "--sdk", "iphoneos", "swiftc", "-typecheck", "-whole-module-optimization",
        "-parse-as-library", "-swift-version", "5", "-target", "arm64-apple-ios16.0",
        "-sdk", sdk, "-I", str(products), "-F", str(products), "-D", "SWIFT_PACKAGE",
    ]
    if variant == "Debug":
        command.extend(["-D", "DEBUG"])
    modules = ("GModLua", "GModGameAssets", "GModEngine", "GModGameSession", "GModMetal", "GModApp")
    # Use the developer build's actual SwiftPM inputs. Recursing into every
    # subdirectory also picks up the mutually exclusive Quick URL entry point.
    package = json.loads(subprocess.check_output(
        ["swift", "package", "describe", "--type", "json"], cwd=root))
    targets = {target["name"]: target for target in package["targets"]}
    for name in modules:
        target = targets[name]
        files = sorted(root / target["path"] / f for f in target["sources"] if f.endswith(".swift"))
        if not files:
            raise SystemExit(f"No Swift sources found for {name}")
        if name in {"GModGameAssets", "GModEngine", "GModApp"}:
            accessors = [p for p in generated if f"{name}.build" in p.parts or f"{name}-t.build" in p.parts]
            if len(accessors) != 1:
                raise SystemExit(f"Missing or ambiguous generated accessor for {name}: {generated}")
            files.extend(accessors)
        print(f"Checking {name} without -package-name ({len(files)} files)", flush=True)
        subprocess.run([*command, "-module-name", name, *files], check=True)


if __name__ == "__main__":
    main()
