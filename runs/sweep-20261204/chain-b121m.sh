#!/usr/bin/env bash
# 2026-12-08 b121m: 0121 memory follow-up on bench-adopt4 (ctl / LOAD_PREFETCH=3 / ctl), memfull.py right after boot+warmup.
set -u
cd "$(dirname "$0")/../.."
D=runs/sweep-20261204; O=$D/out-b121; mkdir -p $O
OUT=$O/mem-1 PROMPTS="" XREPS=1 XTOKENS=16 SKIP_MULTI=1 IDLE_WAIT=${IDLE_WAIT:-21600} \
  POST_ARM="$D/memfull.py $D/mem.py" bash $D/run.sh b121m > $O/mem-1.log 2>&1
echo "$(date -u +%FT%TZ) b121m rc=$?"
