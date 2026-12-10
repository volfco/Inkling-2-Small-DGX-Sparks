#!/usr/bin/env bash
# 2026-12-07: adopt revised 0133. Idle gate (requests_running 0 for 60 s), keep tp4-29b5f93-pre0133 on both Sparks, retag
# bench-adopt3 as tp4-29b5f93, restart with the new config.sh defaults. patches/ and config.sh are copied in beforehand.
set -euo pipefail
cd "$(dirname "$0")/../.."
OLD=sha256:3bd43459d69de50d986fdbe1109a9f99446eec0c63e504e3a7cb28065bd1c40b
NEW=sha256:c02cb7d624bcae2a02081b68a8cba071696b18757740cc42089b83d2815543fa
R=tensorfold-inkling2-small
log() { echo "$(date -u +%FT%TZ) $*"; }
for v in $(compgen -e | grep -E '^TF_INKLING2_' || true); do unset "$v"; done
envval() { sed -n "s/^$1=//p" .env | tail -1; }
PORT=$(envval PORT); PORT=${PORT:-8888}; KEY=$(envval TENSORFOLD_API_KEY)
AUTH=(); [[ -z "$KEY" ]] || AUTH=(-H "Authorization: Bearer $KEY")
running() { curl -s -m 10 "${AUTH[@]}" "http://127.0.0.1:$PORT/metrics" | awk '/^tensorfold:requests_running[ {]/ {s += $NF} END {print s + 0}'; }
idle=0; t0=$(date +%s)
while (( idle < 60 )); do
  if [[ "$(running)" == 0 ]]; then idle=$((idle + 5)); else idle=0; fi
  (( $(date +%s) - t0 > 7200 )) && { log "no idle minute in 2 h, aborting"; exit 1; }
  sleep 5
done
log "idle 60 s"
for h in local 10.50.0.11; do
  x() { if [[ $h == local ]]; then bash -c "$1"; else ssh -o BatchMode=yes 10.50.0.11 "$1"; fi; }
  [[ "$(x "docker image inspect -f '{{.Id}}' $R:tp4-29b5f93")" == "$OLD" ]] || { log "$h: tp4-29b5f93 is not the expected old image"; exit 1; }
  [[ "$(x "docker image inspect -f '{{.Id}}' $R:bench-adopt3")" == "$NEW" ]] || { log "$h: bench-adopt3 missing"; exit 1; }
  x "docker tag $R:tp4-29b5f93 $R:tp4-29b5f93-pre0133 && docker tag $R:bench-adopt3 $R:tp4-29b5f93"
  log "$h: pre0133 = $(x "docker image inspect -f '{{.Id}}' $R:tp4-29b5f93-pre0133"), tp4-29b5f93 = $(x "docker image inspect -f '{{.Id}}' $R:tp4-29b5f93")"
done
log "restarting"
PREPARE=0 ./start.sh restart
log "restart rc=$?"
