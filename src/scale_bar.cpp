#include "openscopy/scale_bar.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <iomanip>
#include <sstream>

#include <opencv2/imgproc.hpp>

namespace openscopy {

ScaleBarLayout ScaleBar::ComputeLayout(const CalibrationProfile& profile, int image_width) {
  ScaleBarLayout layout;
  if (profile.um_per_pixel <= 0.0 || image_width <= 0) {
    return layout;
  }

  const double zoom = std::max(profile.zoom_factor, 1e-6);
  const double effective_um_per_px = profile.um_per_pixel / zoom;
  const double target_um = static_cast<double>(image_width) * 0.15 * effective_um_per_px;

  static constexpr std::array<double, 13> kNiceStepsUm = {
      0.5, 1.0, 2.0, 5.0, 10.0, 20.0, 50.0, 100.0, 200.0, 500.0, 1000.0, 2000.0, 5000.0};

  double chosen_um = kNiceStepsUm.front();
  double best_ratio = 1e9;
  for (double step : kNiceStepsUm) {
    const double ratio = std::abs(std::log(step / std::max(target_um, 1e-6)));
    if (ratio < best_ratio) {
      best_ratio = ratio;
      chosen_um = step;
    }
  }

  const int px = static_cast<int>(std::lround(chosen_um / effective_um_per_px));
  if (px < 8 || px >= image_width / 2) {
    return layout;
  }

  std::ostringstream oss;
  if (chosen_um >= 1000.0) {
    oss << std::fixed << std::setprecision(chosen_um == std::floor(chosen_um) ? 0 : 1)
        << (chosen_um / 1000.0) << " mm";
  } else if (chosen_um < 1.0) {
    oss << std::fixed << std::setprecision(1) << chosen_um << " um";
  } else {
    oss << static_cast<int>(std::lround(chosen_um)) << " um";
  }

  layout.valid = true;
  layout.bar_um = chosen_um;
  layout.bar_pixels = px;
  layout.label = oss.str();
  return layout;
}

cv::Mat ScaleBar::DrawOverlay(const cv::Mat& bgr, const CalibrationProfile& profile) {
  if (bgr.empty()) return {};
  const auto layout = ComputeLayout(profile, bgr.cols);
  cv::Mat out = bgr.clone();

  const double font_scale = std::clamp(bgr.cols / 1280.0 * 0.65, 0.45, 1.1);
  const int thickness = std::max(1, static_cast<int>(std::round(font_scale * 2.2)));
  const int margin = std::max(12, bgr.cols / 45);

  if (layout.valid) {
    int baseline = 0;
    const cv::Size txt_sz =
        cv::getTextSize(layout.label, cv::FONT_HERSHEY_SIMPLEX, font_scale, thickness, &baseline);
    const int bar_h = std::max(4, bgr.rows / 140);
    const int pad = 10;
    const int box_w = std::max(layout.bar_pixels, txt_sz.width) + pad * 2;
    const int box_h = txt_sz.height + bar_h + pad * 2 + 8;
    const cv::Rect badge(std::max(0, bgr.cols - margin - box_w),
                         std::max(0, bgr.rows - margin - box_h),
                         std::min(box_w, bgr.cols),
                         std::min(box_h, bgr.rows));

    cv::Mat roi = out(badge);
    cv::Mat dark(roi.size(), roi.type(), cv::Scalar(15, 15, 15));
    cv::addWeighted(dark, 0.65, roi, 0.35, 0.0, roi);

    const int bar_x0 = badge.x + (badge.width - layout.bar_pixels) / 2;
    const int bar_y0 = badge.y + badge.height - pad - bar_h;
    cv::rectangle(out, cv::Rect(bar_x0, bar_y0, layout.bar_pixels, bar_h),
                  cv::Scalar(255, 255, 255), cv::FILLED);

    const int txt_x = badge.x + (badge.width - txt_sz.width) / 2;
    const int txt_y = bar_y0 - 6;
    cv::putText(out, layout.label, cv::Point(txt_x, txt_y), cv::FONT_HERSHEY_SIMPLEX, font_scale,
                cv::Scalar(255, 255, 255), thickness, cv::LINE_AA);
  }

  // Draw optional optics metadata tag on bottom-left.
  std::string meta;
  if (!profile.objective_label.empty()) meta += profile.objective_label;
  if (!profile.illumination_label.empty()) {
    if (!meta.empty()) meta += " | ";
    meta += profile.illumination_label;
  }
  if (!meta.empty()) {
    int baseline = 0;
    const cv::Size sz =
        cv::getTextSize(meta, cv::FONT_HERSHEY_SIMPLEX, font_scale * 0.85, thickness, &baseline);
    const int pad = 8;
    const cv::Rect badge(margin,
                         std::max(0, bgr.rows - margin - sz.height - pad * 2),
                         std::min(sz.width + pad * 2, bgr.cols - margin),
                         std::min(sz.height + pad * 2, bgr.rows));
    cv::Mat roi = out(badge);
    cv::Mat dark(roi.size(), roi.type(), cv::Scalar(15, 15, 15));
    cv::addWeighted(dark, 0.60, roi, 0.40, 0.0, roi);
    cv::putText(out, meta, cv::Point(badge.x + pad, badge.y + badge.height - pad),
                cv::FONT_HERSHEY_SIMPLEX, font_scale * 0.85, cv::Scalar(240, 240, 240), thickness,
                cv::LINE_AA);
  }

  return out;
}

}  // namespace openscopy
