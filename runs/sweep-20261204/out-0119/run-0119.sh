#!/usr/bin/env bash
# 0119/0121 same-window A/B on the head (2026-12-06). Side image bench-0119-0121 = production's 0109 image (73a669ad5676)
# + patches/0119 (EXL3 decode: TF_INKLING2_EXL3_DEC_W8 gate/up 8-warp ring-only, TF_INKLING2_EXL3_DEC_DN swapped down)
# + patches/0121 (TF_INKLING2_LOAD_PREFETCH boot read-ahead). All three flags default off/0, so one image serves every arm:
#   s0   : bench-0119-0121, W8=0 DN=0 LOAD_PREFETCH=0  -> production's kernels + no read-ahead (in-window control)
#   w8   : bench-0119-0121, W8=1 DN=0 LOAD_PREFETCH=3  -> 0119 gate/up W8 + 0121 3 readers
#   both : bench-0119-0121, W8=1 DN=1 LOAD_PREFETCH=3  -> 0119 W8+DN + 0121 3 readers
# Every arm gets TF_INKLING2_ROUND_PROFILE=1. Boot wall seconds (start of ./start.sh restart to /health 200) and the
# boot log lines (readers read N GiB ahead / checkpoint digest load seconds) are captured per arm on both ranks.
# Cells per arm: 1x64 warmup; x1 3 reps x 256 tokens on prose, code, count with m0/m1 metrics per prompt; x4 multi
# (streams 4) 3 reps x 256 tokens on prose and code with mx0/mx1 per prompt; exact.py; one structured.py json_schema run.
# Production is restored at the end, also on failure, and its env/image are read back on both ranks.
#   ARMS="s0 w8 both" runs just those arms (in that order).
#   setsid nohup bash runs/sweep-20261204/out-0119/run-0119.sh > runs/sweep-20261204/out-0119/run.log 2>&1 < /dev/null &
set -uo pipefail
cd "$(dirname "$0")/../../.."
OUT=runs/sweep-20261204/out-0119
ARMS=${ARMS:-"s0 w8 both"}
PROD_IMAGE=${PROD_IMAGE:-tensorfold-inkling2-small:tp4-29b5f93}
SIDE_IMAGE=${SIDE_IMAGE:-tensorfold-inkling2-small:bench-0119-0121}
mkdir -p "$OUT"
for v in $(compgen -e | grep -E '^TF_INKLING2_' || true); do unset "$v"; done   # nothing inherited may leak into an arm
envval() { sed -n "s/^$1=//p" .env | tail -1; }
export API_URL="http://127.0.0.1:${PORT:-8000}"
export API_KEY="${API_KEY:-$(envval TENSORFOLD_API_KEY)}"
AUTH=(); [[ -z "$API_KEY" ]] || AUTH=(-H "Authorization: Bearer $API_KEY")
C=${CONTAINER_NAME:-$(envval CONTAINER_NAME)}; C=${C:-inkling2-small-tf}
W=$(envval WORKER1); W=${W:-colum@10.50.0.11}
SALT=sweep1204
SSH="ssh -n -o BatchMode=yes -o ConnectTimeout=15 $W"
log() { echo "$(date -u +%FT%TZ) $*"; }
healthy() { curl -sf -m 5 "$API_URL/health" > /dev/null; }
counter() { curl -s -m 10 "${AUTH[@]}" "$API_URL/metrics" | awk -v k="^tensorfold:$1[ {]" '$0 ~ k {s += $NF} END {print s + 0}'; }
metrics() { curl -s -m 15 "${AUTH[@]}" "$API_URL/metrics" > "$1" || echo "# scrape failed" > "$1"; }
model() { curl -s -m 10 "${AUTH[@]}" "$API_URL/v1/models" | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"][0]["id"])'; }
banners() {   # banners RANKFILE: the arm's rank-0 log lines that describe the boot (and any flag banner)
  docker logs "$C" 2>&1 | grep -E 'inkling2: |EXL3_DEC|read .*ahead|checkpoint digest|load' > "$1" || true
}

# peak memory pressure during boot: MemAvailable sampled every 2 s on the head (rank 0's machine)
memsamp() { ( while :; do echo "$(date +%s) $(awk '/^MemAvailable:/{print $2}' /proc/meminfo)"; sleep 2; done ) > "$OUT/mem-$1.txt" &
  echo $! > "$OUT/mem-$1.pid"; }
memstop() { local p; p=$(cat "$OUT/mem-$1.pid" 2>/dev/null); [[ -z "$p" ]] || kill "$p" 2>/dev/null; }

idle_gate() {
  local quiet=0 waited=0
  healthy || { log "production is not answering: no idle gate"; return 0; }
  while (( quiet < 60 )); do
    if healthy && [[ "$(counter requests_running)" == 0 && "$(counter requests_waiting)" == 0 ]]; then quiet=$((quiet + 5)); else quiet=0; fi
    (( waited >= 1800 )) && { log "production never idle for 60 s in 1800 s: not starting"; exit 3; }
    sleep 5; waited=$((waited + 5))
  done
  log "production idle (requests_running 0, requests_waiting 0 for 60 s)"
}

restart() {   # restart LOGFILE TAG [VAR=value ...]: boot wall seconds from the restart call to /health 200
  local logf=$1 tag=$2; shift 2
  local t0; t0=$(date +%s)
  memsamp "$tag"
  env "$@" PREPARE=0 ./start.sh restart > "$logf" 2>&1
  local rc=$?
  local ok=0
  for _ in $(seq 900); do healthy && { ok=1; break; }; sleep 1; done
  memstop "$tag"
  BOOT_S=$(( $(date +%s) - t0 ))
  (( ok )) || { log "health never came back (start.sh rc=$rc; see $logf)"; return 1; }
  (( rc == 0 )) || log "start.sh rc=$rc but /health is up (see $logf)"
  log "restart done in ${BOOT_S} s to /health 200 (start.sh rc=$rc)"
  grep -E 'read .*ahead|checkpoint digest' "$logf" | sed 's/^/  restart.log: /' || true
  return 0
}

restored=0
restore() {
  (( restored )) && return; restored=1
  log "restoring production (.env only)"
  if restart "$OUT/restore.log" restore; then
    docker exec "$C" printenv | grep -E '^(TF_INKLING2|TF_SHARED)_' | sort > "$OUT/env-production-after.txt"
    docker inspect -f '{{.Config.Image}} {{.Image}} {{index .Config.Labels "tf.patches"}}' "$C" > "$OUT/image-production-after.txt"
    metrics "$OUT/m-restored.txt"
    banners "$OUT/banners-production-after.txt"
    $SSH "docker exec $C printenv" | grep -E '^(TF_INKLING2|TF_SHARED)_' | sort > "$OUT/env-production-after-rank1.txt"
    $SSH "docker inspect -f '{{.Config.Image}} {{.Image}} {{index .Config.Labels \"tf.patches\"}}' $C" > "$OUT/image-production-after-rank1.txt" 2>&1
    grep -q '^tensorfold:engine_rounds_total' "$OUT/m-restored.txt" && log "WARNING: ROUND_PROFILE counters still on after restore"
    grep -qE '^TF_INKLING2_(ROUND_PROFILE|EXL3_DEC_W8|EXL3_DEC_DN|LOAD_PREFETCH)=' "$OUT/env-production-after.txt" && log "WARNING: a test flag is still in production's env"
    grep -qx 'TF_INKLING2_SHARED_UNLATCH=1' "$OUT/env-production-after.txt" && grep -qx 'TF_INKLING2_SHARED_UNLATCH=1' "$OUT/env-production-after-rank1.txt" \
      && log "restored: SHARED_UNLATCH=1 on both ranks" || log "WARNING: SHARED_UNLATCH=1 missing after restore"
    log "restored: rank0 $(cat "$OUT/image-production-after.txt")"
    log "restored: rank1 $(cat "$OUT/image-production-after-rank1.txt")"
  else
    log "RESTORE FAILED: run ./start.sh restart by hand"
  fi
}
trap restore EXIT
trap 'exit 130' INT TERM HUP

idle_gate
docker exec "$C" printenv | grep -E '^(TF_INKLING2|TF_SHARED)_' | sort > "$OUT/env-production-before.txt"
docker inspect -f '{{.Config.Image}} {{.Image}} {{index .Config.Labels "tf.patches"}}' "$C" > "$OUT/image-production-before.txt"
log "before: $(cat "$OUT/image-production-before.txt")"
docker image inspect -f 'side image {{.Id}} patches {{index .Config.Labels "tf.patches"}}' "$SIDE_IMAGE" > "$OUT/image-side.txt" 2>&1
log "side: $(cat "$OUT/image-side.txt")"
log "side on rank1: $($SSH "docker image inspect -f '{{.Id}}' $SIDE_IMAGE" 2>&1)"

for arm in $ARMS; do
  A=$OUT/$arm; mkdir -p "$A"
  case $arm in
    s0)   VARS=(TF_INKLING2_ROUND_PROFILE=1 TF_INKLING2_EXL3_DEC_W8=0 TF_INKLING2_EXL3_DEC_DN=0 TF_INKLING2_LOAD_PREFETCH=0)
          WANT="TF_INKLING2_EXL3_DEC_W8=0 TF_INKLING2_EXL3_DEC_DN=0 TF_INKLING2_LOAD_PREFETCH=0"; DESC="control: production kernels, no read-ahead" ;;
    w8)   VARS=(TF_INKLING2_ROUND_PROFILE=1 TF_INKLING2_EXL3_DEC_W8=1 TF_INKLING2_EXL3_DEC_DN=0 TF_INKLING2_LOAD_PREFETCH=3)
          WANT="TF_INKLING2_EXL3_DEC_W8=1 TF_INKLING2_EXL3_DEC_DN=0 TF_INKLING2_LOAD_PREFETCH=3"; DESC="0119 W8 + 0121 3 readers" ;;
    both) VARS=(TF_INKLING2_ROUND_PROFILE=1 TF_INKLING2_EXL3_DEC_W8=1 TF_INKLING2_EXL3_DEC_DN=1 TF_INKLING2_LOAD_PREFETCH=3)
          WANT="TF_INKLING2_EXL3_DEC_W8=1 TF_INKLING2_EXL3_DEC_DN=1 TF_INKLING2_LOAD_PREFETCH=3"; DESC="0119 W8+DN + 0121 3 readers" ;;
    *) log "unknown arm $arm"; continue ;;
  esac
  log "== $arm: $DESC, image $SIDE_IMAGE, restarting with ${VARS[*]}"
  if ! restart "$A/restart.log" "$arm" IMAGE="$SIDE_IMAGE" "${VARS[@]}"; then log "$arm: restart/health failed: skipped"; continue; fi
  echo "$BOOT_S" > "$A/boot-seconds.txt"
  docker inspect -f '{{.Config.Image}} {{.Image}} {{index .Config.Labels "tf.patches"}}' "$C" > "$A/image-rank0.txt"
  $SSH "docker inspect -f '{{.Config.Image}} {{.Image}} {{index .Config.Labels \"tf.patches\"}}' $C" > "$A/image-rank1.txt" 2>&1
  docker exec "$C" printenv | grep -E '^(TF_INKLING2|TF_SHARED)_' | sort > "$A/env-rank0.txt"
  $SSH "docker exec $C printenv" | grep -E '^(TF_INKLING2|TF_SHARED)_' | sort > "$A/env-rank1.txt" 2>&1
  banners "$A/banners-rank0.txt"
  $SSH "docker logs $C" 2>&1 | grep -E 'inkling2: |EXL3_DEC|read .*ahead|checkpoint digest|load' > "$A/banners-rank1.txt" || true
  log "$arm: rank0 $(cat "$A/image-rank0.txt")"; log "$arm: rank1 $(cat "$A/image-rank1.txt")"
  [[ "$(awk '{print $2}' "$A/image-rank0.txt")" == "$(awk '{print $2}' "$A/image-rank1.txt")" ]] \
    && log "$arm: the two ranks run the same image id" || log "$arm: WARNING image ids differ between the ranks"
  for f in $WANT; do
    grep -qx "$f" "$A/env-rank0.txt" && grep -qx "$f" "$A/env-rank1.txt" \
      && log "$arm: $f on both ranks" || log "$arm: WARNING $f missing on a rank"
  done
  grep -qx 'TF_INKLING2_ROUND_PROFILE=1' "$A/env-rank0.txt" && grep -qx 'TF_INKLING2_ROUND_PROFILE=1' "$A/env-rank1.txt" \
    && log "$arm: ROUND_PROFILE=1 on both ranks" || log "$arm: WARNING ROUND_PROFILE missing on a rank"
  grep -hE 'read .*ahead|checkpoint digest' "$A"/banners-rank*.txt | sed 's/^/  /' || true
  MODEL=$(model) || { log "$arm: no model id from /v1/models after boot: skipped"; continue; }
  export MODEL; echo "$MODEL" > "$A/model.txt"
  metrics "$A/m-pre.txt"
  grep -q '^tensorfold:engine_rounds_total' "$A/m-pre.txt" && log "$arm: ROUND_PROFILE counters present" || log "$arm: WARNING ROUND_PROFILE counters absent"

  python3 -I tools/bench.py --model "$MODEL" --suite decode --reps 1 --decode-tokens 64 --salt "warm-$arm" > "$A/warmup.txt" 2>&1
  log "$arm: warmup rc=$?"
  for p in prose code count; do   # x1: 3 reps x 256 tokens; prose is decode.json, the others decode-<p>.json
    if [[ "$p" == prose ]]; then m=("$A/m0.txt" "$A/m1.txt"); j="$A/decode.json"; t="$A/decode.txt"
    else m=("$A/m0-$p.txt" "$A/m1-$p.txt"); j="$A/decode-$p.json"; t="$A/decode-$p.txt"; fi
    metrics "${m[0]}"
    python3 -I tools/bench.py --model "$MODEL" --suite decode --reps 3 --decode-tokens 256 --salt "$SALT" --decode-prompt "$p" \
      --label "$arm" --out "$j" > "$t" 2>&1
    echo "rc=$?" >> "$t"
    metrics "${m[1]}"
    log "$arm: x1 $p $(grep -E '^  decode .*tok/s' "$t" | awk '{print $(NF-1)}' | tr '\n' ' ')"
  done
  for p in prose code; do   # x4: 3 reps x 256 tokens, 4 streams, own metrics snapshots per prompt
    metrics "$A/mx0-$p.txt"
    python3 -I tools/bench.py --model "$MODEL" --suite multi --streams 4 --reps 3 --decode-tokens 256 --decode-prompt "$p" \
      --salt "$SALT" --label "$arm" --out "$A/multi-$p.json" > "$A/multi-$p.txt" 2>&1
    echo "rc=$?" >> "$A/multi-$p.txt"
    metrics "$A/mx1-$p.txt"
    log "$arm: x4 $p $(grep -E 'multi x4' "$A/multi-$p.txt" | sed 's/^ *//' | tr '\n' ';')"
  done
  python3 tools/exact.py > "$A/exact.txt" 2>&1; echo "rc=$?" >> "$A/exact.txt"
  python3 -I runs/sweep-20261204/structured.py "$A" > "$A/structured.log" 2>&1; echo "rc=$?" >> "$A/structured.log"
  log "$arm done: exact $(tail -2 "$A/exact.txt" | tr '\n' ' ') structured $(head -1 "$A/structured.txt" 2>/dev/null)"
done
restore
log "0119/0121 A/B finished"
