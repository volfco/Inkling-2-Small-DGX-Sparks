#!/usr/bin/env bash
# 2026-12-09 round 3: 0138 grant audit + 0144 fix (n138g), 0144 throughput (n144), 0150 bundle split (nsplit),
# 0127 replay with the fixed byte check (window-0127.sh), 0140 rail ladder (window-ladder.sh). Idle-gated per arm.
#   setsid nohup bash runs/sweep-20261204/chain-round3.sh > runs/sweep-20261204/out-round3/chain.log 2>&1 < /dev/null &
set -u
cd "$(dirname "$0")/../.."
D=runs/sweep-20261204; O=$D/out-round3; mkdir -p $O; P=runs/impl-20261206/patches
log() { echo "$(date -u +%FT%TZ) $*"; }
[[ -n ${WAIT_PID:-} ]] && while kill -0 "$WAIT_PID" 2>/dev/null; do sleep 30; done
while pgrep -f '^bash [r]uns/sweep-20261204/(chain-(night|qquick|round2)\.sh|run\.sh)' >/dev/null; do sleep 60; done
dups=$(awk '!/^#/ && NF {print $1}' $D/arms.txt | sort | uniq -d); [[ -z "$dups" ]] || { log "duplicate arms: $dups"; exit 1; }

build() {  # skip when the image already exists on both nodes (SKIP_BUILT=1)
  if [[ ${SKIP_BUILT:-0} == 1 ]] && docker image inspect tensorfold-inkling2-small:bench-$1 >/dev/null 2>&1; then log "bench-$1 exists, not rebuilding"; return 0; fi
  build_ "$@"; }
build_() {  # build TAG DESTNAME:PATCHFILE ... -- recipe copy + extra patches, prepare + ship to the worker
  local tag=$1; shift; local src=$HOME/inkling2-bench-$tag
  mkdir -p "$src" && rsync -a --delete --exclude=runs/ --exclude=.git/ --exclude=.claude/ ./ "$src/" || return 1
  for dp in "$@"; do cp "${dp#*:}" "$src/patches/${dp%%:*}" || return 1; done
  ( cd "$src" && export PATH="$HOME/.local/bin:$PATH" && IMAGE=tensorfold-inkling2-small:bench-$tag ./scripts/prepare.sh --image ) || return 1
  SIDE_IMAGE=tensorfold-inkling2-small:bench-$tag bash $D/build-0140.sh --ship
}

stage_n138g() {
  build n138g 0138-inkling2-small-checkpoint-live-window.patch:$P/0138-inkling2-small-checkpoint-live-window.prod.patch \
    0144-inkling2-small-greedy-fixed-grant-cost.patch:$P/0144-inkling2-small-greedy-fixed-grant-cost.on0138.patch \
    > $O/build-n138g.log 2>&1 || { log "build n138g failed"; return 1; }
  REQUIRE_SPLIT_EQUAL=1 MATCHED_REPLAY=1 BENCH_PROMPT_CACHE_GIB=3 \
    OUT=$O/n138g PROMPTS="" XREPS=1 XTOKENS=16 SKIP_MULTI=1 IDLE_WAIT=${IDLE_WAIT:-21600} \
    ARMS="n138ga n138gb n138gb2" POST_ARM="$D/splitcheck.py $D/coldcheck.py $D/auditlog.py $D/fulllog.py" \
    bash $D/run.sh n138g > $O/n138g.log 2>&1
}
stage_n144() {
  build n144 0144-inkling2-small-greedy-fixed-grant-cost.patch:$P/0144-inkling2-small-greedy-fixed-grant-cost.patch \
    > $O/build-n144.log 2>&1 || { log "build n144 failed"; return 1; }
  OUT=$O/n144 ROUND_PROFILE=0 PROMPTS="code count" XREPS=3 XTOKENS=256 MSTREAMS=2,4 SUSTAIN_DURATION=60 \
    IDLE_WAIT=${IDLE_WAIT:-21600} ARMS="ctl144a n144on ctl144b n144on2" \
    POST_ARM="$D/mem.py $D/sustain_arm.py" bash $D/run.sh n144 > $O/n144.log 2>&1
}
stage_nsplit() {
  OUT=$O/nsplit ROUND_PROFILE=0 PROMPTS="code count" XREPS=3 XTOKENS=256 MSTREAMS=2,4 \
    MPROMPTS="code count" MPROMPT_ARMS="ctlspa splita splitb ctlspb splita2 splitb2" PREFILL_TOO=1 SUSTAIN_DURATION=60 \
    IDLE_WAIT=${IDLE_WAIT:-21600} ARMS="ctlspa splita splitb ctlspb splita2 splitb2" \
    POST_ARM="$D/mem.py $D/sustain_arm.py" bash $D/run.sh nsplit > $O/nsplit.log 2>&1
}
stage_n127() { bash runs/exl3-insitu-20261205/window-0127.sh > $O/window-0127.log 2>&1; }
stage_ladder() { bash runs/roce-ladder/window-ladder.sh > $O/window-ladder.log 2>&1; }

for s in ${STAGES:-n138g n144 nsplit n127 ladder}; do log "stage $s start"; stage_$s; log "stage $s done rc=$?"; done
echo "round3 done"
