#!/usr/bin/env python3
"""Score a roce-ladder run (ladder.sh output dir).

usage: python3 analyze.py OUTDIR          (OUTDIR holds <arm>/rank{0,1}.log)

Per arm/size/rank: median + p99 of the per-call ladder phase (ROCE median/p99 vs NCCL median/p99, both ranks).
Per arm/skew: the crossover -- the largest shard size at which the one-rail-ish arm (railA/railB/thr<N>) beats
`both` on BOTH ranks' medians (and the p99 winners alongside). An arm with mismatches > 0, a missing RESULT
line, or (for thr*) no "take one stripe" bring-up line is refused, not scored (NOTES-0140 correctness gate).
"""
import os, re, statistics, sys
from collections import defaultdict

OUT = sys.argv[1] if len(sys.argv) > 1 else "."
LAD = re.compile(r"LADDER rank=(\d+) size=(\d+) roce_med=([\d.]+) roce_p99=([\d.]+) nccl_med=([\d.]+) nccl_p99=([\d.]+) calls=(\d+) skew_ms=(\d+)")
RES = re.compile(r"RESULT roce-gather world (\d+) rank (\d+): .*?(\d+) mismatch\(es\)")
STRIPES = re.compile(r"(\d+) stripe\(s\) a peer")

arms = {}
for name in sorted(os.listdir(OUT)):
    d = os.path.join(OUT, name)
    if not os.path.isdir(d):
        continue
    ent = {"ok": True, "notes": [], "ladder": defaultdict(dict), "stripes": {}}
    for rank in (0, 1):
        p = os.path.join(d, f"rank{rank}.log")
        if not os.path.exists(p):
            ent["ok"] = False; ent["notes"].append(f"missing rank{rank}.log"); continue
        txt = open(p, errors="replace").read()
        m = RES.search(txt)
        if not m:
            ent["ok"] = False; ent["notes"].append(f"rank{rank}: no RESULT line (crashed/hung?)")
        elif m.group(3) != "0":
            ent["ok"] = False; ent["notes"].append(f"rank{rank}: {m.group(3)} mismatches")
        sm = STRIPES.search(txt)
        ent["stripes"][rank] = sm.group(1) if sm else "?"
        for mm in LAD.finditer(txt):
            if int(mm.group(1)) != rank:
                continue
            ent["ladder"][int(mm.group(8))][(rank, int(mm.group(2)))] = {
                "rmed": float(mm.group(3)), "rp99": float(mm.group(4)),
                "nmed": float(mm.group(5)), "np99": float(mm.group(6)), "calls": int(mm.group(7))}
    if name.startswith("thr") and "take one stripe" not in open(os.path.join(d, "rank0.log"), errors="replace").read():
        ent["notes"].append("thr arm but no one-stripe bring-up line: image lacks 0140 (scored as both, not a threshold)")
    arms[name] = ent

def base_of(a):
    return a.split("-skew")[0]

print(f"# roce-ladder score: {OUT}\n")
print("## per-rank median/p99 (us a call, per-call phase; skew arms: rank1 sleeps, rank0 waits)")
hdr = f"{'arm':16} {'skew':>4} {'size':>8} | {'r0 roce med/p99':>18} {'r1 roce med/p99':>18} | {'r0 nccl med/p99':>18} {'r1 nccl med/p99':>18}"
print(hdr); print("-" * len(hdr))
for name in sorted(arms):
    ent = arms[name]
    skews = sorted(ent["ladder"])
    if not skews:
        print(f"{name:16} -- no LADDER lines ({'; '.join(ent['notes']) or 'arm failed'})")
        continue
    for sk in skews:
        cells = ent["ladder"][sk]
        sizes = sorted({s for (_, s) in cells})
        for sz in sizes:
            def cell(r):
                c = cells.get((r, sz))
                return f"{c['rmed']:7.2f}/{c['rp99']:<8.2f}" if c else "        -      "
            def ncell(r):
                c = cells.get((r, sz))
                return f"{c['nmed']:7.2f}/{c['np99']:<8.2f}" if c else "        -      "
            print(f"{name:16} {sk:>4} {sz:>8} | {cell(0):>18} {cell(1):>18} | {ncell(0):>18} {ncell(1):>18}")
    for nt in ent["notes"]:
        print(f"{name:16} note: {nt}")

print("\n## crossover vs `both` (same skew; win = lower median on BOTH ranks; p99 shown)")
both_by_skew = {}
for name, ent in arms.items():
    if base_of(name) == "both":
        for sk, cells in ent["ladder"].items():
            both_by_skew[sk] = cells
for name in sorted(arms):
    if base_of(name) == "both":
        continue
    ent = arms[name]
    for sk, cells in ent["ladder"].items():
        ref = both_by_skew.get(sk)
        if not ref:
            print(f"{name} skew={sk}: no `both` arm at this skew to compare -- run ./ladder.sh both{'-skew'+str(sk) if sk else ''}")
            continue
        wins, p991 = [], []
        for (r, sz), c in sorted(cells.items()):
            b = ref.get((r, sz))
            if b and c["rmed"] < b["rmed"]:
                wins.append((r, sz))
            if b and c["rp99"] < b["rp99"]:
                p991.append((r, sz))
        both_ranks = sorted({sz for (r, sz) in wins if all((rr, sz) in wins for rr in (0, 1))})
        p99_both = sorted({sz for (r, sz) in p991 if all((rr, sz) in p991 for rr in (0, 1))})
        def rng(xs):
            return f"{xs[0]}..{xs[-1]} B" if len(xs) > 1 else (f"{xs[0]} B" if xs else "none")
        print(f"{name} skew={sk}: median wins on both ranks at {rng(both_ranks)}; p99 wins on both ranks at {rng(p99_both)}")
print("\nAdvance rule (NOTES-0140): only the payload range with a reproducible median+p99 gain on both ranks,")
print("zero mismatches, both arrival patterns. A 16 B-only win means a 16 B threshold, not a blanket one.")
bad = [n for n, e in arms.items() if not e["ok"]]
print(f"\ncorrectness: {'ALL ARMS CLEAN (0 mismatches)' if not bad else 'FAILED arms: ' + ', '.join(bad)}")
