// Price production's EXL3 grouped decode (2026-12-04): time tf_exl3_grouped_dec_1t_si (gate/up, shared input) and
// tf_exl3_grouped_dec_1t (down) - the kernels production runs with TF_INKLING2_EXL3_DEC_SWAP=1 - at the distinct-expert
// counts patch 0105 measured live (x1 prose ~15.8 distinct over 2.75 rows, code 23.3 / 4.8, count 25.3 / 6.0, x2+x4
// 19.8 / 3.2), and report GB/s of expert weights read, against GB10's ~231-236 GB/s scattered-read roof.
// Unlike dec_ring (8 independent random experts a row), each call's rows share a pool of D experts, as live verify
// rows do. Each timed launch uses the next of NPLAN plans, each with its own random D-expert set out of 384, so the
// weights stream cold from DRAM (NPLAN * D * ~4.6 MB >> 24 MB L2), as across layers in production. "hot" re-runs one
// plan (its experts partly L2-resident) for reference. Per-rank shapes (TP=2): gate/up k 4608 -> n 1152 (two
// matrices, split-k 4), down k 1152 -> n 4608 (split-k 1), as tools/dec_ring.
// usage: dec_price EXPERTS.fatbin [D:R ...]   (default 8:1 16:3 16:2 20:3 23:5 25:6 32:4 48:8)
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
struct Plan { CUdeviceptr du, dc, dm; int items; };
int main(int argc, char** argv) {
  if (argc < 2) { fprintf(stderr, "usage: %s EXPERTS.fatbin [D:R ...]\n", argv[0]); return 2; }
  std::vector<std::pair<int, int>> cells;
  for (int i = 2; i < argc; ++i) { int d, r; if (sscanf(argv[i], "%d:%d", &d, &r) == 2 && d >= 8 && r >= 1 && d <= 8 * r) cells.push_back({d, r}); else { fprintf(stderr, "bad cell %s (need 8 <= D <= 8R)\n", argv[i]); return 2; } }
  if (cells.empty()) cells = {{8, 1}, {16, 3}, {16, 2}, {20, 3}, {23, 5}, {25, 6}, {32, 4}, {48, 8}};
  CK(cuInit(0)); CUdevice dev; CK(cuDeviceGet(&dev, 0)); CUcontext ctx; CK(cuDevicePrimaryCtxRetain(&ctx, dev)); CK(cuCtxSetCurrent(ctx));
  CUmodule mod; CK(cuModuleLoad(&mod, argv[1]));
  CUfunction f_gu, f_dn; CK(cuModuleGetFunction(&f_gu, mod, "tf_exl3_grouped_dec_1t_si")); CK(cuModuleGetFunction(&f_dn, mod, "tf_exl3_grouped_dec_1t"));
  CUstream st; CK(cuStreamCreate(&st, CU_STREAM_DEFAULT)); CUevent e0, e1; CK(cuEventCreate(&e0, 0)); CK(cuEventCreate(&e1, 0));
  const int E = 384, slots = 8, M = 16, NPLAN = 24, maxrows = 8, maxP = maxrows * slots;
  printf("%-8s %2s  %3s %3s  %5s   %9s %8s   %9s %8s\n", "proj", "k2", "D", "R", "items", "cold us", "GB/s", "hot us", "GB/s");
  for (int gu = 1; gu >= 0; --gu) for (int k2 : gu ? std::vector<int>{4, 6} : std::vector<int>{6, 4, 8}) {
    const int k = gu ? 4608 : 1152, n = gu ? 1152 : 4608, sk = gu ? 4 : 1, mats = gu ? 2 : 1;
    const size_t words = (size_t)(k / 16) * (n / 16) * 4 * k2, ebytes = words * 4;  // one expert matrix's trellis
    CUdeviceptr t[2]; std::vector<long long> tp[2];
    for (int m = 0; m < mats; ++m) { t[m] = dalloc(ebytes * E); fillRand(t[m], ebytes * E); for (int e = 0; e < E; ++e) tp[m].push_back((long long)(t[m] + (size_t)e * ebytes)); }
    CUdeviceptr tp0 = up(tp[0]), tp1 = up(mats == 2 ? tp[1] : tp[0]), k2s = up(std::vector<int>(E, k2));
    CUdeviceptr x0 = dalloc((size_t)maxP * k * 2), x1 = dalloc((size_t)maxP * k * 2); fillHalves(x0, (size_t)maxP * k); fillHalves(x1, (size_t)maxP * k);
    CUdeviceptr z = dalloc((size_t)mats * sk * maxP * n * 4);
    for (auto [D, R] : cells) {
      if (R > maxrows) continue;
      const int P = R * slots, nx = std::min(P, E + 1) + P / M;
      std::vector<Plan> plans;
      for (int pl = 0; pl < NPLAN; ++pl) {
        std::vector<int> all(E); std::iota(all.begin(), all.end(), 0); std::shuffle(all.begin(), all.end(), rng);
        std::vector<int> pool(all.begin(), all.begin() + D);
        // row r takes pool[(r*8 + s) % D]: 8 consecutive entries of a D >= 8 cycle are distinct, and 8R >= D covers all D
        std::vector<std::vector<int>> by(E);
        for (int r = 0; r < R; ++r) for (int s = 0; s < slots; ++s) by[pool[(r * slots + s) % D]].push_back(r * slots + s);
        std::vector<int> uids, members;
        for (int e = 0; e < E; ++e) for (size_t f = 0; f < by[e].size(); f += M) { int cnt = (int)std::min<size_t>(M, by[e].size() - f);
          uids.insert(uids.end(), {e, (int)members.size(), cnt}); for (int m = 0; m < cnt; ++m) members.push_back(by[e][f + m]); }
        const int items = (int)(uids.size() / 3);
        while ((int)uids.size() < 3 * nx) uids.insert(uids.end(), {E, 0, 0});
        members.resize(std::max<size_t>(members.size(), P), -1);
        plans.push_back({up(uids), up(std::vector<int>{items}), up(members), items});
      }
      auto launch = [&](const Plan& pl) {
        GroupedArgs a{x0, mats == 2 ? x1 : x0, tp0, tp1, k2s, k2s, pl.du, pl.dc, pl.dm, z, k, n, P, sk, M, slots, nx, mats, 0, 1, E};
        void* args[] = {&a};
        CK(cuLaunchKernel(gu ? f_gu : f_dn, (unsigned)(n / 64), (unsigned)nx, mats * sk, 128, 1, 1, 0, st, args, nullptr));
      };
      for (int w = 0; w < NPLAN; ++w) launch(plans[w]);
      CK(cuStreamSynchronize(st));
      float cold = 1e30f, hot = 1e30f; const int reps = 8;
      for (int r = 0; r < 3; ++r) {
        CK(cuEventRecord(e0, st)); for (int i = 0; i < reps; ++i) for (int pl = 0; pl < NPLAN; ++pl) launch(plans[pl]);
        CK(cuEventRecord(e1, st)); CK(cuEventSynchronize(e1)); float ms; CK(cuEventElapsedTime(&ms, e0, e1)); cold = std::min(cold, ms / (reps * NPLAN));
        CK(cuEventRecord(e0, st)); for (int i = 0; i < reps * NPLAN; ++i) launch(plans[0]);
        CK(cuEventRecord(e1, st)); CK(cuEventSynchronize(e1)); CK(cuEventElapsedTime(&ms, e0, e1)); hot = std::min(hot, ms / (reps * NPLAN));
      }
      const double bytes = (double)D * mats * ebytes;
      printf("%-8s %2d  %3d %3d  %5d   %9.1f %8.1f   %9.1f %8.1f\n", gu ? "gate/up" : "down", k2, D, R, plans[0].items,
             cold * 1e3, bytes / (cold * 1e-3) / 1e9, hot * 1e3, bytes / (hot * 1e-3) / 1e9);
      for (auto& pl : plans) { CK(cuMemFree(pl.du)); CK(cuMemFree(pl.dc)); CK(cuMemFree(pl.dm)); }
    }
    for (int m = 0; m < mats; ++m) CK(cuMemFree(t[m]));
    CK(cuMemFree(tp0)); CK(cuMemFree(tp1)); CK(cuMemFree(k2s)); CK(cuMemFree(x0)); CK(cuMemFree(x1)); CK(cuMemFree(z));
  }
  return 0;
}
