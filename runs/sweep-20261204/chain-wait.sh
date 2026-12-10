#!/usr/bin/env bash
# 2026-12-04 patch 0097 (TF_INKLING2_PLAIN_WAIT) bench, run ON THE HEAD from the recipe root:
#   mkdir -p runs/sweep-20261204/out-wait && setsid nohup bash runs/sweep-20261204/chain-wait.sh \
#     > runs/sweep-20261204/out-wait/chain.log 2>&1 < /dev/null &
# Stops production for the build (memory), builds bench-0097, runs ctl97 pw1 pw2 pw4 (x1 prose/code/count 3 x 128 plus
# x2/x4 3 x 512); run.sh restores production; a failed build restores it here.
set -u
cd "$(dirname "$0")/../.."
D=runs/sweep-20261204; O=$D/out-wait; mkdir -p "$O"
log() { echo "$(date -u +%FT%TZ) $*"; }
log "stopping production for the build"; ./stop.sh > "$O/stop.log" 2>&1
if ! bash $D/build-0097.sh > "$O/build-0097.log" 2>&1; then
  log "BUILD FAILED (see $O/build-0097.log): restoring production"
  PREPARE=0 ./start.sh restart > "$O/restore-buildfail.log" 2>&1; log "restore rc=$?"; exit 1
fi
log "built: $(tail -1 "$O/build-0097.log")"
OUT=$O PROMPTS="code count" XREPS=3 XTOKENS=128 FORCE=1 MODEL=Inkling-2-Small-DERISKED \
  ARMS="${ARMS:-ctl97 pw1 pw2 pw4}" bash $D/run.sh wait > "$O/run-wait.log" 2>&1
log "chain done"
