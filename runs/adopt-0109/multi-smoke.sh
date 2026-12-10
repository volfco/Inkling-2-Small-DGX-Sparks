#!/usr/bin/env bash
# Extra evidence for runs/adopt-0109 (the deploy script's smoke cell was one rep, and one rep cannot tell an unlatched x2
# round from a residual latch collapse: the control arm ctlu2 spread 68-103 tok/s on the same cell). Run ON THE HEAD
# against the serving production image, from the recipe root:  bash runs/adopt-0109/multi-smoke.sh
#   1. the deploy cell again, 5 reps x 256 tokens salt sweep1204, code and count (multi-*-256-r5.json)
#   2. the sweep's own cells, 3 reps x 128 tokens salt x24-1205, code and count (multi-*-128-x241205.json), directly
#      comparable with runs/sweep-20261204/out-unlatch2-x24/{ctl,unl}2 (same prompts, same token count)
set -uo pipefail
cd "$(dirname "$0")/../.."
O=runs/adopt-0109
log() { echo "$(date -u +%FT%TZ) $*"; }
K=$(sed -n 's/^TENSORFOLD_API_KEY=//p' .env | tail -1); export API_URL=http://127.0.0.1:8000 API_KEY="$K"
M=$(curl -s -m 10 -H "Authorization: Bearer $K" $API_URL/v1/models | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"][0]["id"])')
log "serving $M, image $(docker inspect -f '{{index .Config.Labels "tf.patches"}}' "$(docker inspect -f '{{.Config.Image}}' inkling2-small-tf)")"
for p in code count; do
  python3 -I tools/bench.py --model "$M" --suite multi --streams 2,4 --reps 5 --decode-tokens 256 --salt sweep1204 \
    --decode-prompt $p --label adopt109 --out $O/multi-$p-256-r5.json > $O/multi-$p-256-r5.txt 2>&1
  python3 -I tools/bench.py --model "$M" --suite multi --streams 2,4 --reps 3 --decode-tokens 128 --salt x24-1205 \
    --decode-prompt $p --label adopt109 --out $O/multi-$p-128-x241205.json > $O/multi-$p-128-x241205.txt 2>&1
done
python3 - $O <<'PY' > $O/multi-vs-arms.txt 2>&1
import json, sys
O = sys.argv[1]
def cells(f):
    out = {}
    try:
        for r in json.load(open(f))["runs"]:
            if not r["errors"]:
                out.setdefault(r["streams"], []).append(round(r["aggregate_tok_s"], 2))
    except FileNotFoundError:
        pass
    return out
D = "runs/sweep-20261204/out-unlatch2-x24"
print("aggregate decode tok/s per multi cell (errors: none anywhere)\n")
print(f"{'cell':22} {'adopt-0109 5x256':>26} {'adopt-0109 3x128':>22} {'ctlu2 (control)':>22} {'unl2 (unlatch)':>22}")
for p in ("code", "count"):
    for n in (2, 4):
        rows = [cells(f"{O}/multi-{p}-256-r5.json").get(n, []), cells(f"{O}/multi-{p}-128-x241205.json").get(n, []),
                cells(f"{D}/ctlu2/multi-{p}.json").get(n, []), cells(f"{D}/unl2/multi-{p}.json").get(n, [])]
        print(f"{p + ' x' + str(n):22} " + " ".join(f"{str(r):>26}" for r in rows[:1]) + " "
              + " ".join(f"{str(r):>22}" for r in rows[1:]))
print("\nctl/unl arms: 3 reps x 128 tokens salt x24-1205 (runs/sweep-20261204/out-unlatch2-x24, 2026-12-06)")
PY
log "multi smoke done (see $O/multi-vs-arms.txt)"
cat $O/multi-vs-arms.txt
