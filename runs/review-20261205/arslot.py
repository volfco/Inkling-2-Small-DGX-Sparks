#!/usr/bin/env python3
"""Per-round anatomy of the two systematic all-reduce waits (slots 0 and 10 after the LM head) on both ranks.

    python3 -I arslot.py <capture-r0.sqlite> <capture-r1.sqlite>

For each round (LM head = tf_ink2_q8_tc_top1_cap), on each rank, using that rank's own clock: the span from the
LM head's end to the start of the all-reduce at slot S, the GPU-idle time inside that span (no kernel on any stream),
the all-reduce's own duration, and the kernels launched in the span. Matched by round index. Stdlib only; read-only.
"""
import sqlite3, statistics, sys, collections
AR = ("roce_allreduce_bf16", "roce_allreduce_f32_to_bf16")
HEAD = "tf_ink2_q8_tc_top1_cap"

def load(p):
    db = sqlite3.connect(f"file:{p}?mode=ro", uri=True)
    return db.execute("select k.start, k.end, s.value from CUPTI_ACTIVITY_KIND_KERNEL k join StringIds s on s.id = k.shortName "
                      "where k.deviceId = 0 order by k.start").fetchall()

def rounds(ks):
    out, cur = [], None
    for i, (s, e, n) in enumerate(ks):
        if n == HEAD:
            cur = {"head": i, "ar": []}; out.append(cur)
        elif n in AR and cur is not None:
            cur["ar"].append(i)
    return out

def idle(ks, a, b):
    """GPU-idle us in [a, b]: union of kernel intervals subtracted."""
    busy, last = 0, a
    for s, e, n in ks:
        if e <= a: continue
        if s >= b: break
        s2, e2 = max(s, last), min(e, b)
        if e2 > s2: busy += e2 - s2; last = max(last, e2)
    return (b - a - busy) / 1000

def main():
    K = [load(sys.argv[1]), load(sys.argv[2])]
    R = [rounds(k) for k in K]
    n = min(len(R[0]), len(R[1])) - 1
    for S, prev in ((0, None), (10, 9)):
        rows = []
        mix = [collections.Counter(), collections.Counter()]
        for r in range(1, n):
            row = []
            for k in (0, 1):
                ks, rd = K[k], R[k][r]
                if len(rd["ar"]) <= S: row = None; break
                i = rd["ar"][S]
                t0 = ks[rd["head"]][1] if prev is None else ks[rd["ar"][prev]][1]
                t1 = ks[i][0]
                row.append(((t1 - t0) / 1000, idle(ks, t0, t1), (ks[i][1] - ks[i][0]) / 1000))
                lo = rd["head"] if prev is None else rd["ar"][prev]
                for s, e, nm in ks[lo + 1:i]: mix[k][nm] += 1
            if row: rows.append(row)
        print(f"\nslot {S} ({'LM head end' if prev is None else 'slot 9 end'} -> slot {S} start), {len(rows)} rounds, medians:")
        for k in (0, 1):
            sp = statistics.median(r[k][0] for r in rows); idl = statistics.median(r[k][1] for r in rows)
            ard = statistics.median(r[k][2] for r in rows); arm = statistics.mean(r[k][2] for r in rows)
            print(f"  rank {k}: span {sp:.1f} us, GPU idle in span {idl:.1f} us, the all-reduce {ard:.1f} us (mean {arm:.1f})")
            print("    kernels in span a round:", ", ".join(f"{nm} {c / len(rows):.1f}" for nm, c in mix[k].most_common(6)))
        d = [r[0][0] - r[1][0] for r in rows]
        print(f"  span r0 - r1: median {statistics.median(d):.1f} us; idle r0 - r1: median {statistics.median([r[0][1] - r[1][1] for r in rows]):.1f} us")

main()
