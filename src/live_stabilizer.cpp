#include "openscopy/live_stabilizer.h"

#include <algorithm>
#include <cmath>

#include <opencv2/imgproc.hpp>

#include "openscopy/gpu_accelerator.h"

namespace openscopy {

LiveStabilizer::LiveStabilizer(StabilizerConfig cfg) : cfg_(cfg) {}

void LiveStabilizer::Reset() {
  prev_gray_small_.release();
  hann_window_.release();
  raw_trajectory_ = {0.0, 0.0};
  smooth_trajectory_ = {0.0, 0.0};
  initialized_ = false;
}

bool LiveStabilizer::ComputeWarp(const cv::Mat& bgr,
                                 cv::Mat& out_warp_2x3,
                                 cv::Point2d* out_shift,
                                 double* out_zoom) {
  if (bgr.empty()) return false;

  const double scale = std::min(1.0, 320.0 / static_cast<double>(std::max(bgr.cols, bgr.rows)));
  cv::Mat bgr_small, gray_small, gray_f;
  if (scale < 1.0) {
    cv::resize(bgr, bgr_small, cv::Size(), scale, scale, cv::INTER_AREA);
  } else {
    bgr_small = bgr;
  }
  cv::cvtColor(bgr_small, gray_small, cv::COLOR_BGR2GRAY);
  gray_small.convertTo(gray_f, CV_32F);

  const int max_shift_px =
      std::max(2, static_cast<int>(std::floor(cfg_.max_shift_fraction * std::min(bgr.cols, bgr.rows))));

  if (!initialized_ || prev_gray_small_.size() != gray_f.size()) {
    prev_gray_small_ = gray_f;
    cv::createHanningWindow(hann_window_, gray_f.size(), CV_32F);
    raw_trajectory_ = {0.0, 0.0};
    smooth_trajectory_ = {0.0, 0.0};
    initialized_ = true;
  } else {
    double response = 0.0;
    const cv::Point2d shift_s =
        cv::phaseCorrelate(prev_gray_small_, gray_f, hann_window_, &response);
    prev_gray_small_ = gray_f;

    // Ignore low-confidence spikes caused by sudden focus jumps or fast organism exit.
    if (response > 0.12) {
      const double dx = shift_s.x / scale;
      const double dy = shift_s.y / scale;
      if (std::abs(dx) <= max_shift_px && std::abs(dy) <= max_shift_px) {
        raw_trajectory_.x += dx;
        raw_trajectory_.y += dy;
      }
    }
    smooth_trajectory_.x =
        (1.0 - cfg_.smoothing_alpha) * smooth_trajectory_.x + cfg_.smoothing_alpha * raw_trajectory_.x;
    smooth_trajectory_.y =
        (1.0 - cfg_.smoothing_alpha) * smooth_trajectory_.y + cfg_.smoothing_alpha * raw_trajectory_.y;
  }

  const double corr_x = std::clamp(smooth_trajectory_.x - raw_trajectory_.x,
                                   -static_cast<double>(max_shift_px),
                                   static_cast<double>(max_shift_px));
  const double corr_y = std::clamp(smooth_trajectory_.y - raw_trajectory_.y,
                                   -static_cast<double>(max_shift_px),
                                   static_cast<double>(max_shift_px));
  if (out_shift) *out_shift = {corr_x, corr_y};

  // Fuse translation compensation and isotropic center crop into one warpAffine pass.
  const double crop_frac = std::min(0.15, cfg_.max_shift_fraction);
  const double zoom = 1.0 / std::max(0.5, 1.0 - 2.0 * crop_frac);
  const double cx = bgr.cols * 0.5;
  const double cy = bgr.rows * 0.5;
  const double tx = cx - zoom * (cx - corr_x);
  const double ty = cy - zoom * (cy - corr_y);

  out_warp_2x3 = (cv::Mat_<double>(2, 3) << zoom, 0.0, tx, 0.0, zoom, ty);
  if (out_zoom) *out_zoom = zoom;
  return true;
}

StabilizedFrame LiveStabilizer::Process(const cv::Mat& bgr) {
  StabilizedFrame out;
  cv::Mat warp;
  if (!ComputeWarp(bgr, warp, &out.applied_shift, &out.zoom_factor)) {
    return out;
  }
  if (!GpuAccelerator::Instance().WarpAffineBgr(bgr, warp, out.bgr, false, true)) {
    cv::warpAffine(bgr, out.bgr, warp, bgr.size(), cv::INTER_LINEAR, cv::BORDER_REFLECT);
  }
  return out;
}

}  // namespace openscopy
