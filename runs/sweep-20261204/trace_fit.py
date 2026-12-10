#!/usr/bin/env python3
"""Refit the depth rule's verify-cost tables from a TF_INKLING2_VERIFY_TRACE arm (run.sh LOGGREP, 2026-12-04).

usage: python3 -I trace_fit.py ARMDIR

ARMDIR holds trace.log (rank 0's `verify rows= streams= ms=`, `hold streams= depth= ms=` and `dspark hold slot= n= p=...`
lines) and <snapshot>.logpos files (matching-line counts at each /metrics scrape), which split the log by cell:
prose m0..m1, code m0-code..m1-code, count m0-count..m1-count, multi m1-count..m2 (or m1..m2 without PROMPTS).
Prints, per cell: verify ms by rows (lone = 1 stream) with n / median / p10 / p90, the current LONE_COSTS / SHARED_COSTS
next to it, the width histogram, holds by depth, and the draft chances by position. Ends with candidate tables
(medians of lone x1 cells; shared from the multi cell by total rows), monotone-smoothed.
"""
import os, re, statistics as st, sys
from collections import defaultdict

LONE = "1:32.9,2:39.7,3:45.2,4:50.8,5:55.6,6:61.2,7:66.4,8:71.4"
SHARED = "1:32.9,2:41.6,3:47.4,4:53.0,5:57.7,6:62.3,7:66.7,8:67.5,12:79.0,16:90.0,20:103.0,24:116.0,28:129.0,32:142.0"
table = lambda s: {int(k): float(v) for k, v in (x.split(":") for x in s.split(","))}
lone_t, shared_t = table(LONE), table(SHARED)

def pos(d, name):
    p = os.path.join(d, name + ".logpos")
    return int(open(p).read().strip() or 0) if os.path.exists(p) else None

def q(xs, f):
    xs = sorted(xs); return xs[min(len(xs) - 1, int(f * len(xs)))]

def main(d):
    lines = open(os.path.join(d, "trace.log")).read().splitlines()
    cuts = []
    for cell, a, b in [("prose", "m0", "m1"), ("code", "m0-code", "m1-code"), ("count", "m0-count", "m1-count"),
                       ("multi", "m1-count" if os.path.exists(os.path.join(d, "m1-count.logpos")) else "m1", "m2")]:
        pa, pb = pos(d, a), pos(d, b)
        if pa is not None and pb is not None and pb > pa: cuts.append((cell, pa, pb))
    fit_lone, fit_shared = defaultdict(list), defaultdict(list)
    for cell, a, b in cuts:
        ver = defaultdict(list); holds = defaultdict(list); chances = defaultdict(list); nhist = defaultdict(int)
        for l in lines[a:b]:
            if m := re.search(r"verify rows=(\d+) streams=(\d+) ms=([\d.]+)", l):
                r, s, ms = int(m[1]), int(m[2]), float(m[3]); ver[(s, r)].append(ms)
                (fit_lone if s == 1 else fit_shared)[r].append(ms)
            elif m := re.search(r"hold streams=(\d+) depth=(\d+) ms=([\d.]+)", l):
                holds[(int(m[1]), int(m[2]))].append(float(m[3]))
            elif m := re.search(r"dspark hold slot=\d+ n=(\d+) p=(.*)", l):
                n = int(m[1]); nhist[n] += 1
                for i, p in enumerate(m[2].split()): chances[i].append(float(p))
        nv = sum(len(v) for v in ver.values())
        print(f"\n== {cell}: lines {a}..{b}, {nv} verify forwards")
        print("  streams rows    n   median    p10    p90   table")
        for (s, r) in sorted(ver):
            v = ver[(s, r)]; t = (lone_t if s == 1 else shared_t).get(r)
            print(f"  {s:7d} {r:4d} {len(v):4d} {st.median(v):8.2f} {q(v, .1):6.2f} {q(v, .9):6.2f}   {t if t else '-'}")
        if holds:
            print("  holds (streams, depth): n, median ms: " + "; ".join(f"({s},{dp}) {len(v)} {st.median(v):.2f}" for (s, dp), v in sorted(holds.items())))
        if chances:
            print("  draft chances by position (mean / median): " + " ".join(f"d{i + 1} {st.mean(v):.2f}/{st.median(v):.2f}" for i, v in sorted(chances.items())))
            print("  hold n histogram: " + " ".join(f"n={k}:{v}" for k, v in sorted(nhist.items())))
    def smooth(t):  # monotone non-decreasing by rows
        out, hi = {}, 0.0
        for r in sorted(t): hi = max(hi, t[r]); out[r] = round(hi, 1)
        return out
    lone_fit = smooth({r: st.median(v) for r, v in fit_lone.items() if len(v) >= 5})
    shared_fit = smooth({r: st.median(v) for r, v in fit_shared.items() if len(v) >= 5})
    print("\ncandidate LONE_COSTS (rows with >= 5 samples): " + ",".join(f"{r}:{v}" for r, v in lone_fit.items()))
    print("current   LONE_COSTS: " + LONE)
    print("candidate SHARED_COSTS (total rows, >= 5 samples): " + ",".join(f"{r}:{v}" for r, v in shared_fit.items()))
    print("current   SHARED_COSTS: " + SHARED)

if __name__ == "__main__":
    main(sys.argv[1])
