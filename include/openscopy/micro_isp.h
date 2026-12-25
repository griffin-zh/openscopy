#pragma once

#include <optional>
#include <string>

#include <opencv2/core.hpp>

namespace openscopy {

struct EyepieceCrop {
  cv::Rect roi;
  cv::Point2f center;
  float radius = 0.0f;
  bool valid = false;
};

struct IspConfig {
  bool enable_blind_flat_field = false;
  bool enable_auto_white_balance = false;
  bool enable_darkfield_denoise = false;
  bool enable_focus_peaking = false;
  double peaking_threshold = 35.0;
};

class MicroIsp {
 public:
  // Rejects sample-contaminated flat references so correction never inverts contrast.
  bool SetFlatFieldReference(const cv::Mat& flat_bgr, std::string* error_msg = nullptr);
  bool HasFlatFieldReference() const;
  void ClearFlatFieldReference();

  static EyepieceCrop DetectEyepieceCircle(const cv::Mat& bgr);
  static cv::Mat CropFrame(const cv::Mat& bgr, const EyepieceCrop& crop);

  // Computes composite focus metric (Laplacian variance + Tenengrad energy).
  static double ComputeSharpness(const cv::Mat& bgr);

  cv::Mat Process(const cv::Mat& bgr, const IspConfig& cfg) const;

 private:
  static cv::Mat ApplyBlindFlatField(const cv::Mat& bgr);
  static cv::Mat ApplyAutoWhiteBalance(const cv::Mat& bgr);
  static cv::Mat ApplyDarkfieldDenoise(const cv::Mat& bgr);
  static cv::Mat OverlayFocusPeaking(const cv::Mat& bgr, double threshold);

  cv::Mat flat_gain_map_32f_;  // Precomputed target_mean / smoothed_flat_bgr.
};

}  // namespace openscopy
