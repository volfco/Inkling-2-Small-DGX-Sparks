#!/usr/bin/env python3
"""POST_ARM for run.sh (b142s, 0138 follow-up): is a resume at the 11-token cut bit-equal to a cold pass of the same
prompt under STABLE_PREFILL, undrafted and drafted? To <arm>/splitcheck.txt.

For 3 short prose prompts P_i: cold = P_i under a fresh cache_salt (cuts 11, L-12, 1 from 0); resumed = a salt first
primed by another prompt Q_i (keeps the 11-token state), then P_i under it (resumes 11, passes L-12, 1). Each with
draft=False and with the server's default drafting; greedy, 128 tokens. Records cached tokens, widths and token sha.
Set REQUIRE_SPLIT_EQUAL=1 to fail on missing cold/resumed coverage or unequal token hashes.
Run from the recipe root; imports tools/.
"""
import os
import sys
from pathlib import Path
from uuid import uuid4

sys.dont_write_bytecode = True
sys.path.insert(0, "tools")
import client  # noqa: E402
from bench import DECODE_PROMPTS  # noqa: E402

arm = sys.argv[1]
P = DECODE_PROMPTS["prose"]
out = []
require_equal = os.environ.get("REQUIRE_SPLIT_EQUAL") == "1"
tag = f"-{uuid4().hex}" if require_equal else ""
failed = False
client.model_id()


def ask(text, salt, mode, n=128):
    kw = {"draft": False} if mode == "nodraft" else {}
    r = client.chat([{"role": "user", "content": text}], max_tokens=n, thinking=False, temperature=0.0, seed=4321,
                    cache_salt=salt + tag, stream=True, **kw)
    return r


for i in range(3):
    for mode in ("nodraft", "draft"):
        c = ask(P + f"sc-{i}", f"sc-cold-{i}-{mode}", mode)
        ask(P + f"prime-{i}", f"sc-warm-{i}-{mode}", mode, n=1)
        w = ask(P + f"sc-{i}", f"sc-warm-{i}-{mode}", mode)
        matched = c.token_sha == w.token_sha
        covered = c.cached_tokens == 0 and w.cached_tokens == 11
        failed |= not (covered and matched)
        same = "same" if matched else "DIFF"
        out.append(f"{i} {mode:<7} cold cached {c.cached_tokens} {c.tensorfold.get('prefill_widths')} {c.token_sha} | "
                   f"resumed cached {w.cached_tokens} {w.tensorfold.get('prefill_widths')} {w.token_sha} -> {same}")
Path(arm, "splitcheck.txt").write_text("\n".join(out) + "\n")
print("\n".join(out))
if require_equal and failed:
    raise SystemExit("splitcheck requires equal token hashes for a cold request and an 11-token resume in every cell")
