#!/usr/bin/env bash
# 2026-12-08 b121: after the lc chain (WAIT_PID), build+ship bench-adopt4 (production + rebased 0121), then alternate
# flag-off / LOAD_PREFETCH=3 boots with the standard x1/x2/x4 + prefill cells, exact.py and mem.py.
set -u
cd "$(dirname "$0")/../.."
D=runs/sweep-20261204; O=$D/out-b121; mkdir -p $O
[[ -n "${WAIT_PID:-}" ]] && while kill -0 "$WAIT_PID" 2>/dev/null; do sleep 30; done
bash runs/adopt-0121/build.sh > $O/build.log 2>&1 && bash runs/adopt-0121/build.sh --ship > $O/ship.log 2>&1; rc=$?
echo "$(date -u +%FT%TZ) build+ship rc=$rc"; (( rc == 0 )) || exit 1
OUT=$O/run-1 PROMPTS="count" XREPS=3 XTOKENS=128 PREFILL_TOO=1 IDLE_WAIT=${IDLE_WAIT:-21600} \
  POST_ARM="$D/mem.py" bash $D/run.sh b121 > $O/run-1.log 2>&1
echo "$(date -u +%FT%TZ) b121 rc=$?"
