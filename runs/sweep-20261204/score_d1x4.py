#!/usr/bin/env python3
"""Score x4 drafting arms from TF_INKLING2_VERIFY_TRACE (NEXT.md item 1, step 2: d1x4 against its control).

    python3 -I score_d1x4.py <arm dir> [...]      (each with trace.log, m1.logpos, m2.logpos, multi.json)

Multi cell only (trace lines between the m1 and m2 snapshots). For the shared verifies with streams=4:
  - trace ms a token (s==4 only, undercounts stragglers) = (sum of their verify ms + the ms of every hold whose
    next verify is one of them) / the x4 completion tokens in multi.json (the rows with streams == 4). Heterogeneous
    latching lets fast streams finish early, so this drops the straggler tail (streams<4 rounds) and reads low;
  - accurate x4 wall ms/tok = sum of multi window_s / sum of x4 completion_tokens (the rows with streams == 4);
  - window trace ms/tok (all streams) = all verify+hold ms in the window / all completion_tokens, compared against
    window wall ms/tok (all streams) = all window_s / all completion_tokens (the two should match);
  - verifies by total rows (share of 8-row verifies: d1x4 must be dominated by them, else the table did not force
    "all four at depth 1" and the arm says nothing);
  - verifies by streams (count, total s, avg rows) so straggler tails (streams<4) stand out;
  - holds by (streams held, depth);
  - aggregate tok/s per rep from multi.json.
Also, when multi-<p>.json and mx0-<p>/mx1-<p>.logpos exist (control-only cells), the same for each prompt p.
Stdlib only.
"""
import collections
import json
import os
import re
import statistics
import sys


def window(d, a, b):
    p0 = int(open(os.path.join(d, a + ".logpos")).read())
    p1 = int(open(os.path.join(d, b + ".logpos")).read())
    return open(os.path.join(d, "trace.log")).read().splitlines()[p0:p1]


def score(d, lines, mj, label):
    ver = collections.defaultdict(list)
    holds = collections.Counter()
    by_stream = collections.defaultdict(list)  # streams -> [(rows, ms)]
    vms = hms = 0.0
    allv = allh = 0.0
    pending = []
    for l in lines:
        if m := re.search(r"hold streams=(\d+) depth=(\d+) ms=([\d.]+)", l):
            pending.append((int(m[1]), int(m[2]), float(m[3])))
            allh += float(m[3])
        elif m := re.search(r"verify rows=(\d+) streams=(\d+) ms=([\d.]+)", l):
            r, s, ms = int(m[1]), int(m[2]), float(m[3])
            allv += ms
            by_stream[s].append((r, ms))
            if s == 4:
                ver[r].append(ms)
                vms += ms
                for h, dep, hm in pending:
                    hms += hm
                    holds[(h, dep)] += 1
            pending = []
    all_runs = json.load(open(mj))["runs"]
    runs = [r for r in all_runs if r.get("streams") == 4]
    tokens = sum(r.get("completion_tokens", 0) for r in runs)
    all_tokens = sum(r.get("completion_tokens", 0) for r in all_runs)
    x4_s = sum(r.get("window_s", 0.0) for r in runs)
    all_s = sum(r.get("window_s", 0.0) for r in all_runs)
    agg = [r.get("aggregate_tok_s") for r in runs]
    n = sum(len(v) for v in ver.values())
    if not n or not tokens:
        print(f"## {d} {label}: no x4 verifies or tokens")
        return
    print(f"## {d} {label}: {n} x4 verifies, {tokens} x4 tokens; aggregate tok/s per rep "
          + " / ".join(f"{x:.1f}" for x in agg if x))
    print(f"  trace ms a token (s==4 only, undercounts stragglers): {(vms + hms) / tokens:.3f} "
          f"(verify {vms / tokens:.3f} + holds {hms / tokens:.3f})")
    print(f"  accurate x4 wall ms/tok (multi window_s / completion_tokens, s==4): {1000 * x4_s / tokens:.3f}")
    print(f"  window trace ms/tok (all streams): {(allv + allh) / all_tokens:.3f} "
          f"vs window wall ms/tok (all streams): {1000 * all_s / all_tokens:.3f}")
    print("  verifies by rows (n, share, median ms): " + "; ".join(
        f"{r}: {len(v)}, {100 * len(v) / n:.0f}%, {statistics.median(v):.1f}" for r, v in sorted(ver.items())))
    print("  verifies by streams (count, total s, avg rows): " + "; ".join(
        f"{s}: {len(v)}, {sum(ms for _, ms in v) / 1000:.1f}s, "
        f"{statistics.mean(r for r, _ in v):.1f}" for s, v in sorted(by_stream.items()) if v))
    print("  holds before x4 verifies (held, depth): " + "; ".join(f"({h},{dep}): {c}" for (h, dep), c in sorted(holds.items())))


def main():
    for d in sys.argv[1:]:
        score(d, window(d, "m1", "m2"), os.path.join(d, "multi.json"), "prose")
        for f in sorted(os.listdir(d)):
            if m := re.fullmatch(r"multi-(\w+)\.json", f):
                p = m[1]
                if os.path.exists(os.path.join(d, f"mx0-{p}.logpos")):
                    score(d, window(d, f"mx0-{p}", f"mx1-{p}"), os.path.join(d, f), p)


if __name__ == "__main__":
    main()
