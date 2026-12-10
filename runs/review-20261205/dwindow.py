#!/usr/bin/env python3
"""Inside segment D (o end -> plan_kernel start) and F (down_combine end -> next q8_tc_set start) of each decode layer:
each kernel's mean / median / p90 duration and the gaps, L2 on vs off (read-only; see segments.py for the cuts).

    python3 -I dwindow.py <capture.sqlite> [...]
"""
import sqlite3, statistics, sys
from collections import defaultdict


def q(v, p):
    v = sorted(v)
    return v[min(len(v) - 1, int(p * len(v)))]


def main(path):
    db = sqlite3.connect(f"file:{path}?mode=ro", uri=True)
    rows = db.execute(
        "select k.start, k.end, s.value from CUPTI_ACTIVITY_KIND_KERNEL k join StringIds s on s.id = k.shortName "
        "where k.deviceId = 0 order by k.start").fetchall()
    sets = [i for i, r in enumerate(rows) if r[2] == "tf_ink2_q8_tc_set"]
    dur = defaultdict(list)
    n = 0
    for a, b in zip(sets, sets[1:]):
        lay = rows[a:b]
        names = [r[2] for r in lay]
        if names.count("tf_ink2_q8_tc_bf16") != 1 or names.count("plan_kernel") != 1 or names.count("tf_exl3_down_combine_nd") != 1:
            continue
        if "tf_ink2_q8_tc_top1_cap" in names or any(x.startswith("tf_ink2s_q4") for x in names):
            continue
        o = lay[names.index("tf_ink2_q8_tc_bf16")]
        plan = lay[names.index("plan_kernel")]
        comb = lay[names.index("tf_exl3_down_combine_nd")]
        t1 = rows[b][0]
        if not (lay[0][1] <= o[0] <= o[1] <= plan[0] <= comb[1] <= t1) or t1 - lay[0][0] > 3_000_000:
            continue
        n += 1
        for r in lay:
            if o[1] <= r[0] < plan[0]:
                dur[("D", r[2])].append((r[1] - r[0]) / 1000)
            elif comb[1] <= r[0] < t1:
                dur[("F", r[2])].append((r[1] - r[0]) / 1000)
            elif lay[0][1] <= r[0] < o[0]:
                dur[("B", r[2])].append((r[1] - r[0]) / 1000)
        dur[("D", "(segment)")].append((plan[0] - o[1]) / 1000)
        dur[("F", "(segment)")].append((t1 - comb[1]) / 1000)
        dur[("B", "(segment)")].append((o[0] - lay[0][1]) / 1000)
    print(f"# {path}: {n} layers")
    print("| seg | kernel | per layer | mean us | p50 | p90 | p99 |")
    print("| --- | --- | ---: | ---: | ---: | ---: | ---: |")
    for (seg, name), v in sorted(dur.items()):
        if len(v) < n / 20:
            continue
        print(f"| {seg} | {name[:34]} | {len(v) / n:.2f} | {statistics.fmean(v):.1f} | {q(v, .5):.1f} | {q(v, .9):.1f} | {q(v, .99):.1f} |")
    print()


for p in sys.argv[1:]:
    main(p)
