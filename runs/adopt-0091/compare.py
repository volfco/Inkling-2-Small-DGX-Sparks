#!/usr/bin/env python3
"""Post-deploy check for 0091: every x1 cell's token sha must equal runs/adopt-0098's (same cells, salt sweep1204), since
0091 only touches the non-RoCE path production never takes. Also decode tok/s side by side and exact.py's sha table.

    python3 -I runs/adopt-0091/compare.py
"""
import json
import os
import re

R = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
bad = 0
for p in ("prose", "code", "count"):
    a = json.load(open(os.path.join(R, "adopt-0098", f"decode-{p}.json")))["runs"]
    b = json.load(open(os.path.join(R, "adopt-0091", f"decode-{p}.json")))["runs"]
    sa = [(r.get("server") or {}).get("token_sha") for r in a]
    sb = [(r.get("server") or {}).get("token_sha") for r in b]
    same = sa == sb and all(sa)
    bad += not same
    ta = [round(r.get("decode_tok_s") or 0, 1) for r in a]
    tb = [round(r.get("decode_tok_s") or 0, 1) for r in b]
    print(f"{p}: shas {'equal' if same else 'DIFFER'} ({[str(s)[:8] for s in sb]}); tok/s adopt98 {ta} adopt91 {tb}")
# exact.py fails on two pre-existing classes (draft vs no-draft, concurrent vs alone; continue.md), so the test is that
# its per-prompt sha table (serial / nodraft / conc) is the same as pre-0091 production's, not a PASS. The table depends
# on what ran before it (measured 2026-12-06: after x2/x4 cells, as in adopt-0098 and ctld, one variant; after x1 cells
# only, as here and in ctll/stageonly/pfonly/l2off, another; even nodraft prompt 5 moves), so the reference is ctll from
# the same window: pre-0091 production, x1 cells only, then exact.py.
def table(d):
    return [l.split()[:4] for l in open(os.path.join(R, d, "exact.txt")) if re.match(r"\s*\d+\s+[0-9a-f]{12}\s", l)]
ta, tb = table("sweep-20261204/out-r2/l2attr/ctll"), table("adopt-0091")
same = [r[:3] for r in ta] == [r[:3] for r in tb] and len(ta) > 0   # serial and nodraft: deterministic
bad += not same
conc = sum(x[3] == y[3] for x, y in zip(ta, tb))
print(f"exact.py sha table ({len(tb)} prompts): serial+nodraft {'equal to ctll (pre-0091, same history)' if same else 'DIFFER'}; "
      f"conc equal on {conc}/{len(tb)} (timing-dependent, not part of the verdict)")
if ta != tb:
    for x, y in zip(ta, tb):
        print("  ", x, "->", y)
print("VERDICT:", "same bits" if not bad else f"{bad} cell(s) differ: investigate before keeping 0091")
