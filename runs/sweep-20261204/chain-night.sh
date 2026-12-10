#!/usr/bin/env bash
# 2026-12-09 night chain: four stages strictly in sequence, a failed stage logs and the chain continues.
# Modelled on chain-qquick.sh (wait loop, staged-file install, build() + run.sh) and chain-b142sm.sh (stage 2
# settings). Started on the head by the operator, NOT by the author (see PI-NIGHT.md for the launch commands):
#
#   just sync-head
#   # fill BUNDLE_FLAGS below from runs/impl-20261206/BUNDLE-0150.md first (stage 3 skips itself until then)
#   mkdir -p runs/sweep-20261204/out-night && setsid nohup bash runs/sweep-20261204/chain-night.sh \
#     > runs/sweep-20261204/out-night/chain-night.log 2>&1 < /dev/null &
#
# Stages: 0 wait for chain-qquick.sh/run.sh to finish; 1 ncold (bench-n143 = production + 0143, controls on
# production's tp4-29b5f93); 2 n138 (bench-n138 = production + 0138 prod patch, b142sm settings + auditlog.py;
# REQUIRE_SPLIT_EQUAL=1 failure is logged by run.sh but does not abort -- run.sh only exits on POST_ARM failure
# for group b141); 3 nbundle (bench-n150 = production + 0150, flags from BUNDLE_FLAGS below); 4 window-0127.sh
# (offline 0127 replay with production stopped, always restarted). Output: out-night/{ncold,n138,nbundle}/.
set -u
cd "$(dirname "$0")/../.."
D=runs/sweep-20261204; O=$D/out-night; mkdir -p $O
log() { echo "$(date -u +%FT%TZ) $*"; }

# OPERATOR FILLS THIS from runs/impl-20261206/BUNDLE-0150.md before launching (space-separated VAR=value list,
# e.g. "TF_INKLING2_FOO=1 TF_INKLING2_BAR=0"). Stage 3 substitutes it for the BUNDLE_FLAGS=__FILL_ME__ token on
# the n150on/n150on2 lines of arms.txt; while it still reads __FILL_ME__ stage 3 skips itself and logs why.
BUNDLE_FLAGS="__FILL_ME__"

build() {  # build TAG PATCHFILE DESTNAME -- rsync recipe to $HOME/inkling2-bench-TAG, copy patch in, prepare+ship
  local tag=$1 patch=$2 dest=$3 src=$HOME/inkling2-bench-$1
  mkdir -p "$src" && rsync -a --delete --exclude=runs/ --exclude=.git/ --exclude=.claude/ ./ "$src/" || return 1
  cp "$patch" "$src/patches/$dest" || return 1
  ( cd "$src" && export PATH="$HOME/.local/bin:$PATH" && IMAGE=tensorfold-inkling2-small:bench-$tag ./scripts/prepare.sh --image ) || return 1
  SIDE_IMAGE=tensorfold-inkling2-small:bench-$tag bash $D/build-0140.sh --ship
}

# Stage 0: wait while qquick or a run.sh is active. [r] keeps pgrep from matching this script's own command line.
log "stage 0: waiting for chain-qquick.sh/run.sh to finish"
while pgrep -f '^bash [r]uns/sweep-20261204/(chain-qquick\.sh|run\.sh)' >/dev/null; do sleep 60; done
log "stage 0: clear"
if [[ -d runs/night-stage ]]; then cp -a runs/night-stage/. ./ && rm -rf runs/night-stage && log "staged files installed"; fi
dups=$(awk '!/^#/ && NF {print $1}' $D/arms.txt | sort | uniq -d); [[ -z "$dups" ]] || { log "duplicate arms: $dups"; exit 1; }

stage_ncold() {
  build n143 runs/cold-anon/patches/0143-inkling2-small-weight-sizing-scratch.patch 0143-inkling2-small-weight-sizing-scratch.patch > $O/build-n143.log 2>&1 || { log "ncold: build n143 failed (see $O/build-n143.log)"; return 1; }
  OUT=$O/ncold ROUND_PROFILE=0 PROMPTS="code count" XREPS=3 XTOKENS=256 MSTREAMS=2,4 PREFILL_TOO=1 \
    IDLE_WAIT=${IDLE_WAIT:-21600} ARMS="ctln143a n143on ctln143b" \
    POST_ARM="$D/memfull.py $D/smaps.py $D/mem.py" bash $D/run.sh ncold > $O/ncold.log 2>&1
  local rc=$?; log "ncold rc=$rc"; return $rc
}

stage_n138() {
  build n138 runs/impl-20261206/patches/0138-inkling2-small-checkpoint-live-window.prod.patch 0138-inkling2-small-checkpoint-live-window.patch > $O/build-n138.log 2>&1 || { log "n138: build n138 failed (see $O/build-n138.log)"; return 1; }
  REQUIRE_SPLIT_EQUAL=1 MATCHED_REPLAY=1 BENCH_PROMPT_CACHE_GIB=3 \
    OUT=$O/n138 PROMPTS="" XREPS=1 XTOKENS=16 SKIP_MULTI=1 IDLE_WAIT=${IDLE_WAIT:-21600} \
    ARMS="n138a c138 n138b n138au" POST_ARM="$D/splitcheck.py $D/coldcheck.py $D/stablelog.py $D/auditlog.py" \
    bash $D/run.sh n138 > $O/n138.log 2>&1
  local rc=$?; log "n138 rc=$rc (splitcheck verdicts in $O/n138/*/splitcheck.txt; audit lines in $O/n138/n138au/auditlog.txt)"
  grep -h 'DIFF\|requires equal' $O/n138/*/splitcheck.txt 2>/dev/null | sed "s|^|n138 splitcheck: |" || true
  return $rc
}

stage_nbundle() {
  if [[ "$BUNDLE_FLAGS" == "__FILL_ME__" || -z "$BUNDLE_FLAGS" ]]; then
    if grep -q 'BUNDLE_FLAGS=__FILL_ME__' $D/arms.txt; then
      log "nbundle: skipped -- BUNDLE_FLAGS placeholder not filled (top of chain-night.sh; flags line comes from runs/impl-20261206/BUNDLE-0150.md)"
      return 2
    fi
    log "nbundle: BUNDLE_FLAGS unset here but arms.txt token already replaced (manual fill); proceeding"
  elif grep -q 'BUNDLE_FLAGS=__FILL_ME__' $D/arms.txt; then
    python3 -c 'import sys; p,flags=sys.argv[1],sys.argv[2]; s=open(p).read(); open(p,"w").write(s.replace("BUNDLE_FLAGS=__FILL_ME__", flags))' $D/arms.txt "$BUNDLE_FLAGS" \
      || { log "nbundle: substituting BUNDLE_FLAGS into arms.txt failed"; return 1; }
    log "nbundle: BUNDLE_FLAGS substituted into $D/arms.txt (n150on/n150on2)"
  else
    log "nbundle: arms.txt already carries the bundle flags; not substituting twice"
  fi
  build n150 runs/impl-20261206/patches/0150-inkling2-small-neutral-bundle.patch 0150-inkling2-small-neutral-bundle.patch > $O/build-n150.log 2>&1 || { log "nbundle: build n150 failed (see $O/build-n150.log)"; return 1; }
  OUT=$O/nbundle ROUND_PROFILE=0 PROMPTS="code count" XREPS=3 XTOKENS=256 MSTREAMS=2,4 \
    MPROMPTS="code count" MPROMPT_ARMS="ctln150a n150on ctln150b n150on2" PREFILL_TOO=1 SUSTAIN_DURATION=60 \
    IDLE_WAIT=${IDLE_WAIT:-21600} ARMS="ctln150a n150on ctln150b n150on2" \
    POST_ARM="$D/mem.py $D/sustain_arm.py" bash $D/run.sh nbundle > $O/nbundle.log 2>&1
  local rc=$?; log "nbundle rc=$rc"; return $rc
}

stage_n127() {
  bash runs/exl3-insitu-20261205/window-0127.sh > $O/window-0127.log 2>&1
  local rc=$?; log "n127 rc=$rc (replay output in runs/exl3-insitu-20261205/out-n127/; window-0127.sh always restarts production)"; return $rc
}

stage_ncold;   log "stage ncold done rc=$?"
stage_n138;    log "stage n138 done rc=$?"
stage_nbundle; log "stage nbundle done rc=$?"
stage_n127;    log "stage n127 done rc=$?"
echo "night done"
