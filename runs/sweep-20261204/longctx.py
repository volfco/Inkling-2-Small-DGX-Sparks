#!/usr/bin/env python3
"""POST_ARM for run.sh (group lc, 2026-12-08; continue.md "Long contexts and mixed arrivals"). To <arm>/longctx.txt/.json.

  cold     a ~123K-token report, fresh salt each time, x2: TTFT, cached tokens (must be 0), prefill widths;
  repeat   the same report + a different question under the first cold request's salt: resumes from a logged cut;
  inject   3 greedy prose streams decode 512 tokens (ignore_eos); after 4 s a cold ~31K prompt arrives. The
           streams' event gaps before / during / after the prompt's prefill, and its TTFT.
Each step records the container's cgroup CPU time on both ranks (rank 1 over ssh), for 0134's follower host work.
Run from the recipe root.
"""
import json
import os
import subprocess
import sys
import threading
import time
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, "tools")
import client  # noqa: E402
from bench import prose  # noqa: E402

arm = sys.argv[1]
name = os.path.basename(arm.rstrip("/"))
C = os.environ.get("CONTAINER_NAME", "inkling2-small-tf")
W = os.environ.get("LC_WORKER", "colum@10.50.0.11")
DOC = prose(int(128000 / 0.82), "longctx-1208-doc")
MID = prose(int(32000 / 0.82), "longctx-1208-mid")
out, rows = [], []


def cpu():
    def one(cmd):
        try:
            txt = subprocess.run(cmd, capture_output=True, text=True, timeout=20).stdout
            return {l.split()[0]: int(l.split()[1]) for l in txt.splitlines() if l.split()[0] in ("usage_usec", "user_usec", "system_usec")}
        except Exception:  # noqa: BLE001
            return {}
    cat = ["docker", "exec", C, "cat", "/sys/fs/cgroup/cpu.stat"]
    return {"r0": one(cat), "r1": one(["ssh", "-o", "BatchMode=yes", W] + cat)}


def dcpu(a, b):
    return {r: round((b[r].get("usage_usec", 0) - a[r].get("usage_usec", 0)) / 1e6, 2) for r in ("r0", "r1") if a.get(r) and b.get(r)}


def ask(msgs, salt, max_tokens=8, **kw):
    c0 = cpu()
    r = client.chat(msgs, max_tokens=max_tokens, thinking=False, temperature=0.0, cache_salt=salt, **kw)
    c1 = cpu()
    tf = r.tensorfold or {}
    return {"prompt": r.prompt_tokens, "cached": r.cached_tokens, "ttft": tf.get("time_to_first_token"),
            "prefill_s": r.prefill_seconds, "widths": tf.get("prefill_widths"), "sha": r.token_sha,
            "seconds": round(r.seconds, 2), "cpu_s": dcpu(c0, c1)}


u = {"role": "user", "content": "Here is a long field report:\n\n" + DOC + "\n\nList its three main themes."}
for i in range(2):
    row = ask([u], f"lc-1208-{name}-cold{i}-{time.time_ns()}")
    rows.append({"step": f"cold{i}", **row})
    out.append(f"cold{i}   prompt {row['prompt']} cached {row['cached']} ttft {row['ttft']} prefill {row['prefill_s']} s "
               f"widths {str(row['widths'])[:80]} cpu {row['cpu_s']}")
salt = f"lc-1208-{name}-rep"
first = ask([u], salt)
rows.append({"step": "repeat-seed", **first})
q2 = {"role": "user", "content": "Here is a long field report:\n\n" + DOC + "\n\nGive the report a short title."}
row = ask([q2], salt)
rows.append({"step": "repeat", **row})
out.append(f"repeat  seed prompt {first['prompt']} ttft {first['ttft']}; repeat prompt {row['prompt']} cached {row['cached']} "
           f"ttft {row['ttft']} prefill {row['prefill_s']} s widths {str(row['widths'])[:80]} cpu {row['cpu_s']}")

# inject: 3 decoding streams, then a cold ~31K prompt
events = {k: [] for k in range(3)}
inj = {}


def stream(k):
    body = client.chat_body([{"role": "user", "content": f"Write a long story about a harbour town, part {k + 1}."}],
                            max_tokens=512, thinking=False, temperature=0.0, stream=True, ignore_eos=True,
                            cache_salt=f"lc-1208-{name}-s{k}")
    with client._open("/v1/chat/completions", body, 600) as resp:
        for line in resp:
            line = line.decode("utf-8", errors="replace").strip()
            if line.startswith("data:") and line[5:].strip() != "[DONE]":
                ch = json.loads(line[5:])
                if any((c.get("delta") or {}).get("content") for c in ch.get("choices") or []):
                    events[k].append(time.perf_counter())


def inject():
    time.sleep(4)
    inj["t0"] = time.perf_counter()
    r = ask([{"role": "user", "content": MID + "\n\nSummarise this in one line."}], f"lc-1208-{name}-inj-{time.time_ns()}")
    inj["t1"] = time.perf_counter()
    inj.update(r)


ths = [threading.Thread(target=stream, args=(k,)) for k in range(3)] + [threading.Thread(target=inject)]
for t in ths:
    t.start()
for t in ths:
    t.join()
t0, t1 = inj["t0"], inj["t1"]


def gaps(lo, hi):
    g = []
    for ev in events.values():
        g += [(b - a) * 1000 for a, b in zip(ev, ev[1:]) if lo <= b <= hi]
    g.sort()
    return {"n": len(g), "p50": round(g[len(g) // 2], 1) if g else None,
            "p95": round(g[int(0.95 * (len(g) - 1))], 1) if g else None, "max": round(g[-1], 1) if g else None}


ga = {"before": gaps(0, t0), "during": gaps(t0, t1), "after": gaps(t1, 1e18)}
rows.append({"step": "inject", **{k: v for k, v in inj.items() if k not in ("t0", "t1")}, "gaps_ms": ga,
             "inject_s": round(t1 - t0, 2)})
out.append(f"inject  prompt {inj['prompt']} cached {inj['cached']} ttft {inj['ttft']} ({t1 - t0:.2f} s wall) | stream gaps "
           + " | ".join(f"{k} p50 {v['p50']} p95 {v['p95']} max {v['max']} n {v['n']}" for k, v in ga.items()))
Path(arm, "longctx.json").write_text(json.dumps(rows, indent=1) + "\n")
Path(arm, "longctx.txt").write_text("\n".join(out) + "\n")
print("\n".join(out))
