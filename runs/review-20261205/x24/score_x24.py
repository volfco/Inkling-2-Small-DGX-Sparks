#!/usr/bin/env python3
"""Score the x24.sh cells (NEXT.md item 1, step 1).

    python3 -I score_x24.py [dir]

Per cell, from the /metrics snapshots around it (m0, m1): generated tokens, drafted and accepted draft tokens, and the
request count (to catch foreign traffic). Production runs without ROUND_PROFILE, so there is no rounds counter:
stream-rounds are modelled as generated - accepted (each stream-round yields one verified token plus its accepted
drafts) [model]. From the JSON: aggregate tok/s per rep, and for multi cells each stream's token sha and text head,
so a slow aggregate can be told apart from a slow text. Stdlib only.
"""
import collections
import json
import os
import re
import statistics
import sys

D = sys.argv[1] if len(sys.argv) > 1 else os.path.dirname(os.path.abspath(__file__))
KEYS = {"generation_tokens_total": "gen", "spec_decode_num_draft_tokens_total": "drafted",
        "spec_decode_num_accepted_tokens_total": "accepted"}


def metrics(p):
    out = collections.Counter()
    for line in open(p):
        m = re.match(r"tensorfold:(\w+)(\{[^}]*\})? (\S+)", line)
        if not m:
            continue
        name, labels, v = m.groups()
        if name in KEYS:
            out[KEYS[name]] += float(v)
        if name == "requests_total" and labels and 'status="200"' in labels:
            out["requests"] += float(v)
    return out


CELLS = ["decode-x1-count", "decode-x1-code", "multi-x2-count", "multi-x4-count", "multi-x2-code", "multi-x4-code",
         "multi-x2-prose", "multi-x4-prose"]
print("| cell | tok/s per rep (aggregate for multi) | median | requests | generated | drafted / generated | "
      "accepted / drafted | tokens a stream-round [model] |")
print("| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |")
details = []
for c in CELLS:
    j = os.path.join(D, c + ".json")
    if not os.path.exists(j):
        continue
    d = json.load(open(j))
    m0, m1 = metrics(os.path.join(D, c + ".m0")), metrics(os.path.join(D, c + ".m1"))
    dm = {k: m1[k] - m0[k] for k in ("gen", "drafted", "accepted", "requests")}
    runs = d["runs"]
    if c.startswith("multi"):
        v = [r.get("aggregate_tok_s") for r in runs]
        for r in runs:
            for i, s in enumerate(r.get("per_stream", [])):
                details.append((c, r["rep"], i, s["sha"], s["finish"], s["completion_tokens"], s["head"]))
    else:
        v = [r.get("decode_tok_s") for r in runs]
        for r in runs:
            details.append((c, r["rep"], 0, (r.get("server") or {}).get("token_sha"), r.get("finish_reason"),
                            r.get("completion_tokens"), r.get("text", "")[:80]))
    v = [x for x in v if x]
    gen, dr, ac = dm["gen"], dm["drafted"], dm["accepted"]
    tsr = gen / (gen - ac) if gen > ac else float("nan")
    print(f"| {c} | {' / '.join(f'{x:.1f}' for x in v)} | {statistics.median(v):.1f} | {dm['requests']:.0f} | "
          f"{gen:.0f} | {dr / gen if gen else 0:.2f} | {ac / dr if dr else 0:.2f} | {tsr:.2f} |")

print("\nper stream (cell, rep, stream, token sha, finish, tokens, text head):")
shas = collections.defaultdict(collections.Counter)
for c, rep, i, sha, fin, n, head in details:
    shas[c][str(sha)[:8]] += 1
    print(f"  {c} r{rep} s{i} {str(sha)[:8]} {fin} {n} {head[:60]!r}")
print("\ndistinct texts a cell:", ", ".join(f"{c}: {len(v)}" for c, v in shas.items()))
