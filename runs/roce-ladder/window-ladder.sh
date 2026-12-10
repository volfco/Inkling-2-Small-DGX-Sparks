#!/usr/bin/env bash
# 2026-12-09 Job L: maintenance-window runner for the 0140 RoCE rail ladder (README.md in this dir).
# Modelled closely on runs/exl3-insitu-20261205/window-0127.sh: build BEFORE the idle gate, wait for
# production idle (requests_running 0 for 60 s, API key from .env, never printed), stop production only
# for the measurement, and ALWAYS restart production via an EXIT trap (PREPARE=0 ./start.sh restart,
# /health verified), even when the build or the ladder failed.
#
# Run by hand from the recipe root on the head (rank 0, 10.50.0.10):
#   bash runs/roce-ladder/window-ladder.sh [arm ...]
# Default arms (README's list): both railA railB thr4096 thr73728 thr1048576, then the same-skew set
# both-skew5 thr73728-skew5 railA-skew5. Override with arguments, e.g.:
#   bash runs/roce-ladder/window-ladder.sh both thr73728
# Env overrides (all optional): TF_REF TF_REPO BASE_IMAGE ZIG_VERSION ZIG_SHA256 (defaults: scripts/
# config.sh, like window-0127.sh's fetch), SPARK0 SPARK1 (ssh hosts ladder.sh uses; defaults below),
# HCA_A HCA_B (defaults: ladder.sh's rocep1s0f0/rocep1s0f1), PROD_IMAGE (production image to extract
# libnccl.so.2 from; default: $IMAGE from env/.env, else tensorfold-inkling2-small:tp4-${TF_REF:0:7}
# per config.sh), TESTLIB (libnccl.so.2 dir on both Sparks, default $HOME/tf-cuda-test-lib),
# NCCL_PORT (default: config.sh),
# MASTER_ADDR (default: config.sh -- rank 0's ConnectX-7 address; NCCL_COMM_ID=$MASTER_ADDR:$NCCL_PORT
# is the recipe's existing rendezvous, scripts/tp4.sh's RANK_ENV construction), IDLE_WAIT (default
# 21600 s), BUILDER=docker|host (default docker; see "Build" below), NVCC (host builder only),
# ZIG (host builder only, default: zig on PATH, else /opt/zig/zig inside the build image).
#
# What it does, in order:
#   1. Fetch a TensorFold tree at $HOME/inkling2-bench-ladder at TF_REF (prepare.sh's fetch pattern from
#      window-0127.sh: git init + fetch --depth 1 + detached checkout at FETCH_HEAD, HEAD verified
#      against TF_REF), then apply in numeric order: patches/*.patch (production series), then
#      runs/roce-ladder/tf-cuda-test-attnrows-fix.patch (the :311 null-rel fix, test file only), then
#      runs/roce-ladder/tf-cuda-test-ladder.patch (ROCE_LADDER knobs), then the 0140 patch (thr arms).
#      0140 NOTE: runs/impl-20261206/patches/0140-*.patch does NOT apply whole to the production base
#      (its environment.zig hunk anchors after TF_INKLING2_ATTN_WORK/KEEP_WINDOW rows that only the
#      wave stack has; verified locally 2026-12-09: `git apply --check` fails at environment.zig:280,
#      while --include='zig/src/cuda/roce.zig' --include='zig/kernels/cuda/roce_gather.cu' applies
#      clean). This script therefore applies 0140's roce.zig + roce_gather.cu files, then inserts the
#      patch's TF_INKLING2_ROCE_ONE_RAIL_BYTES registry row after TF_INKLING2_TOPK_EXCHANGE (present
#      on the production base) -- the row is REQUIRED: roce.zig reads it via environment.read(), whose
#      rule() panics on an unregistered name at run time (compile succeeds without it; the thr arms
#      would die at Gather bring-up, and so would every arm). If a future base applies 0140 whole,
#      set APPLY_0140=whole to try the plain apply first. Verify: the "take one stripe" bring-up line
#      (ladder.sh warns when it never fires) is the runtime proof the row + patch are live.
#   2. Build tf-cuda-test (compile-cuda-tests) BEFORE touching production idle:
#        BUILDER=docker (default): `docker run --rm --network host -v $TREE:/tree:rw $BASE_IMAGE` with
#          zig 0.17.0 fetched into the container exactly as prepare.sh's build stage does (ZIG_VERSION/
#          ZIG_SHA256 from config.sh), then `zig build -Dnvcc=/usr/local/cuda/bin/nvcc -Doptimize=fast
#          compile-cuda-tests`. -Dnvcc is REQUIRED for a runnable binary: without it the build embeds
#          empty fatbin placeholders and Module.load finds no roce_gather kernel (verified locally:
#          a no-nvcc build compiles and type-checks but the fatbins are WriteFile stubs). The base image
#          is prepare.sh's ($BASE_IMAGE, default nvcr.io/nvidia/pytorch:26.07-py3: nvcc + CUDA libs,
#          aarch64 GB10 native). wtrees/zig-out land in $TREE. This is the slow step; it runs while
#          production still serves.
#        BUILDER=host: same zig build on the head's host toolchain (needs nvcc at $NVCC, default
#          /usr/local/cuda/bin/nvcc like window-0127.sh, and zig at $ZIG). Use only if the docker
#          daemon is unavailable on the head; the binary is then host-linked aarch64 either way.
#      cp zig-out/bin/tf-cuda-test $W/tf-cuda-test (kept beside the logs; TESTBIN on the Sparks is
#      $HOME/tf-cuda-test, see step 5). NOTE: `zig build compile-cuda-tests` alone does not install
#      to zig-out (verified locally); the install happens because tf-cuda-test is installArtifact'd
#      and the default step installs it -- so this script runs plain `zig build` (default step) with
#      the compile-cuda-tests target... see BUILD_CMD below: it runs `zig build compile-cuda-tests`
#      and then `zig build` is NOT run; instead the artifact is copied from .zig-cache if zig-out is
#      absent. Simpler and explicit: BUILD_CMD runs both, default step second (cached, fast).
#   2a. Extract libnccl.so.2 (dereferenced, cp -L) from the production image (PROD_IMAGE -- the image
#     start.sh serves) BEFORE the idle gate and log its sha256: tf-cuda-test runs on the HOST over ssh
#     and the Sparks have no host libnccl (2026-12-10 run died NcclUnavailable on every arm), but the
#     production image carries it. Assumes libnccl's own deps (libc/libstdc++; image and hosts are
#     both Ubuntu-based aarch64) resolve on the hosts -- unverified locally (no copy here to readelf
#     -d; the arm logs will say if one is missing). Needs docker even with BUILDER=host.
#   2b. Pre-flight before the idle gate (no GPU needed): MASTER_ADDR must be a local address (below),
#     and the built bytes AND libnccl.so.2 are scp'd to both Sparks + sha256-verified there (binary
#     at $HOME/tf-cuda-test, lib at $TESTLIB/libnccl.so.2; SPARK0/SPARK1 below). Fail here, before
#     the gate, if either rank lacks the lib.
#   3. Idle gate (window-0127.sh's, verbatim logic): /metrics requests_running == 0 for 60 s, key from
#      .env via envval (never printed), IDLE_WAIT cap, exit 3 if production never idles (nothing stopped).
#   4. Stop production (./stop.sh, rank 0 + every worker). From here the EXIT trap restarts it.
#      Refuse to measure if /health still answers after stop.sh.
#   5. Ship (step 2b, before the gate): scp to $SPARK0 and $SPARK1 at $HOME/tf-cuda-test (+x, sha256
#      verified equal on both ssh targets after copy) and libnccl.so.2 (step 2a) at
#      $TESTLIB/libnccl.so.2 (likewise sha256-verified; fail before the gate if either rank lacks it).
#      SPARK0 defaults to this host (rank 0 runs locally -- ladder.sh ssh's to it, so it must resolve;
#      override SPARK0=localhost if ai-node-0 does not). SPARK1 defaults to 10.50.0.11 (rank 1,
#      reachable from the head per the brief;
#      ladder.sh's own default is ai-node-1 -- override SPARK1=ai-node-1 if that name resolves here).
#      If scp/ssh to rank 1 needs the recipe's WORKER1 target form (user@host from .env/config.sh via
#      tp4.sh's wtarget), set SPARK1 accordingly -- this script does not source tp4.sh (it would pull
#      cluster detection into a measurement script); SPARK1 is passed through to ladder.sh verbatim.
#   6. NCCL_COMM_ID: $MASTER_ADDR:$NCCL_PORT (step 0 below reads both from config.sh/.env without
#      printing secrets; MASTER_ADDR is rank 0's ConnectX-7 address, bound by rank 0's NCCL bootstrap
#      -- tp4.sh:223). This is NOT a generated unique-id blob: tp_group.Group.open and roce_gather_tests
#      require the env var to name rank 0's address, and each rank's ncclGetUniqueId(&id) then resolves
#      that root (the patched NCCL bootstrap; production serving uses the identical construction).
#      The stock test has no self-generating mode (rank_scatter_tests.zig's id-file mode is a different
#      test and does not apply here -- roce-gather rejects a missing NCCL_COMM_ID before any comm).
#      Pre-flight: refuse to start the ladder if $MASTER_ADDR is not a local address of this host
#      (rank 0 must bind it), mirroring tp4_detect_links' check that start.sh would do.
#   7. Run ladder.sh (this dir) with both arm sets. ladder.sh ssh-es both ranks simultaneously per arm,
#      runs stock correctness + ROCE_LADDER timing + chain medians, then analyze.py -> SCORE.md.
#      Output: runs/roce-ladder/out-<utc>/ (ladder.sh's $OUT default; overridden to $W/out-<utc> here
#      so logs sit beside window logs -- set OUT= to take ladder.sh's own default instead).
#   8. Explicit restart_prod at the end (the EXIT trap is the backstop), /health verified.
#
# Called by hand only -- nothing here runs automatically. Do NOT run beside production serving outside
# the idle gate: the measurement takes both Sparks' GPUs (ladder.sh's header).
set -u
cd "$(dirname "$0")/../.."
W=runs/roce-ladder; OUT=$W/out-$(date -u +%Y%m%dT%H%M%SZ); mkdir -p "$OUT"
TREE=$HOME/inkling2-bench-ladder
log() { echo "$(date -u +%FT%TZ) $*"; }

envval() { sed -n "s/^$1=//p" .env | tail -1; }
PORT=${PORT:-$(envval PORT)}; PORT=${PORT:-8888}
API_URL="http://127.0.0.1:$PORT"
API_KEY="${API_KEY:-$(envval TENSORFOLD_API_KEY)}"
AUTH=(); [[ -z "$API_KEY" ]] || AUTH=(-H "Authorization: Bearer $API_KEY")
running() { curl -s -m 10 "${AUTH[@]}" "$API_URL/metrics" | awk '/^tensorfold:requests_running[ {]/ {s += $NF} END {print s + 0}'; }
healthy() { curl -sf -m 5 "$API_URL/health" > /dev/null; }

# Production restart: armed once production is stopped, fired on any exit path (and at the end explicitly).
STOPPED=0; RESTORED=0
restart_prod() {
  (( STOPPED && ! RESTORED )) || return 0; RESTORED=1
  log "restarting production (PREPARE=0 ./start.sh restart)"
  PREPARE=0 ./start.sh restart > "$OUT/restart.log" 2>&1; local rc=$?
  local tries=120; (( rc == 0 )) || tries=12
  for _ in $(seq "$tries"); do healthy && break; sleep 5; done
  if healthy; then log "production restored: /health 200 ($(curl -s -o /dev/null -w '%{http_code}' -m 5 "$API_URL/health"))"
  else log "PRODUCTION DOWN: /health never came back (start.sh rc=$rc; see $OUT/restart.log) -- run ./start.sh restart by hand"; return 1; fi
}
trap restart_prod EXIT
trap 'exit 130' INT TERM HUP

fail() { log "window-ladder FAILED at: $* (production restart follows)"; exit 1; }

# 0. Recipe constants (config.sh is the authority window-0127.sh reads TF_REPO/TF_REF from; .env may
# override MASTER_ADDR/NCCL_PORT -- read those via envval, never printed beyond the address itself,
# which ladder.sh logs need anyway. TENSORFOLD_API_KEY above is the only secret read, and not printed.)
TF_REPO=${TF_REPO:-$(sed -n 's/^TF_REPO="${TF_REPO:-\([^}]*\)}".*/\1/p' scripts/config.sh | head -1)}
TF_REF=${TF_REF:-$(sed -n 's/^TF_REF="${TF_REF:-\([^}]*\)}".*/\1/p' scripts/config.sh | head -1)}
BASE_IMAGE=${BASE_IMAGE:-$(sed -n 's/^BASE_IMAGE="${BASE_IMAGE:-\([^}]*\)}".*/\1/p' scripts/config.sh | head -1)}
ZIG_VERSION=${ZIG_VERSION:-$(sed -n 's/^ZIG_VERSION="${ZIG_VERSION:-\([^}]*\)}".*/\1/p' scripts/config.sh | head -1)}
ZIG_SHA256=${ZIG_SHA256:-$(sed -n 's/^ZIG_SHA256="${ZIG_SHA256:-\([^}]*\)}".*/\1/p' scripts/config.sh | head -1)}
MASTER_ADDR=${MASTER_ADDR:-$(envval MASTER_ADDR)}
MASTER_ADDR=${MASTER_ADDR:-$(sed -n 's/^if \[\[ -z "${MASTER_ADDR:-}" \]\]; then MASTER_ADDR=\([^;]*\);.*/\1/p' scripts/config.sh | head -1)}
NCCL_PORT=${NCCL_PORT:-$(envval NCCL_PORT)}; NCCL_PORT=${NCCL_PORT:-$(sed -n 's/^NCCL_PORT="${NCCL_PORT:-\([^}]*\)}".*/\1/p' scripts/config.sh | head -1)}
MASTER_ADDR=${MASTER_ADDR:-10.50.0.10}; NCCL_PORT=${NCCL_PORT:-29561}
BASE_IMAGE=${BASE_IMAGE:-nvcr.io/nvidia/pytorch:26.07-py3}; ZIG_VERSION=${ZIG_VERSION:-0.17.0}
# Production image start.sh serves (scripts/config.sh:116-117: TF_TAG="tp4-${TF_REF:0:7}",
# IMAGE="${IMAGE:-tensorfold-inkling2-small:${TF_TAG}}"): env/.env $IMAGE wins, else that construction
# from the TF_REF resolved above. (.env currently sets neither IMAGE nor TF_REF, so this is
# tensorfold-inkling2-small:tp4-29b5f93 for TF_REF 29b5f938....)
PROD_IMAGE=${PROD_IMAGE:-${IMAGE:-}}; PROD_IMAGE=${PROD_IMAGE:-$(envval IMAGE)}
PROD_IMAGE=${PROD_IMAGE:-tensorfold-inkling2-small:tp4-${TF_REF:0:7}}
TESTLIB=${TESTLIB:-$HOME/tf-cuda-test-lib}
[[ -n "$TF_REPO" && -n "$TF_REF" ]] || fail "TF_REPO/TF_REF not read from scripts/config.sh"
SPARK0=${SPARK0:-localhost}; SPARK1=${SPARK1:-10.50.0.11}
HCA_A=${HCA_A:-rocep1s0f0}; HCA_B=${HCA_B:-rocep1s0f1}
BUILDER=${BUILDER:-docker}
export NCCL_COMM_ID="$MASTER_ADDR:$NCCL_PORT"
log "NCCL_COMM_ID=$NCCL_COMM_ID (rank 0 bootstrap root; rank1=$SPARK1 builder=$BUILDER)"

# 1. Tree at TF_REF + production patches + attn_rows fix + ladder patch + 0140 (roce files + env row).
PLADDER="$PWD/$W/tf-cuda-test-ladder.patch"
PFIX="$PWD/$W/tf-cuda-test-attnrows-fix.patch"
P0140="$PWD/$(ls runs/impl-20261206/patches/0140-*.patch)"
log "fetching $TF_REPO @ $TF_REF into $TREE"
rm -rf "$TREE"; mkdir -p "$TREE"
( cd "$TREE" && git init -q && git remote add origin "$TF_REPO" && git fetch -q --depth 1 origin "$TF_REF" && git checkout -q --detach FETCH_HEAD ) > "$OUT/tree.log" 2>&1 \
  || fail "git fetch of TensorFold (see $OUT/tree.log)"
[[ "$(git -C "$TREE" rev-parse HEAD)" == "$(git -C "$TREE" rev-parse --verify -q "${TF_REF}^{commit}" 2>/dev/null)" ]] || fail "tree HEAD is not TF_REF"
for p in patches/*.patch; do git -C "$TREE" apply "$PWD/$p" >> "$OUT/tree.log" 2>&1 || fail "production patch $p (see $OUT/tree.log)"; done
git -C "$TREE" apply "$PFIX" >> "$OUT/tree.log" 2>&1 || fail "attn_rows fix $PFIX (see $OUT/tree.log)"
grep -q 'out, null);' "$TREE/zig/tests/cuda/contract_inkling2_attn_rows.zig" \
  || fail "attn_rows fix not in tree after apply (see $OUT/tree.log)"
git -C "$TREE" apply "$PLADDER" >> "$OUT/tree.log" 2>&1 || fail "ladder patch $PLADDER (see $OUT/tree.log)"
if [[ "${APPLY_0140:-}" == whole ]] && git -C "$TREE" apply --check "$P0140" >> "$OUT/tree.log" 2>&1; then
  git -C "$TREE" apply "$P0140" >> "$OUT/tree.log" 2>&1 || fail "0140 whole apply (see $OUT/tree.log)"
  log "tree ready: production patches + attn_rows fix + ladder patch + 0140 (whole)"
else
  git -C "$TREE" apply --include='zig/src/cuda/roce.zig' --include='zig/kernels/cuda/roce_gather.cu' "$P0140" >> "$OUT/tree.log" 2>&1 \
    || fail "0140 roce files from $P0140 (see $OUT/tree.log)"
  # TF_INKLING2_ROCE_ONE_RAIL_BYTES registry row (0140's environment.zig hunk, re-anchored after
  # TF_INKLING2_TOPK_EXCHANGE which the production base has; see header note). Exact row text is
  # lifted from the patch itself so it cannot drift from 0140's own wording.
  python3 - "$TREE/zig/src/platform/environment.zig" "$P0140" >> "$OUT/tree.log" 2>&1 <<'PYEOF' \
    || fail "0140 environment row insert (see $OUT/tree.log)"
import sys
env_p, patch_p = sys.argv[1], sys.argv[2]
row = None
for line in open(patch_p, errors="replace"):
    if line.startswith("+") and '.name = "TF_INKLING2_ROCE_ONE_RAIL_BYTES"' in line:  # the registry row, not roce.zig's read() call
        row = line[1:]; break
assert row, "0140 row not found in patch"
lines = open(env_p).read().splitlines(keepends=True)
assert not any('"TF_INKLING2_ROCE_ONE_RAIL_BYTES"' in l for l in lines), "row already present"
for i, l in enumerate(lines):
    if '"TF_INKLING2_TOPK_EXCHANGE"' in l and ".name =" in l:
        lines.insert(i + 1, row); break
else:
    raise SystemExit("TOPK_EXCHANGE anchor not found in environment.zig")
open(env_p, "w").write("".join(lines))
print("0140 env row inserted after TF_INKLING2_TOPK_EXCHANGE")
PYEOF
  log "tree ready: production patches + attn_rows fix + ladder patch + 0140 roce files + env row"
fi
grep -q 'stripesFor' "$TREE/zig/src/cuda/roce.zig" && grep -q 'TF_INKLING2_ROCE_ONE_RAIL_BYTES' "$TREE/zig/src/platform/environment.zig" \
  || fail "0140 symbols (stripesFor / env row) not in tree after apply (see $OUT/tree.log)"

# 2. Build tf-cuda-test BEFORE the idle gate (production still serving; this is the slow step).
#    prepare.sh's build stage is the reference: zig 0.17.0 aarch64 tarball verified by ZIG_SHA256,
#    `zig build -Dnvcc=/usr/local/cuda/bin/nvcc -Doptimize=fast ... fatbins native`. Here the target
#    is compile-cuda-tests (+ the default-step install so zig-out/bin/tf-cuda-test exists).
BUILD_CMD='trap "chown -R \$(stat -c %u:%g /tree/.git) /tree" EXIT; set -e; if [ ! -x /opt/zig/zig ]; then curl -fsSL -o /tmp/zig.tar.xz "https://ziglang.org/download/${ZIG_VERSION}/zig-aarch64-linux-${ZIG_VERSION}.tar.xz" && echo "${ZIG_SHA256}  /tmp/zig.tar.xz" | sha256sum -c - && mkdir -p /opt/zig && tar -xJf /tmp/zig.tar.xz -C /opt/zig --strip-components=1 && rm /tmp/zig.tar.xz; fi; cd /tree && ZIG_GLOBAL_CACHE_DIR=/tree/.zig-global-cache /opt/zig/zig build -Dnvcc=/usr/local/cuda/bin/nvcc -Doptimize=fast compile-cuda-tests && ZIG_GLOBAL_CACHE_DIR=/tree/.zig-global-cache /opt/zig/zig build -Dnvcc=/usr/local/cuda/bin/nvcc -Doptimize=fast && test -x /tree/zig-out/bin/tf-cuda-test'
case "$BUILDER" in
  docker)
    command -v docker >/dev/null || fail "no docker on PATH (set BUILDER=host to build on the head)"
    docker image inspect "$BASE_IMAGE" >/dev/null 2>&1 || { log "pulling $BASE_IMAGE"; docker pull "$BASE_IMAGE" >> "$OUT/build.log" 2>&1 || fail "docker pull $BASE_IMAGE (see $OUT/build.log)"; }
    # ZIG_VERSION/ZIG_SHA256 ride in via -e so BUILD_CMD stays validatable with bash -n (no host expansion).
    docker run --rm --network host -e ZIG_VERSION="$ZIG_VERSION" -e ZIG_SHA256="$ZIG_SHA256" \
      -v "$TREE:/tree:rw" --entrypoint /bin/bash "$BASE_IMAGE" -c "$BUILD_CMD" > "$OUT/build.log" 2>&1 \
      || fail "docker zig build compile-cuda-tests (see $OUT/build.log)"
    ;;
  host)
    NVCC=${NVCC:-/usr/local/cuda/bin/nvcc}; ZIG=${ZIG:-zig}
    command -v "$NVCC" >/dev/null || fail "no nvcc at $NVCC (set NVCC=...)"
    command -v "$ZIG" >/dev/null || fail "no zig at $ZIG (set ZIG=...)"
    ( cd "$TREE" && ZIG_GLOBAL_CACHE_DIR="$TREE/.zig-global-cache" "$ZIG" build -Dnvcc="$NVCC" -Doptimize=fast compile-cuda-tests \
      && ZIG_GLOBAL_CACHE_DIR="$TREE/.zig-global-cache" "$ZIG" build -Dnvcc="$NVCC" -Doptimize=fast \
      && test -x zig-out/bin/tf-cuda-test ) > "$OUT/build.log" 2>&1 \
      || fail "host zig build compile-cuda-tests (see $OUT/build.log)"
    ;;
  *) fail "unknown BUILDER=$BUILDER (want docker|host)" ;;
esac
cp "$TREE/zig-out/bin/tf-cuda-test" "$W/tf-cuda-test" || fail "cp tf-cuda-test to $W (see $OUT/build.log)"
chmod +x "$W/tf-cuda-test"
log "built $W/tf-cuda-test ($(stat -c %s "$W/tf-cuda-test") bytes, sha256 $(sha256sum "$W/tf-cuda-test" | cut -d' ' -f1))"

# 2a. libnccl.so.2 for the HOST-run tf-cuda-test, extracted from the production image BEFORE the idle
#     gate (production still serving). Neither Spark host has a host libnccl (checked 2026-12-10:
#     ldconfig/dpkg empty; out-20261210T005013Z died NcclUnavailable on both ranks) -- the production
#     image carries /usr/lib/aarch64-linux-gnu/libnccl.so.2 -> libnccl.so.2.30.7. Step 2b ships this
#     copy to both ranks (sha256-verified); ladder.sh launches with LD_LIBRARY_PATH=$TESTLIB.
command -v docker >/dev/null || fail "no docker on PATH: cannot extract libnccl.so.2 from $PROD_IMAGE (needed even with BUILDER=host)"
docker image inspect "$PROD_IMAGE" >/dev/null 2>&1 \
  || fail "production image $PROD_IMAGE not present on this host -- cannot extract libnccl.so.2 from it (start production first, or set PROD_IMAGE=...)"
mkdir -p "$W/nccl"
docker run --rm --entrypoint sh -v "$PWD/$W/nccl:/out" "$PROD_IMAGE" -c 'cp -L /usr/lib/aarch64-linux-gnu/libnccl.so.2 /out/' > "$OUT/nccl.log" 2>&1 \
  || fail "extract libnccl.so.2 from $PROD_IMAGE (see $OUT/nccl.log)"
[[ -s "$W/nccl/libnccl.so.2" ]] || fail "extracted $W/nccl/libnccl.so.2 is missing/empty (see $OUT/nccl.log)"
chown "$(id -u):$(id -g)" "$W/nccl/libnccl.so.2" || fail "chown $W/nccl/libnccl.so.2 back to $(id -un)"
NCCL_SHA=$(sha256sum "$W/nccl/libnccl.so.2" | cut -d' ' -f1)
log "libnccl.so.2 from $PROD_IMAGE: $(stat -c %s "$W/nccl/libnccl.so.2") bytes, sha256 $NCCL_SHA (ships to $TESTLIB/libnccl.so.2 on both ranks in 2b)"

# 2b. Pre-flight that needs no GPU, still before the idle gate: rank 0 must bind MASTER_ADDR (see step 6),
#     and the binary + libnccl.so.2 must reach both ranks (scp is cheap; do not spend the stopped window on it).
ip -o -4 addr show 2>/dev/null | awk '{ split($4, x, "/"); print x[1] }' | grep -qxF "$MASTER_ADDR" \
  || fail "MASTER_ADDR=$MASTER_ADDR is not a local address of this host (rank 0 binds NCCL_COMM_ID on it); set MASTER_ADDR in .env to this Spark's fabric address"
for t in "$SPARK0" "$SPARK1"; do
  ssh -o ConnectTimeout=10 -o BatchMode=yes "$t" "mkdir -p $TESTLIB" >> "$OUT/tree.log" 2>&1 || fail "mkdir $TESTLIB on $t"
  scp -o ConnectTimeout=10 -o BatchMode=yes "$W/nccl/libnccl.so.2" "$t:$TESTLIB/libnccl.so.2" > "$OUT/scp-nccl-$(echo "$t" | tr -c 'a-zA-Z0-9' '_').log" 2>&1 \
    || fail "scp libnccl.so.2 to $t:$TESTLIB/ (see $OUT/scp-nccl-*.log)"
  scp -o ConnectTimeout=10 -o BatchMode=yes "$W/tf-cuda-test" "$t:$HOME/tf-cuda-test" > "$OUT/scp-$(echo "$t" | tr -c 'a-zA-Z0-9' '_').log" 2>&1 \
    || fail "scp tf-cuda-test to $t (see $OUT/scp-*.log)"
  ssh -o ConnectTimeout=10 -o BatchMode=yes "$t" "chmod +x \$HOME/tf-cuda-test" >> "$OUT/tree.log" 2>&1 || fail "chmod tf-cuda-test on $t"
done
want=$(sha256sum "$W/tf-cuda-test" | cut -d' ' -f1)
for t in "$SPARK0" "$SPARK1"; do
  got=$(ssh -o ConnectTimeout=10 -o BatchMode=yes "$t" "sha256sum \$HOME/tf-cuda-test" 2>/dev/null | cut -d' ' -f1)
  [[ "$got" == "$want" ]] || fail "tf-cuda-test on $t differs from built bytes (sha256 $got != $want)"
done
for t in "$SPARK0" "$SPARK1"; do
  got=$(ssh -o ConnectTimeout=10 -o BatchMode=yes "$t" "sha256sum $TESTLIB/libnccl.so.2" 2>/dev/null | cut -d' ' -f1)
  [[ "$got" == "$NCCL_SHA" ]] || fail "libnccl.so.2 on $t missing/differs (sha256 ${got:-missing} != $NCCL_SHA); it ships before the idle gate -- refusing to spend the window"
done
log "tf-cuda-test on both ranks verified (sha256 $want)"
log "libnccl.so.2 on both ranks verified at $TESTLIB/libnccl.so.2 (sha256 $NCCL_SHA)"

# 3. Wait for production idle: requests_running 0 for 60 s (run.sh's idle_gate, window-0127 verbatim).
quiet=0; waited=0
while (( quiet < 60 )); do
  if healthy && [[ "$(running)" == 0 ]]; then quiet=$((quiet + 5)); else quiet=0; fi
  (( waited >= ${IDLE_WAIT:-21600} )) && { log "production never idle for 60 s in ${IDLE_WAIT:-21600} s: not stopping it"; exit 3; }
  sleep 5; waited=$((waited + 5))
done
log "production idle (requests_running 0 for 60 s)"

# 4. Stop production (rank 0 + every worker). From here the EXIT trap restarts it whatever happens.
STOPPED=1
./stop.sh > "$OUT/stop.log" 2>&1; src=$?
log "stop.sh rc=$src (see $OUT/stop.log)"
if healthy; then log "production still healthy after stop.sh: not running the ladder on a busy GPU"; exit 1; fi

# 5+6. Ladder (binary already on both ranks, MASTER_ADDR already proven local above).
rc=0
if [[ $# -ge 1 ]]; then ARMS=("$@"); else ARMS=(both railA railB thr4096 thr73728 thr1048576 both-skew5 thr73728-skew5 railA-skew5); fi
log "running ladder arms: ${ARMS[*]} (out: $OUT)"
SPARK0="$SPARK0" SPARK1="$SPARK1" HCA_A="$HCA_A" HCA_B="$HCA_B" TESTLIB="$TESTLIB" OUT="$PWD/$OUT" \
  bash "$W/ladder.sh" "${ARMS[@]}" > "$OUT/ladder.log" 2>&1; lrc=$?
if (( lrc == 0 )); then log "ladder.sh rc=0 (see $OUT/ladder.log; SCORE.md in $OUT)"
else log "ladder.sh FAILED rc=$lrc (see $OUT/ladder.log) -- an every-arm-failed run is not scored (ladder.sh writes no SCORE.md then); production restart follows"; rc=$lrc; fi
grep -E "WARNING|mismatch|take one stripe" "$OUT/ladder.log" | head -20 || true

restart_prod; rrc2=$?
log "window-ladder done rc=$rc restart_rc=$rrc2 (score: $OUT/SCORE.md)"
(( rc == 0 && rrc2 == 0 )) && exit 0
exit 1
