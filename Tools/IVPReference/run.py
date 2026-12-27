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
    for name in ("reference","vehicle","joint","pairs","systems","limits","coupled","mechanisms"):
        exe = results / (name + ".exe")
        inputs = files
        includes = [source/"include"]
        if name in ("limits","coupled","mechanisms"):
            # These drivers include World.cpp to use native Havana joints
            # and callbacks without changing the public reference API.
            included = {"World.obj"}
            if name == "mechanisms":
                included.add("pulley_constraint.obj")
            inputs = [f for f in files if f.name not in included]
            includes += [source, native/"Sources/PADSourceRuntime/include"]
            includes += [source/"Private"/d for d in (
                "ivp_physics","ivp_collision","ivp_compact_builder","ivp_intern","ivp_surface_manager",
                "ivp_controller","ivp_utility","havana","havana/havok","havana/havok/hk_base","havana/havok/hk_math")]
        sp.run(["clang++.exe","-O2","-std=c++14","-fuse-ld=lld","-fno-strict-aliasing",
                *("-I"+str(d) for d in includes), tools / (name+".cpp"), *inputs, "-o", exe], check=True)
        with (results / (name+".csv")).open("wb") as output:
            sp.run([exe], stdout=output, check=True)
    env = dict(os.environ)
    for variable, name in (("IVP_SWIFT_CSV","swift"),("IVP_VEHICLE_CSV","car-swift"),
                           ("IVP_JOINT_CSV","joint-swift"),("IVP_WORLD_CSV","world-swift"),
                           ("IVP_CONTACT_CSV","contact-swift"),("IVP_SYSTEMS_CSV","systems-swift"),
                           ("IVP_LIMITS_CSV","limits-swift"),("IVP_COUPLED_CSV","coupled-swift"),
                           ("IVP_MECHANISMS_CSV","mechanisms-swift")):
        env[variable] = str(results / (name+".csv"))
    swift_test = shutil.which("swift-test")
    if not swift_test:
        parser.error("Swift toolchain not found")
    sp.run([str(Path(swift_test).resolve()),"--package-path",root,"--scratch-path",args.swift_scratch or results/"swift-build", "-Xswiftc","-gnone",
            "--jobs",str(args.jobs),"--filter","SourceSwiftIVPTests.testNative"], env=env, check=True)
    sp.run([sys.executable,tools/"compare.py",results],check=True)

if __name__ == "__main__":
    main()
