#!/usr/bin/env python3
"""Distinct experts a grouped call vs rows, from 0095's cumulative ucount.log (one line every 512 calls).
items (= distinct experts at decode: no expert carries > 16 members) is exact (sum_items); rows come from the
2-decimal pairs_per_call, so a window's R carries +-0.005 * calls / 512 / 8 of rounding: early windows are precise.
Fits items = 8 + b (R - 1) by least squares over windows in [lo, hi) calls with R <= rmax (drops prefill windows)."""
import re, sys
L = [l for l in open(sys.argv[1]) if 'exl3-ucount calls=' in l]
lo, hi, rmax = int(sys.argv[2]), int(sys.argv[3]), float(sys.argv[4])
prev = None; pts = []
for l in L:
    c = int(re.search(r'calls=(\d+)', l).group(1)); p = float(re.search(r'pairs_per_call=([\d.]+)', l).group(1))
    it = int(re.search(r'sum_items=(\d+)', l).group(1))
    if prev and lo <= c <= hi:
        dc = c - prev[0]; R = (c * p - prev[0] * prev[1]) / dc / 8; D = (it - prev[2]) / dc
        err = 0.005 * c / dc / 8
        if R <= rmax: pts.append((R, D, err))
    prev = (c, p, it)
num = sum((R - 1) * (D - 8) for R, D, _ in pts); den = sum((R - 1) ** 2 for R, _, _ in pts)
b = num / den
res = [D - 8 - b * (R - 1) for R, D, _ in pts]
import statistics as s
print(f"windows {len(pts)}, mean R {s.mean(R for R,_,_ in pts):.2f}, mean D {s.mean(D for _,D,_ in pts):.2f}, "
      f"slope b {b:.2f} experts a row (g = b/8 = {b/8:.3f}), residual sd {s.pstdev(res):.2f}, max R rounding {max(e for *_, e in pts):.3f}")
for R in (2, 3, 4, 5, 6): print(f"  R={R}: D = {8 + b * (R - 1):.1f}")
