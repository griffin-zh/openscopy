#include "openscopy/focus_stacker.h"

#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <iomanip>
#include <iostream>
#include <numeric>
#include <vector>

#include <opencv2/imgcodecs.hpp>
#include <opencv2/imgproc.hpp>
#include <opencv2/video/tracking.hpp>

#include "openscopy/frame_source.h"
#include "openscopy/gpu_accelerator.h"
#include "openscopy/micro_isp.h"

namespace openscopy {

namespace {

cv::Vec3f ComputePcaGrayWeights(const std::vector<cv::Mat>& frames) {
  const cv::Vec3f kDefault(0.114f, 0.587f, 0.299f);
  if (frames.empty()) return kDefault;

  // Subsample pixels across the stack so PCA finds the highest-variance contrast channel.
  std::vector<cv::Vec3f> samples;
  samples.reserve(4096);
  const int step_f = std::max(1, static_cast<int>(frames.size()) / 5);
  for (size_t i = 0; i < frames.size(); i += step_f) {
    const cv::Mat& f = frames[i];
    const int sy = std::max(1, f.rows / 24);
    const int sx = std::max(1, f.cols / 24);
    for (int y = sy / 2; y < f.rows; y += sy) {
      const auto* row = f.ptr<cv::Vec3b>(y);
      for (int x = sx / 2; x < f.cols; x += sx) {
        const cv::Vec3b& p = row[x];
        if (p[0] + p[1] + p[2] > 30 && p[0] + p[1] + p[2] < 735) {
          samples.emplace_back(static_cast<float>(p[0]), static_cast<float>(p[1]),
                               static_cast<float>(p[2]));
        }
      }
    }
  }
  if (samples.size() < 64) return kDefault;

  cv::Mat data(static_cast<int>(samples.size()), 3, CV_32F, samples.data());
  cv::PCA pca(data, cv::Mat(), cv::PCA::DATA_AS_ROW, 1);
  if (pca.eigenvectors.empty()) return kDefault;

  cv::Vec3f v(pca.eigenvectors.at<float>(0, 0), pca.eigenvectors.at<float>(0, 1),
              pca.eigenvectors.at<float>(0, 2));
  if (v[0] + v[1] + v[2] < 0.0f) v = -v;
  const float norm = std::sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]);
  if (norm < 1e-4f) return kDefault;
  return v / norm;
}

cv::Mat ProjectPcaGray32F(const cv::Mat& bgr, const cv::Vec3f& w) {
  cv::Mat f32;
  bgr.convertTo(f32, CV_32FC3, 1.0 / 255.0);
  cv::Mat gray(bgr.size(), CV_32F);
  for (int y = 0; y < bgr.rows; ++y) {
    const auto* src = f32.ptr<cv::Vec3f>(y);
    auto* dst = gray.ptr<float>(y);
    for (int x = 0; x < bgr.cols; ++x) {
      dst[x] = src[x][0] * w[0] + src[x][1] * w[1] + src[x][2] * w[2];
    }
  }
  return gray;
}

cv::Mat ComputeFocusEnergy(const cv::Mat& bgr, const cv::Vec3f& pca_w) {
  cv::Mat gpu_energy;
  if (GpuAccelerator::Instance().ComputeFocusEnergy(bgr, pca_w, gpu_energy)) {
    return gpu_energy;
  }
  const cv::Mat gray32 = ProjectPcaGray32F(bgr, pca_w);
  cv::Mat lap, gx, gy, grad_mag;
  cv::Laplacian(gray32, lap, CV_32F, 3);
  cv::Sobel(gray32, gx, CV_32F, 1, 0, 3);
  cv::Sobel(gray32, gy, CV_32F, 0, 1, 3);
  cv::magnitude(gx, gy, grad_mag);

  cv::Mat energy = cv::abs(lap) + 0.35f * grad_mag;
  cv::GaussianBlur(energy, energy, cv::Size(5, 5), 1.0);
  return energy;
}

cv::Mat EnergyToWeight(const cv::Mat& energy) {
  cv::Mat w2, w4, w8;
  cv::multiply(energy, energy, w2);
  cv::multiply(w2, w2, w4);
  cv::multiply(w4, w4, w8);
  w8 += 1e-8f;
  return w8;
}

std::vector<cv::Mat> BuildGaussianPyramid(const cv::Mat& img, int levels) {
  std::vector<cv::Mat> pyr;
  pyr.reserve(levels);
  pyr.push_back(img);
  for (int i = 1; i < levels; ++i) {
    cv::Mat down;
    cv::pyrDown(pyr.back(), down);
    pyr.push_back(down);
  }
  return pyr;
}

std::vector<cv::Mat> BuildLaplacianPyramid(const cv::Mat& img, int levels) {
  auto g_pyr = BuildGaussianPyramid(img, levels);
  std::vector<cv::Mat> l_pyr(levels);
  l_pyr[levels - 1] = g_pyr[levels - 1];
  for (int i = 0; i < levels - 1; ++i) {
    cv::Mat up;
    cv::pyrUp(g_pyr[i + 1], up, g_pyr[i].size());
    l_pyr[i] = g_pyr[i] - up;
  }
  return l_pyr;
}

// Stage 1: Photometric normalization via per-channel LUT to suppress AE/AWB flicker.
cv::Mat NormalizeExposureToRef(const cv::Mat& src_bgr, const cv::Mat& ref_bgr) {
  cv::Mat src_s, ref_s, src_g, ref_g;
  cv::resize(src_bgr, src_s, cv::Size(), 0.25, 0.25, cv::INTER_AREA);
  cv::resize(ref_bgr, ref_s, src_s.size(), 0.0, 0.0, cv::INTER_AREA);
  cv::cvtColor(src_s, src_g, cv::COLOR_BGR2GRAY);
  cv::cvtColor(ref_s, ref_g, cv::COLOR_BGR2GRAY);

  cv::Mat mask = (src_g > 15) & (src_g < 240) & (ref_g > 15) & (ref_g < 240);
  if (cv::countNonZero(mask) < 64) return src_bgr.clone();

  // Defocus lowers pixel stddev while conserving mean photon flux, so match channel means only.
  const cv::Scalar m_src = cv::mean(src_s, mask);
  const cv::Scalar m_ref = cv::mean(ref_s, mask);

  cv::Mat lut(1, 256, CV_8UC3);
  auto* p = lut.ptr<cv::Vec3b>(0);
  for (int c = 0; c < 3; ++c) {
    const double gain =
        (m_src[c] > 8.0) ? std::clamp(m_ref[c] / m_src[c], 0.68, 1.48) : 1.0;
    for (int i = 0; i < 256; ++i) {
      p[i][c] = cv::saturate_cast<uchar>(gain * i);
    }
  }
  cv::Mat out;
  cv::LUT(src_bgr, lut, out);
  return out;
}

double ComputeLowPassBlockDiff(const cv::Mat& a_small, const cv::Mat& b_small) {
  const int mx = a_small.cols / 10;
  const int my = a_small.rows / 10;
  const cv::Rect inner(mx, my, a_small.cols - 2 * mx, a_small.rows - 2 * my);

  cv::Mat a_lp, b_lp, a_f, b_f, diff_lp;
  cv::GaussianBlur(a_small(inner), a_lp, cv::Size(11, 11), 3.0);
  cv::GaussianBlur(b_small(inner), b_lp, cv::Size(11, 11), 3.0);
  a_lp.convertTo(a_f, CV_32F);
  b_lp.convertTo(b_f, CV_32F);
  // Remove global exposure gain/offset so AE flicker does not register as geometric motion.
  const double mean_a = cv::mean(a_f)[0];
  const double mean_b = cv::mean(b_f)[0];
  if (mean_b > 8.0) {
    const double gain = std::clamp(mean_a / mean_b, 0.72, 1.38);
    b_f *= gain;
  }
  cv::absdiff(a_f, b_f, diff_lp);

  double max_block_err = 0.0;
  const int bw = std::max(8, diff_lp.cols / 4);
  const int bh = std::max(8, diff_lp.rows / 4);
  for (int by = 0; by < 4; ++by) {
    for (int bx = 0; bx < 4; ++bx) {
      const int x0 = bx * bw;
      const int y0 = by * bh;
      const int w = (bx == 3) ? (diff_lp.cols - x0) : bw;
      const int h = (by == 3) ? (diff_lp.rows - y0) : bh;
      if (w < 4 || h < 4) continue;
      max_block_err = std::max(max_block_err, cv::mean(diff_lp(cv::Rect(x0, y0, w, h)))[0] / 255.0);
    }
  }
  return max_block_err;
}

// Projects a 2x2 affine block to pure 4-DOF similarity (isotropic scale * proper rotation)
// so focus breathing is absorbed without introducing defocus-induced shear distortion.
void ProjectToSimilarity(cv::Mat& warp_2x3) {
  cv::Mat A = warp_2x3(cv::Rect(0, 0, 2, 2));
  cv::Mat w, u, vt;
  cv::SVD::compute(A, w, u, vt);
  const float scale = std::clamp(0.5f * (w.at<float>(0) + w.at<float>(1)), 0.94f, 1.06f);
  cv::Mat R = u * vt;
  if (cv::determinant(R) < 0.0) {
    u.col(1) *= -1.0f;
    R = u * vt;
  }
  cv::Mat sim = R * scale;
  sim.copyTo(A);
}

// Stage 2: Coarse FFT phase correlation (handles large hand tremor) +
// 3-level pyramid 4-DOF Similarity ECC (handles rotation & focus breathing scale).
bool AlignPairCoarseToFine4Dof(const cv::Mat& ref_small,
                               const cv::Mat& src_small,
                               double max_residual,
                               cv::Mat& out_warp_3x3,
                               double* out_err = nullptr) {
  // Score coarse translation on coarse-smoothed grayscale (immune to defocus band changes
  // and periodic high-frequency aliasing), and fine ECC on mildly smoothed grayscale.
  const int mx = ref_small.cols / 10;
  const int my = ref_small.rows / 10;
  const cv::Rect inner(mx, my, ref_small.cols - 2 * mx, ref_small.rows - 2 * my);
  cv::Mat ref_coarse, src_coarse, ref_mild, src_mild;
  cv::GaussianBlur(ref_small, ref_coarse, cv::Size(15, 15), 4.5);
  cv::GaussianBlur(src_small, src_coarse, cv::Size(15, 15), 4.5);
  cv::GaussianBlur(ref_small, ref_mild, cv::Size(5, 5), 1.5);
  cv::GaussianBlur(src_small, src_mild, cv::Size(5, 5), 1.5);

  auto eval_ncc = [&](const cv::Mat& r_img, const cv::Mat& s_img, const cv::Mat& w23) {
    cv::Mat warped, ncc_mat;
    cv::warpAffine(s_img, warped, w23, r_img.size(), cv::INTER_LINEAR | cv::WARP_INVERSE_MAP);
    cv::matchTemplate(r_img(inner), warped(inner), ncc_mat, cv::TM_CCOEFF_NORMED);
    return ncc_mat.empty() ? -1.0f : ncc_mat.at<float>(0, 0);
  };
  auto eval_warp_ncc = [&](const cv::Mat& w23) {
    return 0.5f * eval_ncc(ref_coarse, src_coarse, w23) + 0.5f * eval_ncc(ref_mild, src_mild, w23);
  };

  cv::Mat hann;
  cv::createHanningWindow(hann, ref_small.size(), CV_32F);
  cv::Mat best_warp = cv::Mat::eye(2, 3, CV_32F);
  float best_ncc = eval_warp_ncc(best_warp);

  for (double sigma : {1.5, 4.5}) {
    const int ks = (sigma < 2.0) ? 5 : 15;
    cv::Mat ref_b, src_b, ref_f, src_f;
    cv::GaussianBlur(ref_small, ref_b, cv::Size(ks, ks), sigma);
    cv::GaussianBlur(src_small, src_b, cv::Size(ks, ks), sigma);
    ref_b.convertTo(ref_f, CV_32F);
    src_b.convertTo(src_f, CV_32F);
    ref_f -= cv::mean(ref_f)[0];
    src_f -= cv::mean(src_f)[0];

    double response = 0.0;
    const cv::Point2d coarse = cv::phaseCorrelate(ref_f, src_f, hann, &response);
    if (response > 0.04 && std::abs(coarse.x) < ref_small.cols * 0.35 &&
        std::abs(coarse.y) < ref_small.rows * 0.35 && std::hypot(coarse.x, coarse.y) > 0.5) {
      for (float sgn : {1.0f, -1.0f}) {
        cv::Mat coarse_w = cv::Mat::eye(2, 3, CV_32F);
        coarse_w.at<float>(0, 2) = sgn * static_cast<float>(coarse.x);
        coarse_w.at<float>(1, 2) = sgn * static_cast<float>(coarse.y);
        const float c_ncc = eval_warp_ncc(coarse_w);
        if (c_ncc > best_ncc) {
          best_warp = coarse_w;
          best_ncc = c_ncc;
        }
      }
    }
  }

  // 2-level pyramid (half -> full 320px) avoids Nyquist aliasing on fine periodic textures.
  const int pyr_levels = (std::min(ref_small.cols, ref_small.rows) >= 160) ? 2 : 1;
  auto ref_pyr = BuildGaussianPyramid(ref_small, pyr_levels);
  auto src_pyr = BuildGaussianPyramid(src_small, pyr_levels);

  cv::Mat warp = best_warp.clone();
  const float top_div = static_cast<float>(1 << (pyr_levels - 1));
  warp.at<float>(0, 2) /= top_div;
  warp.at<float>(1, 2) /= top_div;

  for (int l = pyr_levels - 1; l >= 0; --l) {
    cv::Mat cand = warp.clone();
    try {
      cv::TermCriteria criteria(cv::TermCriteria::COUNT | cv::TermCriteria::EPS, 30, 1e-3);
      cv::findTransformECC(ref_pyr[l], src_pyr[l], cand, cv::MOTION_AFFINE, criteria);
      ProjectToSimilarity(cand);
      const float dx = cand.at<float>(0, 2) - warp.at<float>(0, 2);
      const float dy = cand.at<float>(1, 2) - warp.at<float>(1, 2);
      if (std::hypot(dx, dy) < ref_pyr[l].cols * 0.15f) {
        warp = cand;
      }
    } catch (const cv::Exception&) {
      // Retain coarse warp on heavily defocused frames.
    }
    if (l > 0) {
      warp.at<float>(0, 2) *= 2.0f;
      warp.at<float>(1, 2) *= 2.0f;
    }
  }

  const float fine_ncc = eval_warp_ncc(warp);
  if (fine_ncc > best_ncc) {
    best_warp = warp;
    best_ncc = fine_ncc;
  }

  cv::Mat final_warped;
  cv::warpAffine(src_small, final_warped, best_warp, ref_small.size(),
                 cv::INTER_LINEAR | cv::WARP_INVERSE_MAP);
  const double best_err = ComputeLowPassBlockDiff(ref_small, final_warped);

  if (out_err) *out_err = best_err;
  if (best_err > max_residual || best_ncc < 0.12f) {
    return false;
  }

  out_warp_3x3 = cv::Mat::eye(3, 3, CV_32F);
  best_warp.copyTo(out_warp_3x3(cv::Rect(0, 0, 3, 2)));
  return true;
}

cv::Rect ComputeValidOverlapRoi(const std::vector<cv::Mat>& full_warps_3x3,
                                const cv::Size& size) {
  double x_min = 0.0;
  double y_min = 0.0;
  double x_max = static_cast<double>(size.width);
  double y_max = static_cast<double>(size.height);

  const std::array<cv::Point2d, 4> corners = {
      cv::Point2d(0.0, 0.0),
      cv::Point2d(size.width - 1.0, 0.0),
      cv::Point2d(size.width - 1.0, size.height - 1.0),
      cv::Point2d(0.0, size.height - 1.0),
  };

  for (const auto& w3 : full_warps_3x3) {
    cv::Mat inv_w;
    if (cv::invert(w3, inv_w) == 0.0) continue;
    std::array<cv::Point2d, 4> mapped;
    for (int k = 0; k < 4; ++k) {
      const double x = corners[k].x;
      const double y = corners[k].y;
      mapped[k].x = inv_w.at<float>(0, 0) * x + inv_w.at<float>(0, 1) * y + inv_w.at<float>(0, 2);
      mapped[k].y = inv_w.at<float>(1, 0) * x + inv_w.at<float>(1, 1) * y + inv_w.at<float>(1, 2);
    }
    x_min = std::max(x_min, std::max(mapped[0].x, mapped[3].x));
    x_max = std::min(x_max, std::min(mapped[1].x, mapped[2].x));
    y_min = std::max(y_min, std::max(mapped[0].y, mapped[1].y));
    y_max = std::min(y_max, std::min(mapped[3].y, mapped[2].y));
  }

  const int rx0 = std::clamp(static_cast<int>(std::ceil(x_min)), 0, size.width - 1);
  const int ry0 = std::clamp(static_cast<int>(std::ceil(y_min)), 0, size.height - 1);
  const int rx1 = std::clamp(static_cast<int>(std::floor(x_max)), rx0 + 1, size.width);
  const int ry1 = std::clamp(static_cast<int>(std::floor(y_max)), ry0 + 1, size.height);
  const cv::Rect roi(rx0, ry0, rx1 - rx0, ry1 - ry0);
  // Avoid excessive cropping if extreme hand shake shrank overlap below 60% area.
  if (static_cast<double>(roi.area()) < 0.60 * static_cast<double>(size.area())) {
    return cv::Rect(0, 0, size.width, size.height);
  }
  return roi;
}

// Stage 3: DIS optical flow micro-motion compensation + forward-backward de-ghosting lock mask.
void CompensateLocalMicroMotion(std::vector<cv::Mat>& aligned,
                                int anchor_idx,
                                const FocusStackConfig& cfg,
                                std::vector<cv::Mat>& out_frame_lock_masks,
                                cv::Mat& out_global_lock_mask,
                                cv::Mat& out_motion_vis,
                                double& out_locked_ratio) {
  const int n = static_cast<int>(aligned.size());
  const cv::Size full_sz = aligned[0].size();
  // Allocate independent buffers per frame; vector(n, Mat) shallow-copies one shared Mat header.
  out_frame_lock_masks.resize(n);
  for (int i = 0; i < n; ++i) out_frame_lock_masks[i] = cv::Mat::zeros(full_sz, CV_8U);
  out_global_lock_mask = cv::Mat::zeros(full_sz, CV_8U);
  out_locked_ratio = 0.0;

  if (!cfg.enable_micro_motion_compensation || n < 2) {
    return;
  }

  const double scale =
      std::min(1.0, 400.0 / static_cast<double>(std::max(full_sz.width, full_sz.height)));
  auto prep_gray_lp = [&](const cv::Mat& bgr) {
    cv::Mat g, s, lp;
    cv::cvtColor(bgr, g, cv::COLOR_BGR2GRAY);
    if (scale < 1.0) {
      cv::resize(g, s, cv::Size(), scale, scale, cv::INTER_AREA);
    } else {
      s = g;
    }
    // Light low-pass suppresses pure defocus texture differences from triggering fake flow.
    cv::GaussianBlur(s, lp, cv::Size(5, 5), 1.5);
    return lp;
  };

  std::vector<cv::Mat> gray_lps(n), gray_coarse(n);
  for (int i = 0; i < n; ++i) {
    gray_lps[i] = prep_gray_lp(aligned[i]);
    cv::GaussianBlur(gray_lps[i], gray_coarse[i], cv::Size(15, 15), 4.5);
  }
  const cv::Size small_sz = gray_lps[0].size();
  auto dis = cv::DISOpticalFlow::create(cv::DISOpticalFlow::PRESET_FAST);
  dis->setFinestScale(1);

  cv::Mat micro_vis_accum = cv::Mat::zeros(small_sz, CV_8U);
  cv::Mat lock_vis_accum = cv::Mat::zeros(small_sz, CV_8U);
  double locked_ratio_sum = 0.0;
  int compared_frames = 0;

  // Evaluate DIS optical flow between adjacent Z-planes outward from anchor so large
  // cross-depth defocus differences never cause false motion locks on static 3D specimens.
  std::vector<cv::Mat> cum_flow(n);
  for (int i = 0; i < n; ++i) cum_flow[i] = cv::Mat::zeros(small_sz, CV_32FC2);
  auto process_step = [&](int prev_idx, int cur_idx) {
    ++compared_frames;
    const cv::Mat& prev_lp = gray_lps[prev_idx];
    const cv::Mat& cur_lp = gray_lps[cur_idx];
    cv::Mat lp_diff;
    cv::absdiff(gray_coarse[prev_idx], gray_coarse[cur_idx], lp_diff);

    cv::Mat gx, gy, cur_grad;
    cv::Sobel(cur_lp, gx, CV_16S, 1, 0, 3);
    cv::Sobel(cur_lp, gy, CV_16S, 0, 1, 3);
    cv::addWeighted(cv::abs(gx), 0.5, cv::abs(gy), 0.5, 0.0, cur_grad, CV_8U);

    cv::Mat flow_fwd, flow_bwd;
    dis->calc(prev_lp, cur_lp, flow_fwd);
    dis->calc(cur_lp, prev_lp, flow_bwd);

    cv::Mat step_flow = cv::Mat::zeros(small_sz, CV_32FC2);
    cv::Mat lock_small = cv::Mat::zeros(small_sz, CV_8U);
    int micro_pixels = 0;

    for (int y = 0; y < small_sz.height; ++y) {
      const auto* ff = flow_fwd.ptr<cv::Vec2f>(y);
      const auto* ld = lp_diff.ptr<uchar>(y);
      const auto* cg = cur_grad.ptr<uchar>(y);
      auto* sf = step_flow.ptr<cv::Vec2f>(y);
      auto* lm = lock_small.ptr<uchar>(y);
      auto* mv = micro_vis_accum.ptr<uchar>(y);
      for (int x = 0; x < small_sz.width; ++x) {
        const float fx = ff[x][0];
        const float fy = ff[x][1];
        const float mag_full = std::hypot(fx, fy) / static_cast<float>(scale);

        const int bx_i = std::clamp(static_cast<int>(std::lround(x + fx)), 0, small_sz.width - 1);
        const int by_i = std::clamp(static_cast<int>(std::lround(y + fy)), 0, small_sz.height - 1);
        const cv::Vec2f& fb = flow_bwd.at<cv::Vec2f>(by_i, bx_i);
        const float fb_err_full = std::hypot(fx + fb[0], fy + fb[1]) / static_cast<float>(scale);

        const bool real_change = (ld[x] > 16);
        const bool sharp_feature = (cg[x] > 10);
        if (real_change && sharp_feature &&
            (mag_full > static_cast<float>(cfg.motion_lock_threshold_px) || fb_err_full >= 2.2f)) {
          lm[x] = 255;
        } else if (real_change && sharp_feature && mag_full >= 0.35f &&
                   mag_full <= static_cast<float>(cfg.micro_flow_max_px) && fb_err_full < 1.5f) {
          sf[x] = cv::Vec2f(fx, fy);
          mv[x] = 255;
          ++micro_pixels;
        }
      }
    }

    if (cv::countNonZero(lock_small) > 0) {
      cv::dilate(lock_small, lock_small,
                 cv::getStructuringElement(cv::MORPH_ELLIPSE, cv::Size(7, 7)));
      locked_ratio_sum += static_cast<double>(cv::countNonZero(lock_small)) /
                          static_cast<double>(small_sz.area());
      cv::bitwise_or(lock_vis_accum, lock_small, lock_vis_accum);
      cv::resize(lock_small, out_frame_lock_masks[cur_idx], full_sz, 0.0, 0.0, cv::INTER_NEAREST);
      cv::bitwise_or(out_global_lock_mask, out_frame_lock_masks[cur_idx], out_global_lock_mask);
    }

    if (micro_pixels > 32) {
      cv::GaussianBlur(step_flow, step_flow, cv::Size(9, 9), 2.5);
    } else {
      step_flow.setTo(cv::Scalar(0, 0));
    }
    cum_flow[cur_idx] = cum_flow[prev_idx] + step_flow;

    // Clamp cumulative micro-warp magnitude to avoid excessive distortion on long chains.
    const float max_s = static_cast<float>(cfg.micro_flow_max_px * scale);
    bool has_flow = false;
    for (int y = 0; y < small_sz.height; ++y) {
      auto* cf = cum_flow[cur_idx].ptr<cv::Vec2f>(y);
      for (int x = 0; x < small_sz.width; ++x) {
        const float mag = std::hypot(cf[x][0], cf[x][1]);
        if (mag > max_s) {
          cf[x] *= (max_s / mag);
        }
        if (mag > 0.25f) has_flow = true;
      }
    }

    if (has_flow) {
      cv::Mat flow_full;
      cv::resize(cum_flow[cur_idx], flow_full, full_sz, 0.0, 0.0, cv::INTER_LINEAR);
      const float inv_s = static_cast<float>(1.0 / scale);
      cv::Mat map_x(full_sz, CV_32F), map_y(full_sz, CV_32F);
      for (int y = 0; y < full_sz.height; ++y) {
        const auto* fl = flow_full.ptr<cv::Vec2f>(y);
        auto* mx = map_x.ptr<float>(y);
        auto* my = map_y.ptr<float>(y);
        for (int x = 0; x < full_sz.width; ++x) {
          mx[x] = static_cast<float>(x) + fl[x][0] * inv_s;
          my[x] = static_cast<float>(y) + fl[x][1] * inv_s;
        }
      }
      cv::Mat remapped;
      cv::remap(aligned[cur_idx], remapped, map_x, map_y, cv::INTER_LINEAR, cv::BORDER_REFLECT);
      aligned[cur_idx] = std::move(remapped);
    }
  };

  for (int i = anchor_idx + 1; i < n; ++i) process_step(i - 1, i);
  for (int i = anchor_idx - 1; i >= 0; --i) process_step(i + 1, i);

  out_locked_ratio = (compared_frames > 0) ? (locked_ratio_sum / compared_frames) : 0.0;

  // Diagnostic overlay: green = micro-drift compensated, red = single-frame motion locked.
  cv::Mat vis = aligned[anchor_idx].clone();
  cv::Mat micro_full, lock_full;
  cv::resize(micro_vis_accum, micro_full, full_sz, 0.0, 0.0, cv::INTER_NEAREST);
  cv::resize(lock_vis_accum, lock_full, full_sz, 0.0, 0.0, cv::INTER_NEAREST);
  vis.setTo(cv::Scalar(50, 220, 60), micro_full > 0);
  vis.setTo(cv::Scalar(40, 40, 240), lock_full > 0);
  cv::addWeighted(aligned[anchor_idx], 0.65, vis, 0.35, 0.0, out_motion_vis);
}

std::array<double, 16> ComputeTileSharpVector(const cv::Mat& bgr) {
  std::array<double, 16> vec{};
  cv::Mat small, gray, gray32, lap;
  const double s = std::min(1.0, 200.0 / static_cast<double>(std::max(bgr.cols, bgr.rows)));
  cv::resize(bgr, small, cv::Size(), s, s, cv::INTER_AREA);
  cv::cvtColor(small, gray, cv::COLOR_BGR2GRAY);
  gray.convertTo(gray32, CV_32F);
  cv::Laplacian(gray32, lap, CV_32F, 3);

  const int tw = std::max(4, lap.cols / 4);
  const int th = std::max(4, lap.rows / 4);
  double sum = 0.0;
  for (int gy = 0; gy < 4; ++gy) {
    for (int gx = 0; gx < 4; ++gx) {
      const int x0 = gx * tw;
      const int y0 = gy * th;
      const int w = (gx == 3) ? (lap.cols - x0) : tw;
      const int h = (gy == 3) ? (lap.rows - y0) : th;
      cv::Scalar m, sd;
      cv::meanStdDev(lap(cv::Rect(x0, y0, w, h)), m, sd);
      vec[gy * 4 + gx] = sd[0] * sd[0];
      sum += vec[gy * 4 + gx];
    }
  }
  if (sum > 1e-6) {
    for (double& v : vec) v /= sum;
  }
  return vec;
}

}  // namespace

double FocusStacker::ComputeTiledSharpness(const cv::Mat& bgr, int grid_x, int grid_y) {
  if (bgr.empty() || grid_x <= 0 || grid_y <= 0) return 0.0;
  cv::Mat gray, gray32, lap;
  cv::cvtColor(bgr, gray, cv::COLOR_BGR2GRAY);
  gray.convertTo(gray32, CV_32F);
  cv::Laplacian(gray32, lap, CV_32F, 3);

  const int tw = std::max(1, bgr.cols / grid_x);
  const int th = std::max(1, bgr.rows / grid_y);
  double sum_var = 0.0;
  int count = 0;
  for (int gy = 0; gy < grid_y; ++gy) {
    for (int gx = 0; gx < grid_x; ++gx) {
      const int x0 = gx * tw;
      const int y0 = gy * th;
      const int w = (gx == grid_x - 1) ? (bgr.cols - x0) : tw;
      const int h = (gy == grid_y - 1) ? (bgr.rows - y0) : th;
      if (w < 4 || h < 4) continue;
      cv::Scalar m, s;
      cv::meanStdDev(lap(cv::Rect(x0, y0, w, h)), m, s);
      sum_var += s[0] * s[0];
      ++count;
    }
  }
  return count > 0 ? (sum_var / static_cast<double>(count)) : 0.0;
}

FocusStackResult FocusStacker::StackFrames(const std::vector<cv::Mat>& frames,
                                           const FocusStackConfig& cfg) {
  const auto t0 = std::chrono::steady_clock::now();
  FocusStackResult res;
  res.total_frames_read = static_cast<int>(frames.size());
  if (frames.empty()) {
    res.note = "No input frames.";
    return res;
  }

  // Baseline sharpest single frame before segmentation.
  int best_idx = 0;
  double best_sharp = -1.0;
  for (int i = 0; i < static_cast<int>(frames.size()); ++i) {
    const double s = ComputeTiledSharpness(frames[i]);
    if (s > best_sharp) {
      best_sharp = s;
      best_idx = i;
    }
  }
  res.best_single_bgr = frames[best_idx].clone();
  res.sharpness_best_single = best_sharp;
  res.valid_roi = cv::Rect(0, 0, frames[0].cols, frames[0].rows);

  if (frames.size() == 1) {
    res.fused_bgr = res.best_single_bgr.clone();
    res.keyframes_selected = 1;
    res.sharpness_stacked = best_sharp;
    res.sharpness_gain = 1.0;
    res.elapsed_ms =
        std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
    return res;
  }

  // Stage 1 + Stage 2: Dominant static segment selection, photometric norm, and 4-DOF chain alignment.
  std::vector<cv::Mat> aligned;
  std::vector<cv::Mat> full_warps;
  int anchor_local = 0;
  const int n = static_cast<int>(frames.size());
  std::vector<int> kept_flags(n, 0);

  if (cfg.align_frames) {
    const double scale =
        std::min(1.0, 320.0 / static_cast<double>(std::max(frames[0].cols, frames[0].rows)));
    std::vector<cv::Mat> grays_small(n);
    for (int i = 0; i < n; ++i) {
      cv::Mat g;
      cv::cvtColor(frames[i], g, cv::COLOR_BGR2GRAY);
      if (scale < 1.0) {
        cv::resize(g, grays_small[i], cv::Size(), scale, scale, cv::INTER_AREA);
      } else {
        grays_small[i] = g;
      }
    }

    std::vector<cv::Mat> adj_warps(n);
    for (int i = 0; i < n; ++i) adj_warps[i] = cv::Mat::eye(3, 3, CV_32F);
    std::vector<bool> adj_ok(n, false);
    std::vector<double> adj_err(n, 0.0);
    for (int i = 1; i < n; ++i) {
      adj_ok[i] = AlignPairCoarseToFine4Dof(grays_small[i - 1], grays_small[i],
                                            cfg.max_alignment_residual, adj_warps[i], &adj_err[i]);
    }

    int best_seg_start = 0;
    int best_seg_len = 1;
    int cur_start = 0;
    for (int i = 1; i <= n; ++i) {
      if (i == n || !adj_ok[i]) {
        const int len = i - cur_start;
        if (len > best_seg_len) {
          best_seg_len = len;
          best_seg_start = cur_start;
        }
        cur_start = i;
      }
    }

    const int seg_end = best_seg_start + best_seg_len - 1;
    const int anchor = best_seg_start + best_seg_len / 2;
    anchor_local = anchor - best_seg_start;

    int seg_best_idx = anchor;
    double seg_best_sharp = -1.0;
    for (int i = best_seg_start; i <= seg_end; ++i) {
      const double s = ComputeTiledSharpness(frames[i]);
      if (s > seg_best_sharp) {
        seg_best_sharp = s;
        seg_best_idx = i;
      }
    }
    res.best_single_bgr = frames[seg_best_idx].clone();
    res.sharpness_best_single = seg_best_sharp;

    std::vector<cv::Mat> to_anchor(n);
    for (int i = 0; i < n; ++i) to_anchor[i] = cv::Mat::eye(3, 3, CV_32F);
    for (int i = anchor + 1; i <= seg_end; ++i) {
      to_anchor[i] = adj_warps[i] * to_anchor[i - 1];
    }
    for (int i = anchor - 1; i >= best_seg_start; --i) {
      cv::Mat inv_w;
      cv::invert(adj_warps[i + 1], inv_w);
      to_anchor[i] = inv_w * to_anchor[i + 1];
    }

    const cv::Mat& ref_bgr = frames[anchor];
    if (best_seg_len >= 2) {
      for (int i = best_seg_start; i <= seg_end; ++i) {
        cv::Mat phot_bgr =
            (cfg.enable_photometric_norm && i != anchor)
                ? NormalizeExposureToRef(frames[i], ref_bgr)
                : frames[i].clone();

        cv::Mat full_w3 = to_anchor[i].clone();
        full_w3.at<float>(0, 2) = static_cast<float>(full_w3.at<float>(0, 2) / scale);
        full_w3.at<float>(1, 2) = static_cast<float>(full_w3.at<float>(1, 2) / scale);
        full_warps.push_back(full_w3);

        if (i == anchor) {
          aligned.push_back(std::move(phot_bgr));
        } else {
          cv::Mat warped;
          const cv::Mat w23 = full_w3(cv::Rect(0, 0, 3, 2));
          if (!GpuAccelerator::Instance().WarpAffineBgr(phot_bgr, w23, warped, true, true)) {
            cv::warpAffine(phot_bgr, warped, w23, phot_bgr.size(),
                           cv::INTER_LINEAR | cv::WARP_INVERSE_MAP, cv::BORDER_REFLECT);
          }
          aligned.push_back(std::move(warped));
        }
        kept_flags[i] = 1;
      }
      // Use photometrically normalized best single frame inside the segment for apples-to-apples comparison.
      res.best_single_bgr = aligned[seg_best_idx - best_seg_start].clone();
      res.sharpness_best_single = ComputeTiledSharpness(res.best_single_bgr);

      if (cfg.auto_crop_valid_roi) {
        res.valid_roi = ComputeValidOverlapRoi(full_warps, frames[0].size());
        // Crop to valid overlap BEFORE Stage 3/4 so BORDER_REFLECT edges never trigger false flow or pyramid halos.
        if (res.valid_roi.area() > 0 && res.valid_roi != cv::Rect(0, 0, frames[0].cols, frames[0].rows)) {
          for (auto& img : aligned) img = img(res.valid_roi).clone();
          res.best_single_bgr = res.best_single_bgr(res.valid_roi).clone();
          res.sharpness_best_single = ComputeTiledSharpness(res.best_single_bgr);
        }
      }
    }

    if (!cfg.debug_dump_dir.empty()) {
      for (int i = 0; i < n; ++i) {
        std::cout << "  [frame " << std::setw(2) << i << "] "
                  << (kept_flags[i] ? (i == anchor ? "ANCHOR" : "KEEP  ") : "DROP  ")
                  << " adj_err=" << std::fixed << std::setprecision(3) << adj_err[i]
                  << " tx=" << std::setprecision(1) << (to_anchor[i].at<float>(0, 2) / scale)
                  << " ty=" << (to_anchor[i].at<float>(1, 2) / scale)
                  << " s=" << std::setprecision(3) << std::hypot(to_anchor[i].at<float>(0, 0), to_anchor[i].at<float>(1, 0))
                  << " sharp=" << std::setprecision(1) << ComputeTiledSharpness(frames[i]) << "\n";
      }
      const int cols = 5;
      const int rows = (n + cols - 1) / cols;
      const int tw = 180;
      const int th = std::max(
          100, static_cast<int>(std::round(tw * static_cast<double>(frames[0].rows) / frames[0].cols)));
      cv::Mat sheet = cv::Mat::zeros(rows * th, cols * tw, CV_8UC3);
      for (int i = 0; i < n; ++i) {
        cv::Mat thumb;
        cv::resize(frames[i], thumb, cv::Size(tw, th), 0, 0, cv::INTER_AREA);
        const cv::Scalar col = kept_flags[i] ? cv::Scalar(40, 230, 60) : cv::Scalar(40, 50, 240);
        cv::rectangle(thumb, cv::Rect(0, 0, tw - 1, th - 1), col, 3);
        cv::putText(thumb, "#" + std::to_string(i) + (i == anchor ? "*" : ""),
                    cv::Point(8, 22), cv::FONT_HERSHEY_SIMPLEX, 0.65, col, 2);
        thumb.copyTo(sheet(cv::Rect((i % cols) * tw, (i / cols) * th, tw, th)));
      }
      cv::imwrite(cfg.debug_dump_dir + "/contact_sheet.png", sheet);
    }
  } else {
    anchor_local = best_idx;
    for (int i = 0; i < n; ++i) {
      aligned.push_back((cfg.enable_photometric_norm && i != best_idx)
                            ? NormalizeExposureToRef(frames[i], frames[best_idx])
                            : frames[i].clone());
    }
  }

  res.keyframes_selected = static_cast<int>(aligned.size());

  if (aligned.size() < 2) {
    res.fused_bgr = res.best_single_bgr.clone();
    res.fallback_triggered = true;
    res.sharpness_stacked = res.sharpness_best_single;
    res.sharpness_gain = 1.0;
    res.note = "Alignment residual exceeded threshold (live motion detected); fell back to sharpest single frame.";
    res.elapsed_ms =
        std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
    return res;
  }

  // Stage 3: DIS optical flow micro-motion compensation & localized de-ghosting mask.
  std::vector<cv::Mat> frame_lock_masks;
  cv::Mat global_lock_mask;
  CompensateLocalMicroMotion(aligned, anchor_local, cfg, frame_lock_masks, global_lock_mask,
                             res.motion_mask_vis, res.motion_locked_ratio);

  if (res.motion_locked_ratio > cfg.max_motion_lock_ratio) {
    res.fused_bgr = res.best_single_bgr.clone();
    res.fallback_triggered = true;
    res.sharpness_stacked = res.sharpness_best_single;
    res.sharpness_gain = 1.0;
    res.note = "Large non-rigid live motion detected (" +
               std::to_string(static_cast<int>(res.motion_locked_ratio * 100.0)) +
               "% area); fell back to sharpest single frame.";
    if (!cfg.debug_dump_dir.empty() && !res.motion_mask_vis.empty()) {
      cv::imwrite(cfg.debug_dump_dir + "/flow_motion_mask.png", res.motion_mask_vis);
    }
    res.elapsed_ms =
        std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
    return res;
  }

  // Stage 4: PCA optimal contrast projection + spatial depth consistency + PMax / DMap fusion.
  const cv::Vec3f pca_w = ComputePcaGrayWeights(aligned);
  const int m = static_cast<int>(aligned.size());
  const cv::Size sz = aligned[0].size();

  std::vector<cv::Mat> energies(m);
  cv::Mat best_energy_map = cv::Mat::zeros(sz, CV_32F);
  cv::Mat z_raw = cv::Mat::zeros(sz, CV_8U);
  for (int i = 0; i < m; ++i) {
    energies[i] = ComputeFocusEnergy(aligned[i], pca_w);
    // Suppress moving pixels from non-anchor frames so passing organisms stay ghost-free.
    if (i != anchor_local && !frame_lock_masks[i].empty()) {
      energies[i].setTo(0.0f, frame_lock_masks[i] > 0);
    }
    if (i == 0) {
      best_energy_map = energies[0].clone();
      z_raw.setTo(0);
    } else {
      cv::Mat better = energies[i] > best_energy_map;
      energies[i].copyTo(best_energy_map, better);
      z_raw.setTo(static_cast<uchar>(i), better);
    }
  }

  // 5x5 median filter removes isolated single-pixel depth noise.
  cv::Mat z_smooth;
  cv::medianBlur(z_raw, z_smooth, 5);
  {
    cv::Mat z_norm;
    z_smooth.convertTo(z_norm, CV_8U, 255.0 / std::max(1, m - 1));
    cv::applyColorMap(z_norm, res.depth_map_vis, cv::COLORMAP_TURBO);
  }

  cv::Mat fused_full;
  if (cfg.fusion_mode == FusionMode::kDMap) {
    // Energy-modulated depth-map fusion: enforces spatial depth smoothness without
    // letting blurred intermediate frames win at foreground/background jump boundaries.
    cv::Mat z_cont;
    z_smooth.convertTo(z_cont, CV_32F);
    cv::bilateralFilter(z_cont.clone(), z_cont, 9, 2.5, 5.0);

    constexpr float kSigmaZ = 1.6f;
    if (!GpuAccelerator::Instance().FuseFocusDMap(aligned, energies, frame_lock_masks, z_cont,
                                                  anchor_local, kSigmaZ, fused_full)) {
      cv::Mat accum = cv::Mat::zeros(sz, CV_32FC3);
      cv::Mat w_sum = cv::Mat::zeros(sz, CV_32F);
      for (int i = 0; i < m; ++i) {
        cv::Mat dz = z_cont - static_cast<float>(i);
        cv::Mat depth_w, energy_w;
        cv::exp(-0.5f * dz.mul(dz) / (kSigmaZ * kSigmaZ), depth_w);
        cv::multiply(energies[i], energies[i], energy_w);
        cv::Mat w = depth_w.mul(energy_w + 1e-4f);
        if (i != anchor_local && !frame_lock_masks[i].empty()) {
          w.setTo(0.0f, frame_lock_masks[i] > 0);
        }
        w += (i == anchor_local ? 1e-6f : 1e-8f);
        cv::Mat f32, w3;
        aligned[i].convertTo(f32, CV_32FC3);
        cv::cvtColor(w, w3, cv::COLOR_GRAY2BGR);
        accum += f32.mul(w3);
        w_sum += w;
      }
      cv::Mat w3_sum;
      cv::cvtColor(w_sum, w3_sum, cv::COLOR_GRAY2BGR);
      cv::divide(accum, w3_sum, accum);
      accum.convertTo(fused_full, CV_8UC3);
    }
  } else {
    // PMax multi-scale Laplacian fusion with motion-lock suppression.
    const int min_dim = std::min(sz.width, sz.height);
    const int max_levels = std::max(1, static_cast<int>(std::floor(std::log2(min_dim))) - 3);
    const int levels = std::clamp(cfg.pyramid_levels, 1, max_levels);

    std::vector<cv::Mat> weights;
    if (!GpuAccelerator::Instance().ComputeFocusPMaxWeights(energies, frame_lock_masks,
                                                            anchor_local, weights)) {
      weights.resize(m);
      cv::Mat weight_sum = cv::Mat::zeros(sz, CV_32F);
      for (int i = 0; i < m; ++i) {
        weights[i] = EnergyToWeight(energies[i]);
        if (i != anchor_local && !frame_lock_masks[i].empty()) {
          weights[i].setTo(1e-10f, frame_lock_masks[i] > 0);
        }
        weight_sum += weights[i];
      }
      for (auto& w : weights) cv::divide(w, weight_sum, w);
    }

    std::vector<cv::Mat> blended_pyr(levels);
    std::vector<cv::Mat> best_band_e(levels - 1);
    for (int i = 0; i < m; ++i) {
      cv::Mat f32;
      aligned[i].convertTo(f32, CV_32FC3);
      auto l_img = BuildLaplacianPyramid(f32, levels);
      auto g_w = BuildGaussianPyramid(weights[i], levels);
      auto g_lock = (i != anchor_local && !frame_lock_masks[i].empty())
                        ? BuildGaussianPyramid(frame_lock_masks[i], levels)
                        : std::vector<cv::Mat>{};

      for (int l = 0; l < levels - 1; ++l) {
        cv::Mat abs_l, energy;
        cv::cvtColor(cv::abs(l_img[l]), abs_l, cv::COLOR_BGR2GRAY);
        cv::GaussianBlur(abs_l, energy, cv::Size(5, 5), 1.0);
        if (!g_lock.empty()) {
          energy.setTo(-1.0f, g_lock[l] > 16);
        }
        if (i == 0) {
          best_band_e[l] = energy;
          blended_pyr[l] = l_img[l].clone();
        } else {
          cv::Mat better = energy > best_band_e[l];
          l_img[l].copyTo(blended_pyr[l], better);
          energy.copyTo(best_band_e[l], better);
        }
      }

      const int base = levels - 1;
      cv::Mat w3;
      cv::cvtColor(g_w[base], w3, cv::COLOR_GRAY2BGR);
      cv::Mat weighted_base = l_img[base].mul(w3);
      if (i == 0) {
        blended_pyr[base] = weighted_base;
      } else {
        blended_pyr[base] += weighted_base;
      }
    }

    cv::Mat recon = blended_pyr[levels - 1];
    for (int l = levels - 2; l >= 0; --l) {
      cv::Mat up;
      cv::pyrUp(recon, up, blended_pyr[l].size());
      recon = up + blended_pyr[l];
    }
    recon.convertTo(fused_full, CV_8UC3);
  }

  // Stage 5: Final assignment & diagnostic dumps (valid_roi already cropped pre-Stage 3).
  res.fused_bgr = std::move(fused_full);

  if (!cfg.debug_dump_dir.empty()) {
    if (!res.depth_map_vis.empty()) {
      cv::imwrite(cfg.debug_dump_dir + "/depth_map.png", res.depth_map_vis);
    }
    if (!res.motion_mask_vis.empty()) {
      cv::imwrite(cfg.debug_dump_dir + "/flow_motion_mask.png", res.motion_mask_vis);
    }
  }

  res.sharpness_stacked = ComputeTiledSharpness(res.fused_bgr);
  res.sharpness_gain =
      res.sharpness_stacked / std::max(res.sharpness_best_single, 1e-6);
  res.elapsed_ms =
      std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
  return res;
}

FocusStackResult FocusStacker::StackVideo(const std::string& video_path,
                                          const FocusStackConfig& cfg,
                                          FramePreprocessFn pre_fn) {
  const auto t0 = std::chrono::steady_clock::now();
  FocusStackResult res;
  VideoFileSource src(video_path);
  if (!src.Open()) {
    res.note = "Failed to open video file.";
    return res;
  }

  // Stage 0: Stream candidate frames, drop momentary tremor blur dips,
  // and adaptively sample by cumulative focal-plane change distance.
  const auto meta = src.Metadata();
  const double fps = meta.fps > 0.1 ? meta.fps : 30.0;
  const bool use_trim = (cfg.trim_end_sec > cfg.trim_start_sec && cfg.trim_end_sec > 0.0);
  const int64_t start_idx =
      use_trim ? std::max<int64_t>(0, static_cast<int64_t>(std::floor(cfg.trim_start_sec * fps))) : 0;
  const int64_t end_idx =
      (use_trim && meta.frame_count > 0)
          ? std::min<int64_t>(meta.frame_count, static_cast<int64_t>(std::ceil(cfg.trim_end_sec * fps)))
          : (use_trim ? static_cast<int64_t>(std::ceil(cfg.trim_end_sec * fps)) : meta.frame_count);
  const int64_t span_frames = (end_idx > start_idx) ? (end_idx - start_idx) : meta.frame_count;

  const int target_sample = std::min(90, std::max(cfg.max_frames * 3, 24));
  int stride = std::max(1, cfg.min_frame_stride);
  if (span_frames > target_sample) {
    stride = std::max(stride, static_cast<int>(span_frames / target_sample));
  }

  std::vector<cv::Mat> candidates;
  std::vector<double> scores;
  FramePacket pkt;
  int total_read = 0;
  int64_t idx = 0;
  while (true) {
    if (use_trim && end_idx > 0 && idx >= end_idx) break;
    if (idx < start_idx || ((idx - start_idx) % stride) != 0) {
      if (!src.SkipFrame()) break;
      ++idx;
      ++total_read;
      continue;
    }
    if (!src.NextFrame(pkt)) break;
    const int64_t cur_i = idx;
    ++idx;
    ++total_read;
    cv::Mat frame = pre_fn ? pre_fn(pkt.bgr, cur_i) : pkt.bgr;
    if (frame.empty()) continue;
    scores.push_back(MicroIsp::ComputeSharpness(frame));
    candidates.push_back(frame.clone());
  }
  src.Close();

  if (candidates.empty()) {
    res.note = "Video contained zero readable frames.";
    return res;
  }

  // Drop momentary hand-shake blur dips and severely out-of-focus outliers.
  const double peak = *std::max_element(scores.begin(), scores.end());
  std::vector<cv::Mat> filtered;
  int dropped_blur = 0;
  for (size_t i = 0; i < candidates.size(); ++i) {
    const bool is_blur_dip =
        (i > 0 && i + 1 < candidates.size()) &&
        (scores[i] < 0.60 * std::min(scores[i - 1], scores[i + 1]));
    if (is_blur_dip || scores[i] < peak * 0.15) {
      ++dropped_blur;
      continue;
    }
    filtered.push_back(std::move(candidates[i]));
  }
  if (filtered.empty()) {
    filtered.push_back(std::move(candidates[0]));
  }

  // Adaptive Z-sweep sampling by cumulative normalized 4x4 tile sharpness arc length.
  std::vector<cv::Mat> selected;
  if (static_cast<int>(filtered.size()) <= cfg.max_frames) {
    selected = std::move(filtered);
  } else {
    const int f_cnt = static_cast<int>(filtered.size());
    std::vector<std::array<double, 16>> tile_vecs(f_cnt);
    for (int i = 0; i < f_cnt; ++i) tile_vecs[i] = ComputeTileSharpVector(filtered[i]);

    std::vector<double> cum_z(f_cnt, 0.0);
    for (int i = 1; i < f_cnt; ++i) {
      double dz = 0.0;
      for (int k = 0; k < 16; ++k) dz += std::abs(tile_vecs[i][k] - tile_vecs[i - 1][k]);
      // Small floor keeps gentle sweeps monotonic even in low-texture intervals.
      cum_z[i] = cum_z[i - 1] + std::max(0.02, dz);
    }

    selected.reserve(cfg.max_frames);
    const double total_z = cum_z.back();
    int last_pick = -1;
    for (int k = 0; k < cfg.max_frames; ++k) {
      const double target =
          (total_z * static_cast<double>(k)) / static_cast<double>(std::max(1, cfg.max_frames - 1));
      auto it = std::lower_bound(cum_z.begin(), cum_z.end(), target);
      int pick = static_cast<int>(std::distance(cum_z.begin(), it));
      pick = std::clamp(pick, last_pick + 1, f_cnt - (cfg.max_frames - k));
      selected.push_back(filtered[pick]);
      last_pick = pick;
    }
  }

  res = StackFrames(selected, cfg);
  res.total_frames_read = total_read;
  res.blur_frames_dropped = dropped_blur;
  res.elapsed_ms =
      std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
  return res;
}

}  // namespace openscopy
