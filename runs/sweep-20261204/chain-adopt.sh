#!/usr/bin/env bash
# 2026-12-04 adoption check, run ON THE HEAD from the recipe root (each step idle-gates and restores production
# itself). Short by design, since trajectories diverge early: flags off / all three on / flags off; x1 only, 3 reps of
# 128 tokens on prose, code and count; exact.py for bits. Then the nsys profile with production's flags on.
set -u
cd "$(dirname "$0")/../.."
D=runs/sweep-20261204
mkdir -p "$D/out-adopt" "$D/profile/out-flagson"
OUT=$D/out-adopt PROMPTS="code count" XREPS=3 XTOKENS=128 SKIP_MULTI=1 ARMS="ctla1 all3 ctla2" \
  bash $D/run.sh adopt > "$D/out-adopt/run-adopt.log" 2>&1
OUT=$D/profile/out-flagson bash $D/profile/capture.sh > "$D/profile/out-flagson/run.log" 2>&1
echo "$(date -u +%FT%TZ) chain done" >> "$D/out-adopt/run-adopt.log"
