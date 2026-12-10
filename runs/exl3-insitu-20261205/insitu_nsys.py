#!/usr/bin/env python3
"""EXL3 grouped-decode expert calls in an nsys sqlite export of the Inkling-2-Small engine, per (kernel, bits, rows).

For every expert call (tf_exl3_grouped_dec_1t_si / _1_si gate/up, tf_exl3_grouped_dec_1t / _1 and tf_exl3_grouped_1
down) it recovers:
  - rows R from the grid: nx = p + p/16 (grouped.maxItems, p = 8R pairs), on grid y for the swapped kernels (DEC_SWAP)
    and grid x otherwise;
  - the layer, counting gate/up calls in order (48 a forward; checked: R must be constant inside every forward), and
    so the layer's bit width from the checkpoint plan (quantization_details.json: gate/up 3-bit on 9 layers, down
    4-bit on 13); a down call takes the layer of the gate/up call before it on its stream;
  - its traced duration, and the part of it that overlaps the kernel before it on the same stream (a PDL launch's
    CTAs start before the previous grid ends and wait in griddepcontrol.wait: that part is not the kernel's work);
  - the kernels on other streams overlapping it (side-stream L2 prefetch / stage, anything else), by name.
Prints per-bucket count, mean, median, mean with the PDL overlap removed, and the overlap tables.

    python3 -I insitu_nsys.py x1-r0.sqlite [--rounds N] [--maxrows 8]
"""
import argparse
import bisect
import sqlite3
import statistics as stx
import sys
from collections import defaultdict

GU_BITS = "322222222222222222222222222222333333222233222222"  # gate/up bits by layer (k2 = 2 * bits)
DN_BITS = "344434333334333334333334333334333333444433433333"
GU_NAMES = ("tf_exl3_grouped_dec_1t_si", "tf_exl3_grouped_dec_1_si")
DN_NAMES = ("tf_exl3_grouped_dec_1t", "tf_exl3_grouped_dec_1", "tf_exl3_grouped_1")
SWAPPED = ("tf_exl3_grouped_dec_1t_si", "tf_exl3_grouped_dec_1t")


def rows_of(nx):
    for p in range(8, 8 * 64 + 1, 8):
        if min(p, 385) + p // 16 == nx:
            return p // 8
    return None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("sqlite")
    ap.add_argument("--rounds", type=float, default=0)
    ap.add_argument("--maxrows", type=int, default=8)
    ap.add_argument("--layers", type=int, default=48)
    ap.add_argument("--json", default="", help="write the (kernel, k2, R, gridZ) buckets here")
    a = ap.parse_args()
    con = sqlite3.connect(f"file:{a.sqlite}?mode=ro", uri=True)
    q = ("SELECT k.start, k.end, k.streamId, s.value, k.gridX, k.gridY, k.gridZ FROM CUPTI_ACTIVITY_KIND_KERNEL k "
         "JOIN StringIds s ON s.id = k.shortName ORDER BY k.start")
    ks = [(st, en, sid, nm.split("(")[0], gx, gy, gz) for st, en, sid, nm, gx, gy, gz in con.execute(q)]
    con.close()
    if not ks:
        print("no kernels", file=sys.stderr)
        return 1
    win = ks[-1][1] - ks[0][0]
    # In graph launches nsys puts nodes on whichever internal stream ran them: a layer's main-stream chain alternates
    # stream ids, so the chain is followed in global start order (forwards never overlap in these windows). The
    # predecessor of a gate/up call is the last tf_exl3_experts_rot_rows before it; of a down call, the last
    # tf_exl3_gateup_capped (the kernel each is launched dependent on).
    PRED = {"gu": "tf_exl3_experts_rot_rows", "dn": "tf_exl3_gateup_capped"}
    last_by_name = {}
    prev_of = {}
    for i, k in enumerate(ks):
        nm = k[3]
        if nm in GU_NAMES and PRED["gu"] in last_by_name:
            prev_of[i] = last_by_name[PRED["gu"]]
        elif nm in DN_NAMES and PRED["dn"] in last_by_name:
            prev_of[i] = last_by_name[PRED["dn"]]
        last_by_name[nm] = i
    starts = [k[0] for k in ks]
    maxdur = max(k[1] - k[0] for k in ks)

    def others(i):
        st, en, sid = ks[i][0], ks[i][1], ks[i][2]
        lo = bisect.bisect_left(starts, st - maxdur)
        hi = bisect.bisect_right(starts, en)
        out = []
        for j in range(lo, hi):
            if j == i or ks[j][2] == sid:
                continue
            o = min(en, ks[j][1]) - max(st, ks[j][0])
            if o > 0:
                out.append((ks[j][3], o))
        return out

    # layer assignment from the gate/up calls, in order, per stream
    calls = []  # (i, kind, R, layer)
    gu_seq = 0
    last_gu = None
    bad_fw = 0
    fw_rows = defaultdict(set)
    for i, k in enumerate(ks):
        nm = k[3]
        if nm in GU_NAMES or nm in DN_NAMES:
            nx = k[5] if nm in SWAPPED else k[4]
            R = rows_of(nx)
            if nm in GU_NAMES:
                n = gu_seq
                gu_seq += 1
                layer = n % a.layers
                fw_rows[n // a.layers].add(R)
                last_gu = (layer, R)
                calls.append((i, "gu", R, layer))
            else:
                lr = last_gu
                layer = lr[0] if lr and lr[1] == R else None
                calls.append((i, "dn", R, layer))
    bad_fw = sum(1 for v in fw_rows.values() if len(v) > 1)
    print(f"# {a.sqlite}: window {win / 1e6:.1f} ms, {len(ks)} kernels; {len(calls)} expert calls; "
          f"forwards {len(fw_rows)} ({bad_fw} with mixed rows: layer map suspect there)"
          + (f"; {a.rounds:g} rounds" if a.rounds else ""))
    # buckets
    B = defaultdict(list)
    ov_names = defaultdict(lambda: defaultdict(float))
    ov_any = defaultdict(lambda: [0, 0, 0.0])
    for i, kind, R, layer in calls:
        k = ks[i]
        if R is None or layer is None or R > a.maxrows:
            continue
        bits = int((GU_BITS if kind == "gu" else DN_BITS)[layer])
        dur = k[1] - k[0]
        p = prev_of.get(i)
        pdl = max(0, ks[p][1] - k[0]) if p is not None else 0
        key = (k[3], 2 * bits, R, k[6])
        B[key].append((dur, dur - pdl, pdl))
        ob = others(i)
        tot = sum(o for _, o in ob)
        c = ov_any[key]
        c[0] += 1
        c[1] += 1 if ob else 0
        c[2] += tot
        for nm, o in ob:
            ov_names[(k[3])][nm] += o
    print()
    print("| kernel | k2 | R | gridZ | calls | mean us | median us | PDL-overlap us | mean us w/o PDL overlap | calls w/ other-stream overlap | other-stream overlap us/call |")
    print("| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |")
    tot_by_kernel = defaultdict(float)
    for key in sorted(B, key=lambda t: (t[0], t[1], t[2], t[3])):
        v = B[key]
        d = [x[0] for x in v]
        e = [x[1] for x in v]
        pd = [x[2] for x in v]
        c = ov_any[key]
        tot_by_kernel[key[0]] += sum(d)
        print(f"| {key[0]} | {key[1]} | {key[2]} | {key[3]} | {len(v)} | {stx.mean(d) / 1e3:.1f} | {stx.median(d) / 1e3:.1f} | "
              f"{stx.mean(pd) / 1e3:.2f} | {stx.mean(e) / 1e3:.1f} | {100 * c[1] / c[0]:.0f}% | {c[2] / c[0] / 1e3:.1f} |")
    if a.json:
        import json
        json.dump([{"kernel": k[0], "k2": k[1], "R": k[2], "gz": k[3], "calls": len(v), "mean_us": stx.mean(x[0] for x in v) / 1e3,
                    "median_us": stx.median(x[0] for x in v) / 1e3} for k, v in B.items()], open(a.json, "w"), indent=1)
    print()
    # per kernel and R, pooled over bits with the layer mix (the round-level figure)
    pooled = defaultdict(list)
    for (nm, k2, R, gz), v in B.items():
        pooled[(nm, R)] += [x[0] for x in v]
    print("| kernel | R | calls | mean us (all layers) |" + (" ms a round |" if a.rounds else ""))
    print("| --- | ---: | ---: | ---: |" + (" ---: |" if a.rounds else ""))
    for (nm, R) in sorted(pooled):
        v = pooled[(nm, R)]
        print(f"| {nm} | {R} | {len(v)} | {stx.mean(v) / 1e3:.1f} |" + (f" {sum(v) / a.rounds / 1e6:.2f} |" if a.rounds else ""))
    print()
    print("other-stream kernels overlapping each expert kernel (total ms over the window):")
    for nm, d in ov_names.items():
        tops = sorted(d.items(), key=lambda kv: -kv[1])[:8]
        print(f"  {nm}: " + ", ".join(f"{n} {o / 1e6:.2f}" for n, o in tops) + f"  (kernel total {tot_by_kernel[nm] / 1e6:.1f} ms)")
    # where the L2 prefetch kernels run: main-stream kernels they overlap
    pf = [i for i, k in enumerate(ks) if k[3] == "tf_ink2_l2_prefetch"]
    if pf:
        where = defaultdict(float)
        durs = [ks[i][1] - ks[i][0] for i in pf]
        for i in pf:
            for nm, o in others(i):
                where[nm] += o
        tot = sum(durs)
        print()
        print(f"tf_ink2_l2_prefetch: {len(pf)} launches, mean {stx.mean(durs) / 1e3:.1f} us, median {stx.median(durs) / 1e3:.1f} us, "
              f"total {tot / 1e6:.1f} ms; overlapped kernels (ms): "
              + ", ".join(f"{n} {o / 1e6:.2f}" for n, o in sorted(where.items(), key=lambda kv: -kv[1])[:12]))
        # gap from each prefetch's end to the next expert call's start on any stream
        ex_starts = sorted(ks[i][0] for i, kind, R, layer in calls)
        gaps = []
        for i in pf:
            j = bisect.bisect_left(ex_starts, ks[i][1])
            if j < len(ex_starts):
                gaps.append(ex_starts[j] - ks[i][1])
        if gaps:
            gs = sorted(gaps)
            print(f"  prefetch end -> next expert call start: p10 {gs[len(gs) // 10] / 1e3:.1f} us, median "
                  f"{gs[len(gs) // 2] / 1e3:.1f} us, p90 {gs[9 * len(gs) // 10] / 1e3:.1f} us; "
                  f"{sum(1 for g in gaps if g < 20000)} of {len(gaps)} under 20 us")
    return 0


if __name__ == "__main__":
    sys.exit(main())
