#!/usr/bin/env bash
# 2026-12-08 b121d: 0121 memory root cause on bench-adopt5d (0121 + loaddiag: mallinfo2/RssAnon at load, malloc_info,
# TF_INKLING2_LOADDIAG_TRIM=1 malloc_trim(0) after load, TF_INKLING2_LOADDIAG_PAGES=1 reader scratch from page_allocator).
# memfull.py + smaps.py right after boot + warmup.
set -u
cd "$(dirname "$0")/../.."
D=runs/sweep-20261204; O=$D/out-b121; mkdir -p $O
OUT=$O/diag-1 PROMPTS="" XREPS=1 XTOKENS=16 SKIP_MULTI=1 IDLE_WAIT=${IDLE_WAIT:-21600} \
  POST_ARM="$D/memfull.py $D/smaps.py" bash $D/run.sh b121d > $O/diag-1.log 2>&1
echo "$(date -u +%FT%TZ) b121d rc=$?"
