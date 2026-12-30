#include <algorithm>
#include <array>
#include <chrono>
#include <filesystem>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <memory>
#include <string>
#include <thread>
#include <vector>

#include <opencv2/imgcodecs.hpp>
#include <opencv2/imgproc.hpp>
#include <opencv2/videoio.hpp>

#include "openscopy/focus_stacker.h"
#include "openscopy/frame_source.h"
#include "openscopy/live_stabilizer.h"
#include "openscopy/media_advisor.h"
#include "openscopy/micro_isp.h"
#include "openscopy/micro_recognizer.h"
#include "openscopy/openscopy_c_api.h"
#include "openscopy/scale_bar.h"
#include "openscopy/timelapse_engine.h"

namespace {

void PrintUsage() {
  std::cout
      << "openscopy_cli - High-performance C++20 Microscopy Video & Image Engine\n"
      << "Usage:\n"
      << "  openscopy_cli inspect --input <video>\n"
      << "  openscopy_cli advise  --input <video_or_img_or_seq> [--model <dir>]\n"
      << "                        [--um-per-px 0.0] [--preview-dir <dir>] [--json <out.json>] [--device auto|gpu|cpu]\n"
      << "  openscopy_cli stack   --input <video> --out <out.png> [--compare <cmp.png>]\n"
      << "                        [--max-frames 25] [--fusion pmax|dmap] [--no-align] [--no-micro-align]\n"
      << "                        [--no-crop] [--dump-dir <dir>] [--um-per-px 0.0] [--objective 40x]\n"
      << "  openscopy_cli enhance --input <video> --out <out.mp4> [--preview <cmp.png>]\n"
      << "                        [--preset brightfield|pseudo_phase|darkfield|rheinberg|gfp]\n"
      << "                        [--no-dpc] [--no-lsc] [--no-cac] [--no-ae] [--no-awb]\n"
      << "                        [--no-texture] [--no-chroma] [--no-global-3a]\n"
      << "                        [--dump-stages <dir>] [--dump-frame 15]\n"
      << "                        [--blind-flat] [--flat-ref <img.png>] [--auto-crop] [--awb]\n"
      << "                        [--stabilize] [--peaking] [--timelapse 1] [--max-frames 0]\n"
      << "                        [--um-per-px 0.0] [--objective 40x] [--illum Darkfield]\n"
      << "  openscopy_cli timelapse --input <video_or_seq_dir> --out <out.mp4> [--preview <cmp.png>]\n"
      << "                          [--mode stride|window_avg|adaptive] [--target-sec 10] [--fps 24]\n"
      << "                          [--interval-sec 0] [--avg-frames 4] [--no-deflicker] [--no-color-smooth]\n"
      << "                          [--stab lock|smooth|off] [--stab-window 25] [--color-window 31]\n"
      << "                          [--zoom-start 1.0] [--zoom-end 1.0] [--zoom-anchor 0.5,0.5] [--linear-zoom]\n"
      << "                          [--auto-crop] [--blind-flat] [--awb] [--no-hud] [--dump-dir <dir>]\n"
      << "                          [--um-per-px 0.0] [--objective 20x] [--illum Phase]\n"
      << "  openscopy_cli recognize --model <dir> --input <img|dir|video> --out <dir>\n"
      << "                          [--device auto|gpu|cpu] [--conf <f>] [--track] [--live-sim]\n"
      << "                          [--stride 1] [--max-frames 0] [--um-per-px 0.0]\n"
      << "  openscopy_cli bench   --input <video> [--frames 120] [--preset brightfield|pseudo_phase|darkfield]\n"
      << "                        [--blind-flat] [--peaking] [--stabilize]\n"
      << "                        [--with-recognize --model <dir> --device auto|gpu|cpu --live-sim]\n"
      << "  openscopy_cli compare --before <img|video|seq_dir> --after <img|video> --out <out.png|out.mp4>\n"
      << "                        [--left-label Original] [--right-label OpenScopy] [--auto-crop-left]\n"
      << "                        [--um-per-px 0.0] [--objective 40x] [--illum Brightfield]\n"
      << "  openscopy_cli export-tiff --input <img> --out <out.tif> [--um-per-px 0.0]\n"
      << "                            [--objective 40x] [--illum Brightfield] [--burn-scale-bar]\n";
}

std::string GetArg(int argc, char** argv, const std::string& key, const std::string& def = "") {
  for (int i = 1; i + 1 < argc; ++i) {
    if (key == argv[i]) return argv[i + 1];
  }
  return def;
}

bool HasFlag(int argc, char** argv, const std::string& flag) {
  for (int i = 1; i < argc; ++i) {
    if (flag == argv[i]) return true;
  }
  return false;
}

cv::Mat MakeSideBySide(const cv::Mat& left, const cv::Mat& right,
                       const std::string& left_label, const std::string& right_label) {
  cv::Mat l = left.clone();
  cv::Mat r = right.clone();
  if (l.size() != r.size()) {
    const int target_h = std::max(l.rows, r.rows);
    auto fit_h = [&](cv::Mat& m) {
      if (m.rows != target_h) {
        const double s = static_cast<double>(target_h) / static_cast<double>(m.rows);
        cv::resize(m, m, cv::Size(static_cast<int>(std::round(m.cols * s)), target_h), 0, 0,
                   cv::INTER_LINEAR);
      }
    };
    fit_h(l);
    fit_h(r);
  }
  auto make_panel = [](const cv::Mat& m, const std::string& text) {
    const int bar_h = 34;
    cv::Mat panel(m.rows + bar_h, m.cols, CV_8UC3, cv::Scalar(18, 18, 18));
    m.copyTo(panel(cv::Rect(0, 0, m.cols, m.rows)));
    cv::putText(panel, text, cv::Point(12, m.rows + 23), cv::FONT_HERSHEY_SIMPLEX, 0.58,
                cv::Scalar(240, 240, 240), 1, cv::LINE_AA);
    return panel;
  };
  cv::Mat pl = make_panel(l, left_label);
  cv::Mat pr = make_panel(r, right_label);
  cv::Mat sep(pl.rows, 3, CV_8UC3, cv::Scalar(52, 52, 52));
  cv::Mat combined;
  std::vector<cv::Mat> parts = {pl, sep, pr};
  cv::hconcat(parts, combined);
  return combined;
}

double Percentile(std::vector<double> vals, double p) {
  if (vals.empty()) return 0.0;
  std::sort(vals.begin(), vals.end());
  const size_t idx =
      static_cast<size_t>(std::clamp(p, 0.0, 1.0) * static_cast<double>(vals.size() - 1));
  return vals[idx];
}

int CmdInspect(int argc, char** argv) {
  const std::string input = GetArg(argc, argv, "--input");
  if (input.empty()) {
    std::cerr << "Missing --input\n";
    return 2;
  }
  openscopy::VideoFileSource src(input);
  if (!src.Open()) {
    std::cerr << "Failed to open: " << input << "\n";
    return 1;
  }
  const auto meta = src.Metadata();
  openscopy::FramePacket pkt;
  openscopy::EyepieceCrop crop;
  double min_s = 1e18, max_s = 0.0, sum_s = 0.0;
  int sampled = 0;
  const int stride = std::max(1, static_cast<int>(meta.frame_count / 24));
  int64_t idx = 0;
  std::vector<cv::Mat> lp_frames;
  std::vector<std::array<double, 16>> tile_sharp;
  while (true) {
    if ((idx % stride) != 0) {
      if (!src.SkipFrame()) break;
      ++idx;
      continue;
    }
    if (!src.NextFrame(pkt)) break;
    if (idx == 0) crop = openscopy::MicroIsp::DetectEyepieceCircle(pkt.bgr);
    const double s = openscopy::MicroIsp::ComputeSharpness(pkt.bgr);
    min_s = std::min(min_s, s);
    max_s = std::max(max_s, s);
    sum_s += s;
    ++sampled;

    // Collect downsampled low-pass frames & 4x4 tile sharpness to classify focus-sweep vs live motion.
    cv::Mat small, gray, gray32, lap, lp;
    const double ds = std::min(1.0, 240.0 / static_cast<double>(std::max(pkt.bgr.cols, pkt.bgr.rows)));
    cv::resize(pkt.bgr, small, cv::Size(), ds, ds, cv::INTER_AREA);
    cv::cvtColor(small, gray, cv::COLOR_BGR2GRAY);
    cv::GaussianBlur(gray, lp, cv::Size(11, 11), 3.0);
    lp_frames.push_back(std::move(lp));

    gray.convertTo(gray32, CV_32F);
    cv::Laplacian(gray32, lap, CV_32F, 3);
    std::array<double, 16> ts{};
    const int tw = std::max(4, lap.cols / 4);
    const int th = std::max(4, lap.rows / 4);
    for (int gy = 0; gy < 4; ++gy) {
      for (int gx = 0; gx < 4; ++gx) {
        const int x0 = gx * tw;
        const int y0 = gy * th;
        const int w = (gx == 3) ? (lap.cols - x0) : tw;
        const int h = (gy == 3) ? (lap.rows - y0) : th;
        cv::Scalar m, sd;
        cv::meanStdDev(lap(cv::Rect(x0, y0, w, h)), m, sd);
        ts[gy * 4 + gx] = sd[0] * sd[0];
      }
    }
    tile_sharp.push_back(ts);
    ++idx;
  }
  src.Close();

  // Compute static low-pass drift & potential Z-sweep sharpness gain across 4x4 tiles.
  double max_lp_block_drift = 0.0;
  double z_sweep_gain = 1.0;
  if (lp_frames.size() >= 4) {
    const cv::Mat& ref = lp_frames[lp_frames.size() / 2];
    const int bw = std::max(8, ref.cols / 4);
    const int bh = std::max(8, ref.rows / 4);
    for (const auto& f : lp_frames) {
      cv::Mat d;
      cv::absdiff(ref, f, d);
      for (int by = 0; by < 4; ++by) {
        for (int bx = 0; bx < 4; ++bx) {
          const int x0 = bx * bw;
          const int y0 = by * bh;
          const int w = (bx == 3) ? (d.cols - x0) : bw;
          const int h = (by == 3) ? (d.rows - y0) : bh;
          max_lp_block_drift =
              std::max(max_lp_block_drift, cv::mean(d(cv::Rect(x0, y0, w, h)))[0] / 255.0);
        }
      }
    }

    // Compare sum of per-tile peak sharpness across Z vs the single best global frame.
    double best_global_sum = 0.0;
    for (const auto& ts : tile_sharp) {
      double ssum = 0.0;
      for (double v : ts) ssum += v;
      best_global_sum = std::max(best_global_sum, ssum);
    }
    double per_tile_peak_sum = 0.0;
    for (int b = 0; b < 16; ++b) {
      double pmax = 0.0;
      for (const auto& ts : tile_sharp) pmax = std::max(pmax, ts[b]);
      per_tile_peak_sum += pmax;
    }
    if (best_global_sum > 1e-6) {
      z_sweep_gain = per_tile_peak_sum / best_global_sum;
    }
  }
  const bool likely_focus_sweep = (max_lp_block_drift < 0.065 && z_sweep_gain >= 1.30);

  std::cout << "Video: " << input << "\n"
            << "  Resolution : " << meta.width << "x" << meta.height << "\n"
            << "  FPS        : " << std::fixed << std::setprecision(2) << meta.fps << "\n"
            << "  Frames     : " << meta.frame_count << "\n"
            << "  Eyepiece   : "
            << (crop.valid ? ("detected roi=" + std::to_string(crop.roi.width) + "x" +
                              std::to_string(crop.roi.height))
                           : "none (full frame)")
            << "\n"
            << "  Sharpness  : min=" << min_s << " mean=" << (sampled ? sum_s / sampled : 0.0)
            << " max=" << max_s << " (sampled " << sampled << " frames)\n"
            << "  FocusSweep : " << (likely_focus_sweep ? "YES" : "NO")
            << " (lp_drift=" << std::setprecision(3) << max_lp_block_drift
            << ", z_gain=" << std::setprecision(2) << z_sweep_gain << "x)\n";
  return 0;
}

int CmdStack(int argc, char** argv) {
  const std::string input = GetArg(argc, argv, "--input");
  const std::string out = GetArg(argc, argv, "--out");
  const std::string cmp = GetArg(argc, argv, "--compare");
  if (input.empty() || out.empty()) {
    std::cerr << "Missing --input or --out\n";
    return 2;
  }

  openscopy::FocusStackConfig cfg;
  const std::string mf = GetArg(argc, argv, "--max-frames");
  if (!mf.empty()) cfg.max_frames = std::stoi(mf);
  if (HasFlag(argc, argv, "--no-align")) cfg.align_frames = false;
  if (HasFlag(argc, argv, "--no-micro-align")) cfg.enable_micro_motion_compensation = false;
  if (HasFlag(argc, argv, "--no-crop")) cfg.auto_crop_valid_roi = false;
  const std::string fusion = GetArg(argc, argv, "--fusion", "pmax");
  cfg.fusion_mode = (fusion == "dmap") ? openscopy::FusionMode::kDMap : openscopy::FusionMode::kPMax;
  const std::string max_res = GetArg(argc, argv, "--max-residual");
  if (!max_res.empty()) cfg.max_alignment_residual = std::stod(max_res);
  cfg.debug_dump_dir = GetArg(argc, argv, "--dump-dir");

  openscopy::CalibrationProfile cal;
  const std::string ump = GetArg(argc, argv, "--um-per-px");
  if (!ump.empty()) cal.um_per_pixel = std::stod(ump);
  cal.objective_label = GetArg(argc, argv, "--objective");
  cal.illumination_label = GetArg(argc, argv, "--illum");

  auto res = openscopy::FocusStacker::StackVideo(input, cfg);
  if (res.fused_bgr.empty()) {
    std::cerr << "Stack failed: " << res.note << "\n";
    return 1;
  }

  cv::Mat final_img = openscopy::ScaleBar::DrawOverlay(res.fused_bgr, cal);
  if (!cv::imwrite(out, final_img)) {
    std::cerr << "Failed to write output: " << out << "\n";
    return 1;
  }
  if (!cmp.empty()) {
    cv::Mat side = MakeSideBySide(res.best_single_bgr, final_img, "Best Single Frame",
                                  res.fallback_triggered ? "Fallback (Motion)" : "Focus Stacked");
    cv::imwrite(cmp, side);
  }

  std::cout << "Stack Complete (" << (cfg.fusion_mode == openscopy::FusionMode::kDMap ? "DMap" : "PMax") << "):\n"
            << "  Frames read      : " << res.total_frames_read << " (blur dropped=" << res.blur_frames_dropped << ")\n"
            << "  Keyframes fused  : " << res.keyframes_selected << "\n"
            << "  Motion lock area : " << std::fixed << std::setprecision(1)
            << (res.motion_locked_ratio * 100.0) << "%\n"
            << "  Valid ROI        : " << res.valid_roi.width << "x" << res.valid_roi.height << "\n"
            << "  Fallback trigger : " << (res.fallback_triggered ? "YES" : "NO") << "\n"
            << "  Best single sharp: " << std::setprecision(2) << res.sharpness_best_single << "\n"
            << "  Stacked sharp    : " << res.sharpness_stacked << "\n"
            << "  Sharpness gain   : " << res.sharpness_gain << "x\n"
            << "  Elapsed          : " << res.elapsed_ms << " ms\n";
  if (!res.note.empty()) std::cout << "  Note             : " << res.note << "\n";
  return 0;
}

bool OpenVideoWriterAuto(cv::VideoWriter& writer, const std::string& path, double fps,
                         const cv::Size& size) {
  // Prefer hardware H.264 on Windows Media Foundation, then fall back cleanly.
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

int CmdEnhance(int argc, char** argv) {
  const std::string input = GetArg(argc, argv, "--input");
  const std::string out = GetArg(argc, argv, "--out");
  const std::string preview = GetArg(argc, argv, "--preview");
  if (input.empty() || out.empty()) {
    std::cerr << "Missing --input or --out\n";
    return 2;
  }

  openscopy::VideoFileSource src(input);
  if (!src.Open()) {
    std::cerr << "Failed to open: " << input << "\n";
    return 1;
  }

  const std::string preset_str = GetArg(argc, argv, "--preset");
  const std::string dump_stages_dir = GetArg(argc, argv, "--dump-stages");
  const int dump_frame_idx = std::stoi(GetArg(argc, argv, "--dump-frame", "15"));
  const bool use_preset_isp = !preset_str.empty() || !dump_stages_dir.empty();

  openscopy::MicroIsp isp;
  openscopy::IspConfig isp_cfg;
  isp_cfg.enable_blind_flat_field = HasFlag(argc, argv, "--blind-flat");
  isp_cfg.enable_auto_white_balance = HasFlag(argc, argv, "--awb");
  isp_cfg.enable_darkfield_denoise = HasFlag(argc, argv, "--darkfield");
  isp_cfg.enable_focus_peaking = HasFlag(argc, argv, "--peaking");

  openscopy::MicroIspConfig micro_cfg = openscopy::MicroIspConfig::FromPreset(
      preset_str.empty() ? openscopy::IspPreset::kBrightfieldClean
                         : openscopy::MicroIspConfig::ParsePreset(preset_str));
  if (use_preset_isp) {
    if (HasFlag(argc, argv, "--no-dpc")) micro_cfg.enable_dpc = false;
    if (HasFlag(argc, argv, "--no-lsc")) micro_cfg.enable_lsc = false;
    if (HasFlag(argc, argv, "--no-cac")) micro_cfg.enable_cac = false;
    if (HasFlag(argc, argv, "--no-ae")) micro_cfg.enable_ae = false;
    if (HasFlag(argc, argv, "--no-awb")) micro_cfg.enable_awb = false;
    if (HasFlag(argc, argv, "--no-texture")) {
      micro_cfg.highlights = 0.0f;
      micro_cfg.shadows = 0.0f;
      micro_cfg.clarity = 0.0f;
      micro_cfg.luma_denoise_strength = 0.0f;
      micro_cfg.enable_pseudo_phase = false;
    }
    if (HasFlag(argc, argv, "--no-chroma")) {
      micro_cfg.vibrance = 0.0f;
      micro_cfg.saturation = 0.0f;
      micro_cfg.chroma_denoise_strength = 0.0f;
      micro_cfg.enable_darkfield_black_floor = false;
    }
    if (HasFlag(argc, argv, "--no-global-3a")) micro_cfg.global_3a_lock = false;
    if (HasFlag(argc, argv, "--peaking")) micro_cfg.enable_focus_peaking = true;
  }

  const std::string flat_ref = GetArg(argc, argv, "--flat-ref");
  if (!flat_ref.empty()) {
    cv::Mat ref = cv::imread(flat_ref, cv::IMREAD_COLOR);
    std::string err;
    if (ref.empty() || !isp.SetFlatFieldReference(ref, &err)) {
      std::cerr << "Invalid flat reference: " << err << "\n";
      return 1;
    }
    if (use_preset_isp) micro_cfg.enable_lsc = true;
  }

  const bool auto_crop = HasFlag(argc, argv, "--auto-crop");
  const bool stabilize = HasFlag(argc, argv, "--stabilize");
  const int stride = std::max(1, std::stoi(GetArg(argc, argv, "--timelapse", "1")));
  const int max_frames = std::stoi(GetArg(argc, argv, "--max-frames", "0"));

  // Detect eyepiece crop BEFORE Global 3A so blind LSC & AE/AWB never measure black outer borders.
  openscopy::EyepieceCrop crop;
  if (auto_crop) {
    openscopy::VideoFileSource probe_src(input);
    openscopy::FramePacket first_pkt;
    if (probe_src.Open() && probe_src.NextFrame(first_pkt)) {
      crop = openscopy::MicroIsp::DetectEyepieceCircle(first_pkt.bgr);
    }
    probe_src.Close();
  }

  if (use_preset_isp && micro_cfg.global_3a_lock) {
    const auto g3a = openscopy::MicroIsp::EstimateGlobal3A(
        input, micro_cfg, 28, crop.valid ? crop.roi : cv::Rect{});
    isp.SetGlobal3A(g3a);
  }

  openscopy::CalibrationProfile cal;
  const std::string ump = GetArg(argc, argv, "--um-per-px");
  if (!ump.empty()) cal.um_per_pixel = std::stod(ump);
  cal.objective_label = GetArg(argc, argv, "--objective");
  cal.illumination_label = GetArg(argc, argv, "--illum");

  openscopy::LiveStabilizer stab;
  cv::VideoWriter writer;
  const auto meta = src.Metadata();
  std::vector<double> proc_ms;
  std::vector<double> stage_sum_ms;
  std::vector<std::string> stage_names;
  openscopy::FramePacket pkt;
  int processed = 0;
  bool preview_saved = false;
  bool dumped_stages = false;

  while (src.NextFrame(pkt)) {
    if ((pkt.index % stride) != 0) continue;
    if (max_frames > 0 && processed >= max_frames) break;

    const cv::Mat raw_orig = pkt.bgr;
    const auto t0 = std::chrono::steady_clock::now();

    cv::Mat frame = raw_orig;
    if (processed == 0 && auto_crop) {
      crop = openscopy::MicroIsp::DetectEyepieceCircle(frame);
    }
    if (crop.valid) frame = openscopy::MicroIsp::CropFrame(frame, crop);
    const cv::Mat pre_isp = frame;

    if (use_preset_isp) {
      openscopy::MicroIspConfig fcfg = micro_cfg;
      const bool dump_now =
          !dump_stages_dir.empty() && !dumped_stages &&
          processed >= std::min(dump_frame_idx, std::max(0, max_frames > 0 ? max_frames - 1 : dump_frame_idx));
      if (dump_now) {
        fcfg.debug_dump_dir = dump_stages_dir;
        dumped_stages = true;
      }
      openscopy::IspRunReport rep;
      frame = isp.ProcessFrame(frame, fcfg, &rep);
      if (stage_sum_ms.empty()) {
        stage_sum_ms.assign(rep.stage_timings.size(), 0.0);
        for (const auto& st : rep.stage_timings) stage_names.push_back(st.name);
      }
      if (!dump_now) {
        for (size_t i = 0; i < rep.stage_timings.size() && i < stage_sum_ms.size(); ++i) {
          stage_sum_ms[i] += rep.stage_timings[i].elapsed_ms;
        }
      }
    } else {
      frame = isp.Process(frame, isp_cfg);
    }

    openscopy::CalibrationProfile frame_cal = cal;
    if (stabilize) {
      auto sf = stab.Process(frame);
      frame = std::move(sf.bgr);
      frame_cal.zoom_factor = sf.zoom_factor;
    }
    frame = openscopy::ScaleBar::DrawOverlay(frame, frame_cal);

    const double dt =
        std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
    if (!(use_preset_isp && !dump_stages_dir.empty() && processed == dump_frame_idx)) {
      proc_ms.push_back(dt);
    }

    if (!writer.isOpened()) {
      if (!OpenVideoWriterAuto(writer, out, meta.fps, frame.size())) {
        std::cerr << "Failed to open VideoWriter: " << out << "\n";
        return 1;
      }
    }
    writer.write(frame);

    const int preview_target =
        (max_frames > 0) ? std::min(dump_frame_idx, max_frames - 1) : dump_frame_idx;
    if (!preview.empty() && !preview_saved && processed >= preview_target) {
      const std::string rlabel =
          use_preset_isp ? ("MicroISP (" + (preset_str.empty() ? "brightfield" : preset_str) + ")")
                         : "Enhanced Frame";
      cv::imwrite(preview, MakeSideBySide(crop.valid ? pre_isp : raw_orig, frame, "Original Frame", rlabel));
      preview_saved = true;
    }
    ++processed;
  }
  src.Close();
  if (writer.isOpened()) writer.release();

  double sum_ms = 0.0;
  for (double v : proc_ms) sum_ms += v;
  std::cout << "Enhance Complete (" << (use_preset_isp ? ("MicroISP:" + (preset_str.empty() ? "brightfield" : preset_str)) : "Legacy") << "):\n"
            << "  Frames processed : " << processed << "\n"
            << "  Eyepiece crop    : " << (crop.valid ? "YES" : "NO") << "\n"
            << "  Frame time P50   : " << std::fixed << std::setprecision(2)
            << Percentile(proc_ms, 0.50) << " ms\n"
            << "  Frame time P95   : " << Percentile(proc_ms, 0.95) << " ms\n"
            << "  Compute FPS      : " << (sum_ms > 0.0 ? (proc_ms.size() * 1000.0 / sum_ms) : 0.0)
            << " fps\n";
  if (use_preset_isp) {
    const auto& g3a = isp.GetGlobal3A();
    if (g3a.valid) {
      std::cout << "  Global 3A        : darkfield=" << (g3a.is_darkfield ? "YES" : "NO")
                << " ae=" << std::setprecision(2) << g3a.ae_gain
                << " awb=(" << g3a.awb_gains[2] << "," << g3a.awb_gains[1] << "," << g3a.awb_gains[0] << ")"
                << " cac_r/b=(" << std::setprecision(4) << g3a.cac_r_scale << "," << g3a.cac_b_scale << ")\n";
    }
    const int timed_n = std::max(1, processed - (dumped_stages ? 1 : 0));
    if (!stage_names.empty()) {
      std::cout << "  Stage avg (ms)   :";
      for (size_t i = 0; i < stage_names.size(); ++i) {
        std::cout << " " << stage_names[i] << "=" << std::setprecision(2)
                  << (stage_sum_ms[i] / timed_n);
      }
      std::cout << "\n";
    }
  }
  return 0;
}

int CmdTimelapse(int argc, char** argv) {
  const std::string input = GetArg(argc, argv, "--input");
  const std::string out = GetArg(argc, argv, "--out");
  if (input.empty() || out.empty()) {
    std::cerr << "Missing --input or --out\n";
    return 2;
  }

  openscopy::TimelapseConfig cfg;
  const std::string mode = GetArg(argc, argv, "--mode", "window_avg");
  if (mode == "stride") cfg.sampling_mode = openscopy::TimelapseSamplingMode::kStride;
  else if (mode == "adaptive") cfg.sampling_mode = openscopy::TimelapseSamplingMode::kAdaptive;
  else cfg.sampling_mode = openscopy::TimelapseSamplingMode::kWindowAvg;

  cfg.target_duration_sec = std::stod(GetArg(argc, argv, "--target-sec", "10.0"));
  cfg.output_fps = std::stod(GetArg(argc, argv, "--fps", "24.0"));
  cfg.capture_interval_sec = std::stod(GetArg(argc, argv, "--interval-sec", "0.0"));
  cfg.window_avg_frames = std::stoi(GetArg(argc, argv, "--avg-frames", "4"));
  if (HasFlag(argc, argv, "--no-deflicker")) cfg.enable_deflicker = false;
  if (HasFlag(argc, argv, "--no-color-smooth")) cfg.enable_color_smooth = false;
  if (HasFlag(argc, argv, "--no-drift-lock")) {
    cfg.enable_drift_lock = false;
    cfg.stab_mode = openscopy::TimelapseStabMode::kOff;
  }
  const std::string stab = GetArg(argc, argv, "--stab", "lock");
  if (stab == "off") {
    cfg.enable_drift_lock = false;
    cfg.stab_mode = openscopy::TimelapseStabMode::kOff;
  } else if (stab == "smooth") {
    cfg.stab_mode = openscopy::TimelapseStabMode::kSmoothPath;
  } else {
    cfg.stab_mode = openscopy::TimelapseStabMode::kLock;
  }
  cfg.stab_smooth_window = std::stoi(GetArg(argc, argv, "--stab-window", "25"));
  cfg.color_smooth_window = std::stoi(GetArg(argc, argv, "--color-window", "31"));
  cfg.zoom_start = std::stod(GetArg(argc, argv, "--zoom-start", "1.0"));
  cfg.zoom_end = std::stod(GetArg(argc, argv, "--zoom-end", "1.0"));
  if (HasFlag(argc, argv, "--linear-zoom")) cfg.zoom_ease_in_out = false;
  const std::string anchor = GetArg(argc, argv, "--zoom-anchor");
  const auto comma = anchor.find(',');
  if (comma != std::string::npos) {
    cfg.zoom_anchor_x = std::stod(anchor.substr(0, comma));
    cfg.zoom_anchor_y = std::stod(anchor.substr(comma + 1));
  }
  if (HasFlag(argc, argv, "--auto-crop")) cfg.enable_auto_crop_eyepiece = true;
  if (HasFlag(argc, argv, "--blind-flat")) cfg.enable_blind_flat_field = true;
  if (HasFlag(argc, argv, "--awb")) cfg.enable_auto_white_balance = true;
  if (HasFlag(argc, argv, "--no-hud")) cfg.show_timecode_hud = false;

  const std::string ump = GetArg(argc, argv, "--um-per-px");
  if (!ump.empty()) cfg.calibration.um_per_pixel = std::stod(ump);
  cfg.calibration.objective_label = GetArg(argc, argv, "--objective");
  cfg.calibration.illumination_label = GetArg(argc, argv, "--illum");
  cfg.preview_compare_path = GetArg(argc, argv, "--preview");
  cfg.debug_dump_dir = GetArg(argc, argv, "--dump-dir");

  const auto rep = openscopy::TimelapseEngine::ProcessPath(input, out, cfg);
  if (!rep.ok) {
    std::cerr << "Timelapse failed: " << rep.note << "\n";
    return 1;
  }

  std::cout << "Timelapse Complete (" << mode << ", stab=" << stab << "):\n"
            << "  Input frames     : " << rep.input_frames << "\n"
            << "  Output frames    : " << rep.output_frames << " ("
            << std::fixed << std::setprecision(1) << rep.output_duration_sec << "s @ "
            << cfg.output_fps << "fps)\n"
            << "  Physical span    : "
            << openscopy::TimelapseEngine::FormatPhysicalTime(rep.physical_duration_sec,
                                                              rep.physical_duration_sec)
            << " (" << std::setprecision(1) << rep.effective_speedup << "x)\n"
            << "  Flicker (dL*)    : " << std::setprecision(2) << rep.flicker_before << " -> "
            << rep.flicker_after << "\n"
            << "  Color (dChroma)  : " << rep.color_jitter_before << " -> "
            << rep.color_jitter_after << "\n"
            << "  Drift / TrajAcc  : " << std::setprecision(1) << rep.max_drift_px << " px ("
            << std::setprecision(2) << rep.traj_jitter_before << " -> " << rep.traj_jitter_after
            << " px/f^2)\n"
            << "  Zoom range       : " << std::setprecision(3) << rep.min_zoom_factor << "x -> "
            << rep.max_zoom_factor << "x\n"
            << "  Elapsed          : " << std::setprecision(1) << rep.elapsed_ms << " ms\n";
  return 0;
}

openscopy::DevicePreference ParseDevicePref(const std::string& s) {
  if (s == "gpu") return openscopy::DevicePreference::kGpu;
  if (s == "cpu") return openscopy::DevicePreference::kCpu;
  return openscopy::DevicePreference::kAuto;
}

bool IsVideoPath(const std::string& p) {
  std::string ext = std::filesystem::path(p).extension().string();
  std::transform(ext.begin(), ext.end(), ext.begin(),
                 [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
  return ext == ".mp4" || ext == ".mov" || ext == ".avi" || ext == ".mkv" || ext == ".webm";
}

int CmdRecognize(int argc, char** argv) {
  const std::string model = GetArg(argc, argv, "--model");
  const std::string input = GetArg(argc, argv, "--input");
  const std::string out = GetArg(argc, argv, "--out");
  if (model.empty() || input.empty() || out.empty()) {
    std::cerr << "Missing --model, --input, or --out\n";
    return 2;
  }

  openscopy::RecognizeOptions opts;
  opts.device_pref = ParseDevicePref(GetArg(argc, argv, "--device", "auto"));
  const std::string conf_s = GetArg(argc, argv, "--conf");
  if (!conf_s.empty()) opts.conf_override = std::stof(conf_s);
  opts.frame_stride = std::max(1, std::stoi(GetArg(argc, argv, "--stride", "1")));
  opts.max_frames = std::max(0, std::stoi(GetArg(argc, argv, "--max-frames", "0")));
  const std::string ump = GetArg(argc, argv, "--um-per-px");
  if (!ump.empty()) opts.um_per_pixel = std::stod(ump);

  if (HasFlag(argc, argv, "--live-sim") && IsVideoPath(input)) {
    auto pipe = std::make_shared<openscopy::MicroPipeline>();
    std::string err;
    if (pipe->Load(model, opts, &err) != openscopy::PackageStatus::kOk) {
      std::cerr << "Load failed: " << err << "\n";
      return 1;
    }
    openscopy::VideoFileSource src(input);
    if (!src.Open()) {
      std::cerr << "Failed to open video: " << input << "\n";
      return 1;
    }
    const auto meta = src.Metadata();
    std::filesystem::create_directories(out);
    const std::string mp4 = (std::filesystem::path(out) / "live_sim_annotated.mp4").string();
    const double fps = meta.fps > 0.1 ? meta.fps : 30.0;
    cv::VideoWriter writer(mp4, cv::VideoWriter::fourcc('m', 'p', '4', 'v'), fps,
                           cv::Size(meta.width, meta.height));

    openscopy::MicroIsp isp;
    const auto isp_cfg = openscopy::MicroIspConfig::FromPreset(openscopy::IspPreset::kBrightfieldClean);
    openscopy::LiveRecognizeWorker worker;
    worker.Start(pipe, opts.um_per_pixel);

    std::vector<double> main_ms;
    openscopy::FramePacket pkt;
    int count = 0;
    const auto wall_start = std::chrono::steady_clock::now();
    while (src.NextFrame(pkt)) {
      const auto t0 = std::chrono::steady_clock::now();
      const auto obs = worker.LatestSceneObservation();
      if (obs.valid) isp.SetSceneObservation(obs);
      cv::Mat disp = isp.ProcessFrame(pkt.bgr, isp_cfg);
      worker.SubmitFrame(disp, pkt.index, pkt.timestamp_ms);
      const auto dets = worker.LatestDetections();
      main_ms.push_back(
          std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count());
      writer.write(pipe->DrawAnnotations(disp, dets, worker.Stats().avg_infer_ms, count + 1));
      ++count;
      if (opts.max_frames > 0 && count >= opts.max_frames) break;
      // Throttle to real-time playback so the worker sees camera cadence.
      std::this_thread::sleep_until(
          wall_start + std::chrono::microseconds(static_cast<int64_t>(count * 1e6 / fps)));
    }
    worker.Stop();
    writer.release();
    src.Close();

    const auto st = worker.Stats();
    std::cout << "Live-Sim Recognize Complete:\n"
              << "  Provider         : " << st.provider << " (" << pipe->Variant() << ")\n"
              << "  Fallback reason  : " << (st.fallback_reason.empty() ? "none" : st.fallback_reason) << "\n"
              << "  Frames submitted : " << st.frames_submitted << ", inferred: " << st.frames_inferred << "\n"
              << "  Preview main P95 : " << std::fixed << std::setprecision(2)
              << Percentile(main_ms, 0.95) << " ms\n"
              << "  Detect rate      : " << st.detect_fps << " Hz (infer " << st.avg_infer_ms << " ms)\n"
              << "  Output           : " << mp4 << "\n";
    return 0;
  }

  const auto rep = std::filesystem::is_directory(input)
                       ? openscopy::OfflineRecognizeJob::RunImageDir(input, out, model, opts,
                                                                     HasFlag(argc, argv, "--track"))
                       : (IsVideoPath(input)
                              ? openscopy::OfflineRecognizeJob::RunVideo(input, out, model, opts)
                              : openscopy::OfflineRecognizeJob::RunImage(input, out, model, opts));
  if (!rep.ok) {
    std::cerr << "Recognize failed: " << rep.note << "\n";
    return 1;
  }
  std::cout << "Recognize Complete:\n"
            << "  Provider         : " << rep.provider << " (" << rep.variant << ")\n"
            << "  Fallback reason  : " << (rep.fallback_reason.empty() ? "none" : rep.fallback_reason) << "\n"
            << "  Frames processed : " << rep.frames_processed << " | Unique tracks: " << rep.unique_tracks << "\n"
            << "  Avg infer (ms)   : " << std::fixed << std::setprecision(2) << rep.avg_infer_ms
            << " (total elapsed " << rep.elapsed_ms << " ms)\n"
            << "  Class counts     :";
  for (const auto& [k, v] : rep.class_counts) std::cout << " " << k << "=" << v;
  std::cout << "\n";
  return 0;
}

int CmdAdvise(int argc, char** argv) {
  const std::string input = GetArg(argc, argv, "--input");
  if (input.empty()) {
    std::cerr << "Missing --input\n";
    return 2;
  }
  openscopy::MediaAdviseOptions opts;
  opts.model_dir = GetArg(argc, argv, "--model");
  opts.preview_dir = GetArg(argc, argv, "--preview-dir");
  const std::string ump = GetArg(argc, argv, "--um-per-px");
  if (!ump.empty()) opts.um_per_pixel = std::stod(ump);
  opts.device_pref = ParseDevicePref(GetArg(argc, argv, "--device", "auto"));

  const auto rep = openscopy::MediaAdvisor::Analyze(input, opts);
  if (!rep.ok) {
    std::cerr << "Advise failed: " << rep.error << "\n";
    return 1;
  }
  const std::string json_out = GetArg(argc, argv, "--json");
  const std::string json_str = rep.ToJson();
  if (!json_out.empty()) {
    std::ofstream f(json_out, std::ios::binary);
    f << json_str;
  }
  std::cout << json_str;
  return 0;
}

int CmdPipeline(int argc, char** argv) {
  const std::string input = GetArg(argc, argv, "--input");
  const std::string out_dir = GetArg(argc, argv, "--out");
  if (input.empty() || out_dir.empty()) {
    std::cerr << "Missing --input or --out\n";
    return 2;
  }
  const std::string model = GetArg(argc, argv, "--model");
  const std::string ump = GetArg(argc, argv, "--um-per-px");
  const double um_per_px = ump.empty() ? 0.0 : std::stod(ump);

  // If --auto-plan is passed, populate defaults directly from MediaAdvisor.
  os_pipeline_options_t opt{};
  opt.enable_visual_isp = HasFlag(argc, argv, "--no-isp") ? 0 : 1;
  opt.isp_preset = 1;
  opt.enable_global_3a = 1;
  opt.stack_max_frames = std::stoi(GetArg(argc, argv, "--max-frames", "20"));
  opt.timelapse_sampling = 1;
  opt.timelapse_stab_mode = 2;
  opt.timelapse_target_sec = std::stod(GetArg(argc, argv, "--target-sec", "10.0"));
  opt.recognize_stride = std::stoi(GetArg(argc, argv, "--stride", "2"));
  opt.um_per_pixel = um_per_px;
  opt.burn_annotations = HasFlag(argc, argv, "--burn-annotations") ? 1 : 0;

  if (HasFlag(argc, argv, "--auto-plan")) {
    openscopy::MediaAdviseOptions aopts;
    aopts.model_dir = model;
    aopts.um_per_pixel = um_per_px;
    const auto rep = openscopy::MediaAdvisor::Analyze(input, aopts);
    if (rep.ok) {
      opt.auto_crop_eyepiece = rep.pipeline_plan.auto_crop_eyepiece ? 1 : 0;
      if (rep.pipeline_plan.recon_mode == "stabilize") opt.recon_mode = 1;
      else if (rep.pipeline_plan.recon_mode == "focus_stack") opt.recon_mode = 2;
      else if (rep.pipeline_plan.recon_mode == "timelapse") opt.recon_mode = 3;
      opt.stack_fusion_mode = rep.pipeline_plan.stack_fusion_mode;
      opt.isp_preset = static_cast<int32_t>(
          openscopy::MicroIspConfig::ParsePreset(rep.pipeline_plan.isp_preset));
      opt.enable_ai_recognize = rep.pipeline_plan.enable_ai_recognize ? 1 : 0;
    }
  }

  if (HasFlag(argc, argv, "--auto-crop")) opt.auto_crop_eyepiece = 1;
  const std::string recon = GetArg(argc, argv, "--recon");
  if (recon == "none") opt.recon_mode = 0;
  else if (recon == "stabilize") opt.recon_mode = 1;
  else if (recon == "focus_stack") opt.recon_mode = 2;
  else if (recon == "timelapse") opt.recon_mode = 3;

  const std::string preset = GetArg(argc, argv, "--preset");
  if (!preset.empty()) {
    opt.isp_preset = static_cast<int32_t>(openscopy::MicroIspConfig::ParsePreset(preset));
  }

  // Optional Camera-Raw fine-grained Micro-ISP parameter overrides.
  const std::string lsc_s = GetArg(argc, argv, "--lsc");
  const std::string cac_s = GetArg(argc, argv, "--cac");
  const std::string ev_s = GetArg(argc, argv, "--exposure-ev");
  const std::string temp_s = GetArg(argc, argv, "--wb-temp");
  const std::string tint_s = GetArg(argc, argv, "--wb-tint");
  const std::string contrast_s = GetArg(argc, argv, "--contrast");
  const std::string highlights_s = GetArg(argc, argv, "--highlights");
  const std::string shadows_s = GetArg(argc, argv, "--shadows");
  const std::string whites_s = GetArg(argc, argv, "--whites");
  const std::string blacks_s = GetArg(argc, argv, "--blacks");
  const std::string clarity_s = GetArg(argc, argv, "--clarity", GetArg(argc, argv, "--texture"));
  const std::string lnr_s = GetArg(argc, argv, "--luma-nr");
  const std::string cnr_s = GetArg(argc, argv, "--chroma-nr");
  const std::string vib_s = GetArg(argc, argv, "--vibrance");
  const std::string sat_s = GetArg(argc, argv, "--saturation");
  const std::string bf_s = GetArg(argc, argv, "--black-floor");
  const bool has_custom_isp =
      !lsc_s.empty() || !cac_s.empty() || !ev_s.empty() || !temp_s.empty() || !tint_s.empty() ||
      !contrast_s.empty() || !highlights_s.empty() || !shadows_s.empty() || !whites_s.empty() ||
      !blacks_s.empty() || !clarity_s.empty() || !lnr_s.empty() || !cnr_s.empty() ||
      !vib_s.empty() || !sat_s.empty() || !bf_s.empty() ||
      HasFlag(argc, argv, "--pseudo-phase") || HasFlag(argc, argv, "--no-dpc") ||
      HasFlag(argc, argv, "--no-ae") || HasFlag(argc, argv, "--no-awb") ||
      HasFlag(argc, argv, "--no-global-3a") || HasFlag(argc, argv, "--neutral-isp");
  if (has_custom_isp) {
    const int32_t base_preset_id = HasFlag(argc, argv, "--neutral-isp")
                                       ? 0
                                       : std::clamp(opt.isp_preset > 0 ? opt.isp_preset : 1, 1, 5);
    const auto base = openscopy::MicroIspConfig::FromPreset(
        static_cast<openscopy::IspPreset>(base_preset_id));
    os_isp_params_t& ip = opt.isp_params;
    ip.use_custom_params = 1;
    ip.preset = base_preset_id;
    ip.enable_dpc = HasFlag(argc, argv, "--no-dpc") ? 0 : (base.enable_dpc ? 1 : 0);
    ip.lsc_strength = lsc_s.empty() ? base.lsc_strength : std::stof(lsc_s);
    ip.cac_fringe_strength = cac_s.empty() ? base.cac_fringe_strength : std::stof(cac_s);
    ip.enable_ae = HasFlag(argc, argv, "--no-ae") ? 0 : (base.enable_ae ? 1 : 0);
    ip.enable_awb = HasFlag(argc, argv, "--no-awb") ? 0 : (base.enable_awb ? 1 : 0);
    ip.global_3a_lock = HasFlag(argc, argv, "--no-global-3a") ? 0 : 1;
    ip.exposure_ev = ev_s.empty() ? 0.0f : std::stof(ev_s);
    ip.wb_temperature = temp_s.empty() ? 0.0f : std::stof(temp_s);
    ip.wb_tint = tint_s.empty() ? 0.0f : std::stof(tint_s);
    ip.contrast = contrast_s.empty() ? base.contrast : std::stof(contrast_s);
    ip.highlights = highlights_s.empty() ? base.highlights : std::stof(highlights_s);
    ip.shadows = shadows_s.empty() ? base.shadows : std::stof(shadows_s);
    ip.whites = whites_s.empty() ? base.whites : std::stof(whites_s);
    ip.blacks = blacks_s.empty() ? base.blacks : std::stof(blacks_s);
    ip.clarity = clarity_s.empty() ? base.clarity : std::stof(clarity_s);
    ip.enable_pseudo_phase =
        HasFlag(argc, argv, "--pseudo-phase") ? 1 : (base.enable_pseudo_phase ? 1 : 0);
    ip.luma_denoise_strength = lnr_s.empty() ? base.luma_denoise_strength : std::stof(lnr_s);
    ip.chroma_denoise_strength = cnr_s.empty() ? base.chroma_denoise_strength : std::stof(cnr_s);
    ip.vibrance = vib_s.empty() ? base.vibrance : std::stof(vib_s);
    ip.saturation = sat_s.empty() ? base.saturation : std::stof(sat_s);
    ip.enable_darkfield_black_floor =
        !bf_s.empty() ? 1 : (base.enable_darkfield_black_floor ? 1 : 0);
    ip.darkfield_black_floor = bf_s.empty() ? base.darkfield_black_floor : std::stof(bf_s);
  }
  if (HasFlag(argc, argv, "--ai")) opt.enable_ai_recognize = 1;
  const std::string trim_s = GetArg(argc, argv, "--trim-start");
  const std::string trim_e = GetArg(argc, argv, "--trim-end");
  if (!trim_s.empty()) opt.trim_start_sec = std::stod(trim_s);
  if (!trim_e.empty()) opt.trim_end_sec = std::stod(trim_e);

  const std::string obj = GetArg(argc, argv, "--objective");
  const std::string ill = GetArg(argc, argv, "--illum");
  opt.model_dir = model.empty() ? nullptr : model.c_str();
  opt.objective_label = obj.empty() ? nullptr : obj.c_str();
  opt.illumination_label = ill.empty() ? nullptr : ill.c_str();

  std::vector<char> buf(65536, 0);
  int32_t written = 0;
  const os_status_t st =
      os_run_pipeline(input.c_str(), out_dir.c_str(), &opt, nullptr, nullptr, buf.data(),
                      static_cast<int32_t>(buf.size()), &written);
  if (st != OS_OK) {
    std::cerr << "Pipeline failed with status " << static_cast<int>(st) << "\n";
    return 1;
  }
  std::cout << buf.data();
  return 0;
}

int CmdBench(int argc, char** argv) {
  const std::string input = GetArg(argc, argv, "--input");
  if (input.empty()) {
    std::cerr << "Missing --input\n";
    return 2;
  }
  const int max_frames = std::stoi(GetArg(argc, argv, "--frames", "120"));

  openscopy::VideoFileSource src(input);
  if (!src.Open()) {
    std::cerr << "Failed to open: " << input << "\n";
    return 1;
  }

  const std::string preset_str = GetArg(argc, argv, "--preset");
  const bool use_simple = !preset_str.empty();
  const bool with_recognize = HasFlag(argc, argv, "--with-recognize");
  const bool live_sim = HasFlag(argc, argv, "--live-sim");

  std::shared_ptr<openscopy::MicroPipeline> pipe;
  openscopy::LiveRecognizeWorker worker;
  if (with_recognize) {
    const std::string model = GetArg(argc, argv, "--model");
    if (model.empty()) {
      std::cerr << "--with-recognize requires --model\n";
      return 2;
    }
    openscopy::RecognizeOptions ropts;
    ropts.device_pref = ParseDevicePref(GetArg(argc, argv, "--device", "auto"));
    pipe = std::make_shared<openscopy::MicroPipeline>();
    std::string err;
    if (pipe->Load(model, ropts, &err) != openscopy::PackageStatus::kOk) {
      std::cerr << "Failed to load recognizer: " << err << "\n";
      return 1;
    }
    worker.Start(pipe);
  }

  openscopy::MicroIsp isp;
  openscopy::IspConfig cfg;
  cfg.enable_blind_flat_field = HasFlag(argc, argv, "--blind-flat");
  cfg.enable_auto_white_balance = true;
  cfg.enable_focus_peaking = HasFlag(argc, argv, "--peaking");

  openscopy::MicroIspConfig micro_cfg;
  if (use_simple) {
    micro_cfg = openscopy::MicroIspConfig::FromPreset(
        openscopy::MicroIspConfig::ParsePreset(preset_str));
    if (HasFlag(argc, argv, "--peaking")) micro_cfg.enable_focus_peaking = true;
    isp.SetGlobal3A(openscopy::MicroIsp::EstimateGlobal3A(input, micro_cfg));
  }
  const bool stabilize = HasFlag(argc, argv, "--stabilize");

  openscopy::LiveStabilizer stab;
  std::vector<double> times_ms;
  std::vector<double> stage_sum_ms;
  std::vector<std::string> stage_names;
  openscopy::FramePacket pkt;
  int count = 0;
  double acc_sharp = 0.0;
  const auto meta = src.Metadata();
  const double frame_period_ms = 1000.0 / (meta.fps > 0.1 ? meta.fps : 30.0);
  const auto wall_start = std::chrono::steady_clock::now();

  while (count < max_frames && src.NextFrame(pkt)) {
    const auto t0 = std::chrono::steady_clock::now();
    if (with_recognize && use_simple) {
      const auto obs = worker.LatestSceneObservation();
      if (obs.valid) isp.SetSceneObservation(obs);
    }
    cv::Mat out;
    if (use_simple) {
      openscopy::IspRunReport rep;
      out = isp.ProcessFrame(pkt.bgr, micro_cfg, &rep);
      if (stage_sum_ms.empty()) {
        stage_sum_ms.assign(rep.stage_timings.size(), 0.0);
        for (const auto& st : rep.stage_timings) stage_names.push_back(st.name);
      }
      for (size_t i = 0; i < rep.stage_timings.size() && i < stage_sum_ms.size(); ++i) {
        stage_sum_ms[i] += rep.stage_timings[i].elapsed_ms;
      }
    } else {
      out = isp.Process(pkt.bgr, cfg);
    }
    if (stabilize) out = stab.Process(out).bgr;
    if (with_recognize) {
      worker.SubmitFrame(out, pkt.index, pkt.timestamp_ms);
      (void)worker.LatestDetections();
    }
    const double dt =
        std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
    times_ms.push_back(dt);
    acc_sharp += openscopy::MicroIsp::ComputeSharpness(out);
    ++count;
    if (live_sim) {
      const auto target_t =
          wall_start + std::chrono::microseconds(static_cast<int64_t>(count * frame_period_ms * 1000.0));
      if (target_t > std::chrono::steady_clock::now()) std::this_thread::sleep_until(target_t);
    }
  }
  if (with_recognize) worker.Stop();
  src.Close();

  double sum_ms = 0.0;
  for (double v : times_ms) sum_ms += v;
  const double p50 = Percentile(times_ms, 0.50);
  const double p95 = Percentile(times_ms, 0.95);
  const double fps = sum_ms > 0.0 ? (count * 1000.0 / sum_ms) : 0.0;
  std::cout << "Benchmark (" << meta.width << "x" << meta.height << ", " << count << " frames"
            << (use_simple ? (", MicroISP:" + preset_str) : "")
            << (with_recognize ? ", +AsyncRecognize" : "") << "):\n"
            << "  ISP Backend    : " << openscopy::MicroIsp::ActiveBackendName() << "\n"
            << "  P50 frame time : " << std::fixed << std::setprecision(2) << p50 << " ms\n"
            << "  P95 frame time : " << p95 << " ms (budget <= 16.67 ms for 60fps)\n"
            << "  Throughput     : " << fps << " fps\n"
            << "  Mean sharpness : " << (count ? acc_sharp / count : 0.0) << "\n";
  if (use_simple && count > 0 && !stage_names.empty()) {
    std::cout << "  Stage avg (ms) :";
    for (size_t i = 0; i < stage_names.size(); ++i) {
      std::cout << " " << stage_names[i] << "=" << (stage_sum_ms[i] / count);
    }
    std::cout << "\n";
  }
  if (with_recognize) {
    const auto st = worker.Stats();
    std::cout << "  Recognize EP   : " << st.provider << " (" << pipe->Variant() << ")\n"
              << "  Detect rate    : " << st.detect_fps << " Hz (inferred " << st.frames_inferred
              << "/" << st.frames_submitted << ", infer=" << st.avg_infer_ms << " ms)\n";
  }
  return 0;
}

int CmdCompare(int argc, char** argv) {
  const std::string before = GetArg(argc, argv, "--before");
  const std::string after = GetArg(argc, argv, "--after");
  const std::string out = GetArg(argc, argv, "--out");
  if (before.empty() || after.empty() || out.empty()) {
    std::cerr << "Missing --before, --after, or --out\n";
    return 2;
  }
  const std::string l_lbl = GetArg(argc, argv, "--left-label", "Original");
  const std::string r_lbl = GetArg(argc, argv, "--right-label", "OpenScopy");
  const int32_t crop_l = HasFlag(argc, argv, "--auto-crop-left") ? 1 : 0;
  const std::string ump_s = GetArg(argc, argv, "--um-per-px");
  const double ump = ump_s.empty() ? 0.0 : std::stod(ump_s);
  const std::string obj = GetArg(argc, argv, "--objective");
  const std::string illum = GetArg(argc, argv, "--illum");

  const os_status_t st = os_export_side_by_side(
      before.c_str(), after.c_str(), out.c_str(), l_lbl.c_str(), r_lbl.c_str(), crop_l, ump,
      obj.empty() ? nullptr : obj.c_str(), illum.empty() ? nullptr : illum.c_str());
  if (st != OS_OK) {
    std::cerr << "Compare export failed (status=" << static_cast<int>(st) << ")\n";
    return 1;
  }
  std::cout << "Exported comparison: " << out << "\n";
  return 0;
}

int CmdExportTiff(int argc, char** argv) {
  const std::string input = GetArg(argc, argv, "--input");
  const std::string out = GetArg(argc, argv, "--out");
  if (input.empty() || out.empty()) {
    std::cerr << "Missing --input or --out\n";
    return 2;
  }
  const std::string ump_s = GetArg(argc, argv, "--um-per-px");
  const double ump = ump_s.empty() ? 0.0 : std::stod(ump_s);
  const std::string obj = GetArg(argc, argv, "--objective");
  const std::string illum = GetArg(argc, argv, "--illum");
  const int32_t burn = HasFlag(argc, argv, "--burn-scale-bar") ? 1 : 0;

  const os_status_t st = os_export_calibrated_tiff(
      input.c_str(), out.c_str(), ump, obj.empty() ? nullptr : obj.c_str(),
      illum.empty() ? nullptr : illum.c_str(), burn);
  if (st != OS_OK) {
    std::cerr << "TIFF export failed (status=" << static_cast<int>(st) << ")\n";
    return 1;
  }
  std::cout << "Exported calibrated TIFF: " << out << "\n";
  return 0;
}

}  // namespace

int main(int argc, char** argv) {
  if (argc < 2) {
    PrintUsage();
    return 2;
  }
  const std::string cmd = argv[1];
  if (cmd == "inspect") return CmdInspect(argc, argv);
  if (cmd == "advise") return CmdAdvise(argc, argv);
  if (cmd == "pipeline") return CmdPipeline(argc, argv);
  if (cmd == "stack") return CmdStack(argc, argv);
  if (cmd == "enhance") return CmdEnhance(argc, argv);
  if (cmd == "timelapse") return CmdTimelapse(argc, argv);
  if (cmd == "recognize") return CmdRecognize(argc, argv);
  if (cmd == "bench") return CmdBench(argc, argv);
  if (cmd == "compare") return CmdCompare(argc, argv);
  if (cmd == "export-tiff") return CmdExportTiff(argc, argv);
  PrintUsage();
  return 2;
}
