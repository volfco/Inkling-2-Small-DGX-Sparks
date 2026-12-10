#!/usr/bin/env python3
"""Score the DEC_STAGES sweep (stages.sh, 2026-12-05).

usage: python3 -I stages_score.py DIR   (DIR holds sweep-<S>.txt and this directory's buckets-0098-x{1,4}.json)

Per cell and variant:
- the median over rounds of each round's median-of-7-trials;
- that median as a ratio to S=3 (production), with the per-round ratio range.
Then a production-weighted change for x1 and x4:
- each (proj, k2, R) bucket's in-production time (calls x mean us, buckets-0098-x*.json) is spread over the bench cells
  that bracket its D (ucount_fit: R=2 12.8, R=3 17.7, R=4 21.6 at x1 / 24.9 at x4, R=5 24.5);
- that weighted time is the bucket's time times the cell's ratio.
R=1 downs run grouped_1, which DEC_STAGES doesn't touch, so they keep their time.
"""
import json, os, re, statistics, sys
from collections import defaultdict

D = sys.argv[1]
HERE = os.path.dirname(os.path.abspath(__file__))
runs = defaultdict(lambda: defaultdict(list))   # (proj, k2, D, R) -> S -> [median of a run]
mins = defaultdict(lambda: defaultdict(list))
for f in sorted(os.listdir(D)):
    m = re.match(r"sweep-(\d+)\.txt$", f)
    if not m:
        continue
    S = int(m[1])
    for line in open(os.path.join(D, f)):
        x = re.match(r"(gate/up|down)\s+(\d+)\s+(\d+)\s+(\d+)\s+\d+\s+\S+\s+\d+\s+([\d.]+)\s+[\d.]+\s+med\s+([\d.]+)\s+trials(.*)$", line.strip())
        if x:
            key = ("gu" if x[1] == "gate/up" else "dn", int(x[2]), int(x[3]), int(x[4]))
            runs[key][S].append(float(x[6]))
            mins[key][S].append(float(x[5]))
variants = sorted({S for v in runs.values() for S in v})
print(f"variants {variants}; rounds per variant: " + ", ".join(f"S{S}:{len(next(iter(runs.values()))[S])}" for S in variants))
ratio = {}
print(f"\n{'cell':14} " + " ".join(f"{'S' + str(S):>16}" for S in variants))
for key in sorted(runs):
    base = statistics.median(runs[key][3])
    row = []
    for S in variants:
        v = runs[key][S]
        r = statistics.median(v) / base
        rr = [a / b for a, b in zip(v, runs[key][3])]
        ratio[(key, S)] = r
        row.append(f"{statistics.median(v):6.1f} {100 * (r - 1):+5.1f}%" + (f"[{100 * (min(rr) - 1):+.0f},{100 * (max(rr) - 1):+.0f}]" if S != 3 else "         "))
    print(f"{key[0]}:{key[1]}:{key[2]}:{key[3]:<6}" + " ".join(f"{c:>16}" for c in row))

# estimator check (item 2): median and mean of trials vs the min dec_insitu reports, at S=3
med_over_min = [statistics.median(runs[k][3]) / statistics.median(mins[k][3]) for k in runs]
print(f"\nS=3: median-of-trials / min-of-trials over cells: mean {100 * (statistics.mean(med_over_min) - 1):+.2f}%, "
      f"range {100 * (min(med_over_min) - 1):+.2f} to {100 * (max(med_over_min) - 1):+.2f}%")

DMODEL = {"x1": {2: 12.8, 3: 17.7, 4: 21.6, 5: 24.5}, "x4": {2: 12.8, 3: 17.7, 4: 24.9, 5: 24.5}}
for case in ("x1", "x4"):
    b = json.load(open(os.path.join(HERE, f"buckets-0098-{case}.json")))
    tot = {S: 0.0 for S in variants}
    base_tot = 0.0
    by_proj = defaultdict(lambda: {S: 0.0 for S in variants})
    for x in b:
        proj = "gu" if x["kernel"].endswith("_si") else "dn"
        k2, R, t = x["k2"], x["R"], x["calls"] * x["mean_us"]
        base_tot += t
        if R == 1 and proj == "gu":
            cells = [((proj, k2, 8, 1), 1.0)]
        elif R == 1 or R > 5:
            cells = []   # grouped_1 or rare R > 5: unchanged
        else:
            d = DMODEL[case][R]
            have = sorted(k[2] for k in runs if k[0] == proj and k[1] == k2 and k[3] == R)
            lo = max([v for v in have if v <= d], default=None)
            hi = min([v for v in have if v >= d], default=None)
            if lo is None or hi is None:
                cells = [((proj, k2, (lo or hi), R), 1.0)] if (lo or hi) else []
            elif lo == hi:
                cells = [((proj, k2, lo, R), 1.0)]
            else:
                w = (d - lo) / (hi - lo)
                cells = [((proj, k2, lo, R), 1 - w), ((proj, k2, hi, R), w)]
        for S in variants:
            f = sum(w * ratio[(c, S)] for c, w in cells) if cells else 1.0
            tot[S] += t * f
            by_proj[proj][S] += t * f
    print(f"\n{case}: production-weighted expert time vs S=3 (all EXL3 grouped-decode calls, {base_tot / 1e3:.0f} ms in the window)")
    for S in variants:
        print(f"  S={S}: {100 * (tot[S] / tot[3] - 1):+.2f}%  (gate/up {100 * (by_proj['gu'][S] / by_proj['gu'][3] - 1):+.2f}%, "
              f"down {100 * (by_proj['dn'][S] / by_proj['dn'][3] - 1):+.2f}%)")
