#pragma once

#include <memory>
#include <string>
#include <utility>
#include <vector>

#include <opencv2/core.hpp>

#include "openscopy/isp_color_tone.h"

namespace openscopy {

struct EyepieceCrop {
  cv::Rect roi;
  cv::Point2f center;
  float radius = 0.0f;
  bool valid = false;
};

// Lightweight legacy option bundle routed through MicroIsp::ProcessFrame.
struct IspConfig {
  bool enable_blind_flat_field = false;
  bool enable_auto_white_balance = false;
  bool enable_darkfield_denoise = false;
  bool enable_focus_peaking = false;
  double peaking_threshold = 35.0;
};

enum class IspPreset {
  kCustom = 0,
  kBrightfieldClean = 1,
  kPseudoPhase = 2,
  kDarkfieldCrisp = 3,
  kVirtualRheinberg = 4,
  kVirtualGfp = 5,
};

enum class IspDomain {
  kLinearRgb = 0,
  kYCrCb = 1,
  kBgrDisplay = 2,
};

struct Global3AStats {
  bool valid = false;
  bool is_darkfield = false;
  double ae_gain = 1.0;
  cv::Vec3d awb_gains = {1.0, 1.0, 1.0};  // Linear-domain BGR multipliers.
  double measured_luma = 0.0;
  float cac_r_scale = 1.0f;
  float cac_b_scale = 1.0f;
  cv::Mat blind_lsc_gain_17x13;
  GtmSceneStats gtm_stats;
};

struct MicroIspConfig {
  IspPreset preset = IspPreset::kCustom;

  // Stage 1: Dynamic Dead Pixel Correction (linear RGB).
  bool enable_dpc = false;
  float dpc_threshold = 0.08f;

  // Stage 2: Lens Shading / Flat-Field Correction (linear RGB).
  bool enable_lsc = false;
  bool enable_blind_lsc = false;
  float lsc_strength = 0.0f;

  // Stage 3: Chromatic Aberration Correction (linear RGB).
  bool enable_cac = false;
  bool cac_auto_lateral = true;
  float cac_r_scale = 1.0f;
  float cac_b_scale = 1.0f;
  float cac_fringe_strength = 0.0f;

  // Stage 4: White Balance (Planck/Bradford) + Exposure + dng_gtm Global Tone Curve (linear RGB).
  bool enable_ae = false;
  bool enable_awb = false;
  bool global_3a_lock = true;
  double target_luma = 0.48;
  double ema_alpha = 0.08;
  float wb_temperature = 0.0f;  // [-1.0, +1.0] (-100 cool to +100 warm).
  float wb_tint = 0.0f;         // [-1.0, +1.0] (-100 green to +100 magenta).
  float exposure_ev = 0.0f;     // [-2.0, +2.0] EV stops.
  float contrast = 0.0f;        // [-100.0, +100.0] dng_gtm zone-blend Bezier contrast.
  float whites = 0.0f;          // [-100.0, +100.0] dng_gtm BetaDev soft whites.
  float blacks = 0.0f;          // [-100.0, +100.0] dng_gtm BetaDev hard blacks.

  // Stage 5: Local Tone (Guided Filter Base+Detail) + Clarity + Luma NR (linear RGB).
  float highlights = 0.0f;             // [-100.0, +100.0] local highlight recovery/boost.
  float shadows = 0.0f;                // [-100.0, +100.0] local shadow lift/deepen.
  float clarity = 0.0f;                // [-100.0, +100.0] mid-frequency local structure contrast.
  float luma_denoise_strength = 0.0f;  // [0.0, 1.0] edge-preserving fine noise suppression.
  bool enable_pseudo_phase = false;

  // Stage 6: Joint Chroma NR + Linear BT.709 Vibrance/Saturation + Output Encode (linear RGB -> BGR).
  float vibrance = 0.0f;                 // [-100.0, +100.0] saturation-adaptive boost.
  float saturation = 0.0f;               // [-100.0, +100.0] (-100 = monochrome, 0 = neutral, +100 = 2x).
  float chroma_denoise_strength = 0.0f;  // [0.0, 1.0] luma-guided chroma denoise.
  bool enable_darkfield_black_floor = false;
  float darkfield_black_floor = 0.04f;
  int virtual_stain_mode = 0;  // 0=none, 1=Rheinberg, 2=GFP, 3=Amber.
  bool enable_focus_peaking = false;
  double peaking_threshold = 35.0;

  std::string debug_dump_dir;

  static MicroIspConfig FromPreset(IspPreset preset);
  static IspPreset ParsePreset(const std::string& name);
};

struct IspStageTiming {
  std::string name;
  double elapsed_ms = 0.0;
  bool executed = false;
};

struct IspRunReport {
  bool ok = false;
  double total_ms = 0.0;
  std::vector<IspStageTiming> stage_timings;
};

struct SceneObservation {
  bool valid = false;
  int64_t frame_index = -1;
  std::vector<cv::Rect2f> foreground_rois;
  std::vector<int> roi_class_ids;
  float foreground_area_ratio = 0.0f;
};

struct IspFrameContext {
  const MicroIspConfig* cfg = nullptr;
  const Global3AStats* global_3a = nullptr;
  const SceneObservation* scene_obs = nullptr;
  const cv::Mat* flat_gain_map_32f = nullptr;

  bool* ema_initialized = nullptr;
  double* ema_ae_gain = nullptr;
  cv::Vec3d* ema_awb_gains = nullptr;

  bool frame_is_darkfield = false;
  cv::Mat y_guide_small_32f;
  cv::Mat y_mean_small_32f;
  cv::Mat y_var_small_32f;
};

class IIspStage {
 public:
  virtual ~IIspStage() = default;
  virtual std::string Name() const = 0;
  virtual IspDomain OutputDomain() const = 0;
  virtual bool IsEnabled(const MicroIspConfig& cfg) const = 0;
  virtual cv::Mat Execute(const cv::Mat& input, IspFrameContext& ctx) const = 0;
};

// 6-stage linear-light microscopy brightness & color pipeline:
// 01_dpc -> 02_lsc -> 03_cac -> 04_wb_gtm -> 05_local_tone -> 06_color_output.
class MicroIsp {
 public:
  MicroIsp();

  // Rejects sample-contaminated flat references so correction never inverts contrast.
  bool SetFlatFieldReference(const cv::Mat& flat_bgr, std::string* error_msg = nullptr);
  bool HasFlatFieldReference() const;
  void ClearFlatFieldReference();

  static EyepieceCrop DetectEyepieceCircle(const cv::Mat& bgr);
  static cv::Mat CropFrame(const cv::Mat& bgr, const EyepieceCrop& crop);

  // Computes composite focus metric (Laplacian variance + Tenengrad energy).
  static double ComputeSharpness(const cv::Mat& bgr);

  static Global3AStats EstimateGlobal3A(const std::string& video_path,
                                        const MicroIspConfig& cfg,
                                        int max_samples = 28,
                                        const cv::Rect& crop_roi = {});

  static Global3AStats EstimateGlobal3AFromFrames(const std::vector<cv::Mat>& frames,
                                                  const MicroIspConfig& cfg);

  void SetGlobal3A(const Global3AStats& stats);
  void ClearGlobal3A();
  const Global3AStats& GetGlobal3A() const;
  void SetSceneObservation(const SceneObservation& obs);
  void ClearSceneObservation();
  const SceneObservation& GetSceneObservation() const;
  void ResetStreamingState();

  static std::string ActiveBackendName();

  cv::Mat Process(const cv::Mat& bgr, const IspConfig& cfg);

  cv::Mat ProcessFrame(const cv::Mat& bgr,
                       const MicroIspConfig& cfg,
                       IspRunReport* out_report = nullptr);

  cv::Mat ProcessFrameFusedWarp(const cv::Mat& bgr,
                                const MicroIspConfig& cfg,
                                const cv::Mat* forward_warp_2x3,
                                IspRunReport* out_report = nullptr);

  static cv::Mat RenderStageStrip(const std::vector<std::pair<std::string, cv::Mat>>& stages);

 private:
  std::vector<std::unique_ptr<IIspStage>> stages_;
  cv::Mat flat_gain_map_32f_;
  Global3AStats global_3a_;
  SceneObservation scene_obs_;

  bool ema_initialized_ = false;
  double ema_ae_gain_ = 1.0;
  cv::Vec3d ema_awb_gains_ = {1.0, 1.0, 1.0};
};

}  // namespace openscopy
