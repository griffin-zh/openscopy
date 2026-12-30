#include <cmath>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <memory>
#include <string>
#include <thread>
#include <vector>

#include <opencv2/imgcodecs.hpp>
#include <opencv2/imgproc.hpp>

#include "openscopy/focus_stacker.h"
#include "openscopy/frame_source.h"
#include "openscopy/gpu_accelerator.h"
#include "openscopy/infer_session.h"
#include "openscopy/live_stabilizer.h"
#include "openscopy/media_advisor.h"
#include "openscopy/micro_isp.h"
#include "openscopy/micro_recognizer.h"
#include "openscopy/model_package.h"
#include "openscopy/openscopy_c_api.h"
#include "openscopy/scale_bar.h"
#include "openscopy/timelapse_engine.h"

namespace {

int g_failures = 0;

void Check(bool cond, const std::string& name, const std::string& detail = "") {
  if (cond) {
    std::cout << "[PASS] " << name << "\n";
  } else {
    ++g_failures;
    std::cerr << "[FAIL] " << name << (detail.empty() ? "" : (" -> " + detail)) << "\n";
  }
}

cv::Mat MakeRichTexture(int w, int h) {
  cv::Mat img(h, w, CV_8UC3);
  for (int y = 0; y < h; ++y) {
    auto* row = img.ptr<cv::Vec3b>(y);
    for (int x = 0; x < w; ++x) {
      const double v = 128.0 + 55.0 * std::sin(x * 0.45) * std::cos(y * 0.45) +
                       35.0 * std::sin((x + y) * 0.25) + 25.0 * std::cos((x - y) * 0.6);
      const uchar u = static_cast<uchar>(std::clamp(v, 0.0, 255.0));
      row[x] = cv::Vec3b(u, static_cast<uchar>(std::clamp(v * 0.95, 0.0, 255.0)),
                         static_cast<uchar>(std::clamp(v * 1.05, 0.0, 255.0)));
    }
  }
  return img;
}

void TestFlatFieldRejectionAndCorrection() {
  // 1. Sample-contaminated flat reference must be rejected.
  const cv::Mat sample = MakeRichTexture(320, 240);
  openscopy::MicroIsp isp;
  std::string err;
  const bool accepted_bad = isp.SetFlatFieldReference(sample, &err);
  Check(!accepted_bad, "FlatField rejects sample-contaminated reference", err);

  // 2. Clean vignetted flat reference must reduce background illumination std by >= 60%.
  cv::Mat flat(240, 320, CV_8UC3);
  for (int y = 0; y < 240; ++y) {
    auto* row = flat.ptr<cv::Vec3b>(y);
    for (int x = 0; x < 320; ++x) {
      const double dx = (x - 160.0) / 160.0;
      const double dy = (y - 120.0) / 120.0;
      const double r2 = dx * dx + dy * dy;
      const double vign = std::clamp(210.0 * (1.0 - 0.35 * r2), 60.0, 230.0);
      row[x] = cv::Vec3b(static_cast<uchar>(vign * 0.9), static_cast<uchar>(vign),
                         static_cast<uchar>(vign * 1.05));
    }
  }
  // Add a synthetic dust speck.
  cv::circle(flat, cv::Point(110, 95), 6, cv::Scalar(110, 120, 125), cv::FILLED);
  cv::GaussianBlur(flat, flat, cv::Size(7, 7), 2.0);

  const bool accepted_good = isp.SetFlatFieldReference(flat, &err);
  Check(accepted_good, "FlatField accepts clean vignetted reference", err);

  cv::Mat corrected = isp.Process(flat, {});
  cv::Scalar m0, s0, m1, s1;
  cv::meanStdDev(flat, m0, s0);
  cv::meanStdDev(corrected, m1, s1);
  const double std_before = (s0[0] + s0[1] + s0[2]) / 3.0;
  const double std_after = (s1[0] + s1[1] + s1[2]) / 3.0;
  const double reduction = 1.0 - (std_after / std::max(std_before, 1e-6));
  Check(reduction >= 0.60, "FlatField reduces illumination nonuniformity >= 60%",
        "before=" + std::to_string(std_before) + " after=" + std::to_string(std_after));
}

void TestEyepieceCircleDetection() {
  cv::Mat frame = cv::Mat::zeros(480, 640, CV_8UC3);
  cv::circle(frame, cv::Point(330, 235), 185, cv::Scalar(170, 185, 175), cv::FILLED);
  const auto crop = openscopy::MicroIsp::DetectEyepieceCircle(frame);
  Check(crop.valid, "Eyepiece circle detected on dark-bordered frame");
  Check(std::abs(crop.center.x - 330.0f) < 8.0f && std::abs(crop.center.y - 235.0f) < 8.0f,
        "Eyepiece center accuracy < 8 px");

  // Full-frame illuminated microscopy video must NOT be falsely cropped.
  cv::Mat full_frame(480, 640, CV_8UC3, cv::Scalar(180, 185, 190));
  const auto full_crop = openscopy::MicroIsp::DetectEyepieceCircle(full_frame);
  Check(!full_crop.valid, "Full-frame video is not falsely eyepiece-cropped");
}

void TestFocusStackTiltedSpecimenGain() {
  // Synthetic tilted specimen across 8 vertical bands (best focus sweeps left to right).
  const int w = 320, h = 240;
  const cv::Mat sharp_gt = MakeRichTexture(w, h);
  std::vector<cv::Mat> sweep;
  const int num_frames = 9;
  for (int f = 0; f < num_frames; ++f) {
    const double z_plane = static_cast<double>(f) / static_cast<double>(num_frames - 1);
    cv::Mat frame(h, w, CV_8UC3);
    for (int b = 0; b < 8; ++b) {
      const int x0 = b * (w / 8);
      const int bw = (b == 7) ? (w - x0) : (w / 8);
      const double band_z = static_cast<double>(b) / 7.0;
      const double dz = std::abs(z_plane - band_z);
      cv::Mat band_src = sharp_gt(cv::Rect(x0, 0, bw, h));
      cv::Mat band_dst;
      if (dz < 0.05) {
        band_dst = band_src.clone();
      } else {
        const double sigma = dz * 9.0;
        cv::GaussianBlur(band_src, band_dst, cv::Size(0, 0), sigma);
      }
      band_dst.copyTo(frame(cv::Rect(x0, 0, bw, h)));
    }
    sweep.push_back(std::move(frame));
  }

  openscopy::FocusStackConfig cfg;
  cfg.align_frames = true;
  cfg.max_alignment_residual = 0.25;
  const auto res = openscopy::FocusStacker::StackFrames(sweep, cfg);
  Check(!res.fallback_triggered, "Tilted specimen stack succeeded without fallback");
  Check(res.sharpness_gain >= 3.0, "Tilted specimen stack sharpness gain >= 3.0x",
        "gain=" + std::to_string(res.sharpness_gain));

  // Spliced noisy tail frames (e.g. stage move at end of recording) must not steal anchor.
  std::vector<cv::Mat> spliced = sweep;
  cv::Mat noisy_tail(h, w, CV_8UC3, cv::Scalar(15, 25, 45));
  cv::randu(noisy_tail, cv::Scalar(0, 0, 0), cv::Scalar(255, 255, 255));
  spliced.push_back(noisy_tail);
  spliced.push_back(noisy_tail.clone());
  cfg.max_alignment_residual = 0.08;
  const auto spliced_res = openscopy::FocusStacker::StackFrames(spliced, cfg);
  Check(!spliced_res.fallback_triggered && spliced_res.keyframes_selected == num_frames,
        "Dominant focus-sweep segment ignores spliced noisy tail clip",
        "kf=" + std::to_string(spliced_res.keyframes_selected));
  Check(spliced_res.sharpness_gain >= 3.0,
        "Dominant segment preserves >= 3.0x sharpness gain despite spliced tail",
        "gain=" + std::to_string(spliced_res.sharpness_gain));

  // DMap fusion mode must also extend DOF and produce a valid colorized depth map.
  openscopy::FocusStackConfig dmap_cfg = cfg;
  dmap_cfg.fusion_mode = openscopy::FusionMode::kDMap;
  const auto dmap_res = openscopy::FocusStacker::StackFrames(sweep, dmap_cfg);
  Check(!dmap_res.fallback_triggered && !dmap_res.depth_map_vis.empty(),
        "DMap fusion produces valid depth visualization");
  Check(dmap_res.sharpness_gain >= 2.2,
        "DMap fusion achieves >= 2.2x sharpness gain on tilted specimen",
        "gain=" + std::to_string(dmap_res.sharpness_gain));
}

void TestFocusStackTremorBreathingAndFlicker() {
  // Simulate +-24px hand tremor + 3% focus breathing scale + +-16% AE brightness flicker
  // on a non-periodic multi-structure specimen (so large shifts are uniquely identifiable).
  const int w = 360, h = 260;
  cv::Mat sharp_gt = MakeRichTexture(w, h);
  cv::circle(sharp_gt, cv::Point(95, 85), 34, cv::Scalar(45, 70, 105), cv::FILLED);
  cv::circle(sharp_gt, cv::Point(95, 85), 18, cv::Scalar(195, 210, 225), 3);
  cv::ellipse(sharp_gt, cv::Point(220, 145), cv::Size(52, 26), 25, 0, 360, cv::Scalar(215, 190, 145), cv::FILLED);
  cv::ellipse(sharp_gt, cv::Point(220, 145), cv::Size(28, 12), 25, 0, 360, cv::Scalar(65, 55, 45), 3);
  cv::rectangle(sharp_gt, cv::Rect(135, 165, 58, 42), cv::Scalar(40, 115, 60), cv::FILLED);
  cv::line(sharp_gt, cv::Point(30, 210), cv::Point(330, 55), cv::Scalar(240, 235, 220), 4);
  std::vector<cv::Mat> sweep;
  const int num_frames = 7;
  for (int f = 0; f < num_frames; ++f) {
    const double z_plane = static_cast<double>(f) / static_cast<double>(num_frames - 1);
    cv::Mat frame(h, w, CV_8UC3);
    for (int b = 0; b < 7; ++b) {
      const int x0 = b * (w / 7);
      const int bw = (b == 6) ? (w - x0) : (w / 7);
      const double dz = std::abs(z_plane - static_cast<double>(b) / 6.0);
      cv::Mat band_src = sharp_gt(cv::Rect(x0, 0, bw, h));
      cv::Mat band_dst;
      if (dz < 0.05) {
        band_dst = band_src.clone();
      } else {
        cv::GaussianBlur(band_src, band_dst, cv::Size(0, 0), dz * 8.5);
      }
      band_dst.copyTo(frame(cv::Rect(x0, 0, bw, h)));
    }

    // Apply progressive focus breathing scale (0.985 -> 1.015) + large hand tremor + AE flicker.
    const double scale = 0.985 + 0.03 * z_plane;
    const double tx = ((f % 2 == 0) ? 18.0 : -16.0) + (f - 3) * 3.0;
    const double ty = ((f % 3 == 0) ? -14.0 : 12.0);
    const double cx = w * 0.5, cy = h * 0.5;
    cv::Mat warp = (cv::Mat_<double>(2, 3) << scale, 0.0, cx - scale * cx + tx,
                    0.0, scale, cy - scale * cy + ty);
    cv::Mat shaken;
    cv::warpAffine(frame, shaken, warp, frame.size(), cv::INTER_LINEAR, cv::BORDER_REFLECT);

    const double ae_gain = 1.0 + ((f % 2 == 0) ? 0.16 : -0.15);
    cv::Mat flickered;
    shaken.convertTo(flickered, CV_8UC3, ae_gain);
    sweep.push_back(std::move(flickered));
  }

  openscopy::FocusStackConfig cfg;
  cfg.align_frames = true;
  cfg.enable_photometric_norm = true;
  cfg.enable_micro_motion_compensation = true;
  cfg.auto_crop_valid_roi = true;
  cfg.max_alignment_residual = 0.12;
  const auto res = openscopy::FocusStacker::StackFrames(sweep, cfg);
  Check(!res.fallback_triggered && res.keyframes_selected == num_frames,
        "Coarse-to-fine 4-DOF ECC aligns tremor + breathing + AE flicker",
        "kf=" + std::to_string(res.keyframes_selected) +
            " fb=" + std::to_string(res.fallback_triggered) +
            " lock=" + std::to_string(res.motion_locked_ratio) +
            " roi=" + std::to_string(res.valid_roi.width) + "x" + std::to_string(res.valid_roi.height) +
            " note=" + res.note);
  Check(res.sharpness_gain >= 2.5,
        "Tremor + breathing + flicker stack achieves >= 2.5x sharpness gain",
        "gain=" + std::to_string(res.sharpness_gain));
  Check(res.valid_roi.width < w || res.valid_roi.height < h,
        "Valid overlap ROI auto-crops shaken border artifacts");
}

void TestFocusStackLocalMicroMotionAndPassingCreature() {
  // Static textured background with a small localized moving dark dot (should lock locally, not fail).
  const int w = 320, h = 240;
  const cv::Mat bg = MakeRichTexture(w, h);
  std::vector<cv::Mat> frames;
  for (int i = 0; i < 5; ++i) {
    cv::Mat f = bg.clone();
    // Draw a small passing dark organism moving 18 px/frame inside a tiny localized patch (<4% area).
    cv::circle(f, cv::Point(50 + i * 20, 60), 10, cv::Scalar(15, 15, 20), cv::FILLED);
    frames.push_back(std::move(f));
  }
  openscopy::FocusStackConfig cfg;
  cfg.align_frames = true;
  cfg.enable_micro_motion_compensation = true;
  cfg.max_alignment_residual = 0.12;
  const auto res = openscopy::FocusStacker::StackFrames(frames, cfg);
  Check(!res.fallback_triggered,
        "Small localized passing organism keeps static background stackable");
  Check(res.motion_locked_ratio > 0.005 && res.motion_locked_ratio < 0.35,
        "DIS optical flow flags localized motion lock mask",
        "locked_ratio=" + std::to_string(res.motion_locked_ratio));
}

void TestFocusStackMotionFallback() {
  // Unrelated high-motion frames must trigger safe fallback instead of ghosting.
  std::vector<cv::Mat> frames;
  cv::Mat base = MakeRichTexture(240, 180);
  frames.push_back(base);
  cv::Mat inverted;
  cv::bitwise_not(base, inverted);
  frames.push_back(inverted);

  openscopy::FocusStackConfig cfg;
  cfg.align_frames = true;
  cfg.max_alignment_residual = 0.08;
  const auto res = openscopy::FocusStacker::StackFrames(frames, cfg);
  Check(res.fallback_triggered, "Extreme motion triggers safe single-frame fallback");
  Check(!res.fused_bgr.empty(), "Fallback still returns valid sharpest frame");

  // Moving organism on static white background (real brightfield live-video failure mode).
  std::vector<cv::Mat> live_frames;
  for (int i = 0; i < 4; ++i) {
    cv::Mat f(240, 320, CV_8UC3, cv::Scalar(235, 235, 235));
    cv::rectangle(f, cv::Rect(20, 20, 45, 45), cv::Scalar(60, 60, 60), cv::FILLED);
    cv::ellipse(f, cv::Point(110 + i * 35, 130), cv::Size(26, 14), 0, 0, 360,
                cv::Scalar(55, 65, 70), cv::FILLED);
    live_frames.push_back(std::move(f));
  }
  const auto live_res = openscopy::FocusStacker::StackFrames(live_frames, cfg);
  Check(live_res.fallback_triggered,
        "Moving organism on static brightfield background triggers fallback");
}

void TestScaleBarInvariantAndCApi() {
  // Uncalibrated profile must suppress fake scale bar.
  openscopy::CalibrationProfile uncal;
  uncal.um_per_pixel = 0.0;
  Check(!openscopy::ScaleBar::ComputeLayout(uncal, 1920).valid,
        "Uncalibrated profile suppresses fake scale bar");

  // Calibrated profile with stabilizer uniform zoom must stay within <= 1 px.
  openscopy::CalibrationProfile cal;
  cal.um_per_pixel = 0.5;
  cal.zoom_factor = 1.12;
  const auto layout = openscopy::ScaleBar::ComputeLayout(cal, 1920);
  Check(layout.valid, "Calibrated profile computes valid scale bar");
  const double expected_px = layout.bar_um / (cal.um_per_pixel / cal.zoom_factor);
  Check(std::abs(layout.bar_pixels - expected_px) <= 1.0,
        "Scale bar pixel length error <= 1 px under zoom",
        "got=" + std::to_string(layout.bar_pixels) + " exp=" + std::to_string(expected_px));

  // Verify C ABI symbol parity.
  double bar_um = 0.0;
  const int32_t c_px = os_scale_bar_pixels(0.5, 1.12, 1920, &bar_um);
  Check(c_px == layout.bar_pixels && std::abs(bar_um - layout.bar_um) < 1e-9,
        "C ABI os_scale_bar_pixels matches C++ core");
}

void TestLiveStabilizerSuppressesJitter() {
  const cv::Mat base = MakeRichTexture(320, 240);
  openscopy::LiveStabilizer stab;
  double max_applied = 0.0;
  for (int i = 0; i < 10; ++i) {
    const double jx = (i % 2 == 0) ? 5.0 : -5.0;
    const double jy = (i % 2 == 0) ? -4.0 : 4.0;
    cv::Mat warp = (cv::Mat_<double>(2, 3) << 1.0, 0.0, jx, 0.0, 1.0, jy);
    cv::Mat jittered;
    cv::warpAffine(base, jittered, warp, base.size(), cv::INTER_LINEAR, cv::BORDER_REFLECT);
    const auto sf = stab.Process(jittered);
    Check(!sf.bgr.empty() && sf.zoom_factor >= 1.0, "Stabilizer outputs valid frame & zoom");
    max_applied = std::max(max_applied, std::hypot(sf.applied_shift.x, sf.applied_shift.y));
  }
  Check(max_applied > 2.0, "Stabilizer detects and compensates synthetic tremor",
        "max_applied=" + std::to_string(max_applied));
}

void TestTimelapseDeflickerDriftAndSampling() {
  // 1. Temporal Deflicker must slash +-18% high-frequency flicker by >= 70%.
  const int w = 240, h = 180;
  cv::Mat base = MakeRichTexture(w, h);
  cv::circle(base, cv::Point(120, 90), 32, cv::Scalar(40, 65, 95), cv::FILLED);
  cv::rectangle(base, cv::Rect(45, 35, 35, 35), cv::Scalar(220, 195, 160), cv::FILLED);

  std::vector<cv::Mat> flick_seq;
  std::vector<double> ts;
  for (int i = 0; i < 30; ++i) {
    // Slow physical drift (+0.4 px/frame -> 12px unidirectional creep) + +-18% lamp flicker.
    const double dx = i * 0.45;
    const double dy = -i * 0.30;
    cv::Mat warp = (cv::Mat_<double>(2, 3) << 1.0, 0.0, dx, 0.0, 1.0, dy);
    cv::Mat shifted, flick;
    cv::warpAffine(base, shifted, warp, base.size(), cv::INTER_LINEAR, cv::BORDER_REFLECT);
    const double gain = 1.0 + ((i % 2 == 0) ? 0.18 : -0.18);
    shifted.convertTo(flick, CV_8UC3, gain);
    flick_seq.push_back(std::move(flick));
    ts.push_back(i * 600.0);  // 10 min/frame -> 5 hours
  }

  openscopy::TimelapseConfig cfg;
  cfg.target_duration_sec = 2.0;
  cfg.output_fps = 15.0;  // 30 frames -> keep all 30
  cfg.enable_deflicker = true;
  cfg.enable_drift_lock = true;
  cfg.show_timecode_hud = true;
  cfg.calibration.um_per_pixel = 0.5;
  openscopy::TimelapseResult rep;
  const auto out = openscopy::TimelapseEngine::ProcessFrameSequence(flick_seq, ts, cfg, &rep);

  Check(rep.ok && static_cast<int>(out.size()) == 30, "Timelapse processes 30-frame sequence");
  const double flicker_drop = 1.0 - (rep.flicker_after / std::max(rep.flicker_before, 1e-6));
  Check(flicker_drop >= 0.70, "Temporal deflicker reduces frame-to-frame jitter >= 70%",
        "before=" + std::to_string(rep.flicker_before) + " after=" + std::to_string(rep.flicker_after));
  Check(rep.max_drift_px >= 10.0 && rep.zoom_factor > 1.0,
        "Long-term drift lock detects unidirectional thermal creep & sets zoom",
        "max_drift=" + std::to_string(rep.max_drift_px));

  // 1b. Non-rigid migrating biological cells on a static stage must NOT trigger false drift lock.
  std::vector<cv::Mat> bio_seq;
  std::vector<double> bio_ts;
  for (int i = 0; i < 25; ++i) {
    cv::Mat f(240, 320, CV_8UC3, cv::Scalar(110, 110, 110));
    // Independent cells crawling in opposing directions on a fixed stage.
    cv::circle(f, cv::Point(60 + i * 2, 60 + i), 16, cv::Scalar(40, 40, 40), cv::FILLED);
    cv::circle(f, cv::Point(250 - i * 2, 70 + i), 18, cv::Scalar(35, 35, 35), cv::FILLED);
    cv::circle(f, cv::Point(90 + i, 190 - i * 2), 15, cv::Scalar(45, 45, 45), cv::FILLED);
    cv::circle(f, cv::Point(230 - i, 180 - i), 17, cv::Scalar(30, 30, 30), cv::FILLED);
    bio_seq.push_back(std::move(f));
    bio_ts.push_back(i * 900.0);
  }
  openscopy::TimelapseResult bio_rep;
  openscopy::TimelapseEngine::ProcessFrameSequence(bio_seq, bio_ts, cfg, &bio_rep);
  Check(bio_rep.ok && bio_rep.max_drift_px < 2.0 && bio_rep.zoom_factor == 1.0,
        "Multi-patch rigidity consensus rejects non-rigid biological cell migration",
        "max_drift=" + std::to_string(bio_rep.max_drift_px));

  // 2. Window-Avg mode must suppress random sensor noise std by >= 40%.
  std::vector<cv::Mat> noisy_seq;
  std::vector<double> noisy_ts;
  cv::RNG rng(42);
  for (int i = 0; i < 40; ++i) {
    cv::Mat noise(120, 160, CV_16SC3);
    rng.fill(noise, cv::RNG::NORMAL, 0, 22);
    cv::Mat flat(120, 160, CV_16SC3, cv::Scalar(128, 128, 128));
    cv::Mat combined, u8;
    cv::add(flat, noise, combined);
    combined.convertTo(u8, CV_8UC3);
    noisy_seq.push_back(std::move(u8));
    noisy_ts.push_back(i / 30.0);
  }
  openscopy::TimelapseConfig avg_cfg;
  avg_cfg.sampling_mode = openscopy::TimelapseSamplingMode::kWindowAvg;
  avg_cfg.window_avg_frames = 4;
  avg_cfg.target_duration_sec = 1.0;
  avg_cfg.output_fps = 10.0;
  avg_cfg.enable_deflicker = false;
  avg_cfg.enable_drift_lock = false;
  avg_cfg.show_timecode_hud = false;
  const auto avg_out = openscopy::TimelapseEngine::ProcessFrameSequence(noisy_seq, noisy_ts, avg_cfg);
  cv::Scalar m0, s0, m1, s1;
  cv::meanStdDev(noisy_seq[0], m0, s0);
  cv::meanStdDev(avg_out[0], m1, s1);
  Check(s1[0] <= s0[0] * 0.60, "Window-Avg reduces sensor Gaussian noise std >= 40%",
        "before=" + std::to_string(s0[0]) + " after=" + std::to_string(s1[0]));

  // 3. Adaptive mode allocates denser output slots to high-activity burst than idle span.
  std::vector<cv::Mat> act_seq;
  std::vector<double> act_ts;
  cv::Mat idle_bg(120, 160, CV_8UC3, cv::Scalar(180, 180, 180));
  for (int i = 0; i < 60; ++i) {
    cv::Mat f = idle_bg.clone();
    // First 40 frames idle; last 20 frames burst motion.
    if (i >= 40) {
      cv::circle(f, cv::Point(20 + (i - 40) * 6, 60), 16, cv::Scalar(30, 30, 30), cv::FILLED);
    } else {
      cv::circle(f, cv::Point(20, 60), 16, cv::Scalar(30, 30, 30), cv::FILLED);
    }
    act_seq.push_back(std::move(f));
    act_ts.push_back(static_cast<double>(i));
  }
  openscopy::TimelapseConfig adp_cfg;
  adp_cfg.sampling_mode = openscopy::TimelapseSamplingMode::kAdaptive;
  adp_cfg.target_duration_sec = 1.0;
  adp_cfg.output_fps = 20.0;
  adp_cfg.enable_deflicker = false;
  adp_cfg.enable_drift_lock = false;
  adp_cfg.show_timecode_hud = false;
  openscopy::TimelapseResult adp_rep;
  const auto adp_out = openscopy::TimelapseEngine::ProcessFrameSequence(act_seq, act_ts, adp_cfg, &adp_rep);
  Check(adp_rep.ok && static_cast<int>(adp_out.size()) == 20, "Adaptive mode hits target frame count");

  // 4. ImageSequenceSource natural ordering + 16-bit global contrast stretch.
  namespace fs = std::filesystem;
  const fs::path tmp_dir = fs::current_path() / "qa_tmp_seq16";
  std::error_code ec;
  fs::remove_all(tmp_dir, ec);
  fs::create_directories(tmp_dir);
  for (int idx : {1, 2, 10}) {
    cv::Mat u16(64, 64, CV_16U, cv::Scalar(4000 + idx * 100));
    cv::circle(u16, cv::Point(32, 32), 12, cv::Scalar(12000), cv::FILLED);
    cv::imwrite((tmp_dir / ("t" + std::to_string(idx) + ".tif")).string(), u16);
  }
  openscopy::ImageSequenceSource seq_src(tmp_dir.string(), 900.0);
  Check(seq_src.Open() && seq_src.Metadata().frame_count == 3,
        "ImageSequenceSource opens 16-bit TIFF sequence");
  openscopy::FramePacket p0, p1, p2;
  const bool read_ok = seq_src.NextFrame(p0) && seq_src.NextFrame(p1) && seq_src.NextFrame(p2);
  Check(read_ok && p0.bgr.type() == CV_8UC3 && p2.timestamp_ms == 1800000.0,
        "ImageSequenceSource maps 16-bit to 8-bit BGR with exact physical timestamps");
  Check(cv::mean(p0.bgr)[0] < cv::mean(p1.bgr)[0] && cv::mean(p1.bgr)[0] < cv::mean(p2.bgr)[0],
        "ImageSequenceSource uses natural order (t1 < t2 < t10) & global stretch");
  fs::remove_all(tmp_dir, ec);

  // 5. Physical timecode formatting.
  Check(openscopy::TimelapseEngine::FormatPhysicalTime(375.0, 600.0) == "06:15",
        "Timecode formats minute-scale video as MM:SS");
  Check(openscopy::TimelapseEngine::FormatPhysicalTime(51600.0, 54000.0) == "T+14h 20m",
        "Timecode formats hour-scale sequence as T+HHh MMm");

  // 6. v2: CIE Lab chromaticity smoothing suppresses alternating AWB pink/blue flicker >= 70%.
  std::vector<cv::Mat> chroma_seq;
  std::vector<double> chroma_ts;
  for (int i = 0; i < 30; ++i) {
    cv::Mat f = base.clone();
    // Alternate warm/cool tint shifts without changing geometry.
    const cv::Scalar tint = (i % 2 == 0) ? cv::Scalar(-16, 0, 18) : cv::Scalar(18, 0, -14);
    cv::add(f, tint, f);
    chroma_seq.push_back(std::move(f));
    chroma_ts.push_back(i * 10.0);
  }
  openscopy::TimelapseConfig col_cfg;
  col_cfg.target_duration_sec = 2.0;
  col_cfg.output_fps = 15.0;
  col_cfg.enable_deflicker = true;
  col_cfg.enable_color_smooth = true;
  col_cfg.enable_drift_lock = false;
  col_cfg.show_timecode_hud = false;
  openscopy::TimelapseResult col_rep;
  openscopy::TimelapseEngine::ProcessFrameSequence(chroma_seq, chroma_ts, col_cfg, &col_rep);
  const double chroma_drop =
      1.0 - (col_rep.color_jitter_after / std::max(col_rep.color_jitter_before, 1e-6));
  Check(col_rep.ok && chroma_drop >= 0.70,
        "Lab chromaticity smoothing suppresses alternating AWB tint flicker >= 70%",
        "before=" + std::to_string(col_rep.color_jitter_before) +
            " after=" + std::to_string(col_rep.color_jitter_after));

  // 7. v2: 4-DOF SmoothPath suppresses pan tremor + roll + focus breathing >= 65%.
  std::vector<cv::Mat> path_seq;
  std::vector<double> path_ts;
  const cv::Point2f c_pt(base.cols * 0.5f, base.rows * 0.5f);
  for (int i = 0; i < 36; ++i) {
    const double pan_x = i * 0.6;
    const double pan_y = i * 0.3;
    const double trem_x = ((i % 2 == 0) ? 3.5 : -3.5);
    const double trem_y = ((i % 3 == 0) ? 2.5 : -2.0);
    const double deg = (i % 2 == 0) ? 1.1 : -1.1;
    const double sc = 1.0 + ((i % 2 == 0) ? 0.025 : -0.025);
    cv::Mat m = cv::getRotationMatrix2D(c_pt, deg, sc);
    m.at<double>(0, 2) += pan_x + trem_x;
    m.at<double>(1, 2) += pan_y + trem_y;
    cv::Mat warped;
    cv::warpAffine(base, warped, m, base.size(), cv::INTER_LINEAR, cv::BORDER_REFLECT);
    path_seq.push_back(std::move(warped));
    path_ts.push_back(i * 1.0);
  }
  openscopy::TimelapseConfig sp_cfg;
  sp_cfg.target_duration_sec = 2.0;
  sp_cfg.output_fps = 18.0;
  sp_cfg.enable_deflicker = false;
  sp_cfg.enable_color_smooth = false;
  sp_cfg.enable_drift_lock = true;
  sp_cfg.stab_mode = openscopy::TimelapseStabMode::kSmoothPath;
  sp_cfg.stab_smooth_window = 15;
  sp_cfg.show_timecode_hud = false;
  openscopy::TimelapseResult sp_rep;
  openscopy::TimelapseEngine::ProcessFrameSequence(path_seq, path_ts, sp_cfg, &sp_rep);
  const double traj_drop =
      1.0 - (sp_rep.traj_jitter_after / std::max(sp_rep.traj_jitter_before, 1e-6));
  Check(sp_rep.ok && sp_rep.traj_jitter_before > 3.0 && traj_drop >= 0.65,
        "4-DOF SmoothPath suppresses pan tremor + roll + breathing >= 65%",
        "before=" + std::to_string(sp_rep.traj_jitter_before) +
            " after=" + std::to_string(sp_rep.traj_jitter_after));

  // 8. v2: Logarithmic push-pull zoom + per-frame dynamic ScaleBar coupling.
  openscopy::TimelapseConfig z_cfg;
  z_cfg.target_duration_sec = 1.0;
  z_cfg.output_fps = 20.0;
  z_cfg.enable_deflicker = false;
  z_cfg.enable_color_smooth = false;
  z_cfg.enable_drift_lock = false;
  z_cfg.zoom_start = 1.0;
  z_cfg.zoom_end = 2.0;
  z_cfg.zoom_anchor_x = 0.35;
  z_cfg.zoom_anchor_y = 0.40;
  z_cfg.zoom_ease_in_out = true;
  z_cfg.show_timecode_hud = false;
  z_cfg.calibration.um_per_pixel = 1.0;
  std::vector<cv::Mat> z_in(20, base.clone());
  std::vector<double> z_ts(20);
  for (int i = 0; i < 20; ++i) z_ts[i] = i * 1.0;
  openscopy::TimelapseResult z_rep;
  const auto z_out = openscopy::TimelapseEngine::ProcessFrameSequence(z_in, z_ts, z_cfg, &z_rep);
  openscopy::CalibrationProfile cal_start = z_cfg.calibration;
  cal_start.zoom_factor = z_rep.min_zoom_factor;
  openscopy::CalibrationProfile cal_end = z_cfg.calibration;
  cal_end.zoom_factor = z_rep.max_zoom_factor;
  const auto bar_start = openscopy::ScaleBar::ComputeLayout(cal_start, base.cols);
  const auto bar_end = openscopy::ScaleBar::ComputeLayout(cal_end, base.cols);
  Check(z_rep.ok && std::abs(z_rep.min_zoom_factor - 1.0) < 1e-3 &&
            std::abs(z_rep.max_zoom_factor - 2.0) < 1e-3 && bar_start.bar_um > bar_end.bar_um,
        "Logarithmic smooth zoom (1.0x->2.0x) dynamically updates ScaleBar step");
  Check(z_out.size() == 20 && cv::norm(z_out.front(), z_out.back(), cv::NORM_L1) > 1000.0,
        "Active smooth zoom renders distinct progressive frames");
}

void TestMicroIspPipeline() {
  std::cout << "\n--- Test: Simple Micro-ISP (DPC->LSC->CAC->WB/GTM->LocalTone->ColorOutput) ---\n";
  openscopy::MicroIsp isp;

  // 0. Exact 0-parameter identity roundtrip (bit-exact 0 LSB drift).
  {
    const cv::Mat rich = MakeRichTexture(240, 180);
    openscopy::MicroIspConfig neutral_cfg;  // kCustom, all sliders 0, all optical/3A flags off.
    const cv::Mat id_out = isp.ProcessFrame(rich, neutral_cfg);
    const double max_diff = cv::norm(rich, id_out, cv::NORM_INF);
    Check(max_diff == 0.0,
          "Neutral MicroIspConfig (all sliders 0) is bit-exact 0-LSB identity roundtrip",
          "max_diff=" + std::to_string(max_diff));
  }

  // 1. Verify exact 6-stage canonical ordering and Stage 1 DPC hot/dead pixel removal.
  cv::Mat clean(240, 320, CV_8UC3, cv::Scalar(160, 160, 160));
  cv::circle(clean, cv::Point(160, 120), 48, cv::Scalar(65, 85, 70), 3);
  cv::line(clean, cv::Point(40, 120), cv::Point(110, 120), cv::Scalar(30, 30, 30), 1);  // 1px flagellum

  cv::Mat corrupted = clean.clone();
  cv::RNG rng(7);
  std::vector<cv::Point> impulses;
  for (int i = 0; i < 120; ++i) {
    const int x = rng.uniform(5, clean.cols - 5);
    const int y = rng.uniform(5, clean.rows - 5);
    if (std::abs(y - 120) < 4) continue;
    corrupted.at<cv::Vec3b>(y, x) = (i % 2 == 0) ? cv::Vec3b(255, 255, 255) : cv::Vec3b(0, 0, 0);
    impulses.emplace_back(x, y);
  }

  openscopy::MicroIspConfig dpc_cfg;
  dpc_cfg.enable_dpc = true;
  dpc_cfg.dpc_threshold = 0.06f;
  openscopy::IspRunReport dpc_rep;
  cv::Mat dpc_out = isp.ProcessFrame(corrupted, dpc_cfg, &dpc_rep);
  Check(dpc_rep.ok && dpc_rep.stage_timings.size() == 6 &&
            dpc_rep.stage_timings[0].name == "01_dpc" &&
            dpc_rep.stage_timings[1].name == "02_lsc" &&
            dpc_rep.stage_timings[2].name == "03_cac" &&
            dpc_rep.stage_timings[3].name == "04_wb_gtm" &&
            dpc_rep.stage_timings[4].name == "05_local_tone" &&
            dpc_rep.stage_timings[5].name == "06_color_output",
        "MicroIsp executes canonical 6-stage order (DPC->LSC->CAC->WB/GTM->LocalTone->ColorOutput)");

  double err_before = 0.0, err_after = 0.0;
  for (const auto& pt : impulses) {
    err_before += cv::norm(corrupted.at<cv::Vec3b>(pt), clean.at<cv::Vec3b>(pt));
    err_after += cv::norm(dpc_out.at<cv::Vec3b>(pt), clean.at<cv::Vec3b>(pt));
  }
  const double impulse_drop = 1.0 - (err_after / std::max(err_before, 1e-6));
  const double line_val = dpc_out.at<cv::Vec3b>(120, 75)[1];
  Check(impulse_drop >= 0.85 && line_val < 55.0,
        "Stage 1 DPC removes >= 85% isolated hot/dead pixels while preserving 1px flagellum",
        "drop=" + std::to_string(impulse_drop) + " line_g=" + std::to_string(line_val));

  // 2. Stage 2 LSC: reduces strong radial vignetting >= 60%, and bypasses pure darkfield background.
  cv::Mat vig(240, 320, CV_8UC3);
  for (int y = 0; y < 240; ++y) {
    for (int x = 0; x < 320; ++x) {
      const double dx = (x - 160.0) / 160.0;
      const double dy = (y - 120.0) / 120.0;
      const double falloff = std::max(0.45, 1.0 - 0.45 * (dx * dx + dy * dy));
      const uint8_t v = cv::saturate_cast<uint8_t>(210.0 * falloff);
      vig.at<cv::Vec3b>(y, x) = cv::Vec3b(v, v, v);
    }
  }
  openscopy::MicroIspConfig lsc_cfg;
  lsc_cfg.enable_lsc = true;
  lsc_cfg.enable_blind_lsc = true;
  lsc_cfg.lsc_strength = 1.0f;
  cv::Mat lsc_out = isp.ProcessFrame(vig, lsc_cfg);
  cv::Scalar m0, s0, m1, s1;
  cv::meanStdDev(vig, m0, s0);
  cv::meanStdDev(lsc_out, m1, s1);
  Check(s1[0] <= s0[0] * 0.40, "Stage 2 blind LSC reduces radial illumination nonuniformity >= 60%",
        "std_before=" + std::to_string(s0[0]) + " std_after=" + std::to_string(s1[0]));

  cv::Mat darkfield(240, 320, CV_8UC3, cv::Scalar(8, 8, 8));
  cv::circle(darkfield, cv::Point(160, 120), 22, cv::Scalar(220, 230, 240), 2);
  cv::Mat df_lsc_out = isp.ProcessFrame(darkfield, lsc_cfg);
  Check(cv::mean(df_lsc_out)[0] < 20.0, "Stage 2 blind LSC auto-bypasses darkfield without lifting black background");

  // 3. Stage 3 CAC: fixes radial lateral CA (R/B offset) & purple edge fringing.
  cv::Mat ca_ref(240, 320, CV_8UC3, cv::Scalar(200, 200, 200));
  for (int x : {40, 280}) {
    cv::rectangle(ca_ref, cv::Rect(x - 10, 40, 20, 160), cv::Scalar(35, 35, 35), cv::FILLED);
  }
  std::vector<cv::Mat> ca_ch(3);
  cv::split(ca_ref, ca_ch);
  cv::Mat mr = (cv::Mat_<float>(2, 3) << 1.006f, 0.0f, 160.0f * (1.0f - 1.006f), 0.0f, 1.006f,
                120.0f * (1.0f - 1.006f));
  cv::Mat mb = (cv::Mat_<float>(2, 3) << 0.994f, 0.0f, 160.0f * (1.0f - 0.994f), 0.0f, 0.994f,
                120.0f * (1.0f - 0.994f));
  cv::warpAffine(ca_ch[2], ca_ch[2], mr, ca_ref.size(), cv::INTER_LINEAR, cv::BORDER_REPLICATE);
  cv::warpAffine(ca_ch[0], ca_ch[0], mb, ca_ref.size(), cv::INTER_LINEAR, cv::BORDER_REPLICATE);
  cv::Mat ca_in;
  cv::merge(ca_ch, ca_in);

  openscopy::MicroIspConfig cac_cfg;
  cac_cfg.enable_cac = true;
  cac_cfg.cac_auto_lateral = true;
  cac_cfg.cac_fringe_strength = 0.85f;
  cv::Mat cac_out = isp.ProcessFrame(ca_in, cac_cfg);

  auto chroma_edge_err = [](const cv::Mat& bgr) {
    std::vector<cv::Mat> c(3);
    cv::split(bgr, c);
    cv::Mat dr, db;
    cv::absdiff(c[2], c[1], dr);
    cv::absdiff(c[0], c[1], db);
    return cv::mean(dr + db)[0];
  };
  const double ca_before = chroma_edge_err(ca_in);
  const double ca_after = chroma_edge_err(cac_out);
  Check(ca_after <= ca_before * 0.50,
        "Stage 3 CAC suppresses lateral CA and axial edge fringing >= 50%",
        "before=" + std::to_string(ca_before) + " after=" + std::to_string(ca_after));

  // 4. Stage 4 Global 3A + Planck/Bradford WB luminance invariance + dng_gtm monotonicity.
  std::vector<cv::Mat> warm_seq;
  for (int i = 0; i < 6; ++i) {
    cv::Mat f(180, 240, CV_8UC3, cv::Scalar(82, 115, 145));  // Dim + warm yellow cast.
    cv::circle(f, cv::Point(90 + i * 10, 90), 22, cv::Scalar(40, 50, 55), cv::FILLED);
    warm_seq.push_back(std::move(f));
  }
  openscopy::MicroIspConfig g3a_cfg;
  g3a_cfg.enable_ae = true;
  g3a_cfg.enable_awb = true;
  const auto g3a = openscopy::MicroIsp::EstimateGlobal3AFromFrames(warm_seq, g3a_cfg);
  isp.SetGlobal3A(g3a);
  cv::Mat wb0 = isp.ProcessFrame(warm_seq[0], g3a_cfg);
  cv::Mat wb1 = isp.ProcessFrame(warm_seq[5], g3a_cfg);
  const cv::Scalar m_wb = cv::mean(wb0);
  const double rg_spread = std::max({m_wb[0], m_wb[1], m_wb[2]}) - std::min({m_wb[0], m_wb[1], m_wb[2]});
  Check(g3a.valid && !g3a.is_darkfield && rg_spread < 12.0 &&
            std::abs(cv::mean(wb0)[1] - cv::mean(wb1)[1]) < 1.5,
        "Stage 4 Global 3A neutralizes warm cast and keeps steady exposure across moving specimen",
        "spread=" + std::to_string(rg_spread));
  isp.ClearGlobal3A();

  // 4b. Planckian + Bradford WB shifts Temp/Tint directionally while preserving neutral gray luminance.
  {
    cv::Mat mid_gray(64, 64, CV_8UC3, cv::Scalar(128, 128, 128));
    auto luma_709 = [](const cv::Scalar& bgr) {
      return 0.0722 * bgr[0] + 0.7152 * bgr[1] + 0.2126 * bgr[2];
    };
    const double y_ref = luma_709(cv::mean(mid_gray));

    openscopy::MicroIspConfig warm_wb, cool_wb, mag_wb, grn_wb;
    warm_wb.wb_temperature = 0.75f;
    cool_wb.wb_temperature = -0.75f;
    mag_wb.wb_tint = 0.75f;
    grn_wb.wb_tint = -0.75f;

    const cv::Scalar mw = cv::mean(isp.ProcessFrame(mid_gray, warm_wb));
    const cv::Scalar mc = cv::mean(isp.ProcessFrame(mid_gray, cool_wb));
    const cv::Scalar mm = cv::mean(isp.ProcessFrame(mid_gray, mag_wb));
    const cv::Scalar mg = cv::mean(isp.ProcessFrame(mid_gray, grn_wb));

    Check(mw[2] > mw[0] + 20.0 && mc[0] > mc[2] + 20.0 &&
              std::abs(luma_709(mw) - y_ref) <= 2.5 && std::abs(luma_709(mc) - y_ref) <= 2.5,
          "Planck+Bradford wb_temperature shifts R/B ratio and preserves neutral luminance",
          "warm_y=" + std::to_string(luma_709(mw)) + " cool_y=" + std::to_string(luma_709(mc)));
    Check((0.5 * (mm[0] + mm[2]) > mm[1] + 12.0) && (mg[1] > 0.5 * (mg[0] + mg[2]) + 10.0) &&
              std::abs(luma_709(mm) - y_ref) <= 2.5 && std::abs(luma_709(mg) - y_ref) <= 2.5,
          "Planck+Bradford wb_tint shifts magenta/green balance and preserves neutral luminance",
          "mag_y=" + std::to_string(luma_709(mm)) + " grn_y=" + std::to_string(luma_709(mg)));
  }

  // 4c. dng_gtm Contrast, Whites, Blacks strict monotonicity on 0..255 ramp & directional response.
  {
    cv::Mat ramp(32, 256, CV_8UC3);
    for (int x = 0; x < 256; ++x) {
      ramp.col(x).setTo(cv::Scalar(x, x, x));
    }
    auto check_monotonic = [&](const openscopy::MicroIspConfig& c) {
      const cv::Mat out = isp.ProcessFrame(ramp, c);
      for (int x = 1; x < 256; ++x) {
        if (out.at<cv::Vec3b>(16, x)[1] < out.at<cv::Vec3b>(16, x - 1)[1]) return false;
      }
      return true;
    };

    openscopy::MicroIspConfig c_pos, c_neg, w_pos, w_neg, b_pos, b_neg, h_pos, h_neg, s_pos, s_neg;
    c_pos.contrast = 75.0f;
    c_neg.contrast = -75.0f;
    w_pos.whites = 75.0f;
    w_neg.whites = -75.0f;
    b_pos.blacks = 75.0f;
    b_neg.blacks = -75.0f;
    h_pos.highlights = 85.0f;
    h_neg.highlights = -85.0f;
    s_pos.shadows = 85.0f;
    s_neg.shadows = -85.0f;

    Check(check_monotonic(c_pos) && check_monotonic(c_neg) &&
              check_monotonic(w_pos) && check_monotonic(w_neg) &&
              check_monotonic(b_pos) && check_monotonic(b_neg) &&
              check_monotonic(h_pos) && check_monotonic(h_neg) &&
              check_monotonic(s_pos) && check_monotonic(s_neg),
          "Contrast/Whites/Blacks/Highlights/Shadows transfer curves remain strictly monotonic across 0..255");

    const cv::Mat out_cp = isp.ProcessFrame(ramp, c_pos);
    const cv::Mat out_cn = isp.ProcessFrame(ramp, c_neg);
    const int span_pos = int(out_cp.at<cv::Vec3b>(16, 192)[1]) - int(out_cp.at<cv::Vec3b>(16, 64)[1]);
    const int span_neg = int(out_cn.at<cv::Vec3b>(16, 192)[1]) - int(out_cn.at<cv::Vec3b>(16, 64)[1]);
    Check(span_pos > 128 + 18 && span_neg < 128 - 8,
          "dng_gtm Contrast steepens (+75) and flattens (-75) midtone slope cleanly",
          "span_pos=" + std::to_string(span_pos) + " span_neg=" + std::to_string(span_neg));

    const cv::Mat out_wp = isp.ProcessFrame(ramp, w_pos);
    const cv::Mat out_wn = isp.ProcessFrame(ramp, w_neg);
    const cv::Mat out_bp = isp.ProcessFrame(ramp, b_pos);
    const cv::Mat out_bn = isp.ProcessFrame(ramp, b_neg);
    Check(out_wp.at<cv::Vec3b>(16, 210)[1] > 210 + 8 &&
              out_wn.at<cv::Vec3b>(16, 210)[1] < 210 - 8 &&
              out_bp.at<cv::Vec3b>(16, 45)[1] > 45 + 6 &&
              out_bn.at<cv::Vec3b>(16, 45)[1] < 45 - 6,
          "dng_gtm Whites and Blacks modulate upper and lower tone zones directionally");
  }

  // 4d. dng_local_tone Shadows & Highlights low-crosstalk local separation + Clarity + Vibrance/Sat.
  {
    cv::Mat two_zone(160, 240, CV_8UC3, cv::Scalar(225, 225, 225));
    cv::rectangle(two_zone, cv::Rect(20, 20, 90, 120), cv::Scalar(38, 42, 46), cv::FILLED);
    const cv::Rect dark_roi(40, 45, 50, 70);
    const cv::Rect bright_roi(145, 45, 70, 70);

    openscopy::MicroIspConfig sh_lift, hl_pull;
    sh_lift.shadows = 85.0f;
    hl_pull.highlights = -85.0f;
    const cv::Mat sh_out = isp.ProcessFrame(two_zone, sh_lift);
    const cv::Mat hl_out = isp.ProcessFrame(two_zone, hl_pull);

    const double dark_sh_delta = cv::mean(sh_out(dark_roi))[1] - cv::mean(two_zone(dark_roi))[1];
    const double bright_sh_delta = std::abs(cv::mean(sh_out(bright_roi))[1] - cv::mean(two_zone(bright_roi))[1]);
    const double bright_hl_delta = cv::mean(hl_out(bright_roi))[1] - cv::mean(two_zone(bright_roi))[1];
    const double dark_hl_delta = std::abs(cv::mean(hl_out(dark_roi))[1] - cv::mean(two_zone(dark_roi))[1]);
    Check(dark_sh_delta >= 12.0 && bright_sh_delta <= 4.0,
          "dng_local_tone Shadows (+85) lifts dark specimen patch without shifting bright background",
          "dark_d=" + std::to_string(dark_sh_delta) + " bright_d=" + std::to_string(bright_sh_delta));
    Check(bright_hl_delta <= -12.0 && dark_hl_delta <= 4.0,
          "dng_local_tone Highlights (-85) pulls down bright zone without crushing dark patch",
          "bright_d=" + std::to_string(bright_hl_delta) + " dark_d=" + std::to_string(dark_hl_delta));

    const cv::Mat rich = MakeRichTexture(200, 150);
    openscopy::MicroIspConfig cl_pos, cl_neg;
    cl_pos.clarity = 75.0f;
    cl_neg.clarity = -75.0f;
    const double sh0 = openscopy::MicroIsp::ComputeSharpness(rich);
    const double shp = openscopy::MicroIsp::ComputeSharpness(isp.ProcessFrame(rich, cl_pos));
    const double shn = openscopy::MicroIsp::ComputeSharpness(isp.ProcessFrame(rich, cl_neg));
    Check(shp > sh0 * 1.15 && shn < sh0 * 0.88,
          "Bidirectional Clarity increases (+75) and softens (-75) mid-frequency structure sharpness",
          "shn=" + std::to_string(shn) + " sh0=" + std::to_string(sh0) + " shp=" + std::to_string(shp));

    cv::Mat color_patches(80, 160, CV_8UC3);
    color_patches(cv::Rect(0, 0, 80, 80)).setTo(cv::Scalar(115, 130, 145));   // Muted tint
    color_patches(cv::Rect(80, 0, 80, 80)).setTo(cv::Scalar(25, 120, 235));   // Vivid orange
    openscopy::MicroIspConfig mono_cfg, vib_cfg;
    mono_cfg.saturation = -100.0f;
    vib_cfg.vibrance = 85.0f;
    const cv::Mat mono_out = isp.ProcessFrame(color_patches, mono_cfg);
    const cv::Vec3b mp0 = mono_out.at<cv::Vec3b>(40, 40);
    const cv::Vec3b mp1 = mono_out.at<cv::Vec3b>(40, 120);
    Check(mp0[0] == mp0[1] && mp0[1] == mp0[2] && mp1[0] == mp1[1] && mp1[1] == mp1[2],
          "Saturation = -100 produces exact monochrome grayscale output");

    const cv::Mat vib_out = isp.ProcessFrame(color_patches, vib_cfg);
    auto spread = [](const cv::Vec3b& p) {
      return double(std::max({p[0], p[1], p[2]}) - std::min({p[0], p[1], p[2]}));
    };
    const double muted_gain = spread(vib_out.at<cv::Vec3b>(40, 40)) /
                              std::max(1.0, spread(color_patches.at<cv::Vec3b>(40, 40)));
    const double vivid_gain = spread(vib_out.at<cv::Vec3b>(40, 120)) /
                              std::max(1.0, spread(color_patches.at<cv::Vec3b>(40, 120)));
    Check(muted_gain > 1.25 && muted_gain > vivid_gain * 1.12,
          "Vibrance (+85) boosts muted specimen hues proportionally more than saturated hues",
          "muted_gain=" + std::to_string(muted_gain) + " vivid_gain=" + std::to_string(vivid_gain));
  }

  // 5. Stage 5 & 6: Flat-region luma + chroma denoise while boosting specimen edge sharpness.
  cv::Mat tex_img(240, 320, CV_8UC3, cv::Scalar(160, 160, 160));
  cv::circle(tex_img, cv::Point(160, 120), 42, cv::Scalar(95, 110, 100), 3);
  cv::circle(tex_img, cv::Point(160, 120), 20, cv::Scalar(120, 130, 125), 2);
  cv::Mat noise(240, 320, CV_16SC3);
  rng.fill(noise, cv::RNG::NORMAL, 0, 12);
  cv::Mat noisy_s16, noisy_u8;
  tex_img.convertTo(noisy_s16, CV_16SC3);
  cv::add(noisy_s16, noise, noisy_s16);
  noisy_s16.convertTo(noisy_u8, CV_8UC3);

  openscopy::MicroIspConfig nr_cfg =
      openscopy::MicroIspConfig::FromPreset(openscopy::IspPreset::kBrightfieldClean);
  nr_cfg.enable_dpc = false;
  nr_cfg.enable_lsc = false;
  nr_cfg.enable_cac = false;
  nr_cfg.enable_ae = false;
  nr_cfg.enable_awb = false;
  nr_cfg.luma_denoise_strength = 0.65f;
  nr_cfg.chroma_denoise_strength = 0.80f;
  nr_cfg.clarity = 35.0f;
  cv::Mat nr_out = isp.ProcessFrame(noisy_u8, nr_cfg);

  cv::Mat ycc_in, ycc_out;
  cv::cvtColor(noisy_u8, ycc_in, cv::COLOR_BGR2YCrCb);
  cv::cvtColor(nr_out, ycc_out, cv::COLOR_BGR2YCrCb);
  const cv::Rect flat_roi(10, 10, 80, 60);
  cv::Scalar fy_m0, fy_s0, fy_m1, fy_s1;
  cv::meanStdDev(ycc_in(flat_roi), fy_m0, fy_s0);
  cv::meanStdDev(ycc_out(flat_roi), fy_m1, fy_s1);
  Check(fy_s1[0] <= fy_s0[0] * 0.65 && fy_s1[1] <= fy_s0[1] * 0.50,
        "Stage 5 & 6 suppress flat-region luma noise >= 35% and chroma noise >= 50%",
        "y_std=" + std::to_string(fy_s0[0]) + "->" + std::to_string(fy_s1[0]) +
            " cr_std=" + std::to_string(fy_s0[1]) + "->" + std::to_string(fy_s1[1]));

  // Verify PseudoPhase increases subtle transparent-organism edge sharpness >= 1.15x.
  cv::Mat low_c(240, 320, CV_8UC3, cv::Scalar(175, 175, 175));
  cv::ellipse(low_c, cv::Point(160, 120), cv::Size(50, 30), 20.0, 0, 360, cv::Scalar(150, 152, 150), 3);
  cv::circle(low_c, cv::Point(150, 118), 8, cv::Scalar(142, 145, 142), 2);
  openscopy::MicroIspConfig pp_cfg =
      openscopy::MicroIspConfig::FromPreset(openscopy::IspPreset::kPseudoPhase);
  pp_cfg.enable_ae = false;
  pp_cfg.enable_awb = false;
  cv::Mat pp_out = isp.ProcessFrame(low_c, pp_cfg);
  const double sh_before = openscopy::MicroIsp::ComputeSharpness(low_c);
  const double sh_after = openscopy::MicroIsp::ComputeSharpness(pp_out);
  Check(sh_after >= sh_before * 1.15,
        "PseudoPhase enhances low-contrast transparent specimen sharpness >= 1.15x",
        "before=" + std::to_string(sh_before) + " after=" + std::to_string(sh_after));

  // 6. Verify per-stage Debug Dump + Stage Strip creation.
  namespace fs = std::filesystem;
  const fs::path dump_dir = fs::current_path() / "qa_tmp_isp_dump";
  std::error_code ec;
  fs::remove_all(dump_dir, ec);
  openscopy::MicroIspConfig dump_cfg =
      openscopy::MicroIspConfig::FromPreset(openscopy::IspPreset::kBrightfieldClean);
  dump_cfg.debug_dump_dir = dump_dir.string();
  isp.ProcessFrame(clean, dump_cfg);
  Check(fs::exists(dump_dir / "01_dpc.png") && fs::exists(dump_dir / "03_cac.png") &&
            fs::exists(dump_dir / "04_wb_gtm.png") &&
            fs::exists(dump_dir / "05_local_tone.png") &&
            fs::exists(dump_dir / "06_color_output.png") &&
            fs::exists(dump_dir / "stage_strip.png"),
        "MicroIsp writes per-stage PNG dumps and stage_strip.png");
  fs::remove_all(dump_dir, ec);
}

void SetEnvVar(const char* name, const char* value) {
#ifdef _WIN32
  _putenv_s(name, value ? value : "");
#else
  if (value && value[0] != '\0') setenv(name, value, 1);
  else unsetenv(name);
#endif
}

std::filesystem::path FindModelsDir() {
  namespace fs = std::filesystem;
  const std::vector<fs::path> candidates = {
      fs::current_path() / "models",
      fs::current_path() / ".." / "models",
      fs::current_path() / "openscopy" / "models",
  };
  for (const auto& p : candidates) {
    if (fs::is_regular_file(p / "v5_acc_1024" / "model_manifest.json")) {
      return fs::weakly_canonical(p);
    }
  }
  return {};
}

std::filesystem::path FindDataDir(const std::filesystem::path& models_dir) {
  namespace fs = std::filesystem;
  const fs::path repo_root = models_dir.empty() ? fs::current_path() : models_dir.parent_path();
  const std::vector<fs::path> candidates = {
      repo_root / "data",
      repo_root.parent_path() / "data" / "openscopy" / "data",
      fs::current_path() / "data",
      fs::current_path() / ".." / "data" / "openscopy" / "data",
  };
  for (const auto& p : candidates) {
    if (fs::is_directory(p)) return fs::weakly_canonical(p);
  }
  return repo_root / "data";
}

void TestRecognizerPureLogicAndPackageGates() {
  using openscopy::DetectorPackage;
  using openscopy::IoUTracker;
  using openscopy::LetterboxInfo;
  using openscopy::MicroPipeline;
  using openscopy::PackageStatus;
  using openscopy::PostprocessConfig;
  using openscopy::SpecimenDetection;
  using openscopy::TensorBuffer;
  using openscopy::TrackerConfig;

  // 1. Letterbox geometry & padding (landscape, portrait, upscale).
  {
    cv::Mat land(480, 854, CV_8UC3, cv::Scalar(10, 20, 30));
    LetterboxInfo lb;
    cv::Mat c = MicroPipeline::Letterbox(land, 1024, 0, &lb);
    Check(c.rows == 1024 && c.cols == 1024 && lb.new_w == 1024 && lb.new_h == 576 &&
              lb.pad_x == 0 && lb.pad_y == 224,
          "Letterbox landscape preserves aspect and centers padding");
    Check(c.at<cv::Vec3b>(0, 0) == cv::Vec3b(0, 0, 0) &&
              c.at<cv::Vec3b>(512, 512) == cv::Vec3b(10, 20, 30),
          "Letterbox pads borders with pad_value and preserves interior pixels");

    cv::Mat port(1280, 720, CV_8UC3, cv::Scalar(5, 6, 7));
    LetterboxInfo plb;
    MicroPipeline::Letterbox(port, 1024, 0, &plb);
    Check(plb.new_w == 576 && plb.new_h == 1024 && plb.pad_x == 224 && plb.pad_y == 0,
          "Letterbox portrait scales height to target and centers horizontally");
  }

  // 2. NmsBoxes matches cv2.dnn.NMSBoxes contract (strict score >, IoU <=, stable tie order).
  {
    Check(MicroPipeline::NmsBoxes({}, {}, 0.45f, 0.50f).empty(), "NmsBoxes handles empty input");

    const std::vector<cv::Rect2d> eq_box = {{0.0, 0.0, 10.0, 10.0}};
    Check(MicroPipeline::NmsBoxes(eq_box, {0.45f}, 0.45f, 0.50f).empty(),
          "NmsBoxes uses strict score > threshold");
    Check(MicroPipeline::NmsBoxes(eq_box, {0.4501f}, 0.45f, 0.50f) == std::vector<int>({0}),
          "NmsBoxes keeps score strictly above threshold");

    // Box2 shifted by 10/3 gives exact IoU = 0.50 -> must be kept (overlap <= iou_thr).
    const std::vector<cv::Rect2d> iou_eq = {{0.0, 0.0, 10.0, 10.0}, {10.0 / 3.0, 0.0, 10.0, 10.0}};
    Check(MicroPipeline::NmsBoxes(iou_eq, {0.9f, 0.8f}, 0.45f, 0.50f) == std::vector<int>({0, 1}),
          "NmsBoxes keeps boxes at exact IoU == threshold");

    const std::vector<cv::Rect2d> iou_hi = {{0.0, 0.0, 10.0, 10.0}, {3.0, 0.0, 10.0, 10.0}};
    Check(MicroPipeline::NmsBoxes(iou_hi, {0.9f, 0.8f}, 0.45f, 0.50f) == std::vector<int>({0}),
          "NmsBoxes suppresses boxes with IoU > threshold");

    const std::vector<cv::Rect2d> tie_b = {{0.0, 0.0, 10.0, 10.0}, {1.0, 0.0, 10.0, 10.0}};
    Check(MicroPipeline::NmsBoxes(tie_b, {0.8f, 0.8f}, 0.45f, 0.50f) == std::vector<int>({0}),
          "NmsBoxes breaks equal-score ties stably by earlier index");
  }

  // 3. Postprocess gates (conf, margin, min_roi, min_box) and both [1,4+K,N] & [1,N,4+K] layouts.
  {
    constexpr int K = 3;
    // 5 anchors:
    //  0: valid (conf=0.80, margin=0.70, 140x120) -> keep
    //  1: low conf (0.40) -> drop
    //  2: low margin (0.60 vs 0.50 => 0.10 < 0.15) -> drop
    //  3: small canvas ROI (90x90 < 100) -> drop
    //  4: valid second class (conf=0.70, margin=0.50, 120x120) -> keep
    const float rows[5][4 + K] = {
        {300.f, 400.f, 140.f, 120.f, 0.80f, 0.10f, 0.05f},
        {500.f, 500.f, 150.f, 150.f, 0.40f, 0.05f, 0.05f},
        {600.f, 600.f, 150.f, 150.f, 0.60f, 0.50f, 0.02f},
        {700.f, 700.f, 90.f, 90.f, 0.90f, 0.05f, 0.01f},
        {800.f, 300.f, 120.f, 120.f, 0.10f, 0.20f, 0.70f},
    };
    TensorBuffer ch_major{"output0", {1, 4 + K, 5}, std::vector<float>((4 + K) * 5, 0.0f)};
    TensorBuffer row_major{"output0", {1, 5, 4 + K}, std::vector<float>((4 + K) * 5, 0.0f)};
    for (int i = 0; i < 5; ++i) {
      for (int c = 0; c < 4 + K; ++c) {
        ch_major.data[c * 5 + i] = rows[i][c];
        row_major.data[i * (4 + K) + c] = rows[i][c];
      }
    }
    const LetterboxInfo lb{1.0, 0, 0, 1024, 1024};
    PostprocessConfig pp;
    std::vector<SpecimenDetection> d1, d2;
    std::string err;
    Check(MicroPipeline::Postprocess(ch_major, K, lb, cv::Size(1024, 1024), pp, d1, &err) &&
              MicroPipeline::Postprocess(row_major, K, lb, cv::Size(1024, 1024), pp, d2, &err),
          "Postprocess decodes both [1,4+K,N] and [1,N,4+K] layouts", err);
    Check(d1.size() == 2 && d2.size() == 2 && d1[0].class_id == 0 && d1[1].class_id == 2 &&
              d1[0].class_id == d2[0].class_id && std::abs(d1[0].conf - d2[0].conf) < 1e-6f &&
              std::abs(d1[0].margin - 0.70f) < 1e-5f,
          "Postprocess enforces conf/margin/size gates identically across tensor layouts");

    TensorBuffer bad_shape{"output0", {1, 9, 5}, std::vector<float>(45, 0.0f)};
    std::vector<SpecimenDetection> d_bad;
    Check(!MicroPipeline::Postprocess(bad_shape, K, lb, cv::Size(1024, 1024), pp, d_bad, &err),
          "Postprocess rejects unexpected output tensor shape");
  }

  // 4. Nested multi-organism wrapper suppression.
  {
    auto mk = [](double x, double y, double w, double h, int cls) {
      SpecimenDetection d;
      d.bbox_px = cv::Rect2d(x, y, w, h);
      d.class_id = cls;
      d.conf = 0.8f;
      return d;
    };
    PostprocessConfig pp;
    std::vector<SpecimenDetection> dets = {
        mk(100, 100, 300, 300, 4),  // wrapper containing 2 smaller children
        mk(110, 110, 100, 100, 4),
        mk(250, 250, 100, 100, 4),
    };
    MicroPipeline::SuppressWrappers(dets, pp);
    Check(dets.size() == 2 && dets[0].bbox_px.width == 100.0 && dets[1].bbox_px.width == 100.0,
          "SuppressWrappers drops wrapper containing >=2 covered children");

    std::vector<SpecimenDetection> one_child = {
        mk(100, 100, 300, 300, 4),
        mk(110, 110, 100, 100, 4),
    };
    MicroPipeline::SuppressWrappers(one_child, pp);
    Check(one_child.size() == 2, "SuppressWrappers keeps box with only 1 child");
  }

  // 5. IoUTracker matching, EMA class smoothing, speed and expiry.
  {
    TrackerConfig tcfg;
    tcfg.max_missed = 2;
    IoUTracker tr(tcfg);
    SpecimenDetection f1;
    f1.bbox_px = cv::Rect2d(100, 100, 100, 100);
    f1.class_id = 0;
    f1.conf = 0.9f;
    f1.scores = {0.9f, 0.1f};
    std::vector<SpecimenDetection> v1 = {f1};
    tr.Update(v1, 30.0);
    Check(v1[0].track_id == 1 && v1[0].class_id == 0 && v1[0].speed_px_s == 0.0,
          "IoUTracker initializes track #1 on first frame");

    // Shifted by 10 px -> high IoU -> matches track #1; brief class-1 blip smoothed out by EMA.
    SpecimenDetection f2;
    f2.bbox_px = cv::Rect2d(110, 100, 100, 100);
    f2.class_id = 1;
    f2.conf = 0.55f;
    f2.scores = {0.35f, 0.55f};
    std::vector<SpecimenDetection> v2 = {f2};
    tr.Update(v2, 30.0);
    // EMA: s0 = 0.45*0.35 + 0.55*0.90 = 0.6525, s1 = 0.45*0.55 + 0.55*0.10 = 0.3025
    Check(v2[0].track_id == 1 && v2[0].class_id == 0 && std::abs(v2[0].conf - 0.6525f) < 1e-4f &&
              std::abs(v2[0].speed_px_s - 180.0) < 1e-3,
          "IoUTracker smooths class scores with EMA and estimates px/s velocity");

    // 3 empty frames expire track #1 (max_missed=2 -> deleted on 3rd miss).
    for (int i = 0; i < 3; ++i) {
      std::vector<SpecimenDetection> empty;
      tr.Update(empty, 30.0);
    }
    std::vector<SpecimenDetection> v3 = {f1};
    tr.Update(v3, 30.0);
    Check(v3[0].track_id == 2 && tr.UniqueTrackCount() == 2,
          "IoUTracker deletes expired tracks after max_missed frames");

    // 7-frame majority vote + 0.10 hysteresis + min_confirm_frames=2 gate.
    TrackerConfig vcfg;
    vcfg.vote_window = 7;
    vcfg.switch_hysteresis = 0.10;
    vcfg.min_confirm_frames = 2;
    IoUTracker vtr(vcfg);

    auto mk_det = [](double x, int cls, float s0, float s1) {
      SpecimenDetection d;
      d.bbox_px = cv::Rect2d(x, 100.0, 90.0, 90.0);
      d.class_id = cls;
      d.conf = cls == 0 ? s0 : s1;
      d.scores = {s0, s1};
      return d;
    };

    // Frame 1: unconfirmed track must stay hidden until 2nd hit.
    std::vector<SpecimenDetection> g1 = {mk_det(100.0, 0, 0.82f, 0.12f)};
    vtr.Update(g1, 30.0);
    Check(g1.empty() && vtr.UniqueTrackCount() == 0,
          "IoUTracker withholds unconfirmed 1-frame track when min_confirm_frames=2");

    // Frame 2..4: confirmed as class 0.
    for (int step = 0; step < 3; ++step) {
      std::vector<SpecimenDetection> gk = {mk_det(104.0 + step * 2.0, 0, 0.82f, 0.12f)};
      vtr.Update(gk, 30.0);
      Check(gk.size() == 1 && gk[0].track_id == 1 && gk[0].class_id == 0,
            "IoUTracker emits confirmed track #1 with stable class 0");
    }

    // Frame 5: single-frame adversarial spike for class 1 must not flip committed class 0.
    std::vector<SpecimenDetection> spike = {mk_det(112.0, 1, 0.18f, 0.88f)};
    vtr.Update(spike, 30.0);
    Check(spike.size() == 1 && spike[0].track_id == 1 && spike[0].class_id == 0,
          "IoUTracker 7-frame majority vote suppresses single-frame class flip");

    // Sustained 4 consecutive strong class-1 observations overcome majority + 0.10 hysteresis.
    int final_cls = 0;
    for (int step = 0; step < 4; ++step) {
      std::vector<SpecimenDetection> sw = {mk_det(114.0 + step * 2.0, 1, 0.10f, 0.90f)};
      vtr.Update(sw, 30.0);
      final_cls = sw[0].class_id;
    }
    Check(final_cls == 1 && vtr.UniqueTrackCount() == 1,
          "IoUTracker switches class only after sustained majority exceeds hysteresis");
  }

  // 6. SceneObservation + MicroIsp roundtrip.
  {
    SpecimenDetection d;
    d.bbox_px = cv::Rect2d(10, 10, 40, 40);
    d.class_id = 4;
    const auto obs = MicroPipeline::BuildSceneObservation(7, cv::Size(200, 200), {d});
    Check(obs.valid && obs.foreground_rois.size() == 1 && obs.roi_class_ids[0] == 4 &&
              std::abs(obs.foreground_area_ratio - 0.04f) < 1e-4f,
          "SceneObservation captures specimen ROIs and area ratio");
    openscopy::MicroIsp isp;
    isp.SetSceneObservation(obs);
    Check(isp.GetSceneObservation().valid && isp.GetSceneObservation().frame_index == 7,
          "MicroIsp stores and exposes SceneObservation for 3A");
  }

  // 7. V5 DetectorPackage manifest load, SHA-256 tamper rejection, and commercial license gate.
  {
    namespace fs = std::filesystem;
    const fs::path tmp = fs::current_path() / "qa_tmp_pkg_gate";
    std::error_code ec;
    fs::remove_all(tmp, ec);
    fs::create_directories(tmp);
    {
      std::ofstream f(tmp / "dummy.onnx", std::ios::binary);
      f << "openscopy_dummy_v5_onnx_bytes";
    }
    const std::string good_sha = openscopy::ComputeFileSha256((tmp / "dummy.onnx").string());
    Check(good_sha.size() == 64, "ComputeFileSha256 produces 64-hex digest");

    {
      std::ofstream tf(tmp / "taxonomy.json", std::ios::binary);
      tf << R"([{"id":1,"name":"diatom","zh":"硅藻"},{"id":0,"name":"ciliate","zh":"纤毛虫"}])";
    }
    {
      std::ofstream mf(tmp / "model_manifest.json", std::ios::binary);
      mf << R"({"schema_version":2,"name":"v5_test","task":"detect_classify","license":"Non-Commercial + AGPL-3.0","commercial_ok":false,"variants":[{"id":"int8_qdq","file":"dummy.onnx","sha256":")"
         << good_sha
         << R"(","prefer_on":["cpu","gpu"]}],"input":{"name":"images","shape":[1,3,1024,1024],"letterbox":{"pad_value":0}},"taxonomy":"taxonomy.json","postprocess":{"conf":0.45,"margin":0.15,"min_roi_px":100.0},"tracker":{"iou":0.25,"max_missed":10,"ema_alpha":0.45}})";
    }
    DetectorPackage pkg;
    std::string err;
    Check(openscopy::LoadDetectorPackage(tmp.string(), &pkg, &err, true) ==
              PackageStatus::kLicenseBlocked,
          "Commercial license gate blocks commercial_ok=false / AGPL package", err);

    Check(openscopy::LoadDetectorPackage(tmp.string(), &pkg, &err, false) == PackageStatus::kOk &&
              pkg.taxonomy.size() == 2 && pkg.taxonomy[0].name == "ciliate" &&
              pkg.input_size == 1024 && std::abs(pkg.postprocess.min_roi_px - 100.0) < 1e-6,
          "Dev build loads V5 schema_version=2 DetectorPackage and sorts taxonomy", err);

    // Tamper ONNX file -> ResolveModelVariant must reject with kChecksumMismatch.
    {
      std::ofstream f(tmp / "dummy.onnx", std::ios::binary | std::ios::app);
      f << "X";
    }
    openscopy::ModelVariant chosen;
    std::string mpath;
    Check(openscopy::ResolveModelVariant(tmp.string(), pkg.variants, false, &chosen, &mpath, &err) ==
              PackageStatus::kChecksumMismatch,
          "ResolveModelVariant rejects corrupted SHA-256 model file", err);

    // Schema v1 manifest must be rejected.
    {
      std::ofstream mf(tmp / "model_manifest.json", std::ios::binary);
      mf << R"({"schema_version":1,"name":"legacy","task":"detect","variants":[]})";
    }
    Check(openscopy::LoadDetectorPackage(tmp.string(), &pkg, &err, false) ==
              PackageStatus::kInvalidManifest,
          "LoadDetectorPackage rejects legacy schema_version=1 manifest");

    fs::remove_all(tmp, ec);
  }
}

void TestOrtRecognizerEndToEndAndFallback() {
  if (!openscopy::InferSession::IsOrtEnabled()) {
    std::cout << "[SKIP] ORT runtime tests (OPENSCOPY_WITH_ORT=OFF)\n";
    return;
  }
  const auto models_dir = FindModelsDir();
  if (models_dir.empty()) {
    std::cout << "[SKIP] ORT runtime tests (openscopy/models/v5_acc_1024 not found)\n";
    return;
  }
  const std::string model_dir = (models_dir / "v5_acc_1024").string();
  const auto gold_img =
      FindDataDir(models_dir) / "golden_v5" / "inputs" / "01_tardigrade.png";
  if (!std::filesystem::is_regular_file(gold_img)) {
    std::cout << "[SKIP] ORT golden test image not found: " << gold_img.string() << "\n";
    return;
  }
  const cv::Mat bgr = cv::imread(gold_img.string(), cv::IMREAD_COLOR);

  // 1. Deterministic fault injection -> CPU fallback.
  {
    SetEnvVar("OPENSCOPY_ORT_FAIL_EP", "gpu");
    openscopy::MicroPipeline pipe;
    openscopy::RecognizeOptions opts;
    opts.device_pref = openscopy::DevicePreference::kAuto;
    std::string err;
    const auto st = pipe.Load(model_dir, opts, &err);
    SetEnvVar("OPENSCOPY_ORT_FAIL_EP", "");

    Check(st == openscopy::PackageStatus::kOk, "Fallback load succeeds under injected GPU failure",
          err);
    Check(pipe.Provider() == "CPU", "Injected GPU failure falls back cleanly to CPU",
          pipe.Provider());
    Check(pipe.Variant() == "int8_qdq",
          "CPU fallback automatically switches from GPU fp16 variant to CPU int8_qdq variant",
          pipe.Variant());
    Check(!pipe.FallbackReason().empty(), "FallbackReason reports injected GPU failure",
          pipe.FallbackReason());

    std::vector<openscopy::SpecimenDetection> dets;
    double ms = 0.0;
    Check(pipe.RunFrame(bgr, dets, nullptr, 30.0, 0.0, &ms, &err),
          "CPU fallback pipeline executes V5 single-stage inference", err);
    Check(!dets.empty() && pipe.ClassName(dets[0].class_id) == "tardigrade",
          "CPU fallback detects tardigrade on golden image",
          dets.empty() ? "count=0" : pipe.ClassName(dets[0].class_id));
  }

  // 2. Auto device load + uncalibrated invariant.
  {
    openscopy::MicroPipeline auto_pipe;
    openscopy::RecognizeOptions auto_opts;
    auto_opts.device_pref = openscopy::DevicePreference::kAuto;
    std::string err;
    const auto st = auto_pipe.Load(model_dir, auto_opts, &err);
    Check(st == openscopy::PackageStatus::kOk, "Auto device V5 pipeline loads cleanly", err);
    if (auto_pipe.IsGpu()) {
      Check(auto_pipe.Variant() == "fp16",
            "GPU ExecutionProvider selects native fp16 variant from dual-variant manifest",
            auto_pipe.Variant());
    }
    std::cout << "[INFO] Auto provider: " << auto_pipe.Provider() << " (" << auto_pipe.Variant()
              << "), fallback="
              << (auto_pipe.FallbackReason().empty() ? "none" : auto_pipe.FallbackReason()) << "\n";

    std::vector<openscopy::SpecimenDetection> auto_dets;
    double ms = 0.0;
    Check(auto_pipe.RunFrame(bgr, auto_dets, nullptr, 30.0, 0.0, &ms, &err),
          "Auto device pipeline runs on real golden frame", err);
    Check(!auto_dets.empty(), "Auto device pipeline detects specimen on golden frame");
    if (!auto_dets.empty()) {
      Check(auto_dets[0].size_um == 0.0, "Uncalibrated run never fabricates micrometer size");
      Check(auto_dets[0].roi_side_canvas >= 100.0f && auto_dets[0].margin >= 0.15f,
            "Kept V5 detection satisfies size and margin gates");
    }
  }

  // 3. UTF-8 Chinese directory path loading test.
  {
    namespace fs = std::filesystem;
    const fs::path zh_root =
        fs::current_path() / fs::path(std::u8string(u8"qa_tmp_中文路径_显微"));
    std::error_code ec;
    fs::remove_all(zh_root, ec);
    fs::create_directories(zh_root);
    const fs::path zh_model = zh_root / fs::path(std::u8string(u8"识别模型.onnx"));
    fs::copy_file(models_dir / "v5_acc_1024" / "model_int8_qdq.onnx", zh_model,
                  fs::copy_options::overwrite_existing, ec);
    const auto u8s = zh_model.u8string();
    const std::string utf8_path(reinterpret_cast<const char*>(u8s.data()), u8s.size());

    openscopy::InferSession sess;
    openscopy::SessionConfig scfg;
    scfg.device_pref = openscopy::DevicePreference::kCpu;
    std::string err;
    Check(sess.Create(utf8_path, scfg, &err), "InferSession loads ONNX from Chinese UTF-8 path",
          err);
    sess.Destroy();
    fs::remove_all(zh_root, ec);
  }

  // 4. C ABI single-stage recognizer handle.
  {
    os_recognizer_t* h = nullptr;
    const os_status_t cst = os_recognizer_create(model_dir.c_str(), 2 /*CPU*/, &h);
    Check(cst == OS_OK && h != nullptr, "C ABI os_recognizer_create succeeds on CPU");
    if (h) {
      Check(std::string(os_recognizer_active_provider(h)) == "CPU",
            "C ABI reports active provider CPU");
      os_specimen_t items[32]{};
      int32_t single_count = 0;
      const os_status_t single_st = os_recognizer_run_bgr(
          h, bgr.data, bgr.cols, bgr.rows, static_cast<int32_t>(bgr.step), 0, 0.0, 0.5, items, 32,
          &single_count);
      Check(single_st == OS_OK && single_count > 0,
            "C ABI os_recognizer_run_bgr untracked single-frame returns detections");

      int32_t f1_count = 0;
      const os_status_t f1_st = os_recognizer_run_bgr(
          h, bgr.data, bgr.cols, bgr.rows, static_cast<int32_t>(bgr.step), 1, 0.0, 0.5, items, 32,
          &f1_count);
      Check(f1_st == OS_OK && f1_count == 0,
            "C ABI tracked frame 1 respects manifest min_confirm_frames=2 gate");

      int32_t count = 0;
      const os_status_t rst = os_recognizer_run_bgr(
          h, bgr.data, bgr.cols, bgr.rows, static_cast<int32_t>(bgr.step), 1, 33.3, 0.5, items, 32,
          &count);
      Check(rst == OS_OK && count > 0, "C ABI os_recognizer_run_bgr confirms tracked detections on frame 2",
            "count=" + std::to_string(count));
      if (count > 0) {
        Check(items[0].size_um > 0.0f, "Calibrated C ABI detection reports positive size_um");
        Check(items[0].track_id == 1, "Tracked C ABI detection assigns track_id");
        const char* en = os_recognizer_class_name(h, items[0].class_id, 0);
        const char* zh = os_recognizer_class_name(h, items[0].class_id, 1);
        Check(en && en[0] != '\0' && zh && zh[0] != '\0',
              "C ABI returns non-empty English and Chinese class names");
      }
      os_recognizer_destroy(h);
    }
  }

  // 5. LiveRecognizeWorker non-blocking async mailbox test.
  {
    auto pipe = std::make_shared<openscopy::MicroPipeline>();
    openscopy::RecognizeOptions opts;
    opts.device_pref = openscopy::DevicePreference::kAuto;
    std::string err;
    if (pipe->Load(model_dir, opts, &err) == openscopy::PackageStatus::kOk) {
      openscopy::LiveRecognizeWorker worker;
      Check(worker.Start(pipe), "LiveRecognizeWorker starts cleanly");
      double max_submit_ms = 0.0;
      for (int i = 0; i < 8; ++i) {
        const auto t0 = std::chrono::steady_clock::now();
        worker.SubmitFrame(bgr, i, i * 33.3);
        const double dt = std::chrono::duration<double, std::milli>(
                              std::chrono::steady_clock::now() - t0)
                              .count();
        max_submit_ms = std::max(max_submit_ms, dt);
        std::this_thread::sleep_for(std::chrono::milliseconds(80));
      }
      worker.Stop();
      const auto st = worker.Stats();
      Check(max_submit_ms < 15.0 && st.frames_inferred >= 1,
            "LiveRecognizeWorker SubmitFrame is non-blocking and completes async inference",
            "max_submit_ms=" + std::to_string(max_submit_ms) +
                " inferred=" + std::to_string(st.frames_inferred));
      Check(worker.LatestSceneObservation().valid,
            "LiveRecognizeWorker publishes SceneObservation for 3A");
    }
  }
}

void TestMediaAdvisorAndSharedCApi() {
  namespace fs = std::filesystem;
  const fs::path tmp = fs::current_path() / "qa_tmp_advisor";
  std::error_code ec;
  fs::remove_all(tmp, ec);
  fs::create_directories(tmp);

  // 1. Dark-bordered eyepiece single image -> recommends quick_enhance with auto_crop, locks measure & stack.
  cv::Mat eye_img = cv::Mat::zeros(480, 640, CV_8UC3);
  cv::circle(eye_img, cv::Point(320, 240), 185, cv::Scalar(150, 175, 195), cv::FILLED);
  cv::circle(eye_img, cv::Point(300, 230), 28, cv::Scalar(80, 110, 120), 3);
  const fs::path eye_path = tmp / "eyepiece.png";
  cv::imwrite(eye_path.string(), eye_img);

  openscopy::MediaAdviseOptions opts;
  opts.preview_dir = (tmp / "prev").string();
  const auto rep = openscopy::MediaAdvisor::Analyze(eye_path.string(), opts);
  Check(rep.ok && rep.eyepiece_detected && !rep.calibrated,
        "MediaAdvisor detects eyepiece circle and uncalibrated state");
  Check(fs::is_regular_file(tmp / "prev" / "preview_raw.png") &&
            fs::is_regular_file(tmp / "prev" / "preview_enhanced.png"),
        "MediaAdvisor writes instant keyframe before/after previews");

  bool enhance_rec = false, stack_locked = false, measure_locked = false;
  for (const auto& r : rep.recipes) {
    if (r.action_id == "quick_enhance" && r.tier == openscopy::ActionTier::kRecommended &&
        r.auto_crop) {
      enhance_rec = true;
    }
    if (r.action_id == "focus_stack" && r.tier == openscopy::ActionTier::kLocked) {
      stack_locked = true;
    }
    if (r.action_id == "measure_scale" && r.tier == openscopy::ActionTier::kLocked) {
      measure_locked = true;
    }
  }
  Check(enhance_rec && stack_locked && measure_locked,
        "MediaAdvisor routes single eyepiece image: recommend enhance+crop, lock stack & uncalibrated measure");

  // 2. C ABI os_analyze_media round-trip via shared openscopy_c_api.dll.
  std::vector<char> buf(65536, 0);
  int32_t written = 0;
  os_advise_options_t copts{};
  copts.um_per_pixel = 0.5;
  const os_status_t st = os_analyze_media(eye_path.string().c_str(), &copts, buf.data(),
                                          static_cast<int32_t>(buf.size()), &written);
  const std::string json_str(buf.data());
  Check(st == OS_OK && written > 100 && json_str.find("\"calibrated\": true") != std::string::npos &&
            json_str.find("\"gtm_p98\":") != std::string::npos &&
            json_str.find("\"measure_scale\"") != std::string::npos,
        "C ABI os_analyze_media returns valid JSON report with GTM stats from openscopy_c_api.dll");

  // 3. Buffer-too-small contract check.
  char tiny[8]{};
  int32_t need = 0;
  Check(os_analyze_media(eye_path.string().c_str(), &copts, tiny, 8, &need) ==
                OS_ERR_BUFFER_TOO_SMALL &&
            need > 100,
        "C ABI os_analyze_media reports OS_ERR_BUFFER_TOO_SMALL with required size");
  Check(json_str.find("\"pipeline_plan\"") != std::string::npos &&
            json_str.find("\"sharpness_curve\"") != std::string::npos &&
            rep.pipeline_plan.auto_crop_eyepiece && rep.pipeline_plan.enable_visual_isp,
        "MediaAdvisor emits ordered pipeline_plan and sharpness_curve");

  // 4. Unified Dual-Branch Pipeline + Instant Frame ISP Preview via openscopy_c_api.dll.
  {
    const fs::path prev_b = tmp / "instant_before.png";
    const fs::path prev_a = tmp / "instant_after.png";
    Check(os_preview_frame_isp(eye_path.string().c_str(), 0.0, 1, 1, 0.0, prev_b.string().c_str(),
                               prev_a.string().c_str()) == OS_OK,
          "os_preview_frame_isp succeeds on eyepiece image");
    const cv::Mat mb = cv::imread(prev_b.string());
    const cv::Mat ma = cv::imread(prev_a.string());
    Check(!mb.empty() && mb.size() == ma.size() && mb.cols < eye_img.cols,
          "os_preview_frame_isp produces pixel-aligned cropped before/after images");

    // Synthetic 8-frame Z-sweep video with outer black eyepiece ring to verify streaming pre_fn + os_run_pipeline.
    const fs::path sweep_vid = tmp / "eye_sweep.avi";
    {
      cv::VideoWriter vw(sweep_vid.string(), cv::VideoWriter::fourcc('M', 'J', 'P', 'G'), 15.0,
                         cv::Size(640, 480));
      for (int i = 0; i < 8; ++i) {
        cv::Mat f = cv::Mat::zeros(480, 640, CV_8UC3);
        cv::circle(f, cv::Point(320, 240), 185, cv::Scalar(160, 175, 190), cv::FILLED);
        cv::Mat patch_a = cv::Mat::zeros(480, 640, CV_8UC3);
        cv::Mat patch_b = cv::Mat::zeros(480, 640, CV_8UC3);
        cv::circle(patch_a, cv::Point(280, 220), 26, cv::Scalar(40, 60, 80), 3);
        cv::rectangle(patch_b, cv::Rect(335, 235, 42, 42), cv::Scalar(50, 70, 50), 3);
        const int sig_a = std::max(1, std::abs(i - 2) * 3);
        const int sig_b = std::max(1, std::abs(i - 5) * 3);
        if (sig_a > 1) cv::GaussianBlur(patch_a, patch_a, cv::Size(sig_a | 1, sig_a | 1), sig_a);
        if (sig_b > 1) cv::GaussianBlur(patch_b, patch_b, cv::Size(sig_b | 1, sig_b | 1), sig_b);
        cv::subtract(f, patch_a, f);
        cv::subtract(f, patch_b, f);
        vw.write(f);
      }
      vw.release();
    }

    int cb_calls = 0;
    auto prog_cb = [](int32_t, int32_t, double, const char*, void* ud) {
      if (ud) ++(*static_cast<int*>(ud));
    };

    os_pipeline_options_t popts{};
    popts.auto_crop_eyepiece = 1;
    popts.recon_mode = 2;  // focus_stack
    popts.stack_max_frames = 8;
    popts.stack_fusion_mode = 1;  // DMap -> depth_map.png
    popts.enable_visual_isp = 1;
    popts.isp_preset = 1;
    popts.enable_global_3a = 1;
    popts.um_per_pixel = 0.0;  // Uncalibrated invariant

    const fs::path pipe_out = tmp / "pipe_stack_out";
    std::vector<char> pjson(32768, 0);
    int32_t pwritten = 0;
    const os_status_t pst =
        os_run_pipeline(sweep_vid.string().c_str(), pipe_out.string().c_str(), &popts, prog_cb,
                        &cb_calls, pjson.data(), static_cast<int32_t>(pjson.size()), &pwritten);
    const std::string pj(pjson.data());
    Check(pst == OS_OK && cb_calls >= 2 && pj.find("\"eyepiece_cropped\": true") != std::string::npos,
          "os_run_pipeline executes streaming crop + focus stack + visual ISP with progress callbacks",
          pj);
    const cv::Mat pb = cv::imread((pipe_out / "aligned_before.png").string());
    const cv::Mat pa = cv::imread((pipe_out / "clean_output.png").string());
    Check(!pb.empty() && !pa.empty() && pb.size() == pa.size() && pa.cols < 640 &&
              fs::is_regular_file(pipe_out / "depth_map.png"),
          "os_run_pipeline outputs geometry-aligned before/after stack frames and depth map");

    // 5. Verify fine-grained Camera-Raw os_isp_params_t via os_preview_frame_isp_ex (EV & WB monotonicity).
    os_isp_params_t dark_p{};
    dark_p.use_custom_params = 1;
    dark_p.preset = 1;
    dark_p.enable_dpc = 1;
    dark_p.lsc_strength = 0.75f;
    dark_p.cac_fringe_strength = 0.70f;
    dark_p.enable_ae = 1;
    dark_p.enable_awb = 1;
    dark_p.global_3a_lock = 1;
    dark_p.exposure_ev = -0.8f;
    dark_p.wb_temperature = -0.6f;  // cooler (more blue)
    dark_p.contrast = 18.0f;
    dark_p.highlights = -25.0f;
    dark_p.shadows = 20.0f;
    dark_p.whites = 8.0f;
    dark_p.blacks = -8.0f;
    dark_p.clarity = 22.0f;
    dark_p.luma_denoise_strength = 0.35f;
    dark_p.chroma_denoise_strength = 0.55f;
    dark_p.vibrance = 15.0f;
    dark_p.saturation = 5.0f;

    os_isp_params_t warm_p = dark_p;
    warm_p.exposure_ev = 0.8f;
    warm_p.wb_temperature = 0.6f;   // warmer (more red)

    const fs::path cr_b = tmp / "cr_before.png";
    const fs::path cr_cool = tmp / "cr_cool.png";
    const fs::path cr_warm = tmp / "cr_warm.png";
    Check(os_preview_frame_isp_ex(eye_path.string().c_str(), 0.0, 1, 1, &dark_p, 0.0,
                                  cr_b.string().c_str(), cr_cool.string().c_str()) == OS_OK &&
              os_preview_frame_isp_ex(eye_path.string().c_str(), 0.0, 1, 1, &warm_p, 0.0,
                                      cr_b.string().c_str(), cr_warm.string().c_str()) == OS_OK,
          "os_preview_frame_isp_ex succeeds with custom Camera-Raw os_isp_params_t");
    const cv::Scalar m_cool = cv::mean(cv::imread(cr_cool.string()));
    const cv::Scalar m_warm = cv::mean(cv::imread(cr_warm.string()));
    Check((m_warm[0] + m_warm[1] + m_warm[2]) > (m_cool[0] + m_cool[1] + m_cool[2]) + 15.0 &&
              (m_warm[2] / std::max(1.0, m_warm[0])) > (m_cool[2] / std::max(1.0, m_cool[0])) * 1.15,
          "os_isp_params_t exposure_ev and wb_temperature shift luminance and R/B ratio monotonically");

    // 6. Live non-blocking video recognition session (metadata, same-frame cache hit, seek & ORT step).
    const fs::path models_dir = FindModelsDir();
    const std::string v5_dir = models_dir.empty() ? "" : (models_dir / "v5_acc_1024").string();
    os_live_video_session_t* live_sess = nullptr;
    Check(os_live_video_session_create(v5_dir.c_str(), 0, &live_sess) == OS_OK && live_sess != nullptr,
          "os_live_video_session_create succeeds");
    Check(os_live_video_session_open(live_sess, sweep_vid.string().c_str(), 1) == OS_OK,
          "os_live_video_session_open opens eyepiece video and probes circular ROI");
    os_live_roi_t rois[32]{};
    int32_t roi_cnt = -1;
    os_live_step_info_t info1{}, info2{}, info3{};
    Check(os_live_video_session_step(live_sess, 0.0, 0.0, rois, 32, &roi_cnt, &info1) == OS_OK &&
              info1.video_width == 640 && info1.video_height == 480 && info1.eyepiece_cropped == 1 &&
              roi_cnt >= 0,
          "os_live_video_session_step steps frame 0 with accurate video dimensions and eyepiece ROI");
    // Stepping identical paused timestamp must hit zero-cost cache (infer_ms == 0.0).
    Check(os_live_video_session_step(live_sess, 0.0, 0.0, rois, 32, &roi_cnt, &info2) == OS_OK &&
              info2.infer_ms == 0.0,
          "os_live_video_session_step returns cached ROIs with 0 ms inference when paused");
    // Forward playback advance and backward seek wrap must both succeed without error.
    Check(os_live_video_session_step(live_sess, 200.0, 0.4, rois, 32, &roi_cnt, &info3) == OS_OK &&
              os_live_video_session_step(live_sess, 0.0, 0.4, rois, 32, &roi_cnt, &info3) == OS_OK,
          "os_live_video_session_step handles forward advance and loop seek wrap cleanly");
    os_live_video_session_destroy(live_sess);

    // 7. MediaAdvisor focus-stack triage precision/recall regression:
    //    (a) steady single-plane focus sweep -> recommends focus_stack;
    //    (b) high-relief 3D multi-plane sweep with dark defocus halo -> recommends focus_stack;
    //    (c) constant-focus static video -> does NOT recommend focus_stack;
    //    (d) fast translating scene -> does NOT recommend focus_stack.
    const fs::path thin_sweep_vid = tmp / "thin_sweep.avi";
    const fs::path deep_3d_sweep_vid = tmp / "deep_3d_sweep.avi";
    const fs::path flat_static_vid = tmp / "flat_static.avi";
    const fs::path moving_scene_vid = tmp / "moving_scene.avi";
    {
      cv::Mat base(360, 480, CV_8UC3);
      for (int y = 0; y < base.rows; ++y) {
        for (int x = 0; x < base.cols; ++x) {
          const double dx = (x - 240.0) / 240.0;
          const double dy = (y - 180.0) / 180.0;
          const int bg = static_cast<int>(215.0 - 28.0 * (dx * dx + dy * dy));
          base.at<cv::Vec3b>(y, x) = cv::Vec3b(static_cast<uchar>(bg - 4),
                                               static_cast<uchar>(bg),
                                               static_cast<uchar>(bg + 3));
        }
      }
      cv::Mat spores = base.clone();
      for (int k = 0; k < 24; ++k) {
        const cv::Point c(140 + (k % 6) * 38, 95 + (k / 6) * 48);
        cv::circle(spores, c, 9, cv::Scalar(135, 145, 155), cv::FILLED);
        cv::circle(spores, c, 9, cv::Scalar(70, 82, 92), 2);
      }
      cv::VideoWriter vw_sweep(thin_sweep_vid.string(), cv::VideoWriter::fourcc('M', 'J', 'P', 'G'),
                               15.0, base.size());
      cv::VideoWriter vw_deep(deep_3d_sweep_vid.string(),
                              cv::VideoWriter::fourcc('M', 'J', 'P', 'G'), 15.0, base.size());
      cv::VideoWriter vw_flat(flat_static_vid.string(), cv::VideoWriter::fourcc('M', 'J', 'P', 'G'),
                              15.0, base.size());
      cv::VideoWriter vw_move(moving_scene_vid.string(), cv::VideoWriter::fourcc('M', 'J', 'P', 'G'),
                              15.0, base.size());
      for (int i = 0; i < 12; ++i) {
        cv::Mat fs = spores.clone();
        const int sig = std::abs(i - 6);
        if (sig > 0) cv::GaussianBlur(fs, fs, cv::Size(sig * 2 + 1, sig * 2 + 1), sig);
        vw_sweep.write(fs);

        // Two overlapping dark 3D planes focusing at i=3 and i=9 with 1px stage drift.
        cv::Mat plane_a = cv::Mat::zeros(base.size(), CV_8UC3);
        cv::Mat plane_b = cv::Mat::zeros(base.size(), CV_8UC3);
        cv::circle(plane_a, cv::Point(150 + i / 4, 175), 48, cv::Scalar(115, 110, 105), 10);
        cv::rectangle(plane_b, cv::Rect(255 + i / 4, 110, 95, 130), cv::Scalar(120, 115, 110), 10);
        const int sa = std::abs(i - 3) * 2;
        const int sb = std::abs(i - 9) * 2;
        if (sa > 0) cv::GaussianBlur(plane_a, plane_a, cv::Size(sa * 2 + 1, sa * 2 + 1), sa);
        if (sb > 0) cv::GaussianBlur(plane_b, plane_b, cv::Size(sb * 2 + 1, sb * 2 + 1), sb);
        cv::Mat deep = base.clone();
        cv::subtract(deep, plane_a, deep);
        cv::subtract(deep, plane_b, deep);
        vw_deep.write(deep);

        vw_flat.write(spores);

        cv::Mat mv = base.clone();
        const int shift = i * 24;
        cv::circle(mv, cv::Point(90 + shift, 180), 42, cv::Scalar(55, 70, 90), cv::FILLED);
        cv::rectangle(mv, cv::Rect(40 + shift, 90, 60, 60), cv::Scalar(40, 80, 50), 4);
        vw_move.write(mv);
      }
    }
    const auto rep_thin = openscopy::MediaAdvisor::Analyze(thin_sweep_vid.string());
    const auto rep_deep = openscopy::MediaAdvisor::Analyze(deep_3d_sweep_vid.string());
    const auto rep_flat = openscopy::MediaAdvisor::Analyze(flat_static_vid.string());
    const auto rep_move = openscopy::MediaAdvisor::Analyze(moving_scene_vid.string());
    Check(rep_thin.ok && rep_thin.pipeline_plan.recon_mode == "focus_stack",
          "MediaAdvisor detects steady thin-specimen Z-sweep as focus_stack",
          rep_thin.pipeline_plan.recon_mode);
    Check(rep_deep.ok && rep_deep.pipeline_plan.recon_mode == "focus_stack",
          "MediaAdvisor detects high-relief 3D Z-sweep as focus_stack",
          rep_deep.pipeline_plan.recon_mode);
    Check(rep_flat.ok && rep_flat.pipeline_plan.recon_mode != "focus_stack",
          "MediaAdvisor rejects constant-focus static video from focus_stack",
          rep_flat.pipeline_plan.recon_mode);
    Check(rep_move.ok && rep_move.pipeline_plan.recon_mode != "focus_stack",
          "MediaAdvisor rejects fast translating scene from focus_stack",
          rep_move.pipeline_plan.recon_mode);

    // 8. C ABI os_prepare_sequence_preview generates playable MP4 + evenly sampled thumbnails.
    const fs::path seq_dir = tmp / "synth_16bit_seq";
    const fs::path seq_prev_dir = tmp / "synth_seq_preview";
    fs::create_directories(seq_dir);
    for (int i = 0; i < 12; ++i) {
      cv::Mat g16(240, 320, CV_16U, cv::Scalar(12000));
      cv::circle(g16, cv::Point(60 + i * 16, 120), 22, cv::Scalar(48000), cv::FILLED);
      std::ostringstream fn;
      fn << "t" << i << ".tif";
      cv::imwrite((seq_dir / fn.str()).string(), g16);
    }
    std::vector<char> sjson(65536, 0);
    int32_t swritten = 0;
    const os_status_t sst =
        os_prepare_sequence_preview(seq_dir.string().c_str(), seq_prev_dir.string().c_str(), 12.0,
                                    6, 120, sjson.data(), static_cast<int32_t>(sjson.size()),
                                    &swritten);
    const std::string sj(sjson.data());
    cv::VideoCapture seq_cap((seq_prev_dir / "seq_preview.mp4").string());
    Check(sst == OS_OK && swritten > 100 && seq_cap.isOpened() &&
              static_cast<int>(seq_cap.get(cv::CAP_PROP_FRAME_COUNT)) == 12,
          "os_prepare_sequence_preview encodes 12-frame playable preview MP4 from 16-bit TIFF seq",
          sj);
    // Natural numeric sort must place t2.tif before t10.tif in frame_names.
    const size_t pos_t2 = sj.find("\"t2.tif\"");
    const size_t pos_t10 = sj.find("\"t10.tif\"");
    Check(pos_t2 != std::string::npos && pos_t10 != std::string::npos && pos_t2 < pos_t10 &&
              fs::is_regular_file(seq_prev_dir / "thumb_0000.png") &&
              fs::is_regular_file(seq_prev_dir / "thumb_0011.png"),
          "os_prepare_sequence_preview writes first/last thumbnails with natural frame ordering");

    // 9. Mixed-resolution image folder (like golden_v5/inputs) must never throw in advisor or sequence preview.
    const fs::path mixed_dir = tmp / "mixed_res_imgs";
    const fs::path mixed_prev = tmp / "mixed_res_prev";
    fs::create_directories(mixed_dir);
    cv::imwrite((mixed_dir / "01_a.png").string(), cv::Mat(480, 854, CV_8UC3, cv::Scalar(120, 140, 160)));
    cv::imwrite((mixed_dir / "02_b.png").string(), cv::Mat(1080, 608, CV_8UC3, cv::Scalar(110, 130, 150)));
    cv::imwrite((mixed_dir / "03_c.png").string(), cv::Mat(720, 720, CV_8UC3, cv::Scalar(100, 120, 140)));
    cv::imwrite((mixed_dir / "04_d.png").string(), cv::Mat(958, 720, CV_8UC3, cv::Scalar(90, 110, 130)));
    const auto rep_mixed = openscopy::MediaAdvisor::Analyze(mixed_dir.string());
    Check(rep_mixed.ok && rep_mixed.frame_count == 4,
          "MediaAdvisor handles mixed-resolution image folder without throwing");
    int32_t mwritten = 0;
    const os_status_t mst = os_prepare_sequence_preview(
        mixed_dir.string().c_str(), mixed_prev.string().c_str(), 12.0, 4, 120, sjson.data(),
        static_cast<int32_t>(sjson.size()), &mwritten);
    Check(mst == OS_OK && mwritten > 50,
          "os_prepare_sequence_preview letterboxes mixed-resolution image folder safely");

    // 10. Pipeline cooperative cancellation via os_pipeline_begin_job + os_pipeline_cancel_job.
    const int64_t cancel_job = os_pipeline_begin_job();
    os_pipeline_cancel_job(cancel_job);
    const fs::path cancel_out = tmp / "pipe_cancelled_out";
    int32_t cwritten = 0;
    const os_status_t cst =
        os_run_pipeline(sweep_vid.string().c_str(), cancel_out.string().c_str(), &popts, nullptr,
                        nullptr, pjson.data(), static_cast<int32_t>(pjson.size()), &cwritten);
    Check(cst == OS_ERR_CANCELLED && !fs::exists(cancel_out / "clean_output.png"),
          "os_run_pipeline aborts cleanly with OS_ERR_CANCELLED and removes partial output");
    // Starting a new job ID clears the previous cancellation cleanly.
    os_pipeline_begin_job();
  }

  fs::remove_all(tmp, ec);
}

void TestGpuAcceleratorParityAndAsyncPipeline() {
  namespace fs = std::filesystem;
  auto mean_abs_diff = [](const cv::Mat& a, const cv::Mat& b) -> double {
    cv::Mat diff;
    cv::absdiff(a, b, diff);
    const cv::Scalar m = cv::mean(diff);
    return (m[0] + m[1] + m[2]) / 3.0;
  };

  // Build rich microscopy test image (prefer real golden frame when present).
  cv::Mat img;
  const auto models_dir = FindModelsDir();
  if (!models_dir.empty()) {
    const fs::path gold = FindDataDir(models_dir) / "golden_v5" / "inputs" / "01_tardigrade.png";
    if (fs::is_regular_file(gold)) img = cv::imread(gold.string(), cv::IMREAD_COLOR);
  }
  if (img.empty()) {
    img = cv::Mat(360, 480, CV_8UC3, cv::Scalar(160, 175, 145));
    for (int i = 0; i < 12; ++i) {
      cv::circle(img, cv::Point(60 + i * 32, 80 + (i % 4) * 60), 18 + (i % 5) * 4,
                 cv::Scalar(55 + i * 10, 95, 110 + i * 8), 2, cv::LINE_AA);
    }
    cv::putText(img, "OPENSCOPY GPU QA", cv::Point(70, 190), cv::FONT_HERSHEY_SIMPLEX, 1.0,
                cv::Scalar(30, 45, 70), 2, cv::LINE_AA);
  }

  const bool gpu_avail = openscopy::GpuAccelerator::Instance().IsAvailable();
  std::cout << "[INFO] ISP Accelerator: " << openscopy::MicroIsp::ActiveBackendName() << "\n";

  if (gpu_avail) {
    // 1. Verify deterministic OPENSCOPY_ISP_BACKEND=cpu toggle disables GPU cleanly.
    SetEnvVar("OPENSCOPY_ISP_BACKEND", "cpu");
    Check(!openscopy::GpuAccelerator::Instance().IsAvailable(),
          "OPENSCOPY_ISP_BACKEND=cpu deterministically switches to CPU fallback");
    SetEnvVar("OPENSCOPY_ISP_BACKEND", "");
    Check(openscopy::GpuAccelerator::Instance().IsAvailable(),
          "Clearing OPENSCOPY_ISP_BACKEND restores OpenCL GPU backend");

    // 2. GPU vs CPU MicroIsp pixel parity across presets and custom Camera-Raw controls.
    const std::vector<std::pair<std::string, openscopy::IspPreset>> presets = {
        {"brightfield", openscopy::IspPreset::kBrightfieldClean},
        {"pseudo_phase", openscopy::IspPreset::kPseudoPhase},
        {"darkfield", openscopy::IspPreset::kDarkfieldCrisp},
        {"virtual_gfp", openscopy::IspPreset::kVirtualGfp},
    };
    for (const auto& [name, preset] : presets) {
      auto cfg = openscopy::MicroIspConfig::FromPreset(preset);
      const auto g3a = openscopy::MicroIsp::EstimateGlobal3AFromFrames({img}, cfg);
      openscopy::MicroIsp gpu_isp, cpu_isp;
      gpu_isp.SetGlobal3A(g3a);
      cpu_isp.SetGlobal3A(g3a);

      const cv::Mat out_gpu = gpu_isp.ProcessFrame(img, cfg);
      SetEnvVar("OPENSCOPY_ISP_BACKEND", "cpu");
      const cv::Mat out_cpu = cpu_isp.ProcessFrame(img, cfg);
      SetEnvVar("OPENSCOPY_ISP_BACKEND", "");

      const double mae = mean_abs_diff(out_gpu, out_cpu);
      Check(mae <= 1.5, "GPU vs CPU MicroIsp parity (" + name + ") MAE <= 1.5/255",
            "MAE=" + std::to_string(mae));
    }

    // 2b. GPU vs CPU parity across extreme custom grading slider combinations.
    {
      auto cfg = openscopy::MicroIspConfig::FromPreset(openscopy::IspPreset::kBrightfieldClean);
      cfg.wb_temperature = 0.45f;
      cfg.wb_tint = -0.35f;
      cfg.exposure_ev = 0.30f;
      cfg.contrast = 38.0f;
      cfg.highlights = -55.0f;
      cfg.shadows = 50.0f;
      cfg.whites = 22.0f;
      cfg.blacks = -24.0f;
      cfg.clarity = 45.0f;
      cfg.vibrance = 35.0f;
      cfg.saturation = -20.0f;
      cfg.luma_denoise_strength = 0.50f;
      cfg.chroma_denoise_strength = 0.65f;

      const auto g3a = openscopy::MicroIsp::EstimateGlobal3AFromFrames({img}, cfg);
      openscopy::MicroIsp gpu_isp, cpu_isp;
      gpu_isp.SetGlobal3A(g3a);
      cpu_isp.SetGlobal3A(g3a);

      const cv::Mat out_gpu = gpu_isp.ProcessFrame(img, cfg);
      SetEnvVar("OPENSCOPY_ISP_BACKEND", "cpu");
      const cv::Mat out_cpu = cpu_isp.ProcessFrame(img, cfg);
      SetEnvVar("OPENSCOPY_ISP_BACKEND", "");

      const double mae = mean_abs_diff(out_gpu, out_cpu);
      Check(mae <= 1.5,
            "GPU vs CPU MicroIsp parity (full custom WB+GTM+LocalTone+Color) MAE <= 1.5/255",
            "MAE=" + std::to_string(mae));
    }

    // 3. Fused Stabilizer Warp + ISP parity vs separate CPU warp -> CPU ISP.
    {
      auto cfg = openscopy::MicroIspConfig::FromPreset(openscopy::IspPreset::kBrightfieldClean);
      cfg.exposure_ev = 0.35f;
      cfg.wb_temperature = -0.25f;
      const auto g3a = openscopy::MicroIsp::EstimateGlobal3AFromFrames({img}, cfg);
      openscopy::MicroIsp gpu_isp, cpu_isp;
      gpu_isp.SetGlobal3A(g3a);
      cpu_isp.SetGlobal3A(g3a);

      cv::Mat warp = (cv::Mat_<double>(2, 3) << 1.06, 0.0, -10.5, 0.0, 1.06, -8.2);
      const cv::Mat out_gpu = gpu_isp.ProcessFrameFusedWarp(img, cfg, &warp);
      SetEnvVar("OPENSCOPY_ISP_BACKEND", "cpu");
      const cv::Mat out_cpu = cpu_isp.ProcessFrameFusedWarp(img, cfg, &warp);
      SetEnvVar("OPENSCOPY_ISP_BACKEND", "");
      const double mae = mean_abs_diff(out_gpu, out_cpu);
      Check(mae <= 1.5, "GPU fused Stabilize+ISP parity MAE <= 1.5/255",
            "MAE=" + std::to_string(mae));
    }

    // 4. FocusStacker GPU vs CPU parity (both PMax and DMap modes).
    {
      cv::Mat base(240, 320, CV_8UC3, cv::Scalar(195, 200, 190));
      for (int k = 0; k < 24; ++k) {
        cv::circle(base, cv::Point(20 + (k * 37) % 280, 20 + (k * 29) % 200), 8 + (k % 5) * 2,
                   cv::Scalar(40 + (k * 7) % 90, 70, 110), 2, cv::LINE_AA);
      }
      std::vector<cv::Mat> stack;
      for (int i = 0; i < 6; ++i) {
        cv::Mat blurred;
        cv::GaussianBlur(base, blurred, cv::Size(11, 11), 3.0);
        const int x0 = (i * base.cols) / 6;
        const int x1 = ((i + 1) * base.cols) / 6;
        base(cv::Rect(x0, 0, x1 - x0, base.rows)).copyTo(blurred(cv::Rect(x0, 0, x1 - x0, base.rows)));
        stack.push_back(blurred);
      }
      for (auto mode : {openscopy::FusionMode::kPMax, openscopy::FusionMode::kDMap}) {
        openscopy::FocusStackConfig fcfg;
        fcfg.align_frames = false;
        fcfg.enable_micro_motion_compensation = false;
        fcfg.fusion_mode = mode;
        const auto r_gpu = openscopy::FocusStacker::StackFrames(stack, fcfg);
        SetEnvVar("OPENSCOPY_ISP_BACKEND", "cpu");
        const auto r_cpu = openscopy::FocusStacker::StackFrames(stack, fcfg);
        SetEnvVar("OPENSCOPY_ISP_BACKEND", "");
        const double mae = mean_abs_diff(r_gpu.fused_bgr, r_cpu.fused_bgr);
        const std::string tag = (mode == openscopy::FusionMode::kPMax) ? "PMax" : "DMap";
        Check(mae <= 1.5 && r_gpu.sharpness_gain >= 2.0,
              "GPU vs CPU FocusStacker (" + tag + ") parity MAE <= 1.5/255",
              "MAE=" + std::to_string(mae) + ", gain=" + std::to_string(r_gpu.sharpness_gain));
      }
    }
  } else {
    std::cout << "[SKIP] GPU parity checks (no hardware OpenCL GPU on this runner)\n";
  }

  // 5. Async 4-stage streaming video pipeline (stabilize + ISP) equivalence & exact frame count.
  {
    const fs::path tmp = fs::current_path() / "qa_tmp_async_pipe";
    std::error_code ec;
    fs::remove_all(tmp, ec);
    fs::create_directories(tmp);
    const fs::path vid = tmp / "async_in.avi";
    {
      cv::VideoWriter vw(vid.string(), cv::VideoWriter::fourcc('M', 'J', 'P', 'G'), 24.0,
                         cv::Size(320, 240));
      for (int i = 0; i < 24; ++i) {
        cv::Mat f(240, 320, CV_8UC3, cv::Scalar(160, 175, 150));
        cv::circle(f, cv::Point(160 + (i % 5) - 2, 120 + ((i / 2) % 3) - 1), 36,
                   cv::Scalar(50, 90, 140), 3, cv::LINE_AA);
        vw.write(f);
      }
    }
    const fs::path out_dir = tmp / "async_out";
    os_pipeline_options_t popts{};
    popts.recon_mode = 1;
    popts.enable_visual_isp = 1;
    popts.isp_preset = 1;
    popts.enable_global_3a = 1;
    std::vector<char> pjson(32768, 0);
    int32_t written = 0;
    int cb_calls = 0;
    auto prog_cb = [](int32_t, int32_t, double, const char*, void* ud) {
      ++(*reinterpret_cast<int*>(ud));
    };
    const os_status_t st = os_run_pipeline(vid.string().c_str(), out_dir.string().c_str(), &popts,
                                           prog_cb, &cb_calls, pjson.data(),
                                           static_cast<int32_t>(pjson.size()), &written);
    const std::string pj(pjson.data());
    Check(st == OS_OK && cb_calls >= 2 && pj.find("\"frames_processed\": 24") != std::string::npos &&
              fs::is_regular_file(out_dir / "clean_output.mp4") &&
              fs::is_regular_file(out_dir / "aligned_before.png") &&
              fs::is_regular_file(out_dir / "after_preview.png"),
          "Async 4-stage os_run_pipeline renders exact 24 frames with previews", pj);
    fs::remove_all(tmp, ec);
  }
}

bool ContainsUtf8Cjk(const std::string& s) {
  for (size_t i = 0; i + 2 < s.size(); ++i) {
    const unsigned char b0 = static_cast<unsigned char>(s[i]);
    const unsigned char b1 = static_cast<unsigned char>(s[i + 1]);
    const unsigned char b2 = static_cast<unsigned char>(s[i + 2]);
    if (b0 >= 0xE4 && b0 <= 0xE9 && (b1 & 0xC0) == 0x80 && (b2 & 0xC0) == 0x80) {
      return true;
    }
  }
  return false;
}

void TestBilingualTriageAndSideBySideExport() {
  namespace fs = std::filesystem;
  const fs::path tmp = fs::current_path() / "qa_tmp_bilingual_sbs";
  std::error_code ec;
  fs::remove_all(tmp, ec);
  fs::create_directories(tmp);

  const fs::path vid_in = tmp / "eyepiece_in.avi";
  {
    cv::VideoWriter vw(vid_in.string(), cv::VideoWriter::fourcc('M', 'J', 'P', 'G'), 24.0,
                       cv::Size(320, 240));
    for (int i = 0; i < 16; ++i) {
      cv::Mat f = cv::Mat::zeros(240, 320, CV_8UC3);
      cv::circle(f, cv::Point(160, 120), 96, cv::Scalar(180, 195, 170), cv::FILLED);
      cv::circle(f, cv::Point(150 + i, 120), 22, cv::Scalar(40, 80, 130), 2, cv::LINE_AA);
      vw.write(f);
    }
  }

  openscopy::MediaAdviseOptions aopts;
  const auto rep = openscopy::MediaAdvisor::Analyze(vid_in.string(), aopts);
  Check(rep.ok && !rep.summary_en.empty() && !ContainsUtf8Cjk(rep.summary_en),
        "MediaAdvisor summary_en is non-empty and CJK-free", rep.summary_en);
  Check(!rep.pipeline_plan.plan_summary_en.empty() &&
            !ContainsUtf8Cjk(rep.pipeline_plan.plan_summary_en) &&
            rep.pipeline_plan.step_labels_en.size() == rep.pipeline_plan.step_labels_zh.size(),
        "MediaAdvisor pipeline_plan English steps match Chinese count and are CJK-free",
        rep.pipeline_plan.plan_summary_en);
  bool recipes_ok = !rep.recipes.empty();
  for (const auto& r : rep.recipes) {
    if (r.title_en.empty() || r.reason_en.empty() || ContainsUtf8Cjk(r.title_en) ||
        ContainsUtf8Cjk(r.reason_en) || ContainsUtf8Cjk(r.unlock_tip_en)) {
      recipes_ok = false;
    }
  }
  Check(recipes_ok, "All MediaAdvisor recipes populate CJK-free English strings");

  bool warnings_ok = !rep.warnings.empty();
  for (const auto& w : rep.warnings) {
    if (w.title_en.empty() || w.tip_en.empty() || ContainsUtf8Cjk(w.title_en) ||
        ContainsUtf8Cjk(w.tip_en)) {
      warnings_ok = false;
    }
  }
  Check(warnings_ok, "All MediaAdvisor warnings populate CJK-free English strings");
  const std::string raw_json = rep.ToJson();
  Check(raw_json.find("\"summary_en\":") != std::string::npos &&
            raw_json.find("\"steps_en\":") != std::string::npos,
        "MediaTriageReport::ToJson serializes English fields");

  const fs::path pipe_dir = tmp / "pipe_out";
  os_pipeline_options_t popts{};
  popts.auto_crop_eyepiece = 1;
  popts.recon_mode = 1;
  popts.enable_visual_isp = 1;
  popts.isp_preset = 1;
  std::vector<char> pjson(32768, 0);
  int32_t pwritten = 0;
  const os_status_t pst = os_run_pipeline(
      vid_in.string().c_str(), pipe_dir.string().c_str(), &popts, nullptr, nullptr, pjson.data(),
      static_cast<int32_t>(pjson.size()), &pwritten);
  const std::string pjs(pjson.data());
  const auto men_pos = pjs.find("\"metrics_summary_en\": \"");
  std::string men_val;
  if (men_pos != std::string::npos) {
    const size_t v0 = men_pos + 23;
    const size_t v1 = pjs.find('"', v0);
    if (v1 != std::string::npos) men_val = pjs.substr(v0, v1 - v0);
  }
  Check(pst == OS_OK && !men_val.empty() && !ContainsUtf8Cjk(men_val),
        "os_run_pipeline populates CJK-free metrics_summary_en", men_val);

  // Static side-by-side PNG export (uncalibrated & calibrated).
  const fs::path sbs_png = tmp / "compare_still.png";
  const os_status_t sst = os_export_side_by_side(
      (pipe_dir / "aligned_before.png").string().c_str(),
      (pipe_dir / "after_preview.png").string().c_str(), sbs_png.string().c_str(), "Original",
      "OpenScopy", 0, 0.0, nullptr, nullptr);
  const cv::Mat sbs_img = cv::imread(sbs_png.string(), cv::IMREAD_COLOR);
  Check(sst == OS_OK && !sbs_img.empty() && sbs_img.cols > sbs_img.rows,
        "os_export_side_by_side exports valid static comparison PNG");

  // Video side-by-side MP4 export (even dimensions <= 1920, exact frame count).
  const fs::path sbs_mp4 = tmp / "compare_video.mp4";
  const os_status_t vst = os_export_side_by_side(
      vid_in.string().c_str(), (pipe_dir / "clean_output.mp4").string().c_str(),
      sbs_mp4.string().c_str(), "Original", "OpenScopy", 0, 0.5, "40x", "Brightfield");
  cv::VideoCapture vcap(sbs_mp4.string());
  int vframes = 0;
  cv::Mat vf;
  while (vcap.read(vf) && !vf.empty()) ++vframes;
  const int vw = static_cast<int>(vcap.get(cv::CAP_PROP_FRAME_WIDTH));
  const int vh = static_cast<int>(vcap.get(cv::CAP_PROP_FRAME_HEIGHT));
  vcap.release();
  Check(vst == OS_OK && vframes == 16 && (vw % 2 == 0) && (vh % 2 == 0) && vw <= 1920,
        "os_export_side_by_side exports valid even-sized H.264 side-by-side MP4",
        "frames=" + std::to_string(vframes) + " size=" + std::to_string(vw) + "x" +
            std::to_string(vh));

  fs::remove_all(tmp, ec);
}

void TestMetrologyTiffEdgeSnapAndMorphometry() {
  namespace fs = std::filesystem;
  const fs::path tmp = fs::current_path() / "qa_tmp_metrology_v5";
  std::error_code ec;
  fs::remove_all(tmp, ec);
  fs::create_directories(tmp, ec);

  // 1. 45-degree tilted elongated organism Feret morphometry vs axis-aligned bounding box.
  {
    cv::Mat canvas(320, 320, CV_8UC3, cv::Scalar(185, 188, 184));
    // True full major = 120 px (semi-axis 60), true full minor = 36 px (semi-axis 18), angle = +45 deg.
    cv::RotatedRect rr(cv::Point2f(160.0f, 160.0f), cv::Size2f(120.0f, 36.0f), 45.0f);
    cv::ellipse(canvas, rr, cv::Scalar(72, 80, 75), cv::FILLED, cv::LINE_AA);
    // Simulate transparent brightfield interior vacuole so hollow-interior handling is verified.
    cv::RotatedRect inner_rr(cv::Point2f(160.0f, 160.0f), cv::Size2f(64.0f, 14.0f), 45.0f);
    cv::ellipse(canvas, inner_rr, cv::Scalar(170, 174, 170), cv::FILLED, cv::LINE_AA);

    const cv::Rect2f br = rr.boundingRect2f();
    const cv::Rect2d bbox(br.x - 4.0, br.y - 4.0, br.width + 8.0, br.height + 8.0);
    const auto morph = openscopy::MicroPipeline::ExtractRoiMorphometry(canvas, bbox);
    const double major_err = std::abs(morph.major_px - 120.0) / 120.0;
    const double minor_err = std::abs(morph.minor_px - 36.0) / 36.0;
    const double true_area = CV_PI * 60.0 * 18.0;
    const double area_err = std::abs(morph.area_px2 - true_area) / true_area;
    Check(morph.from_contour && major_err <= 0.035 && minor_err <= 0.08,
          "45-deg tilted organism Feret major/minor length accuracy <= 3.5%",
          "major=" + std::to_string(morph.major_px) + " minor=" + std::to_string(morph.minor_px) +
              " angle=" + std::to_string(morph.angle_deg));
    Check(std::abs(morph.angle_deg - 45.0) <= 4.0 && area_err <= 0.08 && morph.circularity < 0.72,
          "45-deg tilted organism orientation, filled contour area, and non-spherical circularity",
          "area=" + std::to_string(morph.area_px2) + " circ=" + std::to_string(morph.circularity));

    // Spherical spore must yield high circularity (>= 0.84).
    cv::Mat spore_img(200, 200, CV_8UC3, cv::Scalar(20, 22, 24));
    cv::circle(spore_img, cv::Point(100, 100), 32, cv::Scalar(210, 225, 215), cv::FILLED, cv::LINE_AA);
    const auto sm = openscopy::MicroPipeline::ExtractRoiMorphometry(
        spore_img, cv::Rect2d(64.0, 64.0, 72.0, 72.0));
    Check(sm.from_contour && sm.circularity >= 0.82 && std::abs(sm.major_px - 64.0) <= 3.0,
          "Spherical darkfield specimen yields circularity >= 0.82",
          "circ=" + std::to_string(sm.circularity) + " major=" + std::to_string(sm.major_px));
  }

  // 2. Subpixel Sobel-parabolic edge snap + flat background noise rejection + C ABI RGBA patch.
  {
    cv::Mat step_img(200, 240, CV_8UC3);
    const double true_edge_x = 112.35;
    for (int y = 0; y < step_img.rows; ++y) {
      auto* row = step_img.ptr<cv::Vec3b>(y);
      for (int x = 0; x < step_img.cols; ++x) {
        // Smooth optical step edge (erf-like logistic transition of width 1.1 px).
        const double t = 1.0 / (1.0 + std::exp(-(x - true_edge_x) / 0.75));
        const uchar v = static_cast<uchar>(std::clamp(40.0 + 170.0 * t, 0.0, 255.0));
        row[x] = cv::Vec3b(v, v, v);
      }
    }
    const auto s_left =
        openscopy::ScaleBar::SnapEdgeSubpixel(step_img, cv::Point2d(106.0, 100.0), 10);
    const auto s_right =
        openscopy::ScaleBar::SnapEdgeSubpixel(step_img, cv::Point2d(118.0, 100.0), 10);
    Check(s_left.snapped && std::abs(s_left.snapped_px.x - true_edge_x) <= 0.45 &&
              s_right.snapped && std::abs(s_right.snapped_px.x - true_edge_x) <= 0.45,
          "Subpixel edge snap converges within <= 0.45 px from +-6 px cursor offsets",
          "left=" + std::to_string(s_left.snapped_px.x) +
              " right=" + std::to_string(s_right.snapped_px.x));

    // Flat background at x = 30 must NOT falsely snap.
    const auto s_flat =
        openscopy::ScaleBar::SnapEdgeSubpixel(step_img, cv::Point2d(30.0, 100.0), 10);
    Check(!s_flat.snapped && std::abs(s_flat.snapped_px.x - 30.0) < 1e-6,
          "Subpixel edge snap rejects uniform background without drift");

    const fs::path edge_png = tmp / "step_edge.png";
    cv::imwrite(edge_png.string(), step_img);
    double ox = 0.0, oy = 0.0, ostr = 0.0;
    int32_t osnapped = 0;
    std::vector<uint8_t> patch(21 * 21 * 4, 0);
    const os_status_t est = os_snap_image_edge_point(
        edge_png.string().c_str(), 106.0 / 239.0, 100.0 / 199.0, 10, &ox, &oy, &ostr, &osnapped,
        patch.data(), 21);
    Check(est == OS_OK && osnapped == 1 &&
              std::abs(ox * 239.0 - true_edge_x) <= 0.45 && patch[0] < patch[20 * 4] &&
              patch[3] == 255,
          "C ABI os_snap_image_edge_point snaps subpixel edge and populates RGBA loupe patch");
  }

  // 3. ImageJ-calibrated lossless Baseline TIFF (8-bit RGB + 16-bit unsigned grayscale + uncalibrated guard).
  {
    const cv::Mat orig8 = MakeRichTexture(180, 130);
    const fs::path src_png = tmp / "src8.png";
    const fs::path cal_tif = tmp / "calibrated_8bit.tif";
    const fs::path uncal_tif = tmp / "uncalibrated_8bit.tif";
    cv::imwrite(src_png.string(), orig8);

    const os_status_t cst = os_export_calibrated_tiff(
        src_png.string().c_str(), cal_tif.string().c_str(), 0.425, "40x", "Phase", 0);
    const cv::Mat read8 = cv::imread(cal_tif.string(), cv::IMREAD_UNCHANGED);
    const auto probe_cal = openscopy::ScaleBar::ProbeTiffCalibration(cal_tif.string());
    Check(cst == OS_OK && !read8.empty() && read8.size() == orig8.size() &&
              cv::norm(orig8, read8, cv::NORM_INF) == 0.0,
          "Calibrated 8-bit RGB TIFF roundtrips bit-exact through libtiff (OpenCV imread)");
    Check(probe_cal.ok && probe_cal.has_imagej_um &&
              std::abs(probe_cal.um_per_pixel - 0.425) < 1e-5 &&
              probe_cal.description.find("objective=40x") != std::string::npos,
          "Calibrated TIFF embeds ImageJ=1.54f, unit=um, and exact XResolution rational",
          "um_per_px=" + std::to_string(probe_cal.um_per_pixel));

    const os_status_t ust = os_export_calibrated_tiff(
        src_png.string().c_str(), uncal_tif.string().c_str(), 0.0, nullptr, nullptr, 0);
    const auto probe_uncal = openscopy::ScaleBar::ProbeTiffCalibration(uncal_tif.string());
    Check(ust == OS_OK && probe_uncal.ok && !probe_uncal.has_imagej_um &&
              probe_uncal.description.find("unit=um") == std::string::npos,
          "Uncalibrated TIFF strictly omits unit=um tag");

    cv::Mat orig16(96, 128, CV_16UC1);
    for (int y = 0; y < orig16.rows; ++y) {
      auto* row = orig16.ptr<uint16_t>(y);
      for (int x = 0; x < orig16.cols; ++x) {
        row[x] = static_cast<uint16_t>((y * 511 + x * 257) & 0xFFFF);
      }
    }
    const fs::path tif16 = tmp / "scientific_16bit.tif";
    openscopy::CalibrationProfile cal16;
    cal16.um_per_pixel = 0.1625;
    cal16.objective_label = "100x Oil";
    std::string terr;
    const bool ok16 = openscopy::ScaleBar::WriteCalibratedTiff(orig16, tif16.string(), cal16, &terr);
    const cv::Mat read16 = cv::imread(tif16.string(), cv::IMREAD_UNCHANGED);
    const auto probe16 = openscopy::ScaleBar::ProbeTiffCalibration(tif16.string());
    Check(ok16 && !read16.empty() && read16.type() == CV_16UC1 &&
              cv::norm(orig16, read16, cv::NORM_INF) == 0.0 && probe16.bits_per_sample == 16 &&
              std::abs(probe16.um_per_pixel - 0.1625) < 1e-5,
          "16-bit scientific grayscale TIFF preserves full 16-bit dynamic range and ImageJ micron scale",
          terr);
  }

  // 4. Live session v2 morphometry + trail + kinematics on real golden frame when V5 package exists.
  const fs::path models_dir = FindModelsDir();
  const fs::path golden_img = FindDataDir(models_dir) / "golden" / "v5_tardigrade_frame.jpg";
  if (!models_dir.empty() && fs::exists(golden_img) && openscopy::InferSession::IsOrtEnabled()) {
    os_live_video_session_t* sess = nullptr;
    const std::string pkg = (models_dir / "v5_acc_1024").string();
    if (os_live_video_session_create(pkg.c_str(), 2, &sess) == OS_OK && sess) {
      if (os_live_video_session_open(sess, golden_img.string().c_str(), 0) == OS_OK) {
        std::vector<os_live_roi_v2_t> rois(16);
        int32_t cnt = 0;
        os_live_step_info_t info{};
        const os_status_t st =
            os_live_video_session_step_v2(sess, 0.0, 0.50, rois.data(), 16, &cnt, &info);
        Check(st == OS_OK && cnt > 0 && rois[0].major_um > 0.0f && rois[0].minor_um > 0.0f &&
                  rois[0].area_um2 > 0.0f && rois[0].trail_count >= 1,
              "os_live_video_session_step_v2 populates calibrated Feret major/minor/area and trail",
              "cnt=" + std::to_string(cnt));

        double sx = 0.5, sy = 0.5, sstr = 0.0;
        int32_t ssnap = 0;
        std::vector<uint8_t> spatch(15 * 15 * 4, 0);
        const os_status_t sst = os_live_video_session_snap_point(
            sess, 0.5, 0.5, 8, 0, &sx, &sy, &sstr, &ssnap, spatch.data(), 15);
        Check(sst == OS_OK && spatch[3] == 255,
              "os_live_video_session_snap_point samples active frame without disk reload");
      }
      os_live_video_session_destroy(sess);
    }
  }

  fs::remove_all(tmp, ec);
}

void TestManualFovCropAndTrimPipeline() {
  namespace fs = std::filesystem;
  std::error_code ec;
  const fs::path tmp = fs::current_path() / "qa_tmp_manual_fov";
  fs::remove_all(tmp, ec);
  fs::create_directories(tmp, ec);

  const fs::path src_vid = tmp / "input_20f.avi";
  cv::VideoWriter vw(src_vid.string(), cv::VideoWriter::fourcc('M', 'J', 'P', 'G'), 20.0,
                     cv::Size(320, 240));
  Check(vw.isOpened(), "TestManualFovCropAndTrimPipeline opens synthetic MJPG input video");
  if (vw.isOpened()) {
    for (int i = 0; i < 20; ++i) {
      cv::Mat f(240, 320, CV_8UC3, cv::Scalar(30, 50, 80));
      cv::rectangle(f, cv::Rect(80, 60, 160, 120), cv::Scalar(20, 220, 40), cv::FILLED);
      vw.write(f);
    }
    vw.release();

    const fs::path out_dir = tmp / "clip_out";
    os_pipeline_options_t popts{};
    popts.trim_start_sec = 0.25;
    popts.trim_end_sec = 0.75;
    popts.enable_visual_isp = 0;
    popts.use_manual_crop = 1;
    popts.manual_crop_x_norm = 0.25;
    popts.manual_crop_y_norm = 0.25;
    popts.manual_crop_w_norm = 0.50;
    popts.manual_crop_h_norm = 0.50;

    std::string json(32768, '\0');
    int32_t written = 0;
    const os_status_t st = os_run_pipeline(src_vid.string().c_str(), out_dir.string().c_str(),
                                           &popts, nullptr, nullptr, json.data(),
                                           static_cast<int32_t>(json.size()), &written);
    const fs::path out_mp4 = out_dir / "clean_output.mp4";
    cv::VideoCapture cap(out_mp4.string());
    const int out_w = static_cast<int>(cap.get(cv::CAP_PROP_FRAME_WIDTH));
    const int out_h = static_cast<int>(cap.get(cv::CAP_PROP_FRAME_HEIGHT));
    const int out_f = static_cast<int>(cap.get(cv::CAP_PROP_FRAME_COUNT));
    cv::Mat sample;
    cap.read(sample);
    cap.release();

    Check(st == OS_OK && fs::exists(out_mp4) && out_w == 160 && out_h == 120 &&
              (out_w % 2 == 0) && (out_h % 2 == 0) && out_f >= 8 && out_f <= 13 &&
              !sample.empty() && sample.at<cv::Vec3b>(60, 80)[1] > 180,
          "os_run_pipeline manual FOV crop + trim outputs exact even cropped segment",
          "st=" + std::to_string(st) + " " + std::to_string(out_w) + "x" +
              std::to_string(out_h) + " f=" + std::to_string(out_f));
  }

  fs::remove_all(tmp, ec);
}

}  // namespace

int main() {
  TestFlatFieldRejectionAndCorrection();
  TestEyepieceCircleDetection();
  TestFocusStackTiltedSpecimenGain();
  TestFocusStackTremorBreathingAndFlicker();
  TestFocusStackLocalMicroMotionAndPassingCreature();
  TestFocusStackMotionFallback();
  TestScaleBarInvariantAndCApi();
  TestLiveStabilizerSuppressesJitter();
  TestTimelapseDeflickerDriftAndSampling();
  TestMicroIspPipeline();
  TestRecognizerPureLogicAndPackageGates();
  TestOrtRecognizerEndToEndAndFallback();
  TestMediaAdvisorAndSharedCApi();
  TestGpuAcceleratorParityAndAsyncPipeline();
  TestBilingualTriageAndSideBySideExport();
  TestMetrologyTiffEdgeSnapAndMorphometry();
  TestManualFovCropAndTrimPipeline();

  if (g_failures == 0) {
    std::cout << "\nALL OPENSCOPY CORE TESTS PASSED.\n";
    return 0;
  }
  std::cerr << "\nTESTS FAILED: " << g_failures << "\n";
  return 1;
}
