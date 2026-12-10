#!/usr/bin/env bash
# Build tensorfold-inkling2-small:bench-0098 (production's patches 0001-0091 + patches/0095, 0096 and 0098 from this directory; 0094 and 0097 are already in production) on
# the head, without touching the recipe's patches/ (production's image hash stays 04d868073911). Run ON THE HEAD from the
# recipe root while nothing is being measured (the build loads the CPUs and memory):
#   bash runs/sweep-20261204/build-0098.sh > runs/sweep-20261204/out-probe/build-0098.log 2>&1
set -euo pipefail
cd "$(dirname "$0")/../.."
SRC=${SRC:-$HOME/inkling2-bench-0098}
mkdir -p "$SRC"
rsync -a --delete --exclude=runs/ --exclude=.git/ --exclude=.claude/ ./ "$SRC/"
cp runs/sweep-20261204/patches/010[568]-*.patch "$SRC/patches/"
cd "$SRC"
ls patches | tail -6
export PATH="$HOME/.local/bin:$PATH"
IMAGE=tensorfold-inkling2-small:bench-0098 ./scripts/prepare.sh --image
docker image inspect -f 'built {{.Id}} patches {{index .Config.Labels "tf.patches"}}' tensorfold-inkling2-small:bench-0098
