// dec_insitu (2026-12-05): tools/dec_ring/dec_price.cpp, extended to price the EXL3 grouped decode kernels the way
// production launches them and to reproduce what runs beside them. Same plans as dec_price: each timed call uses the
// next of NPLAN plans with its own random D-expert set out of 384 (cold weights), rows sharing a D-expert pool.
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
// usage: dec_insitu EXPERTS.fatbin AUX.fatbin CELL...   CELL = gu:K2:D:R | dn:K2:D:R  (8 <= D <= 8R, R <= 8)
// build (production's image, on the head):
//   nvcc -fatbin -O3 --expt-relaxed-constexpr -I$TREE/zig/kernels/cuda -gencode=arch=compute_121,code=sm_121 \
//     $TREE/zig/kernels/cuda/exl3_experts.cu -o exl3_experts.fatbin
//   nvcc -fatbin -O3 -gencode=arch=compute_121,code=sm_121 aux.cu -o aux.fatbin
//   g++ -O2 -std=c++17 -I/usr/local/cuda/include dec_insitu.cpp -L/usr/local/cuda/lib64 -lcuda -o dec_insitu
#include <cuda.h>
#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <numeric>
#include <random>
#include <string>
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
struct Plan { CUdeviceptr du, dc, dm; int items; int layer; };
int main(int argc, char** argv) {
  if (argc < 4) { fprintf(stderr, "usage: %s EXPERTS.fatbin AUX.fatbin gu:K2:D:R|dn:K2:D:R ...\n", argv[0]); return 2; }
  struct Cell { bool gu; int k2, D, R; };
  std::vector<Cell> cells;
  for (int i = 3; i < argc; ++i) {
    char pj[8]; int k2, d, r;
    if (sscanf(argv[i], "%2s:%d:%d:%d", pj, &k2, &d, &r) == 4 && d >= 8 && r >= 1 && r <= 8 && d <= 8 * r && (k2 == 4 || k2 == 6 || k2 == 8))
      cells.push_back({pj[0] == 'g', k2, d, r});
    else { fprintf(stderr, "bad cell %s\n", argv[i]); return 2; }
  }
  const std::string SK = envs("SK", "prod"), DN1 = envs("DN1", "prod"), TIMING = envs("TIMING", "ev"), SIDE = envs("SIDE", "none");
  const int LAYERS = std::max(1, atoi(envs("LAYERS", "1").c_str())), DSPREAD = atoi(envs("DSPREAD", "0").c_str()), PRE = atoi(envs("PRE", "0").c_str()), NPLAN = atoi(envs("NPLAN", "24").c_str()), reps = atoi(envs("REPS", "8").c_str()),
            TRIALS = std::max(1, atoi(envs("TRIALS", "3").c_str()));
  char skind[16] = "none"; int sblocks = 0, smb = 0;
  if (SIDE != "none" && sscanf(SIDE.c_str(), "%15[a-z]:%d:%d", skind, &sblocks, &smb) != 3) { fprintf(stderr, "bad SIDE %s\n", SIDE.c_str()); return 2; }
  const std::string sk_ = skind;
  CK(cuInit(0)); CUdevice dev; CK(cuDeviceGet(&dev, 0)); CUcontext ctx; CK(cuDevicePrimaryCtxRetain(&ctx, dev)); CK(cuCtxSetCurrent(ctx));
  size_t fr, tot; CK(cuMemGetInfo(&fr, &tot));
  CUmodule mod, aux; CK(cuModuleLoad(&mod, argv[1])); CK(cuModuleLoad(&aux, argv[2]));
  CUfunction f_gu, f_dn, f_g1, f_pf, f_rd;
  CK(cuModuleGetFunction(&f_gu, mod, "tf_exl3_grouped_dec_1t_si")); CK(cuModuleGetFunction(&f_dn, mod, "tf_exl3_grouped_dec_1t"));
  CK(cuModuleGetFunction(&f_g1, mod, "tf_exl3_grouped_1"));
  CK(cuModuleGetFunction(&f_pf, aux, "aux_l2_prefetch")); CK(cuModuleGetFunction(&f_rd, aux, "aux_stream_read"));
  CUstream st, side; CK(cuStreamCreate(&st, CU_STREAM_NON_BLOCKING)); CK(cuStreamCreate(&side, CU_STREAM_NON_BLOCKING));
  CUevent fork; CK(cuEventCreate(&fork, CU_EVENT_DISABLE_TIMING));
  const int E = 384, slots = 8, M = 16, maxrows = 8, maxP = maxrows * slots;
  // cold pools for the side and PRE traffic: rotate through 1 GiB so nothing they read is L2-resident
  const size_t pool = (size_t)1 << 30;
  CUdeviceptr cold = (sk_ != "none" || PRE > 0) ? dalloc(pool) : 0, sink = dalloc(256);
  if (cold) CK(cuMemsetD8(cold, 0x5a, pool));
  size_t cold_at = 0;
  auto coldNext = [&](size_t bytes) { if (cold_at + bytes > pool) cold_at = 0; CUdeviceptr p = cold + cold_at; cold_at += (bytes + 4095) / 4096 * 4096; return p; };
  printf("# dec_insitu SK=%s DN1=%s TIMING=%s SIDE=%s PRE=%d DSPREAD=%d LAYERS=%d NPLAN=%d REPS=%d (free %.1f of %.1f GiB)\n", SK.c_str(), DN1.c_str(),
         TIMING.c_str(), SIDE.c_str(), PRE, DSPREAD, LAYERS, NPLAN, reps, fr / 1073741824.0, tot / 1073741824.0);
  printf("%-8s %2s %3s %3s %5s %-22s %3s  %9s %8s\n", "proj", "k2", "D", "R", "items", "kernel", "sk", "us/call", "GB/s");
  std::vector<CUevent> ev(2 * NPLAN * reps + 2);
  for (auto& e : ev) CK(cuEventCreate(&e, 0));
  for (const Cell& c : cells) {
    const bool gu = c.gu; const int k2 = c.k2, D = c.D, R = c.R;
    const int k = gu ? 4608 : 1152, n = gu ? 1152 : 4608, mats = gu ? 2 : 1;
    int sk = 1;
    if (gu) sk = SK == "prod" ? (R >= 2 ? 1 : 2) : atoi(SK.c_str());
    const bool g1 = !gu && R == 1 && DN1 == "prod";  // core's 128-column kernel, grid (nx, n/128, sk), unswapped
    CUfunction f = gu ? f_gu : (g1 ? f_g1 : f_dn);
    const size_t words = (size_t)(k / 16) * (n / 16) * 4 * k2, ebytes = words * 4;
    std::vector<CUdeviceptr> t(mats * LAYERS); std::vector<CUdeviceptr> tp0v(LAYERS), tp1v(LAYERS);
    for (int L = 0; L < LAYERS; ++L) {
      std::vector<long long> tp[2];
      for (int m = 0; m < mats; ++m) { CUdeviceptr b = t[L * mats + m] = dalloc(ebytes * E); fillRand(b, ebytes * E); for (int e = 0; e < E; ++e) tp[m].push_back((long long)(b + (size_t)e * ebytes)); }
      tp0v[L] = up(tp[0]); tp1v[L] = up(mats == 2 ? tp[1] : tp[0]);
    }
    CUdeviceptr k2s = up(std::vector<int>(E, k2));
    CUdeviceptr x0 = dalloc((size_t)maxP * k * 2), x1 = dalloc((size_t)maxP * k * 2); fillHalves(x0, (size_t)maxP * k); fillHalves(x1, (size_t)maxP * k);
    CUdeviceptr z = dalloc((size_t)mats * 4 * maxP * n * 4);
    const int P = R * slots, nx = std::min(P, E + 1) + P / M;  // grouped.maxItems (exl3_experts.zig runWith's nx)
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
      while ((int)uids.size() < 3 * nx) uids.insert(uids.end(), {E, 0, 0});
      members.resize(std::max<size_t>(members.size(), P), -1);
      plans.push_back({up(uids), up(std::vector<int>{items}), up(members), items, pl % LAYERS});
    }
    auto launch = [&](const Plan& pl) {
      GroupedArgs a{x0, mats == 2 ? x1 : x0, tp0v[pl.layer], tp1v[pl.layer], k2s, k2s, pl.du, pl.dc, pl.dm, z, k, n, P, sk, M, slots, nx, mats, 0, 1, E};
      void* args[] = {&a};
      if (g1) CK(cuLaunchKernel(f, (unsigned)nx, (unsigned)(n / 128), 1, 128, 1, 1, 0, st, args, nullptr));
      else CK(cuLaunchKernel(f, (unsigned)(n / 64), (unsigned)nx, mats * sk, 128, 1, 1, 0, st, args, nullptr));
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
    for (int w = 0; w < NPLAN; ++w) { pre(); beside(); launch(plans[w]); }
    CK(cuCtxSynchronize());
    double best = 1e30;
    std::vector<double> tr;
    for (int trial = 0; trial < TRIALS; ++trial) {
      double us = 0;
      if (TIMING == "chain") {
        CK(cuEventRecord(ev[0], st));
        for (int i = 0; i < reps; ++i) for (int pl = 0; pl < NPLAN; ++pl) { pre(); beside(); launch(plans[pl]); }
        CK(cuEventRecord(ev[1], st)); CK(cuEventSynchronize(ev[1])); float ms; CK(cuEventElapsedTime(&ms, ev[0], ev[1]));
        us = ms * 1e3 / (reps * NPLAN);
      } else {
        int j = 0;
        for (int i = 0; i < reps; ++i) for (int pl = 0; pl < NPLAN; ++pl) {
          pre(); beside(); CK(cuEventRecord(ev[j], st)); launch(plans[pl]); CK(cuEventRecord(ev[j + 1], st)); j += 2; }
        CK(cuCtxSynchronize());
        for (int q = 0; q < j; q += 2) { float ms; CK(cuEventElapsedTime(&ms, ev[q], ev[q + 1])); us += ms * 1e3; }
        us /= reps * NPLAN;
      }
      best = std::min(best, us);
      tr.push_back(us);
    }
    std::vector<double> srt = tr; std::sort(srt.begin(), srt.end());
    const double med = srt[srt.size() / 2];
    const double bytes = (double)D * mats * ebytes;
    printf("%-8s %2d %3d %3d %5d %-22s %3d  %9.1f %8.1f  med %7.1f  trials", gu ? "gate/up" : "down", k2, D, R, plans[0].items,
           gu ? "dec_1t_si" : (g1 ? "grouped_1" : "dec_1t"), sk, best, bytes / (best * 1e-6) / 1e9, med);
    for (double t : tr) printf(" %.1f", t);
    printf("\n");
    fflush(stdout);
    for (auto& pl : plans) { CK(cuMemFree(pl.du)); CK(cuMemFree(pl.dc)); CK(cuMemFree(pl.dm)); }
    for (auto b : t) CK(cuMemFree(b));
    for (int L = 0; L < LAYERS; ++L) { CK(cuMemFree(tp0v[L])); CK(cuMemFree(tp1v[L])); }
    CK(cuMemFree(k2s)); CK(cuMemFree(x0)); CK(cuMemFree(x1)); CK(cuMemFree(z));
  }
  return 0;
}
