#!/usr/bin/env bash
# 2026-12-04: adopt patch 0097 into production (patches 0001-0091 + 0094 + 0097), TF_INKLING2_PLAIN_WAIT default 2 via
# scripts/config.sh. Run ON THE HEAD from the recipe root after patches/0097-*.patch and scripts/config.sh are copied
# in. On a failed build it takes 0097 out, puts the pre-0097 image back and restarts production. Rollback later:
#   rm patches/0097-*.patch; TF_INKLING2_PLAIN_WAIT=0 or drop the config.sh block;
#   docker tag tensorfold-inkling2-small:tp4-29b5f93-pre0097 tensorfold-inkling2-small:tp4-29b5f93 (both Sparks);
#   PREPARE=0 ./start.sh restart
set -uo pipefail
cd "$(dirname "$0")/../.."
export PATH="$HOME/.local/bin:$PATH"
O=runs/adopt-0097
log() { echo "$(date -u +%FT%TZ) $*"; }
W=$(sed -n 's/^WORKER1=//p' .env | tail -1)
IMG=tensorfold-inkling2-small:tp4-29b5f93; PRE=$IMG-pre0097
log "rollback tags ($PRE)"
docker tag $IMG $PRE && ssh -n -o BatchMode=yes "$W" docker tag $IMG $PRE || { log "tagging failed: not adopting"; exit 1; }
log "patches: $(ls patches | tail -3 | tr '\n' ' ')"
log "stopping production"; ./stop.sh
log "start.sh (prepare.sh builds 0001-0091+0094+0097 and ships it to $W)"
if ! ./start.sh; then
  log "START FAILED: removing 0097, restoring $PRE"
  mkdir -p $O/failed && mv patches/0097-*.patch $O/failed/
  docker tag $PRE $IMG; ssh -n -o BatchMode=yes "$W" docker tag $PRE $IMG
  TF_INKLING2_PLAIN_WAIT=0 PREPARE=0 ./start.sh restart; log "restore rc=$? (config.sh still sets PLAIN_WAIT=2: harmless, unread without 0097)"
  exit 1
fi
log "image $(docker inspect -f '{{.Config.Image}}' inkling2-small-tf) patches $(docker inspect -f '{{index .Config.Labels "tf.patches"}}' $IMG)"
docker exec inkling2-small-tf printenv | grep -E '^TF_INKLING2_(L2|EXL3_DEC|PLAIN)' | sort
ssh -n -o BatchMode=yes "$W" "docker exec inkling2-small-tf printenv | grep -E 'PLAIN_WAIT|MAX_BLOCKS'"
curl -sf -m5 http://127.0.0.1:8000/health && echo && log "ADOPT DONE"
# post-deploy check: x1 3 x 128 on prose, code and count (bench.py's salt sweep1204, as the bench rounds) and exact.py
K=$(sed -n 's/^TENSORFOLD_API_KEY=//p' .env | tail -1); export API_URL=http://127.0.0.1:8000 API_KEY="$K"
M=$(curl -s -m 10 -H "Authorization: Bearer $K" $API_URL/v1/models | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"][0]["id"])')
python3 -I tools/bench.py --model "$M" --suite decode --reps 1 --decode-tokens 64 --salt warm-adopt97 > $O/warmup.txt 2>&1
for p in prose code count; do
  extra=(); [[ $p == prose ]] || extra=(--decode-prompt $p)
  python3 -I tools/bench.py --model "$M" --suite decode --reps 3 --decode-tokens 128 --salt sweep1204 "${extra[@]}" \
    --label adopt97 --out $O/decode-$p.json > $O/decode-$p.txt 2>&1
done
python3 tools/exact.py > $O/exact.txt 2>&1; echo "rc=$?" >> $O/exact.txt
log "post-deploy check done"
