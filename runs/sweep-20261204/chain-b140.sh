#!/usr/bin/env bash
# 2026-12-07: quick bench of the 0122-0140 batch on side image bench-0140 (runs/impl-20261206/BENCH-BATCH.md). Run ON
# THE HEAD from the recipe root after build-0140.sh:
#   mkdir -p runs/sweep-20261204/out-0140 && setsid nohup bash runs/sweep-20261204/chain-b140.sh \
#     > runs/sweep-20261204/out-0140/chain.log 2>&1 < /dev/null &
# ROUNDS="a b p" (default all). Round a waits for production to be idle (run.sh's gate); later rounds FORCE (the side
# image is already serving). Each round leaves its last arm serving; the last round restores production.
#   a: decode latency, x1 prose/code/count 3 x 128 (+ mem.py, topk.py on every arm)
#   b: x1 3 x 128 + x2/x4 multi on prose/code/count (0126 caps, 0123, 0137)
#   p: cold 8K/32K prefill x 3 (0132, 0136, 0135, 0137, 0134a, 0138)
set -u
cd "$(dirname "$0")/../.."
D=runs/sweep-20261204; O=$D/out-0140; mkdir -p "$O"
log() { echo "$(date -u +%FT%TZ) $*"; }
R=${ROUNDS:-a b p}
last=${R##* }
arms() { awk -v g="$1" '!/^#/ && NF >= 2 && $2 == g {print $1}' $D/arms.txt | tr '\n' ' '; }
force=${FORCE:-0}
for r in $R; do
  nr=1; [[ "$r" == "$last" ]] && nr=0
  case $r in
    a) log "round a: $(arms b140a)"
       OUT=$O/a PROMPTS="code count" XREPS=3 XTOKENS=128 SKIP_MULTI=1 FORCE=$force NO_RESTORE=$nr IDLE_WAIT=${IDLE_WAIT:-21600} \
         POST_ARM="$D/mem.py $D/topk.py" ARMS="${ARMS_A:-$(arms b140a)}" bash $D/run.sh b140a > "$O/run-a.log" 2>&1 ;;
    b) log "round b: $(arms b140b)"
       OUT=$O/b PROMPTS="code count" XREPS=3 XTOKENS=128 MSTREAMS=2,4 MPROMPTS="code count" MPROMPT_ARMS="$(arms b140b)" \
         FORCE=$force NO_RESTORE=$nr IDLE_WAIT=${IDLE_WAIT:-21600} POST_ARM="$D/mem.py" ARMS="${ARMS_B:-$(arms b140b)}" \
         bash $D/run.sh b140b > "$O/run-b.log" 2>&1 ;;
    p) P=${ARMS_P:-ctlp3 mixr gus2 gus3 mxc8 mxc16 attnwp folp kw ctlp4}
       log "round p: $P"
       OUT=$O/p FORCE=$force NO_RESTORE=$nr IDLE_WAIT=${IDLE_WAIT:-21600} POST_ARM="$D/mem.py" ARMS="$P" \
         bash $D/run.sh prefill > "$O/run-p.log" 2>&1 ;;
  esac
  log "round $r rc=$?"
  force=1
done
log "chain done"
