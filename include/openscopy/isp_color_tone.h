#pragma once

#include <algorithm>
#include <array>
#include <cmath>

#include <opencv2/core.hpp>

namespace openscopy {

constexpr int kGtmLutSize = 1024;

// Row-major 3x3 matrix in RGB channel order: [R', G', B']^T = m * [R, G, B]^T.
struct WbMatrix3x3 {
  std::array<float, 9> m = {1.0f, 0.0f, 0.0f,
                            0.0f, 1.0f, 0.0f,
                            0.0f, 0.0f, 1.0f};
  bool is_identity = true;
};

struct GtmSceneStats {
  double p98 = 0.5;
  double mean = 0.25;
  double p95_pre = 0.5;
  double shadow10 = 0.0;
  double stdev = 0.15;
};

struct GtmLut1D {
  std::array<float, kGtmLutSize + 1> table{};
  bool is_identity = true;

  float Evaluate(float y) const {
    if (y <= 0.0f) return 0.0f;
    if (is_identity) return y;
    if (y >= 1.0f) return table[kGtmLutSize] + (y - 1.0f);
    const float pos = y * static_cast<float>(kGtmLutSize);
    const int idx = std::min(static_cast<int>(pos), kGtmLutSize - 1);
    const float frac = pos - static_cast<float>(idx);
    return table[idx] + frac * (table[idx + 1] - table[idx]);
  }
};

// Combines luminance-normalized AWB gains with Planckian/Bradford chromatic adaptation.
WbMatrix3x3 ComputePlanckBradfordWbMatrix(
    float wb_temperature,
    float wb_tint,
    const cv::Vec3d& awb_bgr_gains = {1.0, 1.0, 1.0});

// Estimates pre-ACR3 scene statistics from a linear BGR frame for content-adaptive dng_gtm.
GtmSceneStats ComputeGtmSceneStatsFromLinearBgr(const cv::Mat& lin_bgr, float exp_gain = 1.0f);

// Bakes output-referred dng_gtm curve (Blacks -> Contrast -> Whites) into a 1D LUT.
GtmLut1D BuildOutputReferredGtmLut(float contrast,
                                   float whites,
                                   float blacks,
                                   const GtmSceneStats& stats);

// Strictly monotonic perceptual-sqrt base tone remapping for Shadows & Highlights in [-1, +1].
inline float RemapPerceptualBase(float p_base, float s_norm, float h_norm) {
  const float pb = std::clamp(p_base, 0.0f, 1.0f);
  const float om = 1.0f - pb;
  const float ws = pb * om * om * om;
  const float delta_s = ((s_norm >= 0.0f) ? (1.35f * s_norm) : (0.78f * s_norm)) * ws;

  const float p3 = pb * pb * pb;
  float delta_h = 0.0f;
  if (h_norm >= 0.0f) {
    delta_h = 0.85f * h_norm * p3 * om;
  } else {
    delta_h = h_norm * (0.85f * p3 * om + 0.16f * p3 * pb);
  }

  float headroom = 0.0f;
  if (p_base > 1.0f) {
    const float h_comp = (h_norm < 0.0f) ? (1.0f + 0.65f * h_norm) : 1.0f;
    headroom = (p_base - 1.0f) * h_comp;
  }
  return std::max(0.0f, pb + delta_s + delta_h + headroom);
}

// Desaturates toward target luma when proportional scaling pushes a channel past 1.0.
inline void GamutSoftClipRgb(float target_luma, float& r, float& g, float& b) {
  const float max_ch = std::max({r, g, b});
  if (max_ch > 1.0f && target_luma < 1.0f) {
    const float denom = max_ch - target_luma;
    if (denom > 1e-6f) {
      const float t = std::clamp((max_ch - 1.0f) / denom, 0.0f, 1.0f);
      r += t * (target_luma - r);
      g += t * (target_luma - g);
      b += t * (target_luma - b);
    }
  }
}

// BT.709 luminance-preserving Vibrance + Saturation in linear RGB (saturation=-100 -> monochrome).
inline void ApplyLinearVibranceSaturationRgb(float vibrance,
                                             float saturation,
                                             float& r,
                                             float& g,
                                             float& b) {
  const float y = 0.2126f * r + 0.7152f * g + 0.0722f * b;
  const float mx = std::max({r, g, b});
  const float mn = std::min({r, g, b});
  const float cur_sat = (mx > 1e-4f) ? std::clamp((mx - mn) / mx, 0.0f, 1.0f) : 0.0f;

  const float vib_scale = 1.0f + (vibrance * 0.01f) * (1.0f - cur_sat);
  const float sat_scale = std::max(0.0f, 1.0f + saturation * 0.01f);
  const float total = std::max(0.0f, sat_scale * vib_scale);

  r = std::max(0.0f, y + total * (r - y));
  g = std::max(0.0f, y + total * (g - y));
  b = std::max(0.0f, y + total * (b - y));
  if (total > 1.0f) {
    GamutSoftClipRgb(std::min(y, 1.0f), r, g, b);
  }
}

}  // namespace openscopy
