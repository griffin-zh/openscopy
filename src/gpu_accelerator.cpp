#include "openscopy/gpu_accelerator.h"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <mutex>
#include <sstream>
#include <string>
#include <vector>

#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#else
#include <dlfcn.h>
#endif

namespace openscopy {

namespace {

using cl_int = int32_t;
using cl_uint = uint32_t;
using cl_ulong = uint64_t;
using cl_bool = uint32_t;
using cl_bitfield = uint64_t;
using cl_device_type = cl_bitfield;
using cl_platform_info = cl_uint;
using cl_device_info = cl_uint;
using cl_mem_flags = cl_bitfield;
using cl_command_queue_properties = cl_bitfield;
using cl_program_build_info = cl_uint;

using cl_platform_id = void*;
using cl_device_id = void*;
using cl_context = void*;
using cl_command_queue = void*;
using cl_mem = void*;
using cl_program = void*;
using cl_kernel = void*;
using cl_event = void*;

constexpr cl_int CL_SUCCESS = 0;
constexpr cl_bool CL_FALSE = 0;
constexpr cl_bool CL_TRUE = 1;
constexpr cl_device_type CL_DEVICE_TYPE_GPU = (1ULL << 2);
constexpr cl_device_info CL_DEVICE_NAME = 0x102B;
constexpr cl_device_info CL_DEVICE_VENDOR = 0x102C;
constexpr cl_device_info CL_DRIVER_VERSION = 0x102D;
constexpr cl_device_info CL_DEVICE_MAX_COMPUTE_UNITS = 0x1002;
constexpr cl_device_info CL_DEVICE_HOST_UNIFIED_MEMORY = 0x1035;
constexpr cl_mem_flags CL_MEM_READ_WRITE = (1ULL << 0);
constexpr cl_mem_flags CL_MEM_WRITE_ONLY = (1ULL << 1);
constexpr cl_mem_flags CL_MEM_READ_ONLY = (1ULL << 2);
constexpr cl_uint CL_PROGRAM_BINARY_SIZES = 0x1165;
constexpr cl_uint CL_PROGRAM_BINARIES = 0x1166;

#ifdef _WIN32
#define OS_CL_CALL __stdcall
#else
#define OS_CL_CALL
#endif

struct ClApi {
  cl_int(OS_CL_CALL* GetPlatformIDs)(cl_uint, cl_platform_id*, cl_uint*) = nullptr;
  cl_int(OS_CL_CALL* GetPlatformInfo)(cl_platform_id, cl_platform_info, size_t, void*, size_t*) = nullptr;
  cl_int(OS_CL_CALL* GetDeviceIDs)(cl_platform_id, cl_device_type, cl_uint, cl_device_id*, cl_uint*) = nullptr;
  cl_int(OS_CL_CALL* GetDeviceInfo)(cl_device_id, cl_device_info, size_t, void*, size_t*) = nullptr;
  cl_context(OS_CL_CALL* CreateContext)(const intptr_t*, cl_uint, const cl_device_id*, void*, void*, cl_int*) = nullptr;
  cl_command_queue(OS_CL_CALL* CreateCommandQueue)(cl_context, cl_device_id, cl_command_queue_properties, cl_int*) = nullptr;
  cl_program(OS_CL_CALL* CreateProgramWithSource)(cl_context, cl_uint, const char**, const size_t*, cl_int*) = nullptr;
  cl_program(OS_CL_CALL* CreateProgramWithBinary)(cl_context, cl_uint, const cl_device_id*, const size_t*, const unsigned char**, cl_int*, cl_int*) = nullptr;
  cl_int(OS_CL_CALL* BuildProgram)(cl_program, cl_uint, const cl_device_id*, const char*, void*, void*) = nullptr;
  cl_int(OS_CL_CALL* GetProgramInfo)(cl_program, cl_uint, size_t, void*, size_t*) = nullptr;
  cl_int(OS_CL_CALL* GetProgramBuildInfo)(cl_program, cl_device_id, cl_program_build_info, size_t, void*, size_t*) = nullptr;
  cl_int(OS_CL_CALL* ReleaseProgram)(cl_program) = nullptr;
  cl_kernel(OS_CL_CALL* CreateKernel)(cl_program, const char*, cl_int*) = nullptr;
  cl_mem(OS_CL_CALL* CreateBuffer)(cl_context, cl_mem_flags, size_t, void*, cl_int*) = nullptr;
  cl_int(OS_CL_CALL* ReleaseMemObject)(cl_mem) = nullptr;
  cl_int(OS_CL_CALL* SetKernelArg)(cl_kernel, cl_uint, size_t, const void*) = nullptr;
  cl_int(OS_CL_CALL* EnqueueWriteBuffer)(cl_command_queue, cl_mem, cl_bool, size_t, size_t, const void*, cl_uint, const cl_event*, cl_event*) = nullptr;
  cl_int(OS_CL_CALL* EnqueueReadBuffer)(cl_command_queue, cl_mem, cl_bool, size_t, size_t, void*, cl_uint, const cl_event*, cl_event*) = nullptr;
  cl_int(OS_CL_CALL* EnqueueNDRangeKernel)(cl_command_queue, cl_kernel, cl_uint, const size_t*, const size_t*, const size_t*, cl_uint, const cl_event*, cl_event*) = nullptr;
  cl_int(OS_CL_CALL* Finish)(cl_command_queue) = nullptr;
  void* lib_handle = nullptr;

  bool Load() {
#ifdef _WIN32
    HMODULE h = ::LoadLibraryA("OpenCL.dll");
    if (!h) return false;
    lib_handle = h;
    auto sym = [h](const char* name) -> void* { return reinterpret_cast<void*>(::GetProcAddress(h, name)); };
#else
    void* h = dlopen("libOpenCL.so.1", RTLD_LAZY);
    if (!h) h = dlopen("libOpenCL.so", RTLD_LAZY);
    if (!h) return false;
    lib_handle = h;
    auto sym = [h](const char* name) -> void* { return dlsym(h, name); };
#endif
    GetPlatformIDs = reinterpret_cast<decltype(GetPlatformIDs)>(sym("clGetPlatformIDs"));
    GetPlatformInfo = reinterpret_cast<decltype(GetPlatformInfo)>(sym("clGetPlatformInfo"));
    GetDeviceIDs = reinterpret_cast<decltype(GetDeviceIDs)>(sym("clGetDeviceIDs"));
    GetDeviceInfo = reinterpret_cast<decltype(GetDeviceInfo)>(sym("clGetDeviceInfo"));
    CreateContext = reinterpret_cast<decltype(CreateContext)>(sym("clCreateContext"));
    CreateCommandQueue = reinterpret_cast<decltype(CreateCommandQueue)>(sym("clCreateCommandQueue"));
    CreateProgramWithSource = reinterpret_cast<decltype(CreateProgramWithSource)>(sym("clCreateProgramWithSource"));
    CreateProgramWithBinary = reinterpret_cast<decltype(CreateProgramWithBinary)>(sym("clCreateProgramWithBinary"));
    BuildProgram = reinterpret_cast<decltype(BuildProgram)>(sym("clBuildProgram"));
    GetProgramInfo = reinterpret_cast<decltype(GetProgramInfo)>(sym("clGetProgramInfo"));
    GetProgramBuildInfo = reinterpret_cast<decltype(GetProgramBuildInfo)>(sym("clGetProgramBuildInfo"));
    ReleaseProgram = reinterpret_cast<decltype(ReleaseProgram)>(sym("clReleaseProgram"));
    CreateKernel = reinterpret_cast<decltype(CreateKernel)>(sym("clCreateKernel"));
    CreateBuffer = reinterpret_cast<decltype(CreateBuffer)>(sym("clCreateBuffer"));
    ReleaseMemObject = reinterpret_cast<decltype(ReleaseMemObject)>(sym("clReleaseMemObject"));
    SetKernelArg = reinterpret_cast<decltype(SetKernelArg)>(sym("clSetKernelArg"));
    EnqueueWriteBuffer = reinterpret_cast<decltype(EnqueueWriteBuffer)>(sym("clEnqueueWriteBuffer"));
    EnqueueReadBuffer = reinterpret_cast<decltype(EnqueueReadBuffer)>(sym("clEnqueueReadBuffer"));
    EnqueueNDRangeKernel = reinterpret_cast<decltype(EnqueueNDRangeKernel)>(sym("clEnqueueNDRangeKernel"));
    Finish = reinterpret_cast<decltype(Finish)>(sym("clFinish"));
    return GetPlatformIDs && GetDeviceIDs && GetDeviceInfo && CreateContext && CreateCommandQueue &&
           CreateProgramWithSource && BuildProgram && CreateKernel && CreateBuffer &&
           ReleaseMemObject && SetKernelArg && EnqueueWriteBuffer && EnqueueReadBuffer &&
           EnqueueNDRangeKernel && Finish;
  }
};

std::string ToLowerStr(std::string s) {
  std::transform(s.begin(), s.end(), s.begin(),
                 [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
  return s;
}

bool IsCpuBackendForced() {
  const char* env = std::getenv("OPENSCOPY_ISP_BACKEND");
  if (!env || env[0] == '\0') return false;
  const std::string v = ToLowerStr(env);
  return v == "cpu" || v == "off" || v == "0";
}

// Split OpenCL kernels into three literals well under MSVC's 16 KB string literal limit.
const char* kOpenClKernelsPart1 = R"CL(
inline int reflect_idx(int i, int n) {
  if (n <= 1) return 0;
  while (i < 0 || i >= n) {
    if (i < 0) i = -i - 1;
    if (i >= n) i = 2 * n - i - 1;
  }
  return i;
}

inline int reflect101_idx(int i, int n) {
  if (n <= 1) return 0;
  while (i < 0 || i >= n) {
    if (i < 0) i = -i;
    if (i >= n) i = 2 * n - 2 - i;
  }
  return i;
}

inline float srgb_to_lin_f(float c) {
  return (c <= 0.04045f) ? (c * (1.0f / 12.92f)) : pow((c + 0.055f) * (1.0f / 1.055f), 2.4f);
}

inline uchar lin_to_srgb_u8(float v) {
  v = clamp(v, 0.0f, 1.0f);
  float s = (v <= 0.0031308f) ? (12.92f * v) : (1.055f * pow(v, 1.0f / 2.4f) - 0.055f);
  int iv = (int)(s * 255.0f + 0.5f);
  return (uchar)clamp(iv, 0, 255);
}

inline float eval_gtm_lut(__global const float* lut, float y) {
  if (y <= 0.0f) return 0.0f;
  if (y >= 1.0f) return lut[1024] + (y - 1.0f);
  float pos = y * 1024.0f;
  int idx = min((int)pos, 1023);
  float frac = pos - (float)idx;
  return lut[idx] + frac * (lut[idx + 1] - lut[idx]);
}

inline float3 sample_bgr_bilinear(__global const uchar* src, int w, int h, float fx, float fy, int border_reflect) {
  int x0 = (int)floor(fx);
  int y0 = (int)floor(fy);
  float wx = fx - (float)x0;
  float wy = fy - (float)y0;
  int x1 = x0 + 1;
  int y1 = y0 + 1;
  if (border_reflect) {
    x0 = reflect_idx(x0, w); x1 = reflect_idx(x1, w);
    y0 = reflect_idx(y0, h); y1 = reflect_idx(y1, h);
  } else {
    x0 = clamp(x0, 0, w - 1); x1 = clamp(x1, 0, w - 1);
    y0 = clamp(y0, 0, h - 1); y1 = clamp(y1, 0, h - 1);
  }
  int i00 = (y0 * w + x0) * 3;
  int i10 = (y0 * w + x1) * 3;
  int i01 = (y1 * w + x0) * 3;
  int i11 = (y1 * w + x1) * 3;
  float w00 = (1.0f - wx) * (1.0f - wy);
  float w10 = wx * (1.0f - wy);
  float w01 = (1.0f - wx) * wy;
  float w11 = wx * wy;
  float b = w00 * src[i00]     + w10 * src[i10]     + w01 * src[i01]     + w11 * src[i11];
  float g = w00 * src[i00 + 1] + w10 * src[i10 + 1] + w01 * src[i01 + 1] + w11 * src[i11 + 1];
  float r = w00 * src[i00 + 2] + w10 * src[i10 + 2] + w01 * src[i01 + 2] + w11 * src[i11 + 2];
  return (float3)(b, g, r);
}

inline float sample_f1_bilinear(__global const float* img, int sw, int sh, float fx, float fy) {
  int x0 = clamp((int)floor(fx), 0, sw - 1);
  int y0 = clamp((int)floor(fy), 0, sh - 1);
  int x1 = clamp(x0 + 1, 0, sw - 1);
  int y1 = clamp(y0 + 1, 0, sh - 1);
  float wx = clamp(fx - (float)x0, 0.0f, 1.0f);
  float wy = clamp(fy - (float)y0, 0.0f, 1.0f);
  float v00 = img[y0 * sw + x0];
  float v10 = img[y0 * sw + x1];
  float v01 = img[y1 * sw + x0];
  float v11 = img[y1 * sw + x1];
  return (1.0f - wy) * ((1.0f - wx) * v00 + wx * v10) + wy * ((1.0f - wx) * v01 + wx * v11);
}

__kernel void k_linearize_warp(
    __global const uchar* src_bgr,
    __global float4* dst_lin,
    int w, int h,
    int enable_warp,
    float m00, float m01, float m02,
    float m10, float m11, float m12) {
  int x = get_global_id(0);
  int y = get_global_id(1);
  if (x >= w || y >= h) return;
  float3 bgr;
  if (enable_warp) {
    float sx = m00 * (float)x + m01 * (float)y + m02;
    float sy = m10 * (float)x + m11 * (float)y + m12;
    bgr = sample_bgr_bilinear(src_bgr, w, h, sx, sy, 1);
  } else {
    int i = (y * w + x) * 3;
    bgr = (float3)((float)src_bgr[i], (float)src_bgr[i + 1], (float)src_bgr[i + 2]);
  }
  const float inv255 = 1.0f / 255.0f;
  dst_lin[y * w + x] = (float4)(
      srgb_to_lin_f(bgr.x * inv255),
      srgb_to_lin_f(bgr.y * inv255),
      srgb_to_lin_f(bgr.z * inv255),
      0.0f);
}

inline float dpc_channel(float p, float ul, float u, float ur, float l, float r, float dl, float d, float dr, float th) {
  float mn = fmin(fmin(fmin(ul, u), fmin(ur, l)), fmin(fmin(r, dl), fmin(d, dr)));
  float mx = fmax(fmax(fmax(ul, u), fmax(ur, l)), fmax(fmax(r, dl), fmax(d, dr)));
  if (p <= mx + th && p >= mn - th) return p;
  float gh = fabs(l - r);
  float gv = fabs(u - d);
  float gd1 = fabs(ul - dr);
  float gd2 = fabs(ur - dl);
  float best_g = gh;
  float repl = 0.5f * (l + r);
  if (gv < best_g) { best_g = gv; repl = 0.5f * (u + d); }
  if (gd1 < best_g) { best_g = gd1; repl = 0.5f * (ul + dr); }
  if (gd2 < best_g) { repl = 0.5f * (ur + dl); }
  return repl;
}

__kernel void k_dpc_lsc(
    __global const float4* src_lin,
    __global const float4* lsc_grid,
    __global float4* dst_lin,
    int w, int h,
    int enable_dpc, float dpc_th,
    int enable_lsc, float lsc_str, int gw, int gh) {
  int x = get_global_id(0);
  int y = get_global_id(1);
  if (x >= w || y >= h) return;

  int idx = y * w + x;
  float4 p = src_lin[idx];
  if (enable_dpc && x > 0 && x < w - 1 && y > 0 && y < h - 1) {
    float4 ul = src_lin[(y - 1) * w + (x - 1)];
    float4 u  = src_lin[(y - 1) * w + x];
    float4 ur = src_lin[(y - 1) * w + (x + 1)];
    float4 l  = src_lin[y * w + (x - 1)];
    float4 r  = src_lin[y * w + (x + 1)];
    float4 dl = src_lin[(y + 1) * w + (x - 1)];
    float4 d  = src_lin[(y + 1) * w + x];
    float4 dr = src_lin[(y + 1) * w + (x + 1)];
    p.x = dpc_channel(p.x, ul.x, u.x, ur.x, l.x, r.x, dl.x, d.x, dr.x, dpc_th);
    p.y = dpc_channel(p.y, ul.y, u.y, ur.y, l.y, r.y, dl.y, d.y, dr.y, dpc_th);
    p.z = dpc_channel(p.z, ul.z, u.z, ur.z, l.z, r.z, dl.z, d.z, dr.z, dpc_th);
  }

  if (enable_lsc && gw > 0 && gh > 0) {
    float fx = ((float)x + 0.5f) * ((float)gw / (float)w) - 0.5f;
    float fy = ((float)y + 0.5f) * ((float)gh / (float)h) - 0.5f;
    int gx0 = clamp((int)floor(fx), 0, gw - 1);
    int gy0 = clamp((int)floor(fy), 0, gh - 1);
    int gx1 = clamp(gx0 + 1, 0, gw - 1);
    int gy1 = clamp(gy0 + 1, 0, gh - 1);
    float wx = clamp(fx - (float)gx0, 0.0f, 1.0f);
    float wy = clamp(fy - (float)gy0, 0.0f, 1.0f);
    float4 g00 = lsc_grid[gy0 * gw + gx0];
    float4 g10 = lsc_grid[gy0 * gw + gx1];
    float4 g01 = lsc_grid[gy1 * gw + gx0];
    float4 g11 = lsc_grid[gy1 * gw + gx1];
    float4 g = (1.0f - wy) * ((1.0f - wx) * g00 + wx * g10) + wy * ((1.0f - wx) * g01 + wx * g11);
    p.x *= (1.0f + lsc_str * (g.x - 1.0f));
    p.y *= (1.0f + lsc_str * (g.y - 1.0f));
    p.z *= (1.0f + lsc_str * (g.z - 1.0f));
  }
  dst_lin[idx] = p;
}

__kernel void k_cac_radial_prep(
    __global const float4* src_lin,
    __global float4* dst_lin,
    __global uchar2* dst_dbdr,
    int w, int h,
    float b_scale, float r_scale) {
  int x = get_global_id(0);
  int y = get_global_id(1);
  if (x >= w || y >= h) return;
  int idx = y * w + x;
  float4 cur = src_lin[idx];
  float g = cur.y;
  float b = cur.x;
  float r = cur.z;

  float cx = (float)w * 0.5f;
  float cy = (float)h * 0.5f;

  if (fabs(b_scale - 1.0f) >= 0.0005f) {
    float sx = ((float)x - cx) / b_scale + cx;
    float sy = ((float)y - cy) / b_scale + cy;
    int x0 = clamp((int)floor(sx), 0, w - 1);
    int y0 = clamp((int)floor(sy), 0, h - 1);
    int x1 = clamp(x0 + 1, 0, w - 1);
    int y1 = clamp(y0 + 1, 0, h - 1);
    float wx = clamp(sx - (float)x0, 0.0f, 1.0f);
    float wy = clamp(sy - (float)y0, 0.0f, 1.0f);
    b = (1.0f - wy) * ((1.0f - wx) * src_lin[y0 * w + x0].x + wx * src_lin[y0 * w + x1].x)
      + wy * ((1.0f - wx) * src_lin[y1 * w + x0].x + wx * src_lin[y1 * w + x1].x);
  }
  if (fabs(r_scale - 1.0f) >= 0.0005f) {
    float sx = ((float)x - cx) / r_scale + cx;
    float sy = ((float)y - cy) / r_scale + cy;
    int x0 = clamp((int)floor(sx), 0, w - 1);
    int y0 = clamp((int)floor(sy), 0, h - 1);
    int x1 = clamp(x0 + 1, 0, w - 1);
    int y1 = clamp(y0 + 1, 0, h - 1);
    float wx = clamp(sx - (float)x0, 0.0f, 1.0f);
    float wy = clamp(sy - (float)y0, 0.0f, 1.0f);
    r = (1.0f - wy) * ((1.0f - wx) * src_lin[y0 * w + x0].z + wx * src_lin[y0 * w + x1].z)
      + wy * ((1.0f - wx) * src_lin[y1 * w + x0].z + wx * src_lin[y1 * w + x1].z);
  }

  dst_lin[idx] = (float4)(b, g, r, 0.0f);
  int db = clamp((int)floor(128.0f + (b - g) * 127.0f + 0.5f), 0, 255);
  int dr = clamp((int)floor(128.0f + (r - g) * 127.0f + 0.5f), 0, 255);
  dst_dbdr[idx] = (uchar2)((uchar)db, (uchar)dr);
}

__kernel void k_cac_g_half(
    __global const float4* src_lin,
    __global float* g_half,
    int w, int h, int sw, int sh) {
  int x = get_global_id(0);
  int y = get_global_id(1);
  if (x >= sw || y >= sh) return;
  int ix0 = clamp((int)((float)x * ((float)w / (float)sw)), 0, w - 1);
  int iy0 = clamp((int)((float)y * ((float)h / (float)sh)), 0, h - 1);
  int ix1 = clamp(ix0 + 1, 0, w - 1);
  int iy1 = clamp(iy0 + 1, 0, h - 1);
  float g = 0.25f * (src_lin[iy0 * w + ix0].y + src_lin[iy0 * w + ix1].y +
                     src_lin[iy1 * w + ix0].y + src_lin[iy1 * w + ix1].y);
  g_half[y * sw + x] = g;
}

__kernel void k_sobel_l1(
    __global const float* src,
    __global float* dst,
    int sw, int sh) {
  int x = get_global_id(0);
  int y = get_global_id(1);
  if (x >= sw || y >= sh) return;
  int xm = reflect101_idx(x - 1, sw), xp = reflect101_idx(x + 1, sw);
  int ym = reflect101_idx(y - 1, sh), yp = reflect101_idx(y + 1, sh);
  float tl = src[ym * sw + xm], tc = src[ym * sw + x], tr = src[ym * sw + xp];
  float ml = src[y  * sw + xm],                       mr = src[y  * sw + xp];
  float bl = src[yp * sw + xm], bc = src[yp * sw + x], br = src[yp * sw + xp];
  float gx = -tl + tr - 2.0f * ml + 2.0f * mr - bl + br;
  float gy = -tl - 2.0f * tc - tr + bl + 2.0f * bc + br;
  dst[y * sw + x] = fabs(gx) + fabs(gy);
}

inline uchar median9(uchar v0, uchar v1, uchar v2, uchar v3, uchar v4, uchar v5, uchar v6, uchar v7, uchar v8) {
  uchar a[9] = {v0, v1, v2, v3, v4, v5, v6, v7, v8};
  #define OS_SWAP(i, j) { uchar mn = min(a[i], a[j]); uchar mx = max(a[i], a[j]); a[i] = mn; a[j] = mx; }
  OS_SWAP(1, 2); OS_SWAP(4, 5); OS_SWAP(7, 8);
  OS_SWAP(0, 1); OS_SWAP(3, 4); OS_SWAP(6, 7);
  OS_SWAP(1, 2); OS_SWAP(4, 5); OS_SWAP(7, 8);
  OS_SWAP(0, 3); OS_SWAP(5, 8); OS_SWAP(4, 7);
  OS_SWAP(3, 6); OS_SWAP(1, 4); OS_SWAP(2, 5);
  OS_SWAP(4, 7); OS_SWAP(4, 2); OS_SWAP(6, 4);
  OS_SWAP(4, 2);
  #undef OS_SWAP
  return a[4];
}

// Pass 3: Axial CAC 3x3 median + Stage 4 Planck/Bradford 3x3 WB + Exposure + dng_gtm 1D LUT (Linear RGB).
__kernel void k_cac_wb_gtm(
    __global const float4* src_lin,
    __global const uchar2* dbdr,
    __global const float* gmag_half,
    __global const float* gtm_lut,
    __global float4* dst_lin,
    int w, int h, int sw, int sh,
    float cac_str,
    float m00, float m01, float m02,
    float m10, float m11, float m12,
    float m20, float m21, float m22,
    float exp_gain, int has_gtm_lut) {
  int x = get_global_id(0);
  int y = get_global_id(1);
  if (x >= w || y >= h) return;

  float4 p = src_lin[y * w + x];
  float b = p.x, g = p.y, r = p.z;

  if (cac_str > 1e-3f) {
    float fx = ((float)x + 0.5f) * ((float)sw / (float)w) - 0.5f;
    float fy = ((float)y + 0.5f) * ((float)sh / (float)h) - 0.5f;
    float em = sample_f1_bilinear(gmag_half, sw, sh, fx, fy);
    float w_edge = clamp((em - 0.08f) * (1.0f / 0.22f), 0.0f, 1.0f) * cac_str;
    if (w_edge > 1e-4f) {
      int xm = clamp(x - 1, 0, w - 1), xp = clamp(x + 1, 0, w - 1);
      int ym = clamp(y - 1, 0, h - 1), yp = clamp(y + 1, 0, h - 1);
      uchar2 n0 = dbdr[ym * w + xm], n1 = dbdr[ym * w + x], n2 = dbdr[ym * w + xp];
      uchar2 n3 = dbdr[y  * w + xm], n4 = dbdr[y  * w + x], n5 = dbdr[y  * w + xp];
      uchar2 n6 = dbdr[yp * w + xm], n7 = dbdr[yp * w + x], n8 = dbdr[yp * w + xp];
      uchar mb = median9(n0.x, n1.x, n2.x, n3.x, n4.x, n5.x, n6.x, n7.x, n8.x);
      uchar mr = median9(n0.y, n1.y, n2.y, n3.y, n4.y, n5.y, n6.y, n7.y, n8.y);
      float db_cur = b - g;
      float dr_cur = r - g;
      float db_tgt = ((float)mb - 128.0f) * (1.0f / 127.0f);
      float dr_tgt = ((float)mr - 128.0f) * (1.0f / 127.0f);
      b = fmax(0.0f, g + db_cur + w_edge * (db_tgt - db_cur));
      r = fmax(0.0f, g + dr_cur + w_edge * (dr_tgt - dr_cur));
    }
  }

  float r1 = fmax(0.0f, (m00 * r + m01 * g + m02 * b) * exp_gain);
  float g1 = fmax(0.0f, (m10 * r + m11 * g + m12 * b) * exp_gain);
  float b1 = fmax(0.0f, (m20 * r + m21 * g + m22 * b) * exp_gain);
  if (has_gtm_lut) {
    r1 = eval_gtm_lut(gtm_lut, r1);
    g1 = eval_gtm_lut(gtm_lut, g1);
    b1 = eval_gtm_lut(gtm_lut, b1);
  }
  dst_lin[y * w + x] = (float4)(b1, g1, r1, 0.0f);
}
)CL";

const char* kOpenClKernelsPart2 = R"CL(
inline float calc_local_tone_lum(float4 bgr) {
  return fmax(0.0f, 0.0722f * bgr.x + 0.7152f * bgr.y + 0.2126f * bgr.z);
}

inline float remap_perceptual_base(float p_base, float s_norm, float h_norm) {
  float pb = clamp(p_base, 0.0f, 1.0f);
  float om = 1.0f - pb;
  float ws = pb * om * om * om;
  float delta_s = ((s_norm >= 0.0f) ? (1.35f * s_norm) : (0.78f * s_norm)) * ws;

  float p3 = pb * pb * pb;
  float delta_h = (h_norm >= 0.0f)
      ? (0.85f * h_norm * p3 * om)
      : (h_norm * (0.85f * p3 * om + 0.16f * p3 * pb));

  float headroom = 0.0f;
  if (p_base > 1.0f) {
    float h_comp = (h_norm < 0.0f) ? (1.0f + 0.65f * h_norm) : 1.0f;
    headroom = (p_base - 1.0f) * h_comp;
  }
  return fmax(0.0f, pb + delta_s + delta_h + headroom);
}

inline void gamut_soft_clip_rgb(float target_luma, float* r, float* g, float* b) {
  float max_ch = fmax(*r, fmax(*g, *b));
  if (max_ch > 1.0f && target_luma < 1.0f) {
    float denom = max_ch - target_luma;
    if (denom > 1e-6f) {
      float t = clamp((max_ch - 1.0f) / denom, 0.0f, 1.0f);
      *r += t * (target_luma - *r);
      *g += t * (target_luma - *g);
      *b += t * (target_luma - *b);
    }
  }
}

__kernel void k_downsample_lum_half(
    __global const float4* src_lin,
    __global float* lum_s,
    __global float* lum2_s,
    int w, int h, int sw, int sh) {
  int x = get_global_id(0);
  int y = get_global_id(1);
  if (x >= sw || y >= sh) return;
  int ix0 = clamp((int)((float)x * ((float)w / (float)sw)), 0, w - 1);
  int iy0 = clamp((int)((float)y * ((float)h / (float)sh)), 0, h - 1);
  int ix1 = min(ix0 + 1, w - 1);
  int iy1 = min(iy0 + 1, h - 1);
  float l = 0.25f * (calc_local_tone_lum(src_lin[iy0 * w + ix0]) +
                     calc_local_tone_lum(src_lin[iy0 * w + ix1]) +
                     calc_local_tone_lum(src_lin[iy1 * w + ix0]) +
                     calc_local_tone_lum(src_lin[iy1 * w + ix1]));
  int i = y * sw + x;
  lum_s[i] = l;
  lum2_s[i] = l * l;
}

__kernel void k_square_f(__global const float* src, __global float* dst, int n) {
  int i = get_global_id(0);
  if (i >= n) return;
  float v = src[i];
  dst[i] = v * v;
}

__kernel void k_box_h(__global const float* src, __global float* dst, int sw, int sh, int r) {
  int x = get_global_id(0);
  int y = get_global_id(1);
  if (x >= sw || y >= sh) return;
  float sum = 0.0f;
  int row = y * sw;
  for (int k = -r; k <= r; ++k) {
    sum += src[row + reflect101_idx(x + k, sw)];
  }
  dst[row + x] = sum / (float)(2 * r + 1);
}

__kernel void k_box_v(__global const float* src, __global float* dst, int sw, int sh, int r) {
  int x = get_global_id(0);
  int y = get_global_id(1);
  if (x >= sw || y >= sh) return;
  float sum = 0.0f;
  for (int k = -r; k <= r; ++k) {
    sum += src[reflect101_idx(y + k, sh) * sw + x];
  }
  dst[y * sw + x] = sum / (float)(2 * r + 1);
}

__kernel void k_guided_self_ab(
    __global const float* mean_i,
    __global const float* mean_ii,
    __global float* a_out,
    __global float* b_out,
    int n, float eps) {
  int i = get_global_id(0);
  if (i >= n) return;
  float mi = mean_i[i];
  float vi = fmax(mean_ii[i] - mi * mi, 0.0f);
  float a = vi / (vi + eps);
  a_out[i] = a;
  b_out[i] = mi - a * mi;
}

__kernel void k_guided_self_apply(
    __global const float* guide_s,
    __global const float* mean_a,
    __global const float* mean_b,
    __global float* q_out,
    int n) {
  int i = get_global_id(0);
  if (i >= n) return;
  q_out[i] = mean_a[i] * guide_s[i] + mean_b[i];
}

__kernel void k_sobel_relief(
    __global const float* lum_fine_s,
    __global float* relief_s,
    int sw, int sh) {
  int x = get_global_id(0);
  int y = get_global_id(1);
  if (x >= sw || y >= sh) return;
  int xm = reflect101_idx(x - 1, sw), xp = reflect101_idx(x + 1, sw);
  int ym = reflect101_idx(y - 1, sh), yp = reflect101_idx(y + 1, sh);
  float tl = lum_fine_s[ym * sw + xm], tc = lum_fine_s[ym * sw + x], tr = lum_fine_s[ym * sw + xp];
  float ml = lum_fine_s[y  * sw + xm],                               mr = lum_fine_s[y  * sw + xp];
  float bl = lum_fine_s[yp * sw + xm], bc = lum_fine_s[yp * sw + x], br = lum_fine_s[yp * sw + xp];
  float gx = -tl + tr - 2.0f * ml + 2.0f * mr - bl + br;
  float gy = -tl - 2.0f * tc - tr + bl + 2.0f * bc + br;
  relief_s[y * sw + x] = (gx + gy) * 0.08f;
}

__kernel void k_mad_deadzone_lin(
    __global const float4* src_lin,
    __global const float* lum_fine_s,
    __global float* out_deadzone,
    int w, int h, int sw, int sh) {
  int lid = get_local_id(0);
  __local uint hist[512];
  hist[lid] = 0;
  hist[lid + 256] = 0;
  barrier(CLK_LOCAL_MEM_FENCE);

  int step_x = max(1, w / 64);
  int step_y = max(1, h / 64);
  int nx = (w + step_x - 1) / step_x;
  int ny = (h + step_y - 1) / step_y;
  int total = nx * ny;

  for (int i = lid; i < total; i += 256) {
    int gx = (i % nx) * step_x;
    int gy = (i / nx) * step_y;
    float lum = calc_local_tone_lum(src_lin[gy * w + gx]);
    float fx = ((float)gx + 0.5f) * ((float)sw / (float)w) - 0.5f;
    float fy = ((float)gy + 0.5f) * ((float)sh / (float)h) - 0.5f;
    float bf = fmax(0.0f, sample_f1_bilinear(lum_fine_s, sw, sh, fx, fy));
    float ad = fabs(sqrt(lum) - sqrt(bf));
    int bin = clamp((int)(ad * 2048.0f), 0, 511);
    atomic_inc(&hist[bin]);
  }
  barrier(CLK_LOCAL_MEM_FENCE);

  if (lid == 0) {
    uint half_cnt = (uint)(total / 2);
    uint acc = 0;
    int med_bin = 12;
    for (int b = 0; b < 512; ++b) {
      acc += hist[b];
      if (acc >= half_cnt) { med_bin = b; break; }
    }
    float sigma_n = 1.4826f * (((float)med_bin + 0.5f) / 2048.0f);
    out_deadzone[0] = clamp(sigma_n * 2.5f, 0.003f, 0.14f);
  }
}

// Stage 5 full-res Base+Detail local tone, clarity, luma NR, and proportional color restoration.
__kernel void k_apply_local_tone(
    __global const float4* src_lin,
    __global const float* lum_fine_s,
    __global const float* lum_base_s,
    __global const float* relief_s,
    __global const float* deadzone_buf,
    __global float4* dst_lin,
    int w, int h, int sw, int sh,
    int has_base, int has_sh,
    float s_norm, float h_norm,
    float clarity, float nr_str, int enable_pseudo_phase) {
  int x = get_global_id(0);
  int y = get_global_id(1);
  if (x >= w || y >= h) return;

  int idx = y * w + x;
  float4 p = src_lin[idx];
  float b = p.x, g = p.y, r = p.z;
  float lum = calc_local_tone_lum(p);
  float fx = ((float)x + 0.5f) * ((float)sw / (float)w) - 0.5f;
  float fy = ((float)y + 0.5f) * ((float)sh / (float)h) - 0.5f;

  float l_fine = fmax(0.0f, sample_f1_bilinear(lum_fine_s, sw, sh, fx, fy));
  float l_base = has_base ? fmax(0.0f, sample_f1_bilinear(lum_base_s, sw, sh, fx, fy)) : l_fine;
  float dz = deadzone_buf[0];

  float p_lum = sqrt(lum);
  float p_fine = sqrt(l_fine);
  float p_base = sqrt(l_base);

  float d_fine = p_lum - p_fine;
  if (nr_str > 1e-3f) {
    float nr_keep = 1.0f - 0.94f * nr_str;
    float t_nr = clamp((fabs(d_fine) - dz) / fmax(dz, 1e-4f), 0.0f, 1.0f);
    d_fine *= (nr_keep + t_nr * (1.0f - nr_keep));
  }

  float d_mid = p_fine - p_base;
  if (clarity > 1e-3f) {
    float gate = (nr_str > 1e-3f)
        ? clamp((fabs(d_mid) - 0.55f * dz) / fmax(0.65f * dz, 1e-4f), 0.0f, 1.0f)
        : 1.0f;
    float pb_c = clamp(p_base, 0.0f, 1.0f);
    float cap = 0.15f * clamp(4.0f * pb_c * (1.0f - pb_c), 0.18f, 1.0f);
    float boost = d_mid * (clarity * 0.01f * 1.15f) * gate;
    d_mid += cap * tanh(boost / fmax(cap, 1e-4f));
  } else if (clarity < -1e-3f) {
    d_mid *= (1.0f + (clarity * 0.01f) * 0.72f);
  }

  if (has_sh) {
    p_base = remap_perceptual_base(p_base, s_norm, h_norm);
  }

  float rel_p = enable_pseudo_phase
      ? clamp(sample_f1_bilinear(relief_s, sw, sh, fx, fy) * 0.65f, -0.045f, 0.045f)
      : 0.0f;
  float p_out = fmax(0.0f, p_base + d_mid + d_fine + rel_p);
  float l_out = p_out * p_out;
  float ratio = (lum > 1e-6f) ? (l_out / lum) : 1.0f;
  r *= ratio;
  g *= ratio;
  b *= ratio;
  if (ratio > 1.0f) {
    gamut_soft_clip_rgb(fmin(l_out, 1.0f), &r, &g, &b);
  }
  dst_lin[idx] = (float4)(b, g, r, 0.0f);
}
)CL";

const char* kOpenClKernelsPart3 = R"CL(
__kernel void k_downsample_chroma_half(
    __global const float4* src_lin,
    __global float* y_s,
    __global float* y2_s,
    __global float* dr_s,
    __global float* ydr_s,
    __global float* db_s,
    __global float* ydb_s,
    int w, int h, int sw, int sh) {
  int x = get_global_id(0);
  int y = get_global_id(1);
  if (x >= sw || y >= sh) return;
  int ix0 = clamp((int)((float)x * ((float)w / (float)sw)), 0, w - 1);
  int iy0 = clamp((int)((float)y * ((float)h / (float)sh)), 0, h - 1);
  int ix1 = min(ix0 + 1, w - 1);
  int iy1 = min(iy0 + 1, h - 1);
  float4 avg = 0.25f * (src_lin[iy0 * w + ix0] + src_lin[iy0 * w + ix1] +
                        src_lin[iy1 * w + ix0] + src_lin[iy1 * w + ix1]);
  float y_bt = 0.0722f * avg.x + 0.7152f * avg.y + 0.2126f * avg.z;
  float dr = avg.z - y_bt;
  float db = avg.x - y_bt;
  int i = y * sw + x;
  y_s[i] = y_bt;
  y2_s[i] = y_bt * y_bt;
  dr_s[i] = dr;
  ydr_s[i] = y_bt * dr;
  db_s[i] = db;
  ydb_s[i] = y_bt * db;
}

__kernel void k_guided_chroma_ab(
    __global const float* mean_y,
    __global const float* mean_yy,
    __global const float* mean_dr,
    __global const float* mean_ydr,
    __global const float* mean_db,
    __global const float* mean_ydb,
    __global float* adr, __global float* bdr,
    __global float* adb, __global float* bdb,
    int n, float eps_c) {
  int i = get_global_id(0);
  if (i >= n) return;
  float my = mean_y[i];
  float vy = fmax(mean_yy[i] - my * my, 0.0f);
  float denom = vy + eps_c;
  float mdr = mean_dr[i];
  float a_r = (mean_ydr[i] - my * mdr) / denom;
  adr[i] = a_r;
  bdr[i] = mdr - a_r * my;
  float mdb = mean_db[i];
  float a_b = (mean_ydb[i] - my * mdb) / denom;
  adb[i] = a_b;
  bdb[i] = mdb - a_b * my;
}

__kernel void k_guided_chroma_apply(
    __global const float* y_s,
    __global const float* mean_adr, __global const float* mean_bdr,
    __global const float* mean_adb, __global const float* mean_bdb,
    __global float* q_dr_s,
    __global float* q_db_s,
    int n) {
  int i = get_global_id(0);
  if (i >= n) return;
  float yi = y_s[i];
  q_dr_s[i] = mean_adr[i] * yi + mean_bdr[i];
  q_db_s[i] = mean_adb[i] * yi + mean_bdb[i];
}

__kernel void k_color_output_bgr(
    __global const float4* src_lin,
    __global const float* q_dr_s,
    __global const float* q_db_s,
    __global uchar* out_bgr,
    int w, int h, int sw, int sh,
    int use_chroma_nr, float c_nr,
    int do_floor, float floor_lin,
    int do_color, float vibrance, float saturation,
    int stain_mode, int is_darkfield) {
  int x = get_global_id(0);
  int y = get_global_id(1);
  if (x >= w || y >= h) return;

  int idx = y * w + x;
  float4 p = src_lin[idx];
  float b = p.x, g = p.y, r = p.z;

  if (use_chroma_nr) {
    float fx = ((float)x + 0.5f) * ((float)sw / (float)w) - 0.5f;
    float fy = ((float)y + 0.5f) * ((float)sh / (float)h) - 0.5f;
    float y_bt = 0.0722f * b + 0.7152f * g + 0.2126f * r;
    float dr_f = sample_f1_bilinear(q_dr_s, sw, sh, fx, fy);
    float db_f = sample_f1_bilinear(q_db_s, sw, sh, fx, fy);
    float dr_new = (1.0f - c_nr) * (r - y_bt) + c_nr * dr_f;
    float db_new = (1.0f - c_nr) * (b - y_bt) + c_nr * db_f;
    r = fmax(0.0f, y_bt + dr_new);
    b = fmax(0.0f, y_bt + db_new);
    g = fmax(0.0f, (y_bt - 0.2126f * r - 0.0722f * b) * (1.0f / 0.7152f));
  }

  if (do_floor) {
    float y_bt = 0.0722f * b + 0.7152f * g + 0.2126f * r;
    if (y_bt < floor_lin) {
      float t = clamp(y_bt / floor_lin, 0.0f, 1.0f);
      float st = t * t * (3.0f - 2.0f * t);
      r *= st;
      g *= st;
      b *= st;
    }
  }

  if (do_color) {
    float y_bt = 0.0722f * b + 0.7152f * g + 0.2126f * r;
    float mx = fmax(r, fmax(g, b));
    float mn = fmin(r, fmin(g, b));
    float cur_sat = (mx > 1e-4f) ? clamp((mx - mn) / mx, 0.0f, 1.0f) : 0.0f;
    float vib_sc = 1.0f + (vibrance * 0.01f) * (1.0f - cur_sat);
    float sat_sc = fmax(0.0f, 1.0f + saturation * 0.01f);
    float tot = fmax(0.0f, sat_sc * vib_sc);
    r = fmax(0.0f, y_bt + tot * (r - y_bt));
    g = fmax(0.0f, y_bt + tot * (g - y_bt));
    b = fmax(0.0f, y_bt + tot * (b - y_bt));
    if (tot > 1.0f) {
      gamut_soft_clip_rgb(fmin(y_bt, 1.0f), &r, &g, &b);
    }
  }

  uchar sb = lin_to_srgb_u8(b);
  uchar sg = lin_to_srgb_u8(g);
  uchar sr = lin_to_srgb_u8(r);

  if (stain_mode == 2) {
    float v = (0.114f * (float)sb + 0.587f * (float)sg + 0.299f * (float)sr) * (1.0f / 255.0f);
    if (!is_darkfield) v = clamp((0.82f - v) * 1.35f, 0.0f, 1.0f);
    sb = (uchar)clamp((int)(v * 0.18f * 255.0f + 0.5f), 0, 255);
    sg = (uchar)clamp((int)(pow(v, 0.85f) * 255.0f + 0.5f), 0, 255);
    sr = (uchar)clamp((int)(v * v * 0.35f * 255.0f + 0.5f), 0, 255);
  } else if (stain_mode == 3) {
    float v = (0.114f * (float)sb + 0.587f * (float)sg + 0.299f * (float)sr) * (1.0f / 255.0f);
    sb = (uchar)clamp((int)(v * v * 0.45f * 255.0f + 0.5f), 0, 255);
    sg = (uchar)clamp((int)(pow(v, 1.1f) * 0.82f * 255.0f + 0.5f), 0, 255);
    sr = (uchar)clamp((int)(pow(v, 0.85f) * 255.0f + 0.5f), 0, 255);
  }

  int o = idx * 3;
  out_bgr[o]     = sb;
  out_bgr[o + 1] = sg;
  out_bgr[o + 2] = sr;
}

__kernel void k_warp_affine_bgr(
    __global const uchar* src_bgr,
    __global uchar* dst_bgr,
    int w, int h,
    float m00, float m01, float m02,
    float m10, float m11, float m12,
    int border_reflect) {
  int x = get_global_id(0);
  int y = get_global_id(1);
  if (x >= w || y >= h) return;
  float sx = m00 * (float)x + m01 * (float)y + m02;
  float sy = m10 * (float)x + m11 * (float)y + m12;
  float3 bgr = sample_bgr_bilinear(src_bgr, w, h, sx, sy, border_reflect);
  int o = (y * w + x) * 3;
  dst_bgr[o]     = (uchar)clamp((int)(bgr.x + 0.5f), 0, 255);
  dst_bgr[o + 1] = (uchar)clamp((int)(bgr.y + 0.5f), 0, 255);
  dst_bgr[o + 2] = (uchar)clamp((int)(bgr.z + 0.5f), 0, 255);
}

__kernel void k_focus_pca_gray(
    __global const uchar* bgr,
    __global float* gray,
    int w, int h, float wb, float wg, float wr) {
  int i = get_global_id(0);
  int n = w * h;
  if (i >= n) return;
  int o = i * 3;
  const float inv = 1.0f / 255.0f;
  gray[i] = ((float)bgr[o] * wb + (float)bgr[o + 1] * wg + (float)bgr[o + 2] * wr) * inv;
}

__kernel void k_focus_energy_raw(
    __global const float* gray,
    __global float* energy,
    int w, int h) {
  int x = get_global_id(0);
  int y = get_global_id(1);
  if (x >= w || y >= h) return;
  int xm = reflect101_idx(x - 1, w), xp = reflect101_idx(x + 1, w);
  int ym = reflect101_idx(y - 1, h), yp = reflect101_idx(y + 1, h);
  float tl = gray[ym * w + xm], tc = gray[ym * w + x], tr = gray[ym * w + xp];
  float ml = gray[y  * w + xm], mc = gray[y  * w + x], mr = gray[y  * w + xp];
  float bl = gray[yp * w + xm], bc = gray[yp * w + x], br = gray[yp * w + xp];
  float lap = 2.0f * (tl + tr + bl + br) - 8.0f * mc;
  float gx = -tl + tr - 2.0f * ml + 2.0f * mr - bl + br;
  float gy = -tl - 2.0f * tc - tr + bl + 2.0f * bc + br;
  energy[y * w + x] = fabs(lap) + 0.35f * hypot(gx, gy);
}

__kernel void k_gauss5_h(__global const float* src, __global float* dst, int w, int h) {
  int x = get_global_id(0);
  int y = get_global_id(1);
  if (x >= w || y >= h) return;
  const float k0 = 0.05448868f, k1 = 0.24420134f, k2 = 0.40261995f;
  int row = y * w;
  float v = k0 * src[row + reflect101_idx(x - 2, w)]
          + k1 * src[row + reflect101_idx(x - 1, w)]
          + k2 * src[row + x]
          + k1 * src[row + reflect101_idx(x + 1, w)]
          + k0 * src[row + reflect101_idx(x + 2, w)];
  dst[row + x] = v;
}

__kernel void k_gauss5_v(__global const float* src, __global float* dst, int w, int h) {
  int x = get_global_id(0);
  int y = get_global_id(1);
  if (x >= w || y >= h) return;
  const float k0 = 0.05448868f, k1 = 0.24420134f, k2 = 0.40261995f;
  float v = k0 * src[reflect101_idx(y - 2, h) * w + x]
          + k1 * src[reflect101_idx(y - 1, h) * w + x]
          + k2 * src[y * w + x]
          + k1 * src[reflect101_idx(y + 1, h) * w + x]
          + k0 * src[reflect101_idx(y + 2, h) * w + x];
  dst[y * w + x] = v;
}

__kernel void k_focus_dmap_accum(
    __global const uchar* frame_bgr,
    __global const float* energy,
    __global const uchar* lock_mask,
    __global const float* z_cont,
    __global float4* accum,
    int n, float frame_idx, float inv_2sigma2, int is_anchor, int has_lock) {
  int i = get_global_id(0);
  if (i >= n) return;
  float dz = z_cont[i] - frame_idx;
  float dw = exp(-dz * dz * inv_2sigma2);
  float e = energy[i];
  float w = dw * (e * e + 1e-4f);
  if (!is_anchor && has_lock && lock_mask[i] > 0) w = 0.0f;
  w += is_anchor ? 1e-6f : 1e-8f;
  int o = i * 3;
  float4 cur = accum[i];
  cur.x += (float)frame_bgr[o]     * w;
  cur.y += (float)frame_bgr[o + 1] * w;
  cur.z += (float)frame_bgr[o + 2] * w;
  cur.w += w;
  accum[i] = cur;
}

__kernel void k_focus_dmap_finalize(__global const float4* accum, __global uchar* out_bgr, int n) {
  int i = get_global_id(0);
  if (i >= n) return;
  float4 cur = accum[i];
  float inv = 1.0f / fmax(cur.w, 1e-12f);
  int o = i * 3;
  out_bgr[o]     = (uchar)clamp((int)(cur.x * inv + 0.5f), 0, 255);
  out_bgr[o + 1] = (uchar)clamp((int)(cur.y * inv + 0.5f), 0, 255);
  out_bgr[o + 2] = (uchar)clamp((int)(cur.z * inv + 0.5f), 0, 255);
}

__kernel void k_focus_pmax_w8(
    __global const float* energy,
    __global const uchar* lock_mask,
    __global float* weight,
    __global float* weight_sum,
    int n, int is_anchor, int has_lock, int first_frame) {
  int i = get_global_id(0);
  if (i >= n) return;
  float e = energy[i];
  float w2 = e * e;
  float w4 = w2 * w2;
  float w8 = w4 * w4 + 1e-8f;
  if (!is_anchor && has_lock && lock_mask[i] > 0) w8 = 1e-10f;
  weight[i] = w8;
  weight_sum[i] = first_frame ? w8 : (weight_sum[i] + w8);
}

__kernel void k_focus_pmax_norm(__global float* weight, __global const float* weight_sum, int n) {
  int i = get_global_id(0);
  if (i >= n) return;
  weight[i] /= fmax(weight_sum[i], 1e-12f);
}
)CL";

}  // namespace

struct GpuAccelerator::Impl {
  ClApi cl;
  bool ready = false;
  std::string device_name;
  std::mutex mtx;

  cl_device_id dev = nullptr;
  cl_context ctx = nullptr;
  cl_command_queue queue = nullptr;
  cl_program prog = nullptr;

  cl_kernel k_linearize_warp = nullptr;
  cl_kernel k_dpc_lsc = nullptr;
  cl_kernel k_cac_radial_prep = nullptr;
  cl_kernel k_cac_g_half = nullptr;
  cl_kernel k_sobel_l1 = nullptr;
  cl_kernel k_cac_wb_gtm = nullptr;
  cl_kernel k_downsample_lum_half = nullptr;
  cl_kernel k_square_f = nullptr;
  cl_kernel k_box_h = nullptr;
  cl_kernel k_box_v = nullptr;
  cl_kernel k_guided_self_ab = nullptr;
  cl_kernel k_guided_self_apply = nullptr;
  cl_kernel k_sobel_relief = nullptr;
  cl_kernel k_mad_deadzone_lin = nullptr;
  cl_kernel k_apply_local_tone = nullptr;
  cl_kernel k_downsample_chroma_half = nullptr;
  cl_kernel k_guided_chroma_ab = nullptr;
  cl_kernel k_guided_chroma_apply = nullptr;
  cl_kernel k_color_output_bgr = nullptr;
  cl_kernel k_warp_affine_bgr = nullptr;
  cl_kernel k_focus_pca_gray = nullptr;
  cl_kernel k_focus_energy_raw = nullptr;
  cl_kernel k_gauss5_h = nullptr;
  cl_kernel k_gauss5_v = nullptr;
  cl_kernel k_focus_dmap_accum = nullptr;
  cl_kernel k_focus_dmap_finalize = nullptr;
  cl_kernel k_focus_pmax_w8 = nullptr;
  cl_kernel k_focus_pmax_norm = nullptr;

  int pool_w = 0, pool_h = 0, pool_sw = 0, pool_sh = 0;
  cl_mem d_in_bgr = nullptr;
  cl_mem d_out_bgr = nullptr;
  cl_mem d_lin0 = nullptr;
  cl_mem d_lin1 = nullptr;
  cl_mem d_lin2 = nullptr;
  cl_mem d_dbdr = nullptr;
  cl_mem d_g_half = nullptr;
  cl_mem d_gmag_half = nullptr;
  cl_mem d_y_s = nullptr, d_yy_s = nullptr;
  cl_mem d_cr_s = nullptr, d_ycr_s = nullptr;
  cl_mem d_cb_s = nullptr, d_ycb_s = nullptr;
  cl_mem d_tmp_s = nullptr;
  cl_mem d_mi = nullptr, d_mii = nullptr;
  cl_mem d_mcr = nullptr, d_micr = nullptr;
  cl_mem d_mcb = nullptr, d_micb = nullptr;
  cl_mem d_ay = nullptr, d_by = nullptr;
  cl_mem d_acr = nullptr, d_bcr = nullptr;
  cl_mem d_acb = nullptr, d_bcb = nullptr;
  cl_mem d_may = nullptr, d_mby = nullptr;
  cl_mem d_macr = nullptr, d_mbcr = nullptr;
  cl_mem d_macb = nullptr, d_mbcb = nullptr;
  cl_mem d_lum_fine_s = nullptr, d_lum_base_s = nullptr, d_relief_s = nullptr;
  cl_mem d_q_dr_s = nullptr, d_q_db_s = nullptr;
  cl_mem d_gtm_lut = nullptr;
  cl_mem d_deadzone = nullptr;

  int lsc_w = 0, lsc_h = 0;
  cl_mem d_lsc = nullptr;

  int f_w = 0, f_h = 0;
  cl_mem d_f_bgr = nullptr;
  cl_mem d_f_gray = nullptr;
  cl_mem d_f_tmp0 = nullptr;
  cl_mem d_f_tmp1 = nullptr;
  cl_mem d_f_mask = nullptr;
  cl_mem d_f_zcont = nullptr;
  cl_mem d_f_accum = nullptr;
  cl_mem d_f_wsum = nullptr;

  bool Init() {
    if (!cl.Load()) return false;

    cl_uint n_plat = 0;
    if (cl.GetPlatformIDs(0, nullptr, &n_plat) != CL_SUCCESS || n_plat == 0) return false;
    std::vector<cl_platform_id> plats(n_plat);
    if (cl.GetPlatformIDs(n_plat, plats.data(), nullptr) != CL_SUCCESS) return false;

    cl_device_id best_dev = nullptr;
    int best_score = -1;
    std::string best_name;

    for (cl_platform_id p : plats) {
      cl_uint n_dev = 0;
      if (cl.GetDeviceIDs(p, CL_DEVICE_TYPE_GPU, 0, nullptr, &n_dev) != CL_SUCCESS || n_dev == 0) {
        continue;
      }
      std::vector<cl_device_id> devs(n_dev);
      if (cl.GetDeviceIDs(p, CL_DEVICE_TYPE_GPU, n_dev, devs.data(), nullptr) != CL_SUCCESS) {
        continue;
      }
      for (cl_device_id d : devs) {
        char name_buf[256] = {};
        char vendor_buf[256] = {};
        cl_uint cu = 0;
        cl_bool unified = CL_TRUE;
        cl.GetDeviceInfo(d, CL_DEVICE_NAME, sizeof(name_buf), name_buf, nullptr);
        cl.GetDeviceInfo(d, CL_DEVICE_VENDOR, sizeof(vendor_buf), vendor_buf, nullptr);
        cl.GetDeviceInfo(d, CL_DEVICE_MAX_COMPUTE_UNITS, sizeof(cu), &cu, nullptr);
        cl.GetDeviceInfo(d, CL_DEVICE_HOST_UNIFIED_MEMORY, sizeof(unified), &unified, nullptr);

        const std::string lname = ToLowerStr(name_buf);
        const std::string lvend = ToLowerStr(vendor_buf);
        if (lname.find("basic render") != std::string::npos ||
            lname.find("microsoft") != std::string::npos ||
            lname.find("warp") != std::string::npos) {
          continue;
        }
        int score = static_cast<int>(cu);
        if (unified == CL_FALSE) score += 1000;
        if (lvend.find("nvidia") != std::string::npos) score += 200;
        else if (lvend.find("amd") != std::string::npos || lvend.find("advanced micro") != std::string::npos) score += 100;
        if (score > best_score) {
          best_score = score;
          best_dev = d;
          best_name = name_buf;
        }
      }
    }
    if (!best_dev) return false;

    cl_int err = CL_SUCCESS;
    dev = best_dev;
    device_name = best_name;
    ctx = cl.CreateContext(nullptr, 1, &dev, nullptr, nullptr, &err);
    if (!ctx || err != CL_SUCCESS) return false;
    queue = cl.CreateCommandQueue(ctx, dev, 0, &err);
    if (!queue || err != CL_SUCCESS) return false;

    char drv_buf[256] = {};
    cl.GetDeviceInfo(dev, CL_DRIVER_VERSION, sizeof(drv_buf), drv_buf, nullptr);
    const auto fnv1a = [](uint64_t h, const char* s, size_t n) {
      for (size_t i = 0; i < n; ++i) {
        h ^= static_cast<unsigned char>(s[i]);
        h *= 1099511628211ULL;
      }
      return h;
    };
    uint64_t key = 14695981039346656037ULL;
    key = fnv1a(key, device_name.data(), device_name.size());
    key = fnv1a(key, drv_buf, std::strlen(drv_buf));
    key = fnv1a(key, kOpenClKernelsPart1, std::strlen(kOpenClKernelsPart1));
    key = fnv1a(key, kOpenClKernelsPart2, std::strlen(kOpenClKernelsPart2));
    key = fnv1a(key, kOpenClKernelsPart3, std::strlen(kOpenClKernelsPart3));

    std::filesystem::path cache_file;
    {
      const char* base = std::getenv("LOCALAPPDATA");
      if (!base || !base[0]) base = std::getenv("HOME");
      if (base && base[0]) {
        std::ostringstream fn;
        fn << "ocl_cache_" << std::hex << key << ".bin";
        cache_file = std::filesystem::path(base) / "OpenScopy" / fn.str();
      }
    }

    bool built = false;
    if (!cache_file.empty() && cl.CreateProgramWithBinary && std::filesystem::is_regular_file(cache_file)) {
      std::ifstream rf(cache_file, std::ios::binary | std::ios::ate);
      const auto sz = rf.is_open() ? rf.tellg() : std::streampos(0);
      if (sz > 16) {
        std::vector<unsigned char> bin(static_cast<size_t>(sz));
        rf.seekg(0);
        rf.read(reinterpret_cast<char*>(bin.data()), sz);
        const size_t bin_len = bin.size();
        const unsigned char* bin_ptr = bin.data();
        cl_int bin_st = CL_SUCCESS;
        cl_program cached = cl.CreateProgramWithBinary(ctx, 1, &dev, &bin_len, &bin_ptr, &bin_st, &err);
        if (cached && err == CL_SUCCESS && bin_st == CL_SUCCESS &&
            cl.BuildProgram(cached, 1, &dev, "-cl-fast-relaxed-math", nullptr, nullptr) == CL_SUCCESS) {
          prog = cached;
          built = true;
        } else if (cached && cl.ReleaseProgram) {
          cl.ReleaseProgram(cached);
        }
      }
    }

    if (!built) {
      const char* src_ptrs[3] = {kOpenClKernelsPart1, kOpenClKernelsPart2, kOpenClKernelsPart3};
      const size_t src_lens[3] = {std::strlen(kOpenClKernelsPart1),
                                  std::strlen(kOpenClKernelsPart2),
                                  std::strlen(kOpenClKernelsPart3)};
      prog = cl.CreateProgramWithSource(ctx, 3, src_ptrs, src_lens, &err);
      if (!prog || err != CL_SUCCESS) return false;
      if (cl.BuildProgram(prog, 1, &dev, "-cl-fast-relaxed-math", nullptr, nullptr) != CL_SUCCESS) {
        return false;
      }
      if (!cache_file.empty() && cl.GetProgramInfo) {
        size_t bin_sz = 0;
        if (cl.GetProgramInfo(prog, CL_PROGRAM_BINARY_SIZES, sizeof(bin_sz), &bin_sz, nullptr) ==
                CL_SUCCESS &&
            bin_sz > 16) {
          std::vector<unsigned char> bin(bin_sz);
          unsigned char* ptr = bin.data();
          if (cl.GetProgramInfo(prog, CL_PROGRAM_BINARIES, sizeof(ptr), &ptr, nullptr) == CL_SUCCESS) {
            std::error_code ec;
            std::filesystem::create_directories(cache_file.parent_path(), ec);
            std::ofstream wf(cache_file, std::ios::binary);
            if (wf.is_open()) wf.write(reinterpret_cast<const char*>(bin.data()), bin_sz);
          }
        }
      }
    }

    auto mk = [&](const char* name) -> cl_kernel {
      cl_int ke = CL_SUCCESS;
      cl_kernel k = cl.CreateKernel(prog, name, &ke);
      return (ke == CL_SUCCESS) ? k : nullptr;
    };
    k_linearize_warp = mk("k_linearize_warp");
    k_dpc_lsc = mk("k_dpc_lsc");
    k_cac_radial_prep = mk("k_cac_radial_prep");
    k_cac_g_half = mk("k_cac_g_half");
    k_sobel_l1 = mk("k_sobel_l1");
    k_cac_wb_gtm = mk("k_cac_wb_gtm");
    k_downsample_lum_half = mk("k_downsample_lum_half");
    k_square_f = mk("k_square_f");
    k_box_h = mk("k_box_h");
    k_box_v = mk("k_box_v");
    k_guided_self_ab = mk("k_guided_self_ab");
    k_guided_self_apply = mk("k_guided_self_apply");
    k_sobel_relief = mk("k_sobel_relief");
    k_mad_deadzone_lin = mk("k_mad_deadzone_lin");
    k_apply_local_tone = mk("k_apply_local_tone");
    k_downsample_chroma_half = mk("k_downsample_chroma_half");
    k_guided_chroma_ab = mk("k_guided_chroma_ab");
    k_guided_chroma_apply = mk("k_guided_chroma_apply");
    k_color_output_bgr = mk("k_color_output_bgr");
    k_warp_affine_bgr = mk("k_warp_affine_bgr");
    k_focus_pca_gray = mk("k_focus_pca_gray");
    k_focus_energy_raw = mk("k_focus_energy_raw");
    k_gauss5_h = mk("k_gauss5_h");
    k_gauss5_v = mk("k_gauss5_v");
    k_focus_dmap_accum = mk("k_focus_dmap_accum");
    k_focus_dmap_finalize = mk("k_focus_dmap_finalize");
    k_focus_pmax_w8 = mk("k_focus_pmax_w8");
    k_focus_pmax_norm = mk("k_focus_pmax_norm");

    if (!k_linearize_warp || !k_dpc_lsc || !k_cac_radial_prep || !k_cac_g_half || !k_sobel_l1 ||
        !k_cac_wb_gtm || !k_downsample_lum_half || !k_square_f || !k_box_h || !k_box_v ||
        !k_guided_self_ab || !k_guided_self_apply || !k_sobel_relief || !k_mad_deadzone_lin ||
        !k_apply_local_tone || !k_downsample_chroma_half || !k_guided_chroma_ab ||
        !k_guided_chroma_apply || !k_color_output_bgr || !k_warp_affine_bgr || !k_focus_pca_gray ||
        !k_focus_energy_raw || !k_gauss5_h || !k_gauss5_v || !k_focus_dmap_accum ||
        !k_focus_dmap_finalize || !k_focus_pmax_w8 || !k_focus_pmax_norm) {
      return false;
    }

    d_gtm_lut = cl.CreateBuffer(ctx, CL_MEM_READ_ONLY, (kGtmLutSize + 1) * sizeof(float), nullptr, &err);
    d_deadzone = cl.CreateBuffer(ctx, CL_MEM_READ_WRITE, sizeof(float), nullptr, &err);
    if (!d_gtm_lut || !d_deadzone) return false;

    ready = true;
    return true;
  }

  void FreeBuf(cl_mem& m) {
    if (m) {
      cl.ReleaseMemObject(m);
      m = nullptr;
    }
  }

  bool EnsureIspPool(int w, int h) {
    if (pool_w == w && pool_h == h && d_in_bgr) return true;
    for (cl_mem* p : {&d_in_bgr, &d_out_bgr, &d_lin0, &d_lin1, &d_lin2, &d_dbdr,
                      &d_g_half, &d_gmag_half, &d_y_s, &d_yy_s, &d_cr_s, &d_ycr_s, &d_cb_s, &d_ycb_s,
                      &d_tmp_s, &d_mi, &d_mii, &d_mcr, &d_micr, &d_mcb, &d_micb, &d_ay, &d_by,
                      &d_acr, &d_bcr, &d_acb, &d_bcb, &d_may, &d_mby, &d_macr, &d_mbcr, &d_macb,
                      &d_mbcb, &d_lum_fine_s, &d_lum_base_s, &d_relief_s, &d_q_dr_s, &d_q_db_s}) {
      FreeBuf(*p);
    }
    pool_w = w;
    pool_h = h;
    pool_sw = std::max(16, w / 2);
    pool_sh = std::max(16, h / 2);

    const size_t n = static_cast<size_t>(w) * static_cast<size_t>(h);
    const size_t ns = static_cast<size_t>(pool_sw) * static_cast<size_t>(pool_sh);
    cl_int err = CL_SUCCESS;
    auto mk = [&](size_t bytes, cl_mem_flags fl = CL_MEM_READ_WRITE) -> cl_mem {
      cl_mem b = cl.CreateBuffer(ctx, fl, bytes, nullptr, &err);
      return (err == CL_SUCCESS) ? b : nullptr;
    };

    d_in_bgr = mk(n * 3, CL_MEM_READ_ONLY);
    d_out_bgr = mk(n * 3, CL_MEM_WRITE_ONLY);
    d_lin0 = mk(n * 16);
    d_lin1 = mk(n * 16);
    d_lin2 = mk(n * 16);
    d_dbdr = mk(n * 2);
    d_g_half = mk(ns * 4);
    d_gmag_half = mk(ns * 4);
    d_y_s = mk(ns * 4); d_yy_s = mk(ns * 4);
    d_cr_s = mk(ns * 4); d_ycr_s = mk(ns * 4);
    d_cb_s = mk(ns * 4); d_ycb_s = mk(ns * 4);
    d_tmp_s = mk(ns * 4);
    d_mi = mk(ns * 4); d_mii = mk(ns * 4);
    d_mcr = mk(ns * 4); d_micr = mk(ns * 4);
    d_mcb = mk(ns * 4); d_micb = mk(ns * 4);
    d_ay = mk(ns * 4); d_by = mk(ns * 4);
    d_acr = mk(ns * 4); d_bcr = mk(ns * 4);
    d_acb = mk(ns * 4); d_bcb = mk(ns * 4);
    d_may = mk(ns * 4); d_mby = mk(ns * 4);
    d_macr = mk(ns * 4); d_mbcr = mk(ns * 4);
    d_macb = mk(ns * 4); d_mbcb = mk(ns * 4);
    d_lum_fine_s = mk(ns * 4); d_lum_base_s = mk(ns * 4); d_relief_s = mk(ns * 4);
    d_q_dr_s = mk(ns * 4); d_q_db_s = mk(ns * 4);
    return d_in_bgr && d_out_bgr && d_lin0 && d_lin1 && d_lin2 && d_dbdr &&
           d_q_db_s && d_relief_s && d_lum_base_s;
  }

  bool EnsureFocusPool(int w, int h) {
    if (f_w == w && f_h == h && d_f_bgr) return true;
    for (cl_mem* p : {&d_f_bgr, &d_f_gray, &d_f_tmp0, &d_f_tmp1, &d_f_mask, &d_f_zcont, &d_f_accum,
                      &d_f_wsum}) {
      FreeBuf(*p);
    }
    f_w = w;
    f_h = h;
    const size_t n = static_cast<size_t>(w) * static_cast<size_t>(h);
    cl_int err = CL_SUCCESS;
    auto mk = [&](size_t bytes) -> cl_mem {
      cl_mem b = cl.CreateBuffer(ctx, CL_MEM_READ_WRITE, bytes, nullptr, &err);
      return (err == CL_SUCCESS) ? b : nullptr;
    };
    d_f_bgr = mk(n * 3);
    d_f_gray = mk(n * 4);
    d_f_tmp0 = mk(n * 4);
    d_f_tmp1 = mk(n * 4);
    d_f_mask = mk(n);
    d_f_zcont = mk(n * 4);
    d_f_accum = mk(n * 16);
    d_f_wsum = mk(n * 4);
    return d_f_bgr && d_f_gray && d_f_tmp0 && d_f_tmp1 && d_f_mask && d_f_zcont && d_f_accum &&
           d_f_wsum;
  }

  template <typename T>
  void SetArg(cl_kernel k, cl_uint idx, const T& val) {
    cl.SetKernelArg(k, idx, sizeof(T), &val);
  }

  bool Run2D(cl_kernel k, int w, int h) {
    const size_t g[2] = {static_cast<size_t>(w), static_cast<size_t>(h)};
    return cl.EnqueueNDRangeKernel(queue, k, 2, nullptr, g, nullptr, 0, nullptr, nullptr) ==
           CL_SUCCESS;
  }

  bool Run1D(cl_kernel k, size_t n) {
    return cl.EnqueueNDRangeKernel(queue, k, 1, nullptr, &n, nullptr, 0, nullptr, nullptr) ==
           CL_SUCCESS;
  }

  bool EnqueueBoxFilter(cl_mem src, cl_mem dst, int sw, int sh, int radius) {
    SetArg(k_box_h, 0, src);
    SetArg(k_box_h, 1, d_tmp_s);
    SetArg(k_box_h, 2, sw);
    SetArg(k_box_h, 3, sh);
    SetArg(k_box_h, 4, radius);
    if (!Run2D(k_box_h, sw, sh)) return false;

    SetArg(k_box_v, 0, d_tmp_s);
    SetArg(k_box_v, 1, dst);
    SetArg(k_box_v, 2, sw);
    SetArg(k_box_v, 3, sh);
    SetArg(k_box_v, 4, radius);
    return Run2D(k_box_v, sw, sh);
  }

  bool EnqueueSelfGuidedFilter(cl_mem guide_s, cl_mem guide2_s, cl_mem q_out_s,
                               int sw, int sh, int radius, float eps) {
    const size_t ns = static_cast<size_t>(sw) * static_cast<size_t>(sh);
    const int nsi = static_cast<int>(ns);
    if (!EnqueueBoxFilter(guide_s, d_mi, sw, sh, radius)) return false;
    if (!EnqueueBoxFilter(guide2_s, d_mii, sw, sh, radius)) return false;
    SetArg(k_guided_self_ab, 0, d_mi);
    SetArg(k_guided_self_ab, 1, d_mii);
    SetArg(k_guided_self_ab, 2, d_ay);
    SetArg(k_guided_self_ab, 3, d_by);
    SetArg(k_guided_self_ab, 4, nsi);
    SetArg(k_guided_self_ab, 5, eps);
    if (!Run1D(k_guided_self_ab, ns)) return false;
    if (!EnqueueBoxFilter(d_ay, d_may, sw, sh, radius)) return false;
    if (!EnqueueBoxFilter(d_by, d_mby, sw, sh, radius)) return false;
    SetArg(k_guided_self_apply, 0, guide_s);
    SetArg(k_guided_self_apply, 1, d_may);
    SetArg(k_guided_self_apply, 2, d_mby);
    SetArg(k_guided_self_apply, 3, q_out_s);
    SetArg(k_guided_self_apply, 4, nsi);
    return Run1D(k_guided_self_apply, ns);
  }
};

GpuAccelerator::GpuAccelerator() {
  impl_ = new Impl();
  if (!IsCpuBackendForced()) {
    impl_->Init();
  }
}

GpuAccelerator::~GpuAccelerator() = default;

GpuAccelerator& GpuAccelerator::Instance() {
  static GpuAccelerator* inst = new GpuAccelerator();
  return *inst;
}

bool GpuAccelerator::IsAvailable() const {
  if (IsCpuBackendForced()) return false;
  return impl_ && impl_->ready;
}

std::string GpuAccelerator::DeviceName() const {
  return IsAvailable() ? impl_->device_name : "";
}

std::string GpuAccelerator::BackendLabel() const {
  return IsAvailable() ? ("OpenCL (" + impl_->device_name + ")") : "CPU";
}

bool GpuAccelerator::RunMicroIsp(const cv::Mat& src_bgr,
                                 const GpuIspParams& params,
                                 const cv::Mat* lsc_gain_32fc3,
                                 cv::Mat& out_bgr) {
  if (!IsAvailable() || src_bgr.empty() || src_bgr.type() != CV_8UC3) return false;
  if (params.virtual_stain_mode == 1 || params.enable_focus_peaking != 0) return false;

  const cv::Mat contig = src_bgr.isContinuous() ? src_bgr : src_bgr.clone();
  const int w = contig.cols;
  const int h = contig.rows;
  if (w < 16 || h < 16) return false;

  std::lock_guard<std::mutex> lk(impl_->mtx);
  if (!impl_->EnsureIspPool(w, h)) return false;
  const int sw = impl_->pool_sw;
  const int sh = impl_->pool_sh;
  const size_t n = static_cast<size_t>(w) * static_cast<size_t>(h);
  const size_t ns = static_cast<size_t>(sw) * static_cast<size_t>(sh);

  int gw = 0, gh = 0;
  if (params.enable_lsc && params.has_lsc_grid && lsc_gain_32fc3 && !lsc_gain_32fc3->empty()) {
    gw = lsc_gain_32fc3->cols;
    gh = lsc_gain_32fc3->rows;
    if (impl_->lsc_w != gw || impl_->lsc_h != gh || !impl_->d_lsc) {
      impl_->FreeBuf(impl_->d_lsc);
      cl_int err = CL_SUCCESS;
      impl_->d_lsc = impl_->cl.CreateBuffer(impl_->ctx, CL_MEM_READ_ONLY,
                                            static_cast<size_t>(gw * gh) * 16, nullptr, &err);
      if (!impl_->d_lsc || err != CL_SUCCESS) return false;
      impl_->lsc_w = gw;
      impl_->lsc_h = gh;
    }
    std::vector<float> lsc_f4(static_cast<size_t>(gw * gh) * 4, 1.0f);
    for (int y = 0; y < gh; ++y) {
      const auto* row = lsc_gain_32fc3->ptr<cv::Vec3f>(y);
      for (int x = 0; x < gw; ++x) {
        const size_t o = static_cast<size_t>(y * gw + x) * 4;
        lsc_f4[o] = row[x][0];
        lsc_f4[o + 1] = row[x][1];
        lsc_f4[o + 2] = row[x][2];
      }
    }
    if (impl_->cl.EnqueueWriteBuffer(impl_->queue, impl_->d_lsc, CL_FALSE, 0,
                                     lsc_f4.size() * sizeof(float), lsc_f4.data(), 0, nullptr,
                                     nullptr) != CL_SUCCESS) {
      return false;
    }
  } else if (!impl_->d_lsc) {
    cl_int err = CL_SUCCESS;
    impl_->d_lsc = impl_->cl.CreateBuffer(impl_->ctx, CL_MEM_READ_ONLY, 16, nullptr, &err);
    impl_->lsc_w = 1;
    impl_->lsc_h = 1;
  }

  if (params.has_gtm_lut) {
    if (impl_->cl.EnqueueWriteBuffer(impl_->queue, impl_->d_gtm_lut, CL_FALSE, 0,
                                     params.gtm_lut.size() * sizeof(float), params.gtm_lut.data(),
                                     0, nullptr, nullptr) != CL_SUCCESS) {
      return false;
    }
  }

  if (impl_->cl.EnqueueWriteBuffer(impl_->queue, impl_->d_in_bgr, CL_FALSE, 0, n * 3, contig.data,
                                   0, nullptr, nullptr) != CL_SUCCESS) {
    return false;
  }

  // Pass 0: Linearize (+ optional fused stabilizer affine warp) -> d_lin0.
  impl_->SetArg(impl_->k_linearize_warp, 0, impl_->d_in_bgr);
  impl_->SetArg(impl_->k_linearize_warp, 1, impl_->d_lin0);
  impl_->SetArg(impl_->k_linearize_warp, 2, w);
  impl_->SetArg(impl_->k_linearize_warp, 3, h);
  impl_->SetArg(impl_->k_linearize_warp, 4, params.enable_warp);
  impl_->SetArg(impl_->k_linearize_warp, 5, params.inv_m00);
  impl_->SetArg(impl_->k_linearize_warp, 6, params.inv_m01);
  impl_->SetArg(impl_->k_linearize_warp, 7, params.inv_m02);
  impl_->SetArg(impl_->k_linearize_warp, 8, params.inv_m10);
  impl_->SetArg(impl_->k_linearize_warp, 9, params.inv_m11);
  impl_->SetArg(impl_->k_linearize_warp, 10, params.inv_m12);
  if (!impl_->Run2D(impl_->k_linearize_warp, w, h)) return false;

  // Pass 1: Fused Stage 1 (DPC) + Stage 2 (LSC) -> d_lin1.
  impl_->SetArg(impl_->k_dpc_lsc, 0, impl_->d_lin0);
  impl_->SetArg(impl_->k_dpc_lsc, 1, impl_->d_lsc);
  impl_->SetArg(impl_->k_dpc_lsc, 2, impl_->d_lin1);
  impl_->SetArg(impl_->k_dpc_lsc, 3, w);
  impl_->SetArg(impl_->k_dpc_lsc, 4, h);
  impl_->SetArg(impl_->k_dpc_lsc, 5, params.enable_dpc);
  impl_->SetArg(impl_->k_dpc_lsc, 6, std::max(0.01f, params.dpc_threshold));
  impl_->SetArg(impl_->k_dpc_lsc, 7, params.enable_lsc);
  impl_->SetArg(impl_->k_dpc_lsc, 8, std::clamp(params.lsc_strength, 0.0f, 1.0f));
  impl_->SetArg(impl_->k_dpc_lsc, 9, gw);
  impl_->SetArg(impl_->k_dpc_lsc, 10, gh);
  if (!impl_->Run2D(impl_->k_dpc_lsc, w, h)) return false;

  // Pass 2: Stage 3 CAC prep.
  const float b_sc = params.enable_cac ? std::clamp(params.cac_b_scale, 0.990f, 1.010f) : 1.0f;
  const float r_sc = params.enable_cac ? std::clamp(params.cac_r_scale, 0.990f, 1.010f) : 1.0f;
  const float cac_str =
      params.enable_cac ? std::clamp(params.cac_fringe_strength, 0.0f, 1.0f) : 0.0f;

  cl_mem lin_for_wb = impl_->d_lin1;
  if (params.enable_cac && (std::abs(b_sc - 1.0f) >= 0.0005f || std::abs(r_sc - 1.0f) >= 0.0005f ||
                            cac_str > 1e-3f)) {
    impl_->SetArg(impl_->k_cac_radial_prep, 0, impl_->d_lin1);
    impl_->SetArg(impl_->k_cac_radial_prep, 1, impl_->d_lin2);
    impl_->SetArg(impl_->k_cac_radial_prep, 2, impl_->d_dbdr);
    impl_->SetArg(impl_->k_cac_radial_prep, 3, w);
    impl_->SetArg(impl_->k_cac_radial_prep, 4, h);
    impl_->SetArg(impl_->k_cac_radial_prep, 5, b_sc);
    impl_->SetArg(impl_->k_cac_radial_prep, 6, r_sc);
    if (!impl_->Run2D(impl_->k_cac_radial_prep, w, h)) return false;
    lin_for_wb = impl_->d_lin2;

    if (cac_str > 1e-3f) {
      impl_->SetArg(impl_->k_cac_g_half, 0, impl_->d_lin2);
      impl_->SetArg(impl_->k_cac_g_half, 1, impl_->d_g_half);
      impl_->SetArg(impl_->k_cac_g_half, 2, w);
      impl_->SetArg(impl_->k_cac_g_half, 3, h);
      impl_->SetArg(impl_->k_cac_g_half, 4, sw);
      impl_->SetArg(impl_->k_cac_g_half, 5, sh);
      if (!impl_->Run2D(impl_->k_cac_g_half, sw, sh)) return false;

      impl_->SetArg(impl_->k_sobel_l1, 0, impl_->d_g_half);
      impl_->SetArg(impl_->k_sobel_l1, 1, impl_->d_gmag_half);
      impl_->SetArg(impl_->k_sobel_l1, 2, sw);
      impl_->SetArg(impl_->k_sobel_l1, 3, sh);
      if (!impl_->Run2D(impl_->k_sobel_l1, sw, sh)) return false;
    }
  }

  // Pass 3: Axial CAC + Stage 4 Planck/Bradford 3x3 WB + Exposure + dng_gtm 1D LUT -> d_lin0.
  impl_->SetArg(impl_->k_cac_wb_gtm, 0, lin_for_wb);
  impl_->SetArg(impl_->k_cac_wb_gtm, 1, impl_->d_dbdr);
  impl_->SetArg(impl_->k_cac_wb_gtm, 2, impl_->d_gmag_half);
  impl_->SetArg(impl_->k_cac_wb_gtm, 3, impl_->d_gtm_lut);
  impl_->SetArg(impl_->k_cac_wb_gtm, 4, impl_->d_lin0);
  impl_->SetArg(impl_->k_cac_wb_gtm, 5, w);
  impl_->SetArg(impl_->k_cac_wb_gtm, 6, h);
  impl_->SetArg(impl_->k_cac_wb_gtm, 7, sw);
  impl_->SetArg(impl_->k_cac_wb_gtm, 8, sh);
  impl_->SetArg(impl_->k_cac_wb_gtm, 9, cac_str);
  impl_->SetArg(impl_->k_cac_wb_gtm, 10, params.wb_m[0]);
  impl_->SetArg(impl_->k_cac_wb_gtm, 11, params.wb_m[1]);
  impl_->SetArg(impl_->k_cac_wb_gtm, 12, params.wb_m[2]);
  impl_->SetArg(impl_->k_cac_wb_gtm, 13, params.wb_m[3]);
  impl_->SetArg(impl_->k_cac_wb_gtm, 14, params.wb_m[4]);
  impl_->SetArg(impl_->k_cac_wb_gtm, 15, params.wb_m[5]);
  impl_->SetArg(impl_->k_cac_wb_gtm, 16, params.wb_m[6]);
  impl_->SetArg(impl_->k_cac_wb_gtm, 17, params.wb_m[7]);
  impl_->SetArg(impl_->k_cac_wb_gtm, 18, params.wb_m[8]);
  impl_->SetArg(impl_->k_cac_wb_gtm, 19, params.exp_gain);
  impl_->SetArg(impl_->k_cac_wb_gtm, 20, params.has_gtm_lut);
  if (!impl_->Run2D(impl_->k_cac_wb_gtm, w, h)) return false;

  // Pass 4: Stage 5 Local Tone (Shadows/Highlights + Clarity + Luma NR + Pseudo-Phase) -> d_lin1.
  cl_mem lin_for_color = impl_->d_lin0;
  if (params.enable_local_tone) {
    impl_->SetArg(impl_->k_downsample_lum_half, 0, impl_->d_lin0);
    impl_->SetArg(impl_->k_downsample_lum_half, 1, impl_->d_y_s);
    impl_->SetArg(impl_->k_downsample_lum_half, 2, impl_->d_yy_s);
    impl_->SetArg(impl_->k_downsample_lum_half, 3, w);
    impl_->SetArg(impl_->k_downsample_lum_half, 4, h);
    impl_->SetArg(impl_->k_downsample_lum_half, 5, sw);
    impl_->SetArg(impl_->k_downsample_lum_half, 6, sh);
    if (!impl_->Run2D(impl_->k_downsample_lum_half, sw, sh)) return false;

    const float nr_str = std::clamp(params.luma_denoise_strength, 0.0f, 1.0f);
    const float eps_fine = 0.0008f + 0.032f * nr_str * nr_str;
    if (!impl_->EnqueueSelfGuidedFilter(impl_->d_y_s, impl_->d_yy_s, impl_->d_lum_fine_s, sw, sh, 3,
                                        eps_fine)) {
      return false;
    }

    const int has_sh = (std::abs(params.shadows) > 1e-3f || std::abs(params.highlights) > 1e-3f) ? 1 : 0;
    const float clarity = std::clamp(params.clarity, -100.0f, 100.0f);
    const int has_base = (has_sh || std::abs(clarity) > 1e-3f) ? 1 : 0;
    if (has_base) {
      const int nsi = static_cast<int>(ns);
      impl_->SetArg(impl_->k_square_f, 0, impl_->d_lum_fine_s);
      impl_->SetArg(impl_->k_square_f, 1, impl_->d_yy_s);
      impl_->SetArg(impl_->k_square_f, 2, nsi);
      if (!impl_->Run1D(impl_->k_square_f, ns)) return false;
      if (!impl_->EnqueueSelfGuidedFilter(impl_->d_lum_fine_s, impl_->d_yy_s, impl_->d_lum_base_s,
                                          sw, sh, 12, 0.035f)) {
        return false;
      }
    }

    if (nr_str > 1e-3f || clarity > 1e-3f) {
      impl_->SetArg(impl_->k_mad_deadzone_lin, 0, impl_->d_lin0);
      impl_->SetArg(impl_->k_mad_deadzone_lin, 1, impl_->d_lum_fine_s);
      impl_->SetArg(impl_->k_mad_deadzone_lin, 2, impl_->d_deadzone);
      impl_->SetArg(impl_->k_mad_deadzone_lin, 3, w);
      impl_->SetArg(impl_->k_mad_deadzone_lin, 4, h);
      impl_->SetArg(impl_->k_mad_deadzone_lin, 5, sw);
      impl_->SetArg(impl_->k_mad_deadzone_lin, 6, sh);
      const size_t g_m = 256, l_m = 256;
      if (impl_->cl.EnqueueNDRangeKernel(impl_->queue, impl_->k_mad_deadzone_lin, 1, nullptr, &g_m,
                                         &l_m, 0, nullptr, nullptr) != CL_SUCCESS) {
        return false;
      }
    } else {
      const float def_dz = 0.006f;
      if (impl_->cl.EnqueueWriteBuffer(impl_->queue, impl_->d_deadzone, CL_FALSE, 0, sizeof(float),
                                       &def_dz, 0, nullptr, nullptr) != CL_SUCCESS) {
        return false;
      }
    }

    if (params.enable_pseudo_phase) {
      impl_->SetArg(impl_->k_sobel_relief, 0, impl_->d_lum_fine_s);
      impl_->SetArg(impl_->k_sobel_relief, 1, impl_->d_relief_s);
      impl_->SetArg(impl_->k_sobel_relief, 2, sw);
      impl_->SetArg(impl_->k_sobel_relief, 3, sh);
      if (!impl_->Run2D(impl_->k_sobel_relief, sw, sh)) return false;
    }

    const float amp_s = std::clamp(params.shadows, -100.0f, 100.0f) * 0.01f;
    const float amp_h = std::clamp(params.highlights, -100.0f, 100.0f) * 0.01f;

    impl_->SetArg(impl_->k_apply_local_tone, 0, impl_->d_lin0);
    impl_->SetArg(impl_->k_apply_local_tone, 1, impl_->d_lum_fine_s);
    impl_->SetArg(impl_->k_apply_local_tone, 2, impl_->d_lum_base_s);
    impl_->SetArg(impl_->k_apply_local_tone, 3, impl_->d_relief_s);
    impl_->SetArg(impl_->k_apply_local_tone, 4, impl_->d_deadzone);
    impl_->SetArg(impl_->k_apply_local_tone, 5, impl_->d_lin1);
    impl_->SetArg(impl_->k_apply_local_tone, 6, w);
    impl_->SetArg(impl_->k_apply_local_tone, 7, h);
    impl_->SetArg(impl_->k_apply_local_tone, 8, sw);
    impl_->SetArg(impl_->k_apply_local_tone, 9, sh);
    impl_->SetArg(impl_->k_apply_local_tone, 10, has_base);
    impl_->SetArg(impl_->k_apply_local_tone, 11, has_sh);
    impl_->SetArg(impl_->k_apply_local_tone, 12, amp_s);
    impl_->SetArg(impl_->k_apply_local_tone, 13, amp_h);
    impl_->SetArg(impl_->k_apply_local_tone, 14, clarity);
    impl_->SetArg(impl_->k_apply_local_tone, 15, nr_str);
    impl_->SetArg(impl_->k_apply_local_tone, 16, params.enable_pseudo_phase);
    if (!impl_->Run2D(impl_->k_apply_local_tone, w, h)) return false;
    lin_for_color = impl_->d_lin1;
  }

  // Pass 5: Stage 6 Joint Chroma NR + Linear BT.709 Vibrance/Saturation -> 8-bit sRGB BGR.
  const float c_nr = std::clamp(params.chroma_denoise_strength, 0.0f, 1.0f);
  const int use_chroma_nr = (c_nr > 1e-3f) ? 1 : 0;
  if (use_chroma_nr) {
    impl_->SetArg(impl_->k_downsample_chroma_half, 0, lin_for_color);
    impl_->SetArg(impl_->k_downsample_chroma_half, 1, impl_->d_y_s);
    impl_->SetArg(impl_->k_downsample_chroma_half, 2, impl_->d_yy_s);
    impl_->SetArg(impl_->k_downsample_chroma_half, 3, impl_->d_cr_s);
    impl_->SetArg(impl_->k_downsample_chroma_half, 4, impl_->d_ycr_s);
    impl_->SetArg(impl_->k_downsample_chroma_half, 5, impl_->d_cb_s);
    impl_->SetArg(impl_->k_downsample_chroma_half, 6, impl_->d_ycb_s);
    impl_->SetArg(impl_->k_downsample_chroma_half, 7, w);
    impl_->SetArg(impl_->k_downsample_chroma_half, 8, h);
    impl_->SetArg(impl_->k_downsample_chroma_half, 9, sw);
    impl_->SetArg(impl_->k_downsample_chroma_half, 10, sh);
    if (!impl_->Run2D(impl_->k_downsample_chroma_half, sw, sh)) return false;

    if (!impl_->EnqueueBoxFilter(impl_->d_y_s, impl_->d_mi, sw, sh, 3)) return false;
    if (!impl_->EnqueueBoxFilter(impl_->d_yy_s, impl_->d_mii, sw, sh, 3)) return false;
    if (!impl_->EnqueueBoxFilter(impl_->d_cr_s, impl_->d_mcr, sw, sh, 3)) return false;
    if (!impl_->EnqueueBoxFilter(impl_->d_ycr_s, impl_->d_micr, sw, sh, 3)) return false;
    if (!impl_->EnqueueBoxFilter(impl_->d_cb_s, impl_->d_mcb, sw, sh, 3)) return false;
    if (!impl_->EnqueueBoxFilter(impl_->d_ycb_s, impl_->d_micb, sw, sh, 3)) return false;

    const int nsi = static_cast<int>(ns);
    const float eps_c = 0.003f + 0.024f * c_nr;
    impl_->SetArg(impl_->k_guided_chroma_ab, 0, impl_->d_mi);
    impl_->SetArg(impl_->k_guided_chroma_ab, 1, impl_->d_mii);
    impl_->SetArg(impl_->k_guided_chroma_ab, 2, impl_->d_mcr);
    impl_->SetArg(impl_->k_guided_chroma_ab, 3, impl_->d_micr);
    impl_->SetArg(impl_->k_guided_chroma_ab, 4, impl_->d_mcb);
    impl_->SetArg(impl_->k_guided_chroma_ab, 5, impl_->d_micb);
    impl_->SetArg(impl_->k_guided_chroma_ab, 6, impl_->d_acr);
    impl_->SetArg(impl_->k_guided_chroma_ab, 7, impl_->d_bcr);
    impl_->SetArg(impl_->k_guided_chroma_ab, 8, impl_->d_acb);
    impl_->SetArg(impl_->k_guided_chroma_ab, 9, impl_->d_bcb);
    impl_->SetArg(impl_->k_guided_chroma_ab, 10, nsi);
    impl_->SetArg(impl_->k_guided_chroma_ab, 11, eps_c);
    if (!impl_->Run1D(impl_->k_guided_chroma_ab, ns)) return false;

    if (!impl_->EnqueueBoxFilter(impl_->d_acr, impl_->d_macr, sw, sh, 3)) return false;
    if (!impl_->EnqueueBoxFilter(impl_->d_bcr, impl_->d_mbcr, sw, sh, 3)) return false;
    if (!impl_->EnqueueBoxFilter(impl_->d_acb, impl_->d_macb, sw, sh, 3)) return false;
    if (!impl_->EnqueueBoxFilter(impl_->d_bcb, impl_->d_mbcb, sw, sh, 3)) return false;

    impl_->SetArg(impl_->k_guided_chroma_apply, 0, impl_->d_y_s);
    impl_->SetArg(impl_->k_guided_chroma_apply, 1, impl_->d_macr);
    impl_->SetArg(impl_->k_guided_chroma_apply, 2, impl_->d_mbcr);
    impl_->SetArg(impl_->k_guided_chroma_apply, 3, impl_->d_macb);
    impl_->SetArg(impl_->k_guided_chroma_apply, 4, impl_->d_mbcb);
    impl_->SetArg(impl_->k_guided_chroma_apply, 5, impl_->d_q_dr_s);
    impl_->SetArg(impl_->k_guided_chroma_apply, 6, impl_->d_q_db_s);
    impl_->SetArg(impl_->k_guided_chroma_apply, 7, nsi);
    if (!impl_->Run1D(impl_->k_guided_chroma_apply, ns)) return false;
  }

  const float floor_lin = std::clamp(params.darkfield_black_floor, 0.002f, 0.20f) * 0.35f;
  const float vib = std::clamp(params.vibrance, -100.0f, 100.0f);
  const float sat = std::clamp(params.saturation, -100.0f, 100.0f);
  const int do_color = (std::abs(vib) > 1e-3f || std::abs(sat) > 1e-3f) ? 1 : 0;

  impl_->SetArg(impl_->k_color_output_bgr, 0, lin_for_color);
  impl_->SetArg(impl_->k_color_output_bgr, 1, impl_->d_q_dr_s);
  impl_->SetArg(impl_->k_color_output_bgr, 2, impl_->d_q_db_s);
  impl_->SetArg(impl_->k_color_output_bgr, 3, impl_->d_out_bgr);
  impl_->SetArg(impl_->k_color_output_bgr, 4, w);
  impl_->SetArg(impl_->k_color_output_bgr, 5, h);
  impl_->SetArg(impl_->k_color_output_bgr, 6, sw);
  impl_->SetArg(impl_->k_color_output_bgr, 7, sh);
  impl_->SetArg(impl_->k_color_output_bgr, 8, use_chroma_nr);
  impl_->SetArg(impl_->k_color_output_bgr, 9, c_nr);
  impl_->SetArg(impl_->k_color_output_bgr, 10, params.enable_darkfield_black_floor);
  impl_->SetArg(impl_->k_color_output_bgr, 11, floor_lin);
  impl_->SetArg(impl_->k_color_output_bgr, 12, do_color);
  impl_->SetArg(impl_->k_color_output_bgr, 13, vib);
  impl_->SetArg(impl_->k_color_output_bgr, 14, sat);
  impl_->SetArg(impl_->k_color_output_bgr, 15, params.virtual_stain_mode);
  impl_->SetArg(impl_->k_color_output_bgr, 16, params.frame_is_darkfield);
  if (!impl_->Run2D(impl_->k_color_output_bgr, w, h)) return false;

  out_bgr.create(h, w, CV_8UC3);
  if (impl_->cl.EnqueueReadBuffer(impl_->queue, impl_->d_out_bgr, CL_TRUE, 0, n * 3, out_bgr.data,
                                  0, nullptr, nullptr) != CL_SUCCESS) {
    return false;
  }
  return true;
}

bool GpuAccelerator::WarpAffineBgr(const cv::Mat& src_bgr,
                                   const cv::Mat& warp_2x3,
                                   cv::Mat& out_bgr,
                                   bool inverse_map,
                                   bool border_reflect) {
  if (!IsAvailable() || src_bgr.empty() || src_bgr.type() != CV_8UC3 || warp_2x3.rows != 2 ||
      warp_2x3.cols != 3) {
    return false;
  }
  cv::Mat m64;
  warp_2x3.convertTo(m64, CV_64F);
  double a = m64.at<double>(0, 0), b = m64.at<double>(0, 1), tx = m64.at<double>(0, 2);
  double c = m64.at<double>(1, 0), d = m64.at<double>(1, 1), ty = m64.at<double>(1, 2);

  float im00, im01, im02, im10, im11, im12;
  if (inverse_map) {
    im00 = static_cast<float>(a);
    im01 = static_cast<float>(b);
    im02 = static_cast<float>(tx);
    im10 = static_cast<float>(c);
    im11 = static_cast<float>(d);
    im12 = static_cast<float>(ty);
  } else {
    const double det = a * d - b * c;
    if (std::abs(det) < 1e-12) return false;
    const double inv_det = 1.0 / det;
    im00 = static_cast<float>(d * inv_det);
    im01 = static_cast<float>(-b * inv_det);
    im10 = static_cast<float>(-c * inv_det);
    im11 = static_cast<float>(a * inv_det);
    im02 = static_cast<float>(-(im00 * tx + im01 * ty));
    im12 = static_cast<float>(-(im10 * tx + im11 * ty));
  }

  const cv::Mat contig = src_bgr.isContinuous() ? src_bgr : src_bgr.clone();
  const int w = contig.cols, h = contig.rows;
  const size_t n = static_cast<size_t>(w) * static_cast<size_t>(h);

  std::lock_guard<std::mutex> lk(impl_->mtx);
  if (!impl_->EnsureIspPool(w, h)) return false;

  if (impl_->cl.EnqueueWriteBuffer(impl_->queue, impl_->d_in_bgr, CL_FALSE, 0, n * 3, contig.data,
                                   0, nullptr, nullptr) != CL_SUCCESS) {
    return false;
  }
  impl_->SetArg(impl_->k_warp_affine_bgr, 0, impl_->d_in_bgr);
  impl_->SetArg(impl_->k_warp_affine_bgr, 1, impl_->d_out_bgr);
  impl_->SetArg(impl_->k_warp_affine_bgr, 2, w);
  impl_->SetArg(impl_->k_warp_affine_bgr, 3, h);
  impl_->SetArg(impl_->k_warp_affine_bgr, 4, im00);
  impl_->SetArg(impl_->k_warp_affine_bgr, 5, im01);
  impl_->SetArg(impl_->k_warp_affine_bgr, 6, im02);
  impl_->SetArg(impl_->k_warp_affine_bgr, 7, im10);
  impl_->SetArg(impl_->k_warp_affine_bgr, 8, im11);
  impl_->SetArg(impl_->k_warp_affine_bgr, 9, im12);
  impl_->SetArg(impl_->k_warp_affine_bgr, 10, border_reflect ? 1 : 0);
  if (!impl_->Run2D(impl_->k_warp_affine_bgr, w, h)) return false;

  out_bgr.create(h, w, CV_8UC3);
  return impl_->cl.EnqueueReadBuffer(impl_->queue, impl_->d_out_bgr, CL_TRUE, 0, n * 3,
                                     out_bgr.data, 0, nullptr, nullptr) == CL_SUCCESS;
}

bool GpuAccelerator::ComputeFocusEnergy(const cv::Mat& bgr,
                                        const cv::Vec3f& pca_w,
                                        cv::Mat& out_energy_32f) {
  if (!IsAvailable() || bgr.empty() || bgr.type() != CV_8UC3) return false;
  const cv::Mat contig = bgr.isContinuous() ? bgr : bgr.clone();
  const int w = contig.cols, h = contig.rows;
  const size_t n = static_cast<size_t>(w) * static_cast<size_t>(h);

  std::lock_guard<std::mutex> lk(impl_->mtx);
  if (!impl_->EnsureFocusPool(w, h)) return false;

  if (impl_->cl.EnqueueWriteBuffer(impl_->queue, impl_->d_f_bgr, CL_FALSE, 0, n * 3, contig.data, 0,
                                   nullptr, nullptr) != CL_SUCCESS) {
    return false;
  }
  impl_->SetArg(impl_->k_focus_pca_gray, 0, impl_->d_f_bgr);
  impl_->SetArg(impl_->k_focus_pca_gray, 1, impl_->d_f_gray);
  impl_->SetArg(impl_->k_focus_pca_gray, 2, w);
  impl_->SetArg(impl_->k_focus_pca_gray, 3, h);
  impl_->SetArg(impl_->k_focus_pca_gray, 4, pca_w[0]);
  impl_->SetArg(impl_->k_focus_pca_gray, 5, pca_w[1]);
  impl_->SetArg(impl_->k_focus_pca_gray, 6, pca_w[2]);
  if (!impl_->Run1D(impl_->k_focus_pca_gray, n)) return false;

  impl_->SetArg(impl_->k_focus_energy_raw, 0, impl_->d_f_gray);
  impl_->SetArg(impl_->k_focus_energy_raw, 1, impl_->d_f_tmp0);
  impl_->SetArg(impl_->k_focus_energy_raw, 2, w);
  impl_->SetArg(impl_->k_focus_energy_raw, 3, h);
  if (!impl_->Run2D(impl_->k_focus_energy_raw, w, h)) return false;

  impl_->SetArg(impl_->k_gauss5_h, 0, impl_->d_f_tmp0);
  impl_->SetArg(impl_->k_gauss5_h, 1, impl_->d_f_tmp1);
  impl_->SetArg(impl_->k_gauss5_h, 2, w);
  impl_->SetArg(impl_->k_gauss5_h, 3, h);
  if (!impl_->Run2D(impl_->k_gauss5_h, w, h)) return false;

  impl_->SetArg(impl_->k_gauss5_v, 0, impl_->d_f_tmp1);
  impl_->SetArg(impl_->k_gauss5_v, 1, impl_->d_f_tmp0);
  impl_->SetArg(impl_->k_gauss5_v, 2, w);
  impl_->SetArg(impl_->k_gauss5_v, 3, h);
  if (!impl_->Run2D(impl_->k_gauss5_v, w, h)) return false;

  out_energy_32f.create(h, w, CV_32F);
  return impl_->cl.EnqueueReadBuffer(impl_->queue, impl_->d_f_tmp0, CL_TRUE, 0, n * sizeof(float),
                                     out_energy_32f.data, 0, nullptr, nullptr) == CL_SUCCESS;
}

bool GpuAccelerator::FuseFocusDMap(const std::vector<cv::Mat>& aligned,
                                   const std::vector<cv::Mat>& energies,
                                   const std::vector<cv::Mat>& lock_masks,
                                   const cv::Mat& z_cont_32f,
                                   int anchor_local,
                                   float sigma_z,
                                   cv::Mat& out_fused_bgr) {
  if (!IsAvailable() || aligned.empty() || aligned.size() != energies.size()) return false;
  const int w = aligned[0].cols, h = aligned[0].rows;
  const size_t n = static_cast<size_t>(w) * static_cast<size_t>(h);
  const int ni = static_cast<int>(n);
  const cv::Mat zc = z_cont_32f.isContinuous() ? z_cont_32f : z_cont_32f.clone();

  std::lock_guard<std::mutex> lk(impl_->mtx);
  if (!impl_->EnsureFocusPool(w, h)) return false;

  std::vector<float> zeros(n * 4, 0.0f);
  if (impl_->cl.EnqueueWriteBuffer(impl_->queue, impl_->d_f_accum, CL_FALSE, 0,
                                   zeros.size() * sizeof(float), zeros.data(), 0, nullptr,
                                   nullptr) != CL_SUCCESS) {
    return false;
  }
  if (impl_->cl.EnqueueWriteBuffer(impl_->queue, impl_->d_f_zcont, CL_FALSE, 0, n * sizeof(float),
                                   zc.data, 0, nullptr, nullptr) != CL_SUCCESS) {
    return false;
  }

  const float inv_2s2 = 0.5f / (sigma_z * sigma_z);
  for (size_t i = 0; i < aligned.size(); ++i) {
    const cv::Mat f = aligned[i].isContinuous() ? aligned[i] : aligned[i].clone();
    const cv::Mat e = energies[i].isContinuous() ? energies[i] : energies[i].clone();
    if (impl_->cl.EnqueueWriteBuffer(impl_->queue, impl_->d_f_bgr, CL_FALSE, 0, n * 3, f.data, 0,
                                     nullptr, nullptr) != CL_SUCCESS) {
      return false;
    }
    if (impl_->cl.EnqueueWriteBuffer(impl_->queue, impl_->d_f_tmp0, CL_FALSE, 0, n * sizeof(float),
                                     e.data, 0, nullptr, nullptr) != CL_SUCCESS) {
      return false;
    }
    const int is_anchor = (static_cast<int>(i) == anchor_local) ? 1 : 0;
    int has_lock = 0;
    if (!is_anchor && i < lock_masks.size() && !lock_masks[i].empty()) {
      const cv::Mat lm = lock_masks[i].isContinuous() ? lock_masks[i] : lock_masks[i].clone();
      if (impl_->cl.EnqueueWriteBuffer(impl_->queue, impl_->d_f_mask, CL_FALSE, 0, n, lm.data, 0,
                                       nullptr, nullptr) != CL_SUCCESS) {
        return false;
      }
      has_lock = 1;
    }
    impl_->SetArg(impl_->k_focus_dmap_accum, 0, impl_->d_f_bgr);
    impl_->SetArg(impl_->k_focus_dmap_accum, 1, impl_->d_f_tmp0);
    impl_->SetArg(impl_->k_focus_dmap_accum, 2, impl_->d_f_mask);
    impl_->SetArg(impl_->k_focus_dmap_accum, 3, impl_->d_f_zcont);
    impl_->SetArg(impl_->k_focus_dmap_accum, 4, impl_->d_f_accum);
    impl_->SetArg(impl_->k_focus_dmap_accum, 5, ni);
    impl_->SetArg(impl_->k_focus_dmap_accum, 6, static_cast<float>(i));
    impl_->SetArg(impl_->k_focus_dmap_accum, 7, inv_2s2);
    impl_->SetArg(impl_->k_focus_dmap_accum, 8, is_anchor);
    impl_->SetArg(impl_->k_focus_dmap_accum, 9, has_lock);
    if (!impl_->Run1D(impl_->k_focus_dmap_accum, n)) return false;
  }

  impl_->SetArg(impl_->k_focus_dmap_finalize, 0, impl_->d_f_accum);
  impl_->SetArg(impl_->k_focus_dmap_finalize, 1, impl_->d_f_bgr);
  impl_->SetArg(impl_->k_focus_dmap_finalize, 2, ni);
  if (!impl_->Run1D(impl_->k_focus_dmap_finalize, n)) return false;

  out_fused_bgr.create(h, w, CV_8UC3);
  return impl_->cl.EnqueueReadBuffer(impl_->queue, impl_->d_f_bgr, CL_TRUE, 0, n * 3,
                                     out_fused_bgr.data, 0, nullptr, nullptr) == CL_SUCCESS;
}

bool GpuAccelerator::ComputeFocusPMaxWeights(const std::vector<cv::Mat>& energies,
                                             const std::vector<cv::Mat>& lock_masks,
                                             int anchor_local,
                                             std::vector<cv::Mat>& out_weights) {
  if (!IsAvailable() || energies.empty()) return false;
  const int w = energies[0].cols, h = energies[0].rows;
  const size_t n = static_cast<size_t>(w) * static_cast<size_t>(h);
  const int ni = static_cast<int>(n);

  std::lock_guard<std::mutex> lk(impl_->mtx);
  if (!impl_->EnsureFocusPool(w, h)) return false;

  const size_t m = energies.size();
  std::vector<cl_mem> d_weights(m, nullptr);
  cl_int err = CL_SUCCESS;
  auto cleanup = [&]() {
    for (cl_mem& b : d_weights) impl_->FreeBuf(b);
  };

  for (size_t i = 0; i < m; ++i) {
    d_weights[i] = impl_->cl.CreateBuffer(impl_->ctx, CL_MEM_READ_WRITE, n * sizeof(float), nullptr,
                                          &err);
    if (!d_weights[i] || err != CL_SUCCESS) {
      cleanup();
      return false;
    }
    const cv::Mat e = energies[i].isContinuous() ? energies[i] : energies[i].clone();
    if (impl_->cl.EnqueueWriteBuffer(impl_->queue, impl_->d_f_tmp0, CL_FALSE, 0, n * sizeof(float),
                                     e.data, 0, nullptr, nullptr) != CL_SUCCESS) {
      cleanup();
      return false;
    }
    const int is_anchor = (static_cast<int>(i) == anchor_local) ? 1 : 0;
    int has_lock = 0;
    if (!is_anchor && i < lock_masks.size() && !lock_masks[i].empty()) {
      const cv::Mat lm = lock_masks[i].isContinuous() ? lock_masks[i] : lock_masks[i].clone();
      if (impl_->cl.EnqueueWriteBuffer(impl_->queue, impl_->d_f_mask, CL_FALSE, 0, n, lm.data, 0,
                                       nullptr, nullptr) != CL_SUCCESS) {
        return false;
      }
      has_lock = 1;
    }
    impl_->SetArg(impl_->k_focus_pmax_w8, 0, impl_->d_f_tmp0);
    impl_->SetArg(impl_->k_focus_pmax_w8, 1, impl_->d_f_mask);
    impl_->SetArg(impl_->k_focus_pmax_w8, 2, d_weights[i]);
    impl_->SetArg(impl_->k_focus_pmax_w8, 3, impl_->d_f_wsum);
    impl_->SetArg(impl_->k_focus_pmax_w8, 4, ni);
    impl_->SetArg(impl_->k_focus_pmax_w8, 5, is_anchor);
    impl_->SetArg(impl_->k_focus_pmax_w8, 6, has_lock);
    impl_->SetArg(impl_->k_focus_pmax_w8, 7, i == 0 ? 1 : 0);
    if (!impl_->Run1D(impl_->k_focus_pmax_w8, n)) {
      cleanup();
      return false;
    }
  }

  out_weights.resize(m);
  for (size_t i = 0; i < m; ++i) {
    impl_->SetArg(impl_->k_focus_pmax_norm, 0, d_weights[i]);
    impl_->SetArg(impl_->k_focus_pmax_norm, 1, impl_->d_f_wsum);
    impl_->SetArg(impl_->k_focus_pmax_norm, 2, ni);
    if (!impl_->Run1D(impl_->k_focus_pmax_norm, n)) {
      cleanup();
      return false;
    }
    out_weights[i].create(h, w, CV_32F);
    if (impl_->cl.EnqueueReadBuffer(impl_->queue, d_weights[i], CL_TRUE, 0, n * sizeof(float),
                                    out_weights[i].data, 0, nullptr, nullptr) != CL_SUCCESS) {
      cleanup();
      return false;
    }
  }
  cleanup();
  return true;
}

}  // namespace openscopy
