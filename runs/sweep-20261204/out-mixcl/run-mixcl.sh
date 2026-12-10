#!/usr/bin/env bash
# Tier 1c step 2: bracketed env-only A/B of TF_INKLING2_MIX_CLUSTER=0 vs 1 (patch 0017/0045: decode rows' residual
# mix from an 8-CTA cluster). cuobjdump on mix_cl_c4608 showed 93 STL / 101 LDL plus CGA cluster barriers, so the
# question is whether the cluster buys anything in live decode.
#
# Each arm: PREPARE=0 TF_INKLING2_MIX_CLUSTER=<v> TF_INKLING2_ROUND_PROFILE=1 ./start.sh restart (~5-6 min boot),
# the flag verified in both ranks' container environments and in the startup banners, then one warmup request and
# x1 decode on prose, code, count (3 reps x 256 tokens, salt sweep1204) with /metrics before/after every cell
# (engine_rounds_total, engine_step/verify seconds for ms a round) and exact.py. Production (.env only) is restored
# at the end, also on failure.
#
#   setsid nohup bash runs/sweep-20261204/out-mixcl/run-mixcl.sh > runs/sweep-20261204/out-mixcl/run.log 2>&1 &
set -uo pipefail
cd "$(dirname "$0")/../../.."
OUT=runs/sweep-20261204/out-mixcl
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
  while (( quiet < 60 )); do
    if healthy && [[ "$(counter requests_running)" == 0 && "$(counter requests_waiting)" == 0 ]]; then quiet=$((quiet + 5)); else quiet=0; fi
    (( waited >= 1800 )) && { log "production never idle for 60 s in 1800 s: not starting"; exit 3; }
    sleep 5; waited=$((waited + 5))
  done
  log "production idle (requests_running 0, requests_waiting 0 for 60 s)"
}

restart() {   # restart [VAR=value ...]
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
    docker inspect -f '{{.Config.Image}}' "$C" > "$OUT/image-production-after.txt"
    metrics "$OUT/m-restored.txt"
    grep -q '^tensorfold:engine_rounds_total' "$OUT/m-restored.txt" && log "WARNING: ROUND_PROFILE counters still on after restore" || log "restored: $(cat "$OUT/image-production-after.txt"), health ok, ROUND_PROFILE off"
  else
    log "RESTORE FAILED: run ./start.sh restart by hand"
  fi
}

idle_gate
mkdir -p "$OUT"
MODEL=$(model) || { log "no model id from /v1/models"; exit 2; }
export MODEL
echo "$MODEL" > "$OUT/model.txt"
docker exec "$C" printenv | grep -E '^(TF_INKLING2|TF_SHARED)_' | sort > "$OUT/env-production-before.txt"
docker inspect -f '{{.Config.Image}}' "$C" > "$OUT/image-production-before.txt"
log "before: image $(cat "$OUT/image-production-before.txt"), model $MODEL"
trap restore EXIT
trap 'exit 130' INT TERM HUP

for arm in nomixcl:0 ctl_mixcl:1; do
  name=${arm%%:*}; val=${arm##*:}
  A=$OUT/$name; mkdir -p "$A"
  log "== $name: TF_INKLING2_MIX_CLUSTER=$val, restarting"
  restart "$A/restart.log" TF_INKLING2_ROUND_PROFILE=1 TF_INKLING2_MIX_CLUSTER="$val" || { log "$name: restart/health failed: skipped"; continue; }
  docker exec "$C" printenv | grep -E '^(TF_INKLING2|TF_SHARED)_' | sort > "$A/env-rank0.txt"
  ssh -n -o BatchMode=yes -o ConnectTimeout=15 "$W" "docker exec $C printenv" | grep -E '^(TF_INKLING2|TF_SHARED)_' | sort > "$A/env-rank1.txt" || log "$name: rank 1 env read failed"
  docker logs "$C" 2>&1 | grep -E 'inkling2: (TF_INKLING2_|.*cluster)' > "$A/banners-rank0.txt" 2>/dev/null || true
  ssh -n -o BatchMode=yes -o ConnectTimeout=15 "$W" "docker logs $C 2>&1 | grep -E 'inkling2: (TF_INKLING2_|.*cluster)'" > "$A/banners-rank1.txt" 2>/dev/null || true
  grep -qx "TF_INKLING2_MIX_CLUSTER=$val" "$A/env-rank0.txt" && grep -qx "TF_INKLING2_ROUND_PROFILE=1" "$A/env-rank0.txt" \
    && log "$name: rank 0 env has TF_INKLING2_MIX_CLUSTER=$val and ROUND_PROFILE=1" || log "$name: WARNING rank 0 env missing a flag"
  grep -qx "TF_INKLING2_MIX_CLUSTER=$val" "$A/env-rank1.txt" \
    && log "$name: rank 1 env has TF_INKLING2_MIX_CLUSTER=$val" || log "$name: WARNING rank 1 env missing the flag"
  grep -qE "MIX_CLUSTER=$val\b" "$A/banners-rank0.txt" && log "$name: rank 0 banner agrees" || log "$name: no MIX_CLUSTER banner on rank 0 (see banners-rank0.txt)"
  MODEL=$(model) || MODEL=${MODEL:?}; echo "$MODEL" > "$A/model.txt"
  metrics "$A/m-pre.txt"
  grep -q '^tensorfold:engine_rounds_total' "$A/m-pre.txt" && log "$name: ROUND_PROFILE counters present" || log "$name: WARNING ROUND_PROFILE counters absent"

  python3 -I tools/bench.py --model "$MODEL" --suite decode --reps 1 --decode-tokens 64 --salt "warm-$name" > "$A/warmup.txt" 2>&1
  log "$name: warmup rc=$?"
  metrics "$A/m0.txt"
  python3 -I tools/bench.py --model "$MODEL" --suite decode --reps 3 --decode-tokens 256 --salt "$SALT" --decode-prompt prose \
    --label "$name" --out "$A/decode.json" > "$A/decode.txt" 2>&1
  echo "rc=$?" >> "$A/decode.txt"
  metrics "$A/m1.txt"
  for p in code count; do
    metrics "$A/m0-$p.txt"
    python3 -I tools/bench.py --model "$MODEL" --suite decode --reps 3 --decode-tokens 256 --salt "$SALT" --decode-prompt "$p" \
      --label "$name" --out "$A/decode-$p.json" > "$A/decode-$p.txt" 2>&1
    echo "rc=$?" >> "$A/decode-$p.txt"
    metrics "$A/m1-$p.txt"
  done
  python3 tools/exact.py > "$A/exact.txt" 2>&1; echo "rc=$?" >> "$A/exact.txt"
  log "$name done: $(grep -hE 'decode ' "$A"/decode*.txt | grep -o 'decode  *[0-9.]* tok/s' | tr -s ' ' | tr '\n' ';') exact rc=$(tail -1 "$A/exact.txt")"
done
restore
log "mixcl A/B finished"
