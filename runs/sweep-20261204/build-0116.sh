#!/usr/bin/env bash
# Build tensorfold-inkling2-small:bench-0116 (production's patches: the head's patches/, 0001-0089 + 0091 + 0100 + 0101
# + 0104 + 0107 + 0108, plus patches/0109 and patches/0116 from this directory: TF_INKLING2_SHARED_UNLATCH and the cap
# it stacks on, TF_INKLING2_SHARED_DEPTH + TF_INKLING2_SHARED_DEPTH_P1, both default off) on the head, without touching
# the recipe's patches/ (production's hash stays 73c475f03f24). 0116's context is 0109's, so both patches go in.
# Run ON THE HEAD from the recipe root while nothing is being measured (the build loads the CPUs and memory):
#   mkdir -p runs/sweep-20261204/out-sdepth
#   bash runs/sweep-20261204/build-0116.sh > runs/sweep-20261204/out-sdepth/build-0116.log 2>&1
set -euo pipefail
cd "$(dirname "$0")/../.."
SRC=${SRC:-$HOME/inkling2-bench-0116}
mkdir -p "$SRC"
rsync -a --delete --exclude=runs/ --exclude=.git/ --exclude=.claude/ ./ "$SRC/"
cp runs/sweep-20261204/patches/0109-*.patch runs/sweep-20261204/patches/0116-*.patch "$SRC/patches/"
cd "$SRC"
ls patches | tail -8
export PATH="$HOME/.local/bin:$PATH"
IMAGE=tensorfold-inkling2-small:bench-0116 ./scripts/prepare.sh --image
docker image inspect -f 'built {{.Id}} patches {{index .Config.Labels "tf.patches"}}' tensorfold-inkling2-small:bench-0116
