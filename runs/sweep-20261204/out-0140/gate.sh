#!/usr/bin/env bash
# Compile gate for the 01XX patch batch — Zig only (there is no nvcc here, so .cu edits are NOT checked).
#
# Usage:  gate.sh [tree-dir]
#   With no argument: builds a fresh tree (base + 96 series + all runs/impl-20261206/patches/*.patch in
#   numeric order) and gates that. With an argument: gates the tree you name (must already be prepared).
#
# Why it is a DELTA check, not a pass/fail bit: production's own tree (base + 96 patches, none of ours) does
# not pass this gate. Measured 2026-12-07:
#     zig/src/families/inkling2/forward_test.zig:45:25: error: no field named 'gate' in union 'pack_weights.LayerExperts'
#     zig/src/families/inkling2/kernels_test.zig:63:30: error: missing struct field: attn_prompt4_fp8
#     zig/src/families/inkling2/kernels_test.zig:191:28: error: missing struct field: attn_prompt4_fp8
# (from production patches 0073 and 0053/0071/0076 — host test fixtures, not our code.)
# So the verdict is: the error set must equal BASELINE below. Anything else is ours to fix.
#
# Caveat that matters: `zig build test-inkling2-host` is too narrow (family package only — it passes even with a
# bogus registry enum planted). `zig build compile-inkling2-native-host` is not a gate either (6 s, exit 0, same
# planted fault). Only test-inkling2-cuda-host type-checks the files our patches touch.

set -uo pipefail

ZIG=${ZIG:-/tmp/zig-0.17.0/zig}
CACHE=${ZIG_GLOBAL_CACHE_DIR:-/tmp/zgc}
REPO=${REPO:-/home/colum/Workspace/Spark-Models/Inkling-2-Small-DGX-Sparks}
P="$REPO/runs/impl-20261206/patches"
BASE=29b5f9385c290b21da5721c8f6c5a63cea4085b6

BASELINE=$(cat <<'EOF'
zig/src/families/inkling2/forward_test.zig:45:25: error: no field named 'gate' in union 'pack_weights.LayerExperts'
zig/src/families/inkling2/kernels_test.zig:191:28: error: missing struct field: attn_prompt4_fp8
zig/src/families/inkling2/kernels_test.zig:63:30: error: missing struct field: attn_prompt4_fp8
EOF
)

[[ -x "$ZIG" ]] || { echo "gate: no zig at $ZIG (set ZIG=...)" >&2; exit 2; }

if [[ $# -ge 1 ]]; then
  TREE=$1
  echo "gate: using prepared tree $TREE"
else
  TREE=$(mktemp -d /tmp/tf-gate.XXXXXX)
  echo "gate: building $TREE"
  git clone --quiet --shared "${TF_SRC:-/home/colum/Workspace/Spark-Models/TensorFold}" "$TREE" || exit 2
  git -C "$TREE" checkout --quiet "$BASE" || exit 2
  for p in "$REPO"/patches/*.patch; do
    git -C "$TREE" apply "$p" || { echo "gate: production series failed at $p" >&2; exit 2; }
  done
  # numeric order, not glob order
  SKIPPED=""
  for f in $(ls "$P"/*.patch 2>/dev/null | sed -E 's|.*/([0-9]{4})-.*|\1 &|' | sort | cut -d' ' -f2); do
    n=$(basename "$f" | cut -c1-4)
    if git -C "$TREE" apply --check "$f" 2>/dev/null; then
      git -C "$TREE" apply "$f" && echo "  applied $n"
    else
      echo "  SKIPPED $n (does not apply in numeric position)" >&2
      SKIPPED="$SKIPPED $n"
    fi
  done
fi

cd "$TREE" || exit 2
ACTUAL=$("$ZIG" build test-inkling2-cuda-host 2>&1 | grep -E "^zig/.*error:" | sort)
STATUS=$?

echo
echo "=== gate errors present ==="
printf '%s\n' "$ACTUAL" | sed '/^$/d'
echo
echo "=== verdict (delta vs production baseline) ==="
NEW=$(comm -23 <(printf '%s\n' "$ACTUAL" | sed '/^$/d') <(printf '%s\n' "$BASELINE" | sed '/^$/d'))
GONE=$(comm -13 <(printf '%s\n' "$ACTUAL" | sed '/^$/d') <(printf '%s\n' "$BASELINE" | sed '/^$/d'))
# A skipped patch means the chain is NOT fully exercised, so the verdict must not be PASS —
# fewer patches applied can hide errors. INCOMPLETE is its own outcome on purpose.
if [[ -n "$NEW" ]]; then
  echo "FAIL: errors not in the baseline — these are ours to fix:"
  printf '%s\n' "$NEW"
  [[ -n "${SKIPPED:-}" ]] && echo "  (chain incomplete too; skipped:${SKIPPED})"
  exit 1
elif [[ -n "${SKIPPED:-}" ]]; then
  echo "INCOMPLETE: no new errors, but these patches did not apply in numeric position:${SKIPPED}"
  echo "  Re-serialize them (see ASSEMBLY.md), then re-run. A partial chain cannot prove the batch."
  exit 3
fi
# Second gate (added 2026-12-07): the image's own Zig target. test-inkling2-cuda-host missed 0135's `continue` inside an
# `inline for` (comptime control flow in a runtime block), which only the native exe's analysis reaches; it broke the
# first bench-0140 image build. ~1-2 min warm; no nvcc needed (fatbins are a separate step).
if ! "$ZIG" build native -Doptimize=fast > "$TREE/native-gate.log" 2>&1; then
  echo "FAIL: zig build native (the image's Zig target) does not compile:"
  grep -E "error" "$TREE/native-gate.log" | head -20
  exit 1
fi
echo "PASS: the batch adds no compile error beyond the 3 pre-existing ones, all patches applied, and the native exe builds."
exit 0
