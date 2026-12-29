"""Package the three validated 0.2.0 build variants as 0.2.1 build 201.

Run with Python 3.10+ and pass the directory containing the original
Ready, Compact and Unsigned files, then a fresh output directory.
"""
import copy
import hashlib
import plistlib
import stat
import sys
from pathlib import Path
from zipfile import ZipFile

# Pin the reviewed inputs from the two 2bc8971 validation runs.
INPUTS = {
    "Ready.swiftpm.zip": (
        "292e5c8cf051689abb51b4bbc2d0caeae2672a7812e79a9ca143816cff5a3496",
        "Garry's PAD Ready.swiftpm/Package.swift",
    ),
    "Compact.swiftpm.zip": (
        "db2f9079974fca3e6be0e82a5bff6c0ecd67ba7289ed6acdfd927a4b6a206c24",
        "Garry's PAD Local.swiftpm/Package.swift",
    ),
    "Unsigned.ipa": (
        "d02242db2505aaa9ce26e2ccd5f13adb69cea4a430d8447cb2e8789e49fb9de9",
        "Payload/GarrysPAD.app/Info.plist",
    ),
}


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def versioned(name, data):
    if name.endswith("Info.plist"):
        info = plistlib.loads(data)
        if (info["CFBundleShortVersionString"], info["CFBundleVersion"]) != ("0.2.0", "200"):
            raise ValueError("Unexpected app version")
        info.update(CFBundleShortVersionString="0.2.1", CFBundleVersion="201")
        return plistlib.dumps(info, fmt=plistlib.FMT_BINARY, sort_keys=False)
    for original, replacement in [
        (b'displayVersion: "0.2.0"', b'displayVersion: "0.2.1"'),
        (b'bundleVersion: "200"', b'bundleVersion: "201"'),
    ]:
        if data.count(original) != 1:
            raise ValueError(f"Unexpected version fields in {name}")
        data = data.replace(original, replacement)
    return data


def package(src, dest):
    dest.mkdir(parents=True)
    checksums = []
    for suffix, (expected, metadata) in INPUTS.items():
        before = src / ("GarrysPAD-0.2.0-" + suffix)
        if sha(before) != expected:
            raise ValueError(f"Unrecognized input {before.name}")
        after = dest / ("GarrysPAD-0.2.1-" + suffix)
        with ZipFile(before) as old:
            if old.namelist().count(metadata) != 1:
                raise ValueError(metadata)
            updated = versioned(metadata, old.read(metadata))
            with ZipFile(after, "x") as out:
                for entry in old.infolist():
                    payload = updated if entry.filename == metadata else old.read(entry)
                    out.writestr(copy.copy(entry), payload, compresslevel=6)
            with ZipFile(after) as new:
                if old.namelist() != new.namelist() or new.testzip() is not None:
                    raise ValueError(f"Invalid archive {after}")
                for a, b in zip(old.infolist(), new.infolist()):
                    expected_bytes = updated if a.filename == metadata else old.read(a)
                    if a.external_attr != b.external_attr or new.read(b) != expected_bytes:
                        raise ValueError(f"Unexpected change to {a.filename}")
                if suffix.endswith(".ipa"):
                    exe = new.getinfo("Payload/GarrysPAD.app/GarrysPAD")
                    if not (exe.external_attr >> 16) & stat.S_IXUSR:
                        raise ValueError("Missing executable permission")
                print(after.name, len(new.namelist()), "entries verified. Changed only", metadata)
        checksums.append(f"{sha(after)}  {after.name}\n")
    (dest / "SHA256SUMS.txt").write_bytes("".join(checksums).encode())


if __name__ == "__main__":
    package(Path(sys.argv[1]), Path(sys.argv[2]))
