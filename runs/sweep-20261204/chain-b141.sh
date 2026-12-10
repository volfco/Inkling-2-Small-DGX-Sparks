#!/usr/bin/env bash
# 2026-12-07 b141 (revised 0133, 0138, new 0141): the matched run from runs/impl-20261206/README.md, one repetition.
# Waits for the bench-0141 build+ship; run.sh restores production at the end (also on failure).
set -u
cd "$(dirname "$0")/../.."
D=runs/sweep-20261204; O=$D/out-0141
until grep -q "^rc=" $O/ship.log 2>/dev/null; do sleep 30; done
grep -q "^rc=0" $O/ship.log || { echo "ship failed"; exit 1; }
OUT=$O/matched-1 WARMUP_SALT=cache-rerun-1 MATCHED_REPLAY=1 BENCH_PROMPT_CACHE_GIB=3 PROMPTS="code count" XREPS=3 XTOKENS=128 \
  PREFILL_TOO=1 TOPK_BURST_REPS=3 IDLE_WAIT=${IDLE_WAIT:-21600} POST_ARM="$D/mem.py $D/topk.py $D/resume.py" \
  bash $D/run.sh b141 > "$O/run-matched-1.log" 2>&1
echo "$(date -u +%FT%TZ) b141 matched-1 rc=$?"
