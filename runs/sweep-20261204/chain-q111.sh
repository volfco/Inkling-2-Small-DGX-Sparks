#!/usr/bin/env bash
# 2026-12-09 q111: 0111 grammar-masked head tiles on LONG schema outputs, profiling OFF. ctl/on/ctl/on on
# bench-q111 (rsync'd production tree + runs/sweep-20261204/patches/0111-*.patch). Cells are schema_load.py
# (POST_ARM): narrow (320 enum items) and broad (20-32 free-text findings) at x1 and homogeneous x4, plus a
# 3-greedy + 1-narrow mix reporting the greedy neighbours' p95 visible-event gap. Every schema reply is
# validated and its content saved. run.sh's own cells are minimal (exact.py is the greedy gate).
set -u
cd "$(dirname "$0")/../.."
D=runs/sweep-20261204; O=$D/out-q111; mkdir -p $O
SIDE_IMAGE=tensorfold-inkling2-small:bench-q111; SRC=$HOME/inkling2-bench-q111
build() {
  mkdir -p "$SRC" && rsync -a --delete --exclude=runs/ --exclude=.git/ --exclude=.claude/ ./ "$SRC/" || return 1
  cp runs/sweep-20261204/patches/0111-*.patch "$SRC/patches/" || return 1
  ( cd "$SRC" && export PATH="$HOME/.local/bin:$PATH" && IMAGE=$SIDE_IMAGE ./scripts/prepare.sh --image ) || return 1
  docker image inspect -f 'built {{.Id}} patches {{index .Config.Labels "tf.patches"}}' "$SIDE_IMAGE"
}
build > $O/build.log 2>&1 && SIDE_IMAGE=$SIDE_IMAGE bash $D/build-0140.sh --ship > $O/ship.log 2>&1; rc=$?
echo "$(date -u +%FT%TZ) build+ship rc=$rc"; (( rc == 0 )) || exit 1
OUT=$O/run-1 ROUND_PROFILE=0 PROMPTS="" XREPS=1 XTOKENS=16 SKIP_MULTI=1 \
  IDLE_WAIT=${IDLE_WAIT:-21600} POST_ARM="$D/schema_load.py" bash $D/run.sh q111 > $O/run-1.log 2>&1
echo "$(date -u +%FT%TZ) q111 rc=$?"
