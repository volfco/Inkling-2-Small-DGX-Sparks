// tf_ink2_route_c4608 (TF_INKLING2_ROUTE_FIXED, patch 0102) vs tf_ink2_route at Inkling-2-Small's router shape
// (E 384, K 8, C 4608): scores, picks and weights byte for byte, and time a call, at the decode row counts: hot (one
// matrix, L2-resident after the first launch) and cold (48 matrices in turn, as the forward reads its layers).
// usage: route_fixed OPS.fatbin   (run.sh builds the fatbin from a patched tree with ops.cu's build flags)
#include <cuda.h>
#include <cstdio>
#include <cstdint>
#include <cstring>
#include <random>
#include <vector>
#include <algorithm>
#define CK(x) do { CUresult r_ = (x); if (r_ != CUDA_SUCCESS) { const char* s; cuGetErrorString(r_, &s); fprintf(stderr, "%s:%d %s\n", __FILE__, __LINE__, s); exit(2); } } while (0)
static uint16_t tobf(float f) { uint32_t u; memcpy(&u, &f, 4); u += 0x7fff + ((u >> 16) & 1); return u >> 16; }
int main(int argc, char** argv) {
  if (argc < 2) { fprintf(stderr, "usage: %s OPS.fatbin\n", argv[0]); return 2; }
  CK(cuInit(0)); CUdevice dev; CK(cuDeviceGet(&dev, 0)); CUcontext ctx; CK(cuDevicePrimaryCtxRetain(&ctx, dev)); CK(cuCtxSetCurrent(ctx));
  CUmodule m; CK(cuModuleLoad(&m, argv[1])); CUfunction f[2];
  CK(cuModuleGetFunction(&f[0], m, "tf_ink2_route")); CK(cuModuleGetFunction(&f[1], m, "tf_ink2_route_c4608"));
  CUstream st; CK(cuStreamCreate(&st, 0)); CUevent e0, e1; CK(cuEventCreate(&e0, 0)); CK(cuEventCreate(&e1, 0));
  const int E = 384, K = 8, C = 4608, MAXR = 32;
  const float scale = 2.5f;
  std::mt19937 rng(7); std::normal_distribution<float> nd(0, 1);
  auto bfv = [&](size_t n, float sc) { std::vector<uint16_t> v(n); for (auto& x : v) x = tobf(nd(rng) * sc); CUdeviceptr p; CK(cuMemAlloc(&p, n * 2)); CK(cuMemcpyHtoD(p, v.data(), n * 2)); return p; };
  CUdeviceptr W = bfv((size_t)E * C, 0.02f);
  // Cold timing: 48 router matrices (one a layer, 170 MB, far past L2) walked in turn, as a forward reads them.
  const int NW = 48; CUdeviceptr Wc[NW];
  for (int l = 0; l < NW; ++l) { CK(cuMemAlloc(&Wc[l], (size_t)E * C * 2)); CK(cuMemcpyDtoD(Wc[l], W, (size_t)E * C * 2)); }
  std::vector<float> hb(E); for (auto& b : hb) b = nd(rng) * 0.01f;
  CUdeviceptr bias; CK(cuMemAlloc(&bias, E * 4)); CK(cuMemcpyHtoD(bias, hb.data(), E * 4));
  CUdeviceptr sc[2], pk[2], wt[2], dn[2];
  for (int v = 0; v < 2; ++v) {
    CK(cuMemAlloc(&sc[v], (size_t)MAXR * E * 4)); CK(cuMemAlloc(&pk[v], MAXR * K * 4)); CK(cuMemAlloc(&wt[v], MAXR * K * 4));
    CK(cuMemAlloc(&dn[v], MAXR * 4)); CK(cuMemsetD8(dn[v], 0, MAXR * 4));
  }
  const int rows_list[] = {1, 2, 4, 5, 7, 8, 12, 16, 24, 28};
  int fails = 0;
  printf("rows  xscale  hot: route us  c4608 us  speedup | cold: route us  c4608 us  speedup | scores/picks/weights\n");
  for (int rows : rows_list) for (float xs : {1.0f, 30.0f}) {
    CUdeviceptr x = bfv((size_t)rows * C, xs);
    float t[2], tc[2]; std::vector<uint8_t> hs[2], hp[2], hw[2];
    for (int v = 0; v < 2; ++v) {
      int e = E, c = C, k = K; float s = scale;
      void* args[] = {&x, &W, &sc[v], &e, &c, &bias, &pk[v], &wt[v], &k, &s, &dn[v]};
      CK(cuMemsetD8(sc[v], v ? 0x5a : 0xa5, (size_t)rows * E * 4)); CK(cuMemsetD8(pk[v], v ? 0x5a : 0xa5, rows * K * 4)); CK(cuMemsetD8(wt[v], v ? 0x5a : 0xa5, rows * K * 4));
      CK(cuLaunchKernel(f[v], rows, (E + 7) / 8, 1, 256, 1, 1, 0, st, args, 0)); CK(cuStreamSynchronize(st));
      hs[v].resize((size_t)rows * E * 4); CK(cuMemcpyDtoH(hs[v].data(), sc[v], hs[v].size()));
      hp[v].resize(rows * K * 4); CK(cuMemcpyDtoH(hp[v].data(), pk[v], hp[v].size()));
      hw[v].resize(rows * K * 4); CK(cuMemcpyDtoH(hw[v].data(), wt[v], hw[v].size()));
      t[v] = 1e30f;
      for (int rep = 0; rep < 7; ++rep) {
        CK(cuEventRecord(e0, st)); for (int i = 0; i < 200; ++i) CK(cuLaunchKernel(f[v], rows, (E + 7) / 8, 1, 256, 1, 1, 0, st, args, 0));
        CK(cuEventRecord(e1, st)); CK(cuEventSynchronize(e1)); float ms; CK(cuEventElapsedTime(&ms, e0, e1)); t[v] = std::min(t[v], ms * 1000 / 200);
      }
      tc[v] = 1e30f;
      for (int rep = 0; rep < 7; ++rep) {
        CK(cuEventRecord(e0, st));
        for (int i = 0; i < 4 * NW; ++i) {
          void* a2[] = {&x, &Wc[i % NW], &sc[v], &e, &c, &bias, &pk[v], &wt[v], &k, &s, &dn[v]};
          CK(cuLaunchKernel(f[v], rows, (E + 7) / 8, 1, 256, 1, 1, 0, st, a2, 0));
        }
        CK(cuEventRecord(e1, st)); CK(cuEventSynchronize(e1)); float ms; CK(cuEventElapsedTime(&ms, e0, e1)); tc[v] = std::min(tc[v], ms * 1000 / (4 * NW));
      }
    }
    const bool es = hs[0] == hs[1], ep = hp[0] == hp[1], ew = hw[0] == hw[1];
    fails += !(es && ep && ew);
    printf("%4d  %6.0f  %13.1f  %8.1f  %6.2fx | %14.1f  %8.1f  %6.2fx | %s/%s/%s\n", rows, xs, t[0], t[1], t[0] / t[1], tc[0], tc[1], tc[0] / tc[1], es ? "equal" : "DIFF", ep ? "equal" : "DIFF", ew ? "equal" : "DIFF");
    cuMemFree(x);
  }
  printf("%s\n", fails ? "FAIL" : "all outputs byte-equal");
  return fails != 0;
}
