#!/usr/bin/env bash
# 2026-12-08 b121r: 0121 re-gate on the unchanged bench-adopt4 (ctl / LOAD_PREFETCH=3 / ctl / LOAD_PREFETCH=3), memfull.py +
# smaps.py (anon and swap per mapping) + mem.py right after boot + warmup; exact.py and load time as usual. ROOT-CAUSE.md.
set -u
cd "$(dirname "$0")/../.."
D=runs/sweep-20261204; O=$D/out-b121; mkdir -p $O
OUT=$O/regate-1 PROMPTS="" XREPS=1 XTOKENS=16 SKIP_MULTI=1 IDLE_WAIT=${IDLE_WAIT:-21600} \
  POST_ARM="$D/memfull.py $D/smaps.py $D/mem.py" bash $D/run.sh b121r > $O/regate-1.log 2>&1
echo "$(date -u +%FT%TZ) b121r rc=$?"
