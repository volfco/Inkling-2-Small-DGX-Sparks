#!/usr/bin/env bash
# 2026-12-09 cold startup anon: waits for any running chain/run.sh (never for other queue scripts), builds the side
# image bench-adopt6m (production + runs/cold-anon/patches/0141), waits again, then runs chain-cold1.sh.
# Run ON THE HEAD from the recipe root: nohup setsid bash runs/cold-anon/queue-cold1.sh > runs/cold-anon/queue-cold1.log 2>&1 &
set -u
cd "$(dirname "$0")/../.."
busy() { pgrep -f '^bash runs/sweep-20261204/(chain-[^ ]*\.sh|run\.sh)' > /dev/null; }
log() { echo "$(date -u +%FT%TZ) $*"; }
log "waiting for chains: $(pgrep -af '^bash runs/sweep-20261204/(chain-[^ ]*\.sh|run\.sh)' | tr '\n' ';')"
while busy; do sleep 60; done
log "building bench-adopt6m"
PATCH_DIR=runs/cold-anon/patches SIDE_IMAGE=tensorfold-inkling2-small:bench-adopt6m \
  bash runs/adopt-0121/build-var.sh > runs/sweep-20261204/out-b121/build-6m.log 2>&1 || { log "build failed"; exit 1; }
log "built; waiting for chains again"
while busy; do sleep 60; done
log "starting chain-cold1"
bash runs/sweep-20261204/chain-cold1.sh
log "chain-cold1 finished"
