#!/usr/bin/env bash
# 2026-12-07 adoption gate (arms.txt badopt): production, bench-adopt flags off, flags on, production; all cells + mem/topk/resume.
# Waits for the build+ship to finish (ship.log rc=0); restores production at the end (run.sh).
set -u
cd "$(dirname "$0")/../.."
D=runs/sweep-20261204; O=runs/adopt-0129-0139/out
mkdir -p $O
until grep -q "^rc=" runs/adopt-0129-0139/ship.log 2>/dev/null; do sleep 30; done
grep -q "^rc=0" runs/adopt-0129-0139/ship.log || { echo "ship failed"; exit 1; }
OUT=$O PROMPTS="code count" XREPS=3 XTOKENS=128 MSTREAMS=2,4 MPROMPTS="code count" \
  MPROMPT_ARMS="adctl1 adoff adon adctl2" PREFILL_TOO=1 TOPK_BURST_REPS=3 \
  IDLE_WAIT=${IDLE_WAIT:-21600} POST_ARM="$D/mem.py $D/topk.py $D/resume.py" bash $D/run.sh badopt > "$O/run.log" 2>&1
echo "$(date -u +%FT%TZ) adoption gate rc=$?"
