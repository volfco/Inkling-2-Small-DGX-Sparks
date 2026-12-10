#!/usr/bin/env bash
# 2026-12-08: wait for the running chain (PID $1) and any other sweep chain, build bench-adopt5d (diag), then run b121d.
set -u
cd "$(dirname "$0")/../.."
O=runs/sweep-20261204/out-b121; mkdir -p $O
log() { echo "$(date -u +%FT%TZ) $*"; }
waitfree() { while pgrep -f "^bash runs/sweep" > /dev/null; do sleep 30; done; }
while kill -0 "$1" 2>/dev/null; do sleep 30; done
waitfree; log "chains idle: building bench-adopt5d"
PATCH_DIR=runs/adopt-0121/diag SIDE_IMAGE=tensorfold-inkling2-small:bench-adopt5d bash runs/adopt-0121/build-var.sh > $O/build-5d.log 2>&1 || { log "build failed"; exit 1; }
waitfree; log "built; starting chain-b121d"
bash runs/sweep-20261204/chain-b121d.sh
log "queue done"
