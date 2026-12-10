#!/usr/bin/env bash
# Build tensorfold-inkling2-small:bench-0119-0121 (production's patches: the head's patches/, 0001-0089 + 0091 + 0100 +
# 0101 + 0104 + 0107 + 0108 + 0109, plus patches/0119 and patches/0121 from this directory) on the head, without touching
# the recipe's patches/ (production's hash stays 73a669ad5676). Every flag below is opt-in and defaults off, so one image
# measures every arm on the same side image (no rebuild between them):
#   (no flag)                          -> production's paths: tf_exl3_grouped_dec_1{,_si,t,_t_si}, no load read-ahead
#   EXL3_DEC_W8=1                      -> gate/up on tf_exl3_grouped_dec_w8_1_si (8 warps, sk=1), 0-ULP vs g_sk=2
#   EXL3_DEC_DN=1                      -> down on tf_exl3_grouped_dec_dn_1t for every row including r=1, 0-ULP
#   EXL3_DEC_W8=1 EXL3_DEC_DN=1        -> both
#   LOAD_PREFETCH=2..4                 -> boot only: layer read-ahead readers (TF_LOAD_PREFETCH wins when set)
# nvcc 13.0.48, sm_121, cuobjdump: dec_w8_1_si 70 regs, dec_w8_1_si_4cta 64, dec_dn_1t 65; all STACK:0, SHARED:17472,
# STL/LDL 0/0, 22.1-24.4 KB SASS against production's dec_* 95.6-102.4 KB / 80 regs. The 45 pre-existing functions of
# exl3_experts.cubin are byte-identical in SASS. 0119's 4-CTA/SM variant is picked only where it removes a tail wave
# (rows <= 2, width > 512, TP=4 width=640 and TP=2 width=1152 r=2), so TP=2 width=1152 r=1 stays on the 70-register one.
# 0120 (TF_INKLING2_ROCE_FUSE_CM / _CM_MR) is NOT here: it needs PR27's 4-slot RoCE control plane and
# TF_INKLING2_MIX_CL_V2, so it is not a self-contained cherry-pick (see decisions.md).
# Run ON THE HEAD from the recipe root while nothing is being measured (the build loads the CPUs and memory):
#   mkdir -p runs/sweep-20261204/out-0119
#   bash runs/sweep-20261204/build-0119-0121.sh > runs/sweep-20261204/out-0119/build-0119-0121.log 2>&1
#   bash runs/sweep-20261204/build-0119-0121.sh --ship   # after the build: load it on the active worker(s), no rebuild
set -euo pipefail
cd "$(dirname "$0")/../.."
SIDE_IMAGE=tensorfold-inkling2-small:bench-0119-0121
if [[ "${1:-}" == --ship ]]; then
  IMAGE=$SIDE_IMAGE
  export IMAGE
  source ./scripts/config.sh
  source ./scripts/tp4.sh
  docker image inspect "$IMAGE" > /dev/null 2>&1 || { echo "$IMAGE is not built: run this script without --ship first" >&2; exit 1; }
  tp4_ship_image
  for i in $(worker_ids); do echo "rank $i ($(whost "$i")): $(tp4_image_ident "$i" "$IMAGE")"; done
  exit 0
fi
SRC=${SRC:-$HOME/inkling2-bench-0119-0121}
mkdir -p "$SRC"
rsync -a --delete --exclude=runs/ --exclude=.git/ --exclude=.claude/ ./ "$SRC/"
cp runs/sweep-20261204/patches/0119-*.patch runs/sweep-20261204/patches/0121-*.patch "$SRC/patches/"
cd "$SRC"
ls patches | tail -4
export PATH="$HOME/.local/bin:$PATH"
IMAGE=$SIDE_IMAGE ./scripts/prepare.sh --image
docker image inspect -f 'built {{.Id}} patches {{index .Config.Labels "tf.patches"}}' "$SIDE_IMAGE"
