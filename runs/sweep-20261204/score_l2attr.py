#!/usr/bin/env python3
"""Score the l2attr group (NEXT.md §3 step 1): is the per-flag L2 attribution additive?

    python3 -I score_l2attr.py [out-r2/l2attr]

Per arm and x1 prompt (prose: m0/m1 + decode.json; code, count: m0-<p>/m1-<p> + decode-<p>.json, ROUND_PROFILE=1):
step ms a round (engine_step_seconds_sum / engine_rounds_total), rounds, decode tok/s median, and per-rep token shas
against ctll's (the flags are hints, so same bits are expected; this deployment's x1 greedy output is not fully
restart-deterministic, so a rep that forks is flagged and its prompt's round count shows how far it moved).
Then, per prompt: loss of each flag = (arm without it) - ctll, i.e. stage loss = pfonly - ctll, prefetch loss =
stageonly - ctll, both = l2off - ctll, and the kill line: |stage + prefetch - both| <= 0.3 ms, or the attribution is
not additive and the router-stage move is unsized. Count is the scoring prompt. Stdlib only.
"""
import json
import os
import re
import statistics
import sys

O = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(os.path.abspath(__file__)), "out-r2", "l2attr")
ARMS = ("ctll", "stageonly", "pfonly", "l2off")


def scrape(p):
    out = {}
    for line in open(p):
        m = re.match(r"tensorfold:(\w+) (\S+)$", line.strip())
        if m:
            out[m[1]] = float(m[2])
    return out


def cell(arm, p):
    A = os.path.join(O, arm)
    sfx = "" if p == "prose" else f"-{p}"
    j = os.path.join(A, f"decode{sfx}.json")
    if not os.path.exists(j):
        return None
    a, b = scrape(os.path.join(A, f"m0{sfx}.txt")), scrape(os.path.join(A, f"m1{sfx}.txt"))
    d = lambda k: b.get(k, 0) - a.get(k, 0)
    r = d("engine_rounds_total")
    runs = json.load(open(j))["runs"]
    return {"rounds": r, "step": 1000 * d("engine_step_seconds_sum") / r if r else float("nan"),
            "gen": d("generation_tokens_total"),
            "tps": statistics.median([x["decode_tok_s"] for x in runs if x.get("decode_tok_s")] or [float("nan")]),
            "sha": [(x.get("server") or {}).get("token_sha") for x in runs]}


res = {(a, p): cell(a, p) for a in ARMS for p in ("prose", "code", "count")}
for p in ("prose", "code", "count"):
    c = res[("ctll", p)]
    if not c:
        continue
    print(f"## {p}")
    print("  arm | step ms a round | rounds | tokens | decode tok/s | shas equal to ctll by rep")
    for a in ARMS:
        x = res[(a, p)]
        if not x:
            print(f"  {a} | (missing)")
            continue
        eq = "".join("=" if s and s == t else "x" for s, t in zip(x["sha"], c["sha"]))
        print(f"  {a} | {x['step']:.3f} | {x['rounds']:.0f} | {x['gen']:.0f} | {x['tps']:.2f} | {eq}")
    if all(res[(a, p)] for a in ARMS):
        s = res[("pfonly", p)]["step"] - c["step"]
        f = res[("stageonly", p)]["step"] - c["step"]
        b = res[("l2off", p)]["step"] - c["step"]
        gap = s + f - b
        print(f"  losses (ms a round): stage {s:+.3f}, prefetch {f:+.3f}, sum {s + f:+.3f}; both off {b:+.3f}; "
              f"sum - both {gap:+.3f} -> {'additive (within 0.3)' if abs(gap) <= 0.3 else 'NOT additive'}"
              + ("   <- scoring prompt" if p == "count" else ""))
