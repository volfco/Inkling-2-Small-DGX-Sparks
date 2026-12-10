#!/usr/bin/env bash
# Latch check for runs/adopt-0109 without a restart: the engine's own draft counters bracket one multi cell, and drafts
# per completion token is what a latched (permanently plain) shared stream loses. Same cell as the sweep arms
# (runs/sweep-20261204/run.sh line 139: --streams 2,4 --reps 3 --decode-tokens 512), fresh salt x24-1208. Run ON THE
# HEAD from the recipe root:  bash runs/adopt-0109/draft-depth.sh
set -uo pipefail
cd "$(dirname "$0")/../.."
O=runs/adopt-0109
log() { echo "$(date -u +%FT%TZ) $*"; }
K=$(sed -n 's/^TENSORFOLD_API_KEY=//p' .env | tail -1); export API_URL=http://127.0.0.1:8000 API_KEY="$K"
M=Inkling-2-Small-DERISKED
snap() { curl -s -m 15 -H "Authorization: Bearer $K" $API_URL/metrics | grep -E '^tensorfold:mtp_(drafted|accepted)_total' | awk '{print $NF}' | paste -sd' '; }
for p in code count; do
  a=$(snap)
  python3 -I tools/bench.py --model "$M" --suite multi --streams 2,4 --reps 3 --decode-tokens 512 --salt x24-1208 \
    --decode-prompt $p --label adopt109 --out $O/multi-$p-512-latch.json > $O/multi-$p-512-latch.txt 2>&1
  b=$(snap)
  echo "$p $a -> $b" >> $O/draft-depth.txt
  log "$p: drafted/accepted $a -> $b"
done
python3 - $O <<'PY' | tee $O/draft-depth-table.txt
import json, sys
O = sys.argv[1]
D = "runs/sweep-20261204/out-unlatch2-x24"
def counts(path):
    return [int(l.split()[-1]) for l in open(path) if l.startswith("tensorfold:mtp_") and "_total " in l][:2]
print("\nlatch check: one multi cell (streams 2,4 x 3 reps x 512 tokens) bracketed by /metrics draft counters")
print(f"{'cell':28} {'tokens':>6} {'errs':>4} {'drafted':>8} {'accepted':>8} {'drafts/token':>12} {'accept rate':>11}  aggregate tok/s per rep")
for p in ("code", "count"):
    line = [l.split() for l in open(f"{O}/draft-depth.txt") if l.startswith(p + " ")][-1]
    dd, da = int(line[4]) - int(line[1]), int(line[5]) - int(line[2])
    runs = json.load(open(f"{O}/multi-{p}-512-latch.json"))["runs"]
    toks = sum(r["completion_tokens"] for r in runs)
    errs = sum(len(r["errors"]) for r in runs)
    print(f"{'adopt-0109 ' + p:28} {toks:6} {errs:4} {dd:8} {da:8} {dd / toks:12.2f} {da / dd:11.3f}  "
          f"{[round(r['aggregate_tok_s'], 1) for r in runs]}")
print("\nthe same cell on the bench-0109 arms 2026-12-06 (salt x24-1205, mx0-$p -> mx1-$p snapshots, 9216 tokens):")
for arm in ("ctlu2", "unl2"):
    for p in ("code", "count"):
        a, b = counts(f"{D}/{arm}/mx0-{p}.txt"), counts(f"{D}/{arm}/mx1-{p}.txt")
        dd, da = b[0] - a[0], b[1] - a[1]
        agg = [round(r["aggregate_tok_s"], 1) for r in json.load(open(f"{D}/{arm}/multi-{p}.json"))["runs"]]
        print(f"{arm + ' ' + p:28} {9216:6} {0:4} {dd:8} {da:8} {dd / 9216:12.2f} {da / dd:11.3f}  {agg}")
print("\nctlu2 = bench-0109 without SHARED_UNLATCH (the latched control), unl2 = with it")
PY
log "latch check done (see $O/draft-depth-table.txt)"
