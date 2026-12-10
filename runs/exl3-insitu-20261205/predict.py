#!/usr/bin/env python3
"""In-production (traced) vs isolated (dec_insitu) per call, per (kernel, k2, R) bucket and pooled over a capture.
  predict.py BUCKETS.json BENCH.txt --b 4.22 [--fixD R:D ...] [--scale S]
BENCH.txt: dec_insitu output lines (proj k2 D R items kernel sk us GB/s), production config (SK=prod DN1=prod).
D(R) = 8 + b (R - 1) unless --fixD gives it; the bench time at non-integer D is interpolated linearly between the
two nearest measured D at that (proj, k2, R) (or extrapolated from the nearest two). --scale multiplies the bench
times (the nsys/event calibration factor: traced / event-timed for the same launches)."""
import argparse, json, re, statistics as st
from collections import defaultdict
ap = argparse.ArgumentParser(); ap.add_argument("buckets"); ap.add_argument("bench"); ap.add_argument("--b", type=float, required=True)
ap.add_argument("--fixD", nargs="*", default=[]); ap.add_argument("--scale", type=float, default=1.0); ap.add_argument("--maxR", type=int, default=6)
a = ap.parse_args()
fix = {int(x.split(":")[0]): float(x.split(":")[1]) for x in a.fixD}
T = defaultdict(dict)  # (proj, k2, R) -> {D: us}
for l in open(a.bench):
    m = re.match(r"^(gate/up|down)\s+(\d+)\s+(\d+)\s+(\d+)\s+\d+\s+(\S+)\s+(\d+)\s+([\d.]+)", l)
    if m: T[(m[1], int(m[2]), int(m[4]))][int(m[3])] = float(m[7]) * a.scale
def iso(proj, k2, R, D):
    pts = sorted(T.get((proj, k2, R), {}).items())
    if not pts: return None
    if len(pts) == 1: return pts[0][1] if abs(pts[0][0] - D) < 0.5 else None
    lo = max([p for p in pts if p[0] <= D], default=pts[0], key=lambda p: p[0]); hi = min([p for p in pts if p[0] > D], default=pts[-1], key=lambda p: p[0])
    if lo[0] == hi[0]: lo, hi = pts[-2], pts[-1]
    return lo[1] + (hi[1] - lo[1]) * (D - lo[0]) / (hi[0] - lo[0])
B = json.load(open(a.buckets))
print("| kernel | k2 | R | D | calls | in-prod us | isolated us | gap us | gap % |\n| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |")
pool = defaultdict(lambda: [0.0, 0.0, 0])
for b in sorted(B, key=lambda b: (b["kernel"], b["k2"], b["R"])):
    if b["R"] > a.maxR: continue
    R = b["R"]; D = fix.get(R, 8 + a.b * (R - 1)) if R > 1 else 8.0
    proj = "gate/up" if b["kernel"].endswith("_si") else "down"
    t = iso(proj, b["k2"], R, D)
    if t is None: continue
    g = b["mean_us"] - t
    print(f"| {b['kernel']} | {b['k2']} | {R} | {D:.1f} | {b['calls']} | {b['mean_us']:.1f} | {t:.1f} | {g:+.1f} | {100 * g / t:+.1f}% |")
    for key in (proj, "all"):
        pool[key][0] += b["calls"] * b["mean_us"]; pool[key][1] += b["calls"] * t; pool[key][2] += b["calls"]
    key = proj + (" R=1" if R == 1 else " R>=2"); pool[key][0] += b["calls"] * b["mean_us"]; pool[key][1] += b["calls"] * t; pool[key][2] += b["calls"]
print("\n| pool | calls | in-prod ms | isolated ms | gap ms | gap % |\n| --- | ---: | ---: | ---: | ---: | ---: |")
for k, (p, i, n) in sorted(pool.items()):
    print(f"| {k} | {n} | {p / 1e3:.1f} | {i / 1e3:.1f} | {(p - i) / 1e3:+.1f} | {100 * (p - i) / i:+.1f}% |")
