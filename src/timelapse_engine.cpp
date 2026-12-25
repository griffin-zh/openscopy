#include "openscope/timelapse_engine.h"

#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <filesystem>
#include <fstream>
#include <iomanip>
#include <memory>
#include <numeric>
#include <sstream>

#include <opencv2/imgcodecs.hpp>
#include <opencv2/imgproc.hpp>
#include <opencv2/video/tracking.hpp>
#include <opencv2/videoio.hpp>

#include "openscope/frame_source.h"
#include "openscope/micro_isp.h"

namespace openscope {

namespace {

namespace fs = std::filesystem;

constexpr double kPi = 3.14159265358979323846;

bool OpenTimelapseWriter(cv::VideoWriter& writer, const std::string& path, double fps,
                         const cv::Size& size) {
  const int codecs[] = {
      cv::VideoWriter::fourcc('H', '2', '6', '4'),
      cv::VideoWriter::fourcc('a', 'v', 'c', '1'),
      cv::VideoWriter::fourcc('m', 'p', '4', 'v'),
      cv::VideoWriter::fourcc('M', 'J', 'P', 'G'),
  };
  for (int fourcc : codecs) {
    if (writer.open(path, cv::CAP_MSMF, fourcc, fps, size, true)) return true;
    if (writer.open(path, fourcc, fps, size, true)) return true;
  }
  return false;
}

struct LabBgStats {
  double l_mean = 50.0;  // CIE L* in [0, 100]
  double a_mean = 0.0;   // CIE a* in [-128, 127]
  double b_mean = 0.0;   // CIE b* in [-128, 127]
};

// Anchor photometric stats on a sequence-consistent background luminance quantile band.
LabBgStats MeasureLabBackground(const cv::Mat& bgr, double q_lo, double q_hi,
                                double* out_median_l = nullptr) {
  cv::Mat small;
  const double s = std::min(1.0, 240.0 / static_cast<double>(std::max(bgr.cols, bgr.rows)));
  if (s < 1.0) {
    cv::resize(bgr, small, cv::Size(), s, s, cv::INTER_AREA);
  } else {
    small = bgr;
  }

  cv::Mat f32, lab;
  small.convertTo(f32, CV_32FC3, 1.0 / 255.0);
  cv::cvtColor(f32, lab, cv::COLOR_BGR2Lab);

  std::vector<float> valid_l;
  valid_l.reserve(static_cast<size_t>(lab.rows * lab.cols));
  for (int y = 0; y < lab.rows; ++y) {
    const auto* row = lab.ptr<cv::Vec3f>(y);
    for (int x = 0; x < lab.cols; ++x) {
      const float l = row[x][0];
      if (l > 4.0f && l < 96.0f) valid_l.push_back(l);
    }
  }

  if (valid_l.size() < 64) {
    const cv::Scalar m = cv::mean(lab);
    if (out_median_l) *out_median_l = m[0];
    return {m[0], m[1], m[2]};
  }

  std::sort(valid_l.begin(), valid_l.end());
  if (out_median_l) *out_median_l = valid_l[valid_l.size() / 2];
  const float l_lo = valid_l[static_cast<size_t>(q_lo * (valid_l.size() - 1))];
  const float l_hi = valid_l[static_cast<size_t>(q_hi * (valid_l.size() - 1))];

  double sum_l = 0.0;
  double sum_a = 0.0;
  double sum_b = 0.0;
  int count = 0;
  for (int y = 0; y < lab.rows; ++y) {
    const auto* row = lab.ptr<cv::Vec3f>(y);
    for (int x = 0; x < lab.cols; ++x) {
      const float l = row[x][0];
      if (l >= l_lo && l <= l_hi) {
        sum_l += l;
        sum_a += row[x][1];
        sum_b += row[x][2];
        ++count;
      }
    }
  }
  if (count < 32) {
    const cv::Scalar m = cv::mean(lab);
    return {m[0], m[1], m[2]};
  }
  return {sum_l / count, sum_a / count, sum_b / count};
}

std::vector<double> MedianFilter1D(const std::vector<double>& curve, int window) {
  const int n = static_cast<int>(curve.size());
  if (n < 3 || window < 3) return curve;
  const int half = std::max(1, window / 2);
  std::vector<double> out(n);
  std::vector<double> buf;
  buf.reserve(static_cast<size_t>(2 * half + 1));
  for (int i = 0; i < n; ++i) {
    buf.clear();
    for (int k = -half; k <= half; ++k) {
      buf.push_back(curve[std::clamp(i + k, 0, n - 1)]);
    }
    std::sort(buf.begin(), buf.end());
    out[i] = buf[buf.size() / 2];
  }
  return out;
}

std::vector<double> GaussianSmooth1D(const std::vector<double>& curve, int window) {
  const int n = static_cast<int>(curve.size());
  if (n < 3 || window < 3) return curve;
  const int half = std::max(1, window / 2);
  const double sigma = std::max(1.0, window / 3.5);
  std::vector<double> kernel(2 * half + 1);
  for (int k = -half; k <= half; ++k) {
    kernel[k + half] = std::exp(-0.5 * (k * k) / (sigma * sigma));
  }

  std::vector<double> out(n);
  for (int i = 0; i < n; ++i) {
    double acc = 0.0;
    double wsum = 0.0;
    for (int k = -half; k <= half; ++k) {
      const int idx = std::clamp(i + k, 0, n - 1);
      const double w = kernel[k + half];
      acc += curve[idx] * w;
      wsum += w;
    }
    out[i] = acc / std::max(wsum, 1e-9);
  }
  return out;
}

double ComputeMeanDeltaL(const std::vector<LabBgStats>& stats) {
  if (stats.size() < 2) return 0.0;
  double sum = 0.0;
  for (size_t i = 1; i < stats.size(); ++i) {
    sum += std::abs(stats[i].l_mean - stats[i - 1].l_mean);
  }
  return sum / static_cast<double>(stats.size() - 1);
}

double ComputeMeanDeltaChroma(const std::vector<LabBgStats>& stats) {
  if (stats.size() < 2) return 0.0;
  double sum = 0.0;
  for (size_t i = 1; i < stats.size(); ++i) {
    sum += std::hypot(stats[i].a_mean - stats[i - 1].a_mean,
                      stats[i].b_mean - stats[i - 1].b_mean);
  }
  return sum / static_cast<double>(stats.size() - 1);
}

// Applies decoupled EV luminance gain (with highlight soft roll-off) and tapered Lab chroma shift.
cv::Mat ApplyLabPhotometricCorrection(const cv::Mat& bgr, double ev_gain, double da, double db) {
  if (std::abs(ev_gain - 1.0) < 1e-4 && std::abs(da) < 1e-3 && std::abs(db) < 1e-3) {
    return bgr;
  }

  cv::Mat f32, lab;
  bgr.convertTo(f32, CV_32FC3, 1.0 / 255.0);
  cv::cvtColor(f32, lab, cv::COLOR_BGR2Lab);

  const float g = static_cast<float>(std::clamp(ev_gain, 0.68, 1.45));
  const float fa = static_cast<float>(std::clamp(da, -16.0, 16.0));
  const float fb = static_cast<float>(std::clamp(db, -16.0, 16.0));
  const bool apply_chroma = (std::abs(fa) >= 1e-3f || std::abs(fb) >= 1e-3f);

  for (int y = 0; y < lab.rows; ++y) {
    auto* row = lab.ptr<cv::Vec3f>(y);
    for (int x = 0; x < lab.cols; ++x) {
      float l = row[x][0];
      float l_scaled = l * g;
      // Smooth C1 shoulder above L*=85 prevents harsh highlight clipping on brightfield slides.
      if (l_scaled > 85.0f) {
        l_scaled = 85.0f + 15.0f * std::tanh((l_scaled - 85.0f) / 15.0f);
      }
      l_scaled = std::clamp(l_scaled, 0.0f, 100.0f);
      row[x][0] = l_scaled;

      if (apply_chroma) {
        // Taper chroma correction to zero in pure blacks and blown highlights.
        const float w_lo = std::clamp((l_scaled - 4.0f) / 14.0f, 0.0f, 1.0f);
        const float w_hi = std::clamp((98.5f - l_scaled) / 8.5f, 0.0f, 1.0f);
        const float w = w_lo * w_hi;
        row[x][1] = std::clamp(row[x][1] + fa * w, -127.0f, 127.0f);
        row[x][2] = std::clamp(row[x][2] + fb * w, -127.0f, 127.0f);
      }
    }
  }

  cv::Mat bgr_f32, out;
  cv::cvtColor(lab, bgr_f32, cv::COLOR_Lab2BGR);
  bgr_f32.convertTo(out, CV_8UC3, 255.0);
  return out;
}

struct SimilarityStep {
  double dx = 0.0;      // Center-pivoted full-res translation X
  double dy = 0.0;      // Center-pivoted full-res translation Y
  double dtheta = 0.0;  // Radians
  double dlogs = 0.0;   // Natural log scale change
  bool valid = false;
};

struct Pose4D {
  double x = 0.0;
  double y = 0.0;
  double theta = 0.0;
  double logs = 0.0;
};

// Soft-clamps trajectory corrections in the outer 30% margin so borders cushion smoothly without jerk.
double SoftClamp(double v, double limit) {
  if (limit <= 1e-6) return 0.0;
  const double knee = 0.70 * limit;
  const double av = std::abs(v);
  if (av <= knee) return v;
  const double span = 0.30 * limit;
  const double shaped = knee + span * std::tanh((av - knee) / span);
  return (v >= 0.0) ? shaped : -shaped;
}

double ComputeTrajectoryAccel(const std::vector<Pose4D>& path) {
  if (path.size() < 3) return 0.0;
  double sum = 0.0;
  for (size_t i = 1; i + 1 < path.size(); ++i) {
    const double ax = path[i + 1].x - 2.0 * path[i].x + path[i - 1].x;
    const double ay = path[i + 1].y - 2.0 * path[i].y + path[i - 1].y;
    sum += std::hypot(ax, ay);
  }
  return sum / static_cast<double>(path.size() - 2);
}

// Closed-form 4-DOF similarity fit over matched pairs, decomposed around the frame center.
bool FitSimilarity4D(const std::vector<cv::Point2f>& p, const std::vector<cv::Point2f>& q,
                     const std::vector<int>& idxs, double cx, double cy, double& a, double& b,
                     double& tx, double& ty, double& tcx, double& tcy) {
  if (idxs.size() < 2) return false;
  double mpx = 0.0, mpy = 0.0, mqx = 0.0, mqy = 0.0;
  for (int id : idxs) {
    mpx += p[id].x;
    mpy += p[id].y;
    mqx += q[id].x;
    mqy += q[id].y;
  }
  const double inv_n = 1.0 / static_cast<double>(idxs.size());
  mpx *= inv_n;
  mpy *= inv_n;
  mqx *= inv_n;
  mqy *= inv_n;

  double denom = 0.0, num_a = 0.0, num_b = 0.0;
  for (int id : idxs) {
    const double dpx = p[id].x - mpx;
    const double dpy = p[id].y - mpy;
    const double dqx = q[id].x - mqx;
    const double dqy = q[id].y - mqy;
    denom += dpx * dpx + dpy * dpy;
    num_a += dpx * dqx + dpy * dqy;
    num_b += dpx * dqy - dpy * dqx;
  }
  if (denom < 1.0) return false;

  a = num_a / denom;
  b = num_b / denom;
  tx = mqx - (a * mpx - b * mpy);
  ty = mqy - (b * mpx + a * mpy);
  tcx = (a * cx - b * cy + tx) - cx;
  tcy = (b * cx + a * cy + ty) - cy;
  return true;
}

// Estimates rigid 4-DOF motion (dx, dy, dtheta, dlogs) via KLT + deterministic 2-pt RANSAC.
// Requires inlier spatial spread across >= 3 quadrants so localized moving organisms cannot hijack pose.
SimilarityStep EstimateStep4D(const cv::Mat& prev_gray, const cv::Mat& cur_gray, double scale) {
  SimilarityStep step;
  std::vector<cv::Point2f> pts0;
  cv::goodFeaturesToTrack(prev_gray, pts0, 180, 0.015, 10.0);
  if (pts0.size() < 20) return step;

  std::vector<cv::Point2f> pts1, pts0_back;
  std::vector<uchar> st_fwd, st_bwd;
  std::vector<float> err_fwd, err_bwd;
  cv::calcOpticalFlowPyrLK(prev_gray, cur_gray, pts0, pts1, st_fwd, err_fwd, cv::Size(21, 21), 3);
  cv::calcOpticalFlowPyrLK(cur_gray, prev_gray, pts1, pts0_back, st_bwd, err_bwd, cv::Size(21, 21), 3);

  std::vector<cv::Point2f> p, q;
  p.reserve(pts0.size());
  q.reserve(pts0.size());
  for (size_t i = 0; i < pts0.size(); ++i) {
    if (!st_fwd[i] || !st_bwd[i]) continue;
    const double fb = std::hypot(pts0[i].x - pts0_back[i].x, pts0[i].y - pts0_back[i].y);
    if (fb <= 1.5) {
      p.push_back(pts0[i]);
      q.push_back(pts1[i]);
    }
  }
  const int n = static_cast<int>(p.size());
  if (n < 16) return step;

  const double cx = prev_gray.cols * 0.5;
  const double cy = prev_gray.rows * 0.5;
  std::vector<int> best_inliers;
  uint32_t rng_state = 0x9E3779B9u;
  auto next_rand = [&]() -> int {
    rng_state = rng_state * 1664525u + 1013904223u;
    return static_cast<int>(rng_state % static_cast<uint32_t>(n));
  };

  for (int iter = 0; iter < 64; ++iter) {
    const int i0 = next_rand();
    const int i1 = next_rand();
    if (i0 == i1) continue;
    double a = 1.0, b = 0.0, tx = 0.0, ty = 0.0, tcx = 0.0, tcy = 0.0;
    if (!FitSimilarity4D(p, q, {i0, i1}, cx, cy, a, b, tx, ty, tcx, tcy)) continue;
    const double sc = std::hypot(a, b);
    const double th = std::atan2(b, a);
    if (sc < 0.90 || sc > 1.11 || std::abs(th) > 0.14) continue;

    std::vector<int> inliers;
    inliers.reserve(n);
    for (int k = 0; k < n; ++k) {
      const double px = a * p[k].x - b * p[k].y + tx;
      const double py = b * p[k].x + a * p[k].y + ty;
      if (std::hypot(px - q[k].x, py - q[k].y) <= 1.6) {
        inliers.push_back(k);
      }
    }
    if (inliers.size() > best_inliers.size()) {
      best_inliers = std::move(inliers);
    }
  }

  if (static_cast<int>(best_inliers.size()) < 14 ||
      static_cast<double>(best_inliers.size()) / static_cast<double>(n) < 0.45) {
    return step;
  }

  // Verify inliers span at least 3 of 4 quadrants to reject localized moving foreground.
  std::array<int, 4> quad = {0, 0, 0, 0};
  for (int id : best_inliers) {
    const int qx = (p[id].x >= cx) ? 1 : 0;
    const int qy = (p[id].y >= cy) ? 2 : 0;
    quad[qx + qy]++;
  }
  int active_quads = 0;
  for (int c : quad) {
    if (c >= 2) ++active_quads;
  }
  if (active_quads < 3) return step;

  double a = 1.0, b = 0.0, tx = 0.0, ty = 0.0, tcx = 0.0, tcy = 0.0;
  if (!FitSimilarity4D(p, q, best_inliers, cx, cy, a, b, tx, ty, tcx, tcy)) return step;

  const double sc = std::clamp(std::hypot(a, b), 0.92, 1.08);
  const double th = std::clamp(std::atan2(b, a), -0.10, 0.10);
  const double dx_full = tcx / scale;
  const double dy_full = tcy / scale;
  if (std::hypot(dx_full, dy_full) > 60.0) return step;

  step.dx = dx_full;
  step.dy = dy_full;
  step.dtheta = th;
  step.dlogs = std::log(sc);
  step.valid = true;
  return step;
}

// 5-patch spatial rigidity consensus FFT phase correlation (used for kLock and low-texture fallback).
SimilarityStep EstimateStep5PatchFft(const cv::Mat& prev_f, const cv::Mat& cur_f,
                                     const std::vector<cv::Rect>& rois, const cv::Mat& hann,
                                     double scale) {
  SimilarityStep step;
  std::vector<cv::Point2d> valid_shifts;
  valid_shifts.reserve(rois.size());
  for (const auto& r : rois) {
    cv::Mat p0 = prev_f(r).clone();
    cv::Mat p1 = cur_f(r).clone();
    cv::Scalar m0, sd0, m1, sd1;
    cv::meanStdDev(p0, m0, sd0);
    cv::meanStdDev(p1, m1, sd1);
    if (sd0[0] < 2.5 || sd1[0] < 2.5) continue;
    p0 -= m0[0];
    p1 -= m1[0];
    double resp = 0.0;
    const cv::Point2d sh = cv::phaseCorrelate(p0, p1, hann, &resp);
    if (resp >= 0.22 && std::hypot(sh.x / scale, sh.y / scale) <= 15.0) {
      valid_shifts.push_back(sh);
    }
  }
  if (valid_shifts.size() < 4) return step;

  std::vector<double> xs, ys;
  xs.reserve(valid_shifts.size());
  ys.reserve(valid_shifts.size());
  for (const auto& v : valid_shifts) {
    xs.push_back(v.x);
    ys.push_back(v.y);
  }
  std::sort(xs.begin(), xs.end());
  std::sort(ys.begin(), ys.end());
  const double med_x = xs[xs.size() / 2];
  const double med_y = ys[ys.size() / 2];

  int inliers = 0;
  double sum_x = 0.0, sum_y = 0.0;
  for (const auto& v : valid_shifts) {
    if (std::hypot(v.x - med_x, v.y - med_y) <= 0.85) {
      sum_x += v.x;
      sum_y += v.y;
      ++inliers;
    }
  }
  if (inliers < 4) return step;

  step.dx = (sum_x / inliers) / scale;
  step.dy = (sum_y / inliers) / scale;
  step.valid = true;
  return step;
}

cv::Mat DrawTimecodeHud(const cv::Mat& bgr, const std::string& time_text, double speed_x) {
  cv::Mat out = bgr.clone();
  std::ostringstream oss;
  oss << time_text;
  if (speed_x >= 1.05) {
    oss << "  |  ";
    if (speed_x >= 100.0) {
      oss << static_cast<int>(std::lround(speed_x)) << "x";
    } else {
      oss << std::fixed << std::setprecision(1) << speed_x << "x";
    }
  }
  const std::string text = oss.str();

  const double font_scale = std::clamp(bgr.cols / 1280.0 * 0.65, 0.45, 1.05);
  const int thickness = std::max(1, static_cast<int>(std::round(font_scale * 2.1)));
  const int margin = std::max(12, bgr.cols / 45);
  int baseline = 0;
  const cv::Size sz =
      cv::getTextSize(text, cv::FONT_HERSHEY_SIMPLEX, font_scale, thickness, &baseline);
  const int pad = 8;
  const cv::Rect badge(margin, margin, std::min(sz.width + pad * 2, bgr.cols - margin),
                       std::min(sz.height + pad * 2, bgr.rows - margin));
  cv::Mat roi = out(badge);
  cv::Mat dark(roi.size(), roi.type(), cv::Scalar(15, 15, 15));
  cv::addWeighted(dark, 0.62, roi, 0.38, 0.0, roi);
  cv::putText(out, text, cv::Point(badge.x + pad, badge.y + badge.height - pad),
              cv::FONT_HERSHEY_SIMPLEX, font_scale, cv::Scalar(245, 245, 245), thickness,
              cv::LINE_AA);
  return out;
}

cv::Mat MakeTimelapseFilmstrip(const cv::Mat& f_start, const cv::Mat& f_mid, const cv::Mat& f_end) {
  auto make_panel = [](const cv::Mat& src, const std::string& label) {
    const int bar_h = 34;
    cv::Mat panel(src.rows + bar_h, src.cols, CV_8UC3, cv::Scalar(20, 20, 20));
    src.copyTo(panel(cv::Rect(0, 0, src.cols, src.rows)));
    cv::putText(panel, label, cv::Point(12, src.rows + 23), cv::FONT_HERSHEY_SIMPLEX, 0.58,
                cv::Scalar(235, 235, 235), 1, cv::LINE_AA);
    return panel;
  };
  cv::Mat p0 = make_panel(f_start, "Start");
  cv::Mat p1 = make_panel(f_mid, "Midpoint");
  cv::Mat p2 = make_panel(f_end, "End");
  cv::Mat sep(p0.rows, 3, CV_8UC3, cv::Scalar(48, 48, 48));
  cv::Mat combined;
  std::vector<cv::Mat> parts = {p0, sep, p1, sep, p2};
  cv::hconcat(parts, combined);
  return combined;
}

}  // namespace

std::string TimelapseEngine::FormatPhysicalTime(double seconds, double total_span_seconds) {
  const int64_t total_s = std::max<int64_t>(0, static_cast<int64_t>(std::lround(seconds)));
  const int64_t hrs = total_s / 3600;
  const int64_t mins = (total_s % 3600) / 60;
  const int64_t secs = total_s % 60;
  std::ostringstream oss;
  if (total_span_seconds >= 3600.0) {
    oss << "T+" << hrs << "h " << std::setw(2) << std::setfill('0') << mins << "m";
  } else {
    oss << std::setw(2) << std::setfill('0') << mins << ":" << std::setw(2) << std::setfill('0')
        << secs;
  }
  return oss.str();
}

std::vector<cv::Mat> TimelapseEngine::ProcessFrameSequence(
    const std::vector<cv::Mat>& frames,
    const std::vector<double>& timestamps_sec,
    const TimelapseConfig& cfg,
    TimelapseResult* out_report) {
  const auto t0 = std::chrono::steady_clock::now();
  TimelapseResult rep;
  rep.input_frames = static_cast<int>(frames.size());
  if (frames.empty()) {
    if (out_report) *out_report = rep;
    return {};
  }

  const int n = static_cast<int>(frames.size());
  std::vector<double> ts = timestamps_sec;
  if (static_cast<int>(ts.size()) != n) {
    ts.resize(n);
    const double dt = (cfg.capture_interval_sec > 0.0) ? cfg.capture_interval_sec : (1.0 / 30.0);
    for (int i = 0; i < n; ++i) ts[i] = i * dt;
  }

  // Stage 1: Temporal compression (stride / window_avg / adaptive).
  const int target_out =
      std::max(2, static_cast<int>(std::lround(cfg.target_duration_sec * cfg.output_fps)));
  std::vector<cv::Mat> sampled;
  std::vector<double> sampled_ts;

  if (n <= target_out) {
    sampled.reserve(n);
    for (const auto& f : frames) sampled.push_back(f.clone());
    sampled_ts = ts;
  } else if (cfg.sampling_mode == TimelapseSamplingMode::kAdaptive) {
    std::vector<double> act(n, 0.0);
    cv::Mat prev_g;
    for (int i = 0; i < n; ++i) {
      cv::Mat s, g;
      cv::resize(frames[i], s, cv::Size(160, 120), 0.0, 0.0, cv::INTER_AREA);
      cv::cvtColor(s, g, cv::COLOR_BGR2GRAY);
      if (i > 0) {
        cv::Mat d;
        cv::absdiff(prev_g, g, d);
        act[i] = cv::mean(d)[0];
      }
      prev_g = g;
    }
    const double mean_act =
        std::max(1e-3, std::accumulate(act.begin(), act.end(), 0.0) / static_cast<double>(n));
    std::vector<double> cum(n, 0.0);
    for (int i = 1; i < n; ++i) {
      const double norm_a = std::min(4.0, act[i] / mean_act);
      cum[i] = cum[i - 1] + (0.25 + 0.75 * norm_a);
    }
    const double total_arc = cum.back();
    int last_pick = -1;
    sampled.reserve(target_out);
    sampled_ts.reserve(target_out);
    for (int k = 0; k < target_out; ++k) {
      const double target = total_arc * static_cast<double>(k) / static_cast<double>(target_out - 1);
      auto it = std::lower_bound(cum.begin(), cum.end(), target);
      int pick = static_cast<int>(std::distance(cum.begin(), it));
      pick = std::clamp(pick, last_pick + 1, n - (target_out - k));
      sampled.push_back(frames[pick].clone());
      sampled_ts.push_back(ts[pick]);
      last_pick = pick;
    }
  } else if (cfg.sampling_mode == TimelapseSamplingMode::kWindowAvg) {
    const double step = static_cast<double>(n) / static_cast<double>(target_out);
    const int win = std::max(1, std::min(cfg.window_avg_frames, static_cast<int>(std::ceil(step))));
    sampled.reserve(target_out);
    sampled_ts.reserve(target_out);
    for (int k = 0; k < target_out; ++k) {
      const int start = std::min(n - 1, static_cast<int>(std::floor(k * step)));
      const int end = std::min(n, start + win);
      cv::Mat acc = cv::Mat::zeros(frames[0].size(), CV_32FC3);
      for (int j = start; j < end; ++j) {
        cv::Mat f32;
        frames[j].convertTo(f32, CV_32FC3);
        acc += f32;
      }
      cv::Mat avg;
      acc.convertTo(avg, CV_8UC3, 1.0 / static_cast<double>(std::max(1, end - start)));
      sampled.push_back(std::move(avg));
      sampled_ts.push_back(ts[start]);
    }
  } else {
    const double step = static_cast<double>(n - 1) / static_cast<double>(target_out - 1);
    sampled.reserve(target_out);
    sampled_ts.reserve(target_out);
    for (int k = 0; k < target_out; ++k) {
      const int idx = std::clamp(static_cast<int>(std::lround(k * step)), 0, n - 1);
      sampled.push_back(frames[idx].clone());
      sampled_ts.push_back(ts[idx]);
    }
  }

  const int m = static_cast<int>(sampled.size());
  if (cfg.enable_auto_crop_eyepiece) {
    const auto crop = MicroIsp::DetectEyepieceCircle(sampled[0]);
    if (crop.valid) {
      for (auto& f : sampled) f = MicroIsp::CropFrame(f, crop);
    }
  }

  // Apply blind flat-field before photometric smoothing; AWB is handled temporally in Stage 2.
  if (cfg.enable_blind_flat_field) {
    MicroIsp isp;
    IspConfig icfg;
    icfg.enable_blind_flat_field = true;
    icfg.enable_auto_white_balance = false;
    for (auto& f : sampled) f = isp.Process(f, icfg);
  }

  // Stage 2: Background-anchored EV luminance deflicker + decoupled CIE Lab color smoothing.
  // Pick brightfield vs darkfield quantile band once for the whole sequence to avoid mode flipping.
  std::vector<double> probe_meds;
  const int probe_step = std::max(1, m / 12);
  for (int i = 0; i < m; i += probe_step) {
    double med = 50.0;
    MeasureLabBackground(sampled[i], 0.25, 0.75, &med);
    probe_meds.push_back(med);
  }
  std::sort(probe_meds.begin(), probe_meds.end());
  const double seq_med_l = probe_meds.empty() ? 50.0 : probe_meds[probe_meds.size() / 2];
  const double bg_q_lo = (seq_med_l >= 45.0) ? 0.55 : 0.15;
  const double bg_q_hi = (seq_med_l >= 45.0) ? 0.88 : 0.70;

  std::vector<LabBgStats> raw_stats(m);
  for (int i = 0; i < m; ++i) raw_stats[i] = MeasureLabBackground(sampled[i], bg_q_lo, bg_q_hi);
  rep.flicker_before = ComputeMeanDeltaL(raw_stats);
  rep.color_jitter_before = ComputeMeanDeltaChroma(raw_stats);

  std::vector<LabBgStats> after_stats = raw_stats;
  if ((cfg.enable_deflicker || cfg.enable_color_smooth || cfg.enable_auto_white_balance) && m >= 2) {
    std::vector<double> log_l(m), a_curve(m), b_curve(m);
    for (int i = 0; i < m; ++i) {
      log_l[i] = std::log(std::max(raw_stats[i].l_mean, 2.0));
      a_curve[i] = raw_stats[i].a_mean;
      b_curve[i] = raw_stats[i].b_mean;
    }

    const auto smooth_log_l = (cfg.enable_deflicker && m >= 3)
                                  ? GaussianSmooth1D(log_l, cfg.deflicker_window)
                                  : log_l;

    std::vector<double> target_a = a_curve;
    std::vector<double> target_b = b_curve;
    if (cfg.enable_color_smooth && m >= 3) {
      const int cwin = std::max(5, cfg.color_smooth_window);
      target_a = GaussianSmooth1D(MedianFilter1D(a_curve, 5), cwin);
      target_b = GaussianSmooth1D(MedianFilter1D(b_curve, 5), cwin);
    }
    if (cfg.enable_auto_white_balance) {
      // Shift the entire smoothed curve globally toward neutral so AWB never introduces frame flicker.
      std::vector<double> sa = target_a, sb = target_b;
      std::sort(sa.begin(), sa.end());
      std::sort(sb.begin(), sb.end());
      const double global_da = std::clamp(-sa[sa.size() / 2], -12.0, 12.0);
      const double global_db = std::clamp(-sb[sb.size() / 2], -12.0, 12.0);
      for (int i = 0; i < m; ++i) {
        target_a[i] += global_da;
        target_b[i] += global_db;
      }
    }

    for (int i = 0; i < m; ++i) {
      const double ev_gain = cfg.enable_deflicker ? std::exp(smooth_log_l[i] - log_l[i]) : 1.0;
      const double da =
          (cfg.enable_color_smooth || cfg.enable_auto_white_balance) ? (target_a[i] - a_curve[i]) : 0.0;
      const double db =
          (cfg.enable_color_smooth || cfg.enable_auto_white_balance) ? (target_b[i] - b_curve[i]) : 0.0;
      sampled[i] = ApplyLabPhotometricCorrection(sampled[i], ev_gain, da, db);
      after_stats[i] = MeasureLabBackground(sampled[i], bg_q_lo, bg_q_hi);
    }
  }
  rep.flicker_after = ComputeMeanDeltaL(after_stats);
  rep.color_jitter_after = ComputeMeanDeltaChroma(after_stats);

  // Stage 3: Geometric trajectory stabilization (kLock or 4-DOF kSmoothPath) + smooth log zoom.
  const TimelapseStabMode active_stab =
      cfg.enable_drift_lock ? cfg.stab_mode : TimelapseStabMode::kOff;
  const cv::Size full_sz = sampled[0].size();
  const double max_shift_px =
      std::max(4.0, cfg.max_drift_fraction * std::min(full_sz.width, full_sz.height));

  std::vector<Pose4D> raw_pose(m);
  std::vector<Pose4D> corr_pose(m);  // Geometric correction applied to each frame.
  double base_zoom = 1.0;

  if (active_stab != TimelapseStabMode::kOff && m >= 2) {
    const double scale =
        std::min(1.0, 320.0 / static_cast<double>(std::max(full_sz.width, full_sz.height)));
    auto to_small_u8 = [&](const cv::Mat& bgr) {
      cv::Mat g, s;
      cv::cvtColor(bgr, g, cv::COLOR_BGR2GRAY);
      if (scale < 1.0) {
        cv::resize(g, s, cv::Size(), scale, scale, cv::INTER_AREA);
      } else {
        s = g;
      }
      return s;
    };

    cv::Mat prev_u8 = to_small_u8(sampled[0]);
    cv::Mat prev_blur, prev_f;
    cv::GaussianBlur(prev_u8, prev_blur, cv::Size(5, 5), 1.5);
    prev_blur.convertTo(prev_f, CV_32F);

    const int pw = std::max(32, prev_f.cols / 2);
    const int ph = std::max(32, prev_f.rows / 2);
    const std::vector<cv::Rect> rois = {
        cv::Rect(0, 0, pw, ph),
        cv::Rect(prev_f.cols - pw, 0, pw, ph),
        cv::Rect(0, prev_f.rows - ph, pw, ph),
        cv::Rect(prev_f.cols - pw, prev_f.rows - ph, pw, ph),
        cv::Rect((prev_f.cols - pw) / 2, (prev_f.rows - ph) / 2, pw, ph),
    };
    cv::Mat hann;
    cv::createHanningWindow(hann, cv::Size(pw, ph), CV_32F);

    Pose4D cum;
    for (int i = 1; i < m; ++i) {
      cv::Mat cur_u8 = to_small_u8(sampled[i]);
      cv::Mat cur_blur, cur_f;
      cv::GaussianBlur(cur_u8, cur_blur, cv::Size(5, 5), 1.5);
      cur_blur.convertTo(cur_f, CV_32F);

      SimilarityStep st;
      if (active_stab == TimelapseStabMode::kSmoothPath) {
        st = EstimateStep4D(prev_u8, cur_u8, scale);
        if (!st.valid) {
          st = EstimateStep5PatchFft(prev_f, cur_f, rois, hann, scale);
        }
      } else {
        st = EstimateStep5PatchFft(prev_f, cur_f, rois, hann, scale);
      }

      if (st.valid) {
        if (active_stab == TimelapseStabMode::kLock) {
          cum.x = std::clamp(cum.x + st.dx, -max_shift_px, max_shift_px);
          cum.y = std::clamp(cum.y + st.dy, -max_shift_px, max_shift_px);
        } else {
          cum.x += st.dx;
          cum.y += st.dy;
          cum.theta += st.dtheta;
          cum.logs += st.dlogs;
        }
      }
      raw_pose[i] = cum;
      prev_u8 = std::move(cur_u8);
      prev_f = std::move(cur_f);
    }

    rep.traj_jitter_before = ComputeTrajectoryAccel(raw_pose);

    if (active_stab == TimelapseStabMode::kLock) {
      double max_mag = 0.0;
      for (int i = 0; i < m; ++i) {
        corr_pose[i].x = -raw_pose[i].x;
        corr_pose[i].y = -raw_pose[i].y;
        max_mag = std::max(max_mag, std::hypot(raw_pose[i].x, raw_pose[i].y));
      }
      rep.max_drift_px = max_mag;
      if (max_mag > 1.0) {
        const double crop_frac = std::min(
            cfg.max_drift_fraction, (max_mag + 2.0) / std::min(full_sz.width, full_sz.height));
        base_zoom = 1.0 / std::max(0.70, 1.0 - 2.0 * crop_frac);
      }
    } else {
      // Smooth raw 4-DOF trajectory (x, y, theta, log_scale) to suppress high-frequency tremor and breathing.
      std::vector<double> rx(m), ry(m), rt(m), rs(m);
      for (int i = 0; i < m; ++i) {
        rx[i] = raw_pose[i].x;
        ry[i] = raw_pose[i].y;
        rt[i] = raw_pose[i].theta;
        rs[i] = raw_pose[i].logs;
      }
      const int swin = std::max(5, cfg.stab_smooth_window);
      const auto sx = GaussianSmooth1D(rx, swin);
      const auto sy = GaussianSmooth1D(ry, swin);
      const auto st = GaussianSmooth1D(rt, swin);
      const auto ss = GaussianSmooth1D(rs, swin);

      double max_corr_px = 0.0;
      double max_corr_rot = 0.0;
      double min_rel_scale = 1.0;
      std::vector<Pose4D> after_pose(m);
      for (int i = 0; i < m; ++i) {
        corr_pose[i].x = SoftClamp(sx[i] - rx[i], max_shift_px);
        corr_pose[i].y = SoftClamp(sy[i] - ry[i], max_shift_px);
        corr_pose[i].theta = SoftClamp(st[i] - rt[i], 0.08);
        corr_pose[i].logs = SoftClamp(ss[i] - rs[i], 0.07);

        after_pose[i].x = rx[i] + corr_pose[i].x;
        after_pose[i].y = ry[i] + corr_pose[i].y;
        after_pose[i].theta = rt[i] + corr_pose[i].theta;
        after_pose[i].logs = rs[i] + corr_pose[i].logs;

        max_corr_px = std::max(max_corr_px, std::hypot(corr_pose[i].x, corr_pose[i].y));
        max_corr_rot = std::max(max_corr_rot, std::abs(corr_pose[i].theta));
        min_rel_scale = std::min(min_rel_scale, std::exp(corr_pose[i].logs));
      }
      rep.max_drift_px = max_corr_px;
      rep.traj_jitter_after = ComputeTrajectoryAccel(after_pose);

      // Compute tight border-safe zoom covering translation, rotation corner sweep, and scale dip.
      if (max_corr_px > 1.0 || max_corr_rot > 0.002 || min_rel_scale < 0.995) {
        const double min_dim = static_cast<double>(std::min(full_sz.width, full_sz.height));
        const double trans_margin = (max_corr_px + 2.0) / min_dim;
        const double rot_margin = 0.5 * std::sin(max_corr_rot) *
                                  static_cast<double>(std::max(full_sz.width, full_sz.height)) / min_dim;
        const double total_margin = std::min(0.14, trans_margin + rot_margin);
        const double border_zoom = 1.0 / std::max(0.72, 1.0 - 2.0 * total_margin);
        base_zoom = std::max(border_zoom, 1.0 / std::max(0.88, min_rel_scale));
      }
    }
  }

  // Active smooth logarithmic push-pull zoom (zoom_start -> zoom_end around anchor) composed in one pass.
  const double z0 = std::max(1.0, cfg.zoom_start);
  const double z1 = std::max(1.0, cfg.zoom_end);
  const double log_z0 = std::log(z0);
  const double log_z1 = std::log(z1);
  const bool has_active_zoom = (std::abs(z0 - 1.0) > 1e-4 || std::abs(z1 - 1.0) > 1e-4);
  const double ax_norm = std::clamp(cfg.zoom_anchor_x, 0.0, 1.0);
  const double ay_norm = std::clamp(cfg.zoom_anchor_y, 0.0, 1.0);

  std::vector<double> frame_zooms(m, 1.0);
  double min_z = 1e9;
  double max_z = 0.0;
  const double cx = full_sz.width * 0.5;
  const double cy = full_sz.height * 0.5;
  const double ax = ax_norm * full_sz.width;
  const double ay = ay_norm * full_sz.height;

  const bool need_warp = (base_zoom > 1.0001 || has_active_zoom);
  for (int i = 0; i < m; ++i) {
    const double u = (m > 1) ? (static_cast<double>(i) / static_cast<double>(m - 1)) : 0.0;
    // Cosine S-curve ease-in-out yields zero start/end acceleration in logarithmic zoom space.
    const double w = cfg.zoom_ease_in_out ? (0.5 - 0.5 * std::cos(kPi * u)) : u;
    const double active_z = std::exp((1.0 - w) * log_z0 + w * log_z1);
    const double stab_scale = std::exp(corr_pose[i].logs);
    const double total_z = base_zoom * stab_scale * active_z;
    frame_zooms[i] = total_z;
    min_z = std::min(min_z, total_z);
    max_z = std::max(max_z, total_z);

    if (need_warp) {
      // Pull source center smoothly toward user anchor while keeping viewport strictly inside bounds.
      const double max_ax = cx * std::max(0.0, 1.0 - 1.0 / std::max(active_z, 1.0));
      const double max_ay = cy * std::max(0.0, 1.0 - 1.0 / std::max(active_z, 1.0));
      const double src_cx = cx + std::clamp(ax - cx, -max_ax, max_ax);
      const double src_cy = cy + std::clamp(ay - cy, -max_ay, max_ay);

      const double px = src_cx - corr_pose[i].x;
      const double py = src_cy - corr_pose[i].y;
      const double c = std::cos(corr_pose[i].theta) * total_z;
      const double s = std::sin(corr_pose[i].theta) * total_z;
      const double tx = cx - (c * px - s * py);
      const double ty = cy - (s * px + c * py);

      cv::Mat warp = (cv::Mat_<double>(2, 3) << c, -s, tx, s, c, ty);
      cv::Mat warped;
      cv::warpAffine(sampled[i], warped, warp, full_sz, cv::INTER_LINEAR, cv::BORDER_REFLECT);
      sampled[i] = std::move(warped);
    }
  }
  rep.zoom_factor = base_zoom;
  rep.min_zoom_factor = (m > 0) ? min_z : 1.0;
  rep.max_zoom_factor = (m > 0) ? max_z : 1.0;

  // Stage 4: Physical timecode, instantaneous/effective speed HUD, and per-frame dynamic ScaleBar.
  const double total_phys_s = std::max(0.0, sampled_ts.back() - sampled_ts.front());
  const double out_dur_s = static_cast<double>(m) / std::max(1.0, cfg.output_fps);
  const double eff_speed = (out_dur_s > 1e-6 && total_phys_s > 0.0) ? (total_phys_s / out_dur_s) : 1.0;

  for (int i = 0; i < m; ++i) {
    if (cfg.show_timecode_hud) {
      double inst_speed = eff_speed;
      if (cfg.sampling_mode == TimelapseSamplingMode::kAdaptive && m >= 2) {
        const double d_phys = (i > 0) ? (sampled_ts[i] - sampled_ts[i - 1])
                                      : (sampled_ts[1] - sampled_ts[0]);
        inst_speed = std::max(1.0, d_phys * cfg.output_fps);
      }
      sampled[i] = DrawTimecodeHud(
          sampled[i], FormatPhysicalTime(sampled_ts[i] - sampled_ts.front(), total_phys_s),
          inst_speed);
    }
    CalibrationProfile frame_cal = cfg.calibration;
    frame_cal.zoom_factor = frame_zooms[i];
    sampled[i] = ScaleBar::DrawOverlay(sampled[i], frame_cal);
  }

  if (!cfg.debug_dump_dir.empty()) {
    fs::create_directories(cfg.debug_dump_dir);
    std::ofstream csv(cfg.debug_dump_dir + "/timelapse_metrics.csv");
    csv << "frame,phys_sec,raw_l,smooth_l,raw_a,smooth_a,raw_b,smooth_b,corr_x,corr_y,rot_deg,zoom\n";
    for (int i = 0; i < m; ++i) {
      csv << i << "," << std::fixed << std::setprecision(2) << (sampled_ts[i] - sampled_ts.front())
          << "," << raw_stats[i].l_mean << "," << after_stats[i].l_mean
          << "," << raw_stats[i].a_mean << "," << after_stats[i].a_mean
          << "," << raw_stats[i].b_mean << "," << after_stats[i].b_mean
          << "," << corr_pose[i].x << "," << corr_pose[i].y
          << "," << (corr_pose[i].theta * 180.0 / kPi)
          << "," << std::setprecision(4) << frame_zooms[i] << "\n";
    }
  }

  rep.ok = true;
  rep.output_frames = m;
  rep.physical_duration_sec = total_phys_s;
  rep.output_duration_sec = out_dur_s;
  rep.effective_speedup = eff_speed;
  rep.elapsed_ms =
      std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
  if (out_report) *out_report = rep;
  return sampled;
}

TimelapseResult TimelapseEngine::ProcessPath(const std::string& input_path,
                                             const std::string& output_video_path,
                                             const TimelapseConfig& cfg,
                                             FramePreprocessFn pre_fn) {
  const auto t0 = std::chrono::steady_clock::now();
  TimelapseResult rep;

  std::unique_ptr<IFrameSource> src;
  const bool is_dir = fs::is_directory(input_path);
  if (is_dir) {
    const double interval = (cfg.capture_interval_sec > 0.0) ? cfg.capture_interval_sec : 60.0;
    src = std::make_unique<ImageSequenceSource>(input_path, interval);
  } else {
    src = std::make_unique<VideoFileSource>(input_path);
  }

  if (!src->Open()) {
    rep.note = "Failed to open timelapse input: " + input_path;
    return rep;
  }

  const auto meta = src->Metadata();
  const int64_t total_in = meta.frame_count;
  const int target_out =
      std::max(2, static_cast<int>(std::lround(cfg.target_duration_sec * cfg.output_fps)));

  // Stream input into compact sampled buffer so 20,000-frame videos stay within low RAM bounds.
  std::vector<cv::Mat> sampled_frames;
  std::vector<double> sampled_ts;
  const bool use_trim = (!is_dir && cfg.trim_end_sec > cfg.trim_start_sec && cfg.trim_end_sec > 0.0);
  const auto apply_pre = [&](cv::Mat& m, int64_t fidx) {
    if (pre_fn) m = pre_fn(m, fidx);
  };

  if (is_dir || total_in <= target_out) {
    FramePacket pkt;
    int64_t idx = 0;
    while (src->NextFrame(pkt)) {
      const double ts_s = pkt.timestamp_ms * 0.001;
      ++idx;
      if (use_trim && (ts_s < cfg.trim_start_sec || ts_s > cfg.trim_end_sec)) continue;
      apply_pre(pkt.bgr, idx - 1);
      if (pkt.bgr.empty()) continue;
      sampled_frames.push_back(std::move(pkt.bgr));
      sampled_ts.push_back(ts_s);
    }
  } else if (cfg.sampling_mode == TimelapseSamplingMode::kAdaptive) {
    const int pool_target = std::min<int>(360, static_cast<int>(total_in));
    const int stride = std::max(1, static_cast<int>(total_in / pool_target));
    FramePacket pkt;
    int64_t idx = 0;
    while (true) {
      if ((idx % stride) != 0) {
        if (!src->SkipFrame()) break;
        ++idx;
        continue;
      }
      if (!src->NextFrame(pkt)) break;
      const double ts_s = pkt.timestamp_ms * 0.001;
      ++idx;
      if (use_trim && (ts_s < cfg.trim_start_sec || ts_s > cfg.trim_end_sec)) continue;
      apply_pre(pkt.bgr, idx - 1);
      if (pkt.bgr.empty()) continue;
      sampled_frames.push_back(std::move(pkt.bgr));
      sampled_ts.push_back(ts_s);
    }
  } else {
    const double fps = meta.fps > 0.1 ? meta.fps : 30.0;
    const int64_t s_begin =
        use_trim ? std::clamp<int64_t>(static_cast<int64_t>(std::floor(cfg.trim_start_sec * fps)), 0, total_in - 1) : 0;
    const int64_t s_end =
        use_trim ? std::clamp<int64_t>(static_cast<int64_t>(std::ceil(cfg.trim_end_sec * fps)), s_begin + 1, total_in)
                 : total_in;
    const int64_t eff_total = std::max<int64_t>(1, s_end - s_begin);
    const double step = static_cast<double>(eff_total) / static_cast<double>(target_out);
    const int win = (cfg.sampling_mode == TimelapseSamplingMode::kWindowAvg)
                        ? std::max(1, std::min(cfg.window_avg_frames, static_cast<int>(std::floor(step))))
                        : 1;
    sampled_frames.reserve(target_out);
    sampled_ts.reserve(target_out);

    int64_t cur_idx = 0;
    for (int k = 0; k < target_out; ++k) {
      const int64_t slot_start =
          std::min(s_end - 1, s_begin + static_cast<int64_t>(std::floor(k * step)));
      while (cur_idx < slot_start) {
        if (!src->SkipFrame()) break;
        ++cur_idx;
      }
      if (cur_idx >= s_end) break;

      cv::Mat acc;
      double first_ts = 0.0;
      int got = 0;
      FramePacket pkt;
      for (int j = 0; j < win && cur_idx < s_end; ++j) {
        if (!src->NextFrame(pkt)) break;
        ++cur_idx;
        apply_pre(pkt.bgr, cur_idx - 1);
        if (pkt.bgr.empty()) continue;
        if (got == 0) {
          first_ts = pkt.timestamp_ms * 0.001;
          if (win == 1) {
            sampled_frames.push_back(std::move(pkt.bgr));
            sampled_ts.push_back(first_ts);
            got = 1;
            break;
          }
          acc = cv::Mat::zeros(pkt.bgr.size(), CV_32FC3);
        } else if (pkt.bgr.size() != acc.size()) {
          cv::resize(pkt.bgr, pkt.bgr, acc.size());
        }
        cv::Mat f32;
        pkt.bgr.convertTo(f32, CV_32FC3);
        acc += f32;
        ++got;
      }
      if (win > 1 && got > 0) {
        cv::Mat avg;
        acc.convertTo(avg, CV_8UC3, 1.0 / static_cast<double>(got));
        sampled_frames.push_back(std::move(avg));
        sampled_ts.push_back(first_ts);
      }
    }
  }
  src->Close();

  if (sampled_frames.empty()) {
    rep.note = "Input contained zero readable frames.";
    return rep;
  }

  TimelapseConfig mem_cfg = cfg;
  // Prevent duplicate cropping/flat-field/AWB when an upstream frame preprocessor owns stage 1.
  if (pre_fn) {
    mem_cfg.enable_auto_crop_eyepiece = false;
    mem_cfg.enable_blind_flat_field = false;
    mem_cfg.enable_auto_white_balance = false;
  }
  if (cfg.sampling_mode != TimelapseSamplingMode::kAdaptive) {
    mem_cfg.target_duration_sec =
        static_cast<double>(sampled_frames.size()) / std::max(1.0, cfg.output_fps);
  }
  auto out_frames = ProcessFrameSequence(sampled_frames, sampled_ts, mem_cfg, &rep);
  if (out_frames.empty()) {
    rep.note = "Failed to generate timelapse frames.";
    return rep;
  }

  cv::VideoWriter writer;
  if (!OpenTimelapseWriter(writer, output_video_path, cfg.output_fps, out_frames[0].size())) {
    rep.ok = false;
    rep.note = "Failed to open VideoWriter: " + output_video_path;
    return rep;
  }
  for (const auto& f : out_frames) {
    writer.write(f);
  }
  writer.release();

  if (!cfg.preview_compare_path.empty()) {
    const size_t mid = out_frames.size() / 2;
    cv::imwrite(cfg.preview_compare_path,
                MakeTimelapseFilmstrip(out_frames.front(), out_frames[mid], out_frames.back()));
  }

  rep.input_frames = static_cast<int>(total_in);
  rep.elapsed_ms =
      std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
  return rep;
}

}  // namespace openscope
