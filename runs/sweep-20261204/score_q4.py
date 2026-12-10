#!/usr/bin/env python3
"""Score the q4 group (ctlq vs q4off): DSpark acceptance by draft depth, INT4 vs 8-bit drafter.

    python3 -I score_q4.py [out-q4]

From each arm's m0.txt/m1.txt (the x1 prose cell, ROUND_PROFILE=1 + 0106 counters): per depth d (depth="0" is draft
depth 1) the rounds that proposed a row at that depth and the rounds whose accepted path reached it; acceptance =
accepted / proposed, with a binomial standard error. Also rounds, tokens a round, accepted/drafted, and draft and
verify ms a round: q4off must show a larger draft ms a round (8-bit doubles the hold's bytes), or the flag never
engaged and the arm is void. Plus env.txt's DSPARK flags and the decode tok/s per rep. Stdlib only.
"""
import json
import math
import os
import re
import sys

O = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(os.path.abspath(__file__)), "out-q4")


def metrics(p):
    out = {}
    for line in open(p):
        m = re.match(r'tensorfold:(\w+)(?:\{depth="(\d+)"\})? (\S+)', line)
        if m:
            name, d, v = m.groups()
            out[(name, int(d) if d else None)] = float(v)
    return out


def delta(a, b, k, d=None):
    return b.get((k, d), 0) - a.get((k, d), 0)


arms = [a for a in ("ctlq", "q4off") if os.path.isdir(os.path.join(O, a))]
res = {}
for a in arms:
    A = os.path.join(O, a)
    m0, m1 = metrics(os.path.join(A, "m0.txt")), metrics(os.path.join(A, "m1.txt"))
    r = delta(m0, m1, "engine_rounds_total")
    gen = delta(m0, m1, "generation_tokens_total")
    dr = delta(m0, m1, "spec_decode_num_draft_tokens_total")
    ac = delta(m0, m1, "spec_decode_num_accepted_tokens_total")
    ds = delta(m0, m1, "engine_draft_seconds_sum")
    vs = delta(m0, m1, "engine_verify_seconds_sum")
    depth = []
    for d in range(12):
        p = delta(m0, m1, "engine_accept_depth_proposed", d)
        q = delta(m0, m1, "engine_accept_depth_accepted", d)
        if p:
            depth.append((d + 1, p, q))
    env = open(os.path.join(A, "env.txt")).read() if os.path.exists(os.path.join(A, "env.txt")) else ""
    flags = sorted(set(re.findall(r"TF_INKLING2_DSPARK\w*=\S*", env)))
    tps = []
    if os.path.exists(os.path.join(A, "decode.json")):
        tps = [x.get("decode_tok_s") for x in json.load(open(os.path.join(A, "decode.json")))["runs"]]
        fins = [x.get("finish_reason") for x in json.load(open(os.path.join(A, "decode.json")))["runs"]]
    else:
        fins = []
    res[a] = depth
    print(f"## {a}: env {flags or '(no DSPARK flags set)'}")
    print(f"  rounds {r:.0f}, generated {gen:.0f}, tokens a round {gen / r if r else float('nan'):.3f}, "
          f"accepted/drafted {ac:.0f}/{dr:.0f} = {ac / dr if dr else float('nan'):.3f}")
    print(f"  draft ms a round {1000 * ds / r if r else float('nan'):.2f}, verify ms a round {1000 * vs / r if r else float('nan'):.2f}")
    if tps:
        tps = [t for t in tps if t]
        print(f"  decode tok/s: n={len(tps)} mean {sum(tps) / len(tps):.2f}; finish: "
              f"{ {f: fins.count(f) for f in set(fins)} }")
    print("  depth | proposed | accepted | acceptance (se)")
    for d, p, q in depth[:6]:
        acc = q / p
        print(f"  {d} | {p:.0f} | {q:.0f} | {acc:.4f} ({math.sqrt(acc * (1 - acc) / p):.4f})")
if len(res) == 2:
    print("\n## q4off - ctlq, by depth (pp, se)")
    c = {d: (p, q) for d, p, q in res["ctlq"]}
    for d, p, q in res["q4off"][:6]:
        if d in c:
            pc, qc = c[d]
            a1, a0 = q / p, qc / pc
            se = math.sqrt(a1 * (1 - a1) / p + a0 * (1 - a0) / pc)
            print(f"  depth {d}: {100 * (a1 - a0):+.2f} pp ({100 * se:.2f})")
