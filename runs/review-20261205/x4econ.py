#!/usr/bin/env python3
"""What x2/x4 drafting costs and what it would have to accept to pay, from VERIFY_TRACE logs (read-only).

    python3 -I x4econ.py <arm dir with trace.log, m1-count.logpos or m1.logpos, m2.logpos> [...]

Multi cell only (the trace lines between the m1* and m2 snapshots). Per stream count S in {2, 4}:
  - shared verify forwards by total rows: count and median ms;
  - holds by (streams held, depth): count and median ms, and the d1 chance the drafter reported for each held slot;
  - per verify with drafts: how many extra rows it carried;
  - break-even: the acceptance p1 at which "every stream drafts one token" (rows 2S) matches plain (rows S) in
    tokens per ms, p1* = (verify[2S] + hold) / verify[S] - 1 (per stream), using the medians above;
  - runs of consecutive plain shared verifies (the "stays plain" stretches).
Stdlib only.
"""
import os
import re
import statistics
import sys
from collections import Counter, defaultdict


def med(v):
    return statistics.median(v) if v else float("nan")


def main(d):
    a = "m1-count" if os.path.exists(os.path.join(d, "m1-count.logpos")) else "m1"
    p0 = int(open(os.path.join(d, a + ".logpos")).read())
    p1 = int(open(os.path.join(d, "m2.logpos")).read())
    lines = open(os.path.join(d, "trace.log")).read().splitlines()[p0:p1]
    ver = defaultdict(lambda: defaultdict(list))      # streams -> rows -> [ms]
    holds = defaultdict(list)                         # (held streams, depth) -> [ms]
    p_first = defaultdict(list)                       # held streams -> [d1 chance per slot]
    seq = defaultdict(list)                           # streams -> [rows] in order
    hold_before = defaultdict(list)                   # streams of the next verify -> [(held, depth, ms)]
    pending = None
    last_hold_n = 0
    for l in lines:
        if m := re.search(r"hold streams=(\d+) depth=(\d+) ms=([\d.]+)", l):
            pending = (int(m[1]), int(m[2]), float(m[3]))
            holds[(pending[0], pending[1])].append(pending[2])
            last_hold_n = pending[0]
        elif m := re.search(r"dspark hold slot=(\d+) n=(\d+) p=([\d. ]+)", l):
            ps = [float(x) for x in m[3].split()]
            if ps:
                p_first[last_hold_n].append(ps[0])
        elif m := re.search(r"verify rows=(\d+) streams=(\d+) ms=([\d.]+)", l):
            r, s, ms = int(m[1]), int(m[2]), float(m[3])
            ver[s][r].append(ms)
            seq[s].append(r)
            if pending:
                hold_before[s].append(pending)
            pending = None
    print(f"## {d}: {len(lines)} trace lines in the multi cell")
    for s in sorted(ver):
        if s < 2:
            continue
        tot = sum(len(v) for v in ver[s].values())
        wide = sum(len(v) for r, v in ver[s].items() if r > s)
        print(f"### x{s}: {tot} shared verifies, {wide} with drafts ({100 * wide / tot:.1f}%)")
        print("rows: n, median ms -> " + "; ".join(f"{r}: {len(v)}, {med(v):.1f}" for r, v in sorted(ver[s].items())))
        hb = hold_before[s]
        if hb:
            c = Counter((h, dep) for h, dep, _ in hb)
            print("holds before an x%d verify (held streams, depth): n, median ms -> " % s + "; ".join(
                f"({h},{dep}): {n}, {med([ms for hh, dd, ms in hb if (hh, dd) == (h, dep)]):.1f}" for (h, dep), n in sorted(c.items())))
            print(f"held streams per hold: {dict(sorted(Counter(h for h, _, _ in hb).items()))}")
        plain = med(ver[s].get(s, []))
        # runs of plain verifies
        runs, cur = [], 0
        for r in seq[s]:
            if r == s:
                cur += 1
            else:
                if cur:
                    runs.append(cur)
                cur = 0
        if cur:
            runs.append(cur)
        if runs:
            print(f"plain runs: {len(runs)} runs, median {med(runs):.0f}, max {max(runs)}, top5 {sorted(runs)[-5:]}")
        for rows in (s + 1, s + 2, 2 * s, 3 * s):
            v = ver[s].get(rows)
            if not v or not plain == plain:
                continue
            hm = med([ms for h, dep, ms in hb]) if hb else 5.0
            extra = rows - s
            # tokens: S + extra * p (treating each extra row as an independent d1 draft)
            be = ((med(v) + hm) / plain - 1) * s / extra
            print(f"  rows {rows} (n={len(v)}): verify {med(v):.1f} + hold {hm:.1f} vs plain {plain:.1f} -> break-even "
                  f"acceptance per extra row {be:.2f}")
    for h in sorted(p_first):
        v = p_first[h]
        print(f"reported d1 chance of held slots when {h} stream(s) held: n {len(v)}, median {med(v):.2f}, "
              f"share >= 0.5: {100 * sum(x >= .5 for x in v) / len(v):.0f}%")
    print()


if __name__ == "__main__":
    for d in sys.argv[1:]:
        main(d)
