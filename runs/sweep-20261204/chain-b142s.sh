#!/usr/bin/env bash
# 2026-12-08 b142s: splitcheck.py on the merged (bench-0142) and revised (bench-0142p) 0138, both flags; minimal cells.
set -u
cd "$(dirname "$0")/../.."
D=runs/sweep-20261204; O=$D/out-0142; mkdir -p $O
OUT=$O/split-1 MATCHED_REPLAY=1 BENCH_PROMPT_CACHE_GIB=3 PROMPTS="" XREPS=1 XTOKENS=16 SKIP_MULTI=1 \
  IDLE_WAIT=${IDLE_WAIT:-21600} POST_ARM="$D/splitcheck.py" bash $D/run.sh b142s > $O/run-split-1.log 2>&1
echo "$(date -u +%FT%TZ) b142s rc=$?"
