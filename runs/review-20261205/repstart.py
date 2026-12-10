#!/usr/bin/env python3
"""Per request batch (rep) in the multi cell: does a batch start plain, and how long are its plain runs?

    python3 -I repstart.py <arm dir with trace.log, m1*.logpos, m2.logpos> [...]

x4econ.py strings plain runs across reps. This cuts the multi cell's verify lines into batches wherever the stream
count rises back to its peak after falling (a new set of requests), and for each batch at S streams prints: verifies,
verifies with drafts, the plain run before the first drafted verify (the start), and the plain runs after it.
Stdlib only; read-only.
"""
import os
import re
import sys


def main(d):
    a = "m1-count" if os.path.exists(os.path.join(d, "m1-count.logpos")) else "m1"
    p0 = int(open(os.path.join(d, a + ".logpos")).read())
    p1 = int(open(os.path.join(d, "m2.logpos")).read())
    lines = open(os.path.join(d, "trace.log")).read().splitlines()[p0:p1]
    ver = [(int(m[1]), int(m[2])) for l in lines if (m := re.search(r"verify rows=(\d+) streams=(\d+)", l))]
    # batches: split when streams rises after having fallen below the batch's peak
    batches, cur, peak, fell = [], [], 0, False
    for r, s in ver:
        if cur and s > cur[-1][1] and fell and s >= peak:
            batches.append(cur)
            cur, peak, fell = [], 0, False
        if cur and s < peak:
            fell = True
        peak = max(peak, s)
        cur.append((r, s))
    if cur:
        batches.append(cur)
    print(f"## {d}: {len(ver)} verifies, {len(batches)} batches")
    for i, b in enumerate(batches):
        peak = max(s for _, s in b)
        if peak < 2:
            continue
        seq = [r for r, s in b if s == peak]
        runs, cur_run, first = [], 0, None
        for r in seq:
            if r == peak:
                cur_run += 1
            else:
                if first is None:
                    first = cur_run
                elif cur_run:
                    runs.append(cur_run)
                cur_run = 0
        tail = cur_run
        wide = sum(r > peak for r in seq)
        print(f"  batch {i}: x{peak}, {len(seq)} verifies at x{peak}, {wide} with drafts; plain before the first draft: "
              f"{first if first is not None else 'all ' + str(len(seq))}; later plain runs over 20: {[x for x in runs if x > 20]}; "
              f"plain tail to the end of the batch: {tail if first is not None else '-'}")
    print()


if __name__ == "__main__":
    for d in sys.argv[1:]:
        main(d)
