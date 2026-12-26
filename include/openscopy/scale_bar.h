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

struct TiffCalibrationProbe {
  bool ok = false;
  bool has_imagej_um = false;
  int width = 0;
  int height = 0;
  int bits_per_sample = 0;
  int samples_per_pixel = 0;
  double x_pixels_per_unit = 0.0;
  double y_pixels_per_unit = 0.0;
  double um_per_pixel = 0.0;
  std::string description;
};

struct EdgeSnapResult {
  bool snapped = false;
  cv::Point2d snapped_px{0.0, 0.0};
  double edge_strength = 0.0;
};

class ScaleBar {
 public:
  static ScaleBarLayout ComputeLayout(const CalibrationProfile& profile, int image_width);
  static cv::Mat DrawOverlay(const cv::Mat& bgr, const CalibrationProfile& profile);

  // Writes a lossless Baseline TIFF embedding ImageJ spatial micron tags when calibrated.
  static bool WriteCalibratedTiff(const cv::Mat& image,
                                  const std::string& utf8_output_path,
                                  const CalibrationProfile& profile,
                                  std::string* err = nullptr);

  // Parses Baseline TIFF IFD tags to verify spatial calibration without external headers.
  static TiffCalibrationProbe ProbeTiffCalibration(const std::string& utf8_path);

  // Refines a cursor click to the strongest local edge within radius_px at subpixel accuracy.
  static EdgeSnapResult SnapEdgeSubpixel(const cv::Mat& bgr_or_gray,
                                         cv::Point2d query_px,
                                         int radius_px = 10);
};

}  // namespace openscopy
