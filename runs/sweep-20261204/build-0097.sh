#!/usr/bin/env bash
# Build tensorfold-inkling2-small:bench-0097 (production's patches 0001-0091 + patches/0095-0097 from this directory; 0094 is already in production) on
# the head, without touching the recipe's patches/ (production's image hash stays 45fa2bc9dbb8). Run ON THE HEAD from the
# recipe root while nothing is being measured (the build loads the CPUs and memory):
#   bash runs/sweep-20261204/build-0097.sh > runs/sweep-20261204/out-wait/build-0097.log 2>&1
set -euo pipefail
cd "$(dirname "$0")/../.."
SRC=${SRC:-$HOME/inkling2-bench-0097}
mkdir -p "$SRC"
rsync -a --delete --exclude=runs/ --exclude=.git/ --exclude=.claude/ ./ "$SRC/"
cp runs/sweep-20261204/patches/010[567]-*.patch "$SRC/patches/"
cd "$SRC"
ls patches | tail -6
export PATH="$HOME/.local/bin:$PATH"
IMAGE=tensorfold-inkling2-small:bench-0097 ./scripts/prepare.sh --image
docker image inspect -f 'built {{.Id}} patches {{index .Config.Labels "tf.patches"}}' tensorfold-inkling2-small:bench-0097
