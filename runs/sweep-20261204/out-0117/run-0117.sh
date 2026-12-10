#!/usr/bin/env bash
# 0117/0118 same-window A/B on the head (2026-12-06). Side image bench-0117-0118 = production's 0109 image (73a669ad5676)
# + patches/0117 (tf_ink2_mix_cl_c4608 at 53 registers against 93) and patches/0118 (EXL3 decode on one kernel a width,
# TF_INKLING2_EXL3_DEC_FAST, plus TF_INKLING2_EXL3_DEC_SWZ). Both are default-off, keyed off flags:
#   ctln  : production's image, flag defaults          -> the control
#   mix53 : bench-0117-0118, EXL3_DEC_FAST=0           -> 0117 alone (the mix_cl_c4608 register fix)
#   decf  : bench-0117-0118, EXL3_DEC_FAST=1 [DEC_SWZ] -> 0117 + 0118 (the width-specialized dec kernels)
# Every arm gets TF_INKLING2_ROUND_PROFILE=1. Arms run in one window; image and flags are read back from both ranks'
# container environments and from docker inspect on every arm. Production is restored at the end, also on failure.
#   ARMS="ctln mix53 decf"|"ctln mix53" DEC_SWZ="" sets which arms run and 0118's grid (empty: 0118's default = swz 1).
#   setsid nohup bash runs/sweep-20261204/out-0117/run-0117.sh > runs/sweep-20261204/out-0117/run.log 2>&1 &
set -uo pipefail
cd "$(dirname "$0")/../../.."
OUT=runs/sweep-20261204/out-0117
ARMS=${ARMS:-"ctln mix53 decf"}
DEC_SWZ=${DEC_SWZ:-}
PROD_IMAGE=${PROD_IMAGE:-tensorfold-inkling2-small:tp4-29b5f93}
SIDE_IMAGE=${SIDE_IMAGE:-tensorfold-inkling2-small:bench-0117-0118}
mkdir -p "$OUT"
envval() { sed -n "s/^$1=//p" .env | tail -1; }
export API_URL="http://127.0.0.1:${PORT:-8000}"
export API_KEY="${API_KEY:-$(envval TENSORFOLD_API_KEY)}"
AUTH=(); [[ -z "$API_KEY" ]] || AUTH=(-H "Authorization: Bearer $API_KEY")
C=${CONTAINER_NAME:-$(envval CONTAINER_NAME)}; C=${C:-inkling2-small-tf}
W=$(envval WORKER1); W=${W:-colum@10.50.0.11}
SALT=sweep1204
log() { echo "$(date -u +%FT%TZ) $*"; }
healthy() { curl -sf -m 5 "$API_URL/health" > /dev/null; }
counter() { curl -s -m 10 "${AUTH[@]}" "$API_URL/metrics" | awk -v k="^tensorfold:$1[ {]" '$0 ~ k {s += $NF} END {print s + 0}'; }
metrics() { curl -s -m 15 "${AUTH[@]}" "$API_URL/metrics" > "$1" || echo "# scrape failed" > "$1"; }
model() { curl -s -m 10 "${AUTH[@]}" "$API_URL/v1/models" | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"][0]["id"])'; }

idle_gate() {
  local quiet=0 waited=0
  healthy || { log "production is not answering: no idle gate (this window starts with it stopped)"; return 0; }
  while (( quiet < 60 )); do
    if healthy && [[ "$(counter requests_running)" == 0 && "$(counter requests_waiting)" == 0 ]]; then quiet=$((quiet + 5)); else quiet=0; fi
    (( waited >= 1800 )) && { log "production never idle for 60 s in 1800 s: not starting"; exit 3; }
    sleep 5; waited=$((waited + 5))
  done
  log "production idle (requests_running 0, requests_waiting 0 for 60 s)"
}

restart() {   # restart LOGFILE [VAR=value ...]
  local logf=$1; shift
  local t0=$SECONDS
  env "$@" PREPARE=0 ./start.sh restart > "$logf" 2>&1
  local rc=$?
  local tries=120; (( rc == 0 )) || tries=12
  for _ in $(seq "$tries"); do healthy && break; sleep 5; done
  healthy || { log "health never came back (start.sh rc=$rc; see $logf)"; return 1; }
  (( rc == 0 )) || log "start.sh rc=$rc but /health is up (see $logf)"
  log "restart done in $((SECONDS - t0)) s (start.sh rc=$rc)"
  return 0
}

restored=0
restore() {
  (( restored )) && return; restored=1
  log "restoring production (.env only)"
  if restart "$OUT/restore.log"; then
    docker exec "$C" printenv | grep -E '^(TF_INKLING2|TF_SHARED)_' | sort > "$OUT/env-production-after.txt"
    docker inspect -f '{{.Config.Image}} {{.Image}} {{index .Config.Labels "tf.patches"}}' "$C" > "$OUT/image-production-after.txt"
    metrics "$OUT/m-restored.txt"
    grep -q '^tensorfold:engine_rounds_total' "$OUT/m-restored.txt" && log "WARNING: ROUND_PROFILE counters still on after restore" || log "restored: $(cat "$OUT/image-production-after.txt"), health ok, ROUND_PROFILE off"
    ssh -n -o BatchMode=yes -o ConnectTimeout=15 "$W" "docker inspect -f '{{.Config.Image}} {{.Image}} {{index .Config.Labels \"tf.patches\"}}' $C" > "$OUT/image-production-after-rank1.txt" 2>&1
    ssh -n -o BatchMode=yes -o ConnectTimeout=15 "$W" "docker exec $C printenv" | grep -E '^(TF_INKLING2|TF_SHARED)_' | sort > "$OUT/env-production-after-rank1.txt"
  else
    log "RESTORE FAILED: run ./start.sh restart by hand"
  fi
}
trap restore EXIT
trap 'exit 130' INT TERM HUP

idle_gate
MODEL=$(model) || MODEL=""
[[ -n "$MODEL" ]] && echo "$MODEL" > "$OUT/model.txt" || log "no model id yet (production is down): each arm reads it after its own boot"
export MODEL
docker exec "$C" printenv | grep -E '^(TF_INKLING2|TF_SHARED)_' | sort > "$OUT/env-production-before.txt"
docker inspect -f '{{.Config.Image}} {{.Image}} {{index .Config.Labels "tf.patches"}}' "$C" > "$OUT/image-production-before.txt"
log "before: $(cat "$OUT/image-production-before.txt"), model $MODEL"

for arm in $ARMS; do
  A=$OUT/$arm; mkdir -p "$A"
  case $arm in
    ctln)  IMG=$PROD_IMAGE; VARS=(TF_INKLING2_ROUND_PROFILE=1); WANT=""; DESC="production $(basename "$PROD_IMAGE"), flag defaults" ;;
    mix53) IMG=$SIDE_IMAGE; VARS=(TF_INKLING2_ROUND_PROFILE=1 TF_INKLING2_EXL3_DEC_FAST=0); WANT="0"; DESC="0117 alone (EXL3_DEC_FAST=0)" ;;
    decf)  IMG=$SIDE_IMAGE; VARS=(TF_INKLING2_ROUND_PROFILE=1 TF_INKLING2_EXL3_DEC_FAST=1); WANT="1"; DESC="0117+0118 (EXL3_DEC_FAST=1)"
           [[ -z "$DEC_SWZ" ]] || VARS+=(TF_INKLING2_EXL3_DEC_SWZ="$DEC_SWZ") ;;
    *) log "unknown arm $arm"; continue ;;
  esac
  log "== $arm: $DESC, image $IMG, restarting with ${VARS[*]}"
  restart "$A/restart.log" IMAGE="$IMG" "${VARS[@]}" || { log "$arm: restart/health failed: skipped"; continue; }
  docker inspect -f '{{.Config.Image}} {{.Image}} {{index .Config.Labels "tf.patches"}}' "$C" > "$A/image.txt"
  ssh -n -o BatchMode=yes -o ConnectTimeout=15 "$W" "docker inspect -f '{{.Config.Image}} {{.Image}} {{index .Config.Labels \"tf.patches\"}}' $C" > "$A/image-rank1.txt" 2>&1
  docker exec "$C" printenv | grep -E '^(TF_INKLING2|TF_SHARED)_' | sort > "$A/env-rank0.txt"
  ssh -n -o BatchMode=yes -o ConnectTimeout=15 "$W" "docker exec $C printenv" | grep -E '^(TF_INKLING2|TF_SHARED)_' | sort > "$A/env-rank1.txt" 2>&1
  log "$arm: rank0 $(cat "$A/image.txt")"; log "$arm: rank1 $(cat "$A/image-rank1.txt")"
  [[ "$(awk '{print $2}' "$A/image.txt")" == "$(awk '{print $2}' "$A/image-rank1.txt")" ]] && log "$arm: the two ranks run the same image id" || log "$arm: WARNING image ids differ between the ranks"
  grep -qx "TF_INKLING2_ROUND_PROFILE=1" "$A/env-rank0.txt" && grep -qx "TF_INKLING2_ROUND_PROFILE=1" "$A/env-rank1.txt" \
    && log "$arm: ROUND_PROFILE=1 on both ranks" || log "$arm: WARNING ROUND_PROFILE missing on a rank"
  if [[ -n "$WANT" ]]; then
    grep -qx "TF_INKLING2_EXL3_DEC_FAST=$WANT" "$A/env-rank0.txt" && grep -qx "TF_INKLING2_EXL3_DEC_FAST=$WANT" "$A/env-rank1.txt" \
      && log "$arm: EXL3_DEC_FAST=$WANT on both ranks" || log "$arm: WARNING EXL3_DEC_FAST=$WANT missing on a rank"
  else
    grep -q '^TF_INKLING2_EXL3_DEC_FAST=' "$A/env-rank0.txt" && log "$arm: WARNING EXL3_DEC_FAST is set in the control" || log "$arm: control has no EXL3_DEC_FAST, as production"
  fi
  [[ -z "$DEC_SWZ" || $arm != decf ]] || { grep -qx "TF_INKLING2_EXL3_DEC_SWZ=$DEC_SWZ" "$A/env-rank0.txt" && log "$arm: EXL3_DEC_SWZ=$DEC_SWZ on rank 0" || log "$arm: WARNING EXL3_DEC_SWZ=$DEC_SWZ missing on rank 0"; }
  MODEL=$(model) || { log "$arm: no model id from /v1/models after boot: skipped"; continue; }
  export MODEL; echo "$MODEL" > "$A/model.txt"
  metrics "$A/m-pre.txt"
  grep -q '^tensorfold:engine_rounds_total' "$A/m-pre.txt" && log "$arm: ROUND_PROFILE counters present" || log "$arm: WARNING ROUND_PROFILE counters absent"

  python3 -I tools/bench.py --model "$MODEL" --suite decode --reps 1 --decode-tokens 64 --salt "warm-$arm" > "$A/warmup.txt" 2>&1
  log "$arm: warmup rc=$?"
  metrics "$A/m0.txt"
  python3 -I tools/bench.py --model "$MODEL" --suite decode --reps 3 --decode-tokens 256 --salt "$SALT" --decode-prompt prose \
    --label "$arm" --out "$A/decode.json" > "$A/decode.txt" 2>&1
  echo "rc=$?" >> "$A/decode.txt"
  metrics "$A/m1.txt"
  for p in code count; do
    metrics "$A/m0-$p.txt"
    python3 -I tools/bench.py --model "$MODEL" --suite decode --reps 3 --decode-tokens 256 --salt "$SALT" --decode-prompt "$p" \
      --label "$arm" --out "$A/decode-$p.json" > "$A/decode-$p.txt" 2>&1
    echo "rc=$?" >> "$A/decode-$p.txt"
    metrics "$A/m1-$p.txt"
  done
  python3 tools/exact.py > "$A/exact.txt" 2>&1; echo "rc=$?" >> "$A/exact.txt"
  log "$arm done: $(grep -hE 'decode ' "$A"/decode*.txt | grep -o 'decode  *[0-9.]* tok/s' | tr -s ' ' | tr '\n' ';') exact $(tail -2 "$A/exact.txt" | tr '\n' ' ')"
done
restore
log "0117/0118 A/B finished"
