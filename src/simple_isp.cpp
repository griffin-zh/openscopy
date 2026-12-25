#include "openscopy/simple_isp.h"

#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <filesystem>
#include <iomanip>
#include <numeric>
#include <sstream>

#include <opencv2/imgcodecs.hpp>
#include <opencv2/imgproc.hpp>

#include "openscopy/frame_source.h"
#include "openscopy/gpu_accelerator.h"

namespace openscopy {

namespace {

namespace fs = std::filesystem;

constexpr int kLinToSrgbSize = 4096;

struct GammaLuts {
  std::array<float, 256> srgb_to_lin{};
  std::array<uint8_t, kLinToSrgbSize + 1> lin_to_srgb{};

  GammaLuts() {
    for (int i = 0; i < 256; ++i) {
      const double c = static_cast<double>(i) / 255.0;
      const double lin = (c <= 0.04045) ? (c / 12.92) : std::pow((c + 0.055) / 1.055, 2.4);
      srgb_to_lin[i] = static_cast<float>(lin);
    }
    for (int i = 0; i <= kLinToSrgbSize; ++i) {
      const double l = static_cast<double>(i) / static_cast<double>(kLinToSrgbSize);
      const double s =
          (l <= 0.0031308) ? (12.92 * l) : (1.055 * std::pow(l, 1.0 / 2.4) - 0.055);
      lin_to_srgb[i] = cv::saturate_cast<uint8_t>(s * 255.0);
    }
  }
};

const GammaLuts& GetGammaLuts() {
  static const GammaLuts kLuts;
  return kLuts;
}

cv::Mat SrgbToLinearRgb32F(const cv::Mat& bgr_u8) {
  const auto& lut = GetGammaLuts().srgb_to_lin;
  cv::Mat lin(bgr_u8.size(), CV_32FC3);
  cv::parallel_for_(cv::Range(0, bgr_u8.rows), [&](const cv::Range& range) {
    for (int y = range.start; y < range.end; ++y) {
      const auto* src = bgr_u8.ptr<cv::Vec3b>(y);
      auto* dst = lin.ptr<cv::Vec3f>(y);
      for (int x = 0; x < bgr_u8.cols; ++x) {
        dst[x][0] = lut[src[x][0]];
        dst[x][1] = lut[src[x][1]];
        dst[x][2] = lut[src[x][2]];
      }
    }
  });
  return lin;
}

// Applies C1 highlight soft roll-off above 0.85 linear and maps to 8-bit sRGB via LUT.
cv::Mat LinearRgb32FToSrgb8U(const cv::Mat& lin_f32, bool soft_shoulder = true) {
  const auto& lut = GetGammaLuts().lin_to_srgb;
  cv::Mat out(lin_f32.size(), CV_8UC3);
  cv::parallel_for_(cv::Range(0, lin_f32.rows), [&](const cv::Range& range) {
    for (int y = range.start; y < range.end; ++y) {
      const auto* src = lin_f32.ptr<cv::Vec3f>(y);
      auto* dst = out.ptr<cv::Vec3b>(y);
      for (int x = 0; x < lin_f32.cols; ++x) {
        for (int c = 0; c < 3; ++c) {
          float v = std::max(0.0f, src[x][c]);
          if (soft_shoulder && v > 0.85f) {
            v = 0.85f + 0.15f * std::tanh((v - 0.85f) / 0.15f);
          }
          const int idx = std::clamp(static_cast<int>(v * kLinToSrgbSize + 0.5f), 0, kLinToSrgbSize);
          dst[x][c] = lut[idx];
        }
      }
    }
  });
  return out;
}

cv::Mat ToDisplayBgr(const cv::Mat& img, IspDomain domain) {
  if (img.empty()) return {};
  if (domain == IspDomain::kBgrDisplay && img.type() == CV_8UC3) return img.clone();
  if (domain == IspDomain::kLinearRgb && img.type() == CV_32FC3) {
    return LinearRgb32FToSrgb8U(img, true);
  }
  if (domain == IspDomain::kYCrCb && img.type() == CV_8UC3) {
    cv::Mat bgr;
    cv::cvtColor(img, bgr, cv::COLOR_YCrCb2BGR);
    return bgr;
  }
  cv::Mat out;
  img.convertTo(out, CV_8UC3);
  return out;
}

// Estimates a smooth 17x13 shading gain grid on downscaled linear RGB using morphological closing
// so dark specimens do not carve bright halos into the estimated illumination surface.
cv::Mat EstimateBlindLscGrid17x13(const cv::Mat& lin_rgb, bool* out_is_darkfield = nullptr) {
  cv::Mat small;
  const double s = std::min(1.0, 160.0 / static_cast<double>(std::max(lin_rgb.cols, lin_rgb.rows)));
  if (s < 1.0) {
    cv::resize(lin_rgb, small, cv::Size(), s, s, cv::INTER_AREA);
  } else {
    small = lin_rgb;
  }

  std::vector<float> lumas;
  lumas.reserve(static_cast<size_t>(small.rows * small.cols));
  for (int y = 0; y < small.rows; ++y) {
    const auto* row = small.ptr<cv::Vec3f>(y);
    for (int x = 0; x < small.cols; ++x) {
      lumas.push_back(0.0722f * row[x][0] + 0.7152f * row[x][1] + 0.2126f * row[x][2]);
    }
  }
  std::sort(lumas.begin(), lumas.end());
  const float med_luma = lumas.empty() ? 0.5f : lumas[lumas.size() / 2];
  const bool darkfield = (med_luma < 0.045f);
  if (out_is_darkfield) *out_is_darkfield = darkfield;
  if (darkfield) {
    return cv::Mat(13, 17, CV_32FC3, cv::Scalar(1.0f, 1.0f, 1.0f));
  }

  // Close small-scale dark specimens out of the background illumination estimate.
  cv::Mat closed, bg;
  const int morph_k = std::max(5, (std::min(small.cols, small.rows) / 14) | 1);
  cv::morphologyEx(small, closed, cv::MORPH_CLOSE,
                   cv::getStructuringElement(cv::MORPH_ELLIPSE, cv::Size(morph_k, morph_k)));
  const int blur_k = std::max(7, (std::min(small.cols, small.rows) / 6) | 1);
  cv::GaussianBlur(closed, bg, cv::Size(blur_k, blur_k), 0.0);

  // Target center-weighted reference brightness so corners lift toward clean center illumination.
  const cv::Rect center_roi(bg.cols / 4, bg.rows / 4, std::max(1, bg.cols / 2),
                            std::max(1, bg.rows / 2));
  const cv::Scalar ref_bgr = cv::mean(bg(center_roi));

  std::vector<cv::Mat> ch(3);
  cv::split(bg, ch);
  for (int c = 0; c < 3; ++c) {
    cv::Mat denom;
    cv::max(ch[c], 0.015f, denom);
    cv::divide(static_cast<float>(ref_bgr[c]), denom, ch[c]);
    // Linear-light gain range [0.55, 3.8] corresponds to ~[0.76, 1.83] in gamma-encoded sRGB.
    cv::min(ch[c], 3.80f, ch[c]);
    cv::max(ch[c], 0.55f, ch[c]);
  }
  cv::Mat gain_small, grid;
  cv::merge(ch, gain_small);
  cv::resize(gain_small, grid, cv::Size(17, 13), 0.0, 0.0, cv::INTER_AREA);
  return grid;
}

// Estimates optimal radial scale of a color channel relative to green on outer-ring high-contrast edges.
float EstimateLateralChannelScale(const cv::Mat& ch_f, const cv::Mat& g_f) {
  cv::Mat g_small, c_small;
  const double s = std::min(1.0, 320.0 / static_cast<double>(std::max(g_f.cols, g_f.rows)));
  if (s < 1.0) {
    cv::resize(g_f, g_small, cv::Size(), s, s, cv::INTER_AREA);
    cv::resize(ch_f, c_small, cv::Size(), s, s, cv::INTER_AREA);
  } else {
    g_small = g_f;
    c_small = ch_f;
  }

  cv::Mat gx, gy, gmag;
  cv::Sobel(g_small, gx, CV_32F, 1, 0, 3);
  cv::Sobel(g_small, gy, CV_32F, 0, 1, 3);
  cv::magnitude(gx, gy, gmag);

  // Focus on outer 45%-92% radial band where lateral chromatic aberration is strongest.
  const float cx = g_small.cols * 0.5f;
  const float cy = g_small.rows * 0.5f;
  const float r_max = std::hypot(cx, cy);
  cv::Mat mask = cv::Mat::zeros(g_small.size(), CV_8U);
  int edge_count = 0;
  for (int y = 4; y < g_small.rows - 4; ++y) {
    const float* mrow = gmag.ptr<float>(y);
    auto* outm = mask.ptr<uint8_t>(y);
    for (int x = 4; x < g_small.cols - 4; ++x) {
      const float r = std::hypot(x - cx, y - cy) / std::max(r_max, 1.0f);
      if (r >= 0.42f && r <= 0.92f && mrow[x] > 0.08f) {
        outm[x] = 255;
        ++edge_count;
      }
    }
  }
  if (edge_count < 40) return 1.0f;

  // Compute normalized channel gradients to compare edge alignment invariant to global white balance.
  const double mean_g = std::max(0.02, cv::mean(g_small, mask)[0]);
  const double mean_c = std::max(0.02, cv::mean(c_small, mask)[0]);
  const float ratio = static_cast<float>(mean_g / mean_c);

  auto score_scale = [&](float scale_val) -> double {
    cv::Mat warped;
    if (std::abs(scale_val - 1.0f) < 1e-5f) {
      warped = c_small;
    } else {
      const float tx = cx * (1.0f - scale_val);
      const float ty = cy * (1.0f - scale_val);
      cv::Mat m = (cv::Mat_<float>(2, 3) << scale_val, 0.0f, tx, 0.0f, scale_val, ty);
      cv::warpAffine(c_small, warped, m, c_small.size(), cv::INTER_LINEAR, cv::BORDER_REPLICATE);
    }
    cv::Mat cx_g, cy_g, dx, dy;
    cv::Sobel(warped, cx_g, CV_32F, 1, 0, 3);
    cv::Sobel(warped, cy_g, CV_32F, 0, 1, 3);
    cv::absdiff(cx_g * ratio, gx, dx);
    cv::absdiff(cy_g * ratio, gy, dy);
    return cv::mean(dx + dy, mask)[0];
  };

  const double base_err = score_scale(1.0f);
  double best_err = base_err;
  float best_scale = 1.0f;
  for (int k = -8; k <= 8; ++k) {
    if (k == 0) continue;
    const float cand = 1.0f + k * 0.001f;
    const double err = score_scale(cand);
    if (err < best_err) {
      best_err = err;
      best_scale = cand;
    }
  }
  // Require meaningful >= 3% gradient alignment improvement to avoid spurious scaling.
  if (best_err > base_err * 0.97) return 1.0f;
  return best_scale;
}

struct Frame3AProbe {
  bool is_darkfield = false;
  double ae_gain = 1.0;
  cv::Vec3d awb_gains = {1.0, 1.0, 1.0};
  double measured_luma = 0.0;
};

// Probes linear RGB exposure & white balance anchored on background (brightfield) or foreground (darkfield).
Frame3AProbe ProbeLinear3A(const cv::Mat& lin_rgb, double target_luma) {
  Frame3AProbe out;
  cv::Mat small;
  const double s = std::min(1.0, 200.0 / static_cast<double>(std::max(lin_rgb.cols, lin_rgb.rows)));
  if (s < 1.0) {
    cv::resize(lin_rgb, small, cv::Size(), s, s, cv::INTER_AREA);
  } else {
    small = lin_rgb;
  }

  std::vector<float> lumas;
  lumas.reserve(static_cast<size_t>(small.rows * small.cols));
  for (int y = 0; y < small.rows; ++y) {
    const auto* row = small.ptr<cv::Vec3f>(y);
    for (int x = 0; x < small.cols; ++x) {
      const float l = 0.0722f * row[x][0] + 0.7152f * row[x][1] + 0.2126f * row[x][2];
      lumas.push_back(l);
    }
  }
  if (lumas.size() < 64) return out;
  std::sort(lumas.begin(), lumas.end());

  const float p50 = lumas[lumas.size() / 2];
  const float p95 = lumas[static_cast<size_t>(0.95 * (lumas.size() - 1))];
  out.is_darkfield = (p50 < 0.045f);

  if (out.is_darkfield) {
    // Darkfield/polarized: never lift black background; only gently bring dim specimens into clear range.
    out.measured_luma = p95;
    if (p95 > 0.02f && p95 < 0.35f) {
      out.ae_gain = std::clamp(0.45 / static_cast<double>(p95), 1.0, 1.80);
    } else if (p95 > 0.90f) {
      out.ae_gain = std::clamp(0.85 / static_cast<double>(p95), 0.75, 1.0);
    }
    // Keep AWB conservative on darkfield/Rheinberg/polarized so intentional colored light is preserved.
    double sb = 0.0, sg = 0.0, sr = 0.0;
    int cnt = 0;
    const float lo = std::max(0.03f, p50 * 2.0f);
    for (int y = 0; y < small.rows; ++y) {
      const auto* row = small.ptr<cv::Vec3f>(y);
      for (int x = 0; x < small.cols; ++x) {
        const float l = 0.0722f * row[x][0] + 0.7152f * row[x][1] + 0.2126f * row[x][2];
        if (l >= lo && l <= 0.88f) {
          sb += row[x][0];
          sg += row[x][1];
          sr += row[x][2];
          ++cnt;
        }
      }
    }
    if (cnt >= 32) {
      sb /= cnt;
      sg /= cnt;
      sr /= cnt;
      const double avg = (sb + sg + sr) / 3.0;
      if (avg > 0.02) {
        out.awb_gains = {
            std::clamp(avg / std::max(sb, 0.01), 0.90, 1.12),
            std::clamp(avg / std::max(sg, 0.01), 0.90, 1.12),
            std::clamp(avg / std::max(sr, 0.01), 0.90, 1.12),
        };
      }
    }
    return out;
  }

  // Brightfield/phase: anchor on [55%, 88%] transmitted background band, excluding dark specimens.
  const float q_lo = lumas[static_cast<size_t>(0.55 * (lumas.size() - 1))];
  const float q_hi = std::min(0.92f, lumas[static_cast<size_t>(0.88 * (lumas.size() - 1))]);
  double sb = 0.0, sg = 0.0, sr = 0.0, sl = 0.0;
  int cnt = 0;
  for (int y = 0; y < small.rows; ++y) {
    const auto* row = small.ptr<cv::Vec3f>(y);
    for (int x = 0; x < small.cols; ++x) {
      const float l = 0.0722f * row[x][0] + 0.7152f * row[x][1] + 0.2126f * row[x][2];
      if (l >= q_lo && l <= q_hi && l > 0.01f) {
        sb += row[x][0];
        sg += row[x][1];
        sr += row[x][2];
        sl += l;
        ++cnt;
      }
    }
  }
  if (cnt < 32) {
    out.measured_luma = p50;
    return out;
  }

  sb /= cnt;
  sg /= cnt;
  sr /= cnt;
  sl /= cnt;
  out.measured_luma = sl;
  out.ae_gain = std::clamp(target_luma / std::max(sl, 0.03), 0.45, 2.80);
  const double avg = (sb + sg + sr) / 3.0;
  if (avg > 0.015) {
    // Linear-domain AWB gains up to 2.4x cover 2800K halogen-to-6500K LED microscope lamps.
    out.awb_gains = {
        std::clamp(avg / std::max(sb, 0.008), 0.50, 2.40),
        std::clamp(avg / std::max(sg, 0.008), 0.50, 2.40),
        std::clamp(avg / std::max(sr, 0.008), 0.50, 2.40),
    };
  }
  return out;
}

// Fast O(N) Guided Filter using boxFilter on 1/2-scale images; returns 1/2-scale base + stats.
cv::Mat FastGuidedFilterHalfBase(const cv::Mat& src_u8, int radius_small, float eps,
                                 cv::Mat* out_guide_s = nullptr, cv::Mat* out_mean_s = nullptr,
                                 cv::Mat* out_var_s = nullptr) {
  cv::Mat small_u8, small;
  const cv::Size s_sz(std::max(16, src_u8.cols / 2), std::max(16, src_u8.rows / 2));
  cv::resize(src_u8, small_u8, s_sz, 0.0, 0.0, cv::INTER_AREA);
  small_u8.convertTo(small, CV_32F, 1.0 / 255.0);

  const cv::Size ksz(radius_small * 2 + 1, radius_small * 2 + 1);
  cv::Mat mean_i, mean_ii;
  cv::boxFilter(small, mean_i, CV_32F, ksz);
  cv::boxFilter(small.mul(small), mean_ii, CV_32F, ksz);
  cv::Mat var_i = cv::max(mean_ii - mean_i.mul(mean_i), 0.0f);

  cv::Mat a = var_i / (var_i + eps);
  cv::Mat b = mean_i - a.mul(mean_i);

  cv::Mat mean_a, mean_b;
  cv::boxFilter(a, mean_a, CV_32F, ksz);
  cv::boxFilter(b, mean_b, CV_32F, ksz);

  if (out_guide_s) *out_guide_s = small;
  if (out_mean_s) *out_mean_s = mean_i;
  if (out_var_s) *out_var_s = var_i;

  return mean_a.mul(small) + mean_b;
}

// Joint guided chroma denoise solved at 1/2 scale (matching human chroma acuity) with single upsample.
cv::Mat JointGuidedFilterChroma(const cv::Mat& chroma_u8, const cv::Mat& guide_s,
                                const cv::Mat& mean_i, const cv::Mat& var_i,
                                int radius_small, float eps, float blend_strength) {
  cv::Mat p_s_u8, p_s;
  cv::resize(chroma_u8, p_s_u8, guide_s.size(), 0.0, 0.0, cv::INTER_AREA);
  p_s_u8.convertTo(p_s, CV_32F, 1.0 / 255.0);

  const cv::Size ksz(radius_small * 2 + 1, radius_small * 2 + 1);
  cv::Mat mean_p, mean_ip;
  cv::boxFilter(p_s, mean_p, CV_32F, ksz);
  cv::boxFilter(guide_s.mul(p_s), mean_ip, CV_32F, ksz);
  cv::Mat cov_ip = mean_ip - mean_i.mul(mean_p);

  cv::Mat a = cov_ip / (var_i + eps);
  cv::Mat b = mean_p - a.mul(mean_i);

  cv::Mat mean_a, mean_b;
  cv::boxFilter(a, mean_a, CV_32F, ksz);
  cv::boxFilter(b, mean_b, CV_32F, ksz);

  cv::Mat q_s = mean_a.mul(guide_s) + mean_b;
  cv::Mat blended_s;
  cv::addWeighted(p_s, 1.0 - blend_strength, q_s, blend_strength, 0.0, blended_s);
  cv::Mat out_s_u8, out_full_u8;
  blended_s.convertTo(out_s_u8, CV_8U, 255.0);
  cv::resize(out_s_u8, out_full_u8, chroma_u8.size(), 0.0, 0.0, cv::INTER_LINEAR);
  return out_full_u8;
}

// ============================================================================
// Stage 1: DPC (Dynamic Dead Pixel Correction) — Linear RGB
// ============================================================================
class DpcStage final : public IIspStage {
 public:
  std::string Name() const override { return "01_dpc"; }
  IspDomain OutputDomain() const override { return IspDomain::kLinearRgb; }
  bool IsEnabled(const SimpleIspConfig& cfg) const override { return cfg.enable_dpc; }

  cv::Mat Execute(const cv::Mat& input, IspFrameContext& ctx) const override {
    if (input.rows < 3 || input.cols < 3) return input.clone();
    cv::Mat out(input.size(), CV_32FC3);
    input.row(0).copyTo(out.row(0));
    input.row(input.rows - 1).copyTo(out.row(input.rows - 1));
    const float th = std::max(0.01f, ctx.cfg->dpc_threshold);
    const int cols = input.cols;
    const int inner_floats = (cols - 2) * 3;

    // Replace only strictly isolated 1-pixel impulses so thin 1px flagella/cilia stay intact.
    cv::parallel_for_(cv::Range(1, input.rows - 1), [&](const cv::Range& range) {
      for (int y = range.start; y < range.end; ++y) {
        const float* r_prev = input.ptr<float>(y - 1);
        const float* r_curr = input.ptr<float>(y);
        const float* r_next = input.ptr<float>(y + 1);
        float* dst = out.ptr<float>(y);

        // Copy 1px left & right border pixels directly.
        dst[0] = r_curr[0];
        dst[1] = r_curr[1];
        dst[2] = r_curr[2];
        const int last = (cols - 1) * 3;
        dst[last] = r_curr[last];
        dst[last + 1] = r_curr[last + 1];
        dst[last + 2] = r_curr[last + 2];

        for (int i = 3; i < 3 + inner_floats; ++i) {
          const float p = r_curr[i];
          const float ul = r_prev[i - 3], u = r_prev[i], ur = r_prev[i + 3];
          const float l = r_curr[i - 3], r = r_curr[i + 3];
          const float dl = r_next[i - 3], d = r_next[i], dr = r_next[i + 3];

          float mn = std::min(std::min(ul, u), std::min(ur, l));
          mn = std::min(mn, std::min(std::min(r, dl), std::min(d, dr)));
          float mx = std::max(std::max(ul, u), std::max(ur, l));
          mx = std::max(mx, std::max(std::max(r, dl), std::max(d, dr)));

          if (p <= mx + th && p >= mn - th) {
            dst[i] = p;
            continue;
          }

          const float gh = std::abs(l - r);
          const float gv = std::abs(u - d);
          const float gd1 = std::abs(ul - dr);
          const float gd2 = std::abs(ur - dl);
          float best_g = gh;
          float repl = 0.5f * (l + r);
          if (gv < best_g) {
            best_g = gv;
            repl = 0.5f * (u + d);
          }
          if (gd1 < best_g) {
            best_g = gd1;
            repl = 0.5f * (ul + dr);
          }
          if (gd2 < best_g) {
            repl = 0.5f * (ur + dl);
          }
          dst[i] = repl;
        }
      }
    });
    return out;
  }
};

// ============================================================================
// Stage 2: LSC (Lens Shading / Flat-Field Correction) — Linear RGB
// ============================================================================
class LscStage final : public IIspStage {
 public:
  std::string Name() const override { return "02_lsc"; }
  IspDomain OutputDomain() const override { return IspDomain::kLinearRgb; }
  bool IsEnabled(const SimpleIspConfig& cfg) const override { return cfg.enable_lsc; }

  cv::Mat Execute(const cv::Mat& input, IspFrameContext& ctx) const override {
    const SimpleIspConfig& cfg = *ctx.cfg;
    cv::Mat gain_full;

    if (ctx.flat_gain_map_32f && !ctx.flat_gain_map_32f->empty()) {
      if (ctx.flat_gain_map_32f->size() == input.size()) {
        gain_full = *ctx.flat_gain_map_32f;
      } else {
        cv::resize(*ctx.flat_gain_map_32f, gain_full, input.size(), 0.0, 0.0, cv::INTER_LINEAR);
      }
    } else if (cfg.enable_blind_lsc) {
      if (ctx.global_3a && ctx.global_3a->valid && !ctx.global_3a->blind_lsc_gain_17x13.empty()) {
        ctx.frame_is_darkfield = ctx.global_3a->is_darkfield;
        if (ctx.global_3a->is_darkfield) return input.clone();
        cv::resize(ctx.global_3a->blind_lsc_gain_17x13, gain_full, input.size(), 0.0, 0.0,
                   cv::INTER_LINEAR);
      } else {
        bool dark = false;
        cv::Mat grid = EstimateBlindLscGrid17x13(input, &dark);
        ctx.frame_is_darkfield = dark;
        if (dark) return input.clone();
        cv::resize(grid, gain_full, input.size(), 0.0, 0.0, cv::INTER_LINEAR);
      }
    } else {
      return input.clone();
    }

    const float str = std::clamp(cfg.lsc_strength, 0.0f, 1.0f);
    cv::Mat out(input.size(), CV_32FC3);
    cv::parallel_for_(cv::Range(0, input.rows), [&](const cv::Range& range) {
      for (int y = range.start; y < range.end; ++y) {
        const auto* src = input.ptr<cv::Vec3f>(y);
        const auto* g = gain_full.ptr<cv::Vec3f>(y);
        auto* dst = out.ptr<cv::Vec3f>(y);
        for (int x = 0; x < input.cols; ++x) {
          for (int c = 0; c < 3; ++c) {
            const float eff_g = 1.0f + str * (g[x][c] - 1.0f);
            dst[x][c] = src[x][c] * eff_g;
          }
        }
      }
    });
    return out;
  }
};

// ============================================================================
// Stage 3: CAC (Lateral CA Radial Alignment + Axial Edge Fringe Suppression)
// ============================================================================
class CacStage final : public IIspStage {
 public:
  std::string Name() const override { return "03_cac"; }
  IspDomain OutputDomain() const override { return IspDomain::kLinearRgb; }
  bool IsEnabled(const SimpleIspConfig& cfg) const override { return cfg.enable_cac; }

  cv::Mat Execute(const cv::Mat& input, IspFrameContext& ctx) const override {
    const SimpleIspConfig& cfg = *ctx.cfg;
    std::vector<cv::Mat> ch(3);
    cv::split(input, ch);  // 0=B, 1=G, 2=R

    // 3a. Lateral chromatic aberration: align B and R radially to green reference channel.
    float b_scale = cfg.cac_b_scale;
    float r_scale = cfg.cac_r_scale;
    if (cfg.cac_auto_lateral) {
      if (ctx.global_3a && ctx.global_3a->valid) {
        b_scale = ctx.global_3a->cac_b_scale;
        r_scale = ctx.global_3a->cac_r_scale;
      } else {
        b_scale = EstimateLateralChannelScale(ch[0], ch[1]);
        r_scale = EstimateLateralChannelScale(ch[2], ch[1]);
      }
    }

    auto apply_radial_scale = [&](cv::Mat& plane, float sc) {
      if (std::abs(sc - 1.0f) < 0.0005f) return;
      const float cx = plane.cols * 0.5f;
      const float cy = plane.rows * 0.5f;
      cv::Mat m = (cv::Mat_<float>(2, 3) << sc, 0.0f, cx * (1.0f - sc), 0.0f, sc, cy * (1.0f - sc));
      cv::Mat warped;
      cv::warpAffine(plane, warped, m, plane.size(), cv::INTER_LINEAR, cv::BORDER_REPLICATE);
      plane = std::move(warped);
    };
    apply_radial_scale(ch[0], std::clamp(b_scale, 0.990f, 1.010f));
    apply_radial_scale(ch[2], std::clamp(r_scale, 0.990f, 1.010f));

    // 3b. Axial purple/green fringe suppression using AVX2-fast 8-bit color-difference median
    // restricted strictly to high-contrast edges so smooth interior specimen colors stay intact.
    const float str = std::clamp(cfg.cac_fringe_strength, 0.0f, 1.0f);
    if (str > 1e-3f) {
      cv::Mat g_half, gx, gy, gmag_half, gmag;
      cv::resize(ch[1], g_half, cv::Size(std::max(16, input.cols / 2), std::max(16, input.rows / 2)),
                 0.0, 0.0, cv::INTER_AREA);
      cv::Sobel(g_half, gx, CV_32F, 1, 0, 3);
      cv::Sobel(g_half, gy, CV_32F, 0, 1, 3);
      gmag_half = cv::abs(gx) + cv::abs(gy);
      cv::resize(gmag_half, gmag, input.size(), 0.0, 0.0, cv::INTER_LINEAR);

      // Quantize (B-G, R-G) to 8-bit [0, 255] centered at 128 to leverage AVX2 3x3 medianBlur.
      cv::Mat db_u8(input.size(), CV_8U), dr_u8(input.size(), CV_8U);
      cv::parallel_for_(cv::Range(0, input.rows), [&](const cv::Range& range) {
        for (int y = range.start; y < range.end; ++y) {
          const float* b_r = ch[0].ptr<float>(y);
          const float* g_r = ch[1].ptr<float>(y);
          const float* r_r = ch[2].ptr<float>(y);
          uint8_t* bo = db_u8.ptr<uint8_t>(y);
          uint8_t* ro = dr_u8.ptr<uint8_t>(y);
          for (int x = 0; x < input.cols; ++x) {
            bo[x] = cv::saturate_cast<uint8_t>(128.0f + (b_r[x] - g_r[x]) * 127.0f);
            ro[x] = cv::saturate_cast<uint8_t>(128.0f + (r_r[x] - g_r[x]) * 127.0f);
          }
        }
      });

      cv::Mat db_med, dr_med;
      cv::medianBlur(db_u8, db_med, 3);
      cv::medianBlur(dr_u8, dr_med, 3);

      const float inv127 = 1.0f / 127.0f;
      cv::parallel_for_(cv::Range(0, input.rows), [&](const cv::Range& range) {
        for (int y = range.start; y < range.end; ++y) {
          const float* em = gmag.ptr<float>(y);
          const float* g_row = ch[1].ptr<float>(y);
          const uint8_t* db_m = db_med.ptr<uint8_t>(y);
          const uint8_t* dr_m = dr_med.ptr<uint8_t>(y);
          float* b_out = ch[0].ptr<float>(y);
          float* r_out = ch[2].ptr<float>(y);

          for (int x = 0; x < input.cols; ++x) {
            const float w_edge = std::clamp((em[x] - 0.08f) / 0.22f, 0.0f, 1.0f) * str;
            if (w_edge <= 1e-4f) continue;
            const float db_cur = b_out[x] - g_row[x];
            const float dr_cur = r_out[x] - g_row[x];
            const float db_target = (static_cast<float>(db_m[x]) - 128.0f) * inv127;
            const float dr_target = (static_cast<float>(dr_m[x]) - 128.0f) * inv127;
            b_out[x] = std::max(0.0f, g_row[x] + db_cur + w_edge * (db_target - db_cur));
            r_out[x] = std::max(0.0f, g_row[x] + dr_cur + w_edge * (dr_target - dr_cur));
          }
        }
      });
    }

    cv::Mat merged;
    cv::merge(ch, merged);
    return merged;
  }
};

// ============================================================================
// Stage 4: AE-AWB (Global or EMA 3A + Soft-Shoulder Gamma -> YCrCb)
// ============================================================================
class AeAwbStage final : public IIspStage {
 public:
  std::string Name() const override { return "04_ae_awb"; }
  IspDomain OutputDomain() const override { return IspDomain::kYCrCb; }
  bool IsEnabled(const SimpleIspConfig& cfg) const override {
    (void)cfg;
    // Always runs color-space transition (Linear RGB -> sRGB -> YCrCb); AE/AWB gains obey flags.
    return true;
  }

  cv::Mat Execute(const cv::Mat& input, IspFrameContext& ctx) const override {
    const SimpleIspConfig& cfg = *ctx.cfg;
    double ae_gain = 1.0;
    cv::Vec3d awb_gains(1.0, 1.0, 1.0);

    if (cfg.enable_ae || cfg.enable_awb) {
      if (cfg.global_3a_lock && ctx.global_3a && ctx.global_3a->valid) {
        ctx.frame_is_darkfield = ctx.global_3a->is_darkfield;
        if (cfg.enable_ae) ae_gain = ctx.global_3a->ae_gain;
        if (cfg.enable_awb) awb_gains = ctx.global_3a->awb_gains;
      } else {
        const auto probe = ProbeLinear3A(input, cfg.target_luma);
        ctx.frame_is_darkfield = probe.is_darkfield;
        double cur_ae = cfg.enable_ae ? probe.ae_gain : 1.0;
        cv::Vec3d cur_awb = cfg.enable_awb ? probe.awb_gains : cv::Vec3d(1.0, 1.0, 1.0);

        if (ctx.ema_initialized && ctx.ema_ae_gain && ctx.ema_awb_gains) {
          if (!(*ctx.ema_initialized)) {
            *ctx.ema_ae_gain = cur_ae;
            *ctx.ema_awb_gains = cur_awb;
            *ctx.ema_initialized = true;
          } else {
            const double alpha = std::clamp(cfg.ema_alpha, 0.01, 1.0);
            // Small deadzone prevents micro-hunting on steady scenes.
            if (std::abs(cur_ae - *ctx.ema_ae_gain) > 0.02) {
              *ctx.ema_ae_gain = (1.0 - alpha) * (*ctx.ema_ae_gain) + alpha * cur_ae;
            }
            for (int c = 0; c < 3; ++c) {
              if (std::abs(cur_awb[c] - (*ctx.ema_awb_gains)[c]) > 0.015) {
                (*ctx.ema_awb_gains)[c] =
                    (1.0 - alpha) * (*ctx.ema_awb_gains)[c] + alpha * cur_awb[c];
              }
            }
          }
          ae_gain = *ctx.ema_ae_gain;
          awb_gains = *ctx.ema_awb_gains;
        } else {
          ae_gain = cur_ae;
          awb_gains = cur_awb;
        }
      }
    }

    const double ev_scale = std::exp2(std::clamp(static_cast<double>(cfg.exposure_ev), -2.0, 2.0));
    const double temp = std::clamp(static_cast<double>(cfg.wb_temperature), -1.0, 1.0);
    const double tint = std::clamp(static_cast<double>(cfg.wb_tint), -1.0, 1.0);
    const double b_trim = (1.0 - 0.35 * temp) * (1.0 + 0.125 * tint);
    const double g_trim = (1.0 - 0.25 * tint);
    const double r_trim = (1.0 + 0.35 * temp) * (1.0 + 0.125 * tint);

    const float gb = static_cast<float>(ae_gain * ev_scale * awb_gains[0] * b_trim);
    const float gg = static_cast<float>(ae_gain * ev_scale * awb_gains[1] * g_trim);
    const float gr = static_cast<float>(ae_gain * ev_scale * awb_gains[2] * r_trim);

    cv::Mat balanced(input.size(), CV_32FC3);
    cv::parallel_for_(cv::Range(0, input.rows), [&](const cv::Range& range) {
      for (int y = range.start; y < range.end; ++y) {
        const auto* src = input.ptr<cv::Vec3f>(y);
        auto* dst = balanced.ptr<cv::Vec3f>(y);
        for (int x = 0; x < input.cols; ++x) {
          dst[x][0] = src[x][0] * gb;
          dst[x][1] = src[x][1] * gg;
          dst[x][2] = src[x][2] * gr;
        }
      }
    });

    cv::Mat srgb_u8 = LinearRgb32FToSrgb8U(balanced, true);
    cv::Mat ycrcb;
    cv::cvtColor(srgb_u8, ycrcb, cv::COLOR_BGR2YCrCb);
    return ycrcb;
  }
};

// ============================================================================
// Stage 5: Contrast-Texture Enhance (Y channel: Guided NR + LDCI + Noise-Gated Texture)
// ============================================================================
class ContrastTextureStage final : public IIspStage {
 public:
  std::string Name() const override { return "05_contrast_texture"; }
  IspDomain OutputDomain() const override { return IspDomain::kYCrCb; }
  bool IsEnabled(const SimpleIspConfig& cfg) const override {
    return cfg.enable_contrast_texture;
  }

  cv::Mat Execute(const cv::Mat& input, IspFrameContext& ctx) const override {
    const SimpleIspConfig& cfg = *ctx.cfg;
    std::vector<cv::Mat> ch(3);
    cv::split(input, ch);  // 0=Y, 1=Cr, 2=Cb

    // Decompose Y at 1/2 scale via O(N) fast guided filter and cache guide stats for Stage 6.
    const float nr_str = std::clamp(cfg.luma_denoise_strength, 0.0f, 1.0f);
    const float eps = 0.003f + 0.022f * nr_str * nr_str;
    cv::Mat y_base_half = FastGuidedFilterHalfBase(ch[0], 5, eps, &ctx.y_guide_small_32f,
                                                   &ctx.y_mean_small_32f, &ctx.y_var_small_32f);

    // Estimate true pixel-level noise sigma via strided MAD on 1/2-scale residual (un-averaged bias check).
    cv::Mat y_base_full;
    cv::resize(y_base_half, y_base_full, ch[0].size(), 0.0, 0.0, cv::INTER_LINEAR);

    std::vector<float> det_vals;
    const int step_y = std::max(1, ch[0].rows / 64);
    const int step_x = std::max(1, ch[0].cols / 64);
    det_vals.reserve(4096);
    const float inv255 = 1.0f / 255.0f;
    for (int y = 0; y < ch[0].rows; y += step_y) {
      const uint8_t* y_r = ch[0].ptr<uint8_t>(y);
      const float* b_r = y_base_full.ptr<float>(y);
      for (int x = 0; x < ch[0].cols; x += step_x) {
        det_vals.push_back(std::abs(y_r[x] * inv255 - b_r[x]));
      }
    }
    std::sort(det_vals.begin(), det_vals.end());
    const float sigma_n = det_vals.empty() ? 0.01f : (1.4826f * det_vals[det_vals.size() / 2]);
    const float deadzone = std::clamp(sigma_n * 2.5f, 0.010f, 0.080f);

    // Run LDCI (CLAHE) on the denoised 1/2-scale base layer (4x faster and smoother tile blending).
    const float ldci_w =
        std::clamp(cfg.ldci_strength + (cfg.enable_pseudo_phase ? 0.30f : 0.0f), 0.0f, 0.85f);
    // Keep y_ldci_full independent from y_base_full so cv::resize does not overwrite base_row in place.
    cv::Mat y_ldci_full;
    if (ldci_w > 1e-3f) {
      cv::Mat y_base_half_u8, clahe_half_u8, clahe_half_f, ldci_half_f;
      y_base_half.convertTo(y_base_half_u8, CV_8U, 255.0);
      const double clip_limit = cfg.enable_pseudo_phase ? 2.4 : (1.2 + 1.4 * ldci_w);
      auto clahe = cv::createCLAHE(clip_limit, cv::Size(8, 8));
      clahe->apply(y_base_half_u8, clahe_half_u8);
      clahe_half_u8.convertTo(clahe_half_f, CV_32F, 1.0 / 255.0);
      cv::addWeighted(y_base_half, 1.0 - ldci_w, clahe_half_f, ldci_w, 0.0, ldci_half_f);
      cv::resize(ldci_half_f, y_ldci_full, ch[0].size(), 0.0, 0.0, cv::INTER_LINEAR);
    } else {
      y_ldci_full = y_base_full;
    }

    // Optional oblique optical relief computed at 1/2 scale for transparent unstained organisms.
    cv::Mat relief_full;
    if (cfg.enable_pseudo_phase) {
      cv::Mat gx, gy, rel_half;
      cv::Sobel(y_base_half, gx, CV_32F, 1, 0, 3);
      cv::Sobel(y_base_half, gy, CV_32F, 0, 1, 3);
      rel_half = (gx + gy) * 0.16f;
      cv::resize(rel_half, relief_full, ch[0].size(), 0.0, 0.0, cv::INTER_LINEAR);
    }

    // Single-pass noise-gated detail recomposition with overshoot clamp.
    const float nr_keep = 1.0f - std::clamp(cfg.luma_denoise_strength, 0.0f, 0.90f);
    const float tex_gain =
        1.0f + std::clamp(cfg.texture_strength + (cfg.enable_pseudo_phase ? 0.25f : 0.0f), 0.0f, 1.4f);
    const float max_boost = 0.11f;

    cv::Mat y_out_u8(ch[0].size(), CV_8U);
    cv::parallel_for_(cv::Range(0, ch[0].rows), [&](const cv::Range& range) {
      for (int y = range.start; y < range.end; ++y) {
        const uint8_t* orig_row = ch[0].ptr<uint8_t>(y);
        const float* base_row = y_base_full.ptr<float>(y);
        const float* ldci_row = y_ldci_full.ptr<float>(y);
        const float* rel_row = relief_full.empty() ? nullptr : relief_full.ptr<float>(y);
        uint8_t* dst = y_out_u8.ptr<uint8_t>(y);

        for (int x = 0; x < ch[0].cols; ++x) {
          const float d = orig_row[x] * inv255 - base_row[x];
          const float ad = std::abs(d);
          float d_enh = 0.0f;
          if (ad <= deadzone) {
            d_enh = d * nr_keep;
          } else {
            const float t = std::clamp((ad - deadzone) / deadzone, 0.0f, 1.0f);
            const float gain = nr_keep + t * (tex_gain - nr_keep);
            d_enh = std::clamp(d * gain, -max_boost, max_boost);
          }
          float val = ldci_row[x] + d_enh;
          if (rel_row) {
            val += std::clamp(rel_row[x], -0.06f, 0.06f);
          }
          dst[x] = cv::saturate_cast<uint8_t>(std::clamp(val, 0.0f, 1.0f) * 255.0f);
        }
      }
    });

    ch[0] = std::move(y_out_u8);
    cv::Mat merged;
    cv::merge(ch, merged);
    return merged;
  }
};

// ============================================================================
// Stage 6: Chroma Enhance & Microscopy Special FX (Cr/Cb -> BGR Display)
// ============================================================================
class ChromaEnhanceStage final : public IIspStage {
 public:
  std::string Name() const override { return "06_chroma_enhance"; }
  IspDomain OutputDomain() const override { return IspDomain::kBgrDisplay; }
  bool IsEnabled(const SimpleIspConfig& cfg) const override {
    (void)cfg;
    // Always performs YCrCb -> BGR output conversion; chroma sub-steps respect flags.
    return true;
  }

  cv::Mat Execute(const cv::Mat& input, IspFrameContext& ctx) const override {
    const SimpleIspConfig& cfg = *ctx.cfg;
    std::vector<cv::Mat> ch(3);
    cv::split(input, ch);  // 0=Y, 1=Cr, 2=Cb

    if (cfg.enable_chroma_enhance) {
      // 6a. Half-scale joint edge-preserving chroma denoise reusing Stage 5 luminance guide.
      const float c_nr = std::clamp(cfg.chroma_denoise_strength, 0.0f, 1.0f);
      if (c_nr > 1e-3f) {
        if (ctx.y_guide_small_32f.empty()) {
          FastGuidedFilterHalfBase(ch[0], 4, 0.008f, &ctx.y_guide_small_32f,
                                   &ctx.y_mean_small_32f, &ctx.y_var_small_32f);
        }
        const float chroma_eps = 0.006f + 0.025f * c_nr;
        ch[1] = JointGuidedFilterChroma(ch[1], ctx.y_guide_small_32f, ctx.y_mean_small_32f,
                                        ctx.y_var_small_32f, 5, chroma_eps, c_nr);
        ch[2] = JointGuidedFilterChroma(ch[2], ctx.y_guide_small_32f, ctx.y_mean_small_32f,
                                        ctx.y_var_small_32f, 5, chroma_eps, c_nr);
      }

      // 6b + 6c. Fused single-pass darkfield black-floor gate and tapered natural saturation gain.
      const bool do_floor = cfg.enable_darkfield_black_floor;
      const float floor_lim = std::clamp(cfg.darkfield_black_floor, 0.01f, 0.25f) * 255.0f * 2.2f;
      const float sat = std::clamp(cfg.saturation_gain, 0.5f, 1.8f);
      const bool do_sat = std::abs(sat - 1.0f) > 1e-3f;
      if (do_floor || do_sat) {
        cv::parallel_for_(cv::Range(0, ch[0].rows), [&](const cv::Range& range) {
          for (int y = range.start; y < range.end; ++y) {
            uint8_t* yr = ch[0].ptr<uint8_t>(y);
            uint8_t* crr = ch[1].ptr<uint8_t>(y);
            uint8_t* cbr = ch[2].ptr<uint8_t>(y);
            for (int x = 0; x < ch[0].cols; ++x) {
              float l = static_cast<float>(yr[x]);
              float cr = static_cast<float>(crr[x]) - 128.0f;
              float cb = static_cast<float>(cbr[x]) - 128.0f;
              if (do_floor && l < floor_lim) {
                const float t = std::clamp(l / floor_lim, 0.0f, 1.0f);
                const float st = t * t * (3.0f - 2.0f * t);
                l *= st;
                cr *= st;
                cb *= st;
                yr[x] = cv::saturate_cast<uint8_t>(l);
              }
              if (do_sat) {
                const float w = std::clamp((l - 10.0f) / 20.0f, 0.0f, 1.0f) *
                                std::clamp((250.0f - l) / 20.0f, 0.0f, 1.0f);
                const float eff_sat = 1.0f + w * (sat - 1.0f);
                cr *= eff_sat;
                cb *= eff_sat;
              }
              crr[x] = cv::saturate_cast<uint8_t>(128.0f + cr);
              cbr[x] = cv::saturate_cast<uint8_t>(128.0f + cb);
            }
          }
        });
      }
    }

    cv::Mat merged_ycrcb, bgr;
    cv::merge(ch, merged_ycrcb);
    cv::cvtColor(merged_ycrcb, bgr, cv::COLOR_YCrCb2BGR);

    // 6d. Optional explicit educational virtual optical staining LUTs.
    if (cfg.virtual_stain_mode == 1) {
      // Virtual Rheinberg: keeps smooth out-of-focus background cobalt blue while illuminating
      // crisp in-focus specimen structures and edges in optical gold-amber.
      cv::Mat gray, bg_blur, grad_x, grad_y, gmag;
      cv::cvtColor(bgr, gray, cv::COLOR_BGR2GRAY);
      cv::GaussianBlur(gray, bg_blur, cv::Size(31, 31), 0.0);
      cv::Sobel(gray, grad_x, CV_32F, 1, 0, 3);
      cv::Sobel(gray, grad_y, CV_32F, 0, 1, 3);
      cv::magnitude(grad_x, grad_y, gmag);
      cv::Mat stained(bgr.size(), CV_8UC3);
      cv::parallel_for_(cv::Range(0, bgr.rows), [&](const cv::Range& range) {
        for (int y = range.start; y < range.end; ++y) {
          const uint8_t* gr = gray.ptr<uint8_t>(y);
          const uint8_t* bg = bg_blur.ptr<uint8_t>(y);
          const float* gm = gmag.ptr<float>(y);
          auto* dst = stained.ptr<cv::Vec3b>(y);
          for (int x = 0; x < bgr.cols; ++x) {
            const float v = gr[x] / 255.0f;
            const float local_dark = std::clamp((bg[x] - gr[x]) / 75.0f, 0.0f, 1.0f);
            const float edge_glow = std::clamp(gm[x] / 140.0f, 0.0f, 1.0f);
            const float specimen = std::clamp(0.65f * local_dark + 0.85f * edge_glow, 0.0f, 1.0f);
            const float bg_w = 1.0f - specimen;
            const float b_ch = bg_w * (0.18f + 0.62f * v) + specimen * 0.14f;
            const float g_ch = bg_w * (0.06f + 0.20f * v) + specimen * (0.62f + 0.25f * edge_glow);
            const float r_ch = bg_w * (0.03f + 0.06f * v) + specimen * (0.85f + 0.15f * edge_glow);
            dst[x][0] = cv::saturate_cast<uint8_t>(b_ch * 255.0f);
            dst[x][1] = cv::saturate_cast<uint8_t>(g_ch * 255.0f);
            dst[x][2] = cv::saturate_cast<uint8_t>(r_ch * 255.0f);
          }
        }
      });
      bgr = std::move(stained);
    } else if (cfg.virtual_stain_mode == 2) {
      // Virtual GFP fluorescence: maps brightfield dark structures or darkfield glow to green channel.
      cv::Mat gray;
      cv::cvtColor(bgr, gray, cv::COLOR_BGR2GRAY);
      cv::Mat stained(bgr.size(), CV_8UC3);
      const bool invert = !ctx.frame_is_darkfield;
      cv::parallel_for_(cv::Range(0, bgr.rows), [&](const cv::Range& range) {
        for (int y = range.start; y < range.end; ++y) {
          const auto* gr = gray.ptr<uint8_t>(y);
          auto* dst = stained.ptr<cv::Vec3b>(y);
          for (int x = 0; x < bgr.cols; ++x) {
            float v = gr[x] / 255.0f;
            if (invert) v = std::clamp((0.82f - v) * 1.35f, 0.0f, 1.0f);
            dst[x][0] = cv::saturate_cast<uint8_t>(v * 0.18f * 255.0f);
            dst[x][1] = cv::saturate_cast<uint8_t>(std::pow(v, 0.85f) * 255.0f);
            dst[x][2] = cv::saturate_cast<uint8_t>(v * v * 0.35f * 255.0f);
          }
        }
      });
      bgr = std::move(stained);
    } else if (cfg.virtual_stain_mode == 3) {
      // Virtual Amber Oblique tone.
      cv::Mat gray;
      cv::cvtColor(bgr, gray, cv::COLOR_BGR2GRAY);
      cv::Mat stained(bgr.size(), CV_8UC3);
      cv::parallel_for_(cv::Range(0, bgr.rows), [&](const cv::Range& range) {
        for (int y = range.start; y < range.end; ++y) {
          const auto* gr = gray.ptr<uint8_t>(y);
          auto* dst = stained.ptr<cv::Vec3b>(y);
          for (int x = 0; x < bgr.cols; ++x) {
            const float v = gr[x] / 255.0f;
            dst[x][0] = cv::saturate_cast<uint8_t>(v * v * 0.45f * 255.0f);
            dst[x][1] = cv::saturate_cast<uint8_t>(std::pow(v, 1.1f) * 0.82f * 255.0f);
            dst[x][2] = cv::saturate_cast<uint8_t>(std::pow(v, 0.85f) * 255.0f);
          }
        }
      });
      bgr = std::move(stained);
    }

    // 6e. Optional real-time Focus Peaking overlay.
    if (cfg.enable_focus_peaking) {
      cv::Mat small, gray, gx, gy, mag_s, mask;
      cv::resize(bgr, small, cv::Size(), 0.5, 0.5, cv::INTER_AREA);
      cv::cvtColor(small, gray, cv::COLOR_BGR2GRAY);
      cv::Sobel(gray, gx, CV_16S, 1, 0, 3);
      cv::Sobel(gray, gy, CV_16S, 0, 1, 3);
      cv::addWeighted(cv::abs(gx), 0.5, cv::abs(gy), 0.5, 0.0, mag_s, CV_8U);
      cv::resize(mag_s > cfg.peaking_threshold, mask, bgr.size(), 0.0, 0.0, cv::INTER_NEAREST);
      bgr.setTo(cv::Scalar(40, 255, 80), mask);
    }

    return bgr;
  }
};

}  // namespace

// ============================================================================
// SimpleIspConfig Preset Factory
// ============================================================================
SimpleIspConfig SimpleIspConfig::FromPreset(IspPreset preset) {
  SimpleIspConfig cfg;
  cfg.preset = preset;
  switch (preset) {
    case IspPreset::kBrightfieldClean:
      cfg.enable_dpc = true;
      cfg.dpc_threshold = 0.08f;
      cfg.enable_lsc = true;
      cfg.enable_blind_lsc = true;
      cfg.lsc_strength = 0.85f;
      cfg.enable_cac = true;
      cfg.cac_auto_lateral = true;
      cfg.cac_fringe_strength = 0.70f;
      cfg.enable_ae = true;
      cfg.enable_awb = true;
      cfg.target_luma = 0.44;
      cfg.luma_denoise_strength = 0.45f;
      cfg.ldci_strength = 0.28f;
      cfg.texture_strength = 0.45f;
      cfg.enable_pseudo_phase = false;
      cfg.chroma_denoise_strength = 0.60f;
      cfg.saturation_gain = 1.08f;
      cfg.enable_darkfield_black_floor = false;
      cfg.virtual_stain_mode = 0;
      break;

    case IspPreset::kPseudoPhase:
      cfg = FromPreset(IspPreset::kBrightfieldClean);
      cfg.preset = IspPreset::kPseudoPhase;
      cfg.ldci_strength = 0.48f;
      cfg.texture_strength = 0.55f;
      cfg.enable_pseudo_phase = true;
      cfg.saturation_gain = 1.04f;
      break;

    case IspPreset::kDarkfieldCrisp:
      cfg = FromPreset(IspPreset::kBrightfieldClean);
      cfg.preset = IspPreset::kDarkfieldCrisp;
      cfg.dpc_threshold = 0.055f;  // More sensitive to darkfield hot pixels.
      cfg.enable_blind_lsc = false;
      cfg.enable_lsc = false;      // Preserve pure darkfield background unless flat-ref loaded.
      cfg.cac_fringe_strength = 0.55f;
      cfg.enable_ae = true;
      cfg.target_luma = 0.28;      // Gentle headroom so bright polarized crystals never blow out.
      cfg.enable_awb = false;      // Preserve deliberate Rheinberg / laser / polarized colors.
      cfg.luma_denoise_strength = 0.50f;
      cfg.ldci_strength = 0.18f;
      cfg.texture_strength = 0.40f;
      cfg.chroma_denoise_strength = 0.70f;
      cfg.saturation_gain = 1.12f;
      cfg.enable_darkfield_black_floor = true;
      cfg.darkfield_black_floor = 0.065f;
      break;

    case IspPreset::kVirtualRheinberg:
      cfg = FromPreset(IspPreset::kPseudoPhase);
      cfg.preset = IspPreset::kVirtualRheinberg;
      cfg.virtual_stain_mode = 1;
      break;

    case IspPreset::kVirtualGfp:
      cfg = FromPreset(IspPreset::kBrightfieldClean);
      cfg.preset = IspPreset::kVirtualGfp;
      cfg.virtual_stain_mode = 2;
      break;

    case IspPreset::kCustom:
    default:
      break;
  }
  return cfg;
}

IspPreset SimpleIspConfig::ParsePreset(const std::string& name) {
  if (name == "brightfield" || name == "brightfield_clean") return IspPreset::kBrightfieldClean;
  if (name == "pseudo_phase" || name == "phase") return IspPreset::kPseudoPhase;
  if (name == "darkfield" || name == "darkfield_crisp") return IspPreset::kDarkfieldCrisp;
  if (name == "rheinberg" || name == "virtual_rheinberg") return IspPreset::kVirtualRheinberg;
  if (name == "gfp" || name == "virtual_gfp") return IspPreset::kVirtualGfp;
  return IspPreset::kCustom;
}

// ============================================================================
// SimpleMicroIsp Orchestrator
// ============================================================================
SimpleMicroIsp::SimpleMicroIsp() {
  // Canonical microscopy ISP stage order:
  // DPC -> LSC -> CAC -> AE-AWB -> Contrast-Texture Enhance -> Chroma Enhance.
  stages_.push_back(std::make_unique<DpcStage>());
  stages_.push_back(std::make_unique<LscStage>());
  stages_.push_back(std::make_unique<CacStage>());
  stages_.push_back(std::make_unique<AeAwbStage>());
  stages_.push_back(std::make_unique<ContrastTextureStage>());
  stages_.push_back(std::make_unique<ChromaEnhanceStage>());
}

bool SimpleMicroIsp::SetFlatFieldReference(const cv::Mat& flat_bgr, std::string* error_msg) {
  if (flat_bgr.empty() || flat_bgr.type() != CV_8UC3) {
    if (error_msg) *error_msg = "Flat reference must be non-empty 8-bit BGR image.";
    return false;
  }

  cv::Mat gray, smooth, residual;
  cv::cvtColor(flat_bgr, gray, cv::COLOR_BGR2GRAY);
  cv::GaussianBlur(gray, smooth, cv::Size(31, 31), 0.0);
  cv::absdiff(gray, smooth, residual);
  cv::Scalar mean_r, std_r;
  cv::meanStdDev(residual, mean_r, std_r);
  if (mean_r[0] > 8.0 || std_r[0] > 12.0) {
    if (error_msg) {
      *error_msg = "Flat-field reference contains strong specimen structures; capture an empty slide area.";
    }
    return false;
  }

  // Compute flat-field gain map in linear light space for physically exact multiplicative correction.
  cv::Mat flat_lin = SrgbToLinearRgb32F(flat_bgr);
  cv::GaussianBlur(flat_lin, flat_lin, cv::Size(7, 7), 2.0);
  const cv::Scalar mean_bgr = cv::mean(flat_lin);
  std::vector<cv::Mat> ch(3);
  cv::split(flat_lin, ch);
  for (int c = 0; c < 3; ++c) {
    cv::Mat denom;
    cv::max(ch[c], 0.015f, denom);
    cv::divide(static_cast<float>(mean_bgr[c]), denom, ch[c]);
    cv::min(ch[c], 2.5f, ch[c]);
    cv::max(ch[c], 0.5f, ch[c]);
  }
  cv::merge(ch, flat_gain_map_32f_);
  return true;
}

bool SimpleMicroIsp::HasFlatFieldReference() const { return !flat_gain_map_32f_.empty(); }

void SimpleMicroIsp::ClearFlatFieldReference() { flat_gain_map_32f_.release(); }

Global3AStats SimpleMicroIsp::EstimateGlobal3AFromFrames(const std::vector<cv::Mat>& frames,
                                                         const SimpleIspConfig& cfg) {
  Global3AStats stats;
  if (frames.empty()) return stats;

  std::vector<double> ae_gains, lumas, r_gains, g_gains, b_gains;
  std::vector<float> cac_r_list, cac_b_list;
  int dark_votes = 0;
  cv::Mat lsc_sum;
  int lsc_cnt = 0;

  for (size_t i = 0; i < frames.size(); ++i) {
    if (frames[i].empty()) continue;
    // Downscale to <=320px before linearization since LSC (160px), 3A (200px), and CA (320px) all probe small frames.
    cv::Mat s_bgr;
    const double sc = std::min(1.0, 320.0 / static_cast<double>(std::max(frames[i].cols, frames[i].rows)));
    if (sc < 1.0) {
      cv::resize(frames[i], s_bgr, cv::Size(), sc, sc, cv::INTER_AREA);
    } else {
      s_bgr = frames[i];
    }
    cv::Mat lin = SrgbToLinearRgb32F(s_bgr);

    bool dark = false;
    cv::Mat grid = EstimateBlindLscGrid17x13(lin, &dark);
    if (!dark) {
      if (lsc_sum.empty()) lsc_sum = grid.clone();
      else lsc_sum += grid;
      ++lsc_cnt;
    }

    const auto probe = ProbeLinear3A(lin, cfg.target_luma);
    if (probe.is_darkfield) ++dark_votes;
    ae_gains.push_back(probe.ae_gain);
    lumas.push_back(probe.measured_luma);
    b_gains.push_back(probe.awb_gains[0]);
    g_gains.push_back(probe.awb_gains[1]);
    r_gains.push_back(probe.awb_gains[2]);

    // Sample lateral CA on up to 5 evenly spaced frames so pre-scan stays fast (< 150 ms).
    if (cfg.enable_cac && cfg.cac_auto_lateral && (i % std::max<size_t>(1, frames.size() / 5) == 0)) {
      std::vector<cv::Mat> ch(3);
      cv::split(lin, ch);
      cac_b_list.push_back(EstimateLateralChannelScale(ch[0], ch[1]));
      cac_r_list.push_back(EstimateLateralChannelScale(ch[2], ch[1]));
    }
  }

  auto median_of = [](std::vector<double>& v, double def) {
    if (v.empty()) return def;
    std::sort(v.begin(), v.end());
    return v[v.size() / 2];
  };
  auto median_f = [](std::vector<float>& v, float def) {
    if (v.empty()) return def;
    std::sort(v.begin(), v.end());
    return v[v.size() / 2];
  };

  stats.valid = true;
  stats.is_darkfield = (dark_votes * 2 > static_cast<int>(frames.size()));
  stats.ae_gain = median_of(ae_gains, 1.0);
  stats.measured_luma = median_of(lumas, 0.44);
  stats.awb_gains = {median_of(b_gains, 1.0), median_of(g_gains, 1.0), median_of(r_gains, 1.0)};
  stats.cac_b_scale = median_f(cac_b_list, 1.0f);
  stats.cac_r_scale = median_f(cac_r_list, 1.0f);
  if (lsc_cnt > 0) {
    stats.blind_lsc_gain_17x13 = lsc_sum / static_cast<double>(lsc_cnt);
  }
  return stats;
}

Global3AStats SimpleMicroIsp::EstimateGlobal3A(const std::string& video_path,
                                               const SimpleIspConfig& cfg,
                                               int max_samples,
                                               const cv::Rect& crop_roi) {
  VideoFileSource src(video_path);
  if (!src.Open()) return {};
  const auto meta = src.Metadata();
  const int64_t total = std::max<int64_t>(1, meta.frame_count);
  const int samples = std::clamp(max_samples, 4, 32);
  const int64_t stride = std::max<int64_t>(1, total / samples);

  std::vector<cv::Mat> sampled;
  sampled.reserve(samples);
  FramePacket pkt;
  auto push_sample = [&](cv::Mat&& frame) {
    if (crop_roi.width >= 16 && crop_roi.height >= 16) {
      const cv::Rect clamped = crop_roi & cv::Rect(0, 0, frame.cols, frame.rows);
      if (clamped.width >= 16 && clamped.height >= 16) {
        sampled.push_back(frame(clamped).clone());
        return;
      }
    }
    sampled.push_back(std::move(frame));
  };

  // Prefer direct keyframe seeking on long videos to avoid linear full-stream SkipFrame decoding.
  bool seek_ok = (total > samples * 3);
  if (seek_ok) {
    for (int i = 0; i < samples; ++i) {
      const int64_t target = std::min<int64_t>(total - 1, static_cast<int64_t>(i) * stride);
      if (i > 0 && !src.SeekFrame(target)) {
        seek_ok = false;
        break;
      }
      if (!src.NextFrame(pkt)) break;
      push_sample(std::move(pkt.bgr));
    }
  }
  if (!seek_ok || sampled.size() < 3) {
    sampled.clear();
    src.Close();
    if (!src.Open()) return {};
    int64_t idx = 0;
    while (static_cast<int>(sampled.size()) < samples) {
      if ((idx % stride) != 0) {
        if (!src.SkipFrame()) break;
        ++idx;
        continue;
      }
      if (!src.NextFrame(pkt)) break;
      push_sample(std::move(pkt.bgr));
      ++idx;
    }
  }
  src.Close();
  return EstimateGlobal3AFromFrames(sampled, cfg);
}

void SimpleMicroIsp::SetGlobal3A(const Global3AStats& stats) { global_3a_ = stats; }
void SimpleMicroIsp::ClearGlobal3A() { global_3a_ = {}; }
const Global3AStats& SimpleMicroIsp::GetGlobal3A() const { return global_3a_; }
void SimpleMicroIsp::SetSceneObservation(const SceneObservation& obs) { scene_obs_ = obs; }
void SimpleMicroIsp::ClearSceneObservation() { scene_obs_ = {}; }
const SceneObservation& SimpleMicroIsp::GetSceneObservation() const { return scene_obs_; }

void SimpleMicroIsp::ResetStreamingState() {
  ema_initialized_ = false;
  ema_ae_gain_ = 1.0;
  ema_awb_gains_ = {1.0, 1.0, 1.0};
}

cv::Mat SimpleMicroIsp::RenderStageStrip(const std::vector<std::pair<std::string, cv::Mat>>& stages) {
  if (stages.empty()) return {};
  const int target_h = std::min(480, stages[0].second.rows);
  const double sc = static_cast<double>(target_h) / std::max(1, stages[0].second.rows);
  const int target_w = std::max(64, static_cast<int>(std::lround(stages[0].second.cols * sc)));
  const int bar_h = 30;

  std::vector<cv::Mat> panels;
  panels.reserve(stages.size() * 2);
  cv::Mat sep(target_h + bar_h, 2, CV_8UC3, cv::Scalar(50, 50, 50));

  for (size_t i = 0; i < stages.size(); ++i) {
    cv::Mat resized;
    if (stages[i].second.rows != target_h || stages[i].second.cols != target_w) {
      cv::resize(stages[i].second, resized, cv::Size(target_w, target_h), 0.0, 0.0, cv::INTER_AREA);
    } else {
      resized = stages[i].second;
    }
    cv::Mat panel(target_h + bar_h, target_w, CV_8UC3, cv::Scalar(18, 18, 18));
    resized.copyTo(panel(cv::Rect(0, 0, target_w, target_h)));
    cv::putText(panel, stages[i].first, cv::Point(8, target_h + 21), cv::FONT_HERSHEY_SIMPLEX,
                0.50, cv::Scalar(240, 240, 240), 1, cv::LINE_AA);
    if (i > 0) panels.push_back(sep);
    panels.push_back(std::move(panel));
  }

  cv::Mat strip;
  cv::hconcat(panels, strip);
  return strip;
}

std::string SimpleMicroIsp::ActiveBackendName() {
  return GpuAccelerator::Instance().BackendLabel();
}

cv::Mat SimpleMicroIsp::ProcessFrame(const cv::Mat& bgr,
                                     const SimpleIspConfig& cfg,
                                     IspRunReport* out_report) {
  return ProcessFrameFusedWarp(bgr, cfg, nullptr, out_report);
}

cv::Mat SimpleMicroIsp::ProcessFrameFusedWarp(const cv::Mat& bgr,
                                              const SimpleIspConfig& cfg,
                                              const cv::Mat* forward_warp_2x3,
                                              IspRunReport* out_report) {
  if (bgr.empty()) return {};
  const auto t_start = std::chrono::steady_clock::now();
  const bool do_dump = !cfg.debug_dump_dir.empty();

  // Fast fused GPU path: runs optional stabilizer warp + all 6 ISP stages in one VRAM roundtrip.
  if (!do_dump && cfg.virtual_stain_mode != 1 && !cfg.enable_focus_peaking &&
      bgr.type() == CV_8UC3 && bgr.cols >= 16 && bgr.rows >= 16 &&
      GpuAccelerator::Instance().IsAvailable()) {
    GpuIspParams gp;
    gp.enable_dpc = cfg.enable_dpc ? 1 : 0;
    gp.dpc_threshold = cfg.dpc_threshold;
    gp.enable_lsc = cfg.enable_lsc ? 1 : 0;
    gp.lsc_strength = cfg.lsc_strength;
    gp.enable_cac = cfg.enable_cac ? 1 : 0;
    gp.cac_b_scale = cfg.cac_b_scale;
    gp.cac_r_scale = cfg.cac_r_scale;
    gp.cac_fringe_strength = cfg.cac_fringe_strength;
    gp.enable_contrast_texture = cfg.enable_contrast_texture ? 1 : 0;
    gp.luma_denoise_strength = cfg.luma_denoise_strength;
    gp.ldci_strength = cfg.ldci_strength;
    gp.texture_strength = cfg.texture_strength;
    gp.enable_pseudo_phase = cfg.enable_pseudo_phase ? 1 : 0;
    gp.enable_chroma_enhance = cfg.enable_chroma_enhance ? 1 : 0;
    gp.chroma_denoise_strength = cfg.chroma_denoise_strength;
    gp.saturation_gain = cfg.saturation_gain;
    gp.enable_darkfield_black_floor = cfg.enable_darkfield_black_floor ? 1 : 0;
    gp.darkfield_black_floor = cfg.darkfield_black_floor;
    gp.virtual_stain_mode = cfg.virtual_stain_mode;

    if (forward_warp_2x3 && forward_warp_2x3->rows == 2 && forward_warp_2x3->cols == 3) {
      cv::Mat m64;
      forward_warp_2x3->convertTo(m64, CV_64F);
      const double a = m64.at<double>(0, 0), b = m64.at<double>(0, 1), tx = m64.at<double>(0, 2);
      const double c = m64.at<double>(1, 0), d = m64.at<double>(1, 1), ty = m64.at<double>(1, 2);
      const double det = a * d - b * c;
      if (std::abs(det) > 1e-12) {
        const double inv = 1.0 / det;
        gp.enable_warp = 1;
        gp.inv_m00 = static_cast<float>(d * inv);
        gp.inv_m01 = static_cast<float>(-b * inv);
        gp.inv_m10 = static_cast<float>(-c * inv);
        gp.inv_m11 = static_cast<float>(a * inv);
        gp.inv_m02 = static_cast<float>(-(gp.inv_m00 * tx + gp.inv_m01 * ty));
        gp.inv_m12 = static_cast<float>(-(gp.inv_m10 * tx + gp.inv_m11 * ty));
      }
    }

    // Resolve LSC grid, lateral CA scales, and 3A gains from cached Global3A (zero full-frame CPU scan)
    // or downscaled probe when running un-locked streaming EMA.
    cv::Mat temp_lsc_grid;
    const cv::Mat* lsc_ptr = nullptr;
    cv::Mat small_lin;
    auto ensure_small_lin = [&]() -> const cv::Mat& {
      if (small_lin.empty()) {
        const double sc = std::min(1.0, 200.0 / static_cast<double>(std::max(bgr.cols, bgr.rows)));
        cv::Mat s_bgr;
        if (sc < 1.0) cv::resize(bgr, s_bgr, cv::Size(), sc, sc, cv::INTER_AREA);
        else s_bgr = bgr;
        small_lin = SrgbToLinearRgb32F(s_bgr);
      }
      return small_lin;
    };

    bool frame_dark = false;
    if (cfg.enable_lsc) {
      if (!flat_gain_map_32f_.empty()) {
        lsc_ptr = &flat_gain_map_32f_;
        gp.has_lsc_grid = 1;
      } else if (cfg.enable_blind_lsc) {
        if (global_3a_.valid && !global_3a_.blind_lsc_gain_17x13.empty()) {
          frame_dark = global_3a_.is_darkfield;
          if (!frame_dark) {
            lsc_ptr = &global_3a_.blind_lsc_gain_17x13;
            gp.has_lsc_grid = 1;
          }
        } else {
          temp_lsc_grid = EstimateBlindLscGrid17x13(ensure_small_lin(), &frame_dark);
          if (!frame_dark) {
            lsc_ptr = &temp_lsc_grid;
            gp.has_lsc_grid = 1;
          }
        }
      }
    }

    if (cfg.enable_cac && cfg.cac_auto_lateral) {
      if (global_3a_.valid) {
        gp.cac_b_scale = global_3a_.cac_b_scale;
        gp.cac_r_scale = global_3a_.cac_r_scale;
      } else {
        std::vector<cv::Mat> ch(3);
        cv::split(ensure_small_lin(), ch);
        gp.cac_b_scale = EstimateLateralChannelScale(ch[0], ch[1]);
        gp.cac_r_scale = EstimateLateralChannelScale(ch[2], ch[1]);
      }
    }

    double ae_gain = 1.0;
    cv::Vec3d awb_gains(1.0, 1.0, 1.0);
    if (cfg.enable_ae || cfg.enable_awb) {
      if (cfg.global_3a_lock && global_3a_.valid) {
        frame_dark = global_3a_.is_darkfield;
        if (cfg.enable_ae) ae_gain = global_3a_.ae_gain;
        if (cfg.enable_awb) awb_gains = global_3a_.awb_gains;
      } else {
        const auto probe = ProbeLinear3A(ensure_small_lin(), cfg.target_luma);
        frame_dark = probe.is_darkfield;
        const double cur_ae = cfg.enable_ae ? probe.ae_gain : 1.0;
        const cv::Vec3d cur_awb = cfg.enable_awb ? probe.awb_gains : cv::Vec3d(1.0, 1.0, 1.0);
        if (!ema_initialized_) {
          ema_ae_gain_ = cur_ae;
          ema_awb_gains_ = cur_awb;
          ema_initialized_ = true;
        } else {
          const double alpha = std::clamp(cfg.ema_alpha, 0.01, 1.0);
          if (std::abs(cur_ae - ema_ae_gain_) > 0.02) {
            ema_ae_gain_ = (1.0 - alpha) * ema_ae_gain_ + alpha * cur_ae;
          }
          for (int c = 0; c < 3; ++c) {
            if (std::abs(cur_awb[c] - ema_awb_gains_[c]) > 0.015) {
              ema_awb_gains_[c] = (1.0 - alpha) * ema_awb_gains_[c] + alpha * cur_awb[c];
            }
          }
        }
        ae_gain = ema_ae_gain_;
        awb_gains = ema_awb_gains_;
      }
    }
    gp.frame_is_darkfield = frame_dark ? 1 : 0;

    const double ev_scale = std::exp2(std::clamp(static_cast<double>(cfg.exposure_ev), -2.0, 2.0));
    const double temp = std::clamp(static_cast<double>(cfg.wb_temperature), -1.0, 1.0);
    const double tint = std::clamp(static_cast<double>(cfg.wb_tint), -1.0, 1.0);
    const double b_trim = (1.0 - 0.35 * temp) * (1.0 + 0.125 * tint);
    const double g_trim = (1.0 - 0.25 * tint);
    const double r_trim = (1.0 + 0.35 * temp) * (1.0 + 0.125 * tint);
    gp.gain_b = static_cast<float>(ae_gain * ev_scale * awb_gains[0] * b_trim);
    gp.gain_g = static_cast<float>(ae_gain * ev_scale * awb_gains[1] * g_trim);
    gp.gain_r = static_cast<float>(ae_gain * ev_scale * awb_gains[2] * r_trim);

    cv::Mat gpu_out;
    if (GpuAccelerator::Instance().RunSimpleIsp(bgr, gp, lsc_ptr, gpu_out)) {
      if (out_report) {
        IspRunReport rep;
        rep.ok = true;
        rep.total_ms =
            std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t_start)
                .count();
        int active_cnt = 0;
        for (const auto& st : stages_) {
          if (st->IsEnabled(cfg)) ++active_cnt;
        }
        const double share_ms = active_cnt > 0 ? (rep.total_ms / active_cnt) : 0.0;
        for (const auto& st : stages_) {
          const bool ex = st->IsEnabled(cfg);
          rep.stage_timings.push_back({st->Name(), ex ? share_ms : 0.0, ex});
        }
        *out_report = std::move(rep);
      }
      return gpu_out;
    }
  }

  // CPU fallback path (also used for per-stage debug dumps and virtual Rheinberg/Focus Peaking).
  cv::Mat src_cpu = bgr;
  if (forward_warp_2x3 && forward_warp_2x3->rows == 2 && forward_warp_2x3->cols == 3) {
    cv::warpAffine(bgr, src_cpu, *forward_warp_2x3, bgr.size(), cv::INTER_LINEAR, cv::BORDER_REFLECT);
  }

  IspRunReport rep;
  IspFrameContext ctx;
  ctx.cfg = &cfg;
  ctx.global_3a = global_3a_.valid ? &global_3a_ : nullptr;
  ctx.scene_obs = scene_obs_.valid ? &scene_obs_ : nullptr;
  ctx.flat_gain_map_32f = flat_gain_map_32f_.empty() ? nullptr : &flat_gain_map_32f_;
  ctx.ema_initialized = &ema_initialized_;
  ctx.ema_ae_gain = &ema_ae_gain_;
  ctx.ema_awb_gains = &ema_awb_gains_;

  std::vector<std::pair<std::string, cv::Mat>> dumps;
  if (do_dump) {
    fs::create_directories(cfg.debug_dump_dir);
    dumps.emplace_back("00_input", src_cpu.clone());
    cv::imwrite(cfg.debug_dump_dir + "/00_input.png", src_cpu);
  }

  // Stage 0: Linearize 8-bit sRGB to linear light RGB (CV_32FC3).
  cv::Mat cur = SrgbToLinearRgb32F(src_cpu);

  for (const auto& stage : stages_) {
    const auto ts0 = std::chrono::steady_clock::now();
    IspStageTiming timing;
    timing.name = stage->Name();
    timing.executed = stage->IsEnabled(cfg);
    if (timing.executed) {
      cur = stage->Execute(cur, ctx);
    }
    timing.elapsed_ms =
        std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - ts0).count();
    rep.stage_timings.push_back(std::move(timing));

    if (do_dump) {
      cv::Mat vis = ToDisplayBgr(cur, stage->OutputDomain());
      cv::imwrite(cfg.debug_dump_dir + "/" + stage->Name() + ".png", vis);
      dumps.emplace_back(stage->Name(), std::move(vis));
    }
  }

  if (do_dump && !dumps.empty()) {
    cv::imwrite(cfg.debug_dump_dir + "/stage_strip.png", RenderStageStrip(dumps));
  }

  rep.ok = true;
  rep.total_ms =
      std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t_start).count();
  if (out_report) *out_report = std::move(rep);
  return cur;
}

}  // namespace openscopy
