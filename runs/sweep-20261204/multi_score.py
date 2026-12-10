#!/usr/bin/env python3
"""x2/x4 (multi cell) scoring by metrics, independent of trajectories (2026-12-05, patch 0098).

usage: python3 -I multi_score.py ARMDIR [ARMDIR ...]

For the multi cell (snapshot m1-count, else m1, to m2): engine step ms per generated token, tokens per round, drafted
and accepted tokens, the share of rounds with drafts (accept-depth counter, patch 0096), and paired aggregate tok/s
per stream count from multi.json. When trace.log and .logpos files are present (LOGGREP of VERIFY_TRACE lines), also
the shared holds and the shared verify forwards with drafts, by stream count.
"""
import json, os, re, sys
from collections import Counter


def load(path):
    m = {}
    for line in open(path):
        x = re.match(r"tensorfold:(\S+?)\s+([\d.e+-]+)$", line.strip())
        if x:
            m[x[1]] = float(x[2])
    return m


def main(d):
    a = "m1-count" if os.path.exists(os.path.join(d, "m1-count.txt")) else "m1"
    x, y = load(os.path.join(d, a + ".txt")), load(os.path.join(d, "m2.txt"))
    dl = {k: y[k] - x.get(k, 0) for k in y}
    tok, rounds = dl.get("generation_tokens_total", 0), dl.get("engine_rounds_total", 0)
    step = 1000 * dl.get("engine_step_seconds_sum", 0)
    drafted, acc = dl.get("mtp_drafted_total", 0), dl.get("mtp_accepted_total", 0)
    dr = dl.get("engine_accept_depth_rounds_total", 0)
    line = (f"{os.path.basename(d.rstrip('/')):8} tokens {tok:6.0f} rounds {rounds:5.0f} step ms/token {step / tok if tok else 0:6.3f} "
            f"tok/round {tok / rounds if rounds else 0:5.3f} drafted {drafted:5.0f} accepted {acc:5.0f} "
            f"rounds with drafts {100 * dr / rounds if rounds else 0:5.1f}%")
    try:
        runs = json.load(open(os.path.join(d, "multi.json")))["runs"]
        by = {}
        for r in runs:
            by.setdefault(r.get("streams"), []).append(round(r.get("aggregate_tok_s", 0), 1))
        line += "  agg tok/s " + " ".join(f"x{s}:{v}" for s, v in sorted(by.items(), key=lambda kv: kv[0] or 0))
    except (OSError, KeyError, ValueError):
        pass
    print(line)
    tp = os.path.join(d, "trace.log")
    if os.path.exists(tp) and os.path.exists(os.path.join(d, a + ".logpos")):
        p0, p1 = int(open(os.path.join(d, a + ".logpos")).read()), int(open(os.path.join(d, "m2.logpos")).read())
        holds, ver, wide = Counter(), Counter(), Counter()
        for l in open(tp).read().splitlines()[p0:p1]:
            if m := re.search(r"hold streams=(\d+)", l):
                holds[int(m[1])] += 1
            elif m := re.search(r"verify rows=(\d+) streams=(\d+)", l):
                s, r = int(m[2]), int(m[1])
                ver[s] += 1
                wide[s] += r > s
        print("          trace: shared verifies with drafts " + ", ".join(f"x{s} {wide[s]}/{ver[s]}" for s in sorted(ver) if s > 1)
              + "; holds by streams " + ", ".join(f"{s}:{n}" for s, n in sorted(holds.items())))


if __name__ == "__main__":
    for d in sys.argv[1:]:
        main(d)
