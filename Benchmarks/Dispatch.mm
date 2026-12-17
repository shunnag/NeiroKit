// SPDX-License-Identifier: MIT
// Dispatch cost only. Synthetic 32-tap interpolation with precomputed phases.
// No device I/O, live callback, recordings or third-party assets.
#import <Metal/Metal.h>
#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <simd/simd.h>
#include <vector>

namespace {
using Clock = std::chrono::steady_clock;
constexpr int frames = 64, maximum = 256 * frames, taps = 32, phases = 513;
constexpr int runs = 1000, warmup = 100;

const char *source = R"metal(
#include <metal_stdlib>
using namespace metal;
kernel void sample32(device const float *pcm [[buffer(0)]],
                     device const float4 *table [[buffer(1)]],
                     device const uint *phases [[buffer(2)]],
                     device float *result [[buffer(3)]],
                     uint i [[thread_position_in_grid]]) {
    const device packed_float4 *p = reinterpret_cast<const device packed_float4 *>(pcm + i + (i/64) * 32);
    const device float4 *weights = table + phases[i] * 8;
    float4 sum = 0;
    for (uint k = 0; k < 8; ++k) sum += float4(p[k]) * weights[k];
    result[i] = dot(sum, float4(1.0));
}
)metal";

__attribute__((noinline))
void interpolate(const float *pcm, const simd_float4 *table, const unsigned *phase, float *out, int n) {
    for (int i = 0; i < n; ++i) {
        const float *p = pcm + i + (i / frames) * taps;
        const auto *weight = table + phase[i] * 8;
        simd_float4 sum = 0;
        for (int k = 0; k < 8; ++k) {
            simd_float4 samples;
            std::memcpy(&samples, p + k * 4, sizeof samples);
            sum += samples * weight[k];
        }
        out[i] = simd_reduce_add(sum);
    }
}

void report(const char *kind, std::vector<double> &v) {
    std::sort(v.begin(), v.end());
    std::printf("%-19s %9.3f %9.3f %9.3f %9.3f\n", kind, v[runs/2], v[runs*95/100], v[runs*99/100], v.back());
}
}

int main() {
    @autoreleasepool {
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        if (!device || !device.hasUnifiedMemory) return 2;
        id<MTLCommandQueue> queue = [device newCommandQueue];
        NSError *error = nil;
        id<MTLLibrary> library = [device newLibraryWithSource:[NSString stringWithUTF8String:source]
                                                     options:nil error:&error];
        if (!library) { std::fprintf(stderr, "%s\n", error.description.UTF8String); return 1; }
        auto pipeline = [device newComputePipelineStateWithFunction:[library newFunctionWithName:@"sample32"]
                                                             error:&error];
        if (!pipeline) { std::fprintf(stderr, "%s\n", error.description.UTF8String); return 1; }
        auto alloc = [device](size_t n) { return [device newBufferWithLength:n * 4 options:MTLResourceStorageModeShared]; };
        auto a = alloc(maximum * 3 / 2), b = alloc(phases * taps), c = alloc(maximum), d = alloc(maximum);
        auto *p = static_cast<float *>(a.contents), *weights = static_cast<float *>(b.contents);
        auto *phase = static_cast<unsigned *>(c.contents);
        const auto *table = static_cast<const simd_float4 *>(b.contents);
        auto *gpu = static_cast<float *>(d.contents);
        std::vector<float> cpu(maximum);
        for (int i = 0; i < maximum * 3 / 2; ++i) p[i] = std::sin(i * 0.011);
        for (int i = 0; i < phases * taps; ++i) weights[i] = std::cos(i * 0.071) / taps;
        for (int i = 0; i < maximum; ++i) phase[i] = i * 73 % phases;
        for (int voices : {8, 64, 256}) {
            int n = frames * voices;
            std::vector<double> local(runs), execution(runs), endToEnd(runs);
            for (int round = -warmup; round < runs; ++round) @autoreleasepool {
                phase[0] = (round + warmup) % phases;
                auto start = Clock::now();
                interpolate(p, table, phase, cpu.data(), n);
                auto done = Clock::now();
                id<MTLCommandBuffer> cmd = queue.commandBuffer;
                id<MTLComputeCommandEncoder> encoder = cmd.computeCommandEncoder;
                [encoder setComputePipelineState:pipeline];
                [encoder setBuffer:a offset:0 atIndex:0];
                [encoder setBuffer:b offset:0 atIndex:1];
                [encoder setBuffer:c offset:0 atIndex:2];
                [encoder setBuffer:d offset:0 atIndex:3];
                [encoder dispatchThreads:MTLSizeMake(n, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
                [encoder endEncoding];
                [cmd commit];
                // Blocking is deliberate in this offline timing process only.
                [cmd waitUntilCompleted];
                auto finish = Clock::now();
                if (cmd.status != MTLCommandBufferStatusCompleted) return 1;
                for (int i = 0; i < n; ++i)
                    if (!(std::abs(cpu[i] - gpu[i]) <= 1e-5f)) return 1;
                if (round < 0) continue;
                local[round] = std::chrono::duration<double, std::micro>(done - start).count();
                endToEnd[round] = std::chrono::duration<double, std::micro>(finish - done).count();
                execution[round] = (cmd.GPUEndTime - cmd.GPUStartTime) * 1e6;
            }
            std::printf("%d voices, 64 frames, us   p50       p95       p99       max\n", voices);
            report("CPU SIMD", local);
            report("GPU execution", execution);
            report("Metal round trip", endToEnd);
        }
    }
}
