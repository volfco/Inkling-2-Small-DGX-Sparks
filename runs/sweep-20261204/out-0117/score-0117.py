#!/usr/bin/env python3
"""Score runs/sweep-20261204/out-0117's arms: production (ctln) vs 0117 alone (mix53) vs 0117+0118 (decf).

    python3 -I runs/sweep-20261204/out-0117/score-0117.py [arm ...]

Reuses runs/sweep-20261204/score.py's arm_row (the same /metrics deltas and bench.py json reads the sweep's other
groups use): x1 tok/s (median of the 3 reps), ms a round in the round loop / in verify / in the drafter, tokens a round,
acceptance, the reps' token shas, and "same" = mean tok/s change over the reps whose token sha the control also
produced at that rep (the same trajectory), which is the only clean speed signal for a same-bits change here.
"""
import importlib.util
import os
import statistics
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("sweep_score", os.path.join(HERE, "..", "score.py"))
sweep_score = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sweep_score)

FLAGS = {"ctln": "production image, defaults", "mix53": "0117: EXL3_DEC_FAST=0", "decf": "0117+0118: EXL3_DEC_FAST=1"}


def main():
    arms = sys.argv[1:] or [a for a in ("ctln", "mix53", "decf") if os.path.isdir(os.path.join(HERE, a))]
    for prompt in (None, "code", "count"):
        rows = {}
        for a in arms:
            try:
                rows[a] = sweep_score.arm_row(os.path.join(HERE, a), prompt)
            except Exception as e:  # a missing or truncated arm
                print(f"{a}: no row ({e})")
        if not rows or not any(r.get("x1") for r in rows.values()):
            continue
        ctl = rows.get("ctln", {})
        ctl_rate = {}
        for i, h in enumerate(ctl.get("shas") or ()):
            v = (ctl.get("rates") or ())[i] if i < len(ctl.get("rates") or ()) else None
            if h and v:
                ctl_rate[i] = (h, v)
        print(f"\n## x1 decode, {prompt or 'prose'} prompt (salt sweep1204, 3 reps x 256 tokens)")
        print("| arm | flags | tok/s | rounds | step ms | verify ms | draft ms | tok/round | accept | sha vs ctln | same-traj |")
        print("| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |")
        for a in arms:
            r = rows.get(a) or {}
            shas, rates = r.get("shas") or (), r.get("rates") or ()
            match = sum(1 for i, h in enumerate(shas) if i in ctl_rate and h == ctl_rate[i][0])
            same = [100 * (rates[i] / ctl_rate[i][1] - 1) for i, h in enumerate(shas)
                    if i in ctl_rate and h == ctl_rate[i][0] and i < len(rates) and rates[i]]
            fmt = lambda v, nd=2: "-" if v is None else f"{v:.{nd}f}"
            print(f"| {a} | {FLAGS.get(a, '-')} | {fmt(r.get('x1'))} | {fmt(r.get('rounds'), 0)} | {fmt(r.get('step'))} | "
                  f"{fmt(r.get('verify'))} | {fmt(r.get('draft'))} | {fmt(r.get('tok_round'))} | {fmt(r.get('accept'), 3)} | "
                  f"{match}/{len(shas)} | {'-' if a == 'ctln' or not same else f'{statistics.fmean(same):+.2f}% ({len(same)} reps)'} |")
    print("\nexact.py per arm: " + ", ".join(f"{a} {' '.join((open(os.path.join(HERE, a, 'exact.txt')).read().strip().splitlines() or ['-'])[-2:])}"
                                            for a in arms if os.path.exists(os.path.join(HERE, a, "exact.txt"))))


if __name__ == "__main__":
    sys.exit(main() or 0)
