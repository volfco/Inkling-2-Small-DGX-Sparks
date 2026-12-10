#!/usr/bin/env bash
# 2026-12-04: adopt patch 0094 into production (patches 0001-0091 + 0094), cap default 2 via scripts/config.sh.
# Run ON THE HEAD from the recipe root after patches/0094-*.patch and scripts/config.sh are copied in. Rollback:
#   rm patches/0094-*.patch; restore config.sh; docker tag tensorfold-inkling2-small:tp4-29b5f93-pre0094 tensorfold-inkling2-small:tp4-29b5f93 (both Sparks); PREPARE=0 ./start.sh restart
set -euo pipefail
cd "$(dirname "$0")/../.."
export PATH="$HOME/.local/bin:$PATH"
log() { echo "$(date -u +%FT%TZ) $*"; }
W=$(sed -n 's/^WORKER1=//p' .env | tail -1)
log "rollback tags"
docker tag tensorfold-inkling2-small:tp4-29b5f93 tensorfold-inkling2-small:tp4-29b5f93-pre0094
ssh -n -o BatchMode=yes "$W" docker tag tensorfold-inkling2-small:tp4-29b5f93 tensorfold-inkling2-small:tp4-29b5f93-pre0094
log "patches: $(ls patches | tail -2 | tr '\n' ' ')"
log "stopping production"; ./stop.sh
log "start.sh (prepare.sh builds 0001-0091+0094 and ships it to $W)"
./start.sh
log "image $(docker inspect -f '{{.Config.Image}}' inkling2-small-tf) patches $(docker inspect -f '{{index .Config.Labels "tf.patches"}}' tensorfold-inkling2-small:tp4-29b5f93)"
docker exec inkling2-small-tf printenv | grep -E '^TF_INKLING2_(L2|EXL3_DEC)' | sort
docker logs inkling2-small-tf 2>&1 | grep -E 'TF_INKLING2_L2' || true
ssh -n -o BatchMode=yes "$W" "docker exec inkling2-small-tf printenv | grep MAX_BLOCKS"
curl -sf -m5 http://127.0.0.1:8000/health && echo && log "ADOPT DONE"
