#include "openscopy/isp_color_tone.h"

#include <opencv2/imgproc.hpp>

#include "gtm_base_function.h"
#include "gtm_brightness.h"
#include "gtm_data.h"

namespace openscopy {

namespace {

// Wyszecki & Stiles blackbody locus table ported from dng_temperature.cpp.
struct RuvtEntry {
  double r;
  double u;
  double v;
  double t;
};

constexpr RuvtEntry kPlanckTempTable[31] = {
    {0, 0.18006, 0.26352, -0.24341},   {10, 0.18066, 0.26589, -0.25479},
    {20, 0.18133, 0.26846, -0.26876},  {30, 0.18208, 0.27119, -0.28539},
    {40, 0.18293, 0.27407, -0.30470},  {50, 0.18388, 0.27709, -0.32675},
    {60, 0.18494, 0.28021, -0.35156},  {70, 0.18611, 0.28342, -0.37915},
    {80, 0.18740, 0.28668, -0.40955},  {90, 0.18880, 0.28997, -0.44278},
    {100, 0.19032, 0.29326, -0.47888}, {125, 0.19462, 0.30141, -0.58204},
    {150, 0.19962, 0.30921, -0.70471}, {175, 0.20525, 0.31647, -0.84901},
    {200, 0.21142, 0.32312, -1.01820}, {225, 0.21807, 0.32909, -1.21680},
    {250, 0.22511, 0.33439, -1.45120}, {275, 0.23247, 0.33904, -1.72980},
    {300, 0.24010, 0.34308, -2.06370}, {325, 0.24702, 0.34655, -2.46810},
    {350, 0.25591, 0.34951, -2.96410}, {375, 0.26400, 0.35200, -3.58140},
    {400, 0.27218, 0.35407, -4.36330}, {425, 0.28039, 0.35577, -5.37620},
    {450, 0.28863, 0.35714, -6.72620}, {475, 0.29685, 0.35823, -8.59550},
    {500, 0.30505, 0.35907, -11.3240}, {525, 0.31320, 0.35968, -15.6280},
    {550, 0.32129, 0.36011, -23.3250}, {575, 0.32931, 0.36038, -40.7700},
    {600, 0.33724, 0.36051, -116.450},
};

cv::Vec2d MiredAndTintToXY(double mired, double uv_offset) {
  const double r = std::clamp(mired, 5.0, 595.0);
  for (int idx = 0; idx <= 29; ++idx) {
    if (r < kPlanckTempTable[idx + 1].r || idx == 29) {
      const double span = kPlanckTempTable[idx + 1].r - kPlanckTempTable[idx].r;
      const double f = (kPlanckTempTable[idx + 1].r - r) / std::max(span, 1e-9);
      double u = kPlanckTempTable[idx].u * f + kPlanckTempTable[idx + 1].u * (1.0 - f);
      double v = kPlanckTempTable[idx].v * f + kPlanckTempTable[idx + 1].v * (1.0 - f);

      double uu1 = 1.0, vv1 = kPlanckTempTable[idx].t;
      double uu2 = 1.0, vv2 = kPlanckTempTable[idx + 1].t;
      const double l1 = std::hypot(uu1, vv1);
      const double l2 = std::hypot(uu2, vv2);
      uu1 /= l1;
      vv1 /= l1;
      uu2 /= l2;
      vv2 /= l2;

      double uu3 = uu1 * f + uu2 * (1.0 - f);
      double vv3 = vv1 * f + vv2 * (1.0 - f);
      const double l3 = std::max(1e-9, std::hypot(uu3, vv3));
      u += (uu3 / l3) * uv_offset;
      v += (vv3 / l3) * uv_offset;

      const double denom = u - 4.0 * v + 2.0;
      return {1.5 * u / denom, v / denom};
    }
  }
  return {0.3127, 0.3290};
}

cv::Vec3d XYToXYZ(const cv::Vec2d& xy) {
  const double y = std::max(1e-6, xy[1]);
  return {xy[0] / y, 1.0, (1.0 - xy[0] - xy[1]) / y};
}

constexpr int kAcr3InvSize = 2048;

const std::array<float, kAcr3InvSize + 1>& GetAcr3InverseLut() {
  static const auto kLut = []() {
    std::array<float, kAcr3InvSize + 1> arr{};
    for (int i = 0; i <= kAcr3InvSize; ++i) {
      const double y = static_cast<double>(i) / static_cast<double>(kAcr3InvSize);
      arr[i] = static_cast<float>(dng_gtm::acr3_evaluate_inverse(y));
    }
    return arr;
  }();
  return kLut;
}

}  // namespace

WbMatrix3x3 ComputePlanckBradfordWbMatrix(float wb_temperature,
                                          float wb_tint,
                                          const cv::Vec3d& awb_bgr_gains) {
  const double temp = std::clamp(static_cast<double>(wb_temperature), -1.0, 1.0);
  const double tint = std::clamp(static_cast<double>(wb_tint), -1.0, 1.0);

  const double gb = std::max(0.05, awb_bgr_gains[0]);
  const double gg = std::max(0.05, awb_bgr_gains[1]);
  const double gr = std::max(0.05, awb_bgr_gains[2]);
  const bool awb_neutral = (std::abs(gb - 1.0) < 1e-4 && std::abs(gg - 1.0) < 1e-4 &&
                            std::abs(gr - 1.0) < 1e-4);
  if (awb_neutral && std::abs(temp) < 1e-4 && std::abs(tint) < 1e-4) {
    return WbMatrix3x3{};
  }

  // Normalize AWB gains by BT.709 luminance so white balance never hijacks exposure.
  const double awb_luma = std::max(1e-6, 0.2126729 * gr + 0.7151522 * gg + 0.0721750 * gb);
  const cv::Matx33d awb_diag(gr / awb_luma, 0.0, 0.0,
                             0.0, gg / awb_luma, 0.0,
                             0.0, 0.0, gb / awb_luma);

  cv::Matx33d adapt = cv::Matx33d::eye();
  if (std::abs(temp) >= 1e-4 || std::abs(tint) >= 1e-4) {
    const cv::Matx33d srgb_to_xyz(0.4124564, 0.3575761, 0.1804375,
                                  0.2126729, 0.7151522, 0.0721750,
                                  0.0193339, 0.1191920, 0.9503041);
    const cv::Matx33d xyz_to_srgb = srgb_to_xyz.inv();
    const cv::Matx33d bradford(0.8951, 0.2664, -0.1614,
                               -0.7502, 1.7135, 0.0367,
                               0.0389, -0.0685, 1.0296);
    const cv::Matx33d bradford_inv = bradford.inv();

    constexpr double kRefMired = 1.0e6 / 6500.0;
    const cv::Vec3d xyz_ref = XYToXYZ(MiredAndTintToXY(kRefMired, 0.0));
    const cv::Vec3d xyz_dst = XYToXYZ(MiredAndTintToXY(kRefMired + temp * 115.0, tint * 0.030));

    const cv::Vec3d lms_ref = bradford * xyz_ref;
    const cv::Vec3d lms_dst = bradford * xyz_dst;
    const cv::Matx33d cone_scale(lms_dst[0] / std::max(1e-6, lms_ref[0]), 0.0, 0.0,
                                 0.0, lms_dst[1] / std::max(1e-6, lms_ref[1]), 0.0,
                                 0.0, 0.0, lms_dst[2] / std::max(1e-6, lms_ref[2]));
    adapt = xyz_to_srgb * bradford_inv * cone_scale * bradford * srgb_to_xyz;

    // Anchor neutral gray luminance strictly to 1.0 across the full Temp/Tint range.
    const cv::Vec3d neutral_out = adapt * cv::Vec3d(1.0, 1.0, 1.0);
    const double y_out =
        0.2126729 * neutral_out[0] + 0.7151522 * neutral_out[1] + 0.0721750 * neutral_out[2];
    if (y_out > 1e-6) {
      adapt = adapt * (1.0 / y_out);
    }
  }

  const cv::Matx33d total = adapt * awb_diag;
  WbMatrix3x3 out;
  out.is_identity = false;
  for (int r = 0; r < 3; ++r) {
    for (int c = 0; c < 3; ++c) {
      out.m[r * 3 + c] = static_cast<float>(total(r, c));
    }
  }
  return out;
}

GtmSceneStats ComputeGtmSceneStatsFromLinearBgr(const cv::Mat& lin_bgr, float exp_gain) {
  GtmSceneStats stats;
  if (lin_bgr.empty() || lin_bgr.type() != CV_32FC3) return stats;

  cv::Mat small;
  const double sc = std::min(1.0, 160.0 / static_cast<double>(std::max(lin_bgr.cols, lin_bgr.rows)));
  if (sc < 1.0) {
    cv::resize(lin_bgr, small, cv::Size(), sc, sc, cv::INTER_AREA);
  } else {
    small = lin_bgr;
  }

  const auto& inv_lut = GetAcr3InverseLut();
  constexpr int kBins = 256;
  std::array<int, kBins> hist{};
  int total = 0;
  int shadow_cnt = 0;
  double sum = 0.0;
  double sum_sq = 0.0;

  for (int y = 0; y < small.rows; ++y) {
    const auto* row = small.ptr<cv::Vec3f>(y);
    for (int x = 0; x < small.cols; ++x) {
      const float lum = std::clamp(
          (0.0722f * row[x][0] + 0.7152f * row[x][1] + 0.2126f * row[x][2]) * exp_gain,
          0.0f, 1.0f);
      const float pos = lum * static_cast<float>(kAcr3InvSize);
      const int i0 = std::min(static_cast<int>(pos), kAcr3InvSize - 1);
      const float x_pre = inv_lut[i0] + (pos - static_cast<float>(i0)) * (inv_lut[i0 + 1] - inv_lut[i0]);

      if (x_pre < static_cast<float>(dng_gtm::kBlacksShadowThreshold)) {
        ++shadow_cnt;
      }
      const int bin = std::clamp(static_cast<int>(x_pre * (kBins - 1) + 0.5f), 0, kBins - 1);
      ++hist[bin];
      sum += x_pre;
      sum_sq += static_cast<double>(x_pre) * static_cast<double>(x_pre);
      ++total;
    }
  }
  if (total <= 0) return stats;

  stats.mean = std::clamp(sum / total, 0.0, 1.0);
  const double var = std::max(0.0, (sum_sq / total) - stats.mean * stats.mean);
  stats.stdev = std::sqrt(var);
  stats.shadow10 = static_cast<double>(shadow_cnt) / static_cast<double>(total);

  auto percentile_from_hist = [&](double q) {
    const int target = std::max(1, static_cast<int>(std::ceil(q * total)));
    int acc = 0;
    for (int b = 0; b < kBins; ++b) {
      acc += hist[b];
      if (acc >= target) {
        return (static_cast<double>(b) + 0.5) / static_cast<double>(kBins);
      }
    }
    return 1.0;
  };
  stats.p95_pre = std::clamp(percentile_from_hist(0.95), 0.02, 1.0);
  stats.p98 = std::clamp(percentile_from_hist(0.98), 0.02, 1.0);
  return stats;
}

GtmLut1D BuildOutputReferredGtmLut(float contrast,
                                   float whites,
                                   float blacks,
                                   const GtmSceneStats& stats) {
  GtmLut1D out;
  const double c = std::clamp(static_cast<double>(contrast), -100.0, 100.0);
  const double w = std::clamp(static_cast<double>(whites), -100.0, 100.0);
  const double b = std::clamp(static_cast<double>(blacks), -100.0, 100.0);

  if (std::abs(c) < 1e-3 && std::abs(w) < 1e-3 && std::abs(b) < 1e-3) {
    out.is_identity = true;
    for (int i = 0; i <= kGtmLutSize; ++i) {
      out.table[i] = static_cast<float>(i) / static_cast<float>(kGtmLutSize);
    }
    return out;
  }

  dng_gtm::scene_stats gs;
  gs.p98 = stats.p98;
  gs.mean = stats.mean;
  gs.p95Pre = stats.p95_pre;
  gs.shadow10 = stats.shadow10;
  gs.stdev = stats.stdev;

  const dng_gtm::curve gtm_curve(c, w, b, gs, false);
  out.is_identity = false;
  float prev = 0.0f;
  for (int i = 0; i <= kGtmLutSize; ++i) {
    const double y_in = static_cast<double>(i) / static_cast<double>(kGtmLutSize);
    const double x_pre = dng_gtm::acr3_evaluate_inverse(y_in);
    const float y_out = static_cast<float>(gtm_curve.Evaluate(x_pre));
    prev = std::max(prev, std::clamp(y_out, 0.0f, 1.0f));
    out.table[i] = prev;
  }
  return out;
}

}  // namespace openscopy
