#!/usr/bin/env bash
# 2026-12-08 sus: after the b142 chain (WAIT_PID), sustained decode on the production image (continue.md items 1 and 3):
# ctls1, tx0 (TOPK_EXCHANGE=0), par6, par8, ctls2; minimal standard cells, then mem.py and sustain_arm.py per arm.
set -u
cd "$(dirname "$0")/../.."
D=runs/sweep-20261204; O=$D/out-sus; mkdir -p $O
[[ -n "${WAIT_PID:-}" ]] && while kill -0 "$WAIT_PID" 2>/dev/null; do sleep 30; done
echo "$(date -u +%FT%TZ) start"
OUT=$O/run-1 PROMPTS="" XREPS=1 XTOKENS=16 SKIP_MULTI=1 IDLE_WAIT=${IDLE_WAIT:-21600} \
  POST_ARM="$D/mem.py $D/sustain_arm.py" bash $D/run.sh sus > $O/run-1.log 2>&1
echo "$(date -u +%FT%TZ) sus rc=$?"
