#!/usr/bin/env bash
# 2026-12-04 quick bench of patches 0100-0105, run ON THE HEAD from the recipe root:
#   mkdir -p runs/sweep-20261204/out-fuse && setsid nohup bash runs/sweep-20261204/chain-fuse.sh \
#     > runs/sweep-20261204/out-fuse/chain.log 2>&1 < /dev/null &
# Stops production for the build (memory), builds bench-0105, then the fuse arms (ARMS overrides the list) on the
# chain-adopt protocol (x1, 3 reps x 128 tokens, prose/code/count) plus structured.py after each arm. run.sh restores
# production at the end; a failed build restores it here.
set -u
cd "$(dirname "$0")/../.."
D=runs/sweep-20261204
O=$D/out-fuse
mkdir -p "$O"
log() { echo "$(date -u +%FT%TZ) $*"; }
log "stopping production for the build"
./stop.sh > "$O/stop.log" 2>&1
if ! bash $D/build-0105.sh > "$O/build-0105.log" 2>&1; then
  log "BUILD FAILED (see $O/build-0105.log): restoring production"
  PREPARE=0 ./start.sh restart > "$O/restore-buildfail.log" 2>&1; log "restore rc=$?"; exit 1
fi
log "built: $(tail -1 "$O/build-0105.log")"
OUT=$O PROMPTS="code count" XREPS=3 XTOKENS=128 SKIP_MULTI=1 FORCE=1 MODEL=Inkling-2-Small-DERISKED POST_ARM=$D/structured.py \
  ARMS="${ARMS:-ctlf1 f105 slide relfd cmix mask}" bash $D/run.sh fuse > "$O/run-fuse.log" 2>&1
log "chain done"
