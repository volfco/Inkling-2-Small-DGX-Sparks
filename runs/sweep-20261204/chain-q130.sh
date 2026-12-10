#!/usr/bin/env bash
# 2026-12-09 q130: 0130 conv-history skip, sustained undrafted x1/x2/x4, profiling OFF. ctl/on/ctl/on on
# bench-q130 (rsync'd production tree + runs/impl-20261206/patches/0130-*.patch). Cells are sustain_arm.py's
# Q130 plans (prose x1/x2/x4 and code x1/x4, eq+timed, --draft 0); run.sh's own cells are minimal (exact.py
# is the correctness gate). Criteria: runs/impl-20261206/NOTES-0130.md. Store-traffic and fast-path-share
# measurements are separate (nsys / VERIFY_TRACE) and not in this chain; see PI-RUNNER.md.
set -u
cd "$(dirname "$0")/../.."
D=runs/sweep-20261204; O=$D/out-q130; mkdir -p $O
SIDE_IMAGE=tensorfold-inkling2-small:bench-q130; SRC=$HOME/inkling2-bench-q130
build() {
  mkdir -p "$SRC" && rsync -a --delete --exclude=runs/ --exclude=.git/ --exclude=.claude/ ./ "$SRC/" || return 1
  cp runs/impl-20261206/patches/0130-*.patch "$SRC/patches/" || return 1
  ( cd "$SRC" && export PATH="$HOME/.local/bin:$PATH" && IMAGE=$SIDE_IMAGE ./scripts/prepare.sh --image ) || return 1
  docker image inspect -f 'built {{.Id}} patches {{index .Config.Labels "tf.patches"}}' "$SIDE_IMAGE"
}
build > $O/build.log 2>&1 && SIDE_IMAGE=$SIDE_IMAGE bash $D/build-0140.sh --ship > $O/ship.log 2>&1; rc=$?
echo "$(date -u +%FT%TZ) build+ship rc=$rc"; (( rc == 0 )) || exit 1
OUT=$O/run-1 ROUND_PROFILE=0 PROMPTS="" XREPS=1 XTOKENS=16 SKIP_MULTI=1 \
  IDLE_WAIT=${IDLE_WAIT:-21600} POST_ARM="$D/sustain_arm.py" bash $D/run.sh q130 > $O/run-1.log 2>&1
echo "$(date -u +%FT%TZ) q130 rc=$?"
