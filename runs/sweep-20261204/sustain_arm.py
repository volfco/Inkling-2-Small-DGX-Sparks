#!/usr/bin/env python3
"""POST_ARM for run.sh (group sus, 2026-12-08): runs sustain.py with the plan for this arm (by its name) into <arm>/.

Plans (continue.md queue items 1 and 3):
  A  item 1: greedy prose with drafts at the arm's widths (eos, eq, timed), then code and prose without drafts at the
     first width (eq, timed);
  B  item 3: at x4 eq and timed, all-greedy, all top-k, 3 greedy + 1 top-k, 3 greedy + 1 schema, 3 greedy + 1 top-p
     fallback (prose, drafts on).
Arms: ctls1/ctls2 (production) A at 4,6,8 (6/8 queue behind 4 slots) and B; tx0 (TOPK_EXCHANGE=0) B; par6/par8
(PARALLEL and SHARED_STREAMS 6/8) A at their width. Run from the recipe root.
"""
import os
import subprocess
import sys

arm = sys.argv[1]
name = os.path.basename(arm.rstrip("/"))
S = os.path.join(os.path.dirname(os.path.abspath(__file__)), "sustain.py")


def plan_a(widths):
    first = widths.split(",")[0]
    return [["--widths", widths, "--mix", "g", "--suite", "prose", "--draft", "1", "--tag", f"A-prose-d1-w{widths.replace(',', '')}"],
            ["--widths", first, "--cells", "eq,timed", "--mix", "g", "--suite", "code", "--draft", "1", "--tag", f"A-code-d1-w{first}"],
            ["--widths", first, "--cells", "eq,timed", "--mix", "g", "--suite", "prose", "--draft", "0", "--tag", f"A-prose-d0-w{first}"]]


PLAN_B = [["--widths", "4", "--cells", "eq,timed", "--mix", m, "--suite", "prose", "--draft", "1", "--tag", f"B-{m.replace(',', '')}"]
          for m in ("g", "t", "g,g,g,t", "g,g,g,s", "g,g,g,f")]
plans = {"ctls1": plan_a("4,6,8") + PLAN_B, "ctls2": plan_a("4,6,8") + PLAN_B, "tx0": PLAN_B,
         "par6": plan_a("6"), "par8": plan_a("8")}
# b8w: x2/x4 sustained at 4 vs 8 slots (same request sequence in every arm)
for _a in ("ctl8a", "p8a", "ctl8b", "p8b"):
    plans[_a] = [["--widths", "2,4", "--cells", "eq,timed", "--mix", "g", "--suite", s, "--draft", "1", "--tag", f"W-{s}-d1-w24"]
                 for s in ("prose", "code")]
# q130 (0130 conv-history skip, chain-q130.sh): sustained undrafted decode, ctl/on/ctl/on on bench-q130.
# Drafting off makes every stream advance one row a round, which is exactly 0130's fast path (rows == parts).
PLAN_Q130 = [["--widths", "1,2,4", "--cells", "eq,timed", "--mix", "g", "--suite", "prose", "--draft", "0", "--tag", "Q130-prose-d0-w124"],
             ["--widths", "1,4", "--cells", "eq,timed", "--mix", "g", "--suite", "code", "--draft", "0", "--tag", "Q130-code-d0-w14"]]
for _a in ("ctlq130a", "q130on", "ctlq130b", "q130on2"):
    plans[_a] = PLAN_Q130
# nbundle (night chain stage 3, chain-night.sh): sustained drafted prose+code at widths 2,4 (eq,timed), same
# plan on all four arms so sustain cells compare like for like. Duration from SUSTAIN_DURATION (60 there).
PLAN_NBUNDLE = [["--widths", "2,4", "--cells", "eq,timed", "--mix", "g", "--suite", s, "--draft", "1", "--tag", f"NB-{s}-d1-w24"]
                for s in ("prose", "code")]
for _a in ("ctln150a", "n150on", "ctln150b", "n150on2", "ctln150c", "n150on3", "ctln150d", "n150on4",
           "ctlspa", "splita", "splitb", "ctlspb", "splita2", "splitb2", "ctl144a", "n144on", "ctl144b", "n144on2"):
    plans[_a] = PLAN_NBUNDLE
rc = 0
for p in plans.get(name, []):
    r = subprocess.run([sys.executable, "-I", S, arm, "--duration", os.environ.get("SUSTAIN_DURATION", "90")] + p)
    rc = rc or r.returncode
sys.exit(rc)
