#!/usr/bin/env bash
# 2026-12-07 round D (arms.txt b140d): waits for chain-b140c.sh to finish, then runs on the idle gate and restores.
set -u
cd "$(dirname "$0")/../.."
D=runs/sweep-20261204; O=$D/out-0140
while pgrep -f "chain-b140c\.sh" > /dev/null; do sleep 30; done
OUT=$O/d PROMPTS="" XREPS=1 XTOKENS=16 SKIP_MULTI=1 IDLE_WAIT=${IDLE_WAIT:-21600} POST_ARM="$D/resume.py" \
  bash $D/run.sh b140d > "$O/run-d.log" 2>&1
echo "$(date -u +%FT%TZ) round d rc=$?"
