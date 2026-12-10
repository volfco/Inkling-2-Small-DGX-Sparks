#!/usr/bin/env bash
# Build tensorfold-inkling2-small:bench-0105 (production's patches 0001-0091 + patches/0095-0096 + 0100-0105 from this directory; 0094 is already in production) on
# the head, without touching the recipe's patches/ (production's image hash stays 45fa2bc9dbb8). Run ON THE HEAD from the
# recipe root while nothing is being measured (the build loads the CPUs and memory):
#   bash runs/sweep-20261204/build-0105.sh > runs/sweep-20261204/out-fuse/build-0105.log 2>&1
set -euo pipefail
cd "$(dirname "$0")/../.."
SRC=${SRC:-$HOME/inkling2-bench-0105}
mkdir -p "$SRC"
rsync -a --delete --exclude=runs/ --exclude=.git/ --exclude=.claude/ ./ "$SRC/"
cp runs/sweep-20261204/patches/010[56]-*.patch runs/sweep-20261204/patches/011[0-5]-*.patch "$SRC/patches/"
cd "$SRC"
ls patches | tail -6
export PATH="$HOME/.local/bin:$PATH"
IMAGE=tensorfold-inkling2-small:bench-0105 ./scripts/prepare.sh --image
docker image inspect -f 'built {{.Id}} patches {{index .Config.Labels "tf.patches"}}' tensorfold-inkling2-small:bench-0105
