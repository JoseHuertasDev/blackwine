// BlackWine M1-M4 Unified Memory Bandwidth & CPU Copy Microbenchmark
// Methodology: "Apple vs. Oranges: Evaluating the Apple Silicon M-Series SoCs
// for HPC Performance and Efficiency" (Hubner et al., arXiv:2502.05317v2).
//
// Measures:
//   1. CPU STREAM (Copy, Scale, Add, Triad) in FP32 across 1..physical_cpu threads
//      on 16 KiB page-aligned buffers (10 reps default, max & median GB/s).
//   2. GPU STREAM (Metal MSL) in FP32 on 16 KiB page-aligned zero-copy Shared
//      buffers and GPU-Private buffers (20 reps default, GPU-timestamp & wall GB/s).
//   3. CPU Copy Sweep (4 KiB..64 MiB): single-thread memcpy vs GCD dispatch_apply
//      parallel memcpy vs 2D strided/coalesced row copy, emitting the empirically
//      measured crossover without invented thresholds.

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <dispatch/dispatch.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <iomanip>
#include <iostream>
#include <pthread.h>
#include <sstream>
#include <string>
#include <sys/sysctl.h>
#include <thread>
#include <vector>

namespace {

using Clock = std::chrono::steady_clock;

constexpr size_t kApplePageSize = 16384;

struct HardwareInfo {
  std::string cpu_brand;
  std::string gpu_name;
  uint32_t logical_cpu = 0;
  uint32_t physical_cpu = 0;
  uint32_t p_cores = 0;
  uint32_t e_cores = 0;
  uint64_t page_size = 0;
  uint64_t cacheline_size = 0;
  uint64_t l1d_p_bytes = 0;
  uint64_t l2_p_bytes = 0;
  uint64_t l1d_e_bytes = 0;
  uint64_t l2_e_bytes = 0;
  uint64_t memsize_bytes = 0;
  uint64_t gpu_recommended_max_ws_bytes = 0;
  bool gpu_unified_memory = false;
  bool gpu_available = false;
};

struct PaperReference {
  bool matched = false;
  std::string chip;
  std::string memory_tech;
  double theoretical_gbps = 0.0;
  double paper_cpu_stream_gbps = 0.0;
  double paper_gpu_stream_gbps = 0.0;
};

static std::string sysctl_string(const char *name) {
  size_t len = 0;
  if (sysctlbyname(name, nullptr, &len, nullptr, 0) != 0 || len == 0)
    return "";
  std::string out(len, '\0');
  if (sysctlbyname(name, out.data(), &len, nullptr, 0) != 0)
    return "";
  while (!out.empty() && out.back() == '\0')
    out.pop_back();
  return out;
}

static uint64_t sysctl_u64(const char *name) {
  uint64_t v = 0;
  size_t len = sizeof(v);
  if (sysctlbyname(name, &v, &len, nullptr, 0) == 0) {
    if (len == sizeof(uint32_t)) {
      uint32_t v32 = 0;
      std::memcpy(&v32, &v, sizeof(v32));
      return v32;
    }
    return v;
  }
  uint32_t v32 = 0;
  len = sizeof(v32);
  if (sysctlbyname(name, &v32, &len, nullptr, 0) == 0)
    return v32;
  return 0;
}

static HardwareInfo detect_hardware(id<MTLDevice> device) {
  HardwareInfo hw;
  hw.cpu_brand = sysctl_string("machdep.cpu.brand_string");
  hw.logical_cpu = static_cast<uint32_t>(sysctl_u64("hw.ncpu"));
  hw.physical_cpu = static_cast<uint32_t>(sysctl_u64("hw.physicalcpu"));
  hw.p_cores = static_cast<uint32_t>(sysctl_u64("hw.perflevel0.physicalcpu"));
  hw.e_cores = static_cast<uint32_t>(sysctl_u64("hw.perflevel1.physicalcpu"));
  if (hw.physical_cpu == 0)
    hw.physical_cpu = std::max(1u, hw.logical_cpu);
  if (hw.p_cores == 0)
    hw.p_cores = hw.physical_cpu;
  hw.page_size = sysctl_u64("hw.pagesize");
  hw.cacheline_size = sysctl_u64("hw.cachelinesize");
  hw.l1d_p_bytes = sysctl_u64("hw.perflevel0.l1dcachesize");
  hw.l2_p_bytes = sysctl_u64("hw.perflevel0.l2cachesize");
  hw.l1d_e_bytes = sysctl_u64("hw.perflevel1.l1dcachesize");
  hw.l2_e_bytes = sysctl_u64("hw.perflevel1.l2cachesize");
  hw.memsize_bytes = sysctl_u64("hw.memsize");
  if (device) {
    hw.gpu_available = true;
    hw.gpu_name = device.name ? std::string([device.name UTF8String]) : "";
    hw.gpu_unified_memory = device.hasUnifiedMemory;
    hw.gpu_recommended_max_ws_bytes = device.recommendedMaxWorkingSetSize;
  }
  return hw;
}

// Baseline M1-M4 Table 1 & Section 5.1 from arXiv:2502.05317v2.
// Exact match only on base models so Pro/Max/Ultra are never misattributed.
static PaperReference lookup_paper_reference(const std::string &brand) {
  if (brand == "Apple M1")
    return {true, "Apple M1", "LPDDR4X", 67.0, 59.0, 60.0};
  if (brand == "Apple M2")
    return {true, "Apple M2", "LPDDR5", 100.0, 78.0, 91.0};
  if (brand == "Apple M3")
    return {true, "Apple M3", "LPDDR5", 100.0, 92.0, 92.0};
  if (brand == "Apple M4")
    return {true, "Apple M4", "LPDDR5X", 120.0, 103.0, 100.0};
  return {};
}

static size_t align_up(size_t n, size_t align) {
  return (n + align - 1) & ~(align - 1);
}

static void *alloc_page_aligned(size_t bytes) {
  size_t aligned = align_up(std::max<size_t>(bytes, kApplePageSize), kApplePageSize);
  void *ptr = nullptr;
  if (posix_memalign(&ptr, kApplePageSize, aligned) != 0)
    return nullptr;
  return ptr;
}

static double median_of(std::vector<double> vals) {
  if (vals.empty())
    return 0.0;
  std::sort(vals.begin(), vals.end());
  size_t mid = vals.size() / 2;
  if (vals.size() % 2 == 1)
    return vals[mid];
  return 0.5 * (vals[mid - 1] + vals[mid]);
}

static double max_of(const std::vector<double> &vals) {
  if (vals.empty())
    return 0.0;
  return *std::max_element(vals.begin(), vals.end());
}

static std::string json_escape(const std::string &s) {
  std::string out;
  out.reserve(s.size() + 8);
  for (char c : s) {
    switch (c) {
    case '"': out += "\\\""; break;
    case '\\': out += "\\\\"; break;
    case '\n': out += "\\n"; break;
    case '\r': out += "\\r"; break;
    case '\t': out += "\\t"; break;
    default: out += c; break;
    }
  }
  return out;
}

struct StreamKernelStats {
  double max_gbps = 0.0;
  double median_gbps = 0.0;
  double min_ms = 0.0;
};

struct CpuStreamPoint {
  uint32_t threads = 1;
  StreamKernelStats copy;
  StreamKernelStats scale;
  StreamKernelStats add;
  StreamKernelStats triad;
};

template <typename Fn>
static void run_parallel_chunks(size_t total_elems, uint32_t threads, Fn &&fn) {
  if (threads <= 1) {
    fn(0, total_elems);
    return;
  }
  std::vector<std::thread> workers;
  workers.reserve(threads);
  size_t chunk = (total_elems + threads - 1) / threads;
  for (uint32_t t = 0; t < threads; ++t) {
    size_t begin = static_cast<size_t>(t) * chunk;
    size_t end = std::min(total_elems, begin + chunk);
    if (begin >= end)
      break;
    workers.emplace_back([begin, end, &fn]() {
      pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
      fn(begin, end);
    });
  }
  for (auto &w : workers)
    w.join();
}

static std::vector<CpuStreamPoint> run_cpu_stream(size_t array_bytes, uint32_t max_threads,
                                                  int reps, bool &verified_out) {
  size_t n = align_up(array_bytes, kApplePageSize) / sizeof(float);
  size_t alloc_bytes = n * sizeof(float);
  float *a = static_cast<float *>(alloc_page_aligned(alloc_bytes));
  float *b = static_cast<float *>(alloc_page_aligned(alloc_bytes));
  float *c = static_cast<float *>(alloc_page_aligned(alloc_bytes));
  if (!a || !b || !c) {
    std::free(a);
    std::free(b);
    std::free(c);
    verified_out = false;
    return {};
  }

  constexpr float scalar = 3.0f;
  // Touch all pages first to avoid first-touch page-fault noise.
  for (size_t i = 0; i < n; ++i) {
    a[i] = 1.0f;
    b[i] = 2.0f;
    c[i] = 0.0f;
  }

  std::vector<CpuStreamPoint> results;
  const double bytes_copy = 2.0 * static_cast<double>(alloc_bytes);
  const double bytes_scale = 2.0 * static_cast<double>(alloc_bytes);
  const double bytes_add = 3.0 * static_cast<double>(alloc_bytes);
  const double bytes_triad = 3.0 * static_cast<double>(alloc_bytes);

  bool all_ok = true;
  for (uint32_t threads = 1; threads <= max_threads; ++threads) {
    std::vector<double> copy_gbps, scale_gbps, add_gbps, triad_gbps;
    double copy_min = 1e9, scale_min = 1e9, add_min = 1e9, triad_min = 1e9;

    // Warmup iteration
    run_parallel_chunks(n, threads, [&](size_t s, size_t e) {
      for (size_t i = s; i < e; ++i) c[i] = a[i];
    });

    for (int r = 0; r < reps; ++r) {
      // Reset inputs on first rep of each thread sweep for exact verification
      if (r == 0) {
        run_parallel_chunks(n, threads, [&](size_t s, size_t e) {
          for (size_t i = s; i < e; ++i) {
            a[i] = 1.0f;
            b[i] = 2.0f;
            c[i] = 0.0f;
          }
        });
      }

      auto t0 = Clock::now();
      run_parallel_chunks(n, threads, [&](size_t s, size_t e) {
        std::memcpy(c + s, a + s, (e - s) * sizeof(float));
      });
      auto t1 = Clock::now();
      double sec = std::chrono::duration<double>(t1 - t0).count();
      copy_gbps.push_back(bytes_copy / sec / 1e9);
      copy_min = std::min(copy_min, sec * 1e3);

      t0 = Clock::now();
      run_parallel_chunks(n, threads, [&](size_t s, size_t e) {
        for (size_t i = s; i < e; ++i)
          b[i] = scalar * c[i];
      });
      t1 = Clock::now();
      sec = std::chrono::duration<double>(t1 - t0).count();
      scale_gbps.push_back(bytes_scale / sec / 1e9);
      scale_min = std::min(scale_min, sec * 1e3);

      t0 = Clock::now();
      run_parallel_chunks(n, threads, [&](size_t s, size_t e) {
        for (size_t i = s; i < e; ++i)
          c[i] = a[i] + b[i];
      });
      t1 = Clock::now();
      sec = std::chrono::duration<double>(t1 - t0).count();
      add_gbps.push_back(bytes_add / sec / 1e9);
      add_min = std::min(add_min, sec * 1e3);

      t0 = Clock::now();
      run_parallel_chunks(n, threads, [&](size_t s, size_t e) {
        for (size_t i = s; i < e; ++i)
          a[i] = b[i] + scalar * c[i];
      });
      t1 = Clock::now();
      sec = std::chrono::duration<double>(t1 - t0).count();
      triad_gbps.push_back(bytes_triad / sec / 1e9);
      triad_min = std::min(triad_min, sec * 1e3);

      if (r == 0) {
        // After 1 iteration from a=1, b=2, c=0 with scalar=3:
        // copy: c=1; scale: b=3; add: c=4; triad: a=3+3*4=15.
        if (std::fabs(a[0] - 15.0f) > 1e-3f || std::fabs(a[n - 1] - 15.0f) > 1e-3f ||
            std::fabs(b[n / 2] - 3.0f) > 1e-3f || std::fabs(c[n / 2] - 4.0f) > 1e-3f) {
          all_ok = false;
        }
      }
    }

    CpuStreamPoint pt;
    pt.threads = threads;
    pt.copy = {max_of(copy_gbps), median_of(copy_gbps), copy_min};
    pt.scale = {max_of(scale_gbps), median_of(scale_gbps), scale_min};
    pt.add = {max_of(add_gbps), median_of(add_gbps), add_min};
    pt.triad = {max_of(triad_gbps), median_of(triad_gbps), triad_min};
    results.push_back(pt);
  }

  std::free(a);
  std::free(b);
  std::free(c);
  verified_out = all_ok;
  return results;
}

struct GpuStreamModeResult {
  std::string storage_mode;
  bool available = false;
  bool verified = false;
  StreamKernelStats copy_gpu;
  StreamKernelStats scale_gpu;
  StreamKernelStats add_gpu;
  StreamKernelStats triad_gpu;
  StreamKernelStats copy_wall;
  StreamKernelStats triad_wall;
};

static const char *kMetalStreamSource = R"(
#include <metal_stdlib>
using namespace metal;

kernel void stream_copy(device const float4 *a [[buffer(0)]],
                        device float4 *c [[buffer(1)]],
                        uint gid [[thread_position_in_grid]]) {
  c[gid] = a[gid];
}

kernel void stream_scale(device const float4 *c [[buffer(0)]],
                         device float4 *b [[buffer(1)]],
                         constant float &scalar [[buffer(2)]],
                         uint gid [[thread_position_in_grid]]) {
  b[gid] = scalar * c[gid];
}

kernel void stream_add(device const float4 *a [[buffer(0)]],
                       device const float4 *b [[buffer(1)]],
                       device float4 *c [[buffer(2)]],
                       uint gid [[thread_position_in_grid]]) {
  c[gid] = a[gid] + b[gid];
}

kernel void stream_triad(device float4 *a [[buffer(0)]],
                         device const float4 *b [[buffer(1)]],
                         device const float4 *c [[buffer(2)]],
                         constant float &scalar [[buffer(3)]],
                         uint gid [[thread_position_in_grid]]) {
  a[gid] = b[gid] + scalar * c[gid];
}
)";

static GpuStreamModeResult run_gpu_stream(id<MTLDevice> device, size_t array_bytes,
                                          bool use_private, int reps) {
  GpuStreamModeResult out;
  out.storage_mode = use_private ? "private" : "shared_nocopy";
  if (!device)
    return out;

  @autoreleasepool {
    NSError *err = nil;
    NSString *src = [NSString stringWithUTF8String:kMetalStreamSource];
    id<MTLLibrary> lib = [device newLibraryWithSource:src options:nil error:&err];
    if (!lib)
      return out;

    auto make_pso = [&](const char *name) -> id<MTLComputePipelineState> {
      id<MTLFunction> fn = [lib newFunctionWithName:[NSString stringWithUTF8String:name]];
      if (!fn)
        return nil;
      NSError *perr = nil;
      return [device newComputePipelineStateWithFunction:fn error:&perr];
    };

    id<MTLComputePipelineState> psoCopy = make_pso("stream_copy");
    id<MTLComputePipelineState> psoScale = make_pso("stream_scale");
    id<MTLComputePipelineState> psoAdd = make_pso("stream_add");
    id<MTLComputePipelineState> psoTriad = make_pso("stream_triad");
    id<MTLCommandQueue> queue = [device newCommandQueue];
    if (!psoCopy || !psoScale || !psoAdd || !psoTriad || !queue)
      return out;

    size_t alloc_bytes = align_up(array_bytes, kApplePageSize);
    size_t n_floats = alloc_bytes / sizeof(float);
    size_t n_vec4 = n_floats / 4;

    void *hostA = alloc_page_aligned(alloc_bytes);
    void *hostB = alloc_page_aligned(alloc_bytes);
    void *hostC = alloc_page_aligned(alloc_bytes);
    if (!hostA || !hostB || !hostC) {
      std::free(hostA);
      std::free(hostB);
      std::free(hostC);
      return out;
    }

    float *fa = static_cast<float *>(hostA);
    float *fb = static_cast<float *>(hostB);
    float *fc = static_cast<float *>(hostC);
    for (size_t i = 0; i < n_floats; ++i) {
      fa[i] = 1.0f;
      fb[i] = 2.0f;
      fc[i] = 0.0f;
    }

    id<MTLBuffer> sharedA = [device newBufferWithBytesNoCopy:hostA
                                                      length:alloc_bytes
                                                     options:MTLResourceStorageModeShared
                                                 deallocator:nil];
    id<MTLBuffer> sharedB = [device newBufferWithBytesNoCopy:hostB
                                                      length:alloc_bytes
                                                     options:MTLResourceStorageModeShared
                                                 deallocator:nil];
    id<MTLBuffer> sharedC = [device newBufferWithBytesNoCopy:hostC
                                                      length:alloc_bytes
                                                     options:MTLResourceStorageModeShared
                                                 deallocator:nil];
    if (!sharedA || !sharedB || !sharedC) {
      std::free(hostA);
      std::free(hostB);
      std::free(hostC);
      return out;
    }

    id<MTLBuffer> bufA = sharedA;
    id<MTLBuffer> bufB = sharedB;
    id<MTLBuffer> bufC = sharedC;
    if (use_private) {
      bufA = [device newBufferWithLength:alloc_bytes options:MTLResourceStorageModePrivate];
      bufB = [device newBufferWithLength:alloc_bytes options:MTLResourceStorageModePrivate];
      bufC = [device newBufferWithLength:alloc_bytes options:MTLResourceStorageModePrivate];
      if (!bufA || !bufB || !bufC) {
        std::free(hostA);
        std::free(hostB);
        std::free(hostC);
        return out;
      }
      id<MTLCommandBuffer> initCmd = [queue commandBuffer];
      id<MTLBlitCommandEncoder> blit = [initCmd blitCommandEncoder];
      [blit copyFromBuffer:sharedA sourceOffset:0 toBuffer:bufA destinationOffset:0 size:alloc_bytes];
      [blit copyFromBuffer:sharedB sourceOffset:0 toBuffer:bufB destinationOffset:0 size:alloc_bytes];
      [blit copyFromBuffer:sharedC sourceOffset:0 toBuffer:bufC destinationOffset:0 size:alloc_bytes];
      [blit endEncoding];
      [initCmd commit];
      [initCmd waitUntilCompleted];
    }

    const float scalar = 3.0f;
    MTLSize grid = MTLSizeMake(n_vec4, 1, 1);
    NSUInteger tgWidth = std::min<NSUInteger>(psoCopy.maxTotalThreadsPerThreadgroup, 256);
    MTLSize tg = MTLSizeMake(tgWidth, 1, 1);

    auto run_kernel = [&](id<MTLComputePipelineState> pso,
                          id<MTLBuffer> b0, id<MTLBuffer> b1, id<MTLBuffer> b2,
                          bool has_scalar, int scalar_idx,
                          double bytes_moved,
                          std::vector<double> &gpu_gbps, double &gpu_min_ms,
                          std::vector<double> *wall_gbps, double *wall_min_ms) {
      auto w0 = Clock::now();
      id<MTLCommandBuffer> cmd = [queue commandBuffer];
      id<MTLComputeCommandEncoder> enc = [cmd computeCommandEncoder];
      [enc setComputePipelineState:pso];
      [enc setBuffer:b0 offset:0 atIndex:0];
      [enc setBuffer:b1 offset:0 atIndex:1];
      if (b2)
        [enc setBuffer:b2 offset:0 atIndex:2];
      if (has_scalar)
        [enc setBytes:&scalar length:sizeof(scalar) atIndex:scalar_idx];
      [enc dispatchThreads:grid threadsPerThreadgroup:tg];
      [enc endEncoding];
      [cmd commit];
      [cmd waitUntilCompleted];
      auto w1 = Clock::now();

      double wall_sec = std::chrono::duration<double>(w1 - w0).count();
      double gpu_sec = cmd.GPUEndTime - cmd.GPUStartTime;
      if (gpu_sec <= 0.0)
        gpu_sec = wall_sec;

      gpu_gbps.push_back(bytes_moved / gpu_sec / 1e9);
      gpu_min_ms = std::min(gpu_min_ms, gpu_sec * 1e3);
      if (wall_gbps && wall_min_ms) {
        wall_gbps->push_back(bytes_moved / wall_sec / 1e9);
        *wall_min_ms = std::min(*wall_min_ms, wall_sec * 1e3);
      }
    };

    const double bytes2 = 2.0 * static_cast<double>(alloc_bytes);
    const double bytes3 = 3.0 * static_cast<double>(alloc_bytes);

    // Warmup
    {
      std::vector<double> dummy;
      double dmin = 1e9;
      run_kernel(psoCopy, bufA, bufC, nil, false, 0, bytes2, dummy, dmin, nullptr, nullptr);
    }

    // Re-init inputs for exact verification on first timed rep
    for (size_t i = 0; i < n_floats; ++i) {
      fa[i] = 1.0f;
      fb[i] = 2.0f;
      fc[i] = 0.0f;
    }
    if (use_private) {
      id<MTLCommandBuffer> initCmd = [queue commandBuffer];
      id<MTLBlitCommandEncoder> blit = [initCmd blitCommandEncoder];
      [blit copyFromBuffer:sharedA sourceOffset:0 toBuffer:bufA destinationOffset:0 size:alloc_bytes];
      [blit copyFromBuffer:sharedB sourceOffset:0 toBuffer:bufB destinationOffset:0 size:alloc_bytes];
      [blit copyFromBuffer:sharedC sourceOffset:0 toBuffer:bufC destinationOffset:0 size:alloc_bytes];
      [blit endEncoding];
      [initCmd commit];
      [initCmd waitUntilCompleted];
    }

    std::vector<double> c_gpu, s_gpu, a_gpu, t_gpu, c_wall, t_wall;
    double c_gmin = 1e9, s_gmin = 1e9, a_gmin = 1e9, t_gmin = 1e9, c_wmin = 1e9, t_wmin = 1e9;
    bool ok = true;

    for (int r = 0; r < reps; ++r) {
      run_kernel(psoCopy, bufA, bufC, nil, false, 0, bytes2, c_gpu, c_gmin, &c_wall, &c_wmin);
      run_kernel(psoScale, bufC, bufB, nil, true, 2, bytes2, s_gpu, s_gmin, nullptr, nullptr);
      run_kernel(psoAdd, bufA, bufB, bufC, false, 0, bytes3, a_gpu, a_gmin, nullptr, nullptr);
      run_kernel(psoTriad, bufA, bufB, bufC, true, 3, bytes3, t_gpu, t_gmin, &t_wall, &t_wmin);

      if (r == 0) {
        if (use_private) {
          id<MTLCommandBuffer> rb = [queue commandBuffer];
          id<MTLBlitCommandEncoder> blit = [rb blitCommandEncoder];
          [blit copyFromBuffer:bufA sourceOffset:0 toBuffer:sharedA destinationOffset:0 size:alloc_bytes];
          [blit endEncoding];
          [rb commit];
          [rb waitUntilCompleted];
        }
        if (std::fabs(fa[0] - 15.0f) > 1e-3f || std::fabs(fa[n_floats - 1] - 15.0f) > 1e-3f)
          ok = false;
      }
    }

    out.available = true;
    out.verified = ok;
    out.copy_gpu = {max_of(c_gpu), median_of(c_gpu), c_gmin};
    out.scale_gpu = {max_of(s_gpu), median_of(s_gpu), s_gmin};
    out.add_gpu = {max_of(a_gpu), median_of(a_gpu), a_gmin};
    out.triad_gpu = {max_of(t_gpu), median_of(t_gpu), t_gmin};
    out.copy_wall = {max_of(c_wall), median_of(c_wall), c_wmin};
    out.triad_wall = {max_of(t_wall), median_of(t_wall), t_wmin};

    // Release Metal wrappers before freeing host buffers
    sharedA = nil;
    sharedB = nil;
    sharedC = nil;
    bufA = nil;
    bufB = nil;
    bufC = nil;

    std::free(hostA);
    std::free(hostB);
    std::free(hostC);
  }
  return out;
}

// Reusable low-overhead parallel memcpy via Apple GCD (same primitive available in winemetal_unix.c)
static void gcd_parallel_memcpy(void *dst, const void *src, size_t bytes, size_t workers) {
  if (workers <= 1 || bytes == 0) {
    std::memcpy(dst, src, bytes);
    return;
  }
  size_t chunks = std::min(workers, (bytes + kApplePageSize - 1) / kApplePageSize);
  if (chunks <= 1) {
    std::memcpy(dst, src, bytes);
    return;
  }
  // Align chunk boundaries to 16 KiB pages (or cache lines if smaller)
  size_t raw_chunk = (bytes + chunks - 1) / chunks;
  size_t chunk_bytes = align_up(raw_chunk, kApplePageSize);
  size_t active_chunks = (bytes + chunk_bytes - 1) / chunk_bytes;
  dispatch_queue_t q = dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0);
  uint8_t *d = static_cast<uint8_t *>(dst);
  const uint8_t *s = static_cast<const uint8_t *>(src);
  dispatch_apply(active_chunks, q, ^(size_t idx) {
    size_t off = idx * chunk_bytes;
    size_t len = std::min(chunk_bytes, bytes - off);
    std::memcpy(d + off, s + off, len);
  });
}

struct CopySweepPoint {
  size_t bytes = 0;
  double single_median_gbps = 0.0;
  double single_max_gbps = 0.0;
  double single_median_us = 0.0;
  double gcd_2t_median_gbps = 0.0;
  double gcd_pcores_median_gbps = 0.0;
  double gcd_pcores_max_gbps = 0.0;
  double gcd_pcores_median_us = 0.0;
  double gcd_all_median_gbps = 0.0;
  double gcd_all_max_gbps = 0.0;
  double speedup_2t = 1.0;
  double speedup_pcores = 1.0;
  double speedup_all = 1.0;
  double best_parallel_gbps = 0.0;
  uint32_t best_parallel_threads = 1;
  double best_speedup = 1.0;
};

static std::vector<CopySweepPoint> run_copy_sweep(uint32_t p_cores, uint32_t phys_cores,
                                                  size_t max_bytes, int reps_base,
                                                  bool cold_rotating, bool &verified_out) {
  std::vector<size_t> sizes;
  for (size_t sz = 4096; sz <= max_bytes; sz <<= 1)
    sizes.push_back(sz);

  // For cold-DRAM rotating mode (matching real staging/upload copies), allocate a pool
  // larger than L2 cache (at least 96 MiB or 2 * max_bytes, capped at 128 MiB) so
  // consecutive iterations touch cold memory slots instead of staying hot in L2.
  size_t pool_bytes = cold_rotating
                          ? std::max<size_t>(align_up(max_bytes, kApplePageSize), 96ull * 1024ull * 1024ull)
                          : align_up(max_bytes, kApplePageSize);
  uint8_t *src = static_cast<uint8_t *>(alloc_page_aligned(pool_bytes));
  uint8_t *dst = static_cast<uint8_t *>(alloc_page_aligned(pool_bytes));
  if (!src || !dst) {
    std::free(src);
    std::free(dst);
    verified_out = false;
    return {};
  }

  for (size_t i = 0; i < pool_bytes; i += 64) {
    src[i] = static_cast<uint8_t>(((i >> 6) * 131u + 17u) & 0xFFu);
    dst[i] = 0;
  }
  src[pool_bytes - 1] = 0xA5;

  std::vector<CopySweepPoint> out;
  bool ok = true;
  const uint32_t t2 = std::min<uint32_t>(2u, phys_cores);

  for (size_t sz : sizes) {
    size_t slots = cold_rotating ? std::max<size_t>(1, pool_bytes / sz) : 1;
    int inner = (!cold_rotating && sz <= 65536) ? 64 : ((!cold_rotating && sz <= 1048576) ? 8 : 1);
    int reps = reps_base;

    // Warmup
    std::memcpy(dst, src, sz);
    gcd_parallel_memcpy(dst, src, sz, p_cores);

    size_t cursor = 0;
    auto measure = [&](auto &&fn, std::vector<double> &gbps_v, std::vector<double> &us_v) {
      for (int r = 0; r < reps; ++r) {
        size_t off = (cursor++ % slots) * sz;
        auto t0 = Clock::now();
        for (int k = 0; k < inner; ++k)
          fn(dst + off, src + off, sz);
        auto t1 = Clock::now();
        double sec = std::chrono::duration<double>(t1 - t0).count() / static_cast<double>(inner);
        double gbps = (2.0 * static_cast<double>(sz)) / sec / 1e9;
        gbps_v.push_back(gbps);
        us_v.push_back(sec * 1e6);
      }
    };

    std::vector<double> s_gbps, s_us, t2_gbps, t2_us, p_gbps, p_us, a_gbps, a_us;
    measure([](void *d, const void *s, size_t n) { std::memcpy(d, s, n); }, s_gbps, s_us);
    measure([t2](void *d, const void *s, size_t n) { gcd_parallel_memcpy(d, s, n, t2); }, t2_gbps, t2_us);
    measure([p_cores](void *d, const void *s, size_t n) { gcd_parallel_memcpy(d, s, n, p_cores); }, p_gbps, p_us);
    measure([phys_cores](void *d, const void *s, size_t n) { gcd_parallel_memcpy(d, s, n, phys_cores); }, a_gbps, a_us);

    // Verify last copied slot
    size_t voff = ((cursor - 1) % slots) * sz;
    if (dst[voff] != src[voff] || dst[voff + sz / 2] != src[voff + sz / 2] ||
        dst[voff + sz - 1] != src[voff + sz - 1])
      ok = false;

    CopySweepPoint pt;
    pt.bytes = sz;
    pt.single_median_gbps = median_of(s_gbps);
    pt.single_max_gbps = max_of(s_gbps);
    pt.single_median_us = median_of(s_us);
    pt.gcd_2t_median_gbps = median_of(t2_gbps);
    pt.gcd_pcores_median_gbps = median_of(p_gbps);
    pt.gcd_pcores_max_gbps = max_of(p_gbps);
    pt.gcd_pcores_median_us = median_of(p_us);
    pt.gcd_all_median_gbps = median_of(a_gbps);
    pt.gcd_all_max_gbps = max_of(a_gbps);
    pt.speedup_2t = pt.single_median_gbps > 0.0 ? pt.gcd_2t_median_gbps / pt.single_median_gbps : 1.0;
    pt.speedup_pcores = pt.single_median_gbps > 0.0 ? pt.gcd_pcores_median_gbps / pt.single_median_gbps : 1.0;
    pt.speedup_all = pt.single_median_gbps > 0.0 ? pt.gcd_all_median_gbps / pt.single_median_gbps : 1.0;

    pt.best_parallel_gbps = pt.gcd_pcores_median_gbps;
    pt.best_parallel_threads = p_cores;
    if (pt.gcd_2t_median_gbps > pt.best_parallel_gbps) {
      pt.best_parallel_gbps = pt.gcd_2t_median_gbps;
      pt.best_parallel_threads = t2;
    }
    if (pt.gcd_all_median_gbps > pt.best_parallel_gbps) {
      pt.best_parallel_gbps = pt.gcd_all_median_gbps;
      pt.best_parallel_threads = phys_cores;
    }
    pt.best_speedup = pt.single_median_gbps > 0.0 ? pt.best_parallel_gbps / pt.single_median_gbps : 1.0;
    out.push_back(pt);
  }

  std::free(src);
  std::free(dst);
  verified_out = ok;
  return out;
}

struct StridedCopyPoint {
  uint32_t width = 0;
  uint32_t height = 0;
  size_t row_bytes = 0;
  size_t total_bytes = 0;
  double packed_row_loop_gbps = 0.0;
  double packed_coalesced_1t_gbps = 0.0;
  double packed_coalesced_gcd_gbps = 0.0;
  double padded_row_loop_1t_gbps = 0.0;
  double padded_row_loop_gcd_gbps = 0.0;
};

static std::vector<StridedCopyPoint> run_strided_2d_sweep(uint32_t p_cores, int reps, bool quick,
                                                          bool &verified_out) {
  struct Dim { uint32_t w; uint32_t h; };
  std::vector<Dim> dims = {
    {256, 256},
    {512, 512},
    {1024, 1024},
    {2048, 2048},
  };
  if (!quick)
    dims.push_back({4096, 4096});

  std::vector<StridedCopyPoint> out;
  bool ok = true;
  dispatch_queue_t q = dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0);

  for (auto dim : dims) {
    size_t row_bytes = static_cast<size_t>(dim.w) * 4;
    size_t padded_pitch = row_bytes + 256; // 256B D3D12-style row pitch padding
    size_t packed_total = row_bytes * dim.h;
    size_t padded_total = padded_pitch * dim.h;

    uint8_t *src = static_cast<uint8_t *>(alloc_page_aligned(padded_total));
    uint8_t *dst = static_cast<uint8_t *>(alloc_page_aligned(padded_total));
    if (!src || !dst) {
      std::free(src);
      std::free(dst);
      verified_out = false;
      return out;
    }
    for (size_t i = 0; i < padded_total; i += 64)
      src[i] = static_cast<uint8_t>((i >> 6) & 0xFFu);
    std::memset(dst, 0, padded_total);

    int inner = packed_total <= 1048576 ? 8 : 1;
    auto bench = [&](auto &&fn) -> double {
      fn(); // warmup
      std::vector<double> gbps;
      for (int r = 0; r < reps; ++r) {
        auto t0 = Clock::now();
        for (int k = 0; k < inner; ++k)
          fn();
        auto t1 = Clock::now();
        double sec = std::chrono::duration<double>(t1 - t0).count() / static_cast<double>(inner);
        gbps.push_back((2.0 * static_cast<double>(packed_total)) / sec / 1e9);
      }
      return median_of(gbps);
    };

    StridedCopyPoint pt;
    pt.width = dim.w;
    pt.height = dim.h;
    pt.row_bytes = row_bytes;
    pt.total_bytes = packed_total;

    // 1. Tightly packed but copied row-by-row (what CreateStagingTexture / TDynamicLinearTexture do today)
    pt.packed_row_loop_gbps = bench([&]() {
      for (uint32_t row = 0; row < dim.h; ++row)
        std::memcpy(dst + row * row_bytes, src + row * row_bytes, row_bytes);
    });

    // 2. Coalesced single contiguous memcpy
    pt.packed_coalesced_1t_gbps = bench([&]() {
      std::memcpy(dst, src, packed_total);
    });

    // 3. Coalesced parallel GCD memcpy
    pt.packed_coalesced_gcd_gbps = bench([&]() {
      gcd_parallel_memcpy(dst, src, packed_total, p_cores);
    });

    // 4. Padded row-pitch (src_pitch != dst_pitch): 1T row loop
    pt.padded_row_loop_1t_gbps = bench([&]() {
      for (uint32_t row = 0; row < dim.h; ++row)
        std::memcpy(dst + row * row_bytes, src + row * padded_pitch, row_bytes);
    });

    // 5. Padded row-pitch: parallel row-strip GCD copy
    pt.padded_row_loop_gcd_gbps = bench([&]() {
      size_t strips = std::min<size_t>(p_cores, dim.h);
      size_t rows_per_strip = (dim.h + strips - 1) / strips;
      size_t active = (dim.h + rows_per_strip - 1) / rows_per_strip;
      dispatch_apply(active, q, ^(size_t s) {
        size_t r0 = s * rows_per_strip;
        size_t r1 = std::min<size_t>(dim.h, r0 + rows_per_strip);
        for (size_t row = r0; row < r1; ++row)
          std::memcpy(dst + row * row_bytes, src + row * padded_pitch, row_bytes);
      });
    });

    if (dst[0] != src[0] || dst[(dim.h - 1) * row_bytes] != src[(dim.h - 1) * padded_pitch])
      ok = false;

    std::free(src);
    std::free(dst);
    out.push_back(pt);
  }
  verified_out = ok;
  return out;
}

// Compute the empirically observed crossover: smallest size where parallel GCD copy
// beats single-threaded memcpy on median throughput AND stays faster for all larger tested sizes.
static size_t compute_sustained_crossover(const std::vector<CopySweepPoint> &pts, bool use_all_cores) {
  for (size_t i = 0; i < pts.size(); ++i) {
    bool all_faster = true;
    for (size_t j = i; j < pts.size(); ++j) {
      double sp = use_all_cores ? pts[j].speedup_all : pts[j].speedup_pcores;
      if (sp <= 1.0) {
        all_faster = false;
        break;
      }
    }
    if (all_faster)
      return pts[i].bytes;
  }
  return 0;
}

static void print_stream_stats(std::ostream &os, const StreamKernelStats &s) {
  os << "{\"max_gbps\":" << s.max_gbps
     << ",\"median_gbps\":" << s.median_gbps
     << ",\"min_ms\":" << s.min_ms << "}";
}

} // namespace

int main(int argc, char **argv) {
  size_t stream_mb = 64;
  size_t copy_max_mb = 64;
  int cpu_reps = 10; // Paper Section 4: CPU STREAM repeated 10 times
  int gpu_reps = 20; // Paper Section 4: GPU STREAM repeated 20 times
  int copy_reps = 9;
  bool quick = false;
  bool skip_gpu = false;

  for (int i = 1; i < argc; ++i) {
    std::string arg = argv[i];
    if (arg == "--quick") {
      quick = true;
      stream_mb = 32;
      copy_max_mb = 32;
      cpu_reps = 4;
      gpu_reps = 6;
      copy_reps = 5;
    } else if (arg == "--stream-mb" && i + 1 < argc) {
      stream_mb = static_cast<size_t>(std::stoul(argv[++i]));
    } else if (arg == "--copy-max-mb" && i + 1 < argc) {
      copy_max_mb = static_cast<size_t>(std::stoul(argv[++i]));
    } else if (arg == "--cpu-reps" && i + 1 < argc) {
      cpu_reps = std::stoi(argv[++i]);
    } else if (arg == "--gpu-reps" && i + 1 < argc) {
      gpu_reps = std::stoi(argv[++i]);
    } else if (arg == "--no-gpu") {
      skip_gpu = true;
    }
  }

  id<MTLDevice> device = skip_gpu ? nil : MTLCreateSystemDefaultDevice();
  HardwareInfo hw = detect_hardware(device);
  PaperReference ref = lookup_paper_reference(hw.cpu_brand);

  bool cpu_stream_ok = false;
  auto cpu_stream = run_cpu_stream(stream_mb * 1024ull * 1024ull, hw.physical_cpu, cpu_reps, cpu_stream_ok);

  GpuStreamModeResult gpu_shared, gpu_private;
  if (!skip_gpu && device) {
    gpu_shared = run_gpu_stream(device, stream_mb * 1024ull * 1024ull, false, gpu_reps);
    gpu_private = run_gpu_stream(device, stream_mb * 1024ull * 1024ull, true, gpu_reps);
  }

  bool copy_hot_ok = false;
  auto copy_sweep = run_copy_sweep(hw.p_cores, hw.physical_cpu, copy_max_mb * 1024ull * 1024ull,
                                   copy_reps, false, copy_hot_ok);

  bool copy_cold_ok = false;
  auto cold_copy_sweep = run_copy_sweep(hw.p_cores, hw.physical_cpu, copy_max_mb * 1024ull * 1024ull,
                                        copy_reps, true, copy_cold_ok);

  bool strided_ok = false;
  auto strided_sweep = run_strided_2d_sweep(hw.p_cores, copy_reps, quick, strided_ok);

  size_t crossover_pcores = compute_sustained_crossover(copy_sweep, false);
  size_t crossover_all = compute_sustained_crossover(copy_sweep, true);
  size_t cold_crossover_pcores = compute_sustained_crossover(cold_copy_sweep, false);
  size_t cold_crossover_all = compute_sustained_crossover(cold_copy_sweep, true);

  double cpu_peak_copy = 0.0, cpu_peak_triad = 0.0;
  uint32_t cpu_peak_copy_threads = 1, cpu_peak_triad_threads = 1;
  for (const auto &pt : cpu_stream) {
    if (pt.copy.max_gbps > cpu_peak_copy) {
      cpu_peak_copy = pt.copy.max_gbps;
      cpu_peak_copy_threads = pt.threads;
    }
    if (pt.triad.max_gbps > cpu_peak_triad) {
      cpu_peak_triad = pt.triad.max_gbps;
      cpu_peak_triad_threads = pt.threads;
    }
  }

  std::cout << std::fixed << std::setprecision(3);
  std::cout << "{\n";
  std::cout << "  \"schema_version\": 1,\n";
  std::cout << "  \"paper\": \"arXiv:2502.05317v2\",\n";
  std::cout << "  \"config\": {\"stream_mb\":" << stream_mb
            << ",\"copy_max_mb\":" << copy_max_mb
            << ",\"cpu_reps\":" << cpu_reps
            << ",\"gpu_reps\":" << gpu_reps
            << ",\"copy_reps\":" << copy_reps
            << ",\"quick\":" << (quick ? "true" : "false") << "},\n";

  std::cout << "  \"hardware\": {"
            << "\"cpu_brand\":\"" << json_escape(hw.cpu_brand) << "\""
            << ",\"gpu_name\":\"" << json_escape(hw.gpu_name) << "\""
            << ",\"logical_cpu\":" << hw.logical_cpu
            << ",\"physical_cpu\":" << hw.physical_cpu
            << ",\"p_cores\":" << hw.p_cores
            << ",\"e_cores\":" << hw.e_cores
            << ",\"page_size\":" << hw.page_size
            << ",\"cacheline_size\":" << hw.cacheline_size
            << ",\"l1d_p_bytes\":" << hw.l1d_p_bytes
            << ",\"l2_p_bytes\":" << hw.l2_p_bytes
            << ",\"l1d_e_bytes\":" << hw.l1d_e_bytes
            << ",\"l2_e_bytes\":" << hw.l2_e_bytes
            << ",\"memsize_bytes\":" << hw.memsize_bytes
            << ",\"gpu_unified_memory\":" << (hw.gpu_unified_memory ? "true" : "false")
            << ",\"gpu_recommended_max_ws_bytes\":" << hw.gpu_recommended_max_ws_bytes
            << "},\n";

  std::cout << "  \"paper_reference\": ";
  if (ref.matched) {
    std::cout << "{\"matched\":true,\"chip\":\"" << json_escape(ref.chip)
              << "\",\"memory_tech\":\"" << ref.memory_tech
              << "\",\"theoretical_gbps\":" << ref.theoretical_gbps
              << ",\"paper_cpu_stream_gbps\":" << ref.paper_cpu_stream_gbps
              << ",\"paper_gpu_stream_gbps\":" << ref.paper_gpu_stream_gbps << "},\n";
  } else {
    std::cout << "{\"matched\":false,\"theoretical_gbps\":null,\"paper_cpu_stream_gbps\":null,\"paper_gpu_stream_gbps\":null},\n";
  }

  std::cout << "  \"cpu_stream\": {\n";
  std::cout << "    \"verified\":" << (cpu_stream_ok ? "true" : "false") << ",\n";
  std::cout << "    \"peak_copy_gbps\":" << cpu_peak_copy
            << ",\"peak_copy_threads\":" << cpu_peak_copy_threads
            << ",\"peak_triad_gbps\":" << cpu_peak_triad
            << ",\"peak_triad_threads\":" << cpu_peak_triad_threads << ",\n";
  std::cout << "    \"by_threads\": [\n";
  for (size_t i = 0; i < cpu_stream.size(); ++i) {
    const auto &p = cpu_stream[i];
    std::cout << "      {\"threads\":" << p.threads << ",\"copy\":";
    print_stream_stats(std::cout, p.copy);
    std::cout << ",\"scale\":";
    print_stream_stats(std::cout, p.scale);
    std::cout << ",\"add\":";
    print_stream_stats(std::cout, p.add);
    std::cout << ",\"triad\":";
    print_stream_stats(std::cout, p.triad);
    std::cout << "}" << (i + 1 < cpu_stream.size() ? "," : "") << "\n";
  }
  std::cout << "    ]\n  },\n";

  auto emit_gpu = [&](const char *key, const GpuStreamModeResult &g, bool comma) {
    std::cout << "    \"" << key << "\": {\"available\":" << (g.available ? "true" : "false")
              << ",\"verified\":" << (g.verified ? "true" : "false")
              << ",\"storage_mode\":\"" << g.storage_mode << "\""
              << ",\"copy_gpu\":";
    print_stream_stats(std::cout, g.copy_gpu);
    std::cout << ",\"scale_gpu\":";
    print_stream_stats(std::cout, g.scale_gpu);
    std::cout << ",\"add_gpu\":";
    print_stream_stats(std::cout, g.add_gpu);
    std::cout << ",\"triad_gpu\":";
    print_stream_stats(std::cout, g.triad_gpu);
    std::cout << ",\"copy_wall\":";
    print_stream_stats(std::cout, g.copy_wall);
    std::cout << ",\"triad_wall\":";
    print_stream_stats(std::cout, g.triad_wall);
    std::cout << "}" << (comma ? "," : "") << "\n";
  };

  std::cout << "  \"gpu_stream\": {\n";
  emit_gpu("shared_nocopy", gpu_shared, true);
  emit_gpu("private", gpu_private, false);
  std::cout << "  },\n";

  auto emit_copy_sweep = [&](const char *key, const std::vector<CopySweepPoint> &sweep, bool ok,
                             size_t xp, size_t xa) {
    std::cout << "  \"" << key << "\": {\n";
    std::cout << "    \"verified\":" << (ok ? "true" : "false") << ",\n";
    std::cout << "    \"measured_crossover_pcores_bytes\":";
    if (xp > 0) std::cout << xp; else std::cout << "null";
    std::cout << ",\n    \"measured_crossover_all_bytes\":";
    if (xa > 0) std::cout << xa; else std::cout << "null";
    std::cout << ",\n    \"points\": [\n";
    for (size_t i = 0; i < sweep.size(); ++i) {
      const auto &p = sweep[i];
      std::cout << "      {\"bytes\":" << p.bytes
                << ",\"single_median_gbps\":" << p.single_median_gbps
                << ",\"single_max_gbps\":" << p.single_max_gbps
                << ",\"single_median_us\":" << p.single_median_us
                << ",\"gcd_2t_median_gbps\":" << p.gcd_2t_median_gbps
                << ",\"gcd_pcores_median_gbps\":" << p.gcd_pcores_median_gbps
                << ",\"gcd_pcores_max_gbps\":" << p.gcd_pcores_max_gbps
                << ",\"gcd_pcores_median_us\":" << p.gcd_pcores_median_us
                << ",\"gcd_all_median_gbps\":" << p.gcd_all_median_gbps
                << ",\"gcd_all_max_gbps\":" << p.gcd_all_max_gbps
                << ",\"speedup_2t\":" << p.speedup_2t
                << ",\"speedup_pcores\":" << p.speedup_pcores
                << ",\"speedup_all\":" << p.speedup_all
                << ",\"best_parallel_gbps\":" << p.best_parallel_gbps
                << ",\"best_parallel_threads\":" << p.best_parallel_threads
                << ",\"best_speedup\":" << p.best_speedup
                << "}" << (i + 1 < sweep.size() ? "," : "") << "\n";
    }
    std::cout << "    ]\n  },\n";
  };

  emit_copy_sweep("cpu_copy_sweep", copy_sweep, copy_hot_ok, crossover_pcores, crossover_all);
  emit_copy_sweep("cold_cpu_copy_sweep", cold_copy_sweep, copy_cold_ok, cold_crossover_pcores, cold_crossover_all);

  std::cout << "  \"strided_2d_copy\": {\n";
  std::cout << "    \"verified\":" << (strided_ok ? "true" : "false") << ",\n";
  std::cout << "    \"points\": [\n";
  for (size_t i = 0; i < strided_sweep.size(); ++i) {
    const auto &p = strided_sweep[i];
    std::cout << "      {\"width\":" << p.width
              << ",\"height\":" << p.height
              << ",\"row_bytes\":" << p.row_bytes
              << ",\"total_bytes\":" << p.total_bytes
              << ",\"packed_row_loop_gbps\":" << p.packed_row_loop_gbps
              << ",\"packed_coalesced_1t_gbps\":" << p.packed_coalesced_1t_gbps
              << ",\"packed_coalesced_gcd_gbps\":" << p.packed_coalesced_gcd_gbps
              << ",\"padded_row_loop_1t_gbps\":" << p.padded_row_loop_1t_gbps
              << ",\"padded_row_loop_gcd_gbps\":" << p.padded_row_loop_gcd_gbps
              << "}" << (i + 1 < strided_sweep.size() ? "," : "") << "\n";
  }
  std::cout << "    ]\n  }\n";
  std::cout << "}\n";

  return (cpu_stream_ok && copy_hot_ok && copy_cold_ok && strided_ok &&
          (!gpu_shared.available || gpu_shared.verified) &&
          (!gpu_private.available || gpu_private.verified))
             ? 0
             : 1;
}
