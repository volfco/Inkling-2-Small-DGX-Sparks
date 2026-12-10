#!/usr/bin/env bash
# 2026-12-09 q113: 0113 batched L2 prefetch at the deployed cap (MAX_BLOCKS=2), x1 prose/code/count, profiling OFF.
# ctl/on/ctl/on on bench-q113 (rsync'd production tree + runs/sweep-20261204/patches/0113-*.patch; the fixed
# patch replacing the cap-ignoring one is supplied by the 0113 agent). A second, short profiled run follows
# (q113prof overrides ROUND_PROFILE=0 back to =1) to engage the counters for the launch-count check; the
# 4->3 launches-per-layer count itself comes from an nsys capture of bench-q113 (see PI-RUNNER.md), since
# neither patch emits a launch counter. Score run-1 with score.py (round-profile columns blank by design).
set -u
cd "$(dirname "$0")/../.."
D=runs/sweep-20261204; O=$D/out-q113; mkdir -p $O
SIDE_IMAGE=tensorfold-inkling2-small:bench-q113; SRC=$HOME/inkling2-bench-q113
build() {
  mkdir -p "$SRC" && rsync -a --delete --exclude=runs/ --exclude=.git/ --exclude=.claude/ ./ "$SRC/" || return 1
  cp runs/sweep-20261204/patches/0113-*.patch "$SRC/patches/" || return 1
  ( cd "$SRC" && export PATH="$HOME/.local/bin:$PATH" && IMAGE=$SIDE_IMAGE ./scripts/prepare.sh --image ) || return 1
  docker image inspect -f 'built {{.Id}} patches {{index .Config.Labels "tf.patches"}}' "$SIDE_IMAGE"
}
build > $O/build.log 2>&1 && SIDE_IMAGE=$SIDE_IMAGE bash $D/build-0140.sh --ship > $O/ship.log 2>&1; rc=$?
echo "$(date -u +%FT%TZ) build+ship rc=$rc"; (( rc == 0 )) || exit 1
OUT=$O/run-1 ROUND_PROFILE=0 PROMPTS="code count" XREPS=5 XTOKENS=512 SKIP_MULTI=1 \
  IDLE_WAIT=${IDLE_WAIT:-21600} ARMS="ctlq113a q113on ctlq113b q113on2" bash $D/run.sh q113 > $O/run-1.log 2>&1
echo "$(date -u +%FT%TZ) q113 rc=$?"
OUT=$O/prof ROUND_PROFILE=0 PROMPTS="" XREPS=1 XTOKENS=128 SKIP_MULTI=1 \
  IDLE_WAIT=${IDLE_WAIT:-21600} ARMS="q113prof" bash $D/run.sh q113 > $O/run-prof.log 2>&1
echo "$(date -u +%FT%TZ) q113 prof rc=$?"
