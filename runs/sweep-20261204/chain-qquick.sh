#!/usr/bin/env bash
# 2026-12-09 qquick: shortened first look at the four queued patches (0113, 0130, 0111, 0135), one control/on/control
# triplet each on its own side image, profiling off. Looking for a positive signal worth a full chain-q*.sh run.
# Waits for cold1 (queue-cold1.sh / chain-cold1.sh / run.sh) to finish, installs the staged harness files, then
# builds and runs the four in turn. A failed build skips that patch only.
set -u
cd "$(dirname "$0")/../.."
D=runs/sweep-20261204; O=$D/out-qquick; mkdir -p $O
log() { echo "$(date -u +%FT%TZ) $*"; }
# [r] keeps pgrep from matching this script's own command line.
while pgrep -f '^bash [r]uns/(cold-anon/queue-cold1\.sh|sweep-20261204/chain-cold1\.sh|sweep-20261204/run\.sh)' >/dev/null; do sleep 60; done
log "cold1 done"
if [[ -d runs/qquick-stage ]]; then cp -a runs/qquick-stage/. ./ && rm -rf runs/qquick-stage && log "staged files installed"; fi
dups=$(awk '!/^#/ && NF {print $1}' $D/arms.txt | sort | uniq -d); [[ -z "$dups" ]] || { log "duplicate arms: $dups"; exit 1; }

build() {  # build TAG PATCHFILE
  local tag=$1 patch=$2 src=$HOME/inkling2-bench-$1
  mkdir -p "$src" && rsync -a --delete --exclude=runs/ --exclude=.git/ --exclude=.claude/ ./ "$src/" || return 1
  cp "$patch" "$src/patches/" || return 1
  ( cd "$src" && export PATH="$HOME/.local/bin:$PATH" && IMAGE=tensorfold-inkling2-small:bench-$tag ./scripts/prepare.sh --image ) || return 1
  SIDE_IMAGE=tensorfold-inkling2-small:bench-$tag bash $D/build-0140.sh --ship
}

# 0113: x1 prose/code/count, 3 x 256 tokens.
if build q113 runs/sweep-20261204/patches/0113-inkling2-small-l2-prefetch-batch.patch > $O/build-q113.log 2>&1; then
  OUT=$O/q113 ROUND_PROFILE=0 PROMPTS="code count" XREPS=3 XTOKENS=256 SKIP_MULTI=1 IDLE_WAIT=${IDLE_WAIT:-21600} \
    ARMS="ctlq113a q113on ctlq113b" bash $D/run.sh q113 > $O/q113.log 2>&1; log "q113 rc=$?"
else log "q113 build failed"; fi

# 0130: sustained undrafted prose x1/x2/x4 + code x1/x4, 45 s cells.
if build q130 runs/impl-20261206/patches/0130-inkling2-small-conv-hist-skip.patch > $O/build-q130.log 2>&1; then
  OUT=$O/q130 ROUND_PROFILE=0 PROMPTS="" XREPS=1 XTOKENS=16 SKIP_MULTI=1 SUSTAIN_DURATION=45 IDLE_WAIT=${IDLE_WAIT:-21600} \
    ARMS="ctlq130a q130on ctlq130b" POST_ARM="$D/sustain_arm.py" bash $D/run.sh q130 > $O/q130.log 2>&1; log "q130 rc=$?"
else log "q130 build failed"; fi

# 0111: long schema outputs (schema_load.py: narrow/broad x1, x4, 3 greedy + 1 schema mix).
if build q111 runs/sweep-20261204/patches/0111-inkling2-small-grammar-skip-masked-head-tiles.patch > $O/build-q111.log 2>&1; then
  OUT=$O/q111 ROUND_PROFILE=0 PROMPTS="" XREPS=1 XTOKENS=16 SKIP_MULTI=1 IDLE_WAIT=${IDLE_WAIT:-21600} \
    ARMS="ctlq111a q111on ctlq111b" POST_ARM="$D/schema_load.py" bash $D/run.sh q111 > $O/q111.log 2>&1; log "q111 rc=$?"
else log "q111 build failed"; fi

# 0135: off / 16 cached layers / off, cold 8K/32K prefill cell + 123K longctx, per-rank memory.
if build q135 runs/impl-20261206/patches/0135-inkling2-small-q8-mxfp8-conv-cache.patch > $O/build-q135.log 2>&1; then
  OUT=$O/q135 ROUND_PROFILE=0 IDLE_WAIT=${IDLE_WAIT:-21600} \
    ARMS="ctlq135a q135mx16 ctlq135b" POST_ARM="$D/longctx.py $D/mem.py" bash $D/run.sh prefill > $O/q135.log 2>&1; log "q135 rc=$?"
else log "q135 build failed"; fi
log "qquick done"
