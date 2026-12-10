#!/usr/bin/env bash
# Tier 1c step 1: sampled decode on live production, ZERO restarts. Salt x24-1205 (the greedy baseline's salt),
# 3 reps x 256 tokens, streams 1,2,4 (x1 as the multi suite's 1-stream row), temperature 0.7 and 1.0 on prose, code,
# count. /metrics is scraped before and after every temperature+prompt cell: mtp_drafted_total and
# mtp_accepted_total deltas are that cell's drafted/accepted counts.
#
#   setsid nohup bash runs/sweep-20261204/out-sampled/run-sampled.sh > runs/sweep-20261204/out-sampled/run.log 2>&1 &
set -uo pipefail
cd "$(dirname "$0")/../../.."
OUT=runs/sweep-20261204/out-sampled
mkdir -p "$OUT"
envval() { sed -n "s/^$1=//p" .env | tail -1; }
export API_URL="http://127.0.0.1:${PORT:-8000}"
export API_KEY="${API_KEY:-$(envval TENSORFOLD_API_KEY)}"
AUTH=(-H "Authorization: Bearer $API_KEY")
C=${CONTAINER_NAME:-$(envval CONTAINER_NAME)}; C=${C:-inkling2-small-tf}
SALT=x24-1205
log() { echo "$(date -u +%FT%TZ) $*"; }
healthy() { curl -sf -m 5 "$API_URL/health" > /dev/null; }
counter() { curl -s -m 10 "${AUTH[@]}" "$API_URL/metrics" | awk -v k="^tensorfold:$1[ {]" '$0 ~ k {s += $NF} END {print s + 0}'; }
metrics() { curl -s -m 15 "${AUTH[@]}" "$API_URL/metrics" > "$1" || echo "# scrape failed" > "$1"; }
model() { curl -s -m 10 "${AUTH[@]}" "$API_URL/v1/models" | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"][0]["id"])'; }

# idle gate: production must read 0 running and 0 waiting for 60 s before the first request.
quiet=0; waited=0
while (( quiet < 60 )); do
  if healthy && [[ "$(counter requests_running)" == 0 && "$(counter requests_waiting)" == 0 ]]; then quiet=$((quiet + 5)); else quiet=0; fi
  (( waited >= 1800 )) && { log "production never idle for 60 s in 1800 s: not starting"; exit 3; }
  sleep 5; waited=$((waited + 5))
done
log "production idle (requests_running 0, requests_waiting 0 for 60 s)"

MODEL=$(model) || { log "no model id from /v1/models"; exit 2; }
export MODEL
echo "$MODEL" > "$OUT/model.txt"
log "model $MODEL at $API_URL"
IMG=$(docker inspect -f '{{.Config.Image}}' "$C"); echo "$IMG" > "$OUT/image.txt"
docker inspect -f '{{index .Config.Labels "tf.patches"}}' "$IMG" > "$OUT/patches.txt" 2>/dev/null || true
docker exec "$C" printenv | grep -E '^(TF_INKLING2|TF_SHARED)_' | sort > "$OUT/env.txt"
docker logs "$C" 2>&1 | grep -E 'inkling2: TF_INKLING2_' > "$OUT/banners.txt" 2>/dev/null || true
metrics "$OUT/m-baseline.txt"

python3 -I tools/bench.py --model "$MODEL" --suite decode --reps 1 --decode-tokens 64 --salt warm-sampled > "$OUT/warmup.txt" 2>&1
log "warmup rc=$? ($(grep -o 'decode .*tok/s' "$OUT/warmup.txt" | tail -1))"

for T in 0.7 1.0; do
  for p in prose code count; do
    tag="$p-t$T"
    metrics "$OUT/m0-$tag.txt"
    python3 -I tools/bench.py --model "$MODEL" --suite multi --streams 1,2,4 --reps 3 --decode-tokens 256 --salt "$SALT" \
      --decode-prompt "$p" --temperature "$T" --metrics --label "sampled-$tag" --out "$OUT/multi-$tag.json" > "$OUT/multi-$tag.txt" 2>&1
    echo "rc=$?" >> "$OUT/multi-$tag.txt"
    metrics "$OUT/m1-$tag.txt"
    log "cell $tag: $(grep -E '^  multi' "$OUT/multi-$tag.txt" | tr -s ' ' | tr '\n' ';')"
  done
done
metrics "$OUT/m-after.txt"
log "sampled sweep finished: $(ls "$OUT"/multi-*.json | wc -l) cells"
