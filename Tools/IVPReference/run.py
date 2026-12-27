"""Regenerate native and Swift IVP samples on Windows and report the differences."""
import argparse
from pathlib import Path
import os
import shutil
import subprocess as sp
import sys

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("native", type=Path, help="Checkout with Sources/PADIVP and Tools/SourcePort")
    parser.add_argument("output", type=Path, help="Dedicated build and CSV directory")
    parser.add_argument("--jobs", type=int, default=6)
    parser.add_argument('--swift-scratch', type=Path, help='Use a dedicated existing SwiftPM scratch directory')
    args = parser.parse_args()
    tools = Path(__file__).resolve().parent
    root = tools.parents[1]
    native = args.native.resolve()
    results = args.output.resolve()
    results.mkdir(exist_ok=True, parents=True)
    source = native / "Sources/PADIVP"
    check = native / "Tools/SourcePort/check_ivp_windows.py"
    if not check.is_file() or not (source / "include/PADIVP.h").is_file():
        parser.error("Missing native PADIVP reference checkout")
    sp.run([sys.executable, check, results, "--jobs", str(args.jobs)], check=True)
    objects = results / "win-ivp"
    units = sorted((source / "Generated").glob("*.cpp"))
    files = [objects / (unit.stem + ".obj") for unit in units]
    files += [objects / "World.obj", objects / "SourceRuntime.obj"]
    for name in ("reference","vehicle","joint","pairs","systems"):
        exe = results / (name + ".exe")
        sp.run(["clang++.exe","-O2","-std=c++14","-fuse-ld=lld","-I"+str(source/"include"),
                tools / (name+".cpp"), *files, "-o", exe], check=True)
        with (results / (name+".csv")).open("wb") as output:
            sp.run([exe], stdout=output, check=True)
    env = dict(os.environ)
    for variable, name in (("IVP_SWIFT_CSV","swift"),("IVP_VEHICLE_CSV","car-swift"),
                           ("IVP_JOINT_CSV","joint-swift"),("IVP_WORLD_CSV","world-swift"),
                           ("IVP_CONTACT_CSV","contact-swift"),("IVP_SYSTEMS_CSV","systems-swift")):
        env[variable] = str(results / (name+".csv"))
    swift_test = shutil.which("swift-test")
    if not swift_test:
        parser.error("Swift toolchain not found")
    sp.run([str(Path(swift_test).resolve()),"--package-path",root,"--scratch-path",args.swift_scratch or results/"swift-build", "-Xswiftc","-gnone",
            "--jobs",str(args.jobs),"--filter","SourceSwiftIVPTests.testNative"], env=env, check=True)
    sp.run([sys.executable,tools/"compare.py",results],check=True)

if __name__ == "__main__":
    main()
