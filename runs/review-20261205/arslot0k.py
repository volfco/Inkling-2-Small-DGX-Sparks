#!/usr/bin/env python3
"""Kernel time by name in the span LM head end -> first all-reduce after it (slot 0), both ranks, per round (mean us).
    python3 -I arslot0k.py <r0.sqlite> <r1.sqlite> [slotA slotB]   (default span: head end -> slot 0 start)
Stdlib only; read-only."""
import sqlite3, sys, collections
AR = ("roce_allreduce_bf16", "roce_allreduce_f32_to_bf16"); HEAD = "tf_ink2_q8_tc_top1_cap"
def load(p):
    db = sqlite3.connect(f"file:{p}?mode=ro", uri=True)
    return db.execute("select k.start, k.end, s.value, k.streamId from CUPTI_ACTIVITY_KIND_KERNEL k join StringIds s on s.id = k.shortName "
                      "where k.deviceId = 0 order by k.start").fetchall()
a = int(sys.argv[3]) if len(sys.argv) > 3 else -1; b = int(sys.argv[4]) if len(sys.argv) > 4 else 0
tot = []
for p in sys.argv[1:3]:
    ks = load(p); t = collections.Counter(); c = collections.Counter(); nr = 0; cur = None
    for i, (s, e, n, st) in enumerate(ks):
        if n == HEAD: cur = {"h": i, "ar": []}; continue
        if cur is None: continue
        if n in AR:
            cur["ar"].append(i)
            if len(cur["ar"]) == b + 1:
                lo = cur["h"] if a < 0 else cur["ar"][a]
                for s2, e2, n2, st2 in ks[lo + 1:i]: t[(n2, st2)] += (e2 - s2) / 1000; c[(n2, st2)] += 1
                nr += 1
    tot.append((t, c, nr))
keys = set(tot[0][0]) | set(tot[1][0])
rows = sorted(keys, key=lambda k: -abs(tot[1][0][k] / tot[1][2] - tot[0][0][k] / tot[0][2]))
print(f"rounds r0 {tot[0][2]}, r1 {tot[1][2]}; span: {'LM head' if a < 0 else f'slot {a}'} -> slot {b}")
print("| kernel (stream) | r0 calls | r0 us | r1 calls | r1 us | r1 - r0 us |\n| --- | ---: | ---: | ---: | ---: | ---: |")
for k in rows[:14]:
    r0 = tot[0][0][k] / tot[0][2]; r1 = tot[1][0][k] / tot[1][2]
    print(f"| {k[0]} ({k[1]}) | {tot[0][1][k] / tot[0][2]:.1f} | {r0:.1f} | {tot[1][1][k] / tot[1][2]:.1f} | {r1:.1f} | {r1 - r0:+.1f} |")
print(f"sum r0 {sum(tot[0][0].values()) / tot[0][2]:.1f} us, r1 {sum(tot[1][0].values()) / tot[1][2]:.1f} us")
