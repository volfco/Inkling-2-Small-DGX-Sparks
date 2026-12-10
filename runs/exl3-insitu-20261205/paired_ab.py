#!/usr/bin/env python3
"""Paired A/B of the expert kernels between two captures of the same greedy x1 decode (same prompt and salt):
if both have the same forward count and the same rows sequence, the routing (and so D) is the same call by call,
so per-call differences are the side streams' (or tracing noise). Falls back to nothing if the sequences differ."""
import sqlite3, sys, statistics as st
from collections import defaultdict
GU = "322222222222222222222222222222333333222233222222"; DN = "344434333334333334333334333334333333444433433333"
def rows(nx):
    for p in range(8, 513, 8):
        if min(p, 385) + p // 16 == nx: return p // 8
def load(db):
    con = sqlite3.connect(f"file:{db}?mode=ro", uri=True)
    ks = con.execute("SELECT k.start,k.end,s.value,k.gridX,k.gridY FROM CUPTI_ACTIVITY_KIND_KERNEL k JOIN StringIds s ON s.id=k.shortName "
                     "WHERE s.value LIKE 'tf_exl3_grouped%' ORDER BY k.start").fetchall()
    out = []; n = 0; layer = 0
    for s, e, nm, gx, gy in ks:
        if nm.endswith("_si"):
            layer = n % 48; n += 1; out.append(("gu", n // 48 if layer else (n - 1) // 48, layer, rows(gy), e - s))
        elif nm in ("tf_exl3_grouped_dec_1t", "tf_exl3_grouped_1"):
            out.append(("dn", (n - 1) // 48, layer, rows(gy if nm.endswith("1t") else gx), e - s))
    return out
A, B = load(sys.argv[1]), load(sys.argv[2])
sa = [(k, l, r) for k, f, l, r, _ in A]; sb = [(k, l, r) for k, f, l, r, _ in B]
print(f"calls A {len(A)}, B {len(B)}; identical (kind, layer, rows) sequence: {sa == sb}")
if sa != sb:
    m = 0
    while m < min(len(sa), len(sb)) and sa[m] == sb[m]: m += 1
    print(f"  the first {m} calls match: pairing those"); A, B = A[:m], B[:m]
agg = defaultdict(lambda: [[], []])
for a, b in zip(A, B):
    kind, _, layer, R, ta = a; tb = b[4]
    if R is None or R > 8: continue
    k2 = 2 * int((GU if kind == "gu" else DN)[layer])
    agg[(kind, k2, "R=1" if R == 1 else "R>=2")][0].append(ta); agg[(kind, k2, "R=1" if R == 1 else "R>=2")][1].append(tb)
    agg[(kind, "all", "")][0].append(ta); agg[(kind, "all", "")][1].append(tb)
print("| kind | k2 | rows | calls | A mean us | B mean us | A/B - 1 | median of paired (A-B)/B |")
print("| --- | --- | --- | ---: | ---: | ---: | ---: | ---: |")
for key in sorted(agg, key=str):
    a, b = agg[key]
    rel = sorted((x - y) / y for x, y in zip(a, b))
    print(f"| {key[0]} | {key[1]} | {key[2]} | {len(a)} | {st.mean(a)/1e3:.1f} | {st.mean(b)/1e3:.1f} | {100*(sum(a)/sum(b)-1):+.2f}% | {100*rel[len(rel)//2]:+.2f}% |")
