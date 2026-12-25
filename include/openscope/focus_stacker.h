#pragma once

#include <functional>
#include <string>
#include <vector>

#include <opencv2/core.hpp>

namespace openscope {

enum class FusionMode {
  kPMax = 0,  // Multi-scale Laplacian energy max (best for thin filaments / overlapping structures).
  kDMap = 1,  // Depth-map guided smooth blend (lowest noise for continuous surfaces).
};

struct FocusStackConfig {
  int max_frames = 25;
  bool align_frames = true;
  bool enable_photometric_norm = true;
  bool enable_micro_motion_compensation = true;
  bool auto_crop_valid_roi = true;
  FusionMode fusion_mode = FusionMode::kPMax;
  // Low-pass 4x4 block residual gate for contiguous static segment detection.
  double max_alignment_residual = 0.08;
  // Optical flow micro-drift compensation and inconsistent motion lock thresholds (pixels).
  double micro_flow_max_px = 6.0;
  double motion_lock_threshold_px = 10.0;
  double max_motion_lock_ratio = 0.35;
  int pyramid_levels = 5;
  int min_frame_stride = 1;
  double trim_start_sec = 0.0;
  double trim_end_sec = 0.0;
  std::string debug_dump_dir;
};

struct FocusStackResult {
  cv::Mat fused_bgr;
  cv::Mat best_single_bgr;
  cv::Mat depth_map_vis;
  cv::Mat motion_mask_vis;
  int total_frames_read = 0;
  int keyframes_selected = 0;
  int blur_frames_dropped = 0;
  bool fallback_triggered = false;
  double motion_locked_ratio = 0.0;
  double sharpness_best_single = 0.0;
  double sharpness_stacked = 0.0;
  double sharpness_gain = 1.0;
  double elapsed_ms = 0.0;
  cv::Rect valid_roi;
  std::string note;
};

class FocusStacker {
 public:
  using FramePreprocessFn = std::function<cv::Mat(const cv::Mat&, int64_t)>;

  static FocusStackResult StackFrames(const std::vector<cv::Mat>& frames,
                                      const FocusStackConfig& cfg = {});

  static FocusStackResult StackVideo(const std::string& video_path,
                                     const FocusStackConfig& cfg = {},
                                     FramePreprocessFn pre_fn = nullptr);

  // Measures mean local sharpness across spatial tiles to quantify DOF extension.
  static double ComputeTiledSharpness(const cv::Mat& bgr, int grid_x = 4, int grid_y = 4);
};

}  // namespace openscope
