#!/usr/bin/env bash
# 2026-12-04 patch 0097 nodraft check, run ON THE HEAD from the recipe root (production must be idle):
#   mkdir -p runs/sweep-20261204/out-probe97 && setsid nohup bash runs/sweep-20261204/probe97.sh \
#     > runs/sweep-20261204/out-probe97/chain.log 2>&1 < /dev/null &
# Two fresh boots of bench-0097 (PLAIN_WAIT=1, then none): probe97.py on prompt 5, then exact.py; then production.
set -u
cd "$(dirname "$0")/../.."
D=runs/sweep-20261204; O=$D/out-probe97; mkdir -p "$O"
for v in $(compgen -e | grep -E '^TF_INKLING2_' || true); do unset "$v"; done
envval() { sed -n "s/^$1=//p" .env | tail -1; }
PORT=$(envval PORT); export API_URL="http://127.0.0.1:${PORT:-8888}" API_KEY="$(envval TENSORFOLD_API_KEY)"
log() { echo "$(date -u +%FT%TZ) $*"; }
healthy() { curl -sf -m 5 "$API_URL/health" > /dev/null; }
boot() { local logf=$1; shift; env "$@" PREPARE=0 ./start.sh restart > "$logf" 2>&1
  for _ in $(seq 120); do healthy && return 0; sleep 5; done; return 1; }
for arm in "pw1 TF_INKLING2_PLAIN_WAIT=1" "ctl"; do
  set -- $arm; name=$1; shift
  log "== $name: booting bench-0097 $*"
  if ! boot "$O/$name-restart.log" IMAGE=tensorfold-inkling2-small:bench-0097 "$@"; then log "$name: never healthy"; continue; fi
  docker exec inkling2-small-tf printenv | grep -E '^TF_INKLING2_PLAIN' > "$O/$name-env.txt" || true
  python3 $D/probe97.py > "$O/$name-probe.txt" 2>&1; cat "$O/$name-probe.txt"
  python3 tools/exact.py > "$O/$name-exact.txt" 2>&1; awk '$1=="5"' "$O/$name-exact.txt"
done
log "restoring production"; PREPARE=0 ./start.sh restart > "$O/restore.log" 2>&1
for _ in $(seq 120); do healthy && break; sleep 5; done
healthy && log "restored: $(docker inspect -f '{{.Config.Image}}' inkling2-small-tf) health ok" || log "RESTORE: health never came back"
log "probe done"
