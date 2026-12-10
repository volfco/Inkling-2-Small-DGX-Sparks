#!/usr/bin/env bash
# 2026-12-07 round E (arms.txt b140e): waits for chain-b140d.sh, then the best stack and a control, all cells; restores.
set -u
cd "$(dirname "$0")/../.."
D=runs/sweep-20261204; O=$D/out-0140
while pgrep -f "chain-b140d\.sh" > /dev/null; do sleep 30; done
OUT=$O/e PROMPTS="code count" XREPS=3 XTOKENS=128 MSTREAMS=2,4 MPROMPTS="code count" MPROMPT_ARMS="best c140e1" PREFILL_TOO=1 \
  IDLE_WAIT=${IDLE_WAIT:-21600} POST_ARM="$D/mem.py $D/topk.py $D/resume.py" bash $D/run.sh b140e > "$O/run-e.log" 2>&1
echo "$(date -u +%FT%TZ) round e rc=$?"
