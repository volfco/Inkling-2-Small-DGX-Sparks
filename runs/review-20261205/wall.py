#!/usr/bin/env python3
"""Critical-path (exclusive wall) time per kernel family from an nsys sqlite export.

    python3 -I wall.py <capture.sqlite> <rounds>

Kernel-time sums overcount when kernels overlap (side-stream L2 prefetch, PDL, drafter beside verify): the profile
REPORTs' family shares sum to 1.10x (L2 off) and 1.31x (L2 on) of GPU-busy time. This walks the timeline once and
splits every elementary interval of busy time among the kernels running in it, two ways:
  frac   : equally among all active kernels;
  chain  : equally among the active kernels that are NOT tf_ink2_l2_prefetch (the prefetch only gets time when it
           runs alone). This is the main-chain wall time: what the round would still spend if the prefetch were free.
Output: per family and for the top kernels, ms a round of kernel time, frac and chain. Stdlib only; read-only.
"""
import sqlite3
import sys
from collections import defaultdict

sys.path.insert(0, __import__("os").path.join(__import__("os").path.dirname(__import__("os").path.abspath(__file__)), "..", "..", "tools"))
from nsys_kernels import family  # noqa: E402

SIDE = "tf_ink2_l2_prefetch"


def main():
    path, rounds = sys.argv[1], float(sys.argv[2])
    db = sqlite3.connect(f"file:{path}?mode=ro", uri=True)
    rows = db.execute(
        "select k.start, k.end, s.value from CUPTI_ACTIVITY_KIND_KERNEL k join StringIds s on s.id = k.shortName "
        "where k.deviceId = 0").fetchall()
    names = sorted({r[2] for r in rows})
    idx = {n: i for i, n in enumerate(names)}
    side = idx.get(SIDE, -1)
    ev = []
    for s, e, n in rows:
        ev.append((s, 1, idx[n]))
        ev.append((e, 0, idx[n]))
    ev.sort()
    active = defaultdict(int)   # name idx -> count
    nact = 0
    ksum = defaultdict(float)
    frac = defaultdict(float)
    chain = defaultdict(float)
    sole = defaultdict(float)
    busy = 0.0
    prev = ev[0][0]
    for t, kind, i in ev:
        dt = t - prev
        if dt > 0 and nact > 0:
            busy += dt
            nside = active.get(side, 0) if side >= 0 else 0
            nmain = nact - nside
            for j, c in active.items():
                if not c:
                    continue
                ksum[j] += dt * c
                frac[j] += dt * c / nact
                if nmain > 0:
                    if j != side:
                        chain[j] += dt * c / nmain
                else:
                    chain[j] += dt * c / nact
                if nact == 1:
                    sole[j] += dt
        prev = t
        if kind == 1:
            active[i] += 1
            nact += 1
        else:
            active[i] -= 1
            nact -= 1
    fam_k, fam_f, fam_c = defaultdict(float), defaultdict(float), defaultdict(float)
    for n, i in idx.items():
        f = family(n)
        fam_k[f] += ksum[i]
        fam_f[f] += frac[i]
        fam_c[f] += chain[i]
    u = 1e-6 / rounds   # ns -> ms a round
    print(f"# {path}: {len(rows)} kernels, busy {busy * 1e-6:.1f} ms, {busy * u:.2f} ms a round over {rounds:.0f} rounds; "
          f"kernel time {sum(ksum.values()) * u:.2f} ms a round")
    print("| family | kernel ms/round | frac ms/round | chain ms/round | chain share |")
    print("| --- | ---: | ---: | ---: | ---: |")
    for f in sorted(fam_k, key=lambda f: -fam_c[f]):
        if fam_k[f] * u < 0.02:
            continue
        print(f"| {f} | {fam_k[f] * u:.2f} | {fam_f[f] * u:.2f} | {fam_c[f] * u:.2f} | {100 * fam_c[f] / busy:.1f}% |")
    print()
    print("| kernel | kernel ms/round | frac | chain | sole |")
    print("| --- | ---: | ---: | ---: | ---: |")
    for n in sorted(names, key=lambda n: -chain[idx[n]])[:26]:
        i = idx[n]
        print(f"| {n[:60]} | {ksum[i] * u:.2f} | {frac[i] * u:.2f} | {chain[i] * u:.2f} | {sole[i] * u:.2f} |")


if __name__ == "__main__":
    main()
