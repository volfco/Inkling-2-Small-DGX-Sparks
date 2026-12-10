#!/usr/bin/env bash
# 2026-12-07 round F (arms.txt b140f): waits for chain-b140e.sh, then isolates the sampled x4 slowdown; restores.
set -u
cd "$(dirname "$0")/../.."
D=runs/sweep-20261204; O=$D/out-0140
while pgrep -f "chain-b140e\.sh" > /dev/null; do sleep 30; done
OUT=$O/f PROMPTS="" XREPS=1 XTOKENS=16 SKIP_MULTI=1 TOPK_BURST_REPS=3 IDLE_WAIT=${IDLE_WAIT:-21600} POST_ARM="$D/topk.py" \
  bash $D/run.sh b140f > "$O/run-f.log" 2>&1
echo "$(date -u +%FT%TZ) round f rc=$?"
