#!/usr/bin/env bash
# 2026-12-04 speculation-policy arms, run ON THE HEAD from the recipe root (bench-0096 is already on both Sparks):
#   mkdir -p runs/sweep-20261204/out-policy && setsid nohup bash runs/sweep-20261204/chain-policy.sh \
#     > runs/sweep-20261204/out-policy/chain.log 2>&1 < /dev/null &
# One run.sh pass (one production restore): trace then copyd, each x1 prose/code/count (3 x 128) plus x2/x4 (3 reps x
# 512); LOGGREP keeps trace's verify/hold lines (copyd logs none).
set -u
cd "$(dirname "$0")/../.."
D=runs/sweep-20261204; O=$D/out-policy; mkdir -p "$O"
OUT=$O PROMPTS="code count" XREPS=3 XTOKENS=128 LOGGREP='verify rows=|hold streams=|dspark hold slot=' ARMS="trace copyd" \
  bash $D/run.sh policy > "$O/run-policy.log" 2>&1
echo "$(date -u +%FT%TZ) chain done"
