#!/usr/bin/env python3
"""Why does x4 prose stay plain? Score TF_SHARED_PRICE_LOG=1 lines (x4lev group; NEXT.md §1 after round 2).

    python3 -I score_x4lever.py <arm dir> [...]     (trace.log with 'shared price: round' lines, m1/m2 .logpos)

Over the multi cell's window (m1 to m2), the 4-stream rounds only. Per round the log gives rows, ms, the forward's
table ms, the head ms, the learned plain residual, each stream's verified drafts (drafts=) and the next hold depth
for each head stream (depths=; '-' when not a head), plus each stream's acceptance estimate by depth (accept=).
Reports:
  - rounds, trial share, share of rounds with any hold next, rows distribution;
  - per stream transitions: after a round with verified drafts > 0, how often the next depth is 0 (a budget cut:
    the latch candidate) against > 0; after verified drafts == 0, how often a depth > 0 comes next (re-probe);
  - plain stream-rounds by how their run began (cut after a positive grant = the latch, after a zero grant);
  - lengths of each stream's runs of depth 0 (a backoff shows 2, 4, 8, ... spacing; a latch shows long runs);
  - delta = mean(ms - forward - head) over rounds with rows > streams minus mean plain (the learned block cost of
    starting a draft) [model: the price's fixed - plain];
  - mean depth-1 acceptance estimate when the next depth is 0 against > 0.
Plus x4 trace ms a token as score_d1x4.py, when verify lines are in the same trace. Stdlib only.
"""
import collections
import os
import re
import statistics
import sys

PAT = re.compile(r"shared price: round streams=(\d+) sampled=\d trial=(\d) rows=(\d+) ms=([\d.]+) head=([\d.]+) "
                 r"forward=([\d.-]+) plain=([\d.-]+) row=([\d.-]+) drafts=([\d,]+) depths=([\d,-]+) accept=(\S*)")


def window(d):
    p0 = int(open(os.path.join(d, "m1.logpos")).read())
    p1 = int(open(os.path.join(d, "m2.logpos")).read())
    return open(os.path.join(d, "trace.log")).read().splitlines()[p0:p1]


def num(x):
    return None if x == "-" else float(x)


def main():
    for d in sys.argv[1:]:
        R = []
        for l in window(d):
            m = PAT.search(l)
            if m and int(m[1]) == 4:
                acc = [[float(v) for v in s.split("/")] if s != "-" else None for s in m[11].split(",")] if m[11] else []
                R.append({"trial": int(m[2]), "rows": int(m[3]), "ms": float(m[4]), "head": float(m[5]),
                          "fwd": num(m[6]), "plain": num(m[7]), "drafts": [int(x) for x in m[9].split(",")],
                          "depths": [None if x == "-" else int(x) for x in m[10].split(",")], "acc": acc})
        if not R:
            print(f"## {d}: no 4-stream price lines")
            continue
        n = len(R)
        print(f"## {d}: {n} x4 rounds; trial {sum(r['trial'] for r in R) / n:.1%}; "
              f"any hold next {sum(any((x or 0) > 0 for x in r['depths']) for r in R) / n:.1%}")
        rows = collections.Counter(r["rows"] for r in R)
        print("  rows: " + ", ".join(f"{k}: {v / n:.0%}" for k, v in sorted(rows.items()) if v / n >= 0.01))
        cut = kept = reprobe = stay = 0
        runs = collections.Counter()
        acc0, acc1 = [], []
        for s in range(4):
            zr = 0
            for r in R:
                dr, dp = r["drafts"][s], r["depths"][s]
                if dp is None:
                    continue
                if dr > 0:
                    cut += dp == 0
                    kept += dp > 0
                else:
                    reprobe += dp > 0
                    stay += dp == 0
                if dp == 0:
                    zr += 1
                else:
                    if zr:
                        runs[min(zr, 64)] += 1
                    zr = 0
                a = r["acc"][s] if s < len(r["acc"]) else None
                if a:
                    (acc0 if dp == 0 else acc1).append(a[0])
            if zr:
                runs[min(zr, 64)] += 1
        print(f"  after verified drafts > 0: next depth 0 {cut} (cut), > 0 {kept}; "
              f"after none: next depth > 0 {reprobe} (re-probe), 0 {stay}")
        print("  runs of depth 0 (length: count; 64 = 64+): " + ", ".join(f"{k}: {v}" for k, v in sorted(runs.items())))
        # plain runs (next depth 0) by how they began: after verified drafts > 0 (a cut positive grant: the latch
        # 0109 targets) or after none (a zero grant: plain_guard's probe re-prices it)
        cause = collections.defaultdict(list)
        for s in range(4):
            how, n = None, 0
            for k, r in enumerate(R):
                dr, dp = r["drafts"][s], r["depths"][s]
                if dp is None:
                    continue
                if dp == 0:
                    if n == 0:
                        how = "window start" if k == 0 else ("cut after a grant" if dr > 0 else "after a zero grant")
                    n += 1
                else:
                    if n:
                        cause[how].append(n)
                    n = 0
            if n:
                cause[how].append(n)
        tot = sum(sum(v) for v in cause.values()) or 1
        print("  plain stream-rounds by how the run began: " + "; ".join(
            f"{k} {sum(v) / tot:.0%} ({len(v)} runs, longest {max(v)})" for k, v in sorted(cause.items())))
        drafted = [r["ms"] - (r["fwd"] or 0) - r["head"] for r in R if r["rows"] > 4 and r["fwd"] is not None]
        plain = [r["plain"] for r in R if r["plain"] is not None]
        if drafted and plain:
            print(f"  delta (drafted residual - plain) {statistics.mean(drafted) - statistics.mean(plain):+.2f} ms "
                  f"(drafted residual {statistics.mean(drafted):.2f}, plain {statistics.mean(plain):.2f}, n={len(drafted)})")
        if acc0 and acc1:
            print(f"  depth-1 acceptance estimate: next depth 0 {statistics.mean(acc0):.3f} (n={len(acc0)}), "
                  f"> 0 {statistics.mean(acc1):.3f} (n={len(acc1)})")


if __name__ == "__main__":
    main()
