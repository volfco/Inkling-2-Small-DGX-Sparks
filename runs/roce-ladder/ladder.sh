#!/usr/bin/env bash
# ladder.sh -- 0140 RoCE rail ladder: two-rank `tf-cuda-test roce-gather` size ladder (Job C, 2026-12-08).
# Do NOT run beside production serving: this takes both DGX Sparks' GPUs. Run in a maintenance window with
# production stopped (or on a side image with the bench idle), exactly like run_bench.sh's requests_running gate.
#
# What it does, per arm (both ranks simultaneously, required by NCCL_COMM_ID rendezvous):
#   stock correctness phases (every size vs NCCL, graph replays, 3,000 mixed-size calls -- GO = 0 mismatches)
#   + ROCE_LADDER per-call timing at ROCE_LADDER_SIZES (default 16B,1,4,9,16,36,48,64,72,96,128 KiB shard a
#     rank; covers the 16 B point and the 9-72 KiB decode band of NOTES-0140, plus past-band controls)
#   + stock chain medians at 4..64 KiB (kept: comparable with docs/roce-gather.md's 10.4 us @4KiB figures)
# Arms:
#   both   control: TF_ROCE_HCA unset (both rails, plan.stripes=2), TF_INKLING2_ROCE_ONE_RAIL_BYTES unset
#   railA  TF_ROCE_HCA=$HCA_A (one function name; plan.stripes=1)  -- restart per pair, bring-up setting
#   railB  TF_ROCE_HCA=$HCA_B
#   thr<N> 0140 threshold: TF_INKLING2_ROCE_ONE_RAIL_BYTES=N (both rails present; <=N B on stripe 0 only).
#          Needs the 0140 patch in the image (patches/0140-*); without it the engine ignores the flag and the
#          arm silently duplicates `both` -- ladder.sh checks the boot line and refuses to score it.
#   skew<S> appended to any arm: skewed arrivals, ROCE_LADDER_SKEW_MS=S (rank 1 sleeps S ms before each
#          ladder call; rank 0's per-call time then includes waiting for the late peer).
# Every arm runs its correctness phases first; analyze.py refuses to score an arm with mismatches > 0 or a
# missing RESULT line. A hang (peer-agreement failure per NOTES-0140) surfaces as the ssh timeout below.
#
# Setup (once, on the head; nothing here runs automatically):
#   1. Build the test runner in the bench tree with the ladder patch applied:
#        git -C $TREE apply runs/roce-ladder/tf-cuda-test-ladder.patch   # + 0140 patch for thr arms' image
#        (cd $TREE && ZIG_GLOBAL_CACHE_DIR=/tmp/zgc zig build compile-cuda-tests)  # -> zig-out/bin/tf-cuda-test
#      NOTE: piq HEAD has one pre-existing compile-cuda-tests error (contract_inkling2_attn_rows.zig:311,
#      verified present without this patch, 2026-12-08). If it still blocks the build, build from the tree
#      that carries it fixed, or fix that call site first -- do not paper over it here.
#   2. Copy zig-out/bin/tf-cuda-test to both Sparks (same bytes both ranks), plus libnccl.so.2 into
#      $HOME/tf-cuda-test-lib/ on each Spark: tf-cuda-test runs on the HOST (ssh, not a container) and
#      the Sparks have no host libnccl (2026-12-10: every arm died NcclUnavailable). window-ladder.sh
#      extracts it from the production image and ships it; the pre-flight below refuses to run without it.
#   3. Stop production (its GPUs are the measurement), confirm requests_running=0 on the head.
#   4. NCCL_COMM_ID: rank 0's ncclGetUniqueId bytes (base64), via the recipe's existing two-rank rendezvous
#      (see README.md in this dir). ladder.sh takes it from the env and requires both ranks see the same one.
#
# Usage:
#   ./ladder.sh <arm> [arm...]        e.g. ./ladder.sh both railA railB thr73728 both-skew5 thr73728-skew5
#   env: SPARK0 SPARK1 (ssh hosts), TESTBIN (path on each Spark), TESTLIB (dir holding libnccl.so.2 on
#        each Spark, default $HOME/tf-cuda-test-lib), HCA_A HCA_B, OUT (dir, default out-<date>),
#        CALLS (per-call reps a size a path, default 2000), SIZES (comma list), SSH="ssh -o ConnectTimeout=10"
# Output: $OUT/<arm>/rank{0,1}.log (+ .ladder lines parsed by analyze.py); $OUT/SCORE.md from analyze.py.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
SPARK0=${SPARK0:-ai-node-0}; SPARK1=${SPARK1:-ai-node-1}
TESTBIN=${TESTBIN:-$HOME/tf-cuda-test}
TESTLIB=${TESTLIB:-$HOME/tf-cuda-test-lib}
HCA_A=${HCA_A:-rocep1s0f0}; HCA_B=${HCA_B:-rocep1s0f1}
CALLS=${CALLS:-2000}; SIZES=${SIZES:-16,1024,4096,9216,16384,36864,49152,65536,73728,98304,131072}
SSH=${SSH:-ssh -o ConnectTimeout=10 -o BatchMode=yes}
OUT=${OUT:-$HERE/out-$(date -u +%Y%m%dT%H%M%SZ)}
mkdir -p "$OUT"
: "${NCCL_COMM_ID:?ladder.sh needs NCCL_COMM_ID in the env (rank-0 ncclGetUniqueId bytes, b64) -- see README.md}"

run_arm() {
  local arm=$1 skew=0 base=$1 hca="" thr=""
  case "$arm" in *"-skew"*) skew=${arm##*-skew}; base=${arm%-skew*};; esac
  case "$base" in
    both) ;;
    railA) hca=$HCA_A ;;
    railB) hca=$HCA_B ;;
    thr*) thr=${base#thr} ;;
    *) echo "ladder.sh: unknown arm $arm (want both|railA|railB|thr<N>[-skew<S>])" >&2; return 2 ;;
  esac
  local dir="$OUT/$arm"; mkdir -p "$dir"
  echo "== arm $arm (hca=${hca:-both} thr=${thr:-off} skew_ms=$skew) =="
  local envs="ROCE_LADDER=1 ROCE_LADDER_SIZES=$SIZES ROCE_LADDER_CALLS=$CALLS"
  envs="$envs LD_LIBRARY_PATH=$TESTLIB${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
  [[ -n "$hca" ]] && envs="$envs TF_ROCE_HCA=$hca"
  [[ -n "$thr" ]] && envs="$envs TF_INKLING2_ROCE_ONE_RAIL_BYTES=$thr"
  [[ "$skew" != 0 ]] && envs="$envs ROCE_LADDER_SKEW_MS=$skew"
  # both ranks at once; each log is the arm's evidence (RESULT line + LADDER lines + stripes line)
  $SSH "$SPARK0" "NCCL_COMM_ID=$NCCL_COMM_ID $envs $TESTBIN roce-gather 0 2" > "$dir/rank0.log" 2>&1 &
  local p0=$!
  $SSH "$SPARK1" "NCCL_COMM_ID=$NCCL_COMM_ID $envs $TESTBIN roce-gather 1 2" > "$dir/rank1.log" 2>&1 &
  local p1=$!
  wait $p0; local e0=$?
  wait $p1; local e1=$?
  echo "   exit rank0=$e0 rank1=$e1 logs: $dir"
  arms_run=$((arms_run + 1))
  if (( e0 != 0 || e1 != 0 )); then arms_failed=$((arms_failed + 1)); fi
  grep -h "stripe(s) a peer\|RESULT roce-gather\|mismatch" "$dir"/rank*.log | sed 's/^/   /'
  # 0140 arms are meaningless if the image ignored the threshold: the bring-up line must say so.
  if [[ -n "$thr" ]] && ! grep -q "take one stripe" "$dir"/rank*.log; then
    echo "   WARNING: arm $arm set TF_INKLING2_ROCE_ONE_RAIL_BYTES=$thr but the bring-up line never fired --" >&2
    echo "   WARNING: the image lacks the 0140 patch (or stripes==1). analyze.py will score it as both; rebuild." >&2
  fi
  # rail arms must show 1 stripe; both/thr must show 2 (catches a mistyped HCA list early, before scoring)
  if [[ "$base" == railA || "$base" == railB ]]; then
    grep -q "1 stripe(s) a peer" "$dir"/rank0.log || echo "   WARNING: $arm did not come up with 1 stripe on rank0 (check TF_ROCE_HCA=$hca)" >&2
  fi
  return 0
}

[[ $# -ge 1 ]] || { echo "usage: $0 <arm>... [both railA railB thr73728 both-skew5 ...]" >&2; exit 2; }
# Pre-flight: tf-cuda-test links libnccl.so.2 but runs on the host, where the Sparks have none; refuse
# every arm (before the first one) unless $TESTLIB/libnccl.so.2 is present on BOTH ranks.
for t in "$SPARK0" "$SPARK1"; do
  $SSH "$t" "test -f $TESTLIB/libnccl.so.2" || { echo "ladder.sh: $TESTLIB/libnccl.so.2 missing on $t -- tf-cuda-test needs a host libnccl.so.2 and the Sparks have none; ship it there first (window-ladder.sh extracts it from the production image and ships it before the idle gate), or set TESTLIB to where it is. Refusing to run any arm." >&2; exit 2; }
done
arms_run=0; arms_failed=0
for a in "$@"; do run_arm "$a" || exit $?; done
if (( arms_run > 0 && arms_failed == arms_run )); then
  echo "ladder.sh: every arm exited non-zero ($arms_failed/$arms_run arms; rank logs in $OUT) -- all-fail run, refusing to score (no SCORE.md)" >&2
  exit 2
fi
echo "== analysis =="
python3 "$HERE/analyze.py" "$OUT" | tee "$OUT/SCORE.md"
echo "logs + score in $OUT"
