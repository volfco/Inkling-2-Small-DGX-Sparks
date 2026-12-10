#!/usr/bin/env python3
"""Does a latency-bound kernel slow down only while tf_ink2_l2_prefetch runs beside it?

    python3 -I overlap.py <L2-on capture.sqlite> [<L2-off capture.sqlite>]

For each listed kernel in the L2-on capture: its launches binned by the share of their duration that overlaps any
tf_ink2_l2_prefetch launch (0, 0-25, 25-50, 50-75, 75-100%), with count and mean duration per bin; a least-squares
fit duration = a + b * overlap_us (b ~ 1: the kernel makes no progress while the prefetch runs; b ~ 0.5: half speed);
and the L2-off mean for reference. CAVEAT: the fit is biased, because a launch's overlap cannot exceed its
duration (a fully covered launch gives b near 1 by construction). Read the bins, not the fit columns. Also prints one decode layer's timeline (--dump is implied for the first layer
after the 50th LM head launch). Stdlib only; read-only.
"""
import bisect
import sqlite3
import statistics
import sys

KERNELS = ["tf_ink2_attn_db4", "tf_ink2_merge4", "tf_ink2_rel_table", "tf_ink2_prep_conv4", "tf_ink2_mix_cl_c4608",
           "tf_ink2_conv", "roce_allreduce_bf16", "roce_allreduce_f32_to_bf16", "tf_ink2_q8_tc_set", "tf_ink2_q8_tc_bf16",
           "tf_ink2_route", "tf_ink2_rowdot"]
SIDE = "tf_ink2_l2_prefetch"


def load(path):
    db = sqlite3.connect(f"file:{path}?mode=ro", uri=True)
    return db.execute(
        "select k.start, k.end, s.value, k.streamId, k.gridX, k.gridY, k.gridZ from CUPTI_ACTIVITY_KIND_KERNEL k "
        "join StringIds s on s.id = k.shortName where k.deviceId = 0 order by k.start").fetchall()


def main():
    on = load(sys.argv[1])
    off = load(sys.argv[2]) if len(sys.argv) > 2 else []
    side = [(s, e) for s, e, n, *_ in on if n == SIDE]
    starts = [s for s, _ in side]
    off_mean = {}
    for s, e, n, *_ in off:
        off_mean.setdefault(n, []).append((e - s) / 1000)

    def ov(s, e):
        i = bisect.bisect_left(starts, s)
        tot = 0
        j = max(0, i - 4)   # prefetch launches are short; a few may straddle
        while j < len(side) and side[j][0] < e:
            a, b = side[j]
            if b > s:
                tot += min(e, b) - max(s, a)
            j += 1
        return tot / 1000

    print("| kernel | L2-off mean us | L2-on mean us | overlap share 0 | 0-25% | 25-50% | 50-75% | 75-100% | fit a us | fit b |")
    print("| --- | ---: | ---: | --- | --- | --- | --- | --- | ---: | ---: |")
    for kn in KERNELS:
        xs, ys = [], []
        bins = [[] for _ in range(5)]
        for s, e, n, *_ in on:
            if n != kn:
                continue
            d = (e - s) / 1000
            o = ov(s, e)
            xs.append(o)
            ys.append(d)
            f = o / d if d else 0
            bins[0 if o == 0 else 1 if f < .25 else 2 if f < .5 else 3 if f < .75 else 4].append(d)
        if len(xs) < 10:
            continue
        mx, my = statistics.fmean(xs), statistics.fmean(ys)
        sxx = sum((x - mx) ** 2 for x in xs)
        b = sum((x - mx) * (y - my) for x, y in zip(xs, ys)) / sxx if sxx else float("nan")
        a = my - b * mx
        cells = " | ".join(f"{len(v)}: {statistics.fmean(v):.1f}" if v else "-" for v in bins)
        om = statistics.fmean(off_mean[kn]) if kn in off_mean else float("nan")
        print(f"| {kn} | {om:.1f} | {my:.1f} | {cells} | {a:.1f} | {b:.2f} |")
    # one layer's timeline: from the 50th head launch, the first 60 kernels after the next tf_ink2_q8_tc_set x3
    heads = [i for i, r in enumerate(on) if r[2] == "tf_ink2_q8_tc_top1_cap"]
    for label, rows in (("L2 on", on), ("L2 off", off)):
        if not rows:
            continue
        hs = [i for i, r in enumerate(rows) if r[2] == "tf_ink2_q8_tc_top1_cap"]
        i = hs[50]
        sets = [j for j in range(i, min(len(rows), i + 4000)) if rows[j][2] == "tf_ink2_q8_tc_set"]
        j0 = sets[10]   # the 11th layer of that round's verify forward
        t0 = rows[j0][0]
        print(f"\n{label}: one layer from its q8_tc_set (us from its start; stream; grid)")
        for r in rows[j0:j0 + 400]:
            if r[2] == "tf_ink2_q8_tc_set" and r[0] > t0:
                print(f"  next layer's q8_tc_set starts at {(r[0] - t0) / 1000:.1f}")
                break
            print(f"  {(r[0] - t0) / 1000:8.1f} .. {(r[1] - t0) / 1000:8.1f}  {(r[1] - r[0]) / 1000:7.1f}  s{r[3]:<3} {r[2][:40]:40} {r[4]}x{r[5]}x{r[6]}")


if __name__ == "__main__":
    main()
