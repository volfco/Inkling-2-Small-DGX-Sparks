#!/usr/bin/env bash
# 2026-12-08: build tensorfold-inkling2-small:bench-adopt4 = production (0129+0133+0139) + 0121 (TF_INKLING2_LOAD_PREFETCH
# read-ahead, rebased: environment rule/test rows re-anchored off 0133/0139 contexts, code identical to the benched patch), in a
# side tree so production never moves. The flag defaults off, so flag-off must equal production; =3 is the candidate.
# Run ON THE HEAD from the recipe root while nothing is being measured: bash runs/adopt-0121/build.sh [--ship]
set -euo pipefail
cd "$(dirname "$0")/../.."
SIDE_IMAGE=${SIDE_IMAGE:-tensorfold-inkling2-small:bench-adopt4}
if [[ "${1:-}" == --ship ]]; then
  IMAGE=$SIDE_IMAGE; export IMAGE
  source ./scripts/config.sh
  source ./scripts/tp4.sh
  docker image inspect "$IMAGE" > /dev/null 2>&1 || { echo "$IMAGE is not built" >&2; exit 1; }
  tp4_ship_image
  for i in $(worker_ids); do echo "rank $i ($(whost "$i")): $(tp4_image_ident "$i" "$IMAGE")"; done
  exit 0
fi
SRC=${SRC:-$HOME/inkling2-bench-adopt4}
mkdir -p "$SRC"
rsync -a --delete --exclude=runs/ --exclude=.git/ --exclude=.claude/ ./ "$SRC/"
for f in $(ls runs/adopt-0121/patches/*.patch | sort); do
  n=$(basename "$f" | cut -c1-4)
  [[ " ${SKIP:-} " == *" $n "* ]] && { echo "skip $n"; continue; }
  cp "$f" "$SRC/patches/"
done
cd "$SRC"
ls patches | tail -4
export PATH="$HOME/.local/bin:$PATH"
IMAGE=$SIDE_IMAGE ./scripts/prepare.sh --image
docker image inspect -f 'built {{.Id}} patches {{index .Config.Labels "tf.patches"}}' "$SIDE_IMAGE"
