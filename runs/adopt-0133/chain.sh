#!/usr/bin/env bash
# 2026-12-07: build + ship bench-adopt3, then (1) the 0133 adoption gate (badopt3: production, flags off, flags on,
# production; all cells + mem/topk/resume/visload), then (2) the cache-dropped check on bench-0141 (b141c, coldcheck.py).
# run.sh restores production after each group.
set -u
cd "$(dirname "$0")/../.."
D=runs/sweep-20261204; A=runs/adopt-0133
bash $A/build.sh > $A/build.log 2>&1 && bash $A/build.sh --ship > $A/ship.log 2>&1; rc=$?
echo "$(date -u +%FT%TZ) build+ship rc=$rc"
(( rc == 0 )) || exit 1
mkdir -p $A/out
OUT=$A/out PROMPTS="code count" XREPS=3 XTOKENS=128 MSTREAMS=2,4 MPROMPTS="code count" \
  MPROMPT_ARMS="a3ctl1 a3off a3on a3ctl2" PREFILL_TOO=1 TOPK_BURST_REPS=3 \
  IDLE_WAIT=${IDLE_WAIT:-21600} POST_ARM="$D/mem.py $D/topk.py $D/resume.py $D/visload.py" bash $D/run.sh badopt3 > $A/out/run.log 2>&1
echo "$(date -u +%FT%TZ) 0133 gate rc=$?"
OUT=$D/out-0141/cold-1 BENCH_PROMPT_CACHE_GIB=3 PROMPTS="" XREPS=1 XTOKENS=16 SKIP_MULTI=1 \
  IDLE_WAIT=${IDLE_WAIT:-21600} POST_ARM="$D/coldcheck.py" bash $D/run.sh b141c > $D/out-0141/run-cold-1.log 2>&1
echo "$(date -u +%FT%TZ) cold check rc=$?"
