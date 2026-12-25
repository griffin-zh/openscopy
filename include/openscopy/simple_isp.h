#pragma once

#include <memory>
#include <string>
#include <vector>

#include <opencv2/core.hpp>

namespace openscopy {

enum class IspPreset {
  kCustom = 0,
  kBrightfieldClean = 1,  // Clean brightfield restoration and mild enhancement.
  kPseudoPhase = 2,       // Micro-contrast + oblique relief for transparent unstained organisms.
  kDarkfieldCrisp = 3,    // Hot-pixel DPC + darkfield black-floor gate + high-ISO chroma NR.
  kVirtualRheinberg = 4,  // Opt-in virtual Rheinberg blue-background / gold-specimen LUT.
  kVirtualGfp = 5,        // Opt-in virtual GFP green-fluorescence LUT.
};

enum class IspDomain {
  kLinearRgb = 0,
  kYCrCb = 1,
  kBgrDisplay = 2,
};

struct Global3AStats {
  bool valid = false;
  bool is_darkfield = false;
  double ae_gain = 1.0;                   // Linear-domain exposure multiplier.
  cv::Vec3d awb_gains = {1.0, 1.0, 1.0};  // Linear-domain BGR channel multipliers.
  double measured_luma = 0.0;
  float cac_r_scale = 1.0f;               // Auto-estimated lateral CA radial scale for R vs G.
  float cac_b_scale = 1.0f;               // Auto-estimated lateral CA radial scale for B vs G.
  cv::Mat blind_lsc_gain_17x13;           // Sequence-consistent 17x13 blind shading grid (CV_32FC3).
};

struct SimpleIspConfig {
  IspPreset preset = IspPreset::kBrightfieldClean;

  // Stage 1: Dynamic Dead Pixel Correction (linear RGB).
  bool enable_dpc = true;
  float dpc_threshold = 0.08f;

  // Stage 2: Lens Shading / Flat-Field Correction (linear RGB).
  bool enable_lsc = true;
  bool enable_blind_lsc = true;
  float lsc_strength = 0.85f;

  // Stage 3: Chromatic Aberration Correction (linear RGB).
  bool enable_cac = true;
  bool cac_auto_lateral = true;
  float cac_r_scale = 1.0f;
  float cac_b_scale = 1.0f;
  float cac_fringe_strength = 0.70f;

  // Stage 4: Global or Streaming EMA AE/AWB + Tone/Gamma -> YCrCb.
  bool enable_ae = true;
  bool enable_awb = true;
  bool global_3a_lock = true;
  double target_luma = 0.44;     // Linear brightfield target (~175 sRGB).
  double ema_alpha = 0.08;
  float exposure_ev = 0.0f;      // Manual EV trim [-1.5, +1.5] applied on top of AE.
  float wb_temperature = 0.0f;   // Cool/Warm trim [-1.0, +1.0] shifting R vs B.
  float wb_tint = 0.0f;          // Green/Magenta trim [-1.0, +1.0] shifting R+B vs G.

  // Stage 5: Contrast-Texture Enhance (Y channel).
  bool enable_contrast_texture = true;
  float luma_denoise_strength = 0.45f;
  float ldci_strength = 0.30f;
  float texture_strength = 0.45f;
  bool enable_pseudo_phase = false;

  // Stage 6: Chroma Enhance & Microscopy Special FX (Cr/Cb -> BGR).
  bool enable_chroma_enhance = true;
  float chroma_denoise_strength = 0.60f;
  float saturation_gain = 1.08f;
  bool enable_darkfield_black_floor = false;
  float darkfield_black_floor = 0.06f;
  int virtual_stain_mode = 0;  // 0=none, 1=Rheinberg, 2=GFP, 3=Amber.
  bool enable_focus_peaking = false;
  double peaking_threshold = 35.0;

  // Per-stage observability dump (similar to inf-isp debug_dump).
  std::string debug_dump_dir;

  static SimpleIspConfig FromPreset(IspPreset preset);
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

// Foreground observation fed back from the recognizer for future ROI-aware 3A.
struct SceneObservation {
  bool valid = false;
  int64_t frame_index = -1;
  std::vector<cv::Rect2f> foreground_rois;
  std::vector<int> roi_class_ids;
  float foreground_area_ratio = 0.0f;
};

struct IspFrameContext {
  const SimpleIspConfig* cfg = nullptr;
  const Global3AStats* global_3a = nullptr;
  const SceneObservation* scene_obs = nullptr;
  const cv::Mat* flat_gain_map_32f = nullptr;

  // Streaming EMA 3A state owned by SimpleMicroIsp across consecutive frames.
  bool* ema_initialized = nullptr;
  double* ema_ae_gain = nullptr;
  cv::Vec3d* ema_awb_gains = nullptr;

  // Cached per-frame intermediates shared across stages.
  bool frame_is_darkfield = false;
  cv::Mat y_guide_small_32f;   // 1/2-res Y channel reused by Stage 6 joint chroma denoise.
  cv::Mat y_mean_small_32f;
  cv::Mat y_var_small_32f;
};

// Abstract ISP stage interface inspired by inf-isp ISPModuleBase.
class IIspStage {
 public:
  virtual ~IIspStage() = default;
  virtual std::string Name() const = 0;
  virtual IspDomain OutputDomain() const = 0;
  virtual bool IsEnabled(const SimpleIspConfig& cfg) const = 0;
  virtual cv::Mat Execute(const cv::Mat& input, IspFrameContext& ctx) const = 0;
};

// 6-stage modular lightweight microscopy ISP:
// DPC -> LSC -> CAC -> AE-AWB -> Contrast-Texture Enhance -> Chroma Enhance.
class SimpleMicroIsp {
 public:
  SimpleMicroIsp();

  bool SetFlatFieldReference(const cv::Mat& flat_bgr, std::string* error_msg = nullptr);
  bool HasFlatFieldReference() const;
  void ClearFlatFieldReference();

  // Video two-pass pre-scan: computes sequence-consistent Global AE/AWB, blind LSC grid, and lateral CA.
  // If crop_roi is non-empty, statistics are computed strictly inside the cropped ROI.
  static Global3AStats EstimateGlobal3A(const std::string& video_path,
                                        const SimpleIspConfig& cfg,
                                        int max_samples = 28,
                                        const cv::Rect& crop_roi = {});

  // In-memory Global 3A estimator for unit tests and custom buffers.
  static Global3AStats EstimateGlobal3AFromFrames(const std::vector<cv::Mat>& frames,
                                                  const SimpleIspConfig& cfg);

  void SetGlobal3A(const Global3AStats& stats);
  void ClearGlobal3A();
  const Global3AStats& GetGlobal3A() const;
  void SetSceneObservation(const SceneObservation& obs);
  void ClearSceneObservation();
  const SceneObservation& GetSceneObservation() const;
  void ResetStreamingState();

  // Active execution backend label (e.g. "OpenCL (NVIDIA GeForce RTX 5060 Ti)" or "CPU").
  static std::string ActiveBackendName();

  // Executes the full 6-stage pipeline on one 8-bit BGR frame (auto-dispatches to GPU when available).
  cv::Mat ProcessFrame(const cv::Mat& bgr,
                       const SimpleIspConfig& cfg,
                       IspRunReport* out_report = nullptr);

  // Executes optional forward affine warp (from LiveStabilizer) fused directly into the GPU ISP pass.
  cv::Mat ProcessFrameFusedWarp(const cv::Mat& bgr,
                                const SimpleIspConfig& cfg,
                                const cv::Mat* forward_warp_2x3,
                                IspRunReport* out_report = nullptr);

  // Utility: builds a horizontal contact sheet of all stage snapshots for visual QA.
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
