#!/usr/bin/env python3
"""Patch 0097 nodraft check (2026-12-04): exact.py's prompt 5 with "draft": false gave 4c40824e8bf3 in every arm before
0097's PLAIN_WAIT arms and 751bfd6dfd73 in all three. On a fresh boot, send prompt 5 nodraft, nodraft, drafted, nodraft,
scraping the draft counters around each request, and print the token shas: a nodraft request whose counters move is
drafting; a sha that moves only after the drafted request is carry-over from it.
usage (on the head, from the recipe root): python3 runs/sweep-20261204/probe97.py   (not -I: imports tools/client.py)
"""
import os, re, sys, urllib.request
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "..", "tools"))
sys.dont_write_bytecode = True
import client  # noqa: E402

P5 = "A train leaves at 09:40 and arrives at 13:15. How long is the trip? Show the steps."
KEYS = ("mtp_drafted_total", "engine_draft_calls_total", "engine_rounds_total")


def counters():
    req = urllib.request.Request(os.environ["API_URL"] + "/metrics", headers={"Authorization": "Bearer " + os.environ.get("API_KEY", "")})
    out = {}
    for line in urllib.request.urlopen(req, timeout=15).read().decode().splitlines():
        m = re.match(r"tensorfold:(\w+)\s+([\d.e+-]+)$", line)
        if m and m[1] in KEYS:
            out[m[1]] = float(m[2])
    return out


def ask(**extra):
    return client.chat([{"role": "user", "content": P5}], max_tokens=160, thinking=False, temperature=0.0, seed=4321, **extra)


for label, extra in [("nodraft first", {"draft": False}), ("nodraft again", {"draft": False}), ("drafted", {}),
                     ("nodraft after drafted", {"draft": False})]:
    a = counters(); r = ask(**extra); b = counters()
    d = {k.split("_")[1]: int(b.get(k, 0) - a.get(k, 0)) for k in KEYS}
    print(f"{label:22} token_sha {(r.token_sha or '-')[:12]}  finish {r.finish_reason}  deltas {d}", flush=True)
