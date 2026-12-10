#!/usr/bin/env bash
# 2026-12-06: adopt patch 0109 (TF_INKLING2_SHARED_UNLATCH=1) into production: patches 0001-0089 + 0091 + 0100 + 0101 +
# 0104 + 0107 + 0108 + 0109, plus scripts/config.sh's 0109 export. No build: bench-0109 was built from exactly this patch
# set (its tf.patches label equals the hash prepare.sh computes once 0109 is in patches/, 73a669ad5676), so it is retagged
# as production on both Sparks and started with PREPARE=0. Run ON THE HEAD from the recipe root, with the patch at
# runs/sweep-20261204/patches/0109-*.patch and the new config.sh at runs/adopt-0109/config.sh.new. Any failure restores the
# pre-0109 image, patch set and config.sh. Rollback later:
#   rm patches/0109-*.patch
#   cp runs/adopt-0109/config.sh.orig scripts/config.sh
#   docker tag tensorfold-inkling2-small:tp4-29b5f93-pre0109 tensorfold-inkling2-small:tp4-29b5f93   (both Sparks)
#   PREPARE=0 ./start.sh restart
set -uo pipefail
cd "$(dirname "$0")/../.."
export PATH="$HOME/.local/bin:$PATH"
O=runs/adopt-0109; mkdir -p "$O"
log() { echo "$(date -u +%FT%TZ) $*"; }
W=$(sed -n 's/^WORKER1=//p' .env | tail -1)
C=inkling2-small-tf
IMG=tensorfold-inkling2-small:tp4-29b5f93; PRE=$IMG-pre0109; NEW=tensorfold-inkling2-small:bench-0109; WANT=73a669ad5676
P=$(ls runs/sweep-20261204/patches/0109-*.patch 2>/dev/null | head -1)
NEWCFG=$O/config.sh.new
# Production's flags once config.sh's 0109 block is in (the engine's label set, unchanged by this patch apart from the latch)
WANT_ENV=(TF_INKLING2_SHARED_UNLATCH=1 TF_INKLING2_L2_STAGE=1 TF_INKLING2_L2_PREFETCH=1 TF_INKLING2_L2_PREFETCH_MAX_BLOCKS=2 \
          TF_INKLING2_EXL3_DEC_SWAP=1 TF_INKLING2_PLAIN_WAIT=2 TF_INKLING2_SHARED_PROBE=1)
healthy() { curl -sf -m 5 http://127.0.0.1:8000/health > /dev/null; }
w1() { ssh -n -o BatchMode=yes -o ConnectTimeout=15 "$W" "$@"; }
restart_prod() {   # production restart, .env only; waits for /health (a short grace once start.sh has failed)
  PREPARE=0 ./start.sh restart > "$1" 2>&1; local rc=$? tries=120; (( rc == 0 )) || tries=12
  for _ in $(seq $tries); do healthy && return 0; sleep 5; done
  log "health never came back (start.sh rc=$rc; see $1)"; return 1
}
env_of() { docker exec $C printenv 2>/dev/null; }
checkenv() {   # checkenv <rank> <printenv output>: every WANT_ENV line present, misses logged
  local miss=0 kv
  for kv in "${WANT_ENV[@]}"; do grep -qx -- "$kv" <<<"$2" || { log "  MISSING $kv on $1"; miss=1; }; done
  (( miss == 0 ))
}
patches_copied=0; cfg_copied=0; retagged=0
abort() {   # abort <reason>: undo only what this run did (patch/config copy, retag), restart production, exit 1
  log "ABORT: $1"
  (( patches_copied )) && rm -f patches/0109-*.patch
  (( cfg_copied )) && cp $O/config.sh.orig scripts/config.sh
  if (( retagged )); then docker tag $PRE $IMG; w1 docker tag $PRE $IMG; fi
  restart_prod $O/restore.log && log "restored: $(docker inspect -f '{{index .Config.Labels "tf.patches"}}' $IMG) health ok" \
    || log "RESTORE FAILED: run PREPARE=0 ./start.sh restart by hand"
  exit 1
}
# Preconditions, all before production is touched.
[[ -n "$P" ]] || abort "no runs/sweep-20261204/patches/0109-*.patch"
[[ -f "$NEWCFG" ]] || abort "no $NEWCFG (the head's copy of the new scripts/config.sh)"
ls patches/0109-*.patch > /dev/null 2>&1 && abort "patches/ already holds a 0109: not adopting twice"
here=$(docker image inspect -f '{{.Id}}' $NEW 2>/dev/null) || abort "$NEW is not on the head"
there=$(w1 "docker image inspect -f '{{.Id}}' $NEW 2>/dev/null")
[[ "$here" == "$there" ]] || abort "$NEW differs on $W (head $here, worker ${there:-missing})"
lab=$(docker inspect -f '{{index .Config.Labels "tf.patches"}}' $NEW)
[[ "$lab" == "$WANT" ]] || abort "$NEW label $lab, not $WANT"
wlab=$(w1 "docker inspect -f '{{index .Config.Labels \"tf.patches\"}}' $NEW")
[[ "$wlab" == "$WANT" ]] || abort "$NEW label $wlab on $W, not $WANT"
# The config.sh copy must add the 0109 block and nothing else: a head-only edit would be lost by the overwrite.
adds=$(diff scripts/config.sh "$NEWCFG" | grep -c '^>'); dels=$(diff scripts/config.sh "$NEWCFG" | grep -c '^<')
[[ "$dels" == 0 && "$adds" == 7 ]] || abort "config.sh differs by ${dels} removed / ${adds} added lines, not 0109's 7 added"
cur=$(docker inspect -f '{{index .Config.Labels "tf.patches"}}' $IMG)
log "production $IMG label $cur ($here); adopting $NEW ($lab) with $(basename "$P")"
env_of > $O/pre-env-head.txt; w1 "docker exec $C printenv" > $O/pre-env-worker.txt
echo "$here" > $O/image-bench-0109.txt
# The hash prepare.sh will compute with 0109 in patches/ must equal the label, or the next plain ./start.sh rebuilds.
cp "$P" patches/ && patches_copied=1
h=$(bash -c 'source scripts/config.sh > /dev/null 2>&1; image_hash')
[[ "$h" == "$WANT" ]] || abort "patches/ + 0109 hash to ${h:-nothing}, not $WANT"
cp scripts/config.sh $O/config.sh.orig
cp "$NEWCFG" scripts/config.sh && cfg_copied=1
log "config.sh: 0109 block added (7 lines); patches/ hash $h"
log "rollback tags ($PRE)"
docker tag $IMG $PRE && w1 "docker tag $IMG $PRE" || abort "tagging $PRE failed"
retagged=1   # from here on abort puts $PRE back, even after a half-done retag
docker tag $NEW $IMG && w1 "docker tag $NEW $IMG" || abort "retagging $NEW failed"
log "restarting production on the retagged image"
restart_prod $O/restart.log || abort "production did not come back on 0109"
got=$(docker inspect -f '{{index .Config.Labels "tf.patches"}}' "$(docker inspect -f '{{.Config.Image}}' $C)")
[[ "$got" == "$WANT" ]] || abort "running label on the head $got, not $WANT"
wimg=$(w1 "docker inspect -f '{{.Image}}' $C")
[[ "$wimg" == "$here" ]] || abort "worker runs $wimg, not $here"
wgot=$(w1 "docker inspect -f '{{index .Config.Labels \"tf.patches\"}}' $wimg")
[[ "$wgot" == "$WANT" ]] || abort "running label on $W $wgot, not $WANT"
log "labels: head $got, $W $wgot; image $here on both"
henv=$(env_of); wenv=$(w1 "docker exec $C printenv")
{ log "head rank env:"; grep -E '^TF_INKLING2_(L2|EXL3_DEC|PLAIN|SHARED_PROBE|SHARED_UNLATCH)' <<<"$henv" | sort | sed 's/^/  /'
  log "$W rank env:"; grep -E '^TF_INKLING2_(L2|EXL3_DEC|PLAIN|SHARED_PROBE|SHARED_UNLATCH)' <<<"$wenv" | sort | sed 's/^/  /'; } | tee $O/container-env.txt
checkenv head "$henv" && checkenv "$W" "$wenv" || abort "container env missing a 0109/production flag (see $O/container-env.txt)"
log "ADOPT DONE ($got on both Sparks, TF_INKLING2_SHARED_UNLATCH=1 on both ranks)"
# Post-deploy check: x1 3 x 128 on prose, code and count with salt sweep1204, the same cells as runs/adopt-0091: 0109 only
# touches shared (x2/x4) rounds, so every x1 token sha must equal adopt-0091's per rep; then one x2/x4 multi smoke cell on
# code and count (1 rep x 256 tokens) for 0 errors and unlatched throughput. Checked by hand after the run (rollback steps
# at the top): this script reports, it does not roll back here.
K=$(sed -n 's/^TENSORFOLD_API_KEY=//p' .env | tail -1); export API_URL=http://127.0.0.1:8000 API_KEY="$K"
M=$(curl -s -m 10 -H "Authorization: Bearer $K" $API_URL/v1/models | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"][0]["id"])')
python3 -I tools/bench.py --model "$M" --suite decode --reps 1 --decode-tokens 64 --salt warm-adopt109 > $O/warmup.txt 2>&1
for p in prose code count; do
  extra=(); [[ $p == prose ]] || extra=(--decode-prompt $p)
  python3 -I tools/bench.py --model "$M" --suite decode --reps 3 --decode-tokens 128 --salt sweep1204 "${extra[@]}" \
    --label adopt109 --out $O/decode-$p.json > $O/decode-$p.txt 2>&1
done
for p in code count; do
  python3 -I tools/bench.py --model "$M" --suite multi --streams 2,4 --reps 1 --decode-tokens 256 --salt sweep1204 \
    --decode-prompt $p --label adopt109 --out $O/multi-$p.json > $O/multi-$p.txt 2>&1
done
python3 tools/exact.py > $O/exact.txt 2>&1; echo "rc=$?" >> $O/exact.txt
python3 - $O <<'PY' | tee $O/sha-vs-adopt-0091.txt
import json, sys
O = sys.argv[1]
bad = 0
for p in ("prose", "code", "count"):
    new = [(r["rep"], r["server"].get("token_sha"), round(r["decode_tok_s"], 2)) for r in json.load(open(f"{O}/decode-{p}.json"))["runs"]]
    ref = [(r["rep"], r["server"].get("token_sha"), round(r["decode_tok_s"], 2)) for r in json.load(open(f"runs/adopt-0091/decode-{p}.json"))["runs"]]
    same = [n[1] for n in new] == [r[1] for r in ref]
    bad += not same
    print(f"{p:5} x1: {'SAME' if same else 'DIFF'} shas adopt-0109 {[n[1] for n in new]} vs adopt-0091 {[r[1] for r in ref]}")
    print(f"      tok/s  adopt-0109 {[n[2] for n in new]} vs adopt-0091 {[r[2] for r in ref]}")
for p in ("code", "count"):
    for r in json.load(open(f"{O}/multi-{p}.json"))["runs"]:
        print(f"{p:5} x{r['streams']}: {len(r['errors'])} errors, aggregate {r.get('aggregate_tok_s', 0):.2f} tok/s")
print(f"x1 sha match: {'ALL SAME' if not bad else f'{bad} prompt(s) DIFF'}")
PY
log "post-deploy check done"
