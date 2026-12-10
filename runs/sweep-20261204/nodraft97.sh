#!/usr/bin/env bash
# 2026-12-05: does TF_INKLING2_PLAIN_WAIT (0097, adopted at 2) change a "draft": false reply after multi-stream load?
# Prompt 5's nodraft sha read 751bfd6dfd73 (= its serial) in all six arms with PLAIN_WAIT set and a full bench before
# exact.py, 4c40824e8bf3 everywhere else. Run ON THE HEAD from the recipe root (production must be idle):
#   mkdir -p runs/sweep-20261204/out-nodraft97 && setsid nohup bash runs/sweep-20261204/nodraft97.sh \
#     > runs/sweep-20261204/out-nodraft97/chain.log 2>&1 < /dev/null &
# Phase pw2: production as is (no restart). Phase pw0: restart with TF_INKLING2_PLAIN_WAIT=0. Each: x2/x4 multi suite
# (as run.sh), probe97.py (prompt 5 nodraft/drafted with draft counters), exact.py. Then production is restarted as is.
set -u
cd "$(dirname "$0")/../.."
D=runs/sweep-20261204; O=$D/out-nodraft97; mkdir -p "$O"
for v in $(compgen -e | grep -E '^TF_INKLING2_' || true); do unset "$v"; done
envval() { sed -n "s/^$1=//p" .env | tail -1; }
PORT=$(envval PORT); export API_URL="http://127.0.0.1:${PORT:-8888}" API_KEY="$(envval TENSORFOLD_API_KEY)"
log() { echo "$(date -u +%FT%TZ) $*"; }
healthy() { curl -sf -m 5 "$API_URL/health" > /dev/null; }
M=Inkling-2-Small-DERISKED
phase() {
  local name=$1
  docker exec inkling2-small-tf printenv | grep -E '^TF_INKLING2_PLAIN' > "$O/$name-env.txt" || echo "PLAIN_WAIT unset" > "$O/$name-env.txt"
  log "$name: $(cat "$O/$name-env.txt"): multi suite"
  python3 -I tools/bench.py --model $M --suite multi --streams 2,4 --reps 3 --decode-tokens 512 --salt sweep1204 \
    --label $name --out "$O/$name-multi.json" > "$O/$name-multi.txt" 2>&1
  python3 $D/probe97.py > "$O/$name-probe.txt" 2>&1; cat "$O/$name-probe.txt"
  python3 tools/exact.py > "$O/$name-exact.txt" 2>&1; awk '$1=="5"' "$O/$name-exact.txt"
}
phase pw2
log "restart with TF_INKLING2_PLAIN_WAIT=0"
TF_INKLING2_PLAIN_WAIT=0 PREPARE=0 ./start.sh restart > "$O/pw0-restart.log" 2>&1
for _ in $(seq 120); do healthy && break; sleep 5; done
healthy && phase pw0 || log "pw0: never healthy"
log "restoring production"; PREPARE=0 ./start.sh restart > "$O/restore.log" 2>&1
for _ in $(seq 120); do healthy && break; sleep 5; done
healthy && log "restored: $(docker exec inkling2-small-tf printenv | grep PLAIN_WAIT) health ok" || log "RESTORE: health never came back"
log "nodraft97 done"
