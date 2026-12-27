"""Compare native PADIVP and Swift CSV samples. Units are Source inches and degrees."""
import csv
import math
import struct
import sys
from pathlib import Path

def samples(path):
    rows = {}
    with Path(path).open(encoding="utf-8-sig", newline="") as f:
        for row in csv.DictReader(f):
            # The native IVP allocator prints this diagnostic to stdout.
            if row["case"] == "running out of space: block size 16" and row["step"] is None:
                continue
            key = int(row.pop("case")), int(row.pop("step"))
            # Restore both CSV representations to the original Float32
            # before subtracting. Swift emits the shortest round-trip string.
            values = {k: struct.unpack("<f",struct.pack("<f",float(v)))[0] for k,v in row.items()}
            if key in rows or not all(math.isfinite(v) for v in values.values()):
                raise ValueError(f"{path} duplicate or invalid {key}")
            rows[key] = values
    return rows

def rotation(a, b):
    x = [a["q"+k] for k in "xyzw"]
    y = [b["q"+k] for k in "xyzw"]
    cosine = sum(s*t for s,t in zip(x,y)) / math.hypot(*x) / math.hypot(*y)
    return math.degrees(2.0 * math.acos(min(1.0, abs(cosine))))

def compare(native, swift, cases, ticks, extra):
    a, b = samples(native), samples(swift)
    expected = {(kind, n) for kind in cases for n in range(1, ticks + 1)}
    if set(b) != expected or not expected.issubset(a):
        raise ValueError(f"CSV coverage expected {len(expected)}, got {len(b)}")
    print(f"{swift.name} {len(expected)} comparisons, maximum absolute errors")
    print(f"case   |position|   |velocity|   |spin|   {'   '.join(extra)}")
    mismatches = []
    sleep_steps = []
    for case in cases:
        counts = {k: 0 for k in extra if k in ("contacts", "sleep", "gear", "broken")}
        maxima = [0.0] * (3 + len(extra))
        for n in range(1,ticks + 1):
            first, second = a[case,n], b[case,n]
            diff = [math.hypot(*(first[k+i] - second[k+i] for i in "xyz")) for k in "pvw"]
            diff += [rotation(first,second) if k == "degrees" else abs(first[k] - second[k]) for k in extra]
            maxima = [max(m,v) for m,v in zip(maxima,diff)]
            for k in counts:
                counts[k] += int(first[k] != second[k])
        if "sleep" in counts:
            def first_sleep(table):
                return next((i for i in range(1, ticks+1) if table[case,i]["sleep"]), None)
            start_a, start_b = first_sleep(a), first_sleep(b)
            if start_a is not None or start_b is not None:
                sleep_steps.append(f"  case {case}: {start_a} / {start_b}")
        if counts.get("broken"):
            raise ValueError(f"{swift.name} case {case} differs in break timing or count")
        if any(counts.values()):
            fields = ", ".join(f"{k} {v}/{ticks}" for k,v in counts.items() if v)
            mismatches.append(f"  case {case}: {fields}")
        print(f"{case:4d}", " ".join(f"{v:11.6g}" for v in maxima))

    if sleep_steps:
        print("First sleeping step, native / Swift")
        print(*sleep_steps, sep="\n")
    if mismatches:
        print("Discrete differences, number of steps")
        print(*mismatches, sep="\n")

if __name__ == "__main__":
    path = Path(sys.argv[1])
    compare(path/"reference.csv",path/"swift.csv",[0,1,5,6,7,8,9,10,11],160,["degrees","sleep","contacts"])
    compare(path/"vehicle.csv",path/"car-swift.csv",range(6),290,["Fz","omega","angle","compression","rpm","gear"])
    compare(path/"joint.csv",path/"joint-swift.csv",range(3),40,["degrees"])
    compare(path/"reference.csv",path/"world-swift.csv",[2,3,4,12,13,14,15],160,["degrees","sleep","contacts"])
    compare(path/"pairs.csv",path/"contact-swift.csv",range(6),24,["degrees","sleep","contacts"])
    systems = [10*i+k for i in range(14) for k in range(2 if i < 3 else (4 if i in (11,13) else 3))]
    compare(path/"systems.csv",path/"systems-swift.csv",systems,120,["degrees","sleep","contacts"])
    compare(path/"limits.csv",path/"limits-swift.csv",range(34),60,["degrees","sleep","contacts","broken"])
    coupled = [10*i+k for i,n in enumerate([3,3,3,3,5,3,3,2,2,2,3,2,4,2,2,2,2,2]) for k in range(n)]
    compare(path/"coupled.csv",path/"coupled-swift.csv",coupled,60,["degrees","sleep","contacts"])
    mechanisms = [10*i+k for i in range(22) for k in range(2 if i<19 else (4 if i==21 else 3))]
    compare(path/"mechanisms.csv",path/"mechanisms-swift.csv",mechanisms,60,["degrees","sleep","contacts"])
