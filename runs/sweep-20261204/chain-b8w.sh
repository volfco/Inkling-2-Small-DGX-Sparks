#!/usr/bin/env bash
# 2026-12-09 b8w: PARALLEL=4 vs 8 on production: x1 prose/count (3 x 128), multi x2/x4 (prose, code, count), 8K/32K
# prefill, exact.py, mem.py, sustained x2/x4 eq+timed (prose, code).
set -u
cd "$(dirname "$0")/../.."
D=runs/sweep-20261204; O=$D/out-b8w; mkdir -p $O
OUT=$O/run-1 PROMPTS="count" XREPS=3 XTOKENS=128 MSTREAMS=2,4 MPROMPTS="code count" MPROMPT_ARMS="ctl8a p8a ctl8b p8b" \
  PREFILL_TOO=1 IDLE_WAIT=${IDLE_WAIT:-21600} POST_ARM="$D/mem.py $D/sustain_arm.py" bash $D/run.sh b8w > $O/run-1.log 2>&1
echo "$(date -u +%FT%TZ) b8w rc=$?"
