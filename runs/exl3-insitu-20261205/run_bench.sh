#!/usr/bin/env bash
# dec_insitu runs on the head (2026-12-05), in production's image, beside production's idle engine. Run from ~/exl3-insitu.
# Refuses to start unless production reports requests_running 0. Output: bench-*.txt here.
set -uo pipefail
cd "$(dirname "$0")"
KEY=$(sed -n 's/^TENSORFOLD_API_KEY=//p' ~/Inkling-2-Small-DGX-Sparks/.env | tail -1)
run=$(curl -s -m 10 -H "Authorization: Bearer $KEY" http://127.0.0.1:8000/metrics | awk '/^tensorfold:requests_running[ {]/ {s += $NF} END {print s + 0}')
[[ "$run" == 0 ]] || { echo "production busy (requests_running=$run): not starting"; exit 3; }
IMG=tensorfold-inkling2-small:tp4-29b5f93
d() { docker run --rm --gpus all --network none --cap-add SYS_ADMIN --user "$(id -u):$(id -g)" -e HOME=/tmp -v "$PWD:/w" -w /w "$@"; }
B() { local tag=$1; shift; echo "## $tag: $*" | tee -a bench-$tag.txt; d --entrypoint env $IMG "$@" ./dec_insitu exl3_experts.fatbin aux.fatbin $CELLS >> bench-$tag.txt 2>&1; tail -n +1 bench-$tag.txt | tail -40; }
STEP=${1:-all}
if [[ $STEP == repro || $STEP == all ]]; then
  CELLS="gu:4:8:1 gu:4:16:3 gu:6:16:3 dn:6:8:1 dn:6:16:3 dn:8:16:3"
  B repro SK=4 DN1=dec TIMING=chain
  B repro SK=4 DN1=dec TIMING=ev
  B repro SK=prod DN1=dec TIMING=ev
  B repro SK=prod DN1=prod TIMING=ev
fi
if [[ $STEP == grid || $STEP == all ]]; then
  CELLS="gu:4:8:1 gu:6:8:1 gu:4:12:2 gu:4:13:2 gu:4:16:3 gu:4:17:3 gu:4:20:4 gu:4:21:4 gu:4:25:4 gu:4:24:5 gu:4:25:5 gu:4:29:6
         gu:6:12:2 gu:6:13:2 gu:6:16:3 gu:6:17:3 gu:6:20:4 gu:6:21:4 gu:6:25:4 gu:6:24:5 gu:6:25:5 gu:6:29:6
         dn:6:8:1 dn:8:8:1 dn:6:12:2 dn:6:13:2 dn:6:16:3 dn:6:17:3 dn:6:20:4 dn:6:21:4 dn:6:25:4 dn:6:24:5 dn:6:25:5 dn:6:29:6
         dn:8:12:2 dn:8:13:2 dn:8:16:3 dn:8:17:3 dn:8:20:4 dn:8:21:4 dn:8:25:4 dn:8:24:5 dn:8:25:5 dn:8:29:6"
  B grid SK=prod DN1=prod TIMING=ev
  CELLS="gu:4:8:1 gu:6:8:1 gu:4:16:3 gu:4:17:3 gu:4:25:4 gu:6:16:3 gu:6:17:3 gu:6:25:4 dn:6:8:1 dn:8:8:1"
  B grid SK=4 DN1=dec TIMING=ev
  CELLS="gu:4:16:3 gu:4:17:3 gu:4:25:4 gu:6:16:3 gu:6:17:3 gu:6:25:4"
  B grid SK=2 TIMING=ev
fi
if [[ $STEP == side || $STEP == all ]]; then
  CELLS="gu:4:17:3 dn:6:17:3 gu:4:25:4 dn:6:25:4"
  for s in none pf:2:12 pf:2:14 pf:8:12 pfseq:2:12 pfseq:8:12 pfseq:2:3; do B side SK=prod TIMING=ev SIDE=$s; done
  B side SK=prod TIMING=ev PRE=24
fi
