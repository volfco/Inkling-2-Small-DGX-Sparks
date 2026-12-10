#!/usr/bin/env python3
"""Score runs/sweep-20261204/out-0119 (0119 EXL3_DEC_W8/DN + 0121 LOAD_PREFETCH on one side image).

    python3 -I runs/sweep-20261204/out-0119/score-0119.py

Boot: wall seconds to /health 200 per arm, the checkpoint-digest load lines and peak memory pressure (min MemAvailable
sampled every 2 s on the head during the boot). x1: reuse runs/sweep-20261204/score.py's arm_row (ms a round, in step,
in verify; tokens a round; acceptance; the reps' token shas) and compare each test arm to s0 at the same rep.
x4: multi-<prompt>.json per rep plus the mx0/mx1 /metrics deltas (step/verify ms a round and ms a token).
Exactness: exact.py's per-prompt text shas and structured.py's sha/valid per arm, against s0. Stdlib only.
"""
import glob
import importlib.util
import json
import os
import re
import statistics
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("sweep_score", os.path.join(HERE, "..", "score.py"))
sweep_score = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sweep_score)

ARMS = [a for a in ("s0", "w8", "both") if os.path.isdir(os.path.join(HERE, a))]
DESC = {"s0": "W8=0 DN=0 PF=0", "w8": "W8=1 DN=0 PF=3", "both": "W8=1 DN=1 PF=3"}
PROMPTS = ("prose", "code", "count")


def fmt(v, nd=2):
    return "-" if v is None else f"{v:.{nd}f}"


def read(path):
    try:
        return open(path).read()
    except OSError:
        return ""


def boot_table():
    print("\n## boot (LOAD_PREFETCH 3 vs 0), wall seconds from ./start.sh restart to /health 200")
    print("| arm | flags | boot s | load line (rank0) | min MemAvailable GiB (head) |")
    print("| --- | --- | ---: | --- | ---: |")
    for a in ARMS:
        d = os.path.join(HERE, a)
        secs = read(f"{d}/boot-seconds.txt").strip() or "-"
        lines = [l for l in read(f"{d}/banners-rank0.txt").splitlines() if "checkpoint digest" in l]
        load = lines[-1].split("info: ")[-1] if lines else "-"
        vals = []
        for line in read(f"{d}/mem-{a}.txt").splitlines():
            f = line.split()
            if len(f) == 2 and f[1].isdigit():
                vals.append(int(f[1]))
        print(f"| {a} | {DESC[a]} | {secs} | {load} | {fmt(min(vals) / 2**20 if vals else None, 1)} |")
    print("\nread-ahead / EXL3 banner lines per arm (rank0 | rank1):")
    for a in ARMS:
        for rank in (0, 1):
            for l in read(f"{HERE}/{a}/banners-rank{rank}.txt").splitlines():
                if re.search(r"read .*ahead|EXL3_DEC", l):
                    print(f"  {a} rank{rank}: {l}")


def x1_table(prompt):
    rows = {}
    for a in ARMS:
        try:
            rows[a] = sweep_score.arm_row(os.path.join(HERE, a), None if prompt == "prose" else prompt)
        except Exception as e:
            print(f"{a}: no row ({e})")
    ctl = rows.get("s0") or {}
    ctl_rate = {i: (h, v) for i, (h, v) in enumerate(zip(ctl.get("shas") or (), ctl.get("rates") or ())) if h and v}
    print(f"\n## x1 decode, {prompt} prompt (salt sweep1204, 3 reps x 256 tokens); control s0")
    print("| arm | flags | tok/s | rounds | step ms/round | verify ms/round | draft ms/round | tok/round | accept | sha match vs s0 | same-traj tok/s |")
    print("| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |")
    for a in ARMS:
        r = rows.get(a) or {}
        shas, rates = r.get("shas") or (), r.get("rates") or ()
        match = sum(1 for i, h in enumerate(shas) if i in ctl_rate and h == ctl_rate[i][0])
        same = [100 * (rates[i] / ctl_rate[i][1] - 1) for i, h in enumerate(shas)
                if i in ctl_rate and h == ctl_rate[i][0] and i < len(rates) and rates[i] and ctl_rate[i][1]]
        print(f"| {a} | {DESC[a]} | {fmt(r.get('x1'))} | {fmt(r.get('rounds'), 0)} | {fmt(r.get('step'))} | "
              f"{fmt(r.get('verify'))} | {fmt(r.get('draft'))} | {fmt(r.get('tok_round'))} | {fmt(r.get('accept'), 3)} | "
              f"{match}/{len(shas)} | {'-' if a == 's0' or not same else f'{statistics.fmean(same):+.2f}% ({len(same)} reps)'} |")


def x4_table(prompt):
    print(f"\n## x4 multi, {prompt} prompt (3 reps x 256 tokens, 4 streams)")
    print("| arm | flags | rep0 | rep1 | rep2 | mean tok/s | step ms/round | verify ms/round | step ms/token | verify ms/token | per-stream mean |")
    print("| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |")
    for a in ARMS:
        d = os.path.join(HERE, a)
        try:
            mul = json.load(open(f"{d}/multi-{prompt}.json"))
        except (OSError, ValueError):
            print(f"| {a} | {DESC[a]} | - | - | - | - | - | - | - | - | - |")
            continue
        reps = {r["rep"]: r.get("aggregate_tok_s") for r in mul["runs"] if r.get("streams") == 4}
        agg = [v for v in reps.values() if v]
        m0 = sweep_score.scrape(f"{d}/mx0-{prompt}.txt")
        m1 = sweep_score.scrape(f"{d}/mx1-{prompt}.txt")
        rounds = sweep_score.delta(m0, m1, "engine_rounds_total")
        step = sweep_score.delta(m0, m1, "engine_step_seconds_sum")
        ver = sweep_score.delta(m0, m1, "engine_verify_seconds_sum")
        toks = sweep_score.delta(m0, m1, "generation_tokens_total")
        per_stream = [r.get("mean_stream_decode_tok_s") for r in mul["runs"] if r.get("streams") == 4]
        med = statistics.fmean([v for v in per_stream if v]) if any(per_stream) else None
        print(f"| {a} | {DESC[a]} | {fmt(reps.get(0))} | {fmt(reps.get(1))} | {fmt(reps.get(2))} | "
              f"{fmt(statistics.fmean(agg) if agg else None)} | {fmt(1000 * step / rounds if rounds and step is not None else None)} | "
              f"{fmt(1000 * ver / rounds if rounds and ver is not None else None)} | "
              f"{fmt(1000 * step / toks if toks and step is not None else None, 3)} | "
              f"{fmt(1000 * ver / toks if toks and ver is not None else None, 3)} | {fmt(med)} |")


def exact_table():
    def shas(a):
        out = {}
        for line in read(os.path.join(HERE, a, "exact.txt")).splitlines():
            m = re.match(r"^\s*(\d)\s+(\S+)\s+(\S+)\s+(\S+)", line)
            if m:
                out[int(m.group(1))] = m.group(2)
        return out
    def verdict(a):
        v = read(os.path.join(HERE, a, "exact.txt")).strip().splitlines()
        return v[-2] if len(v) >= 2 else "-"
    print("\n## exact.py: serial text shas, s0 as the reference")
    print("| arm | flags | " + " | ".join(f"p{i}" for i in range(6)) + " | match vs s0 | last lines |")
    print("| --- | --- | " + " | ".join("---" for _ in range(6)) + " | ---: | --- |")
    base = shas("s0") if "s0" in ARMS else {}
    for a in ARMS:
        s = shas(a)
        match = sum(1 for i, h in s.items() if i in base and h == base[i])
        print(f"| {a} | {DESC[a]} | " + " | ".join(s.get(i, "-") for i in range(6)) + f" | {match}/{len(base) or '-'} | {verdict(a)} |")
    print("\n## structured.py json_schema: sha / valid / finish per request")
    for a in ARMS:
        lines = read(os.path.join(HERE, a, "structured.txt")).strip().splitlines()
        print(f"  {a} ({DESC[a]}): " + ("; ".join(lines) if lines else "no structured.txt"))
    print("\n  sha match vs s0: " + ", ".join(
        f"{a} {sum(1 for x, y in zip(read(os.path.join(HERE, a, 'structured.txt')).splitlines(), read(os.path.join(HERE, 's0', 'structured.txt')).splitlines()) if re.match(r'^\d+ sha=(\S+)', x) and re.match(r'^\d+ sha=(\S+)', y) and re.match(r'^\d+ sha=(\S+)', x).group(1) == re.match(r'^\d+ sha=(\S+)', y).group(1))}/3"
        for a in ARMS if a != "s0"))


def main():
    if not ARMS:
        print("no arm directories")
        return 1
    print("side image: " + read(os.path.join(HERE, "image-side.txt")).strip())
    boot_table()
    for p in PROMPTS:
        x1_table(p)
    for p in ("prose", "code"):
        x4_table(p)
    exact_table()
    return 0


if __name__ == "__main__":
    sys.exit(main())
