#pragma once

#include <opencv2/core.hpp>

namespace openscopy {

struct StabilizerConfig {
  double smoothing_alpha = 0.15;
  double max_shift_fraction = 0.06;
  bool lock_uniform_scale = true;
};

struct StabilizedFrame {
  cv::Mat bgr;
  cv::Point2d applied_shift{0.0, 0.0};
  // Exact uniform crop scale factor so ScaleBar stays accurate within <= 1 px.
  double zoom_factor = 1.0;
};

class LiveStabilizer {
 public:
  explicit LiveStabilizer(StabilizerConfig cfg = {});

  void Reset();
  // Computes 2x3 forward similarity warp & zoom without warping full-res pixels (for fused GPU ISP).
  bool ComputeWarp(const cv::Mat& bgr,
                   cv::Mat& out_warp_2x3,
                   cv::Point2d* out_shift = nullptr,
                   double* out_zoom = nullptr);
  StabilizedFrame Process(const cv::Mat& bgr);

 private:
  StabilizerConfig cfg_;
  cv::Mat prev_gray_small_;
  cv::Mat hann_window_;
  cv::Point2d raw_trajectory_{0.0, 0.0};
  cv::Point2d smooth_trajectory_{0.0, 0.0};
  bool initialized_ = false;
};

}  // namespace openscopy
