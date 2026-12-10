#!/usr/bin/env python3
"""POST_ARM for run.sh (0138 / 0141 question, 2026-12-07): does a reply change when the cache is dropped? To <arm>/cold.txt.

A fixed conversation (resume.py's ~6.7K-token report with fixed assistant turns: turn1, turn2, turn3, a divergent turn 2
and turn 2 again) is sent three ways, each request greedy no-draft and seeded top-k sampled:
  warm   one shared cache_salt, in order, so later turns resume from cached states (the normal path);
  cold   a fresh cache_salt for every request, so nothing can be restored (the cache dropped and cleared);
  cold2  the cold pass again with other fresh salts (cold-vs-cold repeatability on this boot).
warm == cold per turn means resuming does not change the reply; cold across arms shows whether the flag changes the
reply with no cache at all (the arm restarts first, so the cache starts empty). Also records cached tokens per request.
Run from the recipe root; not -I (imports tools/).
"""
import json
import os
import sys
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, "tools")
import client  # noqa: E402
from bench import prose  # noqa: E402

arm = sys.argv[1]
doc = prose(int(7000 / 0.82), "resume-1207-doc")
u1 = {"role": "user", "content": "Here is a long field report:\n\n" + doc + "\n\nSummarise its three main themes in one line each."}
a1 = {"role": "assistant", "content": "The report covers three themes."}
f2 = {"role": "user", "content": "Now list five words from the report that appear most often, comma separated."}
a2 = {"role": "assistant", "content": "time, work, number, place, day"}
f3 = {"role": "user", "content": "Write one sentence using all five of those words."}
d2 = {"role": "user", "content": "Instead, give the report a short title of at most six words."}
TURNS = [("turn1", [u1]), ("turn2", [u1, a1, f2]), ("turn3", [u1, a1, f2, a2, f3]), ("diverge2", [u1, a1, d2]),
         ("turn2-again", [u1, a1, f2])]
MODES = {"greedy": dict(temperature=0.0, draft=False), "sampled": dict(temperature=0.8, top_k=40, top_p=1.0, min_p=0.0)}


def ask(msgs, mode, salt):
    r = client.chat(msgs, max_tokens=64, thinking=False, seed=4321, cache_salt=salt, **MODES[mode])
    return {"sha": r.token_sha, "cached": r.cached_tokens, "widths": (r.tensorfold or {}).get("prefill_widths")}


client.model_id()
rows = []
for mode in MODES:
    for name, msgs in TURNS:  # warm: in order, one namespace
        rows.append({"pass": "warm", "mode": mode, "turn": name, **ask(msgs, mode, f"cold1207-warm-{mode}")})
    for p in ("cold", "cold2"):
        for name, msgs in TURNS:
            rows.append({"pass": p, "mode": mode, "turn": name, **ask(msgs, mode, f"cold1207-{p}-{mode}-{name}")})
Path(arm, "cold.json").write_text(json.dumps(rows, indent=2) + "\n")
out = []
for mode in MODES:
    for name, _ in TURNS:
        r = {x["pass"]: x for x in rows if x["mode"] == mode and x["turn"] == name}
        same = "same" if r["warm"]["sha"] == r["cold"]["sha"] else "DIFF"
        rep = "same" if r["cold"]["sha"] == r["cold2"]["sha"] else "DIFF"
        out.append(f"{mode:<7} {name:<12} warm={r['warm']['sha']} (cached {r['warm']['cached']}) cold={r['cold']['sha']} "
                   f"(cached {r['cold']['cached']}) warm-vs-cold={same} cold-vs-cold2={rep}")
open(os.path.join(arm, "cold.txt"), "w").write("\n".join(out) + "\n")
print("\n".join(out))
