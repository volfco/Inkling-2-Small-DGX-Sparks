#!/usr/bin/env bash
# 2026-12-06 round 3 (runs/review-20261205/NEXT.md §5, rank 1 after round 2): the prompt all-reduce overlap arms on
# production's image (0091 is in it), with a fresh ctlp1 as the one control. Run ON THE HEAD from the recipe root:
#   mkdir -p runs/sweep-20261204/out-p3 && setsid nohup bash runs/sweep-20261204/chain-prefill.sh \
#     > runs/sweep-20261204/out-p3/chain.log 2>&1 < /dev/null &
# run.sh restores production at the end (no NO_RESTORE). roce0pipe runs last: it once stopped rank 1 in
# ncclBroadcast. bench.py waits up to 3600 s a request and bash defers run.sh's TERM trap until its child returns, so
# a watchdog kills stuck bench.py/exact.py processes past DEADLINE seconds; run.sh then falls through to restore.
set -u
cd "$(dirname "$0")/../.."
D=runs/sweep-20261204; O=$D/out-p3; mkdir -p "$O"
DEADLINE=${DEADLINE:-4200}
log() { echo "$(date -u +%FT%TZ) $*"; }
PORT=$(sed -n 's/^PORT=//p' .env | tail -1); PORT=${PORT:-8888}; KEY=$(sed -n 's/^TENSORFOLD_API_KEY=//p' .env | tail -1)
running() { curl -s -m 10 ${KEY:+-H "Authorization: Bearer $KEY"} "http://127.0.0.1:$PORT/metrics" | awk '/^tensorfold:requests_running[ {]/ {s += $NF} END {print s + 0}'; }
quiet=0; waited=0
while (( quiet < 60 )); do
  if curl -sf -m 5 "http://127.0.0.1:$PORT/health" > /dev/null && [[ "$(running)" == 0 ]]; then quiet=$((quiet + 5)); else quiet=0; fi
  (( waited >= 1800 )) && { log "production never idle for 60 s in 30 min: not starting"; exit 3; }
  sleep 5; waited=$((waited + 5))
done
log "production idle; prefill arms (deadline ${DEADLINE}s)"
OUT=$O FORCE=1 MODEL=Inkling-2-Small-DERISKED ARMS="ctlp1 roce0 roce0half roce0pipe" bash $D/run.sh prefill > "$O/run.log" 2>&1 &
pid=$!
t=0
while kill -0 $pid 2>/dev/null; do
  sleep 10; t=$((t + 10))
  if (( t >= DEADLINE )); then
    log "DEADLINE: killing stuck bench.py/exact.py so run.sh restores production"
    pkill -TERM -f 'tools/bench.py|tools/exact.py'; kill -TERM $pid
    for _ in $(seq 60); do kill -0 $pid 2>/dev/null || break; pkill -TERM -f 'tools/bench.py|tools/exact.py'; sleep 10; done
    break
  fi
done
wait $pid; log "run.sh rc=$?"
curl -sf -m 5 "http://127.0.0.1:$PORT/health" > /dev/null && log "production health ok: $(docker inspect -f '{{index .Config.Labels "tf.patches"}}' "$(docker inspect -f '{{.Config.Image}}' inkling2-small-tf)")" \
  || { log "production NOT healthy: restarting"; PREPARE=0 ./start.sh restart > "$O/final-restart.log" 2>&1; log "restart rc=$?"; }
log "chain done"
