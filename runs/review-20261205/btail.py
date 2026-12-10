#!/usr/bin/env python3
"""What sits on the critical path inside the attention window (B) and the pre-MoE window (D), per decode layer.

    python3 -I btail.py <capture.sqlite> [...]

Per layer (same layer filter as segments.py): merge4's tail past attn_db4's end (what folding merge4 into attn could
save at most); rel_table's tail past prep_conv4's end; the gap from the last attention kernel's end to the o
projection's start; o start minus the end of the last tf_ink2_l2_prefetch that started inside B (negative: the
prefetch was still running when o began); and in D the all-reduce's end minus the end of the prefetch that started
inside D. Stdlib only; read-only.
"""
import sqlite3
import statistics
import sys


def stat(v):
    if not v:
        return "-"
    v = sorted(v)
    return f"mean {statistics.fmean(v):6.1f}  p10 {v[len(v) // 10]:6.1f}  p50 {v[len(v) // 2]:6.1f}  p90 {v[9 * len(v) // 10]:6.1f}  n {len(v)}"


def main(path):
    db = sqlite3.connect(f"file:{path}?mode=ro", uri=True)
    rows = db.execute(
        "select k.start, k.end, s.value from CUPTI_ACTIVITY_KIND_KERNEL k join StringIds s on s.id = k.shortName "
        "where k.deviceId = 0 order by k.start").fetchall()
    sets = [i for i, r in enumerate(rows) if r[2] == "tf_ink2_q8_tc_set"]
    out = {k: [] for k in ("merge_tail", "rel_tail", "attn_to_o", "o_minus_pf", "ar_minus_pf", "ar", "pfB", "pfD", "attn", "o")}
    for a, b in zip(sets, sets[1:]):
        lay = rows[a:b]
        names = [r[2] for r in lay]
        if any(names.count(x) != 1 for x in ("tf_ink2_q8_tc_bf16", "plan_kernel", "tf_exl3_down_combine_nd", "tf_ink2_attn_db4", "tf_ink2_merge4", "tf_ink2_rel_table")):
            continue
        if "tf_ink2_q8_tc_top1_cap" in names or any(x.startswith("tf_ink2s_q4") for x in names):
            continue
        g = lambda n: lay[names.index(n)]
        o, attn, mrg, rel, plan = g("tf_ink2_q8_tc_bf16"), g("tf_ink2_attn_db4"), g("tf_ink2_merge4"), g("tf_ink2_rel_table"), g("plan_kernel")
        if rows[b][0] - lay[0][0] > 3_000_000:
            continue
        out["merge_tail"].append((mrg[1] - attn[1]) / 1000)
        out["attn"].append((attn[1] - attn[0]) / 1000)
        out["o"].append((o[1] - o[0]) / 1000)
        if "tf_ink2_prep_conv4" in names:
            out["rel_tail"].append((rel[1] - g("tf_ink2_prep_conv4")[1]) / 1000)
        out["attn_to_o"].append((o[0] - max(attn[1], mrg[1])) / 1000)
        pfB = [r for r in lay if r[2] == "tf_ink2_l2_prefetch" and lay[0][1] <= r[0] < o[0]]
        if pfB:
            big = max(pfB, key=lambda r: r[1] - r[0])
            out["o_minus_pf"].append((o[0] - big[1]) / 1000)
            out["pfB"].append((big[1] - big[0]) / 1000)
        ars = [r for r in lay if r[2] == "roce_allreduce_bf16" and o[1] <= r[0] < plan[0]]
        pfD = [r for r in lay if r[2] == "tf_ink2_l2_prefetch" and o[1] - 2000 <= r[0] < plan[0] and r[1] - r[0] > 8000]
        if ars:
            out["ar"].append((ars[0][1] - ars[0][0]) / 1000)
            if pfD:
                out["ar_minus_pf"].append((ars[0][1] - pfD[0][1]) / 1000)
                out["pfD"].append((pfD[0][1] - pfD[0][0]) / 1000)
    print(f"# {path}")
    lab = {"merge_tail": "merge4 end - attn_db4 end", "rel_tail": "rel_table end - prep_conv4 end", "attn_to_o": "o start - last attention kernel end",
           "attn": "attn_db4 duration", "o": "o projection duration", "pfB": "o-codes prefetch duration", "o_minus_pf": "o start - o-codes prefetch end",
           "ar": "layer all-reduce (after o) duration", "pfD": "router prefetch duration", "ar_minus_pf": "all-reduce end - router prefetch end"}
    for k, v in out.items():
        print(f"  {lab[k]:38} {stat(v)}")
    print()


if __name__ == "__main__":
    for p in sys.argv[1:]:
        main(p)
