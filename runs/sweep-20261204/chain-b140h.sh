#!/usr/bin/env bash
# 2026-12-07 round H (arms.txt b140h): control, best3, control in round G conditions: is the salted top-k hash stable? restores.
set -u
cd "$(dirname "$0")/../.."
D=runs/sweep-20261204; O=$D/out-0140
OUT=$O/h PROMPTS="code count" XREPS=3 XTOKENS=128 SKIP_MULTI=1 TOPK_BURST_REPS=3 IDLE_WAIT=${IDLE_WAIT:-21600} \
  POST_ARM="$D/mem.py $D/topk.py $D/resume.py" bash $D/run.sh b140h > "$O/run-h.log" 2>&1
echo "$(date -u +%FT%TZ) round h rc=$?"
