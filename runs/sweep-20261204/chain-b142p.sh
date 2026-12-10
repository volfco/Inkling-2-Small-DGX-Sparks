#!/usr/bin/env bash
# 2026-12-08 b142p: build+ship bench-0142p (the revised 0138: STABLE_PREFILL's slot choice), then control / merged 0138
# (bench-0142) / revised 0138 (bench-0142p) / control at --prompt-cache-gib 3: matched cells, multiconv.py, coldcheck,
# resume, stablelog. run.sh restores production at the end.
set -u
cd "$(dirname "$0")/../.."
D=runs/sweep-20261204; O=$D/out-0142; mkdir -p $O
export SIDE_IMAGE=tensorfold-inkling2-small:bench-0142p SRC=$HOME/inkling2-bench-0142p
bash $D/build-0140.sh > $O/build-p.log 2>&1 && bash $D/build-0140.sh --ship > $O/ship-p.log 2>&1; rc=$?
echo "$(date -u +%FT%TZ) build+ship rc=$rc"; (( rc == 0 )) || exit 1
unset SIDE_IMAGE SRC
OUT=$O/follow-2 WARMUP_SALT=cache-rerun-1 MATCHED_REPLAY=1 BENCH_PROMPT_CACHE_GIB=3 PROMPTS="code count" XREPS=3 XTOKENS=128 \
  MSTREAMS=2,4 IDLE_WAIT=${IDLE_WAIT:-21600} POST_ARM="$D/multiconv.py $D/coldcheck.py $D/resume.py $D/stablelog.py" \
  bash $D/run.sh b142p > $O/run-follow-2.log 2>&1
echo "$(date -u +%FT%TZ) b142p rc=$?"
