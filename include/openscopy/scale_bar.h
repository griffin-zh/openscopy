#pragma once

#include <string>

#include <opencv2/core.hpp>

namespace openscopy {

struct CalibrationProfile {
  double um_per_pixel = 0.0;  // <= 0 means uncalibrated; scale bar is suppressed.
  double zoom_factor = 1.0;   // Effective uniform crop zoom (e.g. from stabilizer).
  std::string objective_label;
  std::string illumination_label;
};

struct ScaleBarLayout {
  bool valid = false;
  double bar_um = 0.0;
  int bar_pixels = 0;
  std::string label;
};

class ScaleBar {
 public:
  static ScaleBarLayout ComputeLayout(const CalibrationProfile& profile, int image_width);
  static cv::Mat DrawOverlay(const cv::Mat& bgr, const CalibrationProfile& profile);
};

}  // namespace openscopy
