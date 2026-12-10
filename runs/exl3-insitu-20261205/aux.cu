// Side kernels for dec_insitu (2026-12-05). aux_l2_prefetch is a byte copy of production's tf_ink2_l2_prefetch
// (zig/kernels/cuda/inkling2/ops.cu, patch 0014; grid capped by 0094's TF_INKLING2_L2_PREFETCH_MAX_BLOCKS on the host).
// aux_stream_read stands in for a q8 projection's DRAM read (a 16-byte vector read of `bytes`, all SMs).
//   nvcc -fatbin -O3 -gencode=arch=compute_121,code=sm_121 aux.cu -o aux.fatbin
extern "C" __global__ void __launch_bounds__(256) aux_l2_prefetch(const char* __restrict__ p, long long bytes) {
    constexpr long long kChunk = 16384;
    const long long step = static_cast<long long>(gridDim.x) * blockDim.x * kChunk;
    for (long long at = (static_cast<long long>(blockIdx.x) * blockDim.x + threadIdx.x) * kChunk; at < bytes; at += step) {
        const long long left = bytes - at;
        const unsigned n = static_cast<unsigned>(left < kChunk ? left : kChunk) & ~15u;
        if (n) asm volatile("cp.async.bulk.prefetch.L2.global [%0], %1;\n" ::"l"(p + at), "r"(n) : "memory");
    }
}
extern "C" __global__ void __launch_bounds__(256) aux_stream_read(const uint4* __restrict__ p, long long n16, unsigned* sink) {
    unsigned acc = 0;
    for (long long i = blockIdx.x * (long long)blockDim.x + threadIdx.x; i < n16; i += (long long)gridDim.x * blockDim.x) {
        uint4 v = __ldcs(p + i);
        acc ^= v.x ^ v.y ^ v.z ^ v.w;
    }
    if (acc == 0x9e3779b9u) sink[0] = acc;
}
