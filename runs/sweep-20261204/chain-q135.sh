#!/usr/bin/env bash
# 2026-12-09 q135: 0135 MXFP8 converted-weight cache, off / 8 / 16 layers, profiling OFF. off/8/16/off on
# bench-q135 (rsync'd production tree + runs/impl-20261206/patches/0135-*.patch). Group prefill: run.sh runs
# the 8K/32K prefill cell (TTFT from prefill.json); POST_ARM longctx.py adds verified-cold 123K x2 + repeat
# (cached must be 0) and mem.py records per-rank memory (MemAvailable both ranks + the cache's own MiB log
# line via banners.txt/mem.txt). Score with score.py (p8k/p32k/busy). Criteria: NOTES-0135.md.
set -u
cd "$(dirname "$0")/../.."
D=runs/sweep-20261204; O=$D/out-q135; mkdir -p $O
SIDE_IMAGE=tensorfold-inkling2-small:bench-q135; SRC=$HOME/inkling2-bench-q135
build() {
  mkdir -p "$SRC" && rsync -a --delete --exclude=runs/ --exclude=.git/ --exclude=.claude/ ./ "$SRC/" || return 1
  cp runs/impl-20261206/patches/0135-*.patch "$SRC/patches/" || return 1
  ( cd "$SRC" && export PATH="$HOME/.local/bin:$PATH" && IMAGE=$SIDE_IMAGE ./scripts/prepare.sh --image ) || return 1
  docker image inspect -f 'built {{.Id}} patches {{index .Config.Labels "tf.patches"}}' "$SIDE_IMAGE"
}
build > $O/build.log 2>&1 && SIDE_IMAGE=$SIDE_IMAGE bash $D/build-0140.sh --ship > $O/ship.log 2>&1; rc=$?
echo "$(date -u +%FT%TZ) build+ship rc=$rc"; (( rc == 0 )) || exit 1
OUT=$O/run-1 ROUND_PROFILE=0 IDLE_WAIT=${IDLE_WAIT:-21600} \
  ARMS="ctlq135a q135mx8 q135mx16 ctlq135b" POST_ARM="$D/longctx.py $D/mem.py" bash $D/run.sh prefill > $O/run-1.log 2>&1
echo "$(date -u +%FT%TZ) q135 rc=$?"
