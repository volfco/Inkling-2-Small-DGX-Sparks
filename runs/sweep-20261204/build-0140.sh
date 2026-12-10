#!/usr/bin/env bash
# Build the current cache-rerun side image from production plus the experiment patches in numeric order.
# The original bench-0140 tag and results identify the earlier 17-patch batch.
# See runs/impl-20261206/README.md for build, ship and benchmark commands.
# SKIP="0131 0139" drops those patches (only if a later patch does not depend on their hunks).
set -euo pipefail
cd "$(dirname "$0")/../.."
SIDE_IMAGE=${SIDE_IMAGE:-tensorfold-inkling2-small:bench-0141}
if [[ "${1:-}" == --ship ]]; then
  IMAGE=$SIDE_IMAGE; export IMAGE
  source ./scripts/config.sh
  source ./scripts/tp4.sh
  docker image inspect "$IMAGE" > /dev/null 2>&1 || { echo "$IMAGE is not built" >&2; exit 1; }
  tp4_ship_image
  for i in $(worker_ids); do echo "rank $i ($(whost "$i")): $(tp4_image_ident "$i" "$IMAGE")"; done
  exit 0
fi
SRC=${SRC:-$HOME/inkling2-bench-0141}
mkdir -p "$SRC"
rsync -a --delete --exclude=runs/ --exclude=.git/ --exclude=.claude/ ./ "$SRC/"
for f in $(ls runs/impl-20261206/patches/*.patch | sort); do
  n=$(basename "$f" | cut -c1-4)
  [[ " ${SKIP:-} " == *" $n "* ]] && { echo "skip $n"; continue; }
  cp "$f" "$SRC/patches/"
done
cd "$SRC"
ls patches | tail -18
export PATH="$HOME/.local/bin:$PATH"
IMAGE=$SIDE_IMAGE ./scripts/prepare.sh --image
docker image inspect -f 'built {{.Id}} patches {{index .Config.Labels "tf.patches"}}' "$SIDE_IMAGE"
