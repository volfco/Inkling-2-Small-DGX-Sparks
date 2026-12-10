#!/usr/bin/env python3
"""Structured-output check for an arm (patch 0101, TF_INKLING2_Q8_CAP_MASK_SKIP): three greedy json_schema requests.
Writes the content, a sha of it, and whether it parses and matches the schema's required keys, so arms compare by sha.
Usage: python3 -I structured.py OUTDIR  (API_URL, API_KEY, MODEL from the environment, as run.sh exports them)"""
import hashlib, json, os, sys, time, urllib.request
out = sys.argv[1]
url = os.environ.get("API_URL", "http://127.0.0.1:8000") + "/v1/chat/completions"
key = os.environ.get("API_KEY", "")
model = os.environ.get("MODEL", "Inkling-2-Small-DERISKED")
schema = {"type": "object", "additionalProperties": False, "required": ["name", "severity", "cves", "steps"],
          "properties": {"name": {"type": "string"}, "severity": {"type": "string", "enum": ["low", "medium", "high", "critical"]},
                         "cves": {"type": "array", "items": {"type": "string"}, "maxItems": 3},
                         "steps": {"type": "array", "items": {"type": "string"}, "maxItems": 4}}}
prompts = ["Summarise the Log4Shell vulnerability as JSON.", "Describe a SQL injection finding in a login form as JSON.",
           "Report an exposed S3 bucket misconfiguration as JSON."]
lines = []
for i, p in enumerate(prompts):
    body = {"model": model, "messages": [{"role": "user", "content": p}], "temperature": 0, "max_tokens": 256,
            "response_format": {"type": "json_schema", "json_schema": {"name": "finding", "schema": schema, "strict": True}}}
    req = urllib.request.Request(url, json.dumps(body).encode(), {"Content-Type": "application/json", **({"Authorization": f"Bearer {key}"} if key else {})})
    t = time.time()
    try:
        r = json.load(urllib.request.urlopen(req, timeout=300))
        c = r["choices"][0]["message"].get("content") or ""
        try:
            o = json.loads(c); ok = set(schema["required"]) <= set(o) and o["severity"] in schema["properties"]["severity"]["enum"]
        except Exception:
            ok = False
        lines.append(f"{i} sha={hashlib.sha256(c.encode()).hexdigest()[:12]} valid={ok} tokens={r.get('usage', {}).get('completion_tokens')} s={time.time() - t:.2f} finish={r['choices'][0].get('finish_reason')}")
        with open(os.path.join(out, f"structured-{i}.json"), "w") as f: f.write(c)
    except Exception as e:
        lines.append(f"{i} ERROR {e!r}")
open(os.path.join(out, "structured.txt"), "w").write("\n".join(lines) + "\n")
print("\n".join(lines))
