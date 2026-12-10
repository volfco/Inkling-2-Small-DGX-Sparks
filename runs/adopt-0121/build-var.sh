#!/usr/bin/env bash
# 2026-12-08 (0121 memory root cause): build.sh with its 0121 patch taken from PATCH_DIR, into SIDE_IMAGE, in its own side
# tree. Production never moves. Run ON THE HEAD from the recipe root while nothing is being measured:
#   PATCH_DIR=runs/adopt-0121/diag SIDE_IMAGE=tensorfold-inkling2-small:bench-adopt5d bash runs/adopt-0121/build-var.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${PATCH_DIR:?}" "${SIDE_IMAGE:?}"
SRC=${SRC:-$HOME/inkling2-$(echo "$SIDE_IMAGE" | sed 's/.*://')}
mkdir -p "$SRC"
rsync -a --delete --exclude=runs/ --exclude=.git/ --exclude=.claude/ ./ "$SRC/"
cp "$PATCH_DIR"/*.patch "$SRC/patches/"
cd "$SRC"
ls patches | tail -4
export PATH="$HOME/.local/bin:$PATH"
IMAGE=$SIDE_IMAGE ./scripts/prepare.sh --image
docker image inspect -f 'built {{.Id}} patches {{index .Config.Labels "tf.patches"}}' "$SIDE_IMAGE"
