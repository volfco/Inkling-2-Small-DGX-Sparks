#!/usr/bin/env bash
# 2026-12-05: (1) the 0097 nodraft question, (2) a profile of production as it now runs, run ON THE HEAD from the
# recipe root, production idle:
#   mkdir -p runs/sweep-20261204/out-nd && setsid nohup bash runs/sweep-20261204/chain-nd-prof.sh \
#     > runs/sweep-20261204/out-nd/chain.log 2>&1 < /dev/null &
# (1) run.sh group nd: nd2 (PLAIN_WAIT=2) and nd0 (=0) on production's image, the usual x1 prose/code/count 3 x 128
#     plus x2/x4, with nodraft_cache.py right before exact.py (PRE_EXACT) and after it (POST_ARM). run.sh restores.
# (2) profile/capture.sh twice (each builds/ships the nsys image once, restarts, restores): production's flags
#     (out-0098), then TF_INKLING2_L2_PREFETCH=0 TF_INKLING2_L2_STAGE=0 (out-0098-l2off) for the EXL3 in-situ gap.
set -u
cd "$(dirname "$0")/../.."
D=runs/sweep-20261204; P=$D/profile
log() { echo "$(date -u +%FT%TZ) $*"; }
log "nd arms"
OUT=$D/out-nd PROMPTS="code count" XREPS=3 XTOKENS=128 MODEL=Inkling-2-Small-DERISKED PRE_EXACT=$D/nodraft_cache.py \
  POST_ARM=$D/nodraft_cache.py ARMS="nd2 nd0" bash $D/run.sh nd > $D/out-nd/run-nd.log 2>&1
log "nd done: $(tail -1 $D/out-nd/run-nd.log)"
mkdir -p $P/out-0098 $P/out-0098-l2off
log "profile: production flags"
OUT=$P/out-0098 bash $P/capture.sh > $P/out-0098/run.log 2>&1; log "capture rc=$? ($(tail -1 $P/out-0098/run.log))"
log "profile: L2 prefetch and stage off"
OUT=$P/out-0098-l2off PROFILE_FLAGS="TF_INKLING2_L2_PREFETCH=0 TF_INKLING2_L2_STAGE=0" bash $P/capture.sh \
  > $P/out-0098-l2off/run.log 2>&1; log "capture rc=$? ($(tail -1 $P/out-0098-l2off/run.log))"
log "chain done"
