#!/usr/bin/env bash
# Build tensorfold-inkling2-small:bench-0091d (production's patches 0001-0089 + 0100 + 0101 + 0104 + 0107 + 0108, plus
# patches/0091 from this directory: upstream PR #12's DSpark Q4 reduced() fix) on the head, without touching the
# recipe's patches/ (production's image hash stays 32fd819c21ec). Run ON THE HEAD from the recipe root while nothing is
# being measured (the build loads the CPUs and memory):
#   bash runs/sweep-20261204/build-0091d.sh > runs/sweep-20261204/out-dsq4/build-0091d.log 2>&1
set -euo pipefail
cd "$(dirname "$0")/../.."
SRC=${SRC:-$HOME/inkling2-bench-0091d}
mkdir -p "$SRC"
rsync -a --delete --exclude=runs/ --exclude=.git/ --exclude=.claude/ ./ "$SRC/"
cp runs/sweep-20261204/patches/0091-*.patch "$SRC/patches/"
cd "$SRC"
ls patches | tail -7
export PATH="$HOME/.local/bin:$PATH"
IMAGE=tensorfold-inkling2-small:bench-0091d ./scripts/prepare.sh --image
docker image inspect -f 'built {{.Id}} patches {{index .Config.Labels "tf.patches"}}' tensorfold-inkling2-small:bench-0091d
