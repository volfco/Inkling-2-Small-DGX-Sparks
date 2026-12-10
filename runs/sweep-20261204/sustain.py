#!/usr/bin/env python3
"""Sustained decode benchmark (continue.md queue items 1 and 3, 2026-12-08). To OUTDIR/sustain-<tag>.{txt,json}.

The x4 bursts in topk.py measure how long it takes four natural-length replies to drain: streams end at 88-201
tokens, so most of a burst runs below width 4. This driver keeps W slots busy and reports three cells per width:
  eos    W requests at once, natural EOS, max_tokens 512 (the old burst, kept for comparison);
  eq     W requests at once, ignore_eos, max_tokens EQ_TOKENS (every stream emits the same count);
  timed  W workers for DURATION seconds; each worker replaces its finished request at once (ignore_eos, lengths from a
         fixed seeded sequence of 256/384/512), so W streams stay active until the window closes.
Per request: completion tokens, finish reason, error, client time to first visible event, and gaps between visible
SSE events (an event may carry several accepted draft tokens, so the gaps are what a client sees, not per-token server
times: the server reports no per-token timestamps, only tokens_per_second/seconds per reply, which are kept too).
Active streams: the client's in-flight count and the server's tensorfold:requests_running, sampled every 0.25 s.

Slot kinds (--mix, a pattern repeated over the W slots, e.g. g,g,g,t):
  g greedy (T 0)             t top-k eligible (T 0.8, top_k 40, top_p 1, min_p 0; 0139's exchange path)
  f top-p fallback (T 0.8, top_p 0.95)                 s greedy json_schema (natural length; validity checked)
Seeds and salts depend only on (tag-free) slot and request index, so arms replay the same request sequence.

Usage (from the recipe root; not -I, imports tools/):
  python3 runs/sweep-20261204/sustain.py OUTDIR [--tag T] [--widths 4,6,8] [--cells eos,eq,timed] [--mix g]
         [--draft 1|0] [--suite prose|code] [--duration 90] [--eq-tokens 384]
"""
import argparse
import json
import os
import random
import statistics
import sys
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, "tools")
import client  # noqa: E402

PROSE = [
    "Write a detailed account of how a small coastal town prepares for and recovers from a winter storm.",
    "Explain, in plain language and with examples, how a household budget can be built and kept for a year.",
    "Describe the history of the bicycle from its invention to modern electric models, era by era.",
    "Write a long letter from a lighthouse keeper to a friend describing a year of work at the light.",
    "Explain how bread rises, covering yeast, gluten, temperature and timing, for a beginner baker.",
    "Describe a walking tour of an imaginary old city, street by street, with its buildings and markets.",
    "Explain how weather forecasts are made, from observations to models to the forecast on the news.",
    "Write a story about two neighbours who build a shared garden over one spring and summer.",
]
CODE = [
    "Write a Python module implementing an LRU cache class with get, put, delete and resize, with docstrings and tests.",
    "Write a C function library for a growable byte buffer: init, append, insert, remove, free, with comments.",
    "Write a JavaScript event emitter class with on, off, once and emit, plus usage examples.",
    "Write a Rust struct for a fixed-capacity ring buffer with push, pop, iter and tests.",
    "Write a Python command-line tool that counts words per file in a directory tree, with argparse and tests.",
    "Write a Go HTTP handler that serves a JSON list of items with pagination and input validation.",
    "Write a SQL schema for a library system (books, members, loans) with indexes and example queries.",
    "Write a Python implementation of Dijkstra's algorithm on an adjacency list, with type hints and tests.",
]
SCHEMA = {"type": "object", "additionalProperties": False, "required": ["name", "severity", "cves", "steps"],
          "properties": {"name": {"type": "string"},
                         "severity": {"type": "string", "enum": ["low", "medium", "high", "critical"]},
                         "cves": {"type": "array", "items": {"type": "string"}, "maxItems": 3},
                         "steps": {"type": "array", "items": {"type": "string"}, "maxItems": 4}}}
SCHEMA_PROMPTS = ["Summarise the Log4Shell vulnerability as JSON.",
                  "Describe a SQL injection finding in a login form as JSON.",
                  "Report an exposed S3 bucket misconfiguration as JSON."]
LENGTHS = [256, 384, 512]

ap = argparse.ArgumentParser()
ap.add_argument("out")
ap.add_argument("--tag", default="")
ap.add_argument("--widths", default="4,6,8")
ap.add_argument("--cells", default="eos,eq,timed")
ap.add_argument("--mix", default="g")
ap.add_argument("--draft", type=int, default=1)
ap.add_argument("--suite", default="prose", choices=["prose", "code"])
ap.add_argument("--duration", type=float, default=90.0)
ap.add_argument("--eq-tokens", type=int, default=384)
args = ap.parse_args()
MIX = args.mix.split(",")
assert all(k in "gtfs" and len(k) == 1 for k in MIX), args.mix
PROMPTS = PROSE if args.suite == "prose" else CODE
MODEL = client.model_id()
tag = args.tag or f"{args.suite}-d{args.draft}-{args.mix.replace(',', '')}"


def body_for(kind, slot, n, max_tokens, ignore_eos):
    prompt = (SCHEMA_PROMPTS[n % 3] if kind == "s" else PROMPTS[(slot * 3 + n) % len(PROMPTS)])
    b = client.chat_body([{"role": "user", "content": prompt}], max_tokens=max_tokens, thinking=False,
                         temperature=0.0, stream=True, seed=7000 + slot * 1000 + n,
                         cache_salt=f"sustain-1208-{args.suite}-{kind}-{slot}-{n}")
    if kind == "t":
        b.update(temperature=0.8, top_k=40, top_p=1.0, min_p=0.0)
    elif kind == "f":
        b.update(temperature=0.8, top_p=0.95)
    elif kind == "s":
        b["response_format"] = {"type": "json_schema", "json_schema": {"name": "finding", "schema": SCHEMA, "strict": True}}
        b["max_tokens"] = 256
    if ignore_eos and kind != "s":
        b["ignore_eos"] = True
    if not args.draft:
        b["draft"] = False
    return b


inflight = 0
lock = threading.Lock()


def run_one(kind, slot, n, max_tokens, ignore_eos, t_origin):
    global inflight
    body = body_for(kind, slot, n, max_tokens, ignore_eos)
    rec = {"kind": kind, "slot": slot, "n": n, "max_tokens": body["max_tokens"], "ignore_eos": bool(body.get("ignore_eos"))}
    events, content, usage, tf, fin = [], "", {}, {}, None
    with lock:
        inflight += 1
    t0 = time.perf_counter()
    rec["start"] = t0 - t_origin
    try:
        with client._open("/v1/chat/completions", body, 3600) as resp:
            for line in resp:
                line = line.decode("utf-8", errors="replace").strip()
                if not line.startswith("data:"):
                    continue
                data = line[5:].strip()
                if data == "[DONE]":
                    break
                chunk = json.loads(data)
                if "error" in chunk:
                    raise client.ApiError(str(chunk["error"])[:300])
                if isinstance(chunk.get("usage"), dict):
                    usage = chunk["usage"]
                if isinstance(chunk.get("tensorfold"), dict):
                    tf = chunk["tensorfold"]
                for ch in chunk.get("choices") or []:
                    d = ch.get("delta") or {}
                    txt = (d.get("content") or "") + (d.get("reasoning_content") or d.get("reasoning") or "")
                    if txt:
                        events.append(time.perf_counter() - t0)
                        content += d.get("content") or ""
                    if ch.get("finish_reason"):
                        fin = ch["finish_reason"]
    except Exception as exc:  # noqa: BLE001 - recorded, not raised: one failure must not end the cell
        rec["error"] = f"{type(exc).__name__}: {str(exc)[:200]}"
    finally:
        with lock:
            inflight -= 1
    rec["end"] = time.perf_counter() - t_origin
    rec["tokens"] = usage.get("completion_tokens", 0)
    rec["finish"] = fin
    rec["events"] = len(events)
    rec["first_s"] = events[0] if events else None
    gaps = [b - a for a, b in zip(events, events[1:])]
    rec["gaps_ms"] = [round(g * 1000, 2) for g in gaps]
    rec["server_tok_s"] = tf.get("tokens_per_second")
    rec["server_s"] = tf.get("seconds")
    rec["token_sha"] = tf.get("token_sha")
    if kind == "s":
        try:
            o = json.loads(content)
            rec["schema_valid"] = set(SCHEMA["required"]) <= set(o) and o["severity"] in SCHEMA["properties"]["severity"]["enum"]
        except Exception:  # noqa: BLE001
            rec["schema_valid"] = False
    return rec


def server_running():
    try:
        with client._open("/metrics", None, 5) as resp:
            txt = resp.read().decode()
        return sum(float(l.split()[-1]) for l in txt.splitlines() if l.startswith("tensorfold:requests_running"))
    except Exception:  # noqa: BLE001
        return None


def sampler(stop, samples, t_origin):
    while not stop.is_set():
        samples.append((round(time.perf_counter() - t_origin, 2), inflight, server_running()))
        stop.wait(0.25)


def pct(xs, p):
    if not xs:
        return None
    xs = sorted(xs)
    return xs[min(len(xs) - 1, int(round(p / 100 * (len(xs) - 1))))]


def cell(width, name):
    kinds = [MIX[i % len(MIX)] for i in range(width)]
    t_origin = time.perf_counter()
    stop, samples = threading.Event(), []
    th = threading.Thread(target=sampler, args=(stop, samples, t_origin), daemon=True)
    th.start()
    recs = []
    if name in ("eos", "eq"):
        with ThreadPoolExecutor(max_workers=width) as pool:
            futs = [pool.submit(run_one, kinds[s], s, 0, 512 if name == "eos" else args.eq_tokens, name == "eq", t_origin)
                    for s in range(width)]
            recs = [f.result() for f in futs]
        window = max(r["end"] for r in recs)
    else:
        deadline = args.duration

        def worker(s):
            rng = random.Random(1208 + s)
            out, n = [], 0
            while time.perf_counter() - t_origin < deadline:
                out.append(run_one(kinds[s], s, n, rng.choice(LENGTHS), True, t_origin))
                n += 1
            return out

        with ThreadPoolExecutor(max_workers=width) as pool:
            for o in pool.map(worker, range(width)):
                recs += o
        window = max(r["end"] for r in recs)
    stop.set()
    th.join()
    toks = sum(r["tokens"] for r in recs)
    errs = [r for r in recs if r.get("error")]
    fins = {}
    for r in recs:
        fins[r["finish"]] = fins.get(r["finish"], 0) + 1
    srv = [s[2] for s in samples if s[2] is not None]
    cli = [s[1] for s in samples]
    by = {}
    for r in recs:
        by.setdefault(r["kind"], []).extend(r["gaps_ms"])
    gapline = " ".join(f"{k}: p50 {pct(v, 50)} p95 {pct(v, 95)} max {max(v) if v else None} ms" for k, v in sorted(by.items()))
    first = [r["first_s"] for r in recs if r["first_s"] is not None]
    schema = [r["schema_valid"] for r in recs if "schema_valid" in r]
    summary = {"width": width, "cell": name, "kinds": "".join(kinds), "requests": len(recs), "tokens": toks,
               "window_s": round(window, 2), "tok_s": round(toks / window, 1) if window else None,
               "errors": len(errs), "finish": fins,
               "active_client_mean": round(statistics.mean(cli), 2) if cli else None,
               "active_server_mean": round(statistics.mean(srv), 2) if srv else None,
               "active_server_max": max(srv) if srv else None,
               "first_p50_s": round(statistics.median(first), 3) if first else None,
               "first_max_s": round(max(first), 3) if first else None,
               "gaps": {k: {"p50": pct(v, 50), "p95": pct(v, 95), "max": max(v) if v else None, "n": len(v)} for k, v in by.items()},
               "schema_valid": f"{sum(schema)}/{len(schema)}" if schema else None,
               "per_request_tokens": [r["tokens"] for r in recs][:64]}
    line = (f"x{width} {name:5} [{''.join(kinds)}] {toks} tok / {window:.2f} s = {summary['tok_s']} tok/s | "
            f"{len(recs)} req, {len(errs)} err, finish {fins} | active client {summary['active_client_mean']} "
            f"server {summary['active_server_mean']} (max {summary['active_server_max']}) | first p50 "
            f"{summary['first_p50_s']} s max {summary['first_max_s']} s | gaps {gapline}"
            + (f" | schema valid {summary['schema_valid']}" if schema else ""))
    print(line, flush=True)
    return summary, line, recs, samples


Path(args.out).mkdir(parents=True, exist_ok=True)
results, lines = [], [f"# sustain {tag}: model {MODEL}, mix {args.mix}, draft {args.draft}, suite {args.suite}, "
                      f"duration {args.duration} s, eq {args.eq_tokens} tok, started {time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime())}"]
print(lines[0], flush=True)
for w in [int(x) for x in args.widths.split(",")]:
    for c in args.cells.split(","):
        s, line, recs, samples = cell(w, c)
        results.append({"summary": s, "requests": recs, "samples": samples})
        lines.append(line)
Path(args.out, f"sustain-{tag}.json").write_text(json.dumps(results) + "\n")
Path(args.out, f"sustain-{tag}.txt").write_text("\n".join(lines) + "\n")
