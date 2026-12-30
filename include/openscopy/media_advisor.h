#pragma once

#include <array>
#include <cstdint>
#include <map>
#include <string>
#include <vector>

#include "openscopy/micro_isp.h"
#include "openscopy/micro_recognizer.h"

namespace openscopy {

enum class ActionTier {
  kRecommended = 0,
  kAvailable = 1,
  kLocked = 2,
};

struct ActionRecipe {
  std::string action_id;  // quick_enhance | focus_stack | timelapse | bio_recognize | measure_scale
  ActionTier tier = ActionTier::kAvailable;
  int score = 0;  // Higher ranks first within the same tier.
  std::string title_zh;
  std::string reason_zh;
  std::string unlock_tip_zh;
  std::string title_en;
  std::string reason_en;
  std::string unlock_tip_en;

  // Ready-to-execute preset parameters derived from triage.
  std::string isp_preset = "brightfield";
  bool auto_crop = false;
  bool stabilize = false;
  int fusion_mode = 0;  // 0 = PMax, 1 = DMap
  std::string timelapse_mode = "window_avg";
  std::string timelapse_stab = "smooth";
};

struct HealthWarning {
  std::string code;  // low_sharpness | overexposed | mostly_artifacts | uncalibrated
  std::string title_zh;
  std::string tip_zh;
  std::string title_en;
  std::string tip_en;
};

// Causal ordered pipeline plan computed in C++ so UI shells never guess stage ordering.
struct OrderedPipelinePlan {
  bool auto_crop_eyepiece = false;
  std::string recon_mode = "none";  // none | stabilize | focus_stack | timelapse
  int stack_fusion_mode = 0;        // 0 = PMax, 1 = DMap
  int stack_max_frames = 20;
  std::string timelapse_mode = "window_avg";
  std::string timelapse_stab = "smooth";
  double timelapse_target_sec = 10.0;
  bool enable_visual_isp = true;
  std::string isp_preset = "brightfield";
  bool enable_ai_recognize = false;
  std::string plan_summary_zh;
  std::vector<std::string> step_labels_zh;
  std::string plan_summary_en;
  std::vector<std::string> step_labels_en;
};

struct MediaAdviseOptions {
  std::string model_dir;
  std::string preview_dir;
  double um_per_pixel = 0.0;
  int max_sample_frames = 24;
  int ml_sample_frames = 3;
  DevicePreference device_pref = DevicePreference::kAuto;
  // Optional shared preloaded pipeline to avoid session creation overhead on repeated imports.
  MicroPipeline* shared_pipeline = nullptr;
};

struct MediaTriageReport {
  bool ok = false;
  std::string error;
  std::string input_path;
  std::string media_type;  // video | image | image_sequence

  int width = 0;
  int height = 0;
  double fps = 0.0;
  int64_t frame_count = 0;
  double duration_sec = 0.0;
  int sampled_frames = 0;

  // 8-dimension diagnostic metrics.
  bool eyepiece_detected = false;
  cv::Rect eyepiece_roi;
  bool is_darkfield = false;
  bool is_low_contrast = false;
  double g3a_ae_gain = 1.0;
  std::array<double, 3> g3a_awb_gains = {1.0, 1.0, 1.0};
  double gtm_p98 = 0.50;
  double gtm_mean = 0.25;
  double gtm_p95_pre = 0.50;
  double gtm_shadow10 = 0.0;
  double gtm_stdev = 0.15;
  double color_cast_strength = 0.0;
  double vignette_drop = 0.0;
  double flicker_dl = 0.0;
  double clipped_ratio = 0.0;
  double max_sharpness = 0.0;
  double mean_sharpness = 0.0;
  double lp_drift = 0.0;
  double lp_struct_corr = 0.0;
  double phase_resp_med = 0.0;
  double z_sweep_gain = 1.0;
  double jitter_px = 0.0;
  double max_drift_px = 0.0;
  bool calibrated = false;
  double um_per_pixel = 0.0;

  bool ml_executed = false;
  std::string ml_provider;
  int detected_bio_count = 0;
  int detected_artifact_count = 0;
  double artifact_ratio = 0.0;
  bool fast_moving_bio = false;
  std::vector<std::string> top_classes;
  std::vector<std::string> top_classes_zh;

  std::string recommended_isp_preset = "brightfield";
  std::string summary_zh;
  std::string summary_en;
  std::string preview_raw_path;
  std::string preview_enhanced_path;
  std::string preview_annotated_path;

  std::vector<ActionRecipe> recipes;
  std::vector<HealthWarning> warnings;
  std::vector<double> sharpness_curve;  // Normalized [0, 1] sharpness across sampled frames.
  OrderedPipelinePlan pipeline_plan;
  double elapsed_ms = 0.0;

  std::string ToJson() const;
};

class MediaAdvisor {
 public:
  static MediaTriageReport Analyze(const std::string& input_path_utf8,
                                   const MediaAdviseOptions& opts = {});
};

}  // namespace openscopy
