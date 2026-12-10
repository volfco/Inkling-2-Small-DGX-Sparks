#!/usr/bin/env bash
# 2026-12-09 night chain stage 4: offline 0127 replay (README-0127.md) on the head. Needs the GPU with
# production stopped: wait for production idle (requests_running 0 for 60 s, API key from .env like run.sh),
# stop production (./stop.sh), build a TensorFold tree at $HOME/inkling2-bench-n127 carrying the 0127 kernels
# (TF_REF fetch like scripts/prepare.sh's image build, repo patches applied in glob order, then only the
# 0127 patch's CUDA files -- its environment.zig hunks no longer apply on the production base, and the
# offline replay needs only exl3_experts.cu/.cuh), build the fatbins + dec_insitu per README-0127.md, run
# the default cells (routes prod,ldg,swz2, byte-checked) plus the INTERLEAVE=1 arm into out-n127/, and
# ALWAYS restart production afterwards (PREPARE=0 ./start.sh restart, /health verified), via trap, even
# when the build or the replay failed. Called by runs/sweep-20261204/chain-night.sh; run by hand from the
# recipe root on the head:  bash runs/exl3-insitu-20261205/window-0127.sh
set -u
cd "$(dirname "$0")/../.."
W=runs/exl3-insitu-20261205; OUT=$W/out-n127; mkdir -p "$OUT"
TREE=$HOME/inkling2-bench-n127
log() { echo "$(date -u +%FT%TZ) $*"; }

envval() { sed -n "s/^$1=//p" .env | tail -1; }
PORT=${PORT:-$(envval PORT)}; PORT=${PORT:-8888}
API_URL="http://127.0.0.1:$PORT"
API_KEY="${API_KEY:-$(envval TENSORFOLD_API_KEY)}"
AUTH=(); [[ -z "$API_KEY" ]] || AUTH=(-H "Authorization: Bearer $API_KEY")
running() { curl -s -m 10 "${AUTH[@]}" "$API_URL/metrics" | awk '/^tensorfold:requests_running[ {]/ {s += $NF} END {print s + 0}'; }
healthy() { curl -sf -m 5 "$API_URL/health" > /dev/null; }

# Production restart: armed once production is stopped, fired on any exit path (and at the end explicitly).
STOPPED=0; RESTORED=0
restart_prod() {
  (( STOPPED && ! RESTORED )) || return 0; RESTORED=1
  log "restarting production (PREPARE=0 ./start.sh restart)"
  PREPARE=0 ./start.sh restart > "$OUT/restart.log" 2>&1; local rc=$?
  local tries=120; (( rc == 0 )) || tries=12
  for _ in $(seq "$tries"); do healthy && break; sleep 5; done
  if healthy; then log "production restored: /health 200 ($(curl -s -o /dev/null -w '%{http_code}' -m 5 "$API_URL/health"))"
  else log "PRODUCTION DOWN: /health never came back (start.sh rc=$rc; see $OUT/restart.log) -- run ./start.sh restart by hand"; return 1; fi
}
trap restart_prod EXIT
trap 'exit 130' INT TERM HUP

fail() { log "window-0127 FAILED at: $* (production restart follows)"; exit 1; }

# 3. Tree carrying the 0127 kernels at $HOME/inkling2-bench-n127 (prepare.sh's fetch, host-side).
TF_REPO=${TF_REPO:-$(sed -n 's/^TF_REPO="${TF_REPO:-\([^}]*\)}".*/\1/p' scripts/config.sh | head -1)}
TF_REF=${TF_REF:-$(sed -n 's/^TF_REF="${TF_REF:-\([^}]*\)}".*/\1/p' scripts/config.sh | head -1)}
[[ -n "$TF_REPO" && -n "$TF_REF" ]] || fail "TF_REPO/TF_REF not read from scripts/config.sh"
log "fetching $TF_REPO @ $TF_REF into $TREE"
rm -rf "$TREE"; mkdir -p "$TREE"
( cd "$TREE" && git init -q && git remote add origin "$TF_REPO" && git fetch -q --depth 1 origin "$TF_REF" && git checkout -q --detach FETCH_HEAD ) > "$OUT/tree.log" 2>&1 \
  || fail "git fetch of TensorFold (see $OUT/tree.log)"
[[ "$(git -C "$TREE" rev-parse HEAD)" == "$(git -C "$TREE" rev-parse --verify -q "${TF_REF}^{commit}" 2>/dev/null)" ]] || fail "tree HEAD is not TF_REF"
for p in patches/*.patch; do git -C "$TREE" apply "$PWD/$p" >> "$OUT/tree.log" 2>&1 || fail "production patch $p (see $OUT/tree.log)"; done
P127="$PWD/$(ls runs/impl-20261206/patches/0127-*.patch)"
git -C "$TREE" apply --include='zig/kernels/cuda/exl3_experts.cu' --include='zig/kernels/cuda/exl3_grouped_dec.cuh' "$P127" >> "$OUT/tree.log" 2>&1 \
  || fail "0127 CUDA files from $P127 (see $OUT/tree.log)"
grep -q '1t_ldg' "$TREE/zig/kernels/cuda/exl3_experts.cu" && grep -q '1z' "$TREE/zig/kernels/cuda/exl3_experts.cu" \
  || fail "0127 kernel symbols not in $TREE/zig/kernels/cuda/exl3_experts.cu after apply"
log "tree ready: production patches + 0127 CUDA files applied (symbols 1t_ldg/1z present)"

# 4. Build per README-0127.md (host nvcc/g++ on the head), then the symbol check.
NVCC=${NVCC:-/usr/local/cuda/bin/nvcc}
command -v "$NVCC" >/dev/null || fail "no nvcc at $NVCC (set NVCC=...)"
GEN="-gencode=arch=compute_121,code=sm_121"
"$NVCC" -fatbin -O3 --expt-relaxed-constexpr -I"$TREE/zig/kernels/cuda" $GEN "$TREE/zig/kernels/cuda/exl3_experts.cu" -o "$W/exl3_experts.fatbin" > "$OUT/build.log" 2>&1 \
  || fail "nvcc exl3_experts.cu (see $OUT/build.log)"
"$NVCC" -fatbin -O3 $GEN "$W/aux.cu" -o "$W/aux.fatbin" >> "$OUT/build.log" 2>&1 || fail "nvcc aux.cu (see $OUT/build.log)"
g++ -O2 -std=c++17 -I/usr/local/cuda/include "$W/dec_insitu.cpp" -L/usr/local/cuda/lib64 -lcuda -o "$W/dec_insitu" >> "$OUT/build.log" 2>&1 \
  || fail "g++ dec_insitu.cpp (see $OUT/build.log)"
CUOBJDUMP=${CUOBJDUMP:-$(command -v cuobjdump || echo /usr/local/cuda/bin/cuobjdump)}
"$CUOBJDUMP" -symbols "$W/exl3_experts.fatbin" 2>/dev/null | grep -E '_ldg|_1z' > "$OUT/symbols.txt" || true
nsym=$(wc -l < "$OUT/symbols.txt")
log "fatbin symbols matching _ldg|_1z: $nsym (expect 8; $OUT/symbols.txt)"
(( nsym >= 8 )) || fail "0127 symbols missing from the fatbin (only $nsym)"

# 1. Wait for production idle: requests_running 0 for 60 s (run.sh's idle_gate).
quiet=0; waited=0
while (( quiet < 60 )); do
  if healthy && [[ "$(running)" == 0 ]]; then quiet=$((quiet + 5)); else quiet=0; fi
  (( waited >= ${IDLE_WAIT:-21600} )) && { log "production never idle for 60 s in ${IDLE_WAIT:-21600} s: not stopping it"; exit 3; }
  sleep 5; waited=$((waited + 5))
done
log "production idle (requests_running 0 for 60 s)"

# 2. Stop production (rank 0 + every worker). From here the EXIT trap restarts it whatever happens.
STOPPED=1
./stop.sh > "$OUT/stop.log" 2>&1; src=$?
log "stop.sh rc=$src (see $OUT/stop.log)"
if healthy; then log "production still healthy after stop.sh: not running the replay on a busy GPU"; exit 1; fi

# 5. Replay: default cells (x1/x4 brackets, LAYERS=40, CHECK on, routes prod,ldg,swz2) + interleaved arm.
# The prod route is the _1t (DEC_SWAP=1) spelling; if the fatbin lacks it dec_insitu exits 2 (see README).
rc=0
( cd "$W" && LAYERS=40 ./dec_insitu exl3_experts.fatbin aux.fatbin ) > "$OUT/run.log" 2>&1; rrc=$?
log "dec_insitu rc=$rrc (see $OUT/run.log)"; (( rrc == 0 )) || rc=$rrc
if grep -q 'ABSENT' "$OUT/run.log"; then log "WARNING: a route reported ABSENT in $OUT/run.log (fatbin lacks the 0127 routes?)"; grep 'ABSENT' "$OUT/run.log"; [[ $rc == 0 ]] && rc=4; fi
( cd "$W" && INTERLEAVE=1 LAYERS=40 ./dec_insitu exl3_experts.fatbin aux.fatbin ) > "$OUT/run-interleave.log" 2>&1; irc=$?
log "dec_insitu INTERLEAVE=1 rc=$irc (see $OUT/run-interleave.log)"; if (( irc != 0 && rc == 0 )); then rc=$irc; fi

restart_prod; rrc2=$?
log "window-0127 done rc=$rc restart_rc=$rrc2"
(( rc == 0 && rrc2 == 0 )) && exit 0
exit 1
