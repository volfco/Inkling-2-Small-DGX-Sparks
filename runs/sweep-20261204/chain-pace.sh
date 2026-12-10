#!/usr/bin/env bash
# 2026-12-04 smoke test of patches 0094-0096, run ON THE HEAD from the recipe root:
#   mkdir -p runs/sweep-20261204/out-pace && setsid nohup bash runs/sweep-20261204/chain-pace.sh \
#     > runs/sweep-20261204/out-pace/chain.log 2>&1 < /dev/null &
# 1. Stop production (it holds ~112 GB of the 121 GB; the nvcc build would compete with it) and build bench-0096.
# 2. pace group: the 0094 grid cap on the side image, bracketed by side-image controls (cap unset = 8), same protocol as
#    chain-adopt.sh (x1, 3 reps x 128 tokens, prose/code/count), so out-adopt/all3 is a cross-image reference. Every arm
#    has ROUND_PROFILE=1, so each m0/m1 carries 0096's engine_accept_depth_* counters.
# 3. ucount arm (0095, diagnostic: timing invalid) with x2/x4 cells too. run.sh restores production at the end.
set -u
cd "$(dirname "$0")/../.."
D=runs/sweep-20261204
O=$D/out-pace
mkdir -p "$O"
log() { echo "$(date -u +%FT%TZ) $*"; }
log "stopping production for the build"
./stop.sh > "$O/stop.log" 2>&1
if ! bash $D/build-0096.sh > "$O/build-0096.log" 2>&1; then
  log "BUILD FAILED (see $O/build-0096.log): restoring production"
  PREPARE=0 ./start.sh restart > "$O/restore-buildfail.log" 2>&1; log "restore rc=$?"; exit 1
fi
log "built: $(tail -1 "$O/build-0096.log")"
OUT=$O PROMPTS="code count" XREPS=3 XTOKENS=128 SKIP_MULTI=1 FORCE=1 MODEL=Inkling-2-Small-DERISKED \
  ARMS="ctlq1 pfb4 pfb2 pfb1 ctlq2" bash $D/run.sh pace > "$O/run-pace.log" 2>&1
log "pace group done"
OUT=$O PROMPTS="code count" XREPS=3 XTOKENS=128 ARMS="ucount" bash $D/run.sh ucount > "$O/run-ucount.log" 2>&1
log "chain done"
