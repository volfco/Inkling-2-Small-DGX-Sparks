#!/usr/bin/env bash
# Build tensorfold-inkling2-small:bench-0092 (production's patches 0001-0091 + patches/0092) on the head, without
# touching the recipe's patches/ (production's image hash stays 2fdb19dd8208). Run ON THE HEAD from the recipe root
# while nothing is being measured (the build loads the CPUs and memory):
#   bash runs/sweep-20261204/build-0092.sh > runs/sweep-20261204/out/build-0092.log 2>&1
set -euo pipefail
cd "$(dirname "$0")/../.."
SRC=${SRC:-$HOME/inkling2-bench-0092}
mkdir -p "$SRC"
rsync -a --delete --exclude=runs/ --exclude=.git/ ./ "$SRC/"
cp runs/sweep-20261204/patches/0102-*.patch "$SRC/patches/"
cd "$SRC"
export PATH="$HOME/.local/bin:$PATH"
IMAGE=tensorfold-inkling2-small:bench-0092 ./scripts/prepare.sh --image
docker image inspect -f 'built {{.Id}} patches {{index .Config.Labels "tf.patches"}}' tensorfold-inkling2-small:bench-0092
