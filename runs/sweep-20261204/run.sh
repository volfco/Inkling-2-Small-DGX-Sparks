#!/usr/bin/env bash
# A/B of the engine's untested default-off knobs (arms.txt) on the production image. Run ON THE HEAD from the recipe
# root after `just sync-head`, with production idle:
#
#   mkdir -p runs/sweep-20261204/out && setsid nohup bash runs/sweep-20261204/run.sh decode \
#     > runs/sweep-20261204/out/run-decode.log 2>&1 < /dev/null &
#
# SKIP_MULTI=1 skips the x2/x4 cells (decode groups). PROMPTS="code count" adds x1 cells on those bench.py
# --decode-prompt texts (decode-<p>.json, m0-<p>/m1-<p>.txt). XREPS and XTOKENS set the x1 reps and tokens (5, 512). GROUP: a group named in arms.txt (decode, prefill, route, ...) or all; every group but prefill runs the decode cells. ARMS="ctl1 l2stage ctl2" runs just those arms (in that order).
# Every arm restarts both ranks (~5 min boot) with PREPARE=0 (never builds or rebuilds an image) and its flags plus
# TF_INKLING2_ROUND_PROFILE, then: one warmup request, the group's bench cells with /metrics snapshots around each,
# exact.py (informational). Production (the .env, no extra flags) is restarted at the end, also on failure or
# ROUND_PROFILE (default 1, preserving the old behaviour) selects the round-profile value for every arm; an arm's
# own TF_INKLING2_ROUND_PROFILE=0|1 flag in arms.txt wins over it, and exactly one value is passed to start.sh.
# The startup check verifies the selected value in the container env (env.txt) and in /metrics: =1 must show
# tensorfold:engine_rounds_total, =0 must not (the engine prints no banner for this knob; 0101 only gates those
# counters, so =0 is verified by their absence). Scorers degrade gracefully on unprofiled arms (blank columns).
# interrupt. Score with: python3 -I runs/sweep-20261204/score.py runs/sweep-20261204/out
#
# Idle gate: before EVERY arm restart (and once before the first arm) waits until tensorfold:requests_running
# has read 0 for 60 s (IDLE_WAIT, default 1800 s, then aborts via exit 3, which the EXIT trap turns into a
# production restore; the per-arm calls run after that trap is installed). FORCE=1 skips the gate. If the server
# is unhealthy (not merely busy) for 5 min the gate tries one production restore, then aborts if still down; a
# failed arm restart likewise restores production at once, before the next arm's gate. After each
# arm's cells and POST_ARM scripts, non-loopback POST request lines since the arm's restart are recorded in
# <arm>/external.txt ("post_requests N" header; score.py flags such arms contaminated). Durations: decode group 7 arms ~70 min; prefill group 5 arms ~50 min.
# MSTREAMS (default 2,4): the multi cell's stream counts. MPROMPTS="code count" with MPROMPT_ARMS="ctld": those arms
# also run a multi cell on each prompt (multi-<p>.json, snapshots mx0-<p>/mx1-<p>.txt, after m2). NO_RESTORE=1: a
# run that ends normally leaves the last arm serving (a chain restores or adopts next); a failure still restores.
set -uo pipefail
cd "$(dirname "$0")/../.."
D=runs/sweep-20261204
OUT=${OUT:-$D/out}
GROUP=${1:-decode}
mkdir -p "$OUT"

# Nothing inherited may override the .env or leak into an arm.
for v in $(compgen -e | grep -E '^TF_INKLING2_' || true); do unset "$v"; done
envval() { sed -n "s/^$1=//p" .env | tail -1; }
PORT=${PORT:-$(envval PORT)}; PORT=${PORT:-8888}
C=${CONTAINER_NAME:-$(envval CONTAINER_NAME)}; C=${C:-inkling2-small-tf}
export API_URL="http://127.0.0.1:$PORT"
export API_KEY="${API_KEY:-$(envval TENSORFOLD_API_KEY)}"
AUTH=(); [[ -z "$API_KEY" ]] || AUTH=(-H "Authorization: Bearer $API_KEY")
SALT=${SALT:-sweep1204}
ROUND_PROFILE=${ROUND_PROFILE:-1}
case "$ROUND_PROFILE" in 0|1) ;; *) echo "ROUND_PROFILE must be 0 or 1 (got '$ROUND_PROFILE')" >&2; exit 2;; esac

log() { echo "$(date -u +%FT%TZ) $*"; }

# An arm with TF_INKLING2_EXL3_UCOUNT=1 (patch 0095) also keeps rank 0's latest cumulative exl3-ucount lines beside each
# snapshot (<snapshot>.ucount): the container's logs are gone once the next arm restarts it.
metrics() { curl -s -m 15 "${AUTH[@]}" "$API_URL/metrics" > "$1" || echo "# scrape failed" > "$1"; logpos "$1"
  [[ " ${flags[*]:-} " == *" TF_INKLING2_EXL3_UCOUNT=1 "* ]] || return 0
  docker logs "$C" 2>&1 | grep 'exl3-ucount' | tail -2 > "${1%.txt}.ucount"; }
# LOGGREP='regex' (e.g. TF_INKLING2_VERIFY_TRACE's lines): each snapshot also records how many matching rank-0 log lines
# exist so far (<snapshot>.logpos), and the arm keeps them all (trace.log) before the next restart; cells split by line.
logpos() { [[ -z "${LOGGREP:-}" ]] || docker logs "$C" 2>&1 | grep -cE "$LOGGREP" > "${1%.txt}.logpos" || true; }
running() { curl -s -m 10 "${AUTH[@]}" "$API_URL/metrics" | awk '/^tensorfold:requests_running[ {]/ {s += $NF} END {print s + 0}'; }
healthy() { curl -sf -m 5 "$API_URL/health" > /dev/null; }
model() { curl -s -m 10 "${AUTH[@]}" "$API_URL/v1/models" | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"][0]["id"])'; }

idle_gate() {
  [[ "${FORCE:-0}" == 1 ]] && { log "FORCE=1: idle gate skipped"; return 0; }
  local quiet=0 waited=0 unhealthy=0 restore_tried=0
  while (( quiet < 60 )); do
    if healthy; then
      unhealthy=0
      if [[ "$(running)" == 0 ]]; then quiet=$((quiet + 5)); else quiet=0; fi
    else
      # Down is not busy: waiting out IDLE_WAIT here leaves production down (2026-12-09, n138ga). Try one
      # production restore after 5 min; still unhealthy after that, abort (exit 3; the EXIT trap still runs).
      quiet=0; unhealthy=$((unhealthy + 5))
      if (( unhealthy >= 300 && ! restore_tried )); then
        log "server unhealthy for 5 min in idle gate: trying one production restore"
        restore_tried=1; restored=0; restore   # restored=0: a real attempt even if a mid-run restore already ran
      elif (( unhealthy >= 300 )); then
        log "server still unhealthy after production restore in idle gate: aborting group"
        exit 3
      fi
    fi
    (( waited >= ${IDLE_WAIT:-1800} )) && { log "production never idle for 60 s in ${IDLE_WAIT:-1800} s: not starting"; exit 3; }
    sleep 5; waited=$((waited + 5))
  done
  log "production idle (requests_running 0 for 60 s)"
}

restart() {   # restart [VAR=value ...]: both ranks, the .env plus these, PREPARE=0
  local logf=$1; shift
  local -a serve_args=()
  # A restore has no arm flags and must use the production budget.
  if (( $# > 0 )) && [[ -n "${BENCH_PROMPT_CACHE_GIB:-}" ]]; then
    serve_args+=(--prompt-cache-gib "$BENCH_PROMPT_CACHE_GIB")
  fi
  env "$@" PREPARE=0 ./start.sh restart "${serve_args[@]}" > "$logf" 2>&1
  local rc=$?
  # start.sh restart returns once the ranks are ready or have failed: after a failure only allow a short grace.
  local tries=120; (( rc == 0 )) || tries=12
  for _ in $(seq "$tries"); do healthy && break; sleep 5; done
  healthy || { log "health never came back (start.sh rc=$rc; see $logf)"; return 1; }
  # 2026-12-07: a failed start.sh with /health up means a stale container (e.g. start.lock held) is answering: measuring
  # it attributes the old arm's numbers to this one. Fail the arm instead (ALLOW_STALE=1 restores the old behaviour).
  if (( rc != 0 )); then log "start.sh rc=$rc but /health is up: stale container (see $logf)"; [[ "${ALLOW_STALE:-0}" == 1 ]] || return 1; fi
  return 0
}

restored=0
restore() {
  (( restored )) && return; restored=1
  log "restoring production (.env only)"
  if restart "$OUT/restore.log"; then
    log "restored: $(docker inspect -f '{{.Config.Image}}' "$C") health ok"
  else
    log "RESTORE FAILED: run ./start.sh restart by hand"
  fi
}
grep -qE "^[a-z0-9]+ +$GROUP( |\$)" "$D/arms.txt" || [[ "$GROUP" == all ]] || { echo "no arms in group $GROUP" >&2; exit 2; }
if [[ -n "${ARMS:-}" ]]; then sel=$ARMS
else sel=$(awk -v g="$GROUP" '!/^#/ && NF >= 2 && (g == "all" || $2 == g) {print $1}' "$D/arms.txt" | tr '\n' ' ')
fi
log "group $GROUP, arms: $sel"
log "production image $(docker inspect -f '{{.Config.Image}}' "$C") patches $(docker inspect -f '{{index .Config.Labels "tf.patches"}}' "$(docker inspect -f '{{.Config.Image}}' "$C")")"
idle_gate
MODEL=${MODEL:-$(model)}; export MODEL
log "model $MODEL at $API_URL"
# From the first restart on, any exit (failure, interrupt) puts production back.
trap restore EXIT
trap 'exit 130' INT TERM HUP

for arm in $sel; do
  line=$(awk -v a="$arm" '!/^#/ && $1 == a' "$D/arms.txt")
  [[ -n "$line" ]] || { log "no arm $arm in arms.txt: skipped"; continue; }
  grp=$(awk '{print $2}' <<<"$line")
  flags=($(awk '{for (i = 3; i <= NF; i++) print $i}' <<<"$line"))
  A=$OUT/$arm; mkdir -p "$A"
  # An arm may name its own image (IMAGE=...): start.sh ships images only through prepare.sh, which PREPARE=0 skips,
  # so make sure the worker has the same image Id first.
  for fl in "${flags[@]}"; do
    [[ "$fl" == IMAGE=* ]] || continue
    img=${fl#IMAGE=}
    here=$(docker image inspect -f '{{.Id}}' "$img" 2>/dev/null) || { log "$arm: image $img is not on the head: skipped"; continue 2; }
    w=$(envval WORKER1)
    if [[ "$(ssh -n -o BatchMode=yes "$w" "docker image inspect -f '{{.Id}}' $img 2>/dev/null")" != "$here" ]]; then
      log "$arm: shipping $img to $w"
      docker save "$img" | ssh -o BatchMode=yes -o Compression=no "$w" docker load > /dev/null || { log "$arm: ship failed: skipped"; continue 2; }
    fi
  done
  # Round profiling is selectable (see header): an arm's own TF_INKLING2_ROUND_PROFILE flag wins over the
  # ROUND_PROFILE knob; strip every such flag so exactly one (the selected) value reaches start.sh.
  round_profile=$ROUND_PROFILE; eff_flags=()
  for fl in "${flags[@]}"; do
    case "$fl" in
      TF_INKLING2_ROUND_PROFILE=*) round_profile=${fl#TF_INKLING2_ROUND_PROFILE=} ;;
      *) eff_flags+=("$fl") ;;
    esac
  done
  case "$round_profile" in 0|1) ;; *) log "$arm: TF_INKLING2_ROUND_PROFILE must be 0 or 1 (got '$round_profile'): skipped"; continue;; esac
  log "== $arm ($grp) ${flags[*]:-(no flags)} round_profile=$round_profile: restarting"
  # Gate EVERY arm restart on production idle, not just the first: this is inside the loop but AFTER the EXIT
  # trap (trap restore EXIT, above) is installed, so idle_gate's exit 3 on a never-idle production still
  # restores production. For arms after the first, the server still up here is the previous arm's.
  idle_gate
  if ! restart "$A/restart.log" "${eff_flags[@]}" TF_INKLING2_ROUND_PROFILE=$round_profile; then
    # The failed restart may have left production down (e.g. start.sh's memory check), and the next arm's idle
    # gate could never pass on a dead server: put production back now, before moving on. restored=0 clears the
    # EXIT-trap guard so this restore (and the final one, once a later arm serves again) really runs.
    log "$arm: restart failed: restoring production before continuing"
    restored=0; restore
    log "$arm: skipped"; continue
  fi
  restored=0   # this arm is serving: re-arm the final/EXIT restore a mid-run restore above may have spent
  arm_start=$(date -u +%FT%TZ)   # outside-traffic window opens right after this arm's restart succeeds
  docker exec "$C" printenv | grep -E '^TF_(INKLING2|SHARED)_' | sort > "$A/env.txt"
  docker logs "$C" 2>&1 | grep -E 'inkling2: TF_INKLING2_|ROUND_PROFILE' > "$A/banners.txt" || true
  docker inspect -f '{{.Config.Image}}' "$C" > "$A/image.txt"
  docker inspect -f '{{range .Mounts}}{{.Source}} -> {{.Destination}}{{"\n"}}{{end}}' "$C" > "$A/mounts.txt"
  engaged=1
  for f in "${eff_flags[@]}" "TF_INKLING2_ROUND_PROFILE=$round_profile"; do
    if [[ "$f" == IMAGE=* ]]; then grep -qxF "${f#IMAGE=}" "$A/image.txt" || { log "$arm: WARNING running $(cat "$A/image.txt"), not ${f#IMAGE=}"; engaged=0; }
    elif [[ "$f" == TF_* ]]; then grep -qxF "$f" "$A/env.txt" || { log "$arm: WARNING $f is not in the container's environment"; engaged=0; }; fi
  done
  # No banner exists for ROUND_PROFILE (0101 only gates the /metrics counters on it), so env.txt alone does not
  # prove the engine honoured the selected value: =1 must show engine_rounds_total, =0 must show its absence.
  prof_metrics=$(curl -s -m 15 "${AUTH[@]}" "$API_URL/metrics" || true)
  if [[ "$round_profile" == 1 ]]; then
    grep -q '^tensorfold:engine_rounds_total' <<<"$prof_metrics" || { log "$arm: WARNING ROUND_PROFILE=1 but no engine_rounds_total in /metrics"; engaged=0; }
  else
    ! grep -q '^tensorfold:engine_rounds_total' <<<"$prof_metrics" || { log "$arm: WARNING ROUND_PROFILE=0 but engine_rounds_total in /metrics"; engaged=0; }
  fi
  (( engaged )) || { log "$arm: skipped (not engaged)"; mv "$A" "$A.not-engaged"; continue; }
  MODEL=$(model) || MODEL=${MODEL:?}; echo "$MODEL" > "$A/model.txt"   # an arm may serve another checkpoint (name)
  # A first-request probe must run before even the common warmup.
  if [[ -n "${FIRST_TOPK_CASE:-}" ]]; then
    python3 -I "$D/topk.py" "$A" --first "$FIRST_TOPK_CASE" > "$A/first-topk.log" 2>&1 || { log "$arm: first top-k probe failed"; exit 1; }
  fi
  python3 -I tools/bench.py --model "$MODEL" --suite decode --reps 1 --decode-tokens 64 --salt "${WARMUP_SALT:-warm-$arm}" > "$A/warmup.txt" 2>&1
  if [[ "$grp" != prefill ]]; then   # decode cells for every group but prefill
    metrics "$A/m0.txt"
    python3 -I tools/bench.py --model "$MODEL" --suite decode --reps "${XREPS:-5}" --decode-tokens "${XTOKENS:-512}" --salt "$SALT" \
      --label "$arm" --out "$A/decode.json" > "$A/decode.txt" 2>&1
    metrics "$A/m1.txt"
    for p in ${PROMPTS:-}; do   # extra x1 cells on other prompts (bench.py --decode-prompt): decode-<p>.json
      [[ "$p" == prose ]] && continue
      metrics "$A/m0-$p.txt"
      python3 -I tools/bench.py --model "$MODEL" --suite decode --reps "${XREPS:-5}" --decode-tokens "${XTOKENS:-512}" --salt "$SALT" \
        --decode-prompt "$p" --label "$arm" --out "$A/decode-$p.json" > "$A/decode-$p.txt" 2>&1
      metrics "$A/m1-$p.txt"
    done
    [[ "${SKIP_MULTI:-0}" == 1 ]] || python3 -I tools/bench.py --model "$MODEL" --suite multi --streams "${MSTREAMS:-2,4}" --reps 3 --decode-tokens 512 --salt "$SALT" \
      --label "$arm" --out "$A/multi.json" > "$A/multi.txt" 2>&1
    metrics "$A/m2.txt"
    if [[ " ${MPROMPT_ARMS:-} " == *" $arm "* ]]; then
      for p in ${MPROMPTS:-}; do
        metrics "$A/mx0-$p.txt"
        python3 -I tools/bench.py --model "$MODEL" --suite multi --streams "${MSTREAMS:-2,4}" --reps 3 --decode-tokens 512 \
          --salt "$SALT" --decode-prompt "$p" --label "$arm" --out "$A/multi-$p.json" > "$A/multi-$p.txt" 2>&1
        metrics "$A/mx1-$p.txt"
      done
    fi
  fi
  if [[ "$grp" == prefill || "${PREFILL_TOO:-0}" == 1 ]]; then   # PREFILL_TOO=1: decode arms also run the prefill cell
    pm=m; [[ "$grp" == prefill ]] || pm=mp   # prefill group: m0/m1 (score.py); decode arms keep m0/m1 for x1
    metrics "$A/${pm}0.txt"
    python3 -I tools/bench.py --model "$MODEL" --suite prefill --prefill-sizes 8192,32768 --reps 3 --salt "$SALT" \
      --label "$arm" --out "$A/prefill.json" > "$A/prefill.txt" 2>&1
    metrics "$A/${pm}1.txt"
  fi
  # PRE_EXACT=script (e.g. $D/nodraft_cache.py): runs with the arm dir just before exact.py, the state it inherits
  [[ -z "${PRE_EXACT:-}" ]] || python3 "$PRE_EXACT" "$A" > "$A/pre-exact.log" 2>&1
  python3 tools/exact.py > "$A/exact.txt" 2>&1; echo "rc=$?" >> "$A/exact.txt"   # not -I: it imports tools/client.py
  [[ -z "${LOGGREP:-}" ]] || docker logs "$C" 2>&1 | grep -E "$LOGGREP" > "$A/trace.log"
  # e.g. POST_ARM=$D/structured.py; several scripts space-separated, each logs to post-arm-<name>.log (the first also
  # to post-arm.log, as before)
  first=1
  for pa in ${POST_ARM:-}; do
    python3 -I "$pa" "$A" > "$A/post-arm-$(basename "$pa" .py).log" 2>&1
    post_rc=$?
    if [[ "$grp" == b141 && "$post_rc" != 0 ]]; then
      log "$arm: $pa failed (rc=$post_rc)"
      exit "$post_rc"
    fi
    (( first )) && cp "$A/post-arm-$(basename "$pa" .py).log" "$A/post-arm.log"; first=0
  done
  [[ " ${flags[*]:-} " != *" TF_INKLING2_EXL3_UCOUNT=1 "* ]] || docker logs "$C" 2>&1 | grep 'exl3-ucount' > "$A/ucount.log"
  # Outside traffic during this arm: POST request lines since its restart whose client is not loopback
  # (GET /metrics and GET /health excluded). Recorded before the next arm restarts the container.
  ext_lines=$(docker logs --since "$arm_start" "$C" 2>&1 \
    | grep -E '^\[tensorfold\] [^ ]+ "[A-Z]+ ' \
    | grep -vE '^\[tensorfold\] 127\.0\.0\.1 ' \
    | grep -vE '"GET /(metrics|health)([ ?"]|$)' \
    | grep -E '"POST ' || true)
  if [[ -n "$ext_lines" ]]; then ext_n=$(printf '%s\n' "$ext_lines" | wc -l); ext_n=${ext_n//[[:space:]]/}; else ext_n=0; fi
  { printf 'post_requests %s\n' "$ext_n"; [[ -n "$ext_lines" ]] && printf '%s\n' "$ext_lines"; } > "$A/external.txt"
  (( ext_n > 0 )) && log "WARNING: $arm saw $ext_n outside POST requests"
  log "$arm done: $(grep -h -E 'decode|aggregate|prefill' "$A"/*.txt 2>/dev/null | grep -i 'tok/s' | tail -3 | tr -s ' ' | tr '\n' ';')"
done
[[ "${NO_RESTORE:-0}" == 1 ]] && { restored=1; log "NO_RESTORE=1: the last arm keeps serving; the caller restores"; }
restore
log "finished; score: python3 -I $D/score.py $OUT"
