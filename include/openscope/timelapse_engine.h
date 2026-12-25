#pragma once

#include <functional>
#include <string>
#include <vector>

#include <opencv2/core.hpp>

#include "openscope/scale_bar.h"

namespace openscope {

enum class TimelapseSamplingMode {
  kStride = 0,     // Fast uniform frame skipping.
  kWindowAvg = 1,  // Temporal frame averaging per output slot (suppresses high-ISO noise).
  kAdaptive = 2,   // Activity-adaptive time-warp (speeds up idle spans, slows bursts).
};

enum class TimelapseStabMode {
  kOff = 0,         // Disable geometric stabilization.
  kLock = 1,        // Fixed-stage 5-patch spatial rigidity lock (safe for migrating cells).
  kSmoothPath = 2,  // 4-DOF (tx, ty, rot, log-scale) camera trajectory smoothing.
};

struct TimelapseConfig {
  TimelapseSamplingMode sampling_mode = TimelapseSamplingMode::kWindowAvg;
  double target_duration_sec = 10.0;
  double output_fps = 24.0;
  // Physical interval between consecutive frames for image sequences (seconds); <=0 uses video FPS.
  double capture_interval_sec = 0.0;
  int window_avg_frames = 4;

  // Stage 2: Photometric (EV-domain) & Chromatic (CIE Lab) temporal smoothing.
  bool enable_deflicker = true;
  int deflicker_window = 15;
  bool enable_color_smooth = true;
  int color_smooth_window = 31;

  // Stage 3: Geometric trajectory stabilization & smooth logarithmic push-pull zoom.
  bool enable_drift_lock = true;  // Legacy master switch; false forces TimelapseStabMode::kOff.
  TimelapseStabMode stab_mode = TimelapseStabMode::kLock;
  int stab_smooth_window = 25;
  double max_drift_fraction = 0.08;

  // Active smooth zoom (logarithmic scale interpolation + optional cubic ease-in-out).
  double zoom_start = 1.0;
  double zoom_end = 1.0;
  double zoom_anchor_x = 0.5;  // Normalized [0, 1] zoom lock anchor.
  double zoom_anchor_y = 0.5;
  bool zoom_ease_in_out = true;

  bool enable_auto_crop_eyepiece = false;
  bool enable_blind_flat_field = false;
  bool enable_auto_white_balance = false;
  bool show_timecode_hud = true;
  double trim_start_sec = 0.0;
  double trim_end_sec = 0.0;
  CalibrationProfile calibration;
  std::string preview_compare_path;
  std::string debug_dump_dir;
};

struct TimelapseResult {
  bool ok = false;
  int input_frames = 0;
  int output_frames = 0;
  double physical_duration_sec = 0.0;
  double output_duration_sec = 0.0;
  double effective_speedup = 1.0;
  double flicker_before = 0.0;       // Mean frame-to-frame Lab L* delta before smoothing.
  double flicker_after = 0.0;
  double color_jitter_before = 0.0;  // Mean frame-to-frame Lab chromaticity delta (sqrt(da^2+db^2)).
  double color_jitter_after = 0.0;
  double max_drift_px = 0.0;
  double traj_jitter_before = 0.0;   // Mean 2nd-derivative trajectory acceleration (px) before stab.
  double traj_jitter_after = 0.0;
  double zoom_factor = 1.0;          // Base stabilization crop zoom (or mid-frame zoom).
  double min_zoom_factor = 1.0;
  double max_zoom_factor = 1.0;
  double elapsed_ms = 0.0;
  std::string note;
};

class TimelapseEngine {
 public:
  using FramePreprocessFn = std::function<cv::Mat(const cv::Mat&, int64_t)>;

  // Processes either a raw long video file (MP4/MOV) or a folder of sequential frames (.tif/.png/.jpg).
  static TimelapseResult ProcessPath(const std::string& input_path,
                                     const std::string& output_video_path,
                                     const TimelapseConfig& cfg = {},
                                     FramePreprocessFn pre_fn = nullptr);

  // In-memory entry point used by unit tests and custom frame buffers.
  static std::vector<cv::Mat> ProcessFrameSequence(const std::vector<cv::Mat>& frames,
                                                   const std::vector<double>& timestamps_sec,
                                                   const TimelapseConfig& cfg,
                                                   TimelapseResult* out_report = nullptr);

  static std::string FormatPhysicalTime(double seconds, double total_span_seconds);
};

}  // namespace openscope
