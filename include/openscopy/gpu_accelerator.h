#pragma once

#include <cstdint>
#include <memory>
#include <string>
#include <vector>

#include <opencv2/core.hpp>

namespace openscopy {

// Parameters uploaded per frame for the fused 6-stage GPU SimpleMicroIsp pass.
struct GpuIspParams {
  int enable_dpc = 1;
  float dpc_threshold = 0.08f;

  int enable_lsc = 1;
  float lsc_strength = 0.85f;
  int has_lsc_grid = 0;

  int enable_cac = 1;
  float cac_b_scale = 1.0f;
  float cac_r_scale = 1.0f;
  float cac_fringe_strength = 0.70f;

  float gain_b = 1.0f;
  float gain_g = 1.0f;
  float gain_r = 1.0f;

  int enable_contrast_texture = 1;
  float luma_denoise_strength = 0.45f;
  float ldci_strength = 0.28f;
  float texture_strength = 0.45f;
  int enable_pseudo_phase = 0;

  int enable_chroma_enhance = 1;
  float chroma_denoise_strength = 0.60f;
  float saturation_gain = 1.08f;
  int enable_darkfield_black_floor = 0;
  float darkfield_black_floor = 0.06f;
  int frame_is_darkfield = 0;
  int virtual_stain_mode = 0;
  int enable_focus_peaking = 0;
  float peaking_threshold = 35.0f;

  // Optional fused inverse-mapped affine warp (dest -> src) so LiveStabilizer + ISP run in one VRAM pass.
  int enable_warp = 0;
  float inv_m00 = 1.0f, inv_m01 = 0.0f, inv_m02 = 0.0f;
  float inv_m10 = 0.0f, inv_m11 = 1.0f, inv_m12 = 0.0f;
};

// Zero-SDK-dependency OpenCL 1.2 GPU compute accelerator with persistent VRAM buffer pooling.
// Dynamically loads OpenCL.dll / libOpenCL.so.1 at runtime and falls back cleanly to CPU when unavailable.
class GpuAccelerator {
 public:
  static GpuAccelerator& Instance();

  // Returns true if a hardware GPU OpenCL context is active and not disabled via OPENSCOPY_ISP_BACKEND=cpu.
  bool IsAvailable() const;
  std::string DeviceName() const;
  std::string BackendLabel() const;

  // Runs fused SimpleMicroIsp (optionally fused with LiveStabilizer warp) in VRAM with 1 H2D + 1 D2H transfer.
  bool RunSimpleIsp(const cv::Mat& src_bgr,
                    const GpuIspParams& params,
                    const cv::Mat* lsc_gain_32fc3,
                    cv::Mat& out_bgr);

  // GPU bilinear warpAffine for LiveStabilizer and FocusStacker (supports WARP_INVERSE_MAP & BORDER_REFLECT).
  bool WarpAffineBgr(const cv::Mat& src_bgr,
                     const cv::Mat& warp_2x3,
                     cv::Mat& out_bgr,
                     bool inverse_map = false,
                     bool border_reflect = true);

  // GPU focus energy map (PCA gray projection + 3x3 Laplacian + 0.35*Sobel + 5x5 Gaussian) for FocusStacker.
  bool ComputeFocusEnergy(const cv::Mat& bgr, const cv::Vec3f& pca_w, cv::Mat& out_energy_32f);

  // GPU DMap energy-modulated depth-map fusion across all m aligned frames in VRAM.
  bool FuseFocusDMap(const std::vector<cv::Mat>& aligned,
                     const std::vector<cv::Mat>& energies,
                     const std::vector<cv::Mat>& lock_masks,
                     const cv::Mat& z_cont_32f,
                     int anchor_local,
                     float sigma_z,
                     cv::Mat& out_fused_bgr);

  // GPU PMax energy^8 weights with motion-lock suppression and cross-frame normalization.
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
  Impl* impl_ = nullptr;  // Intentionally immortal to avoid OpenCL driver teardown races at process exit.
};

}  // namespace openscopy
