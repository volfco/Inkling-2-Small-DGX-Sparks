#!/usr/bin/env bash
# 2026-12-05 spfit arm (bench-0098 is built), run ON THE HEAD from the recipe root:
#   setsid nohup bash runs/sweep-20261204/chain-spfit.sh > runs/sweep-20261204/out-probe/chain-spfit.log 2>&1 < /dev/null &
set -u
cd "$(dirname "$0")/../.."
D=runs/sweep-20261204; O=$D/out-probe
OUT=$O PROMPTS="code count" XREPS=3 XTOKENS=128 MODEL=Inkling-2-Small-DERISKED \
  LOGGREP='verify rows=|hold streams=|dspark hold slot=' ARMS="spfit" bash $D/run.sh probe > "$O/run-spfit.log" 2>&1
echo "$(date -u +%FT%TZ) chain done"
