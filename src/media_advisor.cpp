#include "openscopy/media_advisor.h"

#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <filesystem>
#include <iomanip>
#include <map>
#include <memory>
#include <numeric>
#include <set>
#include <sstream>

#include <opencv2/imgcodecs.hpp>
#include <opencv2/imgproc.hpp>

#include "openscopy/frame_source.h"

namespace openscopy {

namespace {

std::filesystem::path Utf8Path(const std::string& s) {
  return std::filesystem::path(std::u8string(reinterpret_cast<const char8_t*>(s.data()), s.size()));
}

std::string PathToUtf8(const std::filesystem::path& p) {
  const auto u8 = p.u8string();
  return std::string(reinterpret_cast<const char*>(u8.data()), u8.size());
}

std::string LowerExt(const std::filesystem::path& p) {
  std::string e = p.extension().string();
  std::transform(e.begin(), e.end(), e.begin(),
                 [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
  return e;
}

bool IsImageExt(const std::string& e) {
  return e == ".png" || e == ".jpg" || e == ".jpeg" || e == ".bmp" || e == ".tif" || e == ".tiff" ||
         e == ".webp";
}

std::string EscJson(const std::string& s) {
  std::string out;
  out.reserve(s.size() + 8);
  for (char c : s) {
    if (c == '"') out += "\\\"";
    else if (c == '\\') out += "\\\\";
    else if (c == '\n') out += "\\n";
    else if (c == '\r') out += "\\r";
    else if (c == '\t') out += "\\t";
    else out.push_back(c);
  }
  return out;
}

const char* TierToStr(ActionTier t) {
  if (t == ActionTier::kRecommended) return "recommended";
  if (t == ActionTier::kLocked) return "locked";
  return "available";
}

double MedianOf(std::vector<double> v) {
  if (v.empty()) return 0.0;
  std::sort(v.begin(), v.end());
  return v[v.size() / 2];
}

// Compute radial vignette drop (center luma - corner luma) / max(center, 1).
double EstimateVignetteDrop(const cv::Mat& gray) {
  if (gray.cols < 32 || gray.rows < 32) return 0.0;
  const int w = gray.cols, h = gray.rows;
  const cv::Rect center(w / 4, h / 4, w / 2, h / 2);
  const double c_mean = cv::mean(gray(center))[0];
  const int cw = std::max(8, w / 6), ch = std::max(8, h / 6);
  const double corners =
      (cv::mean(gray(cv::Rect(0, 0, cw, ch)))[0] +
       cv::mean(gray(cv::Rect(w - cw, 0, cw, ch)))[0] +
       cv::mean(gray(cv::Rect(0, h - ch, cw, ch)))[0] +
       cv::mean(gray(cv::Rect(w - cw, h - ch, cw, ch)))[0]) *
      0.25;
  return std::max(0.0, (c_mean - corners) / std::max(1.0, c_mean));
}

bool IsStaticSpecimenClass(const std::string& cls) {
  return cls == "pollen" || cls == "diatom" || cls == "plant_cell_tissue" ||
         cls == "mold_fungi_spore" || cls == "crystal_mineral";
}

}  // namespace

std::string MediaTriageReport::ToJson() const {
  std::ostringstream os;
  os << std::fixed << std::setprecision(4);
  os << "{\n"
     << "  \"ok\": " << (ok ? "true" : "false") << ",\n"
     << "  \"error\": \"" << EscJson(error) << "\",\n"
     << "  \"input_path\": \"" << EscJson(input_path) << "\",\n"
     << "  \"media_type\": \"" << EscJson(media_type) << "\",\n"
     << "  \"metadata\": {\"width\": " << width << ", \"height\": " << height
     << ", \"fps\": " << std::setprecision(2) << fps << ", \"frame_count\": " << frame_count
     << ", \"duration_sec\": " << duration_sec << ", \"sampled_frames\": " << sampled_frames
     << "},\n"
     << "  \"diagnostics\": {\n"
     << "    \"eyepiece_detected\": " << (eyepiece_detected ? "true" : "false") << ",\n"
     << "    \"eyepiece_roi\": [" << eyepiece_roi.x << ", " << eyepiece_roi.y << ", "
     << eyepiece_roi.width << ", " << eyepiece_roi.height << "],\n"
     << "    \"is_darkfield\": " << (is_darkfield ? "true" : "false") << ",\n"
     << "    \"is_low_contrast\": " << (is_low_contrast ? "true" : "false") << ",\n"
     << "    \"g3a_ae_gain\": " << std::setprecision(4) << g3a_ae_gain << ",\n"
     << "    \"g3a_awb_gains\": [" << g3a_awb_gains[0] << ", " << g3a_awb_gains[1] << ", "
     << g3a_awb_gains[2] << "],\n"
     << "    \"gtm_p98\": " << gtm_p98 << ",\n"
     << "    \"gtm_mean\": " << gtm_mean << ",\n"
     << "    \"gtm_p95_pre\": " << gtm_p95_pre << ",\n"
     << "    \"gtm_shadow10\": " << gtm_shadow10 << ",\n"
     << "    \"gtm_stdev\": " << gtm_stdev << ",\n"
     << "    \"color_cast_strength\": " << std::setprecision(3) << color_cast_strength << ",\n"
     << "    \"vignette_drop\": " << vignette_drop << ",\n"
     << "    \"flicker_dl\": " << flicker_dl << ",\n"
     << "    \"clipped_ratio\": " << clipped_ratio << ",\n"
     << "    \"max_sharpness\": " << std::setprecision(1) << max_sharpness << ",\n"
     << "    \"mean_sharpness\": " << mean_sharpness << ",\n"
     << "    \"lp_drift\": " << std::setprecision(4) << lp_drift << ",\n"
     << "    \"lp_struct_corr\": " << lp_struct_corr << ",\n"
     << "    \"phase_resp_med\": " << phase_resp_med << ",\n"
     << "    \"z_sweep_gain\": " << std::setprecision(3) << z_sweep_gain << ",\n"
     << "    \"jitter_px\": " << std::setprecision(2) << jitter_px << ",\n"
     << "    \"max_drift_px\": " << max_drift_px << ",\n"
     << "    \"calibrated\": " << (calibrated ? "true" : "false") << ",\n"
     << "    \"um_per_pixel\": " << std::setprecision(4) << um_per_pixel << ",\n"
     << "    \"ml_executed\": " << (ml_executed ? "true" : "false") << ",\n"
     << "    \"ml_provider\": \"" << EscJson(ml_provider) << "\",\n"
     << "    \"detected_bio_count\": " << detected_bio_count << ",\n"
     << "    \"detected_artifact_count\": " << detected_artifact_count << ",\n"
     << "    \"artifact_ratio\": " << std::setprecision(3) << artifact_ratio << ",\n"
     << "    \"fast_moving_bio\": " << (fast_moving_bio ? "true" : "false") << ",\n"
     << "    \"top_classes\": [";
  for (size_t i = 0; i < top_classes.size(); ++i) {
    if (i) os << ", ";
    os << "\"" << EscJson(top_classes[i]) << "\"";
  }
  os << "],\n    \"top_classes_zh\": [";
  for (size_t i = 0; i < top_classes_zh.size(); ++i) {
    if (i) os << ", ";
    os << "\"" << EscJson(top_classes_zh[i]) << "\"";
  }
  os << "]\n  },\n"
     << "  \"recommended_isp_preset\": \"" << EscJson(recommended_isp_preset) << "\",\n"
     << "  \"summary_zh\": \"" << EscJson(summary_zh) << "\",\n"
     << "  \"summary_en\": \"" << EscJson(summary_en) << "\",\n"
     << "  \"previews\": {\n"
     << "    \"raw\": \"" << EscJson(preview_raw_path) << "\",\n"
     << "    \"enhanced\": \"" << EscJson(preview_enhanced_path) << "\",\n"
     << "    \"annotated\": \"" << EscJson(preview_annotated_path) << "\"\n"
     << "  },\n"
     << "  \"warnings\": [";
  for (size_t i = 0; i < warnings.size(); ++i) {
    if (i) os << ",";
    os << "\n    {\"code\": \"" << EscJson(warnings[i].code) << "\", \"title_zh\": \""
       << EscJson(warnings[i].title_zh) << "\", \"tip_zh\": \"" << EscJson(warnings[i].tip_zh)
       << "\", \"title_en\": \"" << EscJson(warnings[i].title_en) << "\", \"tip_en\": \""
       << EscJson(warnings[i].tip_en) << "\"}";
  }
  os << "\n  ],\n  \"recipes\": [";
  for (size_t i = 0; i < recipes.size(); ++i) {
    const auto& r = recipes[i];
    if (i) os << ",";
    os << "\n    {\"action_id\": \"" << EscJson(r.action_id) << "\", \"tier\": \""
       << TierToStr(r.tier) << "\", \"score\": " << r.score << ", \"title_zh\": \""
       << EscJson(r.title_zh) << "\", \"reason_zh\": \"" << EscJson(r.reason_zh)
       << "\", \"unlock_tip_zh\": \"" << EscJson(r.unlock_tip_zh) << "\", \"title_en\": \""
       << EscJson(r.title_en) << "\", \"reason_en\": \"" << EscJson(r.reason_en)
       << "\", \"unlock_tip_en\": \"" << EscJson(r.unlock_tip_en) << "\", \"params\": {"
       << "\"isp_preset\": \"" << EscJson(r.isp_preset) << "\", \"auto_crop\": "
       << (r.auto_crop ? "true" : "false") << ", \"stabilize\": "
       << (r.stabilize ? "true" : "false") << ", \"fusion_mode\": " << r.fusion_mode
       << ", \"timelapse_mode\": \"" << EscJson(r.timelapse_mode) << "\", \"timelapse_stab\": \""
       << EscJson(r.timelapse_stab) << "\"}}";
  }
  os << "\n  ],\n  \"sharpness_curve\": [";
  for (size_t i = 0; i < sharpness_curve.size(); ++i) {
    if (i) os << ", ";
    os << std::setprecision(3) << sharpness_curve[i];
  }
  os << "],\n  \"pipeline_plan\": {\n"
     << "    \"auto_crop_eyepiece\": " << (pipeline_plan.auto_crop_eyepiece ? "true" : "false") << ",\n"
     << "    \"recon_mode\": \"" << EscJson(pipeline_plan.recon_mode) << "\",\n"
     << "    \"stack_fusion_mode\": " << pipeline_plan.stack_fusion_mode << ",\n"
     << "    \"stack_max_frames\": " << pipeline_plan.stack_max_frames << ",\n"
     << "    \"timelapse_mode\": \"" << EscJson(pipeline_plan.timelapse_mode) << "\",\n"
     << "    \"timelapse_stab\": \"" << EscJson(pipeline_plan.timelapse_stab) << "\",\n"
     << "    \"timelapse_target_sec\": " << std::setprecision(1) << pipeline_plan.timelapse_target_sec << ",\n"
     << "    \"enable_visual_isp\": " << (pipeline_plan.enable_visual_isp ? "true" : "false") << ",\n"
     << "    \"isp_preset\": \"" << EscJson(pipeline_plan.isp_preset) << "\",\n"
     << "    \"enable_ai_recognize\": " << (pipeline_plan.enable_ai_recognize ? "true" : "false") << ",\n"
     << "    \"plan_summary_zh\": \"" << EscJson(pipeline_plan.plan_summary_zh) << "\",\n"
     << "    \"plan_summary_en\": \"" << EscJson(pipeline_plan.plan_summary_en) << "\",\n"
     << "    \"steps_zh\": [";
  for (size_t i = 0; i < pipeline_plan.step_labels_zh.size(); ++i) {
    if (i) os << ", ";
    os << "\"" << EscJson(pipeline_plan.step_labels_zh[i]) << "\"";
  }
  os << "],\n    \"steps_en\": [";
  for (size_t i = 0; i < pipeline_plan.step_labels_en.size(); ++i) {
    if (i) os << ", ";
    os << "\"" << EscJson(pipeline_plan.step_labels_en[i]) << "\"";
  }
  os << "]\n  },\n  \"elapsed_ms\": " << std::setprecision(1) << elapsed_ms << "\n}\n";
  return os.str();
}

MediaTriageReport MediaAdvisor::Analyze(const std::string& input_path_utf8,
                                        const MediaAdviseOptions& opts) {
  const auto t_start = std::chrono::steady_clock::now();
  MediaTriageReport rep;
  rep.input_path = input_path_utf8;
  rep.um_per_pixel = opts.um_per_pixel;
  rep.calibrated = opts.um_per_pixel > 0.0;

  const auto fs_in = Utf8Path(input_path_utf8);
  if (!std::filesystem::exists(fs_in)) {
    rep.error = "Input path does not exist: " + input_path_utf8;
    return rep;
  }

  std::vector<cv::Mat> frames;
  const int max_samples = std::max(4, opts.max_sample_frames);

  if (std::filesystem::is_directory(fs_in)) {
    rep.media_type = "image_sequence";
    ImageSequenceSource seq(input_path_utf8, 60.0);
    if (!seq.Open()) {
      rep.error = "Failed to open image sequence directory: " + input_path_utf8;
      return rep;
    }
    const auto meta = seq.Metadata();
    rep.width = meta.width;
    rep.height = meta.height;
    rep.fps = meta.fps;
    rep.frame_count = meta.frame_count;
    rep.duration_sec = meta.frame_count * meta.capture_interval_sec;

    const int64_t stride = std::max<int64_t>(1, meta.frame_count / max_samples);
    FramePacket pkt;
    int64_t idx = 0;
    while (static_cast<int>(frames.size()) < max_samples) {
      if ((idx % stride) != 0) {
        if (!seq.SkipFrame()) break;
        ++idx;
        continue;
      }
      if (!seq.NextFrame(pkt)) break;
      frames.push_back(std::move(pkt.bgr));
      ++idx;
    }
    seq.Close();
  } else if (IsImageExt(LowerExt(fs_in))) {
    rep.media_type = "image";
    cv::Mat img = cv::imread(input_path_utf8, cv::IMREAD_COLOR);
    if (img.empty()) {
      rep.error = "Failed to read image: " + input_path_utf8;
      return rep;
    }
    rep.width = img.cols;
    rep.height = img.rows;
    rep.frame_count = 1;
    frames.push_back(std::move(img));
  } else {
    rep.media_type = "video";
    VideoFileSource src(input_path_utf8);
    if (!src.Open()) {
      rep.error = "Failed to open video: " + input_path_utf8;
      return rep;
    }
    const auto meta = src.Metadata();
    rep.width = meta.width;
    rep.height = meta.height;
    rep.fps = meta.fps > 0.1 ? meta.fps : 30.0;
    rep.frame_count = meta.frame_count;
    rep.duration_sec = meta.frame_count > 0 ? (meta.frame_count / rep.fps) : 0.0;

    const int64_t stride =
        meta.frame_count > 0 ? std::max<int64_t>(1, meta.frame_count / max_samples) : 1;
    FramePacket pkt;
    int64_t idx = 0;
    while (static_cast<int>(frames.size()) < max_samples) {
      if ((idx % stride) != 0) {
        if (!src.SkipFrame()) break;
        ++idx;
        continue;
      }
      if (!src.NextFrame(pkt)) break;
      frames.push_back(std::move(pkt.bgr));
      ++idx;
    }
    src.Close();
  }

  if (frames.empty()) {
    rep.error = "No readable frames found in: " + input_path_utf8;
    return rep;
  }
  rep.sampled_frames = static_cast<int>(frames.size());

  // 1. Geometry probe: eyepiece circle detection (evaluate on first and mid frame).
  EyepieceCrop crop = MicroIsp::DetectEyepieceCircle(frames.front());
  if (!crop.valid && frames.size() >= 3) {
    crop = MicroIsp::DetectEyepieceCircle(frames[frames.size() / 2]);
  }
  rep.eyepiece_detected = crop.valid;
  rep.eyepiece_roi = crop.valid ? crop.roi : cv::Rect(0, 0, rep.width, rep.height);

  std::vector<cv::Mat> roi_frames;
  roi_frames.reserve(frames.size());
  for (const auto& f : frames) {
    if (crop.valid) {
      const cv::Rect clamped = crop.roi & cv::Rect(0, 0, f.cols, f.rows);
      roi_frames.push_back((clamped.width >= 32 && clamped.height >= 32) ? f(clamped) : f);
    } else {
      roi_frames.push_back(f);
    }
  }

  // 2. Optics & quality probe (reusing MicroIsp Global 3A stats).
  MicroIspConfig probe_cfg = MicroIspConfig::FromPreset(IspPreset::kBrightfieldClean);
  const Global3AStats g3a = MicroIsp::EstimateGlobal3AFromFrames(roi_frames, probe_cfg);
  rep.is_darkfield = g3a.is_darkfield;
  rep.g3a_ae_gain = g3a.ae_gain;
  rep.g3a_awb_gains = {g3a.awb_gains[0], g3a.awb_gains[1], g3a.awb_gains[2]};
  rep.gtm_p98 = g3a.gtm_stats.p98;
  rep.gtm_mean = g3a.gtm_stats.mean;
  rep.gtm_p95_pre = g3a.gtm_stats.p95_pre;
  rep.gtm_shadow10 = g3a.gtm_stats.shadow10;
  rep.gtm_stdev = g3a.gtm_stats.stdev;
  rep.color_cast_strength = std::abs(g3a.awb_gains[0] - g3a.awb_gains[1]) +
                            std::abs(g3a.awb_gains[2] - g3a.awb_gains[1]);

  // 3 & 4. Per-frame sharpness, contrast, overexposure, vignette, flicker, Z-sweep, and motion.
  std::vector<cv::Mat> lp_frames;
  std::vector<cv::Mat> gray_smalls;
  std::vector<std::array<double, 16>> tile_sharp;
  std::vector<double> lumas;
  std::vector<double> std_grays;
  std::vector<double> raw_sharps;
  double sum_sharp = 0.0;
  size_t best_key_idx = 0;
  double best_key_sharp = -1.0;

  for (size_t i = 0; i < roi_frames.size(); ++i) {
    const cv::Mat& rf = roi_frames[i];
    const double s = MicroIsp::ComputeSharpness(rf);
    raw_sharps.push_back(s);
    sum_sharp += s;
    if (s > best_key_sharp) {
      best_key_sharp = s;
      best_key_idx = i;
    }
    rep.max_sharpness = std::max(rep.max_sharpness, s);

    const double ds = std::min(1.0, 240.0 / static_cast<double>(std::max(rf.cols, rf.rows)));
    cv::Mat small, gray, gray32, lap, lp;
    cv::resize(rf, small, cv::Size(), ds, ds, cv::INTER_AREA);
    cv::cvtColor(small, gray, cv::COLOR_BGR2GRAY);
    cv::Scalar gm, gsd;
    cv::meanStdDev(gray, gm, gsd);
    lumas.push_back(gm[0]);
    std_grays.push_back(gsd[0]);

    if (i == roi_frames.size() / 2) {
      rep.vignette_drop = EstimateVignetteDrop(gray);
      cv::Mat clipped;
      cv::compare(gray, 250, clipped, cv::CMP_GE);
      rep.clipped_ratio = static_cast<double>(cv::countNonZero(clipped)) /
                          static_cast<double>(std::max(1, gray.rows * gray.cols));
    }

    cv::GaussianBlur(gray, lp, cv::Size(11, 11), 3.0);
    gray.convertTo(gray32, CV_32F);
    // Normalize dimensions to frame 0 so mixed-resolution image folders never throw in absdiff/phaseCorrelate.
    if (!lp_frames.empty() && lp.size() != lp_frames.front().size()) {
      cv::resize(lp, lp, lp_frames.front().size(), 0.0, 0.0, cv::INTER_AREA);
      cv::resize(gray32, gray32, gray_smalls.front().size(), 0.0, 0.0, cv::INTER_AREA);
    }
    lp_frames.push_back(std::move(lp));
    gray_smalls.push_back(gray32);

    cv::Laplacian(gray32, lap, CV_32F, 3);
    std::array<double, 16> ts{};
    const int tw = std::max(4, lap.cols / 4);
    const int th = std::max(4, lap.rows / 4);
    for (int gy = 0; gy < 4; ++gy) {
      for (int gx = 0; gx < 4; ++gx) {
        const int x0 = gx * tw, y0 = gy * th;
        const int bw = (gx == 3) ? (lap.cols - x0) : tw;
        const int bh = (gy == 3) ? (lap.rows - y0) : th;
        cv::Scalar lm, lsd;
        cv::meanStdDev(lap(cv::Rect(x0, y0, bw, bh)), lm, lsd);
        ts[gy * 4 + gx] = lsd[0] * lsd[0];
      }
    }
    tile_sharp.push_back(ts);
  }
  rep.mean_sharpness = sum_sharp / std::max<size_t>(1, roi_frames.size());
  if (!raw_sharps.empty()) {
    const double hi = std::max(1e-6, *std::max_element(raw_sharps.begin(), raw_sharps.end()));
    rep.sharpness_curve.reserve(raw_sharps.size());
    for (double v : raw_sharps) rep.sharpness_curve.push_back(std::clamp(v / hi, 0.0, 1.0));
  }

  const double med_luma = MedianOf(lumas);
  const double med_std = MedianOf(std_grays);
  // Bright translucent specimen has bright background and narrow global intensity spread.
  rep.is_low_contrast = (!rep.is_darkfield && med_luma >= 120.0 && med_std <= 26.0);

  if (lumas.size() >= 3) {
    std::vector<double> dls;
    for (size_t i = 1; i < lumas.size(); ++i) dls.push_back(std::abs(lumas[i] - lumas[i - 1]));
    rep.flicker_dl = MedianOf(dls);
  }

  double lp_struct_corr = 0.0;
  double phase_resp_med = 0.0;
  double sharpness_min = 1.0;
  if (!rep.sharpness_curve.empty()) {
    sharpness_min = *std::min_element(rep.sharpness_curve.begin(), rep.sharpness_curve.end());
  }

  if (lp_frames.size() >= 4) {
    const cv::Mat& ref = lp_frames[lp_frames.size() / 2];
    cv::Mat ref32;
    ref.convertTo(ref32, CV_32F);
    ref32 -= cv::mean(ref32)[0];
    const double ref_norm = cv::norm(ref32);

    const int bw = std::max(8, ref.cols / 4);
    const int bh = std::max(8, ref.rows / 4);
    std::vector<double> lp_nccs;
    lp_nccs.reserve(lp_frames.size());
    for (const auto& f : lp_frames) {
      cv::Mat d;
      cv::absdiff(ref, f, d);
      for (int by = 0; by < 4; ++by) {
        for (int bx = 0; bx < 4; ++bx) {
          const int x0 = bx * bw, y0 = by * bh;
          const int w = (bx == 3) ? (d.cols - x0) : bw;
          const int h = (by == 3) ? (d.rows - y0) : bh;
          rep.lp_drift = std::max(rep.lp_drift, cv::mean(d(cv::Rect(x0, y0, w, h)))[0] / 255.0);
        }
      }
      cv::Mat f32;
      f.convertTo(f32, CV_32F);
      f32 -= cv::mean(f32)[0];
      const double denom = ref_norm * cv::norm(f32) + 1e-6;
      lp_nccs.push_back(ref32.dot(f32) / denom);
    }
    // Zero-mean low-pass correlation stays near 1.0 across optical defocus even with dark 3D halos.
    lp_struct_corr = MedianOf(lp_nccs);
    rep.lp_struct_corr = lp_struct_corr;

    double best_global = 0.0;
    for (const auto& ts : tile_sharp) {
      double ssum = 0.0;
      for (double v : ts) ssum += v;
      best_global = std::max(best_global, ssum);
    }
    double peak_sum = 0.0;
    for (int b = 0; b < 16; ++b) {
      double pmax = 0.0;
      for (const auto& ts : tile_sharp) pmax = std::max(pmax, ts[b]);
      peak_sum += pmax;
    }
    if (best_global > 1e-6) rep.z_sweep_gain = peak_sum / best_global;

    // Inter-frame phase correlation motion probe (normalized back to original pixel scale).
    cv::Mat hann;
    cv::createHanningWindow(hann, gray_smalls[0].size(), CV_32F);
    const double inv_ds =
        static_cast<double>(std::max(roi_frames[0].cols, roi_frames[0].rows)) /
        static_cast<double>(std::max(gray_smalls[0].cols, gray_smalls[0].rows));
    std::vector<double> step_mags;
    std::vector<double> phase_resps;
    cv::Point2d cum(0.0, 0.0);
    for (size_t i = 1; i < gray_smalls.size(); ++i) {
      double resp = 0.0;
      const cv::Point2d sh = cv::phaseCorrelate(gray_smalls[i - 1], gray_smalls[i], hann, &resp);
      phase_resps.push_back(resp);
      if (resp > 0.15) {
        const cv::Point2d sh_orig = sh * inv_ds;
        step_mags.push_back(std::hypot(sh_orig.x, sh_orig.y));
        cum += sh_orig;
        rep.max_drift_px = std::max(rep.max_drift_px, std::hypot(cum.x, cum.y));
      }
    }
    rep.jitter_px = MedianOf(step_mags);
    phase_resp_med = MedianOf(phase_resps);
    rep.phase_resp_med = phase_resp_med;
  }

  // 6. Optional V5 unified detect+classify ML content & activity probe (3 sampled frames).
  std::unique_ptr<MicroPipeline> owned_pipe;
  MicroPipeline* pipe = opts.shared_pipeline;
  if (!pipe && InferSession::IsOrtEnabled() && !opts.model_dir.empty()) {
    owned_pipe = std::make_unique<MicroPipeline>();
    RecognizeOptions ropts;
    ropts.device_pref = opts.device_pref;
    if (owned_pipe->Load(opts.model_dir, ropts) == PackageStatus::kOk) {
      pipe = owned_pipe.get();
    }
  }

  std::vector<SpecimenDetection> key_dets;
  double key_infer_ms = 0.0;
  if (pipe && pipe->IsLoaded()) {
    rep.ml_executed = true;
    rep.ml_provider = pipe->Provider();
    std::vector<size_t> ml_idxs;
    if (frames.size() == 1) {
      ml_idxs = {0};
    } else {
      const int k = std::clamp(opts.ml_sample_frames, 1, static_cast<int>(frames.size()));
      for (int i = 0; i < k; ++i) {
        ml_idxs.push_back((frames.size() - 1) * static_cast<size_t>(i + 1) /
                          static_cast<size_t>(k + 1));
      }
      if (std::find(ml_idxs.begin(), ml_idxs.end(), best_key_idx) == ml_idxs.end()) {
        ml_idxs.push_back(best_key_idx);
      }
      std::sort(ml_idxs.begin(), ml_idxs.end());
    }

    std::map<std::string, int> cls_cnt;
    std::map<std::string, std::string> cls_zh;
    int total_bio = 0, total_art = 0;
    std::vector<cv::Point2d> prev_centers;
    double max_bio_jump = 0.0;

    for (size_t fi : ml_idxs) {
      std::vector<SpecimenDetection> dets;
      double infer_ms = 0.0;
      if (!pipe->RunFrame(roi_frames[fi], dets, nullptr, 30.0, opts.um_per_pixel, &infer_ms)) {
        continue;
      }
      if (fi == best_key_idx) {
        key_dets = dets;
        key_infer_ms = infer_ms;
      }
      std::vector<cv::Point2d> cur_centers;
      for (const auto& d : dets) {
        const std::string& cls_en = pipe->ClassName(d.class_id, false);
        const std::string& cls_cn = pipe->ClassName(d.class_id, true);
        if (cls_en == "artifact_fiber_bubble") {
          ++total_art;
        } else {
          ++total_bio;
          cls_cnt[cls_en]++;
          cls_zh[cls_en] = cls_cn.empty() ? cls_en : cls_cn;
          cur_centers.emplace_back(d.bbox_px.x + d.bbox_px.width * 0.5,
                                   d.bbox_px.y + d.bbox_px.height * 0.5);
        }
      }
      if (!prev_centers.empty() && !cur_centers.empty()) {
        for (const auto& c : cur_centers) {
          double best_d = 1e9;
          for (const auto& pc : prev_centers) best_d = std::min(best_d, cv::norm(c - pc));
          max_bio_jump = std::max(max_bio_jump, best_d);
        }
      }
      prev_centers = std::move(cur_centers);
    }

    const int n_eval = std::max<int>(1, static_cast<int>(ml_idxs.size()));
    rep.detected_bio_count = static_cast<int>(std::lround(static_cast<double>(total_bio) / n_eval));
    rep.detected_artifact_count =
        static_cast<int>(std::lround(static_cast<double>(total_art) / n_eval));
    const int total_all = total_bio + total_art;
    rep.artifact_ratio = total_all > 0 ? (static_cast<double>(total_art) / total_all) : 0.0;

    std::vector<std::pair<std::string, int>> ranked(cls_cnt.begin(), cls_cnt.end());
    std::sort(ranked.begin(), ranked.end(),
              [](const auto& a, const auto& b) { return a.second > b.second; });
    for (size_t i = 0; i < std::min<size_t>(3, ranked.size()); ++i) {
      rep.top_classes.push_back(ranked[i].first);
      rep.top_classes_zh.push_back(cls_zh[ranked[i].first]);
    }
    const double frame_diag = std::hypot(rep.eyepiece_roi.width, rep.eyepiece_roi.height);
    const bool has_static_only =
        !rep.top_classes.empty() &&
        std::all_of(rep.top_classes.begin(), rep.top_classes.end(), IsStaticSpecimenClass);
    // Do not treat cross-Z-plane box jumps as fast swimming when low-pass structure is static.
    const bool physically_static_scene =
        (lp_frames.size() >= 4 && lp_struct_corr >= 0.985 && rep.lp_drift < 0.065 &&
         phase_resp_med >= 0.80);
    rep.fast_moving_bio =
        (!has_static_only && !physically_static_scene && max_bio_jump > frame_diag * 0.08);
  }

  // Decide best ISP preset.
  if (rep.is_darkfield) rep.recommended_isp_preset = "darkfield";
  else if (rep.is_low_contrast) rep.recommended_isp_preset = "pseudo_phase";
  else rep.recommended_isp_preset = "brightfield";

  // 8. Shooting health warnings.
  if (rep.max_sharpness < 80.0) {
    rep.warnings.push_back(
        {"low_sharpness", "整段画面偏糊（疑似失焦）",
         "后处理可略微增强边缘，但无法找回失焦细节；下次拍摄先用粗准焦找到大致轮廓，再用细准焦慢拧至边缘最锐利。",
         "Soft focus across footage (possible defocus)",
         "Post-processing can sharpen edges slightly but cannot recover out-of-focus detail. Use coarse focus to locate the specimen, then turn fine focus slowly until edges crisp up."});
  }
  if (rep.clipped_ratio > 0.30) {
    rep.warnings.push_back(
        {"overexposed", "高光区域过曝死白",
         "部分透明结构已溢出丢失；下次请调低显微镜光源亮度或降低相机曝光，让亮背景控制在灰白偏亮而非纯白。",
         "Clipped highlights (overexposed background)",
         "Fine translucent structures may be blown out. Lower the microscope LED brightness or lock camera exposure slightly darker so brightfield background stays off-white."});
  }
  if (rep.ml_executed && (rep.detected_bio_count + rep.detected_artifact_count) > 0 &&
      rep.artifact_ratio >= 0.70) {
    rep.warnings.push_back(
        {"mostly_artifacts", "画面中多数为气泡或纤维杂质（非生物）",
         "气泡边缘常呈粗黑圆环、棉纤维呈扁平丝带状；下次制片可将盖玻片 45° 斜靠水滴缓慢放下以减少气泡。",
         "Mostly air bubbles or fibers detected (non-biological)",
         "Air bubbles show thick dark rings while cotton fibers look like stiff flat ribbons. Lower the coverslip at a 45-degree angle onto the water drop to minimize bubbles."});
  }
  if (!rep.calibrated) {
    rep.warnings.push_back(
        {"uncalibrated", "尚未绑定物镜物理标定",
         "未标定时系统不会编造微米比例尺；拍一张测微台尺完成两点标定后，即可解锁真实微米测量与游速统计。",
         "Objective physical calibration not set",
         "OpenScopy never fabricates micrometer scale bars without calibration. Measure a stage micrometer once to unlock honest um scale bars and specimen sizing."});
  }

  // Build ranked ActionRecipes (3 tiers: recommended / available / locked).
  const bool is_video = (rep.media_type == "video");
  const bool is_seq = (rep.media_type == "image_sequence");
  const bool is_timelapse_candidate = is_seq || (is_video && rep.duration_sec >= 90.0);

  // Single shared Focus Stack predicate so recipes and pipeline_plan never diverge.
  const bool fs_eligible =
      is_video && !is_timelapse_candidate && rep.sampled_frames >= 6 && !rep.fast_moving_bio;
  const bool fs_classic_sweep = (rep.lp_drift < 0.065 && rep.z_sweep_gain >= 1.30);
  const bool fs_deep_3d_sweep =
      (rep.z_sweep_gain >= 1.45 && rep.lp_drift < 0.22 && lp_struct_corr >= 0.94 &&
       phase_resp_med >= 0.70 && rep.jitter_px <= 4.0 && sharpness_min <= 0.50);
  const bool fs_steady_thin_sweep =
      (rep.lp_drift < 0.055 && lp_struct_corr >= 0.97 && phase_resp_med >= 0.75 &&
       rep.jitter_px <= 1.2 && rep.max_drift_px <= 15.0 && sharpness_min <= 0.55);
  const bool likely_focus_sweep =
      fs_eligible && (fs_classic_sweep || fs_deep_3d_sweep || fs_steady_thin_sweep);
  const bool possible_focus_sweep =
      fs_eligible &&
      ((rep.lp_drift < 0.12 && rep.z_sweep_gain >= 1.15 && rep.jitter_px <= 4.5 &&
        lp_struct_corr >= 0.90) ||
       (rep.lp_drift < 0.08 && sharpness_min <= 0.65 && rep.jitter_px <= 2.0 &&
        lp_struct_corr >= 0.95));

  // Recipe 1: Quick Enhance (Micro ISP + auto-crop + stabilize).
  {
    ActionRecipe r;
    r.action_id = "quick_enhance";
    r.title_zh = "一键画质拯救（显微增强）";
    r.title_en = "1-Click Micro-ISP Enhancement";
    r.isp_preset = rep.recommended_isp_preset;
    r.auto_crop = rep.eyepiece_detected;
    r.stabilize = is_video && (rep.jitter_px >= 2.0);
    std::vector<std::string> reasons;
    std::vector<std::string> reasons_en;
    if (rep.eyepiece_detected) {
      reasons.push_back("检测到手机目镜黑圈，可自动裁去黑边");
      reasons_en.push_back("circular eyepiece border detected (auto-crop ready)");
    }
    if (rep.is_darkfield) {
      reasons.push_back("识别为暗场/偏振画面，自动匹配暗场降噪保护黑底");
      reasons_en.push_back("darkfield/polarized optics detected (black-floor chroma denoise)");
    } else if (rep.is_low_contrast) {
      reasons.push_back("低对比透明样本，自动启用伪相衬浮雕增强");
      reasons_en.push_back("translucent low-contrast specimen (pseudo-phase contrast boost)");
    } else if (rep.color_cast_strength >= 0.14 || rep.vignette_drop >= 0.12) {
      reasons.push_back("存在照明偏色或暗角不均，自动启用平场与 3A 白平衡");
      reasons_en.push_back("illumination vignette or color cast detected (flat-field + Global 3A)");
    }
    if (r.stabilize) {
      reasons.push_back("检测到手持抖动，自动开启相位稳像");
      reasons_en.push_back("handheld jitter detected (phase-correlation stabilization)");
    }
    const bool strong_enhance_signal =
        rep.eyepiece_detected || rep.is_darkfield || rep.is_low_contrast ||
        rep.color_cast_strength >= 0.14 || rep.vignette_drop >= 0.12 || r.stabilize;
    r.tier = strong_enhance_signal ? ActionTier::kRecommended : ActionTier::kAvailable;
    r.score = strong_enhance_signal ? ((rep.eyepiece_detected || rep.is_darkfield) ? 95 : 82) : 60;
    if (reasons.empty()) {
      r.reason_zh = "画面基础素质良好，可用明场增强进一步提升通透度与细节对比。";
      r.reason_en = "Clean baseline footage; brightfield Micro-ISP will further boost clarity and local contrast.";
    } else {
      for (size_t i = 0; i < reasons.size(); ++i) {
        if (i) r.reason_zh += "；";
        r.reason_zh += reasons[i];
      }
      r.reason_zh += "。";
      for (size_t i = 0; i < reasons_en.size(); ++i) {
        if (i) r.reason_en += "; ";
        r.reason_en += reasons_en[i];
      }
      if (!r.reason_en.empty()) {
        r.reason_en[0] = static_cast<char>(std::toupper(static_cast<unsigned char>(r.reason_en[0])));
      }
      r.reason_en += ".";
    }
    rep.recipes.push_back(std::move(r));
  }

  // Recipe 2: Focus Stacking (high-precision conservative gate to prevent ghosting).
  {
    ActionRecipe r;
    r.action_id = "focus_stack";
    r.title_zh = "一键全焦面大图（焦点堆叠）";
    r.title_en = "1-Click All-in-Focus Stack (EDF)";
    r.fusion_mode = 0;  // PMax default
    if (likely_focus_sweep) {
      r.tier = ActionTier::kRecommended;
      r.score = 98;
      std::ostringstream rs, rs_en;
      if (rep.z_sweep_gain >= 1.30) {
        rs << std::fixed << std::setprecision(2) << "检测到清晰的 Z 轴扫焦过程（分区清晰度增益 "
           << rep.z_sweep_gain << "×，画面平稳），可一键合成全焦面超清静态大图。";
        rs_en << std::fixed << std::setprecision(2) << "Clear Z-focus sweep detected ("
              << rep.z_sweep_gain << "x tile sharpness gain, steady stage); ready to fuse an all-in-focus image.";
      } else {
        rs << "检测到平稳的 Z 轴对焦扫描过程（焦面清晰度跨度明显且载物台稳定），可一键合成全焦面静态大图。";
        rs_en << "Steady Z-axis focus sweep detected across focal planes; ready to fuse an all-in-focus still.";
      }
      r.reason_zh = rs.str();
      r.reason_en = rs_en.str();
    } else if (possible_focus_sweep) {
      r.tier = ActionTier::kAvailable;
      r.score = 50;
      r.reason_zh = "存在轻度焦面变化，可手动尝试焦点堆叠（若主体在移动，系统会自动安全降级）。";
      r.reason_en = "Mild focal-plane shift detected; focus stacking can be tried manually (auto-fallbacks on heavy motion).";
    } else {
      r.tier = ActionTier::kLocked;
      r.score = 10;
      r.reason_zh = is_video
                        ? (rep.fast_moving_bio ? "画面主体在快速游动，直接堆叠易出现重影。"
                                               : "未检测到明显的转动微调焦扫焦过程。")
                        : "单张静态图片或延时序列不支持扫焦堆叠。";
      r.reason_en = is_video
                        ? (rep.fast_moving_bio ? "Fast-swimming organism detected; stacking would cause motion ghosts."
                                               : "No distinct Z-axis fine-focus sweep detected.")
                        : "Focus stacking requires a Z-sweep video clip rather than a single still or time-lapse folder.";
      r.unlock_tip_zh =
          "解锁方法：对花粉、叶片、硅藻等静止标本，保持载物台不动，缓慢拧动细准焦螺旋从模糊→清晰→模糊录 3–5 秒视频再导入。";
      r.unlock_tip_en =
          "How to unlock: keep the stage still on a static specimen (pollen, diatom, leaf) and slowly turn fine focus from blur -> sharp -> blur over a 3-5 s video.";
    }
    rep.recipes.push_back(std::move(r));
  }

  // Recipe 3: Time-Lapse.
  {
    ActionRecipe r;
    r.action_id = "timelapse";
    r.title_zh = "一键延时大片（去闪烁 + 防漂移）";
    r.title_en = "1-Click Deflickered Time-Lapse";
    r.auto_crop = rep.eyepiece_detected;
    r.timelapse_mode = is_seq ? "stride" : "window_avg";
    r.timelapse_stab = is_seq ? "lock" : "smooth";
    if (is_seq || (is_video && rep.duration_sec >= 90.0)) {
      r.tier = ActionTier::kRecommended;
      r.score = 96;
      std::ostringstream rs, rs_en;
      if (is_seq) {
        rs << "导入为 " << rep.frame_count << " 帧长时图像序列，适合一键封装为去闪烁稳像延时大片。";
        rs_en << "Imported " << rep.frame_count << "-frame image sequence; ideal for deflickered & drift-stabilized time-lapse.";
      } else {
        rs << "视频长达 " << std::fixed << std::setprecision(1) << (rep.duration_sec / 60.0)
           << " 分钟，适合浓缩为 10 秒高清延时并消除亮度/色温闪烁。";
        rs_en << "Long " << std::fixed << std::setprecision(1) << (rep.duration_sec / 60.0)
              << "-min recording; ideal for condensing into a 10 s deflickered & stabilized time-lapse.";
      }
      r.reason_zh = rs.str();
      r.reason_en = rs_en.str();
    } else if (is_video && rep.duration_sec >= 25.0) {
      r.tier = ActionTier::kAvailable;
      r.score = 55;
      r.reason_zh = "视频时长超过 25 秒，可按需做倍速浓缩与防闪烁处理。";
      r.reason_en = "Clip is over 25 s and can optionally be condensed into a smooth time-lapse.";
    } else {
      r.tier = ActionTier::kLocked;
      r.score = 12;
      r.reason_zh = "当前素材时长较短，直接加速信息量不足。";
      r.reason_en = "Clip is too short for meaningful time-lapse acceleration.";
      r.unlock_tip_zh =
          "解锁方法：对食盐/糖水结晶、细胞分裂或缓慢池塘生态，固定机位录制 2 分钟以上长视频或定时连拍照片序列。";
      r.unlock_tip_en =
          "How to unlock: record a 2+ min fixed-stage video or interval photo sequence of crystallization, cell division, or pond microcosm.";
    }
    rep.recipes.push_back(std::move(r));
  }

  // Recipe 4: AI Bio Recognition & Report.
  {
    ActionRecipe r;
    r.action_id = "bio_recognize";
    r.title_zh = "一键认生物 & 观察小结";
    r.title_en = "AI Microorganism Detection & Tracking";
    const bool focus_sweep_dominant =
        (rep.recipes.size() >= 2 && rep.recipes[1].tier == ActionTier::kRecommended);
    if (rep.ml_executed && rep.detected_bio_count > 0) {
      r.tier = ActionTier::kRecommended;
      r.score = focus_sweep_dominant ? 84 : (rep.fast_moving_bio ? 92 : 88);
      std::string names;
      for (size_t i = 0; i < rep.top_classes_zh.size(); ++i) {
        if (i) names += "、";
        names += rep.top_classes_zh[i];
      }
      std::string names_en;
      for (size_t i = 0; i < rep.top_classes.size(); ++i) {
        if (i) names_en += ", ";
        names_en += rep.top_classes[i];
      }
      r.reason_zh = "抽帧检测到疑似生物目标（" + (names.empty() ? "微生物个体" : names) +
                    "），可逐帧跟踪计数并输出中文科普标注视频与观察报告。";
      r.reason_en = "Sampled frames detected candidate specimens (" +
                    (names_en.empty() ? "microorganisms" : names_en) +
                    "); ready for multi-frame tracking and annotated export.";
    } else if (rep.ml_executed) {
      r.tier = ActionTier::kAvailable;
      r.score = 45;
      r.reason_zh = rep.detected_artifact_count > 0
                        ? "抽帧主要检测到气泡或纤维杂质，可运行全片识别排雷。"
                        : "抽帧未发现高置信度独立生物，仍可尝试全片扫描。";
      r.reason_en = rep.detected_artifact_count > 0
                        ? "Sampled frames mainly show air bubbles or fibers; full scan available."
                        : "No high-confidence organism found in sampled frames; full scan still available.";
    } else {
      r.tier = ActionTier::kLocked;
      r.score = 8;
      r.reason_zh = "当前未加载本地 ONNX 识别模型包。";
      r.reason_en = "No local ONNX recognition model package is currently configured.";
      r.unlock_tip_zh = "解锁方法：在设置中指定或下载 OpenScopy 本地 V5 识别模型包（models/v5_acc_1024）。";
      r.unlock_tip_en = "How to unlock: select a local OpenScopy ONNX model package directory (e.g. models/v5_acc_1024) from the top bar.";
    }
    rep.recipes.push_back(std::move(r));
  }

  // Recipe 5: Honest Measurement & Scale Bar.
  {
    ActionRecipe r;
    r.action_id = "measure_scale";
    r.title_zh = "一键物理测量 & 微米比例尺";
    r.title_en = "Calibrated Physical Scale Bar (um)";
    if (rep.calibrated) {
      r.tier = ActionTier::kRecommended;
      r.score = 78;
      r.reason_zh = "已绑定物镜物理标定，可在成品画面精确叠加微米比例尺并统计个体体长与游速。";
      r.reason_en = "Objective calibration active; honest micrometer scale bar will be embedded automatically.";
    } else {
      r.tier = ActionTier::kLocked;
      r.score = 20;
      r.reason_zh = "尚未绑定当前物镜标定参数，为防止虚标，暂不输出微米尺寸。";
      r.reason_en = "Uncalibrated objective; scale bar is suppressed to prevent fabricated micrometer claims.";
      r.unlock_tip_zh =
          "解锁方法：点击右上角「物镜标定」，用测微台尺两点拉线（或选择已有物镜档案）即可解锁真实微米测量。";
      r.unlock_tip_en =
          "How to unlock: click Calibration in the top bar and measure two points across a stage micrometer.";
    }
    rep.recipes.push_back(std::move(r));
  }

  std::stable_sort(rep.recipes.begin(), rep.recipes.end(),
                   [](const ActionRecipe& a, const ActionRecipe& b) {
                     if (a.tier != b.tier) return static_cast<int>(a.tier) < static_cast<int>(b.tier);
                     return a.score > b.score;
                   });

  // Build deterministic ordered pipeline plan (Geometry -> Recon -> Parallel ISP || Natural-Color AI).
  {
    OrderedPipelinePlan plan;
    plan.auto_crop_eyepiece = rep.eyepiece_detected;
    plan.enable_visual_isp = true;
    plan.isp_preset = rep.recommended_isp_preset;

    const bool do_stack = likely_focus_sweep;
    const bool do_tl = !do_stack && is_timelapse_candidate;
    const bool do_stab = !do_stack && !do_tl && is_video && (rep.jitter_px >= 2.0);

    if (do_stack) {
      plan.recon_mode = "focus_stack";
      const bool surface_cls =
          std::find(rep.top_classes.begin(), rep.top_classes.end(), "plant_cell_tissue") !=
              rep.top_classes.end() ||
          std::find(rep.top_classes.begin(), rep.top_classes.end(), "crystal_mineral") !=
              rep.top_classes.end();
      plan.stack_fusion_mode = surface_cls ? 1 : 0;
    } else if (do_tl) {
      plan.recon_mode = "timelapse";
      plan.timelapse_mode = is_seq ? "stride" : "window_avg";
      plan.timelapse_stab = is_seq ? "lock" : "smooth";
    } else if (do_stab) {
      plan.recon_mode = "stabilize";
    } else {
      plan.recon_mode = "none";
    }

    plan.enable_ai_recognize = (rep.ml_executed && rep.detected_bio_count > 0);

    if (plan.auto_crop_eyepiece) {
      plan.step_labels_zh.push_back("裁去手机目镜黑圈");
      plan.step_labels_en.push_back("Auto-crop eyepiece black border");
    }
    if (plan.recon_mode == "focus_stack") {
      plan.step_labels_zh.push_back("扫焦合成全焦面大图");
      plan.step_labels_en.push_back("Fuse Z-sweep all-in-focus image");
    } else if (plan.recon_mode == "timelapse") {
      plan.step_labels_zh.push_back("去闪烁防漂移延时浓缩");
      plan.step_labels_en.push_back("Condense deflickered stabilized time-lapse");
    } else if (plan.recon_mode == "stabilize") {
      plan.step_labels_zh.push_back("活体画面相位防抖稳像");
      plan.step_labels_en.push_back("Phase-correlation video stabilization");
    }
    if (plan.isp_preset == "darkfield") {
      plan.step_labels_zh.push_back("暗场护黑降噪显影");
      plan.step_labels_en.push_back("Darkfield black-floor denoise & grading");
    } else if (plan.isp_preset == "pseudo_phase") {
      plan.step_labels_zh.push_back("伪相衬浮雕对比显影");
      plan.step_labels_en.push_back("Pseudo-phase local contrast enhancement");
    } else {
      plan.step_labels_zh.push_back("明场平场与白平衡显影");
      plan.step_labels_en.push_back("Brightfield flat-field & Global 3A grading");
    }
    if (plan.enable_ai_recognize) {
      plan.step_labels_zh.push_back("原始色度 AI 物种识别");
      plan.step_labels_en.push_back("Natural-color AI specimen tracking");
    }
    if (rep.calibrated) {
      plan.step_labels_zh.push_back("叠加真实微米比例尺");
      plan.step_labels_en.push_back("Overlay calibrated um scale bar");
    }

    std::ostringstream ps, ps_en;
    ps << "推荐按序执行 " << plan.step_labels_zh.size() << " 步：";
    ps_en << "Recommended " << plan.step_labels_en.size() << "-step pipeline: ";
    for (size_t i = 0; i < plan.step_labels_zh.size(); ++i) {
      if (i) ps << " → ";
      ps << (i + 1) << ". " << plan.step_labels_zh[i];
    }
    for (size_t i = 0; i < plan.step_labels_en.size(); ++i) {
      if (i) ps_en << " -> ";
      ps_en << (i + 1) << ". " << plan.step_labels_en[i];
    }
    plan.plan_summary_zh = ps.str();
    plan.plan_summary_en = ps_en.str();
    rep.pipeline_plan = std::move(plan);
  }

  // Plain-language one-sentence summary for beginners.
  {
    std::ostringstream s, s_en;
    if (is_seq) {
      s << "已导入 " << rep.frame_count << " 帧显微图像序列";
      s_en << "Imported " << rep.frame_count << "-frame microscopy image sequence";
    } else if (is_video) {
      s << "已导入 " << rep.width << "×" << rep.height << " 显微视频（" << std::fixed
        << std::setprecision(1) << rep.duration_sec << " 秒）";
      s_en << "Imported " << rep.width << "x" << rep.height << " microscopy video ("
           << std::fixed << std::setprecision(1) << rep.duration_sec << " s)";
    } else {
      s << "已导入 " << rep.width << "×" << rep.height << " 显微照片";
      s_en << "Imported " << rep.width << "x" << rep.height << " microscopy image";
    }
    if (!rep.top_classes_zh.empty()) {
      s << "，疑似拍到 " << rep.top_classes_zh[0];
      if (rep.top_classes_zh.size() > 1) s << "、" << rep.top_classes_zh[1];
    }
    if (!rep.top_classes.empty()) {
      s_en << ", candidate: " << rep.top_classes[0];
      if (rep.top_classes.size() > 1) s_en << " / " << rep.top_classes[1];
    }
    if (rep.eyepiece_detected) {
      s << "，含手机目镜黑圈";
      s_en << ", circular eyepiece border";
    }
    if (rep.is_darkfield) {
      s << "（暗场/偏振光路）";
      s_en << " (darkfield/polarized)";
    }
    if (!rep.recipes.empty() && rep.recipes[0].tier == ActionTier::kRecommended) {
      s << "；最推荐先做「" << rep.recipes[0].title_zh << "」。";
      s_en << "; recommended: " << rep.recipes[0].title_en << ".";
    } else {
      s << "。";
      s_en << ".";
    }
    rep.summary_zh = s.str();
    rep.summary_en = s_en.str();
  }

  // Generate instant keyframe preview thumbnails (< 100 ms) for UI side-by-side comparison.
  if (!opts.preview_dir.empty()) {
    const auto pdir = Utf8Path(opts.preview_dir);
    std::error_code ec;
    std::filesystem::create_directories(pdir, ec);
    const cv::Mat& raw_k = roi_frames[best_key_idx];
    const auto p_raw = pdir / "preview_raw.png";
    const auto p_enh = pdir / "preview_enhanced.png";
    cv::imwrite(PathToUtf8(p_raw), raw_k);
    rep.preview_raw_path = PathToUtf8(p_raw);

    MicroIsp isp;
    MicroIspConfig enh_cfg =
        MicroIspConfig::FromPreset(MicroIspConfig::ParsePreset(rep.recommended_isp_preset));
    isp.SetGlobal3A(g3a);
    cv::Mat enh_k = isp.ProcessFrame(raw_k, enh_cfg);
    cv::imwrite(PathToUtf8(p_enh), enh_k);
    rep.preview_enhanced_path = PathToUtf8(p_enh);

    if (rep.ml_executed && !key_dets.empty()) {
      const auto p_ann = pdir / "preview_annotated.png";
      cv::imwrite(PathToUtf8(p_ann), pipe->DrawAnnotations(enh_k, key_dets, key_infer_ms, -1));
      rep.preview_annotated_path = PathToUtf8(p_ann);
    }
  }

  rep.elapsed_ms = std::chrono::duration<double, std::milli>(
                       std::chrono::steady_clock::now() - t_start)
                       .count();
  rep.ok = true;
  return rep;
}

}  // namespace openscopy
