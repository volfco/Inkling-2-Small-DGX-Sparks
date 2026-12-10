#!/usr/bin/env bash
# Build tensorfold-inkling2-small:bench-0117-0118 (production's patches: the head's patches/, 0001-0089 + 0091 + 0100 +
# 0101 + 0104 + 0107 + 0108, plus patches/0117 and patches/0118 from this directory) on the head, without touching the
# recipe's patches/ (production's hash stays 73c475f03f24). Both are opt-in behind flags that default off, so one image
# measures three arms on the same side image (no rebuild between them):
#   DEC_FAST=0                -> 0117 alone: tf_ink2_mix_cl_c4608 at 53 registers against production's 93
#   DEC_FAST=1                -> 0117 + 0118: EXL3 decode on tf_exl3_grouped_dec_1_k4/_k6/_k8 (ldg k tiles)
#   DEC_FAST=1 DEC_SWZ=2      -> the same with the column block on x and zz on y
# 0117 was measured to need no q8 part: nvcc 13.0's ptxas already lowers tf_ink2_q8_tc_set's a.x[m] to LDC + SEL
# (0 STL / 0 LDL at sm_120, sm_121 and sm_121a, the same as tf_ink2_q8_tc_set_m2 and tf_ink2_q8dot_set), so the patch
# only touches tf_ink2_mix_cl_c4608, whose 93 -> 53 registers lift it from 1 to 2 CTAs an SM. The spills that do exist in
# ops.cu are tf_ink2_mix's (88 STL / 44 LDL) and tf_ink2_mix_rows_pre{,_c}'s (38/48) and come from the out-of-line
# device calls' ABI frames, not from the by-value MixArgs: static indices do not move them.
# Run ON THE HEAD from the recipe root while nothing is being measured (the build loads the CPUs and memory):
#   mkdir -p runs/sweep-20261204/out-0117
#   bash runs/sweep-20261204/build-0117-0118.sh > runs/sweep-20261204/out-0117/build-0117-0118.log 2>&1
set -euo pipefail
cd "$(dirname "$0")/../.."
SRC=${SRC:-$HOME/inkling2-bench-0117-0118}
mkdir -p "$SRC"
rsync -a --delete --exclude=runs/ --exclude=.git/ --exclude=.claude/ ./ "$SRC/"
cp runs/sweep-20261204/patches/0117-*.patch runs/sweep-20261204/patches/0118-*.patch "$SRC/patches/"
cd "$SRC"
ls patches | tail -4
export PATH="$HOME/.local/bin:$PATH"
IMAGE=tensorfold-inkling2-small:bench-0117-0118 ./scripts/prepare.sh --image
docker image inspect -f 'built {{.Id}} patches {{index .Config.Labels "tf.patches"}}' tensorfold-inkling2-small:bench-0117-0118
