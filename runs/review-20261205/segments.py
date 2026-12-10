#!/usr/bin/env python3
"""A decode layer's wall time split into its serial segments, L2 on vs off (read-only).

    python3 -I segments.py <capture.sqlite> [<capture.sqlite> ...]

A layer runs from one tf_ink2_q8_tc_set launch to the next. Its main-chain anchors cut it into:
  A  set      : q8_tc_set start -> q8_tc_set end (starts under PDL beside the previous layer's last mix)
  B  attn     : q8_tc_set end -> q8_tc_bf16 (o) start   (prep, rel table, attention, merge: the o stage's window)
  C  o        : q8_tc_bf16 start -> end
  D  pre-moe  : o end -> plan_kernel start              (all-reduce, conv, mix, router: the router stage's window)
  E  experts  : plan_kernel start -> down_combine end   (rot, gate/up, capped, down, combine)
  F  post-moe : down_combine end -> next q8_tc_set start (all-reduce, conv, tap: the q prefetch's window)
Only layers holding exactly one of each anchor in order are counted. Per segment: mean us a layer; and the time
tf_ink2_l2_prefetch runs inside each segment. Stdlib only.
"""
import sqlite3
import statistics
import sys
from collections import defaultdict


def main(path):
    db = sqlite3.connect(f"file:{path}?mode=ro", uri=True)
    rows = db.execute(
        "select k.start, k.end, s.value from CUPTI_ACTIVITY_KIND_KERNEL k join StringIds s on s.id = k.shortName "
        "where k.deviceId = 0 order by k.start").fetchall()
    sets = [i for i, r in enumerate(rows) if r[2] == "tf_ink2_q8_tc_set"]
    seg = defaultdict(list)
    pf = defaultdict(float)
    n = 0
    for a, b in zip(sets, sets[1:]):
        lay = rows[a:b]
        names = [r[2] for r in lay]
        if names.count("tf_ink2_q8_tc_bf16") != 1 or names.count("plan_kernel") != 1 or names.count("tf_exl3_down_combine_nd") != 1:
            continue
        if any(x in names for x in ("tf_ink2_q8_tc_top1_cap",)) or any(x.startswith("tf_ink2s_q4") for x in names):
            continue
        t0, t_set_end = lay[0][0], lay[0][1]
        o = lay[names.index("tf_ink2_q8_tc_bf16")]
        plan = lay[names.index("plan_kernel")]
        comb = lay[names.index("tf_exl3_down_combine_nd")]
        t1 = rows[b][0]
        cuts = [t0, t_set_end, o[0], o[1], plan[0], comb[1], t1]
        if any(y < x for x, y in zip(cuts, cuts[1:])) or t1 - t0 > 3_000_000:
            continue
        n += 1
        for key, x, y in zip("ABCDEF", cuts, cuts[1:]):
            seg[key].append((y - x) / 1000)
        seg["layer"].append((t1 - t0) / 1000)
        for r in lay:
            if r[2] != "tf_ink2_l2_prefetch":
                continue
            for key, x, y in zip("ABCDEF", cuts, cuts[1:]):
                ov = min(r[1], y) - max(r[0], x)
                if ov > 0:
                    pf[key] += ov / 1000
            if r[1] > t1:
                pf["A(next)"] += (r[1] - max(r[0], t1)) / 1000
    print(f"# {path}: {n} layers counted of {len(sets) - 1}")
    print("| segment | mean us a layer | prefetch us a layer inside |")
    print("| --- | ---: | ---: |")
    labels = {"A": "A set", "B": "B attn window", "C": "C o", "D": "D pre-moe window", "E": "E experts", "F": "F post-moe window"}
    for key in "ABCDEF":
        print(f"| {labels[key]} | {statistics.fmean(seg[key]):.1f} | {pf[key] / n:.1f} |")
    print(f"| layer | {statistics.fmean(seg['layer']):.1f} | {sum(pf.values()) / n:.1f} (of which {pf['A(next)'] / n:.1f} runs on into the next layer's set) |")
    print()


if __name__ == "__main__":
    for p in sys.argv[1:]:
        main(p)
