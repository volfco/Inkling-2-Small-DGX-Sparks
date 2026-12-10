#!/usr/bin/env python3
"""Score the unlatch2 group: 0109 (unl2) against its same-window control (ctlu2) on x2/x4 prose, code and count.

    python3 -I score_unlatch2.py [out-unlatch2]

Per prompt (multi.json = prose, multi-code.json, multi-count.json) and stream count: each rep's aggregate tok/s, the
mean, and the rep-paired change (rep i against the control's rep i, since rep position alone moves x2/x4), plus
requests with errors. Kill line (arms.txt): no prompt gains >= 5% at x2 or x4. Stdlib only.
"""
import json
import os
import sys

O = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(os.path.abspath(__file__)), "out-unlatch2")
C, T = "ctlu2", "unl2"


def load(arm, f):
    p = os.path.join(O, arm, f)
    if not os.path.exists(p):
        return {}
    out = {}
    for r in json.load(open(p))["runs"]:
        out.setdefault(r.get("streams"), {})[r.get("rep")] = (r.get("aggregate_tok_s"), len(r.get("errors") or []))
    return out


print("| prompt | streams | ctlu2 tok/s by rep | unl2 tok/s by rep | mean change | paired change by rep |")
print("| --- | ---: | --- | --- | ---: | --- |")
for p, f in (("prose", "multi.json"), ("code", "multi-code.json"), ("count", "multi-count.json")):
    c, t = load(C, f), load(T, f)
    for n in sorted(set(c) | set(t)):
        cr, tr = c.get(n, {}), t.get(n, {})
        cv = [cr[k][0] for k in sorted(cr) if cr[k][0]]
        tv = [tr[k][0] for k in sorted(tr) if tr[k][0]]
        pair = [100 * (tr[k][0] / cr[k][0] - 1) for k in sorted(set(cr) & set(tr)) if cr[k][0] and tr[k][0]]
        mc = 100 * (sum(tv) / len(tv)) / (sum(cv) / len(cv)) - 100 if cv and tv else float("nan")
        err = sum(x[1] or 0 for x in list(cr.values()) + list(tr.values()))
        print(f"| {p} | {n} | {' / '.join(f'{x:.1f}' for x in cv)} | {' / '.join(f'{x:.1f}' for x in tv)} | "
              f"{mc:+.1f}% | {' / '.join(f'{x:+.1f}' for x in pair)}{'  ERRORS ' + str(err) if err else ''} |")
