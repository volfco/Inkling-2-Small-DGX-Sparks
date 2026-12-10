#!/usr/bin/env bash
# 2026-12-07 combination round for the 0122-0140 batch (arms.txt group b140c), ON THE HEAD from the recipe root:
#   setsid nohup bash runs/sweep-20261204/chain-b140c.sh > runs/sweep-20261204/out-0140/chain-c.log 2>&1 < /dev/null &
# Waits for production to be idle (run.sh's gate), runs every arm with all cells, then restores production.
set -u
cd "$(dirname "$0")/../.."
D=runs/sweep-20261204; O=$D/out-0140
OUT=$O/c PROMPTS="code count" XREPS=3 XTOKENS=128 MSTREAMS=2,4 MPROMPTS="code count" \
  MPROMPT_ARMS="$(awk '!/^#/ && $2 == "b140c" {print $1}' $D/arms.txt | tr '\n' ' ')" PREFILL_TOO=1 \
  IDLE_WAIT=${IDLE_WAIT:-21600} FORCE=${FORCE:-0} POST_ARM="$D/mem.py $D/topk.py $D/resume.py" \
  bash $D/run.sh b140c > "$O/run-c.log" 2>&1
echo "$(date -u +%FT%TZ) round c rc=$?"
