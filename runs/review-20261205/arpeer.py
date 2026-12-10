#!/usr/bin/env python3
"""Which rank is late at a long decode all-reduce, and behind what?

    python3 -I arpeer.py <capture-r0.sqlite> <capture-r1.sqlite> [--long 60]

The two ranks' captures share no clock, so calls are matched by index: the n-th roce_allreduce_bf16 on rank 0 is the
n-th on rank 1 (same for roce_allreduce_f32_to_bf16; the counts must agree). An all-reduce kernel is also a barrier:
the rank that gets there first waits inside it, so for a matched pair the longer duration is the early rank and
(long - short) is roughly how late the other rank was. For every pair whose longer side exceeds --long us:
  - which rank waited (was early), and the lateness (long - short);
  - the late rank's last kernel to end before its own all-reduce started (any stream), its duration against that
    kernel's median, and the idle gap between that kernel's end and the all-reduce's start (a launch/host gap);
  - the slot of the call in its round (index since the last tf_ink2_q8_tc_top1_cap, the LM head; 0 = the first
    all-reduce of a round).
Stdlib only; read-only.
"""
import bisect
import collections
import sqlite3
import statistics
import sys

AR = ("roce_allreduce_bf16", "roce_allreduce_f32_to_bf16")
HEAD = "tf_ink2_q8_tc_top1_cap"


def load(path):
    db = sqlite3.connect(f"file:{path}?mode=ro", uri=True)
    return db.execute(
        "select k.start, k.end, s.value, k.streamId from CUPTI_ACTIVITY_KIND_KERNEL k "
        "join StringIds s on s.id = k.shortName where k.deviceId = 0 order by k.start").fetchall()


def prep(ks):
    ends = sorted((e, i) for i, (s, e, n, st) in enumerate(ks))
    end_t = [e for e, _ in ends]
    med = collections.defaultdict(list)
    for s, e, n, st in ks:
        med[n].append(e - s)
    med = {n: statistics.median(v) for n, v in med.items()}
    calls = {a: [] for a in AR}
    slot, since = [], 0
    for i, (s, e, n, st) in enumerate(ks):
        if n == HEAD:
            since = 0
        if n in AR:
            calls[n].append(i)
        if n in AR:
            slot.append(since)
            since += 1
    # slot by kernel index (all-reduces of both names share one counter a round)
    slot_of = {}
    j = 0
    for i, (s, e, n, st) in enumerate(ks):
        if n in AR:
            slot_of[i] = slot[j]
            j += 1
    return ends, end_t, med, calls, slot_of


def before(ks, ends, end_t, i):
    """The kernel (any stream) that ended last before kernel i started."""
    s = ks[i][0]
    k = bisect.bisect_left(end_t, s) - 1
    while k >= 0 and ends[k][1] == i:
        k -= 1
    return ends[k][1] if k >= 0 else None


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    lim = 60.0
    if "--long" in sys.argv:
        lim = float(sys.argv[sys.argv.index("--long") + 1])
    ks = [load(args[0]), load(args[1])]
    P = [prep(k) for k in ks]
    rounds = sum(1 for _, _, n, _ in ks[0] if n == HEAD)
    print(f"# {args[0]} vs {args[1]}: {rounds} LM-head launches on rank 0")
    for a in AR:
        c0, c1 = P[0][3][a], P[1][3][a]
        if len(c0) != len(c1):
            print(f"{a}: call counts differ ({len(c0)} vs {len(c1)}); matching by index is unsafe, skipped")
            continue
        early = collections.Counter()
        late_us = collections.defaultdict(float)
        culprit = collections.defaultdict(lambda: [0, 0.0, 0.0, 0.0])   # (late rank, kernel) -> n, sum dur, sum med, sum gap
        slots = collections.Counter()
        n_long = 0
        tot_excess = [0.0, 0.0]
        for i0, i1 in zip(c0, c1):
            d0 = (ks[0][i0][1] - ks[0][i0][0]) / 1000
            d1 = (ks[1][i1][1] - ks[1][i1][0]) / 1000
            if max(d0, d1) <= lim:
                continue
            n_long += 1
            w = 0 if d0 > d1 else 1          # w waited: it was early
            lr = 1 - w                       # the late rank
            li = i1 if lr == 1 else i0
            early[w] += 1
            late_us[w] += abs(d0 - d1)
            tot_excess[w] += abs(d0 - d1)
            slots[P[0][4][i0]] += 1
            ends, end_t, med, _, _ = P[lr]
            b = before(ks[lr], ends, end_t, li)
            if b is not None:
                s, e, n, st = ks[lr][b]
                rec = culprit[(lr, n)]
                rec[0] += 1
                rec[1] += (e - s) / 1000
                rec[2] += med[n] / 1000
                rec[3] += (ks[lr][li][0] - e) / 1000
        print(f"\n{a}: {len(c0)} matched calls, {n_long} with a side over {lim:.0f} us")
        for w in (0, 1):
            if early[w]:
                print(f"  rank {w} waited (rank {1 - w} late): {early[w]} calls, lateness mean "
                      f"{late_us[w] / early[w]:.1f} us, {tot_excess[w] / max(1, rounds) :.0f} us a round")
        print("  slot in round (0 = first all-reduce after the LM head):",
              ", ".join(f"{k}: {v}" for k, v in slots.most_common(6)))
        print("  late rank's last kernel to end before its all-reduce (n, mean us vs median us, mean idle gap us):")
        for (lr, n), (cnt, sd, sm, sg) in sorted(culprit.items(), key=lambda x: -x[1][0])[:8]:
            print(f"    r{lr} {n}: {cnt}, {sd / cnt:.1f} vs {sm / cnt:.1f}, gap {sg / cnt:.1f}")


if __name__ == "__main__":
    main()
