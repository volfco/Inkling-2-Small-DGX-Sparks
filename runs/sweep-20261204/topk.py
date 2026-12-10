#!/usr/bin/env python3
"""POST_ARM for run.sh (patch 0139, TF_INKLING2_TOPK_EXCHANGE): seeded top_k sampled replies, written to <arm>/topk.txt.

Serial x1: each of exact.py's six prompts at temperature 0.8, top_k 40, seed 4321 + i, 160 tokens, with and without
drafting; the reply's text sha and token sha (compare across arms: the flag must not change one id). Then an x4 burst
(4 concurrent top_k requests, 256 tokens) for aggregate tok/s only (concurrent-vs-solo shas are a known fork class).
Run from the recipe root; not -I (imports tools/client.py).
"""
import json
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import os
import sys
import time

sys.dont_write_bytecode = True
sys.path.insert(0, "tools")
import client  # noqa: E402
from exact import PROMPTS, text_sha  # noqa: E402

arm = sys.argv[1]
out = []


def ask(p, i, mt, salt, **extra):
    # A fixed salt per request, the same in every arm: each prompt is prefilled cold (no hit on exact.py's or an earlier
    # topk request's cache), since sampled replies depend on the prompt-cache hit length (2026-12-07: unsalted runs
    # gave identical "mismatches" on unrelated flags).
    return client.chat([{"role": "user", "content": p}], max_tokens=mt, thinking=False, temperature=0.8,
                       seed=4321 + i, top_k=40, top_p=1.0, min_p=0.0, cache_salt=f"topk-1207-{salt}", **extra)


def serial(draft, i, namespace="s"):
    r = ask(PROMPTS[i], i, 160, f"{namespace}{int(draft)}-{i}", return_token_ids=True,
            **({} if draft else {"draft": False}))
    return r, {"draft": draft, "case": i, "sha": r.token_sha, "cached": r.cached_tokens,
               "prompt_tokens": r.prompt_tokens, "widths": r.tensorfold.get("prefill_widths"),
               "token_ids": r.tensorfold.get("token_ids"), "prefill_s": r.prefill_seconds}


client.model_id()
if len(sys.argv) == 4 and sys.argv[2] == "--first":
    draft, i = map(int, sys.argv[3].split(","))
    if draft not in (0, 1) or not 0 <= i < len(PROMPTS):
        raise ValueError("use --first DRAFT,CASE with DRAFT=0/1 and a valid case index")
    _, row = serial(bool(draft), i, "first")
    Path(arm, "first-topk.json").write_text(json.dumps(row) + "\n")
    sys.exit(0)

records = []
for draft in (True, False):
    for i in range(len(PROMPTS)):
        r, row = serial(draft, i)
        records.append(row)
        toks = (r.usage or {}).get("completion_tokens")
        out.append(f"serial draft={int(draft)} #{i} text={text_sha(r)} tok={r.token_sha} n={toks} "
                   f"fin={r.finish_reason} s={r.seconds:.2f}")
Path(arm, "topk-serial.json").write_text(json.dumps(records, indent=2) + "\n")


def one(k, rep):
    return ask(PROMPTS[k], 100 + k, 256, f"x4-{k}" + (f"-r{rep}" if rep else ""))


for rep in range(int(os.environ.get("TOPK_BURST_REPS", "1"))):
    t0 = time.perf_counter()
    with ThreadPoolExecutor(max_workers=4) as pool:
        futures = [pool.submit(one, k, rep) for k in range(4)]
        res = [future.result() for future in futures]
    wall = time.perf_counter() - t0
    n = sum((r.usage or {}).get("completion_tokens", 0) for r in res if r)
    per = " ".join(f"{(r.usage or {}).get('completion_tokens', 0)}/{r.seconds:.2f}s" for r in res if r)
    out.append(f"x4 burst{'' if rep == 0 else f' rep{rep}'}: {n} tokens in {wall:.2f} s = {n / wall:.1f} tok/s"
               f" | per-stream {per} | {sum(r.seconds for r in res if r):.2f} stream-s, "
               f"{n / sum(r.seconds for r in res if r) * 4:.1f} tok/s by stream time")
open(os.path.join(arm, "topk.txt"), "w").write("\n".join(out) + "\n")
print("\n".join(out))
