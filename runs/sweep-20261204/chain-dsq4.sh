#!/usr/bin/env bash
# 2026-12-05 short test of upstream PR #12's 0091 (DSpark Q4 reduced() fix), run ON THE HEAD from the recipe root:
#   mkdir -p runs/sweep-20261204/out-dsq4 && setsid nohup bash runs/sweep-20261204/chain-dsq4.sh \
#     > runs/sweep-20261204/out-dsq4/chain.log 2>&1 < /dev/null &
# Waits for production to be idle, stops it for the build (memory), builds bench-0091d, runs ctl91 dsq4 dsq4r0 (x1
# prose/code/count 3 x 128, no x2/x4); run.sh restores production; a failed build restores it here.
set -u
cd "$(dirname "$0")/../.."
D=runs/sweep-20261204; O=$D/out-dsq4; mkdir -p "$O"
log() { echo "$(date -u +%FT%TZ) $*"; }
envval() { sed -n "s/^$1=//p" .env | tail -1; }
PORT=$(envval PORT); PORT=${PORT:-8888}; KEY=$(envval TENSORFOLD_API_KEY)
running() { curl -s -m 10 ${KEY:+-H "Authorization: Bearer $KEY"} "http://127.0.0.1:$PORT/metrics" | awk '/^tensorfold:requests_running[ {]/ {s += $NF} END {print s + 0}'; }
quiet=0; waited=0
while (( quiet < 60 )); do
  if [[ "$(running)" == 0 ]]; then quiet=$((quiet + 5)); else quiet=0; fi
  (( waited >= 1800 )) && { log "production never idle for 60 s in 30 min: not starting"; exit 3; }
  sleep 5; waited=$((waited + 5))
done
log "production idle; stopping it for the build"; ./stop.sh > "$O/stop.log" 2>&1
if ! bash $D/build-0091d.sh > "$O/build-0091d.log" 2>&1; then
  log "BUILD FAILED (see $O/build-0091d.log): restoring production"
  PREPARE=0 ./start.sh restart > "$O/restore-buildfail.log" 2>&1; log "restore rc=$?"; exit 1
fi
log "built: $(tail -1 "$O/build-0091d.log")"
OUT=$O PROMPTS="code count" XREPS=3 XTOKENS=128 SKIP_MULTI=1 FORCE=1 MODEL=Inkling-2-Small-DERISKED \
  ARMS="${ARMS:-ctl91 dsq4 dsq4r0}" bash $D/run.sh dsq4 > "$O/run-dsq4.log" 2>&1
log "chain done"
