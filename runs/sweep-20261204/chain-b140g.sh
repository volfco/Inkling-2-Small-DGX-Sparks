#!/usr/bin/env bash
# 2026-12-07 round G (arms.txt b140g): waits for chain-b140f.sh, confirms 0129 + 0133 + 0139 without 0138; restores.
set -u
cd "$(dirname "$0")/../.."
D=runs/sweep-20261204; O=$D/out-0140
while pgrep -f "chain-b140f\.sh" > /dev/null; do sleep 30; done
OUT=$O/g PROMPTS="code count" XREPS=3 XTOKENS=128 SKIP_MULTI=1 TOPK_BURST_REPS=3 IDLE_WAIT=${IDLE_WAIT:-21600} \
  POST_ARM="$D/mem.py $D/topk.py $D/resume.py" bash $D/run.sh b140g > "$O/run-g.log" 2>&1
echo "$(date -u +%FT%TZ) round g rc=$?"
