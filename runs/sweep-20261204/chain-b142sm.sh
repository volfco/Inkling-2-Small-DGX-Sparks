#!/usr/bin/env bash
# 2026-12-08 b142sm: smoke test of 0138 Part 4. Build bench-0142r (production incl. 0121 + experiment batch with the
# latest 0138), then flags / control / flags (two flag boots: drafted cold repeatability) with splitcheck.py
# (REQUIRE_SPLIT_EQUAL=1), coldcheck.py and stablelog.py.
set -u
cd "$(dirname "$0")/../.."
D=runs/sweep-20261204; O=$D/out-0142; mkdir -p $O
# Base as bench-0142p: production patches without 0121 (adopted later, conflicts with 0127/0128/0131 and unrelated to
# 0138) + every experiment patch + the latest 0138.
SIDE_IMAGE=tensorfold-inkling2-small:bench-0142r; SRC=$HOME/inkling2-bench-0142r
build() {
  mkdir -p "$SRC" && rsync -a --delete --exclude=runs/ --exclude=.git/ --exclude=.claude/ ./ "$SRC/" || return 1
  rm -f "$SRC"/patches/0121-*.patch
  cp runs/impl-20261206/patches/*.patch "$SRC/patches/" || return 1
  ( cd "$SRC" && export PATH="$HOME/.local/bin:$PATH" && IMAGE=$SIDE_IMAGE ./scripts/prepare.sh --image ) || return 1
  docker image inspect -f 'built {{.Id}} patches {{index .Config.Labels "tf.patches"}}' "$SIDE_IMAGE"
}
build > $O/build-r.log 2>&1 && SIDE_IMAGE=$SIDE_IMAGE bash $D/build-0140.sh --ship > $O/ship-r.log 2>&1; rc=$?
echo "$(date -u +%FT%TZ) build+ship rc=$rc"; (( rc == 0 )) || exit 1
OUT=$O/smoke-1 REQUIRE_SPLIT_EQUAL=1 MATCHED_REPLAY=1 BENCH_PROMPT_CACHE_GIB=3 PROMPTS="" XREPS=1 XTOKENS=16 SKIP_MULTI=1 \
  IDLE_WAIT=${IDLE_WAIT:-21600} POST_ARM="$D/splitcheck.py $D/coldcheck.py $D/stablelog.py" bash $D/run.sh b142sm > $O/run-smoke-1.log 2>&1
echo "$(date -u +%FT%TZ) b142sm rc=$?"
