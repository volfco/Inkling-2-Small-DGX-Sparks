#!/usr/bin/env bash
# 2026-12-06 Tier 1b: TF_INKLING2_SHARED_DEPTH (0116) arms unl0/sd1/sd2 on the side image bench-0116
# (= production + 0109 + 0116), x2 + x4 multi on prose/code/count, VERIFY_TRACE + TF_SHARED_PRICE_LOG + SHARED_UNLATCH
# in every arm (sd0 is the exact 0109 baseline: SHARED_DEPTH=0 on the same image). Needs start.sh to forward
# TF_SHARED_* (checked below: aborts otherwise). Run ON THE HEAD from the recipe root:
#   mkdir -p runs/sweep-20261204/out-sdep && setsid nohup bash runs/sweep-20261204/chain-sdep.sh \
#     > runs/sweep-20261204/out-sdep/chain.log 2>&1 < /dev/null &
# run.sh restores production at the end. A watchdog as chain-prefill.sh.
set -u
cd "$(dirname "$0")/../.."
D=runs/sweep-20261204; O=$D/out-sdep; mkdir -p "$O"
DEADLINE=${DEADLINE:-3600}
log() { echo "$(date -u +%FT%TZ) $*"; }
grep -q 'TF_SHARED' start.sh || { log "start.sh does not forward TF_SHARED_*: not starting"; exit 2; }
docker image inspect tensorfold-inkling2-small:bench-0116 > /dev/null 2>&1 || { log "bench-0116 is not built: not starting"; exit 2; }
PORT=$(sed -n 's/^PORT=//p' .env | tail -1); PORT=${PORT:-8888}; KEY=$(sed -n 's/^TENSORFOLD_API_KEY=//p' .env | tail -1)
running() { curl -s -m 10 ${KEY:+-H "Authorization: Bearer $KEY"} "http://127.0.0.1:$PORT/metrics" | awk '/^tensorfold:requests_running[ {]/ {s += $NF} END {print s + 0}'; }
quiet=0; waited=0
while (( quiet < 60 )); do
  if curl -sf -m 5 "http://127.0.0.1:$PORT/health" > /dev/null && [[ "$(running)" == 0 ]]; then quiet=$((quiet + 5)); else quiet=0; fi
  (( waited >= 1800 )) && { log "production never idle for 60 s in 30 min: not starting"; exit 3; }
  sleep 5; waited=$((waited + 5))
done
log "production idle; sdep arms (deadline ${DEADLINE}s)"
OUT=$O FORCE=1 MODEL=Inkling-2-Small-DERISKED XREPS=3 XTOKENS=512 MSTREAMS=2,4 \
  LOGGREP='verify rows=|hold streams=|dspark hold slot=|shared price: ' MPROMPTS="code count" MPROMPT_ARMS="sd0 sd1 sd2" \
  ARMS="sd0 sd1 sd2" bash $D/run.sh sdep > "$O/run.log" 2>&1 &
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
