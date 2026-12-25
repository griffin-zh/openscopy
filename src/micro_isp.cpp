#include "openscopy/micro_isp.h"

#include <algorithm>
#include <cmath>
#include <vector>

#include <opencv2/imgproc.hpp>

namespace openscopy {

bool MicroIsp::SetFlatFieldReference(const cv::Mat& flat_bgr, std::string* error_msg) {
  if (flat_bgr.empty() || flat_bgr.type() != CV_8UC3) {
    if (error_msg) *error_msg = "Flat reference must be non-empty 8-bit BGR image.";
    return false;
  }

  cv::Mat gray;
  cv::cvtColor(flat_bgr, gray, cv::COLOR_BGR2GRAY);
  cv::Mat smooth;
  cv::GaussianBlur(gray, smooth, cv::Size(31, 31), 0.0);
  cv::Mat residual;
  cv::absdiff(gray, smooth, residual);
  cv::Scalar mean_r, std_r;
  cv::meanStdDev(residual, mean_r, std_r);

  // Guard against using a frame with actual specimen features as flat background.
  if (mean_r[0] > 8.0 || std_r[0] > 12.0) {
    if (error_msg) {
      *error_msg = "Flat-field reference contains strong specimen structures; capture an empty slide area.";
    }
    return false;
  }

  cv::Mat flat_f32;
  flat_bgr.convertTo(flat_f32, CV_32FC3);
  cv::GaussianBlur(flat_f32, flat_f32, cv::Size(7, 7), 2.0);
  const cv::Scalar mean_bgr = cv::mean(flat_f32);

  std::vector<cv::Mat> ch(3);
  cv::split(flat_f32, ch);
  for (int c = 0; c < 3; ++c) {
    cv::Mat denom;
    cv::max(ch[c], 10.0f, denom);
    cv::divide(static_cast<float>(mean_bgr[c]), denom, ch[c]);
    cv::min(ch[c], 2.5f, ch[c]);
    cv::max(ch[c], 0.5f, ch[c]);
  }
  cv::merge(ch, flat_gain_map_32f_);
  return true;
}

bool MicroIsp::HasFlatFieldReference() const { return !flat_gain_map_32f_.empty(); }

void MicroIsp::ClearFlatFieldReference() { flat_gain_map_32f_.release(); }

EyepieceCrop MicroIsp::DetectEyepieceCircle(const cv::Mat& bgr) {
  EyepieceCrop result;
  if (bgr.empty() || bgr.cols < 64 || bgr.rows < 64) return result;

  const double scale = std::min(1.0, 360.0 / static_cast<double>(std::max(bgr.cols, bgr.rows)));
  cv::Mat small;
  if (scale < 1.0) {
    cv::resize(bgr, small, cv::Size(), scale, scale, cv::INTER_AREA);
  } else {
    small = bgr;
  }

  // Check if all four corners are dark (strong indicator of eyepiece vignetting).
  const int patch = std::max(4, std::min(small.cols, small.rows) / 16);
  auto corner_mean = [&](int x, int y) {
    return cv::mean(small(cv::Rect(x, y, patch, patch)));
  };
  const double c0 = (corner_mean(0, 0)[0] + corner_mean(0, 0)[1] + corner_mean(0, 0)[2]) / 3.0;
  const double c1 = (corner_mean(small.cols - patch, 0)[0] + corner_mean(small.cols - patch, 0)[1] +
                     corner_mean(small.cols - patch, 0)[2]) / 3.0;
  const double c2 = (corner_mean(0, small.rows - patch)[0] + corner_mean(0, small.rows - patch)[1] +
                     corner_mean(0, small.rows - patch)[2]) / 3.0;
  const double c3 = (corner_mean(small.cols - patch, small.rows - patch)[0] +
                     corner_mean(small.cols - patch, small.rows - patch)[1] +
                     corner_mean(small.cols - patch, small.rows - patch)[2]) / 3.0;
  if (std::max({c0, c1, c2, c3}) > 30.0) {
    return result;
  }

  cv::Mat gray;
  cv::cvtColor(small, gray, cv::COLOR_BGR2GRAY);
  double min_v = 0.0, max_v = 0.0;
  cv::minMaxLoc(gray, &min_v, &max_v);
  if (max_v < 25.0) return result;

  cv::Mat mask;
  const double thresh = std::max(14.0, max_v * 0.12);
  cv::threshold(gray, mask, thresh, 255, cv::THRESH_BINARY);
  cv::morphologyEx(mask, mask, cv::MORPH_CLOSE,
                   cv::getStructuringElement(cv::MORPH_ELLIPSE, cv::Size(9, 9)));

  std::vector<std::vector<cv::Point>> contours;
  cv::findContours(mask, contours, cv::RETR_EXTERNAL, cv::CHAIN_APPROX_SIMPLE);
  if (contours.empty()) return result;

  const auto best_it = std::max_element(
      contours.begin(), contours.end(),
      [](const auto& a, const auto& b) { return cv::contourArea(a) < cv::contourArea(b); });
  const double area = cv::contourArea(*best_it);
  const double frame_area = static_cast<double>(small.cols * small.rows);
  if (area < frame_area * 0.12 || area > frame_area * 0.88) return result;

  cv::Point2f center_s;
  float radius_s = 0.0f;
  cv::minEnclosingCircle(*best_it, center_s, radius_s);
  const double circle_area = CV_PI * radius_s * radius_s;
  const double fill_ratio = area / std::max(circle_area, 1.0);
  if (fill_ratio < 0.65) return result;

  // Use inscribed square inside detected eyepiece circle to eliminate black corners cleanly.
  const float inv_scale = static_cast<float>(1.0 / scale);
  result.center = cv::Point2f(center_s.x * inv_scale, center_s.y * inv_scale);
  result.radius = radius_s * inv_scale;
  const int half_side = static_cast<int>(result.radius * 0.68f);
  const int x0 = std::clamp(static_cast<int>(result.center.x) - half_side, 0, bgr.cols - 1);
  const int y0 = std::clamp(static_cast<int>(result.center.y) - half_side, 0, bgr.rows - 1);
  const int x1 = std::clamp(static_cast<int>(result.center.x) + half_side, x0 + 1, bgr.cols);
  const int y1 = std::clamp(static_cast<int>(result.center.y) + half_side, y0 + 1, bgr.rows);
  if ((x1 - x0) < 64 || (y1 - y0) < 64) return result;

  result.roi = cv::Rect(x0, y0, x1 - x0, y1 - y0);
  result.valid = true;
  return result;
}

cv::Mat MicroIsp::CropFrame(const cv::Mat& bgr, const EyepieceCrop& crop) {
  if (!crop.valid || bgr.empty()) return bgr;
  const cv::Rect clamped = crop.roi & cv::Rect(0, 0, bgr.cols, bgr.rows);
  if (clamped.width < 16 || clamped.height < 16) return bgr;
  return bgr(clamped).clone();
}

double MicroIsp::ComputeSharpness(const cv::Mat& bgr) {
  if (bgr.empty()) return 0.0;
  cv::Mat work = bgr;
  if (bgr.cols > 320) {
    const double s = 320.0 / static_cast<double>(bgr.cols);
    cv::resize(bgr, work, cv::Size(), s, s, cv::INTER_AREA);
  }
  cv::Mat gray;
  if (work.channels() == 3) {
    cv::cvtColor(work, gray, cv::COLOR_BGR2GRAY);
  } else {
    gray = work;
  }
  cv::Mat gray32;
  gray.convertTo(gray32, CV_32F);

  cv::Mat lap;
  cv::Laplacian(gray32, lap, CV_32F, 3);
  cv::Scalar mean_l, std_l;
  cv::meanStdDev(lap, mean_l, std_l);
  const double lap_var = std_l[0] * std_l[0];

  cv::Mat gx, gy;
  cv::Sobel(gray32, gx, CV_32F, 1, 0, 3);
  cv::Sobel(gray32, gy, CV_32F, 0, 1, 3);
  cv::Mat grad_sq;
  cv::add(gx.mul(gx), gy.mul(gy), grad_sq);
  const double tenengrad = cv::mean(grad_sq)[0];

  return lap_var + 0.1 * tenengrad;
}

cv::Mat MicroIsp::ApplyBlindFlatField(const cv::Mat& bgr) {
  // Compute illumination gain map at 1/8 scale for ~16x speedup over full-res float division.
  const double ds = 0.125;
  cv::Mat small;
  cv::resize(bgr, small, cv::Size(), ds, ds, cv::INTER_AREA);
  const int ksize = std::max(9, (std::min(small.cols, small.rows) / 3) | 1);
  cv::Mat bg_small;
  cv::GaussianBlur(small, bg_small, cv::Size(ksize, ksize), 0.0);

  cv::Mat bg_f;
  bg_small.convertTo(bg_f, CV_32FC3);
  const cv::Scalar mean_bg = cv::mean(bg_f);

  std::vector<cv::Mat> bg_ch(3);
  cv::split(bg_f, bg_ch);
  for (int c = 0; c < 3; ++c) {
    cv::Mat denom;
    cv::max(bg_ch[c], 15.0f, denom);
    cv::divide(static_cast<float>(mean_bg[c]), denom, bg_ch[c]);
    cv::min(bg_ch[c], 1.85f, bg_ch[c]);
    cv::max(bg_ch[c], 0.65f, bg_ch[c]);
  }
  cv::Mat gain_small, gain_full;
  cv::merge(bg_ch, gain_small);
  cv::resize(gain_small, gain_full, bgr.size(), 0.0, 0.0, cv::INTER_LINEAR);

  cv::Mat src_f, out;
  bgr.convertTo(src_f, CV_32FC3);
  cv::multiply(src_f, gain_full, src_f);
  src_f.convertTo(out, CV_8UC3);
  return out;
}

cv::Mat MicroIsp::ApplyAutoWhiteBalance(const cv::Mat& bgr) {
  cv::Mat small;
  cv::resize(bgr, small, cv::Size(), 0.25, 0.25, cv::INTER_AREA);
  cv::Mat gray;
  cv::cvtColor(small, gray, cv::COLOR_BGR2GRAY);
  cv::Mat mask = (gray > 20) & (gray < 245);
  if (cv::countNonZero(mask) < 32) return bgr;

  const cv::Scalar m = cv::mean(small, mask);
  const double avg = (m[0] + m[1] + m[2]) / 3.0;
  if (avg < 5.0) return bgr;

  const double g0 = std::clamp(avg / std::max(m[0], 1.0), 0.72, 1.38);
  const double g1 = std::clamp(avg / std::max(m[1], 1.0), 0.72, 1.38);
  const double g2 = std::clamp(avg / std::max(m[2], 1.0), 0.72, 1.38);

  // Single 256-entry 3-channel LUT avoids full-res split/merge/float overhead.
  cv::Mat lut(1, 256, CV_8UC3);
  auto* p = lut.ptr<cv::Vec3b>(0);
  for (int i = 0; i < 256; ++i) {
    p[i][0] = cv::saturate_cast<uchar>(i * g0);
    p[i][1] = cv::saturate_cast<uchar>(i * g1);
    p[i][2] = cv::saturate_cast<uchar>(i * g2);
  }
  cv::Mat out;
  cv::LUT(bgr, lut, out);
  return out;
}

cv::Mat MicroIsp::ApplyDarkfieldDenoise(const cv::Mat& bgr) {
  cv::Mat out;
  cv::medianBlur(bgr, out, 3);
  return out;
}

cv::Mat MicroIsp::OverlayFocusPeaking(const cv::Mat& bgr, double threshold) {
  // Compute gradient mask at half resolution for low-latency realtime preview.
  cv::Mat small, gray, gx, gy, mag_small, mask;
  cv::resize(bgr, small, cv::Size(), 0.5, 0.5, cv::INTER_AREA);
  cv::cvtColor(small, gray, cv::COLOR_BGR2GRAY);
  cv::Sobel(gray, gx, CV_16S, 1, 0, 3);
  cv::Sobel(gray, gy, CV_16S, 0, 1, 3);
  cv::addWeighted(cv::abs(gx), 0.5, cv::abs(gy), 0.5, 0.0, mag_small, CV_8U);
  cv::resize(mag_small > threshold, mask, bgr.size(), 0.0, 0.0, cv::INTER_NEAREST);

  cv::Mat out = bgr.clone();
  out.setTo(cv::Scalar(40, 255, 80), mask);
  return out;
}

cv::Mat MicroIsp::Process(const cv::Mat& bgr, const IspConfig& cfg) const {
  if (bgr.empty()) return {};
  // Always allocate a fresh output buffer; OpenCV convertTo mutates shared headers in-place.
  cv::Mat cur = bgr.clone();

  if (!flat_gain_map_32f_.empty()) {
    cv::Mat gain_resized = flat_gain_map_32f_;
    if (gain_resized.size() != cur.size()) {
      cv::resize(flat_gain_map_32f_, gain_resized, cur.size(), 0.0, 0.0, cv::INTER_LINEAR);
    }
    cv::Mat f32;
    cur.convertTo(f32, CV_32FC3);
    cv::multiply(f32, gain_resized, f32);
    cv::Mat dst;
    f32.convertTo(dst, CV_8UC3);
    cur = std::move(dst);
  } else if (cfg.enable_blind_flat_field) {
    cur = ApplyBlindFlatField(cur);
  }

  if (cfg.enable_auto_white_balance) {
    cur = ApplyAutoWhiteBalance(cur);
  }
  if (cfg.enable_darkfield_denoise) {
    cur = ApplyDarkfieldDenoise(cur);
  }
  if (cfg.enable_focus_peaking) {
    cur = OverlayFocusPeaking(cur, cfg.peaking_threshold);
  }
  return cur;
}

}  // namespace openscopy
