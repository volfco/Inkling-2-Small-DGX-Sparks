#!/usr/bin/env bash
# 2026-12-06: adopt upstream PR #12's patch 0091 (DSpark INT4 drafter, reduced f32) into production: patches 0001-0089
# + 0091 + 0100 + 0101 + 0104 + 0107 + 0108. No build: bench-0091d was built from exactly this patch set (its tf.patches
# label equals the hash prepare.sh computes once 0091 is in patches/, 73c475f03f24), so it is retagged as production on
# both Sparks and started with PREPARE=0. Run ON THE HEAD from the recipe root (chain-round2.sh step 3), with the patch
# at runs/sweep-20261204/patches/0091-*.patch. Any failure restores the pre-0091 image and patch set. Rollback later:
#   rm patches/0091-*.patch
#   docker tag tensorfold-inkling2-small:tp4-29b5f93-pre0091 tensorfold-inkling2-small:tp4-29b5f93   (both Sparks)
#   PREPARE=0 ./start.sh restart
set -uo pipefail
cd "$(dirname "$0")/../.."
export PATH="$HOME/.local/bin:$PATH"
O=runs/adopt-0091
log() { echo "$(date -u +%FT%TZ) $*"; }
W=$(sed -n 's/^WORKER1=//p' .env | tail -1)
IMG=tensorfold-inkling2-small:tp4-29b5f93; PRE=$IMG-pre0091; NEW=tensorfold-inkling2-small:bench-0091d; WANT=73c475f03f24
P=$(ls runs/sweep-20261204/patches/0091-*.patch 2>/dev/null | head -1)
healthy() { curl -sf -m 5 http://127.0.0.1:8000/health > /dev/null; }
restart_prod() {   # production restart, .env only; waits for /health (a short grace once start.sh has failed)
  PREPARE=0 ./start.sh restart > "$1" 2>&1; local rc=$? tries=120; (( rc == 0 )) || tries=12
  for _ in $(seq $tries); do healthy && return 0; sleep 5; done
  log "health never came back (start.sh rc=$rc; see $1)"; return 1
}
copied=0; retagged=0
abort() {   # abort <reason>: undo only what this run did (patch copy, retag), restart production, exit 1
  log "ABORT: $1"
  (( copied )) && rm -f patches/0091-*.patch
  if (( retagged )); then docker tag $PRE $IMG; ssh -n -o BatchMode=yes "$W" docker tag $PRE $IMG; fi
  restart_prod $O/restore.log && log "restored: $(docker inspect -f '{{index .Config.Labels "tf.patches"}}' $IMG) health ok" \
    || log "RESTORE FAILED: run PREPARE=0 ./start.sh restart by hand"
  exit 1
}
# Preconditions, all before production is touched (the chain left a bench arm serving: abort restores production).
[[ -n "$P" ]] || abort "no runs/sweep-20261204/patches/0091-*.patch"
ls patches/0091-*.patch > /dev/null 2>&1 && abort "patches/ already holds a 0091: not adopting twice"
here=$(docker image inspect -f '{{.Id}}' $NEW 2>/dev/null) || abort "$NEW is not on the head"
there=$(ssh -n -o BatchMode=yes "$W" "docker image inspect -f '{{.Id}}' $NEW 2>/dev/null")
[[ "$here" == "$there" ]] || abort "$NEW differs on $W (head $here, worker ${there:-missing})"
lab=$(docker inspect -f '{{index .Config.Labels "tf.patches"}}' $NEW)
[[ "$lab" == "$WANT" ]] || abort "$NEW label $lab, not $WANT"
cur=$(docker inspect -f '{{index .Config.Labels "tf.patches"}}' $IMG)
log "production $IMG label $cur; adopting $NEW ($lab) with $(basename "$P")"
# The hash prepare.sh will compute with 0091 in patches/ must equal the label, or the next plain ./start.sh rebuilds.
cp "$P" patches/ && copied=1
h=$(bash -c 'source scripts/config.sh > /dev/null 2>&1; image_hash')
[[ "$h" == "$WANT" ]] || abort "patches/ + 0091 hash to ${h:-nothing}, not $WANT"
log "rollback tags ($PRE)"
docker tag $IMG $PRE && ssh -n -o BatchMode=yes "$W" docker tag $IMG $PRE || abort "tagging $PRE failed"
retagged=1   # from here on abort puts $PRE back, even after a half-done retag
docker tag $NEW $IMG && ssh -n -o BatchMode=yes "$W" docker tag $NEW $IMG || abort "retagging $NEW failed"
log "restarting production on the retagged image"
restart_prod $O/restart.log || abort "production did not come back on 0091"
got=$(docker inspect -f '{{index .Config.Labels "tf.patches"}}' "$(docker inspect -f '{{.Config.Image}}' inkling2-small-tf)")
[[ "$got" == "$WANT" ]] || abort "running label $got, not $WANT"
wgot=$(ssh -n -o BatchMode=yes "$W" "docker inspect -f '{{.Image}}' inkling2-small-tf")
[[ "$wgot" == "$here" ]] || abort "worker runs $wgot, not $here"
docker exec inkling2-small-tf printenv | grep -E '^TF_INKLING2_(L2|EXL3_DEC|PLAIN|SHARED_PROBE|DSPARK)' | sort
log "ADOPT DONE ($got on both Sparks)"
# Post-deploy check: x1 3 x 128 on prose, code and count with salt sweep1204, the same cells as runs/adopt-0098: 0091
# only touches the non-RoCE path production never takes, so every token sha must equal adopt-0098's, and exact.py must
# pass. Checked by hand after the chain (rollback steps at the top): this script reports, it does not roll back here.
K=$(sed -n 's/^TENSORFOLD_API_KEY=//p' .env | tail -1); export API_URL=http://127.0.0.1:8000 API_KEY="$K"
M=$(curl -s -m 10 -H "Authorization: Bearer $K" $API_URL/v1/models | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"][0]["id"])')
python3 -I tools/bench.py --model "$M" --suite decode --reps 1 --decode-tokens 64 --salt warm-adopt91 > $O/warmup.txt 2>&1
for p in prose code count; do
  extra=(); [[ $p == prose ]] || extra=(--decode-prompt $p)
  python3 -I tools/bench.py --model "$M" --suite decode --reps 3 --decode-tokens 128 --salt sweep1204 "${extra[@]}" \
    --label adopt91 --out $O/decode-$p.json > $O/decode-$p.txt 2>&1
done
python3 tools/exact.py > $O/exact.txt 2>&1; echo "rc=$?" >> $O/exact.txt
log "post-deploy check done"
