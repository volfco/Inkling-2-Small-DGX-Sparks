#!/usr/bin/env python3
"""Is rank 1's long plan broadcast transport, or rank 0's host deciding the plan? (read-only, stdlib)

    python3 -I arbcast.py <capture-r0.sqlite> <capture-r1.sqlite>

The two ranks share no clock, but roce_gather (the LM head's top-1 gather, right after tf_ink2_q8_tc_top1_cap) is a
two-rank exchange: both ranks leave it at about the same instant. Taking its end as t = 0 on each rank, per round:
  rank 0 (root): when its host called the API that launched each ncclDevKernel_Broadcast (CUPTI runtime record joined
                 by correlationId), when the kernel started and ended, and the last host synchronisation that returned
                 before the call (the host reading the GPU's result);
  rank 1:        when each broadcast kernel started and ended.
If rank 1's broadcast ends about when rank 0's kernel starts plus a few µs, rank 1 was waiting for rank 0's host to
launch it, and the cost is rank 0's decision time, not the wire.
"""
import bisect
import sqlite3
import statistics
import sys

HEAD = "tf_ink2_q8_tc_top1_cap"
GATHER = "roce_gather"
BC = "ncclDevKernel_Broadcast"


def load(p):
    db = sqlite3.connect(f"file:{p}?mode=ro", uri=True)
    ks = db.execute("select k.start, k.end, s.value, k.correlationId from CUPTI_ACTIVITY_KIND_KERNEL k "
                    "join StringIds s on s.id = k.shortName where k.deviceId = 0 order by k.start").fetchall()
    api = dict(db.execute("select correlationId, start from CUPTI_ACTIVITY_KIND_RUNTIME").fetchall())
    syn = sorted(e for (e,) in db.execute("select end from CUPTI_ACTIVITY_KIND_SYNCHRONIZATION"))
    return ks, api, syn


def rounds(ks):
    """Per round: the first roce_gather after the LM head, and the broadcasts until the next LM head."""
    out, cur = [], None
    for s, e, n, c in ks:
        if n == HEAD:
            cur = {"g": None, "bc": []}
            out.append(cur)
        elif cur is not None:
            if n == GATHER and cur["g"] is None:
                cur["g"] = e
            elif n.startswith(BC) and cur["g"] is not None:
                cur["bc"].append((s, e, c))
    return [r for r in out if r["g"] is not None and r["bc"]]


def main():
    (k0, api0, syn0), (k1, _, _) = load(sys.argv[1]), load(sys.argv[2])
    R0, R1 = rounds(k0), rounds(k1)
    n = min(len(R0), len(R1))
    rows = []
    for a, b in zip(R0[:n], R1[:n]):
        if len(a["bc"]) != len(b["bc"]):
            continue
        g0, g1 = a["g"], b["g"]
        for (s0, e0, c0), (s1, e1, _) in zip(a["bc"], b["bc"]):
            call = api0.get(c0)
            i = bisect.bisect_right(syn0, call) - 1 if call else -1
            sync = syn0[i] if i >= 0 else None
            rows.append(((call - g0) / 1000 if call else None, (s0 - g0) / 1000, (e0 - g0) / 1000,
                         (s1 - g1) / 1000, (e1 - g1) / 1000, (sync - g0) / 1000 if sync and sync > g0 else None))
        # first broadcast only for the per-round summary below
    first = []
    for a, b in zip(R0[:n], R1[:n]):
        if a["bc"] and b["bc"]:
            s0, e0, c0 = a["bc"][0]
            s1, e1, _ = b["bc"][0]
            call = api0.get(c0)
            i = bisect.bisect_right(syn0, call) - 1 if call else -1
            sync = syn0[i] if i >= 0 else None
            first.append(((call - a["g"]) / 1000 if call else float("nan"), (s0 - a["g"]) / 1000,
                          (s1 - b["g"]) / 1000, (e1 - b["g"]) / 1000,
                          (sync - a["g"]) / 1000 if sync and sync > a["g"] else float("nan")))

    def med(v):
        v = [x for x in v if x is not None and x == x]
        return statistics.median(v) if v else float("nan")

    print(f"{n} rounds matched; {len(rows)} broadcast pairs (t = 0 at each rank's roce_gather end, µs, medians)")
    print("first broadcast after the gather:")
    print(f"  rank 0: last host sync returned at {med([f[4] for f in first]):.1f}; API call at "
          f"{med([f[0] for f in first]):.1f}; kernel start {med([f[1] for f in first]):.1f}")
    print(f"  rank 1: kernel start {med([f[2] for f in first]):.1f}, end {med([f[3] for f in first]):.1f}")
    print(f"  rank 1 end - rank 0 start: {med([f[3] - f[1] for f in first]):.1f}")
    print("all broadcasts after the gather:")
    print(f"  rank 0 API call - last sync: {med([r[0] - r[5] for r in rows if r[0] is not None and r[5] is not None]):.1f}; "
          f"kernel start - API call: {med([r[1] - r[0] for r in rows if r[0] is not None]):.1f}; kernel {med([r[2] - r[1] for r in rows]):.1f}")
    print(f"  rank 1 kernel {med([r[4] - r[3] for r in rows]):.1f}; rank 1 end - rank 0 start {med([r[4] - r[1] for r in rows]):.1f}")


if __name__ == "__main__":
    main()
