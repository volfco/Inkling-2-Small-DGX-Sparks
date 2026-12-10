#!/usr/bin/env bash
# 2026-12-08 b142f: 0138 follow-up on bench-0142 (no build): control / KEEP_WINDOW only / STABLE_PREFILL only / both /
# control, --prompt-cache-gib 3, matched cells (x1 prose/code/count, x2/x4 greedy) and multiconv.py (8-16 separate
# conversations revisited, plus undrafted prose). run.sh restores production at the end.
set -u
cd "$(dirname "$0")/../.."
D=runs/sweep-20261204; O=$D/out-0142; mkdir -p $O
OUT=$O/follow-1 WARMUP_SALT=cache-rerun-1 MATCHED_REPLAY=1 BENCH_PROMPT_CACHE_GIB=3 PROMPTS="code count" XREPS=3 XTOKENS=128 \
  MSTREAMS=2,4 IDLE_WAIT=${IDLE_WAIT:-21600} POST_ARM="$D/multiconv.py $D/stablelog.py" \
  bash $D/run.sh b142f > $O/run-follow-1.log 2>&1
echo "$(date -u +%FT%TZ) b142f rc=$?"
