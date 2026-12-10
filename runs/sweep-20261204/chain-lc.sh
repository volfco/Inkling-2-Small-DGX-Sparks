#!/usr/bin/env bash
# 2026-12-08 lc: long-context 0134 / 0137 on bench-0142 (continue.md "Long contexts and mixed arrivals").
set -u
cd "$(dirname "$0")/../.."
D=runs/sweep-20261204; O=$D/out-lc; mkdir -p $O
echo "$(date -u +%FT%TZ) start"
OUT=$O/run-1 PROMPTS="" XREPS=1 XTOKENS=16 SKIP_MULTI=1 IDLE_WAIT=${IDLE_WAIT:-21600} \
  POST_ARM="$D/longctx.py $D/mem.py" bash $D/run.sh lc > $O/run-1.log 2>&1
echo "$(date -u +%FT%TZ) lc rc=$?"
