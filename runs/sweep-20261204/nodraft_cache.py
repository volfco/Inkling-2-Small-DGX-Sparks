#!/usr/bin/env python3
"""Prompt 5's replies and prompt-cache hits at a point in a bench sequence (2026-12-05, the 0097 nodraft question).

usage: python3 nodraft_cache.py ARMDIR   (run.sh PRE_EXACT / POST_ARM; not -I: imports tools/client.py)
After run.sh's full sequence, prompt 5's "draft": false reply read 751bfd6dfd73 (= its serial) in every arm with
TF_INKLING2_PLAIN_WAIT set and 4c40824e8bf3 without it. This sends exact.py's prompt 5, with exact.py's parameters,
nodraft first, then drafted, then nodraft again. Per request it prints the token sha, cached prompt tokens and the
drafted-token delta, so a cache hit can be told from a fresh prefill.
"""
import os, re, sys, urllib.request
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "tools"))
sys.dont_write_bytecode = True
import client  # noqa: E402

P5 = "A train leaves at 09:40 and arrives at 13:15. How long is the trip? Show the steps."


def drafted():
    req = urllib.request.Request(os.environ["API_URL"] + "/metrics", headers={"Authorization": "Bearer " + os.environ.get("API_KEY", "")})
    for line in urllib.request.urlopen(req, timeout=15).read().decode().splitlines():
        if line.startswith("tensorfold:spec_decode_num_draft_tokens_total "):
            return float(line.split()[1])
    return 0.0


for label, extra in [("nodraft", {"draft": False}), ("drafted", {}), ("nodraft again", {"draft": False})]:
    a = drafted()
    r = client.chat([{"role": "user", "content": P5}], max_tokens=160, thinking=False, temperature=0.0, seed=4321, **extra)
    print(f"{label:14} token_sha {(r.token_sha or '-')[:12]}  prompt {r.prompt_tokens} cached {r.cached_tokens}  "
          f"drafted {int(drafted() - a)}  finish {r.finish_reason}", flush=True)
