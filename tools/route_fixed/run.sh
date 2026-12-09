#!/usr/bin/env bash
# Patch 0102 gate: tf_ink2_route_c4608 vs tf_ink2_route, byte-equal outputs and time a call (route_fixed.cpp).
# usage: run.sh TREE   (TREE: a TensorFold checkout with patches 0001-0089 + 0100-0102 applied; on a GPU host with nvcc;
#                       OUT=dir). ops.cu is built with its engine flags (zig/build/cuda_kernels.zig: glue).
set -euo pipefail
NEW=${1:?tree}; OUT=${OUT:-$(mktemp -d /tmp/route_fixed.XXXXXX)}; NVCC=${NVCC:-nvcc}; SM=${SM:-121}
TORCH=(-D__CUDA_NO_HALF_OPERATORS__ -D__CUDA_NO_HALF_CONVERSIONS__ -D__CUDA_NO_BFLOAT16_CONVERSIONS__ -D__CUDA_NO_HALF2_OPERATORS__ --expt-relaxed-constexpr -std=c++20)
GLUE=(-O3 --fmad=false --ftz=false --prec-div=true --prec-sqrt=true)
here=$(cd "$(dirname "$0")" && pwd)
"$NVCC" -fatbin "${TORCH[@]}" "${GLUE[@]}" -I"$NEW/zig/kernels/cuda" -gencode=arch=compute_$SM,code=sm_$SM -Xptxas -v \
  "$NEW/zig/kernels/cuda/inkling2/ops.cu" -o "$OUT/ops.fatbin" 2>&1 | grep -A1 -E "'tf_ink2_route(_c4608)?'" | grep -E "registers|spill" || true
g++ -O2 -std=c++17 -I/usr/local/cuda/include "$here/route_fixed.cpp" -L/usr/local/cuda/lib64 -L/usr/local/cuda/lib64/stubs -lcuda -o "$OUT/route_fixed"
"$OUT/route_fixed" "$OUT/ops.fatbin"
