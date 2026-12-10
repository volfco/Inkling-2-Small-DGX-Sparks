#!/usr/bin/env python3
"""DSpark drafter kernels in an nsys sqlite export: shapes, durations and place in the round.

    python3 -I drafter.py <capture.sqlite> [name-substring ...]

Answers "why is tf_ink2s_q4_tc_m1 131 us a call at x1 and 21 us at x4": groups every launch of the named kernels
(default: all tf_ink2s_*) by (grid, block, dynamic smem) and prints count, mean, p10/p50/p90 per shape. Then splits
the timeline into rounds at each tf_ink2_q8_tc_top1_cap (the LM head, one a round) and prints, per round, the drafter
span (first drafter kernel start to last drafter kernel end), the summed drafter kernel time and the m1 calls by
shape, as distributions. Stdlib only; read-only.
"""
import sqlite3
import statistics
import sys
from collections import Counter, defaultdict


def q(xs, p):
    xs = sorted(xs)
    return xs[min(len(xs) - 1, int(p * len(xs)))]


def main():
    path = sys.argv[1]
    pats = sys.argv[2:] or ["tf_ink2s_", "tf_ink2tc_"]
    db = sqlite3.connect(f"file:{path}?mode=ro", uri=True)
    rows = db.execute(
        "select k.start, k.end, s.value, k.gridX, k.gridY, k.gridZ, k.blockX, k.blockY, k.dynamicSharedMemory, "
        "k.staticSharedMemory, k.streamId, k.registersPerThread from CUPTI_ACTIVITY_KIND_KERNEL k "
        "join StringIds s on s.id = k.shortName where k.deviceId = 0 order by k.start").fetchall()
    heads = [r[0] for r in rows if r[2] == "tf_ink2_q8_tc_top1_cap"]
    print(f"# {path}: {len(rows)} kernels, {len(heads)} head launches (rounds)")
    shapes = defaultdict(list)
    for r in rows:
        if any(p in r[2] for p in pats):
            shapes[(r[2], r[3], r[4], r[5], r[6], r[7], r[8], r[9])].append((r[1] - r[0]) / 1000)
    print("| kernel | grid | block | dyn smem | static smem | launches | per round | mean us | p10 | p50 | p90 | total ms/round |")
    print("| --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |")
    n = max(1, len(heads))
    for k in sorted(shapes, key=lambda k: -sum(shapes[k])):
        d = shapes[k]
        if sum(d) / n < 5:
            continue
        print(f"| {k[0]} | {k[1]}x{k[2]}x{k[3]} | {k[4]}x{k[5]} | {k[6]} | {k[7]} | {len(d)} | {len(d) / n:.2f} | "
              f"{statistics.fmean(d):.1f} | {q(d, .1):.1f} | {q(d, .5):.1f} | {q(d, .9):.1f} | {sum(d) / n / 1000:.3f} |")
    # per round: drafter span, kernel time, m1 calls; a round = [head_i, head_{i+1})
    spans, ktimes, m1calls, m1big, streams = [], [], Counter(), [], Counter()
    hi = 0
    cur = None   # [first start, last end, kernel us, m1 calls, big m1 calls]
    per_round = []
    for r in rows:
        while hi < len(heads) and r[0] >= heads[hi]:
            if cur:
                per_round.append(cur)
            cur = None
            hi += 1
        if any(p in r[2] for p in pats):
            streams[r[10]] += 1
            if cur is None:
                cur = [r[0], r[1], 0.0, 0, 0, 0.0]
            cur[1] = max(cur[1], r[1])
            cur[2] += (r[1] - r[0]) / 1000
            if r[2] == "tf_ink2s_q4_tc_m1":
                cur[3] += 1
                if (r[1] - r[0]) > 60000:
                    cur[4] += 1
                    cur[5] += (r[1] - r[0]) / 1000
    if cur:
        per_round.append(cur)
    print(f"\nrounds with any drafter kernel: {len(per_round)} of {len(heads)}; drafter stream ids: {dict(streams)}")
    if per_round:
        sp = [(c[1] - c[0]) / 1000 for c in per_round]
        kt = [c[2] for c in per_round]
        print(f"drafter span a round (us): mean {statistics.fmean(sp):.0f}, p10 {q(sp, .1):.0f}, p50 {q(sp, .5):.0f}, p90 {q(sp, .9):.0f}")
        print(f"drafter kernel time a round (us): mean {statistics.fmean(kt):.0f}, p10 {q(kt, .1):.0f}, p50 {q(kt, .5):.0f}, p90 {q(kt, .9):.0f}")
        c3 = Counter(c[3] for c in per_round)
        c4 = Counter(c[4] for c in per_round)
        print("m1 calls a round (calls: rounds):", dict(sorted(c3.items())))
        print("m1 calls over 60 us a round (calls: rounds):", dict(sorted(c4.items())))
        by = defaultdict(list)
        for c in per_round:
            by[c[4]].append(c[2])
        print("drafter kernel us a round by count of >60 us m1 calls:",
              {k: round(statistics.fmean(v)) for k, v in sorted(by.items())})


if __name__ == "__main__":
    main()
