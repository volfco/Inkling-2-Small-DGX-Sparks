#!/usr/bin/env bash
# Build tensorfold-inkling2-small:bench-0096 (production's patches 0001-0091 + patches/0094-0096 from this directory) on
# the head, without touching the recipe's patches/ (production's image hash stays 2fdb19dd8208). Run ON THE HEAD from the
# recipe root while nothing is being measured (the build loads the CPUs and memory):
#   bash runs/sweep-20261204/build-0096.sh > runs/sweep-20261204/out-pace/build-0096.log 2>&1
set -euo pipefail
cd "$(dirname "$0")/../.."
SRC=${SRC:-$HOME/inkling2-bench-0096}
mkdir -p "$SRC"
rsync -a --delete --exclude=runs/ --exclude=.git/ --exclude=.claude/ ./ "$SRC/"
cp runs/sweep-20261204/patches/010[456]-*.patch "$SRC/patches/"
cd "$SRC"
ls patches | tail -6
export PATH="$HOME/.local/bin:$PATH"
IMAGE=tensorfold-inkling2-small:bench-0096 ./scripts/prepare.sh --image
docker image inspect -f 'built {{.Id}} patches {{index .Config.Labels "tf.patches"}}' tensorfold-inkling2-small:bench-0096
