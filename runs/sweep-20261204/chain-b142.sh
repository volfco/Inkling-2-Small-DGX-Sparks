#!/usr/bin/env bash
# 2026-12-08 b142: build+ship bench-0142 (batch with the merged 0138, 0141 removed), then the matched run (control, merged
# 0138 = KEEP_WINDOW=1 STABLE_PREFILL=1, control; all cells + mem/topk/resume/coldcheck/stablelog), then the ring-straddle
# resume (RESUME_TARGET_TOKENS=5800). run.sh restores production after each group.
set -u
cd "$(dirname "$0")/../.."
D=runs/sweep-20261204; O=$D/out-0142; mkdir -p $O
export SIDE_IMAGE=tensorfold-inkling2-small:bench-0142 SRC=$HOME/inkling2-bench-0142
bash $D/build-0140.sh > $O/build.log 2>&1 && bash $D/build-0140.sh --ship > $O/ship.log 2>&1; rc=$?
echo "$(date -u +%FT%TZ) build+ship rc=$rc"; (( rc == 0 )) || exit 1
unset SIDE_IMAGE SRC
OUT=$O/matched-1 WARMUP_SALT=cache-rerun-1 MATCHED_REPLAY=1 BENCH_PROMPT_CACHE_GIB=3 PROMPTS="code count" XREPS=3 XTOKENS=128 \
  MSTREAMS=2,4 MPROMPTS="code count" MPROMPT_ARMS="c142c1 m138 c142c2" PREFILL_TOO=1 TOPK_BURST_REPS=3 \
  IDLE_WAIT=${IDLE_WAIT:-21600} POST_ARM="$D/stablelog.py $D/mem.py $D/topk.py $D/resume.py $D/coldcheck.py" \
  bash $D/run.sh b142 > $O/run-matched-1.log 2>&1
echo "$(date -u +%FT%TZ) b142 rc=$?"
OUT=$O/straddle-1 MATCHED_REPLAY=1 RESUME_TARGET_TOKENS=5800 BENCH_PROMPT_CACHE_GIB=3 PROMPTS="" XREPS=1 XTOKENS=16 SKIP_MULTI=1 \
  IDLE_WAIT=${IDLE_WAIT:-21600} POST_ARM="$D/resume.py $D/stablelog.py" bash $D/run.sh b142r > $O/run-straddle-1.log 2>&1
echo "$(date -u +%FT%TZ) b142r rc=$?"
