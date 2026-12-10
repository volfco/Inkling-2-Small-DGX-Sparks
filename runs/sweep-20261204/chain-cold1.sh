#!/usr/bin/env bash
# 2026-12-09 cold1: cold startup anon (out-b121/COLD-ANON.md). Side image bench-adopt6m = production + 0141 diag patch
# (runs/cold-anon/patches): weight sizing (index + every shard header as JSON trees) counted in a page_allocator scratch
# arena unmapped after the count, instead of the process arena; TF_INKLING2_COLDANON_PROCESS_ARENA=1 restores the old
# allocator in the same image (control). coldanon RssAnon/VmSwap log lines at startup phases. Production env
# (LOAD_PREFETCH=3). exact.py, memfull.py + smaps.py + coldlog.py right after boot + warmup.
set -u
cd "$(dirname "$0")/../.."
D=runs/sweep-20261204; O=$D/out-b121; mkdir -p $O
OUT=$O/cold-1 PROMPTS="" XREPS=1 XTOKENS=16 SKIP_MULTI=1 IDLE_WAIT=${IDLE_WAIT:-21600} \
  POST_ARM="$D/memfull.py $D/smaps.py $D/coldlog.py" bash $D/run.sh cold1 > $O/cold-1.log 2>&1
echo "$(date -u +%FT%TZ) cold1 rc=$?"
