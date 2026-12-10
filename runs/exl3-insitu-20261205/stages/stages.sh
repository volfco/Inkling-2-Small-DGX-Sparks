#!/usr/bin/env bash
# stages.sh (2026-12-05): two EXL3 grouped-decode expert-kernel questions, run ON THE HEAD from ~/exl3-stages.
# That directory holds this script, dec_insitu.cpp (TRIALS + per-trial output) and aux.cu.
#   build  rebuilds production's exl3_experts.cu (~/dec-price/k, md5-identical to 32fd819c21ec) at
#          DEC_STAGES 2..6 (k tiles in flight a warp; production 3), into e<S>.fatbin, in production's image.
#   sweep  production running but idle (checked before each run). Five rounds of all five variants, in rotated
#          order, over production's (k2, R, D) cells. TRIALS=7: median and spread, not only the min.
#   layers production STOPPED. LAYERS=1 vs LAYERS=40 (~40-60 GB of expert weights, production's footprint) at
#          NPLAN=48, R=1 cells (exact D) plus two R=3 cells, 3 interleaved rounds. Tests TLB reach.
#          Then production restarts (PREPARE=0 ./start.sh restart) and health is checked.
# usage: setsid nohup bash stages.sh [build|sweep|layers|all] > chain.log 2>&1 < /dev/null &
set -uo pipefail
cd "$(dirname "$0")"
log() { echo "$(date -u +%FT%TZ) $*"; }
REC=~/Inkling-2-Small-DGX-Sparks
KEY=$(sed -n 's/^TENSORFOLD_API_KEY=//p' $REC/.env | tail -1)
running() { curl -s -m 10 -H "Authorization: Bearer $KEY" http://127.0.0.1:8000/metrics | awk '/^tensorfold:requests_running[ {]/ {s += $NF} END {print s + 0}'; }
waitidle() { for _ in $(seq 60); do [[ "$(running)" == 0 ]] && return 0; log "production busy, waiting"; sleep 30; done; return 1; }
healthy() { curl -sf -m 5 http://127.0.0.1:8000/health > /dev/null; }
IMG=tensorfold-inkling2-small:tp4-29b5f93
d() { docker run --rm --gpus all --network none --user "$(id -u):$(id -g)" -e HOME=/tmp -v "$PWD:/w" -w /w "$@"; }
B() { local out=$1 fb=$2; shift 2; echo "## $fb: $*" >> $out; d --entrypoint env $IMG "$@" ./dec_insitu $fb aux.fatbin $CELLS >> $out 2>&1; }
STEP=${1:-all}
VARIANTS="2 3 4 5 6"

if [[ $STEP == build || $STEP == all ]]; then
  log "build"
  for S in $VARIANTS; do
    rm -rf k$S; cp -r ~/dec-price/k k$S
    sed -i "s/DEC_STAGES = 3;/DEC_STAGES = $S;/" k$S/exl3_grouped_dec.cuh
    grep -q "DEC_STAGES = $S;" k$S/exl3_grouped_dec.cuh || { log "sed failed for $S"; exit 1; }
    d --entrypoint nvcc $IMG -fatbin -O3 --expt-relaxed-constexpr -I/w/k$S -gencode=arch=compute_121,code=sm_121 \
      /w/k$S/exl3_experts.cu -o /w/e$S.fatbin > build-$S.log 2>&1 || { log "nvcc failed for $S"; cat build-$S.log; }
  done
  d --entrypoint nvcc $IMG -fatbin -O3 -gencode=arch=compute_121,code=sm_121 aux.cu -o aux.fatbin > build-aux.log 2>&1
  d --entrypoint g++ $IMG -O2 -std=c++17 -I/usr/local/cuda/include dec_insitu.cpp -L/usr/local/cuda/lib64 -lcuda -o dec_insitu \
    > build-bench.log 2>&1 || { log "bench build failed"; cat build-bench.log; exit 1; }
  md5sum e*.fatbin ~/exl3-insitu/exl3_experts.fatbin | tee fatbins.md5
  log "build done"
fi

# production's x1/x4 cells: D from runs/exl3-insitu-20261205/ucount_fit.py (R=2 12.8, R=3 17.7, R=4 21.6 / x4 24.9,
# R=5 24.5), each on both sides of its wave step
CELLS_SWEEP="gu:4:8:1 gu:4:13:2 gu:4:17:3 gu:4:18:3 gu:4:20:4 gu:4:21:4 gu:4:22:4 gu:4:25:4 gu:4:24:5 gu:4:25:5
             gu:6:8:1 gu:6:13:2 gu:6:17:3 gu:6:18:3 gu:6:21:4 gu:6:22:4 gu:6:25:4 gu:6:25:5
             dn:6:13:2 dn:6:17:3 dn:6:18:3 dn:6:21:4 dn:6:22:4 dn:6:25:4 dn:6:25:5
             dn:8:13:2 dn:8:17:3 dn:8:18:3 dn:8:21:4 dn:8:25:4 dn:8:25:5"
if [[ $STEP == sweep || $STEP == all ]]; then
  log "sweep"
  CELLS=$CELLS_SWEEP
  set -- $VARIANTS; n=$#
  for round in 1 2 3 4 5; do
    order=$(for i in $(seq 0 $((n - 1))); do j=$(( (i + round - 1) % n + 1 )); eval echo \${$j}; done | tr '\n' ' ')
    for S in $order; do
      waitidle || { log "production never idle: stopping the sweep"; break 2; }
      B sweep-$S.txt e$S.fatbin TRIALS=7 SK=prod DN1=prod TIMING=ev
      log "round $round S=$S done"
    done
  done
  log "sweep done"
fi

if [[ $STEP == layers || $STEP == all ]]; then
  log "layers: stopping production"
  waitidle || log "production busy: stopping anyway"
  (cd $REC && ./stop.sh) > stop.log 2>&1
  CELLS="gu:4:8:1 gu:6:8:1 dn:6:8:1 dn:8:8:1 gu:4:17:3 dn:6:17:3"
  for round in 1 2 3; do
    for L in 1 40; do
      B layers.txt e3.fatbin TRIALS=7 SK=prod DN1=prod TIMING=ev LAYERS=$L NPLAN=48
      log "round $round LAYERS=$L done"
    done
  done
  log "layers done: restarting production"
  (cd $REC && PREPARE=0 ./start.sh restart) > restart.log 2>&1
  for _ in $(seq 120); do healthy && break; sleep 5; done
  healthy && log "restored: health ok" || log "RESTORE: health never came back"
fi
log "stages chain done"
