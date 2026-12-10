// dec_insitu (2026-12-05, extended 2026-12-08 for patch 0127): tools/dec_ring/dec_price.cpp, extended to price the
// EXL3 grouped decode kernels the way production launches them and to reproduce what runs beside them. Same plans
// as dec_price: each timed call uses the next of NPLAN plans with its own random D-expert set out of 384 (cold
// weights), rows sharing a D-expert pool.
//
// Differences from dec_price (all switchable, so dec_price's numbers can be reproduced with SK=4 TIMING=chain):
//   SK=prod|1|2|4   gate/up split-k. prod (default) = experts.zig runMaybeBf16's g_sk_override: 1 at R >= 2, 2 at R = 1.
//                   dec_price always used 4 (exl3_experts.zig plan()'s default without the override).
//   DN1=prod|dec    down at R = 1: prod (default) = core's tf_exl3_grouped_1 (128 columns, unswapped), as experts.zig
//                   only puts tf_exl3_grouped_dec_1t on down for rows > 1; dec = tf_exl3_grouped_dec_1t anyway.
//   TIMING=ev|chain ev (default): an event pair around each expert launch, mean of the per-call times (min over 3
//                   trials); chain: back-to-back launches over one event pair (dec_price's method).
//   SIDE=none       nothing beside the expert kernel (default)
//        pf:B:MB    a side stream runs aux_l2_prefetch (production's tf_ink2_l2_prefetch, B blocks) over MB cold MB,
//                   forked right before each expert launch (concurrent, as a side-stream stage that overlaps)
//        pfseq:B:MB the same prefetch on the main stream right before each expert launch, outside the timed window:
//                   tests whether bulk-prefetch traffic outlives its kernel
//        rd:B:MB    a side stream streams MB of cold memory with B blocks of plain loads (a DRAM competitor)
//   PRE=MB          a full-grid stream read of MB cold MB on the main stream before each call (untimed; a q8-like
//                   projection before the experts)
//   DSPREAD=v       plan pl takes D + (pl % (2v + 1)) - v distinct experts (clamped to [8, 8R]): the same mean D,
//                   spread per call as production's layers and calls spread it (wave steps make cost non-linear in D)
//   LAYERS=n        n copies of the 384-expert weights (n x the address footprint, as production's 48 layers spread
//                   theirs); plan pl reads copy pl % n. Mind free memory: production shares it.
//   NPLAN=24 REPS=8 TRIALS=3 (2026-12-05: each row also prints the median and every trial's mean, after GB/s;
//                   us/call stays the min over trials, as before)
//
// 2026-12-08 extension for 0127 (runs/impl-20261206/NOTES-0127.md, patch 0127; todo.md queue item 2):
//   ROUTES=a,b,...  decode routes compared in ONE run, each timed on the same plans/weights/events:
//                   prod  production today: cp.async ring, grid item-x/block-y for down and DEC_SWAP's
//                         item-y/block-x (*_si for gate/up, plain dec_1t for down rows>1; grouped_1 at R=1 down)
//                   ldg   TF_INKLING2_EXL3_LDG=1 alone: *_ldg / *_ldg_si, production grids
//                   swz2  TF_INKLING2_EXL3_SWZ=2 alone: *_1z / *_1z_si, grid block-x/zz-y/item-z
//                   ldgswz both 0127 flags: *_1z_ldg / *_1z_ldg_si
//                   Default ROUTES=prod,ldg,swz2 (the three the queue names). Missing 0127 symbols (a fatbin built
//                   without the patch) are reported as "absent" and skipped, never fatal -- except that an arm
//                   cannot be timed or byte-compared without its kernel, so the run says so loudly.
//   CHECK=1         (default with ROUTES) byte-compare every route's z against prod, per plan, for every cell --
//                   including a forced gu:K2:25:4 four-row gate/up cell (the 0118 gu:4:25:4 shape) even when it is
//                   not in the cell list. Only the words the kernel is defined to write for that plan are
//                   compared (2026-12-09 fix): dec_body/grouped_body write z[((mat*sk+split)*P + r)*n + col] for
//                   each live member row r, so slices beyond mats*sk (the allocation is sized for sk<=4) stay
//                   poisoned on both sides and are never compared. Both buffers get the SAME poison, written
//                   with cuMemsetD8Async on the launch stream st (cuMemsetD8 goes through the legacy default
//                   stream, which does not order against the CU_STREAM_NON_BLOCKING st -- that race, plus the
//                   sk<=4 tail compare, produced all 3600 false mismatches in out-n127/run.log). A live word
//                   left at poison by one side is a one-sided-write mismatch. Per cell a prod-vs-prod
//                   self-check runs first (and verifies prod wrote every live word); a self-mismatch aborts
//                   the cell as harness nondeterminism (exit 4 at the end) without charging any route.
//                   First mismatch per launch (route, cell, plan, byte offset, both words) prints; the run
//                   exits 3 if any route mismatch was counted. R=1 downs (grouped_1) run the same kernel on
//                   every route and are compared over the same live-word definition.
//   WEIGHTS=x1|x4   production call frequency: buckets-0098-x{1,4}.json (calls x mean_us per (kernel,k2,R)) is
//                   baked into kWeights below (u1000 s of expert time per bucket). For each bucket the bench
//                   cell it maps to is bracketed at that R (D-model: x1 R2 12.8/R3 17.7/R4 21.6/R5 24.5, x4 R4 24.9,
//                   as in stages_score.py) and the route's ratio on that cell weights the bucket. Prints, per
//                   case x route, the production-weighted expert-time delta vs prod and the 0127 verdict:
//                   ADVANCE iff delta <= -2% with zero byte mismatches (NOTES-0127 kill rule), per case.
//                   WEIGHTS=none (or cells that do not cover a bucket) skips it.
//   INTERLEAVE=0|1  separate arm for todo.md "Replay column-interleaved EXL3 gate/up tiles": when INTERLEAVE=1
//                   the gate/up weights are ALSO built in the column-interleaved layout (corresponding packed
//                   gate and up tiles together: expert-strided blocks of 64 columns, gate block then up block)
//                   and timed as route "prod-ilv" on the prod kernel. Byte-compare: z must still match
//                   prod (same values, same sums -- only the physical addresses differ). INTERLEAVE=1 implies
//                   route prod-ilv is appended for gate/up cells.
//                   2026-12-09 correction: that byte-equality claim was WRONG for the existing kernel, so the
//                   arm's definition changed. dec_body addresses an expert tensor as
//                   T + kt*(ntiles*TW) + nt*TW with ONE table pointer per (mat, expert); column-block
//                   interleaving (gate block b adjacent to up block b, blocks in kt-major sub-runs) is not of
//                   that form for any single T, so no packing of it reads byte-equal through dec_1t_si.
//                   (The 2026-12-08 packing also had a words-for-bytes factor of 4 in its block size and
//                   sliced the kt-major tensor linearly, which is not a column block at all.) prod-ilv is now
//                   the expressible placement-only proxy: per expert, the gate tensor immediately followed by
//                   the up tensor in ONE allocation (tables point inside it). That is byte-equal by
//                   construction and CHECK verifies it; it does NOT test 64-column tile interleaving, which
//                   needs a dec_body variant with a block stride (kernel work, not harness work). The
//                   packed copy is built only after the separate-layout prod/routes are checked and timed,
//                   per layer freeing that layer's separate buffers, so peak weight memory is one layout
//                   (57 GiB = 61 GB at gu k2=6 LAYERS=40) instead of two (114 GiB = 122 GB, which OOM-killed the
//                   2026-12-09 INTERLEAVE=1 run at its first gu k2=6 cell).
//   Default cell set (no CELL args): the recorded x1/x4 shapes at their D-model Ds, both bracket Ds where the
//   model sits between measured cells (as stages.sh did), R=1 exact D=8. With CELL args, only those cells run
//   (CHECK/INTERLEAVE/WEIGHTS still apply; WEIGHTS then covers only buckets its cells bracket).
// usage: dec_insitu EXPERTS.fatbin AUX.fatbin [CELL...]   CELL = gu:K2:D:R | dn:K2:D:R  (8 <= D <= 8R, R <= 8)
// build (production's image, on the head; see README-0127.md in this directory):
//   nvcc -fatbin -O3 --expt-relaxed-constexpr -I$TREE/zig/kernels/cuda -gencode=arch=compute_121,code=sm_121 \
//     $TREE/zig/kernels/cuda/exl3_experts.cu -o exl3_experts.fatbin
//   nvcc -fatbin -O3 -gencode=arch=compute_121,code=sm_121 aux.cu -o aux.fatbin
//   g++ -O2 -std=c++17 -I/usr/local/cuda/include dec_insitu.cpp -L/usr/local/cuda/lib64 -lcuda -o dec_insitu
#include <cuda.h>
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <numeric>
#include <random>
#include <string>
#include <tuple>
#include <vector>
#define CK(x) do { CUresult r_ = (x); if (r_ != CUDA_SUCCESS) { const char* s; cuGetErrorString(r_, &s); fprintf(stderr, "%s:%d %s: %s\n", __FILE__, __LINE__, #x, s); exit(2); } } while (0)
struct GroupedArgs { CUdeviceptr x0, x1, tp0, tp1, k2_0, k2_1, uids, ucount, members, z; int k, n, p, sk, maxm, slots, nexp_max, mats, ns, standard, skip; };
static std::mt19937_64 rng(42);
static CUdeviceptr dalloc(size_t n) { CUdeviceptr p; CK(cuMemAlloc(&p, n < 256 ? 256 : n)); return p; }
template <class T> static CUdeviceptr up(const std::vector<T>& v) { CUdeviceptr p = dalloc(v.size() * sizeof(T)); CK(cuMemcpyHtoD(p, v.data(), v.size() * sizeof(T))); return p; }
static void fillRand(CUdeviceptr p, size_t bytes) { std::vector<uint32_t> h(bytes / 4); for (auto& w : h) w = (uint32_t)rng(); CK(cuMemcpyHtoD(p, h.data(), bytes)); }
static void fillHalves(CUdeviceptr p, size_t n) {  // fp16 in [-0.5, 0.5)
  std::vector<uint16_t> h(n); std::uniform_real_distribution<float> u(-0.5f, 0.5f);
  for (auto& x : h) { float f = u(rng); uint32_t b; memcpy(&b, &f, 4); int e = ((b >> 23) & 0xff) - 112; x = (b >> 16 & 0x8000) | (e <= 0 ? 0 : (e << 10) | ((b >> 13) & 0x3ff)); }
  CK(cuMemcpyHtoD(p, h.data(), n * 2)); }
static std::string envs(const char* k, const char* d) { const char* v = getenv(k); return v && *v ? v : d; }
struct Plan { CUdeviceptr du, dc, dm; int items; int layer; std::vector<int> live; };  // live: sorted member rows the kernel writes

// Byte-check poison: both buffers get the same pattern, so an unwritten live word reads 0xA5A5A5A5 on both sides
// and a one-sided write shows as float-vs-poison. (A real sum colliding with this exact NaN bit pattern would
// false-flag; inputs/weights here keep sums finite and far from it.)
static const uint32_t kPoisonWord = 0xA5A5A5A5u;
// First differing live word (slices [0,slices) x rows `live`, ascending word order), or -1. *oneSided: a side is
// still at poison, i.e. one launch wrote the word and the other did not.
static long firstLiveBad(const std::vector<uint32_t>& av, const std::vector<uint32_t>& bv, const std::vector<int>& live,
                         int slices, int P, int n, bool* oneSided) {
  *oneSided = false;
  for (int s = 0; s < slices; ++s)
    for (int r : live)
      for (int col = 0; col < n; ++col) {
        size_t w = ((size_t)s * P + r) * n + col;
        if (av[w] != bv[w]) { *oneSided = av[w] == kPoisonWord || bv[w] == kPoisonWord; return (long)w; }
      }
  return -1;
}
static long firstLivePoison(const std::vector<uint32_t>& av, const std::vector<int>& live, int slices, int P, int n) {
  for (int s = 0; s < slices; ++s)
    for (int r : live)
      for (int col = 0; col < n; ++col) {
        size_t w = ((size_t)s * P + r) * n + col;
        if (av[w] == kPoisonWord) return (long)w;
      }
  return -1;
}

// One decode route: the kernel symbols for gate/up (si = shared-input, production's gate/up form) and down, and
// the grid mapping (which blockIdx dim carries item / 64-column block / zz), exactly as exl3_experts.zig launches
// them (swzGrid in the 0127 patch; prod = today's swap = item-y/block-x for gu and dn at R>1, see below).
struct Route {
  std::string name;
  const char *gu_si, *dn;   // null symbol name => kernel absent from the fatbin
  int grid;                 // 0: (x=item, y=block, z=zz)  1: (x=block, y=item, z=zz)  2: (x=block, y=zz, z=item)
};
// Production (no 0127): gate/up is tf_exl3_grouped_dec_1t_si and down (R>1) tf_exl3_grouped_dec_1t -- the _1t forms
// (grid 1) -- because handle A/B showed dec_1t_si ahead in production (FINDINGS via buckets: kernels are *_1t_si).
// Wait: FINDINGS buckets name tf_exl3_grouped_dec_1t_si / _1t, i.e. DEC_SWAP=1 in production. The 0127 patch's
// default SWZ is DEC_SWAP's value, so "prod" here is SWZ=1 (cp.async), ldg is SWZ=1+LDG, swz2 is SWZ=2 (cp.async).
// NOTE for the runner: if production's DEC_SWAP is 0 on the bench image, prod/ldg above must be the plain
// tf_exl3_grouped_dec_1{,_si} (grid 0) -- check the image's boot log line "TF_INKLING2_EXL3_DEC_SWAP" first
// (README-0127.md). The route table keeps both spellings visible so the swap is a one-line change.
static const Route kRoutes[] = {
  {"prod", "tf_exl3_grouped_dec_1t_si", "tf_exl3_grouped_dec_1t", 1},
  {"ldg", "tf_exl3_grouped_dec_1t_ldg_si", "tf_exl3_grouped_dec_1t_ldg", 1},
  {"swz2", "tf_exl3_grouped_dec_1z_si", "tf_exl3_grouped_dec_1z", 2},
  {"ldgswz", "tf_exl3_grouped_dec_1z_ldg_si", "tf_exl3_grouped_dec_1z_ldg", 2},
  {"prod-ilv", "tf_exl3_grouped_dec_1t_si", "tf_exl3_grouped_dec_1t", 1},  // gate/up only; interleaved tables
};

// Production weights: buckets-0098-x{1,4}.json, expert seconds per (case, gu, k2, R) = calls * mean_us / 1e6,
// scaled x1000 (so the table holds thousandths of a second, ~u1000s). Regenerate with the one-liner in
// README-0127.md; do not hand-edit. R=1 down buckets (grouped_1) are route-invariant and weight 1.0.
struct WBucket { int kase, gu, k2, R; double w; };
static const WBucket kWeights[] = {
  {0,1,6,1,15414.6},{0,0,6,1,36652.0},{0,1,4,1,45483.8},{0,0,8,1,14393.0},
  {0,1,6,5,88748.2},{0,0,6,5,165103.5},{0,1,4,5,261176.2},{0,0,8,5,86619.5},
  {0,1,6,6,23064.0},{0,0,6,6,44296.0},{0,1,4,6,69999.4},{0,0,8,6,22957.6},
  {0,1,6,2,106041.0},{0,0,6,2,207522.4},{0,1,4,2,331193.2},{0,0,8,2,100441.6},
  {0,1,6,3,309834.1},{0,0,6,3,588309.7},{0,1,4,3,943750.7},{0,0,8,3,293723.7},
  {0,1,6,4,240218.1},{0,0,6,4,454269.8},{0,1,4,4,722710.6},{0,0,8,4,231178.5},
  {0,1,6,7,4845.9},{0,0,6,7,10083.6},{0,1,4,7,15791.0},{0,0,8,7,5081.4},
  {0,1,6,8,12179.4},{0,0,6,8,22774.4},{0,1,4,8,35618.7},{0,0,8,8,11820.1},
  {1,1,6,1,6956.1},{1,0,6,1,16630.9},{1,1,4,1,21018.6},{1,0,8,1,6551.9},
  {1,1,6,2,19431.7},{1,0,6,2,36869.3},{1,1,4,2,59177.9},{1,0,8,2,17739.0},
  {1,1,6,8,75933.6},{1,0,6,8,144798.8},{1,1,4,8,227227.2},{1,0,8,8,74149.7},
  {1,1,6,5,20396.1},{1,0,6,5,38295.2},{1,1,4,5,60628.5},{1,0,8,5,19223.0},
  {1,1,6,6,11541.5},{1,0,6,6,22453.3},{1,1,4,6,35996.9},{1,0,8,6,11421.4},
  {1,1,6,7,5857.6},{1,0,6,7,11333.9},{1,1,4,7,16973.1},{1,0,8,7,5431.2},
  {1,1,6,4,1805913.8},{1,0,6,4,3454444.5},{1,1,4,4,5399913.3},{1,0,8,4,1708117.2},
  {1,1,6,3,19849.5},{1,0,6,3,37901.3},{1,1,4,3,59851.8},{1,0,8,3,18540.7},
};
// D(N) production model (ucount_fit; stages_score.py): distinct experts at decode rows R.
static double dModel(int kase, int R) {  // kase 0 = x1, 1 = x4
  if (R == 1) return 8.0;
  if (kase == 1 && R == 4) return 24.9;
  static const double x1d[] = {0, 8, 12.8, 17.7, 21.6, 24.5, 26.5, 28.0, 29.0};
  return x1d[R];  // R>=6: FINDINGS band 23-26 at R=5, concave; brackets below span it
}

static CUfunction tryFn(CUmodule m, const char* name) {
  CUfunction f = nullptr;
  if (cuModuleGetFunction(&f, m, name) != CUDA_SUCCESS) return nullptr;
  return f;
}
static std::vector<std::string> splitCsv(const std::string& s) {
  std::vector<std::string> out; size_t at = 0;
  while (at <= s.size()) { size_t c = s.find(',', at); out.push_back(s.substr(at, c == std::string::npos ? std::string::npos : c - at)); if (c == std::string::npos) break; at = c + 1; }
  return out;
}

int main(int argc, char** argv) {
  if (argc < 3) { fprintf(stderr, "usage: %s EXPERTS.fatbin AUX.fatbin [CELL...]\n", argv[0]); return 2; }
  struct Cell { bool gu; int k2, D, R; };
  std::vector<Cell> cells;
  for (int i = 3; i < argc; ++i) {
    char pj[8]; int k2, d, r;
    if (sscanf(argv[i], "%2s:%d:%d:%d", pj, &k2, &d, &r) == 4 && d >= 8 && r >= 1 && r <= 8 && d <= 8 * r && (k2 == 4 || k2 == 6 || k2 == 8))
      cells.push_back({pj[0] == 'g', k2, d, r});
    else { fprintf(stderr, "bad cell %s\n", argv[i]); return 2; }
  }
  const std::string SK = envs("SK", "prod"), DN1 = envs("DN1", "prod"), TIMING = envs("TIMING", "ev"), SIDE = envs("SIDE", "none");
  const std::string ROUTES = envs("ROUTES", "prod,ldg,swz2"), WEIGHTS = envs("WEIGHTS", "x1,x4");
  const bool CHECK = envs("CHECK", "1") != "0", INTERLEAVE = envs("INTERLEAVE", "0") == "1";
  const int LAYERS = std::max(1, atoi(envs("LAYERS", "40").c_str())), DSPREAD = atoi(envs("DSPREAD", "0").c_str()), PRE = atoi(envs("PRE", "0").c_str()),
            NPLAN = atoi(envs("NPLAN", "24").c_str()), reps = atoi(envs("REPS", "8").c_str()),
            TRIALS = std::max(1, atoi(envs("TRIALS", "3").c_str()));
  // Default cell set: the recorded x1/x4 shapes at their D-model Ds (bracketing Ds as stages.sh did), R=1 exact.
  if (cells.empty()) {
    for (int kase = 0; kase < 2; ++kase)
      for (int gu = 1; gu >= 0; --gu)
        for (int k2 : (gu ? std::vector<int>{4, 6} : std::vector<int>{6, 8}))
          for (int R = 1; R <= 6; ++R) {
            if (R == 1) { cells.push_back({gu == 1, k2, 8, 1}); continue; }
            double d = dModel(kase, R);
            int lo = (int)std::floor(d), hi = (int)std::ceil(d);
            lo = std::max(8, std::min(8 * R, lo)); hi = std::max(8, std::min(8 * R, hi));
            cells.push_back({gu == 1, k2, lo, R});
            if (hi != lo) cells.push_back({gu == 1, k2, hi, R});
          }
    // dedupe (x1/x4 share most brackets)
    std::sort(cells.begin(), cells.end(), [](const Cell& a, const Cell& b) { return std::tie(a.gu, a.k2, a.R, a.D) < std::tie(b.gu, b.k2, b.R, b.D); });
    cells.erase(std::unique(cells.begin(), cells.end(), [](const Cell& a, const Cell& b) { return a.gu == b.gu && a.k2 == b.k2 && a.R == b.R && a.D == b.D; }), cells.end());
  }
  // The four-row gate/up shape that exposed 0118 (gu:4:25:4): always byte-checked, timed only if listed or default.
  const Cell kGate4{true, 4, 25, 4};
  char skind[16] = "none"; int sblocks = 0, smb = 0;
  if (SIDE != "none" && sscanf(SIDE.c_str(), "%15[a-z]:%d:%d", skind, &sblocks, &smb) != 3) { fprintf(stderr, "bad SIDE %s\n", SIDE.c_str()); return 2; }
  const std::string sk_ = skind;
  CK(cuInit(0)); CUdevice dev; CK(cuDeviceGet(&dev, 0)); CUcontext ctx; CK(cuDevicePrimaryCtxRetain(&ctx, dev)); CK(cuCtxSetCurrent(ctx));
  size_t fr, tot; CK(cuMemGetInfo(&fr, &tot));
  CUmodule mod, aux; CK(cuModuleLoad(&mod, argv[1])); CK(cuModuleLoad(&aux, argv[2]));

  // Resolve routes. prod (and grouped_1 for R=1 downs) must exist; 0127 routes report absent and drop out.
  struct RRoute { Route r; CUfunction f_gu, f_dn; bool present; };
  std::vector<RRoute> routes;
  CUfunction f_g1 = tryFn(mod, "tf_exl3_grouped_1");
  if (!f_g1) { fprintf(stderr, "fatal: tf_exl3_grouped_1 missing from %s (wrong fatbin)\n", argv[1]); return 2; }
  CUfunction f_pf = tryFn(aux, "aux_l2_prefetch"), f_rd = tryFn(aux, "aux_stream_read");
  if (!f_pf || !f_rd) { fprintf(stderr, "fatal: aux.fatbin missing aux kernels (run aux.cu through nvcc, see README-0127.md)\n"); return 2; }
  for (const std::string& nm : splitCsv(ROUTES)) {
    const Route* rp = nullptr;
    for (const auto& r : kRoutes) if (nm == r.name) rp = &r;
    if (!rp) { fprintf(stderr, "bad ROUTES entry %s (want prod|ldg|swz2|ldgswz|prod-ilv)\n", nm.c_str()); return 2; }
    RRoute rr{*rp, tryFn(mod, rp->gu_si), tryFn(mod, rp->dn), false};
    rr.present = rr.f_gu != nullptr && rr.f_dn != nullptr;
    if (!rr.present) printf("# route %-8s ABSENT from fatbin (gu=%s dn=%s) -- skipped; build exl3_experts.cu with the 0127 patch to time it\n",
                            rp->name.c_str(), rr.f_gu ? "ok" : "MISSING", rr.f_dn ? "ok" : "MISSING");
    routes.push_back(rr);
  }
  if (INTERLEAVE && std::none_of(routes.begin(), routes.end(), [](const RRoute& r) { return r.r.name == "prod-ilv"; })) {
    const Route* rp = nullptr;
    for (const auto& r : kRoutes) if (r.name == "prod-ilv") rp = &r;
    RRoute rr{*rp, tryFn(mod, rp->gu_si), tryFn(mod, rp->dn), false};
    rr.present = rr.f_gu != nullptr && rr.f_dn != nullptr;
    routes.push_back(rr);
  }
  const RRoute* prod = nullptr;
  for (const auto& r : routes) if (r.r.name == "prod") prod = &r;
  if (!prod || !prod->present) { fprintf(stderr, "fatal: route prod unavailable (need tf_exl3_grouped_dec_1t{,_si} in the fatbin)\n"); return 2; }

  CUstream st, side; CK(cuStreamCreate(&st, CU_STREAM_NON_BLOCKING)); CK(cuStreamCreate(&side, CU_STREAM_NON_BLOCKING));
  CUevent fork; CK(cuEventCreate(&fork, CU_EVENT_DISABLE_TIMING));
  const int E = 384, slots = 8, M = 16, maxrows = 8, maxP = maxrows * slots;
  const size_t pool = (size_t)1 << 30;
  CUdeviceptr cold = (sk_ != "none" || PRE > 0) ? dalloc(pool) : 0, sink = dalloc(256);
  if (cold) CK(cuMemsetD8Async(cold, 0x5a, pool, st));  // on st: the legacy-default-stream cuMemsetD8 does not order vs st
  size_t cold_at = 0;
  auto coldNext = [&](size_t bytes) { if (cold_at + bytes > pool) cold_at = 0; CUdeviceptr p = cold + cold_at; cold_at += (bytes + 4095) / 4096 * 4096; return p; };
  printf("# dec_insitu0127 SK=%s DN1=%s TIMING=%s SIDE=%s PRE=%d DSPREAD=%d LAYERS=%d NPLAN=%d REPS=%d ROUTES=%s CHECK=%d INTERLEAVE=%d WEIGHTS=%s (free %.1f of %.1f GiB)\n",
         SK.c_str(), DN1.c_str(), TIMING.c_str(), SIDE.c_str(), PRE, DSPREAD, LAYERS, NPLAN, reps, ROUTES.c_str(), CHECK ? 1 : 0, INTERLEAVE ? 1 : 0,
         WEIGHTS.c_str(), fr / 1073741824.0, tot / 1073741824.0);
  if (INTERLEAVE) printf("# INTERLEAVE: prod-ilv = per-expert gate tensor immediately followed by up tensor in one allocation (byte-equal by construction). True 64-column tile interleaving is NOT tested: dec_body's T + kt*ntiles*TW + nt*TW addressing cannot express it (see README-0127.md).\n");
  printf("%-8s %2s %3s %3s %5s %-22s %8s %3s  %9s %8s\n", "proj", "k2", "D", "R", "items", "route/kernel", "us/call", "sk", "GB/s", "med");
  std::vector<CUevent> ev(2 * NPLAN * reps + 2);
  for (auto& e : ev) CK(cuEventCreate(&e, 0));

  // cell_us[(gu,k2,D,R)] -> route name -> us/call (min over trials, as before). Feeds the weighted verdict.
  std::map<std::tuple<bool,int,int,int>, std::map<std::string,double>> cell_us;
  long mismatches = 0, harness_failures = 0;

  auto runCell = [&](const Cell& c, bool forceCheckOnly) {
    const bool gu = c.gu; const int k2 = c.k2, D = c.D, R = c.R;
    const int k = gu ? 4608 : 1152, n = gu ? 1152 : 4608, mats = gu ? 2 : 1;
    int sk = 1;
    if (gu) sk = SK == "prod" ? (R >= 2 ? 1 : 2) : atoi(SK.c_str());
    const bool g1 = !gu && R == 1 && DN1 == "prod";
    const size_t words = (size_t)(k / 16) * (n / 16) * 4 * k2, ebytes = words * 4;
    std::vector<CUdeviceptr> t(mats * LAYERS); std::vector<CUdeviceptr> tp0v(LAYERS), tp1v(LAYERS);
    for (int L = 0; L < LAYERS; ++L) {
      std::vector<long long> tp[2];
      for (int m = 0; m < mats; ++m) { CUdeviceptr b = t[L * mats + m] = dalloc(ebytes * E); fillRand(b, ebytes * E); for (int e = 0; e < E; ++e) tp[m].push_back((long long)(b + (size_t)e * ebytes)); }
      tp0v[L] = up(tp[0]); tp1v[L] = up(mats == 2 ? tp[1] : tp[0]);
    }
    // Packed gate/up buffers (prod-ilv, INTERLEAVE): built LATER, after the separate-layout routes are
    // checked and timed, by converting layer by layer and freeing each layer's separate buffers as its
    // packed copy lands (see the interleaved phase below). Holding both layouts for all LAYERS at once is
    // what OOM-killed the 2026-12-09 run (gu k2=6: 2 x 57 GiB of weights vs 112.7 GiB free).
    std::vector<CUdeviceptr> ilv_t; std::vector<CUdeviceptr> itp0v(LAYERS), itp1v(LAYERS);
    CUdeviceptr k2s = up(std::vector<int>(E, k2));
    CUdeviceptr x0 = dalloc((size_t)maxP * k * 2), x1 = dalloc((size_t)maxP * k * 2); fillHalves(x0, (size_t)maxP * k); fillHalves(x1, (size_t)maxP * k);
    CUdeviceptr z = dalloc((size_t)mats * 4 * maxP * n * 4);
    CUdeviceptr zref = dalloc((size_t)mats * 4 * maxP * n * 4);
    const int P = R * slots, nx = std::min(P, E + 1) + P / M;
    std::vector<Plan> plans;
    for (int pl = 0; pl < NPLAN; ++pl) {
      std::vector<int> all(E); std::iota(all.begin(), all.end(), 0); std::shuffle(all.begin(), all.end(), rng);
      const int Dp = std::max(8, std::min(8 * R, D + (DSPREAD ? pl % (2 * DSPREAD + 1) - DSPREAD : 0)));
      std::vector<int> poolv(all.begin(), all.begin() + Dp);
      std::vector<std::vector<int>> by(E);
      for (int r = 0; r < R; ++r) for (int s = 0; s < slots; ++s) by[poolv[(r * slots + s) % Dp]].push_back(r * slots + s);
      std::vector<int> uids, members;
      for (int e = 0; e < E; ++e) for (size_t f0 = 0; f0 < by[e].size(); f0 += M) { int cnt = (int)std::min<size_t>(M, by[e].size() - f0);
        uids.insert(uids.end(), {e, (int)members.size(), cnt}); for (int m = 0; m < cnt; ++m) members.push_back(by[e][f0 + m]); }
      const int items = (int)(uids.size() / 3);
      // Live rows for the byte check, exactly dec_body's write condition: real items only (padding items have
      // e == skip / cnt == 0; an item whose first member is -1 writes nothing), member rows >= 0.
      std::vector<int> live;
      for (int u = 0; u < items; ++u) {
        int e = uids[3 * u], first = uids[3 * u + 1], cnt = uids[3 * u + 2];
        if (e == E || cnt <= 0 || members[first] < 0) continue;
        for (int m = 0; m < cnt; ++m) if (members[first + m] >= 0) live.push_back(members[first + m]);
      }
      std::sort(live.begin(), live.end());
      live.erase(std::unique(live.begin(), live.end()), live.end());
      while ((int)uids.size() < 3 * nx) uids.insert(uids.end(), {E, 0, 0});
      members.resize(std::max<size_t>(members.size(), P), -1);
      plans.push_back({up(uids), up(std::vector<int>{items}), up(members), items, pl % LAYERS, live});
    }
    auto launchRoute = [&](const RRoute& rr, const Plan& pl, CUdeviceptr zt, bool interleaved) {
      CUdeviceptr tp0 = interleaved ? itp0v[pl.layer] : tp0v[pl.layer];
      CUdeviceptr tp1 = interleaved ? itp1v[pl.layer] : tp1v[pl.layer];
      GroupedArgs a{x0, mats == 2 ? x1 : x0, tp0, tp1, k2s, k2s, pl.du, pl.dc, pl.dm, zt, k, n, P, sk, M, slots, nx, mats, 0, 1, E};
      void* args[] = {&a};
      if (!gu && R == 1 && DN1 == "prod") {  // grouped_1: 128 columns, unswapped, every route identical
        CK(cuLaunchKernel(f_g1, (unsigned)nx, (unsigned)(n / 128), 1, 128, 1, 1, 0, st, args, nullptr));
        return;
      }
      CUfunction f = gu ? rr.f_gu : rr.f_dn;
      const unsigned gx_item = (unsigned)nx, gx_block = (unsigned)(n / 64), gx_zz = (unsigned)(mats * sk);
      unsigned gx, gy, gz;
      if (rr.r.grid == 0) { gx = gx_item; gy = gx_block; gz = gx_zz; }
      else if (rr.r.grid == 1) { gx = gx_block; gy = gx_item; gz = gx_zz; }
      else { gx = gx_block; gy = gx_zz; gz = gx_item; }
      CK(cuLaunchKernel(f, gx, gy, gz, 128, 1, 1, 0, st, args, nullptr));
    };
    auto pre = [&]() {
      if (PRE > 0) { CUdeviceptr p = coldNext((size_t)PRE << 20); long long n16 = ((long long)PRE << 20) / 16; void* a[] = {&p, &n16, &sink};
        CK(cuLaunchKernel(f_rd, 48 * 8, 1, 1, 256, 1, 1, 0, st, a, nullptr)); }
      if (sk_ == "pfseq") { CUdeviceptr p = coldNext((size_t)smb << 20); long long b = (long long)smb << 20; void* a[] = {&p, &b};
        CK(cuLaunchKernel(f_pf, sblocks, 1, 1, 256, 1, 1, 0, st, a, nullptr)); }
    };
    auto beside = [&]() {
      if (sk_ != "pf" && sk_ != "rd") return;
      CK(cuEventRecord(fork, st)); CK(cuStreamWaitEvent(side, fork, 0));
      CUdeviceptr p = coldNext((size_t)smb << 20);
      if (sk_ == "pf") { long long b = (long long)smb << 20; void* a[] = {&p, &b}; CK(cuLaunchKernel(f_pf, sblocks, 1, 1, 256, 1, 1, 0, side, a, nullptr)); }
      else { long long n16 = ((long long)smb << 20) / 16; void* a[] = {&p, &n16, &sink}; CK(cuLaunchKernel(f_rd, sblocks, 1, 1, 256, 1, 1, 0, side, a, nullptr)); }
    };
    const size_t zbytes = (size_t)mats * 4 * P * n * 4;  // allocation sized for sk<=4; live words are mats*sk slices
    const int slices = mats * sk;  // (mat, split) partial slices dec_body/grouped_body write (maxm=16 => TILES=1)
    auto freeCell = [&]() {
      CK(cuCtxSynchronize());
      for (auto& pl : plans) { CK(cuMemFree(pl.du)); CK(cuMemFree(pl.dc)); CK(cuMemFree(pl.dm)); }
      for (auto& b : t) if (b) { CK(cuMemFree(b)); b = 0; }  // converted layers are already 0
      for (auto b : ilv_t) if (b) CK(cuMemFree(b));
      for (int L = 0; L < LAYERS; ++L) { if (tp0v[L]) CK(cuMemFree(tp0v[L])); if (tp1v[L]) CK(cuMemFree(tp1v[L])); if (itp0v[L]) CK(cuMemFree(itp0v[L])); if (itp1v[L]) CK(cuMemFree(itp1v[L])); }
      CK(cuMemFree(k2s)); CK(cuMemFree(x0)); CK(cuMemFree(x1)); CK(cuMemFree(z)); CK(cuMemFree(zref));
    };
    // --- byte-compare pass (CHECK): prod self-check first, then every non-prod present route vs cached prod ---
    // Both buffers: SAME poison, via cuMemsetD8Async on st so the poison is ordered before the launch on the
    // same stream (the old cuMemsetD8/zref=0xA5 vs z=0x5A on the legacy default stream raced the
    // CU_STREAM_NON_BLOCKING launches and compared the unwritten sk<=4 tail: 3600 false mismatches).
    std::vector<std::vector<uint32_t>> refByPlan;
    bool cellAborted = false;
    if (CHECK) {
      refByPlan.assign(NPLAN, std::vector<uint32_t>(zbytes / 4));
      for (int pli = 0; pli < NPLAN && !cellAborted; ++pli) {
        CK(cuMemsetD8Async(zref, 0xA5, zbytes, st));
        launchRoute(*prod, plans[pli], zref, false);
        CK(cuCtxSynchronize());
        CK(cuMemcpyDtoH(refByPlan[pli].data(), zref, zbytes));
        long at = firstLivePoison(refByPlan[pli], plans[pli].live, slices, P, n);
        if (at >= 0) {
          printf("HARNESS NONDETERMINISM cell=%s:%d:%d:%d plan=%d word=%ld (byte %ld) prod=0x%08x -- prod left a live word unwritten; cell aborted, no route charged\n",
                 gu ? "gu" : "dn", k2, D, R, pli, at, at * 4, refByPlan[pli][at]);
          cellAborted = true; break;
        }
        CK(cuMemsetD8Async(z, 0xA5, zbytes, st));
        launchRoute(*prod, plans[pli], z, false);
        CK(cuCtxSynchronize());
        std::vector<uint32_t> hself(zbytes / 4); CK(cuMemcpyDtoH(hself.data(), z, zbytes));
        bool oneSided = false;
        long bad = firstLiveBad(refByPlan[pli], hself, plans[pli].live, slices, P, n, &oneSided);
        if (bad >= 0) {
          printf("HARNESS NONDETERMINISM cell=%s:%d:%d:%d plan=%d word=%ld (byte %ld) prod=0x%08x got=0x%08x%s -- prod-vs-prod self-check; cell aborted, no route charged\n",
                 gu ? "gu" : "dn", k2, D, R, pli, bad, bad * 4, refByPlan[pli][bad], hself[bad], oneSided ? " one-sided-write" : "");
          cellAborted = true;
        }
      }
      if (cellAborted) harness_failures++;
      else {
        for (const auto& rr : routes) {
          if (!rr.present || rr.r.name == "prod" || rr.r.name == "prod-ilv") continue;  // prod: self-check above; prod-ilv: later phase
          for (int pli = 0; pli < NPLAN; ++pli) {
            CK(cuMemsetD8Async(z, 0xA5, zbytes, st));
            launchRoute(rr, plans[pli], z, false);
            CK(cuCtxSynchronize());
            std::vector<uint32_t> hgot(zbytes / 4); CK(cuMemcpyDtoH(hgot.data(), z, zbytes));
            bool oneSided = false;
            long bad = firstLiveBad(refByPlan[pli], hgot, plans[pli].live, slices, P, n, &oneSided);
            if (bad >= 0) {
              printf("MISMATCH route=%s cell=%s:%d:%d:%d plan=%d word=%ld (byte %ld) prod=0x%08x got=0x%08x%s\n",
                     rr.r.name.c_str(), gu ? "gu" : "dn", k2, D, R, pli, bad, bad * 4, refByPlan[pli][bad], hgot[bad], oneSided ? " one-sided-write" : "");
              mismatches++;
            }
          }
        }
        printf("# check %s:%d:%d:%d done (mismatches so far %ld)\n", gu ? "gu" : "dn", k2, D, R, mismatches);
      }
    }
    if (cellAborted) { freeCell(); return; }
    // --- timing pass: each present route on the same plans (body unchanged; called per route, prod-ilv last) ---
    auto timeRoute = [&](const RRoute& rr, bool ilv) {
      for (int w = 0; w < NPLAN; ++w) { pre(); beside(); launchRoute(rr, plans[w], z, ilv); }
      CK(cuCtxSynchronize());
      double best = 1e30; std::vector<double> tr;
      for (int trial = 0; trial < TRIALS; ++trial) {
        double us = 0;
        if (TIMING == "chain") {
          CK(cuEventRecord(ev[0], st));
          for (int i = 0; i < reps; ++i) for (int pl = 0; pl < NPLAN; ++pl) { pre(); beside(); launchRoute(rr, plans[pl], z, ilv); }
          CK(cuEventRecord(ev[1], st)); CK(cuEventSynchronize(ev[1])); float ms; CK(cuEventElapsedTime(&ms, ev[0], ev[1]));
          us = ms * 1e3 / (reps * NPLAN);
        } else {
          int j = 0;
          for (int i = 0; i < reps; ++i) for (int pl = 0; pl < NPLAN; ++pl) {
            pre(); beside(); CK(cuEventRecord(ev[j], st)); launchRoute(rr, plans[pl], z, ilv); CK(cuEventRecord(ev[j + 1], st)); j += 2; }
          CK(cuCtxSynchronize());
          for (int q = 0; q < j; q += 2) { float ms; CK(cuEventElapsedTime(&ms, ev[q], ev[q + 1])); us += ms * 1e3; }
          us /= reps * NPLAN;
        }
        best = std::min(best, us); tr.push_back(us);
      }
      std::vector<double> srt = tr; std::sort(srt.begin(), srt.end());
      const double med = srt[srt.size() / 2];
      const double bytes = (double)D * mats * (double)ebytes;
      char kern[48];
      if (g1) snprintf(kern, sizeof kern, "grouped_1");
      else snprintf(kern, sizeof kern, "%s", gu ? rr.r.gu_si : rr.r.dn);
      printf("%-8s %2d %3d %3d %5d %-22s %9.1f %3d  %8.1f  med %7.1f  trials", gu ? "gate/up" : "down", k2, D, R, plans[0].items,
             (rr.r.name + "/" + kern).c_str(), best, sk, bytes / (best * 1e-6) / 1e9, med);
      for (double tt : tr) printf(" %.1f", tt);
      printf("\n"); fflush(stdout);
      cell_us[std::make_tuple(gu, k2, D, R)][rr.r.name] = best;
    };
    if (!forceCheckOnly)
      for (const auto& rr : routes) if (rr.present && rr.r.name != "prod-ilv") timeRoute(rr, false);
    // --- interleaved phase (prod-ilv): per expert, gate tensor then up tensor in ONE allocation, tables into
    // it. Byte-equal to prod by construction (same bytes, dec_body reads each mat's tensor contiguously);
    // this is the placement dec_body's T + kt*ntiles*TW + nt*TW addressing can express -- NOT 64-column tile
    // interleaving, which no single per-(mat,expert) table pointer can describe (see header/README). Built
    // layer by layer now, freeing each layer's separate buffers as its packed copy lands, so peak weight
    // memory stays at one layout instead of separate+packed (114 GiB at gu k2=6, which OOM-killed 2026-12-09).
    if (INTERLEAVE && gu) {
      const RRoute* ilvRoute = nullptr;
      for (const auto& rr : routes) if (rr.r.name == "prod-ilv" && rr.present) ilvRoute = &rr;
      if (ilvRoute) {
        std::vector<uint8_t> hg(ebytes), hu(ebytes);
        for (int L = 0; L < LAYERS; ++L) {
          CUdeviceptr ib = dalloc(2 * ebytes * E);
          for (int e = 0; e < E; ++e) {
            CK(cuMemcpyDtoH(hg.data(), t[L * mats + 0] + (size_t)e * ebytes, ebytes));
            CK(cuMemcpyDtoH(hu.data(), t[L * mats + 1] + (size_t)e * ebytes, ebytes));
            CK(cuMemcpyHtoD(ib + (size_t)e * 2 * ebytes, hg.data(), ebytes));
            CK(cuMemcpyHtoD(ib + (size_t)e * 2 * ebytes + ebytes, hu.data(), ebytes));
          }
          ilv_t.push_back(ib);
          std::vector<long long> tpG, tpU;
          for (int e = 0; e < E; ++e) { tpG.push_back((long long)(ib + (size_t)e * 2 * ebytes)); tpU.push_back((long long)(ib + (size_t)e * 2 * ebytes + ebytes)); }
          itp0v[L] = up(tpG); itp1v[L] = up(tpU);
          for (int m = 0; m < mats; ++m) { CK(cuMemFree(t[L * mats + m])); t[L * mats + m] = 0; }
        }
        if (CHECK) {
          for (int pli = 0; pli < NPLAN; ++pli) {
            CK(cuMemsetD8Async(z, 0xA5, zbytes, st));
            launchRoute(*ilvRoute, plans[pli], z, true);
            CK(cuCtxSynchronize());
            std::vector<uint32_t> hgot(zbytes / 4); CK(cuMemcpyDtoH(hgot.data(), z, zbytes));
            bool oneSided = false;
            long bad = firstLiveBad(refByPlan[pli], hgot, plans[pli].live, slices, P, n, &oneSided);
            if (bad >= 0) {
              printf("MISMATCH route=prod-ilv cell=%s:%d:%d:%d plan=%d word=%ld (byte %ld) prod=0x%08x got=0x%08x%s\n",
                     gu ? "gu" : "dn", k2, D, R, pli, bad, bad * 4, refByPlan[pli][bad], hgot[bad], oneSided ? " one-sided-write" : "");
              mismatches++;
            }
          }
          printf("# check prod-ilv %s:%d:%d:%d done (mismatches so far %ld)\n", gu ? "gu" : "dn", k2, D, R, mismatches);
        }
        if (!forceCheckOnly) timeRoute(*ilvRoute, true);
      }
    }
    freeCell();
  };

  for (const Cell& c : cells) runCell(c, false);
  // 0118 shape: byte-compare (and time, if the caller listed it the loop above already did; here check-only
  // when it was not a listed cell, so a custom cell list still gets the gate/up correctness gate).
  bool haveG4 = false;
  for (const auto& c : cells) if (c.gu == kGate4.gu && c.k2 == kGate4.k2 && c.D == kGate4.D && c.R == kGate4.R) haveG4 = true;
  if (!haveG4) runCell(kGate4, true);

  // --- production-weighted verdict (WEIGHTS x1,x4): bracket each bucket at its R's D-model ---
  // Printed BEFORE the DECISION return below: it used to sit after an early `return 3` on mismatches, so a
  // failing run never showed the per-route weighted summary at all (out-n127/run.log).
  if (WEIGHTS != "none" && WEIGHTS.size()) {
    for (const std::string& cs : splitCsv(WEIGHTS)) {
      const int kase = cs == "x4" ? 1 : cs == "x1" ? 0 : -1;
      if (kase < 0) { fprintf(stderr, "bad WEIGHTS entry %s\n", cs.c_str()); return 2; }
      std::map<std::string,double> wsum, bsum;  // route -> weighted us ; covered weight
      double covered = 0, total = 0;
      for (const auto& wb : kWeights) {
        if (wb.kase != kase) continue;
        total += wb.w;
        const bool gu = wb.gu == 1;
        if (!gu && wb.R == 1) {  // grouped_1: route-invariant
          for (const auto& rr : routes) if (rr.present) wsum[rr.r.name] += wb.w;
          covered += wb.w; continue;
        }
        double d = dModel(kase, wb.R);
        int lo = (int)std::floor(d), hi = (int)std::ceil(d);
        auto ratioAt = [&](int Dd, const std::string& rn) -> double {
          auto it = cell_us.find(std::make_tuple(gu, wb.k2, Dd, wb.R));
          if (it == cell_us.end()) return -1;
          auto ip = it->second.find("prod"), ir = it->second.find(rn);
          if (ip == it->second.end() || ir == it->second.end() || ip->second <= 0) return -1;
          return ir->second / ip->second;
        };
        double wlo = hi == lo ? 1.0 : (hi - d) / (hi - lo), whi = 1.0 - wlo;
        if (ratioAt(lo, "prod") >= 0 || (hi != lo && ratioAt(hi, "prod") >= 0)) covered += wb.w;  // bucket actually measured
        for (const auto& rr : routes) {
          if (!rr.present) continue;
          if (rr.r.name == "prod-ilv" && !gu) { wsum[rr.r.name] += wb.w; continue; }
          double rlo = ratioAt(lo, rr.r.name), rhi = hi == lo ? rlo : ratioAt(hi, rr.r.name);
          if (rlo < 0 && rhi < 0) continue;
          if (rlo < 0) rlo = rhi; if (rhi < 0) rhi = rlo;
          wsum[rr.r.name] += wb.w * (wlo * rlo + whi * rhi);
        }
      }
      printf("# weighted %s (covered %.1f%% of bucket weight):\n", cs.c_str(), total ? 100.0 * covered / total : 0);
      for (const auto& rr : routes) {
        if (!rr.present) { printf("#   %-8s ABSENT\n", rr.r.name.c_str()); continue; }
        double delta = wsum["prod"] ? 100.0 * (wsum[rr.r.name] / wsum["prod"] - 1.0) : 0;
        const char* verdict = rr.r.name == "prod" ? "(baseline)"
          : delta <= -2.0 ? "ADVANCE (>=2%% faster, 0 mismatches)"
          : "kill (<2%% weighted gain: NOTES-0127 stop rule)";
        printf("#   %-8s weighted expert-time delta vs prod %+.2f%%  %s\n", rr.r.name.c_str(), delta, verdict);
      }
    }
  }
  if (mismatches) { printf("# DECISION: FAIL -- %ld byte mismatch(es); no route advances (NOTES-0127 gate)\n", mismatches); return 3; }
  if (harness_failures) { printf("# DECISION: INVALID -- harness nondeterminism aborted %ld cell(s) (no route charged); weighted deltas above cover measured cells only -- rerun before deciding\n", harness_failures); return 4; }
  printf("# DECISION: PASS -- 0 byte mismatches; see per-route weighted deltas above (advance iff <= -2%%, both cases)\n");
  return 0;
}
