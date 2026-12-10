#!/usr/bin/env python3
"""POST_ARM for run.sh (group q111, 2026-12-09): long constrained-output benchmark for 0111.

The earlier schema probes were short (<=256 tokens, out-fuse/out-sus), so the grammar-masked head-tile skip
had almost nothing to skip. This driver makes the constrained part long and reports, per cell, wall tok/s,
time to first visible event, per-stream visible-event gaps (p50/p95/max), completion tokens, finish reason,
the server's token_sha, a content sha256, and a full schema validation of every schema reply.

Cells (all released together per cell; seeds and cache salts depend only on cell and slot, so ctl/on arms
replay the same requests):
  x1-narrow / x1-broad       one long json_schema reply
  x4-narrow / x4-broad       four homogeneous long json_schema replies at once
  mix-narrow                 3 greedy prose streams (512 tok, ignore_eos) + 1 narrow-schema stream;
                             the greedy neighbours' gap p95 is the number to compare (fallback check)

Narrow = a 320-item array over a 5-word enum: the grammar mask is tight at almost every position, so most
16-token head tiles are fully masked. Broad = 20-32 findings with free-text name/detail strings: the mask
is near-open inside the strings. Schema replies are saved verbatim as schema-<tag>-<cell>-<slot>.json.

Usage (from the recipe root, as run.sh's POST_ARM): python3 -I runs/sweep-20261204/schema_load.py OUTDIR [--tag T]
Outputs OUTDIR/schema-<tag>.{txt,json}. Drafting stays at the server default (production mix).
"""
import argparse
import hashlib
import json
import os
import statistics
import sys
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, "tools")
import client  # noqa: E402

NARROW_ITEMS = 320
NARROW = {"type": "object", "additionalProperties": False, "required": ["colours"],
          "properties": {"colours": {"type": "array", "minItems": NARROW_ITEMS, "maxItems": NARROW_ITEMS,
                                     "items": {"type": "string", "enum": ["red", "amber", "blue", "green", "violet"]}}}}
BROAD = {"type": "object", "additionalProperties": False, "required": ["title", "summary", "findings"],
         "properties": {"title": {"type": "string"}, "summary": {"type": "string"},
                        "findings": {"type": "array", "minItems": 20, "maxItems": 32,
                                     "items": {"type": "object", "additionalProperties": False,
                                               "required": ["name", "severity", "detail"],
                                               "properties": {"name": {"type": "string"},
                                                              "severity": {"type": "string", "enum": ["low", "medium", "high"]},
                                                              "detail": {"type": "string"}}}}}}
SCHEMAS = {"narrow": NARROW, "broad": BROAD}
PROMPTS = {"narrow": f"List exactly {NARROW_ITEMS} colours, each one of red, amber, blue, green or violet. Output JSON only.",
           "broad": "Write a detailed security review as JSON: a title, a summary, and 24 findings, each with a short "
                    "name, a severity and a detailed explanation of the risk and the fix."}
GREEDY = ["Write a long story about a harbour town building a lighthouse over one winter.",
          "Describe a walking tour of an imaginary old city, street by street, over a full day.",
          "Write a long letter from a lighthouse keeper to a friend describing a year of work."]

ap = argparse.ArgumentParser()
ap.add_argument("out")
ap.add_argument("--tag", default="")
ap.add_argument("--max-tokens", type=int, default=4096, help="schema replies (narrow needs ~1.2k; headroom is free)")
args = ap.parse_args()
tag = args.tag or os.path.basename(os.path.abspath(args.out).rstrip("/"))


def validate(obj, sch):
    """Check obj against the subset of JSON Schema these two schemas use. Returns (ok, why)."""
    t = sch.get("type")
    if "enum" in sch and obj not in sch["enum"]:
        return False, f"{obj!r} not in enum"
    if t == "object":
        if not isinstance(obj, dict):
            return False, "not an object"
        for k in sch.get("required", []):
            if k not in obj:
                return False, f"missing {k}"
        if sch.get("additionalProperties") is False:
            extra = set(obj) - set(sch.get("properties", {}))
            if extra:
                return False, f"extra keys {sorted(extra)}"
        for k, v in obj.items():
            if k in sch.get("properties", {}):
                ok, why = validate(v, sch["properties"][k])
                if not ok:
                    return False, f"{k}: {why}"
    elif t == "array":
        if not isinstance(obj, list):
            return False, "not an array"
        if len(obj) < sch.get("minItems", 0) or len(obj) > sch.get("maxItems", 1 << 30):
            return False, f"length {len(obj)} outside [{sch.get('minItems', 0)}, {sch.get('maxItems')}]"
        for i, v in enumerate(obj):
            ok, why = validate(v, sch["items"])
            if not ok:
                return False, f"[{i}]: {why}"
    elif t == "string":
        if not isinstance(obj, str):
            return False, "not a string"
        if len(obj) < sch.get("minLength", 0):
            return False, "string too short"
    elif t == "integer":
        if not isinstance(obj, int) or isinstance(obj, bool):
            return False, "not an integer"
    return True, ""


def run_one(kind, slot, barrier, t_origin):
    # kind: "narrow" | "broad" (schema) | "greedy"
    cell = kind
    if kind == "greedy":
        body = client.chat_body([{"role": "user", "content": GREEDY[slot % len(GREEDY)]}],
                                max_tokens=512, thinking=False, temperature=0.0, stream=True,
                                seed=7100 + slot, ignore_eos=True,
                                cache_salt=f"q111-{cell}-{slot}")
    else:
        sch = SCHEMAS[kind]
        body = client.chat_body([{"role": "user", "content": PROMPTS[kind]}],
                                max_tokens=args.max_tokens, thinking=False, temperature=0.0, stream=True,
                                seed=7200 + slot, cache_salt=f"q111-{cell}-{slot}")
        body["response_format"] = {"type": "json_schema",
                                   "json_schema": {"name": kind, "schema": sch, "strict": True}}
    rec = {"kind": kind, "slot": slot}
    events, content, usage, tf, fin = [], "", {}, {}, None
    try:
        barrier.wait(timeout=600)
    except threading.BrokenBarrierError as exc:
        rec["error"] = f"{type(exc).__name__}: {str(exc)[:200]}"
        rec["start_s"] = round(time.perf_counter() - t_origin, 3)
        rec["wall_s"] = 0
        rec["tokens"] = 0
        rec["finish"] = None
        rec["first_s"] = None
        rec["gaps_ms"] = []
        rec["token_sha"] = None
        rec["server_tok_s"] = None
        rec["content_sha256"] = hashlib.sha256(content.encode()).hexdigest()[:16]
        if kind in SCHEMAS:
            Path(args.out, f"schema-{tag}-{cell}-{slot}.json").write_text(content + "\n")
            rec["schema_valid"], rec["schema_why"] = False, rec["error"]
        return rec
    t0 = time.perf_counter()
    rec["start_s"] = round(t0 - t_origin, 3)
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
                    txt = d.get("content") or d.get("reasoning_content") or d.get("reasoning") or ""
                    if txt:
                        events.append(time.perf_counter() - t0)
                        content += d.get("content") or ""
                    if ch.get("finish_reason"):
                        fin = ch["finish_reason"]
    except Exception as exc:  # noqa: BLE001 - one bad reply must not end the cell
        rec["error"] = f"{type(exc).__name__}: {str(exc)[:200]}"
    rec["wall_s"] = round(time.perf_counter() - t0, 3)
    rec["tokens"] = usage.get("completion_tokens", 0)
    rec["finish"] = fin
    rec["first_s"] = round(events[0], 3) if events else None
    gaps = [round((b - a) * 1000, 2) for a, b in zip(events, events[1:])]
    rec["gaps_ms"] = gaps
    rec["token_sha"] = tf.get("token_sha")          # server hash over the emitted token IDs
    rec["server_tok_s"] = tf.get("tokens_per_second")
    rec["content_sha256"] = hashlib.sha256(content.encode()).hexdigest()[:16]
    if kind in SCHEMAS:
        Path(args.out, f"schema-{tag}-{cell}-{slot}.json").write_text(content + "\n")
        try:
            ok, why = validate(json.loads(content), SCHEMAS[kind])
        except Exception as exc:  # noqa: BLE001
            ok, why = False, f"unparseable: {exc}"
        rec["schema_valid"], rec["schema_why"] = ok, why
    return rec


def pct(xs, p):
    if not xs:
        return None
    xs = sorted(xs)
    return xs[min(len(xs) - 1, int(round(p / 100 * (len(xs) - 1))))]


def cell(name, kinds):
    """kinds: the slot kinds in slot order (greedy slots are 0..n-1 among themselves)."""
    barrier = threading.Barrier(len(kinds))
    t_origin = time.perf_counter()
    greedy_slot = 0
    jobs = []
    for s, k in enumerate(kinds):
        jobs.append((k, greedy_slot if k == "greedy" else s))
        greedy_slot += k == "greedy"
    with ThreadPoolExecutor(max_workers=len(kinds)) as pool:
        futures = [pool.submit(run_one, k, s, barrier, t_origin) for k, s in jobs]
        recs = [f.result() for f in futures]
    window = max((r["wall_s"] for r in recs), default=0)
    toks = sum(r["tokens"] for r in recs)
    by = {}
    for r in recs:
        by.setdefault(r["kind"], []).extend(r["gaps_ms"])
    gapline = " ".join(f"{k}: p50 {pct(v, 50)} p95 {pct(v, 95)} max {max(v) if v else None} ms"
                       for k, v in sorted(by.items()))
    schema = [r for r in recs if "schema_valid" in r]
    summ = {"cell": name, "kinds": "".join(k[0] for k in kinds), "requests": len(recs),
            "tokens": toks, "window_s": round(window, 2), "tok_s": round(toks / window, 1) if window else None,
            "errors": sum(1 for r in recs if r.get("error")),
            "schema_valid": f"{sum(r['schema_valid'] for r in schema)}/{len(schema)}" if schema else None,
            "gaps": {k: {"p50": pct(v, 50), "p95": pct(v, 95), "max": max(v) if v else None, "n": len(v)}
                     for k, v in by.items()}}
    line = (f"{name:11} [{summ['kinds']}] {toks} tok / {window:.2f} s = {summ['tok_s']} tok/s | "
            f"{len(recs)} req, {summ['errors']} err | gaps {gapline}")
    if schema:
        line += f" | schema valid {summ['schema_valid']}"
        bad = [f"slot {r['slot']}: {r.get('schema_why') or r.get('error')}" for r in schema if not r["schema_valid"]]
        line += " | invalid: " + ("; ".join(bad) if bad else "none")
    print(line, flush=True)
    return summ, line, recs


Path(args.out).mkdir(parents=True, exist_ok=True)
lines = [f"# schema_load {tag}: narrow={NARROW_ITEMS} enum items, broad=20-32 findings, "
         f"started {time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime())}"]
results = []
for name, kinds in (("x1-narrow", ["narrow"]), ("x1-broad", ["broad"]),
                    ("x4-narrow", ["narrow"] * 4), ("x4-broad", ["broad"] * 4),
                    ("mix-narrow", ["greedy", "greedy", "greedy", "narrow"])):
    summ, line, recs = cell(name, kinds)
    results.append({"summary": summ, "requests": recs})
    lines.append(line)
Path(args.out, f"schema-{tag}.json").write_text(json.dumps(results) + "\n")
Path(args.out, f"schema-{tag}.txt").write_text("\n".join(lines) + "\n")
