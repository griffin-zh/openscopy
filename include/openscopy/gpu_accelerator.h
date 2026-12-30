#pragma once

#include <array>
#include <cstdint>
#include <memory>
#include <string>
#include <vector>

#include <opencv2/core.hpp>

#include "openscopy/isp_color_tone.h"

namespace openscopy {

// Parameters uploaded per frame for the fused 6-stage GPU MicroIsp pass.
struct GpuIspParams {
  int enable_dpc = 0;
  float dpc_threshold = 0.08f;

  int enable_lsc = 0;
  float lsc_strength = 0.0f;
  int has_lsc_grid = 0;

  int enable_cac = 0;
  float cac_b_scale = 1.0f;
  float cac_r_scale = 1.0f;
  float cac_fringe_strength = 0.0f;

  // Stage 4: RGB 3x3 Planck/Bradford WB matrix + exposure gain + 1025-entry dng_gtm 1D LUT.
  std::array<float, 9> wb_m = {1.0f, 0.0f, 0.0f,
                               0.0f, 1.0f, 0.0f,
                               0.0f, 0.0f, 1.0f};
  float exp_gain = 1.0f;
  int has_gtm_lut = 0;
  std::array<float, kGtmLutSize + 1> gtm_lut{};

  // Stage 5: Local Tone (Shadows/Highlights) + Clarity + Luma NR + Pseudo-Phase.
  int enable_local_tone = 0;
  float highlights = 0.0f;
  float shadows = 0.0f;
  float clarity = 0.0f;
  float luma_denoise_strength = 0.0f;
  int enable_pseudo_phase = 0;

  // Stage 6: Joint Chroma NR + Linear BT.709 Vibrance/Saturation + Output.
  float chroma_denoise_strength = 0.0f;
  float vibrance = 0.0f;
  float saturation = 0.0f;
  int enable_darkfield_black_floor = 0;
  float darkfield_black_floor = 0.04f;
  int frame_is_darkfield = 0;
  int virtual_stain_mode = 0;
  int enable_focus_peaking = 0;
  float peaking_threshold = 35.0f;

  // Optional fused inverse-mapped affine warp (dest -> src).
  int enable_warp = 0;
  float inv_m00 = 1.0f, inv_m01 = 0.0f, inv_m02 = 0.0f;
  float inv_m10 = 0.0f, inv_m11 = 1.0f, inv_m12 = 0.0f;
};

class GpuAccelerator {
 public:
  static GpuAccelerator& Instance();

  bool IsAvailable() const;
  std::string DeviceName() const;
  std::string BackendLabel() const;

  bool RunMicroIsp(const cv::Mat& src_bgr,
                   const GpuIspParams& params,
                   const cv::Mat* lsc_gain_32fc3,
                   cv::Mat& out_bgr);

  bool WarpAffineBgr(const cv::Mat& src_bgr,
                     const cv::Mat& warp_2x3,
                     cv::Mat& out_bgr,
                     bool inverse_map = false,
                     bool border_reflect = true);

  bool ComputeFocusEnergy(const cv::Mat& bgr, const cv::Vec3f& pca_w, cv::Mat& out_energy_32f);

  bool FuseFocusDMap(const std::vector<cv::Mat>& aligned,
                     const std::vector<cv::Mat>& energies,
                     const std::vector<cv::Mat>& lock_masks,
                     const cv::Mat& z_cont_32f,
                     int anchor_local,
                     float sigma_z,
                     cv::Mat& out_fused_bgr);

  bool ComputeFocusPMaxWeights(const std::vector<cv::Mat>& energies,
                               const std::vector<cv::Mat>& lock_masks,
                               int anchor_local,
                               std::vector<cv::Mat>& out_weights);

 private:
  GpuAccelerator();
  ~GpuAccelerator();
  GpuAccelerator(const GpuAccelerator&) = delete;
  GpuAccelerator& operator=(const GpuAccelerator&) = delete;

  struct Impl;
  Impl* impl_ = nullptr;
};

}  // namespace openscopy
