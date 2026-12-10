#!/usr/bin/env bash
# 2026-12-05 drafter M0 arm (NEXT.md item 2), run ON THE HEAD from the recipe root:
#   mkdir -p runs/sweep-20261204/out-q4 && setsid nohup bash runs/sweep-20261204/chain-q4.sh \
#     > runs/sweep-20261204/out-q4/chain.log 2>&1 < /dev/null &
# Waits for the x2/x4 bench (runs/review-20261205/x24/finished) and 60 s of idle production, then runs ctlq q4off
# (x1 prose 40 x 512, no x2/x4) on bench-0098; run.sh restores production at the end.
set -u
cd "$(dirname "$0")/../.."
D=runs/sweep-20261204; O=$D/out-q4; mkdir -p "$O"
log() { echo "$(date -u +%FT%TZ) $*"; }
envval() { sed -n "s/^$1=//p" .env | tail -1; }
PORT=$(envval PORT); PORT=${PORT:-8888}; KEY=$(envval TENSORFOLD_API_KEY)
running() { curl -s -m 10 ${KEY:+-H "Authorization: Bearer $KEY"} "http://127.0.0.1:$PORT/metrics" | awk '/^tensorfold:requests_running[ {]/ {s += $NF} END {print s + 0}'; }
w=0; until [[ -e runs/review-20261205/x24/finished ]]; do sleep 10; w=$((w + 10)); (( w > 3600 )) && { log "x24 never finished"; exit 3; }; done
quiet=0; waited=0
while (( quiet < 60 )); do
  if [[ "$(running)" == 0 ]]; then quiet=$((quiet + 5)); else quiet=0; fi
  (( waited >= 1800 )) && { log "production never idle for 60 s in 30 min: not starting"; exit 3; }
  sleep 5; waited=$((waited + 5))
done
log "production idle; running q4"
OUT=$O XREPS=40 XTOKENS=512 SKIP_MULTI=1 FORCE=1 MODEL=Inkling-2-Small-DERISKED \
  ARMS="${ARMS:-ctlq q4off}" bash $D/run.sh q4 > "$O/run-q4.log" 2>&1
log "chain done"
