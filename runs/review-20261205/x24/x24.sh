#!/bin/bash
# NEXT.md item 1 step 1: x1/x2/x4 on count, code, prose against live production (no restart). One cell an invocation,
# /metrics snapshot around each. bench_x24.py = tools/bench.py + per-stream sha/text/draft in multi rows.
set -u
cd ~/Inkling-2-Small-DGX-Sparks
D=runs/review-20261205/x24
export API_URL=http://127.0.0.1:8000
export API_KEY=$(grep -E '^TENSORFOLD_API_KEY=' .env | cut -d= -f2- | tr -d '"')
AUTH=(-H "Authorization: Bearer $API_KEY")
snap() { curl -s -m15 "${AUTH[@]}" 127.0.0.1:8000/metrics > "$1"; }
idle() { for i in $(seq 1 120); do r=$(curl -s -m10 "${AUTH[@]}" 127.0.0.1:8000/metrics | awk '/^tensorfold:requests_running /{print $NF}'); [ "${r:-1}" = 0 ] && return 0; sleep 5; done; echo "never idle" >&2; }
date -u +%FT%TZ > $D/started
idle; python3 -I $D/bench_x24.py --suite decode --reps 1 --decode-tokens 32 --salt warm-x24 --label warm --out $D/warm.json > $D/warm.txt 2>&1
for cell in "decode 1 count" "decode 1 code" "multi 2 count" "multi 4 count" "multi 2 code" "multi 4 code" "multi 2 prose" "multi 4 prose"; do
  set -- $cell; s=$1; n=$2; p=$3; L=$s-x$n-$p
  idle; snap $D/$L.m0
  python3 -I $D/bench_x24.py --suite $s --streams $n --reps 3 --decode-tokens 512 --decode-prompt $p --salt x24-1205 \
    --label $L --out $D/$L.json > $D/$L.txt 2>&1
  snap $D/$L.m1
  echo "$L done $(date -u +%T)" >> $D/progress
done
date -u +%FT%TZ > $D/finished
