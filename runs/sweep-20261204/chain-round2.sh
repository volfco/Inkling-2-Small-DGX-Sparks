#!/usr/bin/env bash
# 2026-12-09 round 2 (continue.md next-round items 1, 2, 3a, 5). Images bench-n143/n150/n138 already exist on both
# nodes (built by chain-night.sh), so no rebuilds. Each arm waits for 60 s of idle (run.sh idle gate, up to
# IDLE_WAIT); arms with outside POSTs are flagged in <arm>/external.txt. Output: out-round2/.
#   setsid nohup bash runs/sweep-20261204/chain-round2.sh > runs/sweep-20261204/out-round2/chain.log 2>&1 < /dev/null &
set -u
cd "$(dirname "$0")/../.."
D=runs/sweep-20261204; O=$D/out-round2; mkdir -p $O
log() { echo "$(date -u +%FT%TZ) $*"; }
log "stage 0: waiting for other chains/run.sh"
while pgrep -f '^bash [r]uns/sweep-20261204/(chain-(night|qquick)\.sh|run\.sh)' >/dev/null; do sleep 60; done
dups=$(awk '!/^#/ && NF {print $1}' $D/arms.txt | sort | uniq -d); [[ -z "$dups" ]] || { log "duplicate arms: $dups"; exit 1; }

stage_ncold2() {
  OUT=$O/ncold2 ROUND_PROFILE=0 PROMPTS="code count" XREPS=3 XTOKENS=256 MSTREAMS=2,4 PREFILL_TOO=1 \
    IDLE_WAIT=${IDLE_WAIT:-21600} ARMS="ctln143c n143on2 ctln143d" \
    POST_ARM="$D/memfull.py $D/smaps.py $D/mem.py" bash $D/run.sh ncold2 > $O/ncold2.log 2>&1
}
stage_nbundle2() {
  OUT=$O/nbundle2 ROUND_PROFILE=0 PROMPTS="code count" XREPS=3 XTOKENS=256 MSTREAMS=2,4 \
    MPROMPTS="code count" MPROMPT_ARMS="ctln150c n150on3 ctln150d n150on4" PREFILL_TOO=1 SUSTAIN_DURATION=60 \
    IDLE_WAIT=${IDLE_WAIT:-21600} ARMS="ctln150c n150on3 ctln150d n150on4" \
    POST_ARM="$D/mem.py $D/sustain_arm.py" bash $D/run.sh nbundle2 > $O/nbundle2.log 2>&1
}
stage_n138v() {
  REQUIRE_SPLIT_EQUAL=1 MATCHED_REPLAY=1 BENCH_PROMPT_CACHE_GIB=3 \
    OUT=$O/n138v PROMPTS="" XREPS=1 XTOKENS=16 SKIP_MULTI=1 IDLE_WAIT=${IDLE_WAIT:-21600} \
    ARMS="n138vt" POST_ARM="$D/splitcheck.py $D/coldcheck.py $D/auditlog.py $D/fulllog.py" \
    bash $D/run.sh n138v > $O/n138v.log 2>&1
}
stage_n127() { bash runs/exl3-insitu-20261205/window-0127.sh > $O/window-0127.log 2>&1; }

for s in ncold2 nbundle2 n138v n127; do log "stage $s start"; stage_$s; log "stage $s done rc=$?"; done
echo "round2 done"
