#!/usr/bin/env python3
"""POST_ARM for run.sh (b142f, 0138 follow-up): many separate conversations, each revisited, at a fixed prompt-cache budget.

Writes <arm>/multiconv.json (one record a request: phase, conversation, turn, prompt tokens, cached tokens, prefill
widths, TTFT) and <arm>/multiconv.txt (per phase: deep resumes = later turns resumed past the shared 11-token prefix,
shallow resumes, TTFT sums). Also keeps every rank-0 prompt-cache log line of the whole arm (allcache.log): mem.py
keeps only six and the logs go at the next restart.

Phases (each its own documents, one shared cache_salt so conversations share the template prefix as in production):
  rr3   3 conversations x 3 turns, serial round-robin (A1 B1 C1 A2 B2 C2 A3 B3 C3)
  rr8   8 conversations x 3 turns, serial round-robin
  c4x8  8 conversations x 3 turns, each turn's 8 requests 4 at a time
Turn prompts are fixed (fixed assistant replies), so every arm sends the same tokens. Greedy, 8 new tokens.
Run from the recipe root; imports tools/.
"""
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor

sys.dont_write_bytecode = True
sys.path.insert(0, "tools")
import client  # noqa: E402
from bench import prose, DECODE_PROMPTS  # noqa: E402

arm = sys.argv[1]
env = dict(re.findall(r"^([A-Z0-9_]+)=(.*)$", open(".env").read(), re.M))
c = env.get("CONTAINER_NAME", "inkling2-small-tf")
SALT = os.environ.get("MC_SALT", "mc-1208")
PAT = "prompt cache|kept state|kept nothing|SnapshotStale|restore of"


def log_lines():
    o = subprocess.run(f"docker logs {c} 2>&1 | grep -E '{PAT}'", shell=True, capture_output=True, text=True).stdout
    return o.splitlines()


pre = log_lines()
Path(arm, "allcache-pre.log").write_text("\n".join(pre) + "\n")

QUESTIONS = ["Summarise its three main themes in one line each.",
             "Now list five words from the report that appear most often, comma separated.",
             "Write one sentence using all five of those words."]
REPLIES = ["The report covers three themes.", "time, work, number, place, day"]


def convs(phase, n):
    out = []
    for i in range(n):
        tokens = 4000 + (4000 * i) // max(1, n - 1)
        doc = prose(int(tokens / 0.82), f"mc-{phase}-{i}")
        out.append("Here is a long field report:\n\n" + doc + "\n\n")
    return out


def messages(doc, turn):
    m = [{"role": "user", "content": doc + QUESTIONS[0]}]
    for t in range(1, turn + 1):
        m += [{"role": "assistant", "content": REPLIES[t - 1]}, {"role": "user", "content": QUESTIONS[t]}]
    return m


records = []


def ask(phase, i, turn, doc):
    t0 = time.time()
    r = client.chat(messages(doc, turn), max_tokens=8, thinking=False, temperature=0.0, seed=4321, cache_salt=SALT,
                    stream=True)
    rec = {"phase": phase, "conv": i, "turn": turn + 1, "prompt": (r.usage or {}).get("prompt_tokens"),
           "cached": r.cached_tokens, "widths": r.tensorfold.get("prefill_widths"), "ttft_s": r.first_token_s,
           "wall_s": time.time() - t0, "t": t0}
    records.append(rec)
    return rec


client.model_id()
for phase, n, workers in (("rr3", 3, 1), ("rr8", 8, 1), ("c4x8", 8, 4)):
    docs = convs(phase, n)
    for turn in range(3):
        if workers == 1:
            for i, d in enumerate(docs):
                ask(phase, i, turn, d)
        else:
            with ThreadPoolExecutor(workers) as ex:
                list(ex.map(lambda a: ask(phase, a[0], turn, a[1]), enumerate(docs)))

lines = []
for phase in ("rr3", "rr8", "c4x8"):
    rs = [r for r in records if r["phase"] == phase]
    later = [r for r in rs if r["turn"] > 1]
    deep = [r for r in later if (r["cached"] or 0) > 11]
    shallow = [r for r in rs if (r["cached"] or 0) == 11]
    first = [r for r in rs if r["turn"] == 1]
    lines.append(f"{phase:<5} requests {len(rs)}: later turns deep-resumed {len(deep)}/{len(later)}, resumed at 11 {len(shallow)}, "
                 f"ttft later turns {sum(r['ttft_s'] or 0 for r in later):.2f} s, first turns {sum(r['ttft_s'] or 0 for r in first):.2f} s, "
                 f"cached tokens {sum(r['cached'] or 0 for r in rs)}")
    for r in rs:
        lines.append(f"  {r['conv']}.{r['turn']} prompt {r['prompt']} cached {r['cached']} widths {r['widths']} ttft {r['ttft_s']:.2f}")
def running():
    import urllib.request
    req = urllib.request.Request(os.environ.get("API_URL", "http://127.0.0.1:8000") + "/metrics",
                                 headers={"Authorization": "Bearer " + os.environ.get("API_KEY", "")})
    try:
        text = urllib.request.urlopen(req, timeout=10).read().decode()
    except Exception as e:  # noqa: BLE001
        return f"scrape failed: {e}"
    return ";".join(x for x in text.splitlines() if x.startswith(("tensorfold:requests_running", "tensorfold:requests_waiting")))


lines.append("before nd: " + running())
# Undrafted prose: one token a round, so decode tok/s is the per-round time whatever the drafter would accept.
for rep in range(3):
    r = client.chat([{"role": "user", "content": DECODE_PROMPTS["prose"] + f"nd-{rep}"}], max_tokens=128, thinking=False,
                    temperature=0.0, seed=4321, draft=False, cache_salt=f"{SALT}-nd", stream=True)
    n = (r.usage or {}).get("completion_tokens") or 0
    rate = (n - 1) / (r.seconds - r.first_token_s) if n > 1 and r.first_token_s else None
    records.append({"phase": "nd", "rep": rep, "prompt": (r.usage or {}).get("prompt_tokens"), "cached": r.cached_tokens,
                    "widths": r.tensorfold.get("prefill_widths"), "tokens": n, "decode_tok_s": rate, "sha": r.token_sha})
    lines.append(f"nd.{rep} prompt {records[-1]['prompt']} cached {r.cached_tokens} widths {records[-1]['widths']} "
                 f"tokens {n} decode {rate or 0:.2f} tok/s sha {r.token_sha}")
# Drafted prose on 8 more prompts, each cold (its own salt): the arms' prompt splits differ (controls [L-1, 1], the
# stable plan [11, L-12, 1]), so the trajectories do too; the mean over 8 says whether the split biases acceptance.
for i in range(8):
    r = client.chat([{"role": "user", "content": DECODE_PROMPTS["prose"] + f"pv-{i}"}], max_tokens=128, thinking=False,
                    temperature=0.0, seed=4321, cache_salt=f"{SALT}-pv-{i}", stream=True)
    n = (r.usage or {}).get("completion_tokens") or 0
    rate = (n - 1) / (r.seconds - r.first_token_s) if n > 1 and r.first_token_s else None
    records.append({"phase": "pv", "rep": i, "prompt": (r.usage or {}).get("prompt_tokens"), "cached": r.cached_tokens,
                    "widths": r.tensorfold.get("prefill_widths"), "tokens": n, "decode_tok_s": rate, "sha": r.token_sha,
                    "drafts": r.tensorfold.get("drafts")})
    lines.append(f"pv.{i} prompt {records[-1]['prompt']} cached {r.cached_tokens} widths {records[-1]['widths']} "
                 f"tokens {n} decode {rate or 0:.2f} tok/s sha {r.token_sha} drafts {records[-1]['drafts']}")
pv = [x["decode_tok_s"] for x in records if x["phase"] == "pv" and x["decode_tok_s"]]
lines.append(f"pv mean decode {sum(pv) / max(1, len(pv)):.2f} tok/s over {len(pv)}")
post = log_lines()
Path(arm, "allcache.log").write_text("\n".join(post) + "\n")
lines.append("last cache line: " + next((x for x in reversed(post) if "prompt cache:" in x), ""))
Path(arm, "multiconv.json").write_text(json.dumps(records, indent=1) + "\n")
Path(arm, "multiconv.txt").write_text("\n".join(lines) + "\n")
print("\n".join(lines))
