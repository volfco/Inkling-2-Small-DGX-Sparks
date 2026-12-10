#!/usr/bin/env bash
set -uo pipefail
cd "$(dirname "$0")/../.."
O=runs/adopt-0109
K=$(sed -n 's/^TENSORFOLD_API_KEY=//p' .env | tail -1); export API_URL=http://127.0.0.1:8000 API_KEY="$K"
M=Inkling-2-Small-DERISKED
for p in code count; do
  python3 -I tools/bench.py --model "$M" --suite multi --streams 2,4 --reps 8 --decode-tokens 128 --salt x24-1206 \
    --decode-prompt $p --label adopt109 --out $O/multi-$p-128-r8.json > $O/multi-$p-128-r8.txt 2>&1
done
python3 - $O <<'PY' >> $O/multi-vs-arms.txt
import json, sys, statistics as st
O = sys.argv[1]
print("\n8-rep distribution of the same cells (128 tokens, fresh salt x24-1206; arms had 3 reps at x24-1205)\n")
print(f"{'cell':10} {'reps':>4} {'values (aggregate tok/s)':<52} {'min':>7} {'median':>7} {'max':>7}")
for p in ("code", "count"):
    runs = [r for r in json.load(open(f"{O}/multi-{p}-128-r8.json"))["runs"]]
    for n in (2, 4):
        v = [round(r["aggregate_tok_s"], 2) for r in runs if r["streams"] == n and not r["errors"]]
        print(f"{p+' x'+str(n):10} {len(v):>4} {str(v):<52} {min(v):7.2f} {st.median(v):7.2f} {max(v):7.2f}")
PY
