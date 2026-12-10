#!/usr/bin/env bash
# Build tensorfold-inkling2-small:bench-0109 (production's patches: the head's patches/, 0001-0089 + 0091 + 0100 + 0101
# + 0104 + 0107 + 0108, plus patches/0109 from this directory: TF_INKLING2_SHARED_UNLATCH, default off) on the head,
# without touching the recipe's patches/ (production's hash stays 73c475f03f24). Run ON THE HEAD from the recipe root
# while nothing is being measured (the build loads the CPUs and memory):
#   bash runs/sweep-20261204/build-0109.sh > runs/sweep-20261204/out-unlatch/build-0109.log 2>&1
set -euo pipefail
cd "$(dirname "$0")/../.."
SRC=${SRC:-$HOME/inkling2-bench-0109}
mkdir -p "$SRC"
rsync -a --delete --exclude=runs/ --exclude=.git/ --exclude=.claude/ ./ "$SRC/"
cp runs/sweep-20261204/patches/0109-*.patch "$SRC/patches/"
cd "$SRC"
ls patches | tail -7
export PATH="$HOME/.local/bin:$PATH"
IMAGE=tensorfold-inkling2-small:bench-0109 ./scripts/prepare.sh --image
docker image inspect -f 'built {{.Id}} patches {{index .Config.Labels "tf.patches"}}' tensorfold-inkling2-small:bench-0109
