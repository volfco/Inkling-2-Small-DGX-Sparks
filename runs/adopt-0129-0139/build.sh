#!/usr/bin/env bash
# Build tensorfold-inkling2-small:bench-adopt = production patches + 0129 + 0139 only (rebased: environment rules moved
# off the batch-only anchors, code identical to the benched patches), in a side tree so production never moves.
# Both flags default off, so flags-off must equal production (Gate 0); flags-on is the adoption candidate.
# Run ON THE HEAD from the recipe root while nothing is being measured:
#   cd ~/Inkling-2-Small-DGX-Sparks
#   bash runs/adopt-0129-0139/build.sh > runs/adopt-0129-0139/build.log 2>&1
#   bash runs/adopt-0129-0139/build.sh --ship     # load it on the worker
set -euo pipefail
cd "$(dirname "$0")/../.."
SIDE_IMAGE=${SIDE_IMAGE:-tensorfold-inkling2-small:bench-adopt}
if [[ "${1:-}" == --ship ]]; then
  IMAGE=$SIDE_IMAGE; export IMAGE
  source ./scripts/config.sh
  source ./scripts/tp4.sh
  docker image inspect "$IMAGE" > /dev/null 2>&1 || { echo "$IMAGE is not built" >&2; exit 1; }
  tp4_ship_image
  for i in $(worker_ids); do echo "rank $i ($(whost "$i")): $(tp4_image_ident "$i" "$IMAGE")"; done
  exit 0
fi
SRC=${SRC:-$HOME/inkling2-bench-adopt}
mkdir -p "$SRC"
rsync -a --delete --exclude=runs/ --exclude=.git/ --exclude=.claude/ ./ "$SRC/"
for f in $(ls runs/adopt-0129-0139/patches/*.patch | sort); do
  n=$(basename "$f" | cut -c1-4)
  [[ " ${SKIP:-} " == *" $n "* ]] && { echo "skip $n"; continue; }
  cp "$f" "$SRC/patches/"
done
cd "$SRC"
ls patches | tail -4
export PATH="$HOME/.local/bin:$PATH"
IMAGE=$SIDE_IMAGE ./scripts/prepare.sh --image
docker image inspect -f 'built {{.Id}} patches {{index .Config.Labels "tf.patches"}}' "$SIDE_IMAGE"
