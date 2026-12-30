#include "openscopy/openscopy_c_api.h"

#include <algorithm>
#include <atomic>
#include <cctype>
#include <chrono>
#include <condition_variable>
#include <cstring>
#include <deque>
#include <filesystem>
#include <fstream>
#include <iomanip>
#include <mutex>
#include <sstream>
#include <string>
#include <thread>
#include <vector>

#include <opencv2/imgcodecs.hpp>
#include <opencv2/imgproc.hpp>
#include <opencv2/videoio.hpp>

#include "openscopy/focus_stacker.h"
#include "openscopy/frame_source.h"
#include "openscopy/gpu_accelerator.h"
#include "openscopy/live_stabilizer.h"
#include "openscopy/media_advisor.h"
#include "openscopy/micro_isp.h"
#include "openscopy/micro_recognizer.h"
#include "openscopy/scale_bar.h"
#include "openscopy/timelapse_engine.h"

namespace {

double Percentile(std::vector<double>& vals, double p) {
  if (vals.empty()) return 0.0;
  std::sort(vals.begin(), vals.end());
  const size_t idx =
      static_cast<size_t>(std::clamp(p, 0.0, 1.0) * static_cast<double>(vals.size() - 1));
  return vals[idx];
}

// Bounded FIFO queue for async video pipeline stages; Abort() immediately wakes blocked threads on cancel.
template <typename T>
class BoundedQueue {
 public:
  explicit BoundedQueue(size_t cap) : cap_(std::max<size_t>(1, cap)) {}

  bool Push(T item) {
    std::unique_lock<std::mutex> lk(mtx_);
    cv_space_.wait(lk, [&]() { return q_.size() < cap_ || closed_ || aborted_; });
    if (closed_ || aborted_) return false;
    q_.push_back(std::move(item));
    lk.unlock();
    cv_data_.notify_one();
    return true;
  }

  bool Pop(T& out) {
    std::unique_lock<std::mutex> lk(mtx_);
    cv_data_.wait(lk, [&]() { return !q_.empty() || closed_ || aborted_; });
    if (aborted_ || (closed_ && q_.empty())) return false;
    out = std::move(q_.front());
    q_.pop_front();
    lk.unlock();
    cv_space_.notify_one();
    return true;
  }

  void Close() {
    {
      std::lock_guard<std::mutex> lk(mtx_);
      closed_ = true;
    }
    cv_data_.notify_all();
    cv_space_.notify_all();
  }

  void Abort() {
    {
      std::lock_guard<std::mutex> lk(mtx_);
      aborted_ = true;
      q_.clear();
    }
    cv_data_.notify_all();
    cv_space_.notify_all();
  }

 private:
  size_t cap_;
  std::mutex mtx_;
  std::condition_variable cv_data_;
  std::condition_variable cv_space_;
  std::deque<T> q_;
  bool closed_ = false;
  bool aborted_ = false;
};

}  // namespace

extern "C" {

os_status_t os_stack_video(const char* input_video_path,
                           const char* output_image_path,
                           const os_stack_options_t* options,
                           os_stack_report_t* out_report) {
  return os_stack_video_ex(input_video_path, output_image_path, nullptr, nullptr, options,
                           out_report);
}

os_status_t os_stack_video_ex(const char* input_video_path,
                              const char* output_image_path,
                              const char* output_best_single_path,
                              const char* output_depth_path,
                              const os_stack_options_t* options,
                              os_stack_report_t* out_report) {
  if (!input_video_path || !output_image_path) return OS_ERR_INVALID_ARG;

  openscopy::FocusStackConfig cfg;
  openscopy::CalibrationProfile cal;
  if (options) {
    if (options->max_frames > 0) cfg.max_frames = options->max_frames;
    cfg.align_frames = options->align_frames != 0;
    cfg.fusion_mode =
        (options->fusion_mode == 1) ? openscopy::FusionMode::kDMap : openscopy::FusionMode::kPMax;
    cfg.enable_micro_motion_compensation = options->enable_micro_motion != 0;
    cfg.auto_crop_valid_roi = options->auto_crop_valid_roi != 0;
    if (options->max_alignment_residual > 0.0) {
      cfg.max_alignment_residual = options->max_alignment_residual;
    }
    cal.um_per_pixel = options->um_per_pixel;
    if (options->objective_label) cal.objective_label = options->objective_label;
    if (options->illumination_label) cal.illumination_label = options->illumination_label;
  }

  auto res = openscopy::FocusStacker::StackVideo(input_video_path, cfg);
  if (res.fused_bgr.empty()) return OS_ERR_PROCESSING;

  cv::Mat final_img = openscopy::ScaleBar::DrawOverlay(res.fused_bgr, cal);
  if (!cv::imwrite(output_image_path, final_img)) return OS_ERR_IO;
  if (output_best_single_path && output_best_single_path[0] != '\0' &&
      !res.best_single_bgr.empty()) {
    cv::imwrite(output_best_single_path, res.best_single_bgr);
  }
  if (output_depth_path && output_depth_path[0] != '\0' && !res.depth_map_vis.empty()) {
    cv::imwrite(output_depth_path, res.depth_map_vis);
  }

  if (out_report) {
    out_report->total_frames_read = res.total_frames_read;
    out_report->keyframes_selected = res.keyframes_selected;
    out_report->blur_frames_dropped = res.blur_frames_dropped;
    out_report->fallback_triggered = res.fallback_triggered ? 1 : 0;
    out_report->motion_locked_ratio = res.motion_locked_ratio;
    out_report->sharpness_best_single = res.sharpness_best_single;
    out_report->sharpness_stacked = res.sharpness_stacked;
    out_report->sharpness_gain = res.sharpness_gain;
    out_report->elapsed_ms = res.elapsed_ms;
  }
  return OS_OK;
}

os_status_t os_enhance_video(const char* input_video_path,
                             const char* output_video_path,
                             const os_enhance_options_t* options,
                             os_enhance_report_t* out_report) {
  if (!input_video_path || !output_video_path) return OS_ERR_INVALID_ARG;

  openscopy::VideoFileSource src(input_video_path);
  if (!src.Open()) return OS_ERR_IO;

  openscopy::MicroIsp isp;
  openscopy::IspConfig isp_cfg;
  openscopy::MicroIspConfig micro_cfg;
  bool use_preset_isp = false;
  openscopy::CalibrationProfile cal;
  bool auto_crop = false;
  bool stabilize = false;
  int stride = 1;

  if (options) {
    isp_cfg.enable_blind_flat_field = options->blind_flat_field != 0;
    isp_cfg.enable_auto_white_balance = options->auto_white_balance != 0;
    auto_crop = options->auto_crop_eyepiece != 0;
    stabilize = options->stabilize != 0;
    stride = std::max(1, options->timelapse_stride);
    cal.um_per_pixel = options->um_per_pixel;
    if (options->objective_label) cal.objective_label = options->objective_label;
    if (options->illumination_label) cal.illumination_label = options->illumination_label;

    if (options->isp_preset > 0) {
      use_preset_isp = true;
      micro_cfg = openscopy::MicroIspConfig::FromPreset(
          static_cast<openscopy::IspPreset>(options->isp_preset));
      micro_cfg.global_3a_lock = options->enable_global_3a != 0;
    }

    if (options->flat_ref_path && options->flat_ref_path[0] != '\0') {
      cv::Mat ref = cv::imread(options->flat_ref_path, cv::IMREAD_COLOR);
      if (ref.empty() || !isp.SetFlatFieldReference(ref)) {
        return OS_ERR_INVALID_FLAT_REF;
      }
      if (use_preset_isp) micro_cfg.enable_lsc = true;
    }
  }

  openscopy::LiveStabilizer stab;
  openscopy::EyepieceCrop crop;
  cv::VideoWriter writer;
  const auto meta = src.Metadata();

  std::vector<double> frame_times_ms;
  openscopy::FramePacket pkt;
  int processed = 0;
  int written = 0;

  while (src.NextFrame(pkt)) {
    if ((pkt.index % stride) != 0) continue;
    const auto t0 = std::chrono::steady_clock::now();

    cv::Mat frame = pkt.bgr;
    if (processed == 0) {
      if (auto_crop) {
        crop = openscopy::MicroIsp::DetectEyepieceCircle(frame);
      }
      if (use_preset_isp && micro_cfg.global_3a_lock) {
        isp.SetGlobal3A(openscopy::MicroIsp::EstimateGlobal3A(
            input_video_path, micro_cfg, 28, crop.valid ? crop.roi : cv::Rect{}));
      }
    }
    if (crop.valid) {
      frame = openscopy::MicroIsp::CropFrame(frame, crop);
    }

    frame = use_preset_isp ? isp.ProcessFrame(frame, micro_cfg) : isp.Process(frame, isp_cfg);

    openscopy::CalibrationProfile frame_cal = cal;
    if (stabilize) {
      auto sf = stab.Process(frame);
      frame = std::move(sf.bgr);
      frame_cal.zoom_factor = sf.zoom_factor;
    }

    frame = openscopy::ScaleBar::DrawOverlay(frame, frame_cal);

    if (!writer.isOpened()) {
      const int codecs[] = {
          cv::VideoWriter::fourcc('H', '2', '6', '4'),
          cv::VideoWriter::fourcc('a', 'v', 'c', '1'),
          cv::VideoWriter::fourcc('m', 'p', '4', 'v'),
      };
      bool opened = false;
      for (int fourcc : codecs) {
        if (writer.open(output_video_path, cv::CAP_MSMF, fourcc, meta.fps, frame.size(), true) ||
            writer.open(output_video_path, fourcc, meta.fps, frame.size(), true)) {
          opened = true;
          break;
        }
      }
      if (!opened) return OS_ERR_IO;
    }
    writer.write(frame);
    ++written;

    const double dt =
        std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
    frame_times_ms.push_back(dt);
    ++processed;
  }

  src.Close();
  if (writer.isOpened()) writer.release();

  if (out_report) {
    out_report->frames_processed = processed;
    out_report->frames_written = written;
    out_report->eyepiece_crop_applied = crop.valid ? 1 : 0;
    out_report->p50_frame_ms = Percentile(frame_times_ms, 0.50);
    out_report->p95_frame_ms = Percentile(frame_times_ms, 0.95);
    double sum_ms = 0.0;
    for (double v : frame_times_ms) sum_ms += v;
    out_report->effective_fps = (sum_ms > 0.0) ? (processed * 1000.0 / sum_ms) : 0.0;
  }
  return OS_OK;
}

os_status_t os_build_timelapse(const char* input_path,
                               const char* output_video_path,
                               const os_timelapse_options_t* options,
                               os_timelapse_report_t* out_report) {
  if (!input_path || !output_video_path) return OS_ERR_INVALID_ARG;
  openscopy::TimelapseConfig cfg;
  if (options) {
    if (options->sampling_mode == 0) cfg.sampling_mode = openscopy::TimelapseSamplingMode::kStride;
    else if (options->sampling_mode == 2) cfg.sampling_mode = openscopy::TimelapseSamplingMode::kAdaptive;
    else cfg.sampling_mode = openscopy::TimelapseSamplingMode::kWindowAvg;
    if (options->target_duration_sec > 0.0) cfg.target_duration_sec = options->target_duration_sec;
    if (options->output_fps > 0.0) cfg.output_fps = options->output_fps;
    cfg.capture_interval_sec = options->capture_interval_sec;
    if (options->window_avg_frames > 0) cfg.window_avg_frames = options->window_avg_frames;
    cfg.enable_deflicker = options->enable_deflicker != 0;
    cfg.enable_color_smooth = options->enable_color_smooth != 0;
    cfg.enable_drift_lock = options->enable_drift_lock != 0;
    if (options->stab_mode == 0) cfg.stab_mode = openscopy::TimelapseStabMode::kOff;
    else if (options->stab_mode == 2) cfg.stab_mode = openscopy::TimelapseStabMode::kSmoothPath;
    else cfg.stab_mode = openscopy::TimelapseStabMode::kLock;
    if (options->zoom_start >= 1.0) cfg.zoom_start = options->zoom_start;
    if (options->zoom_end >= 1.0) cfg.zoom_end = options->zoom_end;
    if (options->zoom_anchor_x > 0.0 && options->zoom_anchor_x <= 1.0) {
      cfg.zoom_anchor_x = options->zoom_anchor_x;
    }
    if (options->zoom_anchor_y > 0.0 && options->zoom_anchor_y <= 1.0) {
      cfg.zoom_anchor_y = options->zoom_anchor_y;
    }
    cfg.show_timecode_hud = options->show_timecode_hud != 0;
    cfg.calibration.um_per_pixel = options->um_per_pixel;
    if (options->objective_label) cfg.calibration.objective_label = options->objective_label;
    if (options->illumination_label) cfg.calibration.illumination_label = options->illumination_label;
  }
  const auto rep = openscopy::TimelapseEngine::ProcessPath(input_path, output_video_path, cfg);
  if (!rep.ok) return OS_ERR_PROCESSING;
  if (out_report) {
    out_report->input_frames = rep.input_frames;
    out_report->output_frames = rep.output_frames;
    out_report->physical_duration_sec = rep.physical_duration_sec;
    out_report->effective_speedup = rep.effective_speedup;
    out_report->flicker_before = rep.flicker_before;
    out_report->flicker_after = rep.flicker_after;
    out_report->color_jitter_before = rep.color_jitter_before;
    out_report->color_jitter_after = rep.color_jitter_after;
    out_report->max_drift_px = rep.max_drift_px;
    out_report->traj_jitter_before = rep.traj_jitter_before;
    out_report->traj_jitter_after = rep.traj_jitter_after;
    out_report->elapsed_ms = rep.elapsed_ms;
  }
  return OS_OK;
}

int32_t os_scale_bar_pixels(double um_per_pixel,
                            double zoom_factor,
                            int32_t image_width,
                            double* out_bar_um) {
  openscopy::CalibrationProfile cal;
  cal.um_per_pixel = um_per_pixel;
  cal.zoom_factor = zoom_factor;
  const auto layout = openscopy::ScaleBar::ComputeLayout(cal, image_width);
  if (!layout.valid) return 0;
  if (out_bar_um) *out_bar_um = layout.bar_um;
  return layout.bar_pixels;
}

struct os_recognizer_t {
  openscopy::MicroPipeline pipe;
  openscopy::IoUTracker tracker;
  std::string provider;
  std::string fallback_reason;
  double last_ts_ms = -1.0;
};

static os_status_t MapPackageStatus(openscopy::PackageStatus st) {
  switch (st) {
    case openscopy::PackageStatus::kOk: return OS_OK;
    case openscopy::PackageStatus::kLicenseBlocked: return OS_ERR_LICENSE_BLOCKED;
    case openscopy::PackageStatus::kInvalidManifest:
    case openscopy::PackageStatus::kChecksumMismatch: return OS_ERR_MODEL_PACKAGE;
    default: return OS_ERR_IO;
  }
}

static openscopy::DevicePreference MapDevicePref(int32_t v) {
  if (v == 1) return openscopy::DevicePreference::kGpu;
  if (v == 2) return openscopy::DevicePreference::kCpu;
  return openscopy::DevicePreference::kAuto;
}

os_status_t os_recognizer_create(const char* model_dir,
                                 int32_t device_pref,
                                 os_recognizer_t** out_handle) {
  if (!model_dir || !out_handle) return OS_ERR_INVALID_ARG;
  *out_handle = nullptr;
  if (!openscopy::InferSession::IsOrtEnabled()) return OS_ERR_NOT_SUPPORTED;
  auto handle = std::make_unique<os_recognizer_t>();
  openscopy::RecognizeOptions opts;
  opts.device_pref = MapDevicePref(device_pref);
  const auto st = handle->pipe.Load(model_dir, opts);
  if (st != openscopy::PackageStatus::kOk) return MapPackageStatus(st);
  handle->tracker = handle->pipe.MakeTracker();
  handle->provider = handle->pipe.Provider();
  handle->fallback_reason = handle->pipe.FallbackReason();
  *out_handle = handle.release();
  return OS_OK;
}

const char* os_recognizer_active_provider(const os_recognizer_t* handle) {
  return handle ? handle->provider.c_str() : "None";
}

const char* os_recognizer_fallback_reason(const os_recognizer_t* handle) {
  return handle ? handle->fallback_reason.c_str() : "";
}

const char* os_recognizer_class_name(const os_recognizer_t* handle, int32_t class_id, int32_t zh) {
  return handle ? handle->pipe.ClassName(class_id, zh != 0).c_str() : "";
}

os_status_t os_recognizer_run_bgr(os_recognizer_t* handle,
                                  const uint8_t* bgr_data,
                                  int32_t width,
                                  int32_t height,
                                  int32_t stride_bytes,
                                  int32_t use_tracker,
                                  double timestamp_ms,
                                  double um_per_pixel,
                                  os_specimen_t* out_items,
                                  int32_t capacity,
                                  int32_t* out_count) {
  if (!handle || !bgr_data || width <= 0 || height <= 0 || !out_count) return OS_ERR_INVALID_ARG;
  const size_t step = stride_bytes > 0 ? static_cast<size_t>(stride_bytes) : static_cast<size_t>(width) * 3;
  const cv::Mat bgr(height, width, CV_8UC3, const_cast<uint8_t*>(bgr_data), step);
  double fps = 30.0;
  if (use_tracker) {
    if (handle->last_ts_ms >= 0.0 && timestamp_ms > handle->last_ts_ms) {
      fps = 1000.0 / (timestamp_ms - handle->last_ts_ms);
    }
    handle->last_ts_ms = timestamp_ms;
  }
  std::vector<openscopy::SpecimenDetection> dets;
  const bool ok = handle->pipe.RunFrame(bgr, dets, use_tracker ? &handle->tracker : nullptr, fps,
                                        um_per_pixel);
  // A runtime GPU failure may have switched the session to CPU.
  handle->provider = handle->pipe.Provider();
  handle->fallback_reason = handle->pipe.FallbackReason();
  if (!ok) return OS_ERR_PROCESSING;

  *out_count = static_cast<int32_t>(dets.size());
  const int32_t write_n = (out_items && capacity > 0) ? std::min(*out_count, capacity) : 0;
  for (int32_t i = 0; i < write_n; ++i) {
    const auto& d = dets[i];
    out_items[i] = {static_cast<float>(d.bbox_px.x),       static_cast<float>(d.bbox_px.y),
                    static_cast<float>(d.bbox_px.br().x),  static_cast<float>(d.bbox_px.br().y),
                    d.conf,                                d.margin,
                    static_cast<float>(d.size_um),         static_cast<float>(d.speed_px_s),
                    d.track_id,                            d.class_id};
  }
  return OS_OK;
}

void os_recognizer_destroy(os_recognizer_t* handle) { delete handle; }

os_status_t os_recognize_video(const char* input_video_path,
                               const char* output_dir,
                               const char* model_dir,
                               const os_recognize_options_t* options,
                               os_recognize_report_t* out_report) {
  if (!input_video_path || !output_dir || !model_dir) return OS_ERR_INVALID_ARG;
  if (!openscopy::InferSession::IsOrtEnabled()) return OS_ERR_NOT_SUPPORTED;
  openscopy::RecognizeOptions opts;
  if (options) {
    opts.device_pref = MapDevicePref(options->device_pref);
    if (options->frame_stride > 0) opts.frame_stride = options->frame_stride;
    if (options->max_frames > 0) opts.max_frames = options->max_frames;
    opts.conf_override = options->conf_override;
    opts.um_per_pixel = options->um_per_pixel;
    opts.enforce_commercial_gate = options->enforce_commercial_gate != 0;
  }
  const auto rep =
      openscopy::OfflineRecognizeJob::RunVideo(input_video_path, output_dir, model_dir, opts);
  if (rep.load_status != openscopy::PackageStatus::kOk) return MapPackageStatus(rep.load_status);
  if (!rep.ok) return OS_ERR_PROCESSING;
  if (out_report) {
    out_report->frames_processed = rep.frames_processed;
    out_report->unique_tracks = rep.unique_tracks;
    out_report->avg_infer_ms = rep.avg_infer_ms;
    out_report->elapsed_ms = rep.elapsed_ms;
  }
  return OS_OK;
}

static openscopy::MicroPipeline* AcquireSharedPipelineLocked(
    const std::string& model_dir,
    openscopy::DevicePreference pref,
    std::unique_lock<std::mutex>& out_lk) {
  // Heap-allocated singleton avoids destroying DirectML Ort::Session under Windows DLL_PROCESS_DETACH loader lock.
  struct SharedPipeCache {
    std::mutex mu;
    std::string key;
    std::unique_ptr<openscopy::MicroPipeline> pipe;
  };
  static SharedPipeCache* g_cache = new SharedPipeCache();

  if (!openscopy::InferSession::IsOrtEnabled() || model_dir.empty()) return nullptr;
  out_lk = std::unique_lock<std::mutex>(g_cache->mu);
  const std::string key = model_dir + "|" + std::to_string(static_cast<int>(pref));
  if (key != g_cache->key || !g_cache->pipe || !g_cache->pipe->IsLoaded()) {
    auto p = std::make_unique<openscopy::MicroPipeline>();
    openscopy::RecognizeOptions ropts;
    ropts.device_pref = pref;
    if (p->Load(model_dir, ropts) == openscopy::PackageStatus::kOk) {
      g_cache->pipe = std::move(p);
      g_cache->key = key;
    }
  }
  return (g_cache->pipe && g_cache->pipe->IsLoaded()) ? g_cache->pipe.get() : nullptr;
}

os_status_t os_analyze_media(const char* input_path,
                             const os_advise_options_t* options,
                             char* out_json_utf8,
                             int32_t json_buf_cap,
                             int32_t* out_written_len) {
  if (!input_path || !out_json_utf8 || json_buf_cap <= 0) return OS_ERR_INVALID_ARG;
  try {
    openscopy::MediaAdviseOptions opts;
    if (options) {
      if (options->model_dir) opts.model_dir = options->model_dir;
      if (options->preview_dir) opts.preview_dir = options->preview_dir;
      opts.um_per_pixel = options->um_per_pixel;
      opts.device_pref = MapDevicePref(options->device_pref);
    }

    std::unique_lock<std::mutex> pipe_lk;
    opts.shared_pipeline = AcquireSharedPipelineLocked(opts.model_dir, opts.device_pref, pipe_lk);

    const auto rep = openscopy::MediaAdvisor::Analyze(input_path, opts);
    const std::string json = rep.ToJson();
    const int32_t needed = static_cast<int32_t>(json.size()) + 1;
    if (out_written_len) *out_written_len = needed;
    if (needed > json_buf_cap) return OS_ERR_BUFFER_TOO_SMALL;
    std::memcpy(out_json_utf8, json.data(), json.size());
    out_json_utf8[json.size()] = '\0';
    return rep.ok ? OS_OK : OS_ERR_IO;
  } catch (...) {
    return OS_ERR_PROCESSING;
  }
}

os_status_t os_extract_video_frame_png(const char* video_path,
                                       double normalized_pos,
                                       const char* out_png_path,
                                       int32_t* out_width,
                                       int32_t* out_height,
                                       double* out_duration_sec) {
  if (!video_path || !out_png_path) return OS_ERR_INVALID_ARG;
  cv::VideoCapture cap(video_path);
  if (!cap.isOpened()) return OS_ERR_IO;
  const int64_t total = static_cast<int64_t>(cap.get(cv::CAP_PROP_FRAME_COUNT));
  const double fps = cap.get(cv::CAP_PROP_FPS);
  const double safe_fps = fps > 0.1 ? fps : 30.0;
  if (total > 1) {
    const double clamped = std::clamp(normalized_pos, 0.0, 1.0);
    const int64_t target = static_cast<int64_t>(std::llround(clamped * static_cast<double>(total - 1)));
    cap.set(cv::CAP_PROP_POS_FRAMES, static_cast<double>(target));
  }
  cv::Mat frame;
  if (!cap.read(frame) || frame.empty()) {
    cap.set(cv::CAP_PROP_POS_FRAMES, 0.0);
    if (!cap.read(frame) || frame.empty()) return OS_ERR_IO;
  }
  if (!cv::imwrite(out_png_path, frame)) return OS_ERR_IO;
  if (out_width) *out_width = frame.cols;
  if (out_height) *out_height = frame.rows;
  if (out_duration_sec) *out_duration_sec = total > 0 ? (total / safe_fps) : 0.0;
  return OS_OK;
}

}  // extern "C"

namespace {

namespace fs = std::filesystem;

fs::path Utf8ToPath(const std::string& s) {
  return fs::path(std::u8string(reinterpret_cast<const char8_t*>(s.data()), s.size()));
}

std::string PathToU8(const fs::path& p) {
  const auto u8 = p.u8string();
  return std::string(reinterpret_cast<const char*>(u8.data()), u8.size());
}

std::string EscJsonStr(const std::string& s) {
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

bool IsImageFileExt(const fs::path& p) {
  std::string e = p.extension().string();
  std::transform(e.begin(), e.end(), e.begin(),
                 [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
  return e == ".png" || e == ".jpg" || e == ".jpeg" || e == ".bmp" || e == ".tif" || e == ".tiff" ||
         e == ".webp";
}

bool OpenH264OrFallbackWriter(cv::VideoWriter& writer, const std::string& path, double fps,
                              const cv::Size& sz) {
  const int codecs[] = {
      cv::VideoWriter::fourcc('H', '2', '6', '4'),
      cv::VideoWriter::fourcc('a', 'v', 'c', '1'),
      cv::VideoWriter::fourcc('m', 'p', '4', 'v'),
  };
  const double safe_fps = fps > 0.1 ? fps : 30.0;
  for (int fourcc : codecs) {
    if (writer.open(path, cv::CAP_MSMF, fourcc, safe_fps, sz, true) ||
        writer.open(path, fourcc, safe_fps, sz, true)) {
      return true;
    }
  }
  return false;
}

openscopy::EyepieceCrop ProbeEyepieceCrop(const fs::path& in_path) {
  openscopy::EyepieceCrop crop;
  if (fs::is_directory(in_path)) {
    openscopy::ImageSequenceSource seq(PathToU8(in_path), 60.0);
    openscopy::FramePacket pkt;
    if (seq.Open() && seq.NextFrame(pkt)) crop = openscopy::MicroIsp::DetectEyepieceCircle(pkt.bgr);
    seq.Close();
  } else if (IsImageFileExt(in_path)) {
    cv::Mat img = cv::imread(PathToU8(in_path), cv::IMREAD_COLOR);
    if (!img.empty()) crop = openscopy::MicroIsp::DetectEyepieceCircle(img);
  } else {
    openscopy::VideoFileSource src(PathToU8(in_path));
    openscopy::FramePacket pkt;
    if (src.Open() && src.NextFrame(pkt)) crop = openscopy::MicroIsp::DetectEyepieceCircle(pkt.bgr);
    src.Close();
  }
  return crop;
}

openscopy::EyepieceCrop BuildManualFovCrop(const fs::path& in_path,
                                           const os_pipeline_options_t& opt,
                                           bool align_even) {
  openscopy::EyepieceCrop crop;
  if (opt.use_manual_crop == 0) return crop;
  if (opt.manual_crop_w_norm <= 1e-3 || opt.manual_crop_h_norm <= 1e-3) return crop;

  int w = 0;
  int h = 0;
  if (fs::is_directory(in_path)) {
    openscopy::ImageSequenceSource seq(PathToU8(in_path), 60.0);
    openscopy::FramePacket pkt;
    if (seq.Open() && seq.NextFrame(pkt)) {
      w = pkt.bgr.cols;
      h = pkt.bgr.rows;
    }
    seq.Close();
  } else if (IsImageFileExt(in_path)) {
    cv::Mat img = cv::imread(PathToU8(in_path), cv::IMREAD_COLOR);
    w = img.cols;
    h = img.rows;
  } else {
    openscopy::VideoFileSource src(PathToU8(in_path));
    if (src.Open()) {
      const auto meta = src.Metadata();
      w = meta.width;
      h = meta.height;
    }
    src.Close();
  }
  if (w < 16 || h < 16) return crop;

  const double nx = std::clamp(opt.manual_crop_x_norm, 0.0, 0.99);
  const double ny = std::clamp(opt.manual_crop_y_norm, 0.0, 0.99);
  const double nw = std::clamp(opt.manual_crop_w_norm, 0.01, 1.0 - nx);
  const double nh = std::clamp(opt.manual_crop_h_norm, 0.01, 1.0 - ny);

  int x = std::clamp(static_cast<int>(std::llround(nx * w)), 0, w - 16);
  int y = std::clamp(static_cast<int>(std::llround(ny * h)), 0, h - 16);
  int cw = std::clamp(static_cast<int>(std::llround(nw * w)), 16, w - x);
  int ch = std::clamp(static_cast<int>(std::llround(nh * h)), 16, h - y);

  if (align_even) {
    // Windows Media Foundation H.264 encoder requires even dimensions.
    cw = std::max(16, cw & ~1);
    ch = std::max(16, ch & ~1);
    if (x + cw > w) x = std::max(0, w - cw);
    if (y + ch > h) y = std::max(0, h - ch);
  }

  crop.roi = cv::Rect(x, y, cw, ch);
  crop.center = cv::Point2f(x + cw * 0.5f, y + ch * 0.5f);
  crop.radius = 0.5f * static_cast<float>(std::min(cw, ch));
  crop.valid = (cw < w || ch < h);
  return crop;
}

openscopy::MicroIspConfig BuildMicroIspConfig(int32_t fallback_preset,
                                              int32_t fallback_global_3a,
                                              const os_isp_params_t* p) {
  const int32_t raw_preset =
      (p && p->use_custom_params != 0) ? p->preset : fallback_preset;
  const auto preset_enum =
      static_cast<openscopy::IspPreset>(std::clamp(raw_preset, 0, 5));
  openscopy::MicroIspConfig cfg = openscopy::MicroIspConfig::FromPreset(preset_enum);
  cfg.global_3a_lock = fallback_global_3a != 0;
  if (!p || p->use_custom_params == 0) return cfg;

  cfg.enable_dpc = p->enable_dpc != 0;
  cfg.lsc_strength = std::clamp(p->lsc_strength, 0.0f, 1.0f);
  cfg.enable_lsc = cfg.lsc_strength > 1e-4f;
  cfg.enable_blind_lsc = cfg.enable_lsc;
  cfg.cac_fringe_strength = std::clamp(p->cac_fringe_strength, 0.0f, 1.0f);
  cfg.enable_cac = cfg.cac_fringe_strength > 1e-4f;
  cfg.enable_ae = p->enable_ae != 0;
  cfg.enable_awb = p->enable_awb != 0;
  cfg.global_3a_lock = p->global_3a_lock != 0;
  cfg.exposure_ev = std::clamp(p->exposure_ev, -2.5f, 2.5f);
  cfg.wb_temperature = std::clamp(p->wb_temperature, -1.0f, 1.0f);
  cfg.wb_tint = std::clamp(p->wb_tint, -1.0f, 1.0f);
  cfg.contrast = std::clamp(p->contrast, -100.0f, 100.0f);
  cfg.highlights = std::clamp(p->highlights, -100.0f, 100.0f);
  cfg.shadows = std::clamp(p->shadows, -100.0f, 100.0f);
  cfg.whites = std::clamp(p->whites, -100.0f, 100.0f);
  cfg.blacks = std::clamp(p->blacks, -100.0f, 100.0f);
  cfg.clarity = std::clamp(p->clarity, -100.0f, 100.0f);
  cfg.enable_pseudo_phase = p->enable_pseudo_phase != 0;
  cfg.luma_denoise_strength = std::clamp(p->luma_denoise_strength, 0.0f, 1.0f);
  cfg.chroma_denoise_strength = std::clamp(p->chroma_denoise_strength, 0.0f, 1.0f);
  cfg.vibrance = std::clamp(p->vibrance, -100.0f, 100.0f);
  cfg.saturation = std::clamp(p->saturation, -100.0f, 100.0f);
  cfg.enable_darkfield_black_floor = p->enable_darkfield_black_floor != 0;
  cfg.darkfield_black_floor = std::clamp(p->darkfield_black_floor, 0.0f, 0.20f);
  return cfg;
}

std::atomic<int64_t> g_pipeline_job_seq{0};
std::atomic<int64_t> g_pipeline_cancelled_seq{0};

struct PipelineCancelledSignal {};

int64_t EstimateInputFrameCount(const fs::path& in_path) {
  if (fs::is_directory(in_path)) {
    int64_t n = 0;
    for (const auto& entry : fs::directory_iterator(in_path)) {
      if (entry.is_regular_file() && IsImageFileExt(entry.path())) ++n;
    }
    return std::max<int64_t>(1, n);
  }
  if (IsImageFileExt(in_path)) return 1;
  cv::VideoCapture cap(PathToU8(in_path));
  if (!cap.isOpened()) return 1;
  return std::max<int64_t>(1, static_cast<int64_t>(cap.get(cv::CAP_PROP_FRAME_COUNT)));
}

}  // namespace

extern "C" {

os_status_t os_preview_frame_isp_ex(const char* input_path,
                                    double normalized_pos,
                                    int32_t auto_crop_eyepiece,
                                    int32_t enable_visual_isp,
                                    const os_isp_params_t* isp_params,
                                    double um_per_pixel,
                                    const char* out_before_png,
                                    const char* out_after_png) {
  if (!input_path || !out_before_png || !out_after_png) return OS_ERR_INVALID_ARG;
  try {
  const fs::path fs_in = Utf8ToPath(input_path);
  if (!fs::exists(fs_in)) return OS_ERR_IO;

  cv::Mat frame;
  if (fs::is_directory(fs_in)) {
    openscopy::ImageSequenceSource seq(input_path, 60.0);
    if (!seq.Open()) return OS_ERR_IO;
    const auto meta = seq.Metadata();
    const int64_t target =
        meta.frame_count > 1
            ? static_cast<int64_t>(std::llround(std::clamp(normalized_pos, 0.0, 1.0) * (meta.frame_count - 1)))
            : 0;
    for (int64_t i = 0; i < target; ++i) {
      if (!seq.SkipFrame()) break;
    }
    openscopy::FramePacket pkt;
    if (!seq.NextFrame(pkt)) return OS_ERR_IO;
    frame = std::move(pkt.bgr);
    seq.Close();
  } else if (IsImageFileExt(fs_in)) {
    frame = cv::imread(input_path, cv::IMREAD_COLOR);
  } else {
    cv::VideoCapture cap(input_path);
    if (!cap.isOpened()) return OS_ERR_IO;
    const int64_t total = static_cast<int64_t>(cap.get(cv::CAP_PROP_FRAME_COUNT));
    if (total > 1) {
      const int64_t target =
          static_cast<int64_t>(std::llround(std::clamp(normalized_pos, 0.0, 1.0) * (total - 1)));
      cap.set(cv::CAP_PROP_POS_FRAMES, static_cast<double>(target));
    }
    if (!cap.read(frame) || frame.empty()) {
      cap.set(cv::CAP_PROP_POS_FRAMES, 0.0);
      cap.read(frame);
    }
  }
  if (frame.empty()) return OS_ERR_IO;

  if (auto_crop_eyepiece != 0) {
    const auto crop = openscopy::MicroIsp::DetectEyepieceCircle(frame);
    if (crop.valid) frame = openscopy::MicroIsp::CropFrame(frame, crop);
  }

  // Both A (before) and B (after) share identical cropped geometry so split-wipe aligns pixel-for-pixel.
  if (!cv::imwrite(out_before_png, frame)) return OS_ERR_IO;

  cv::Mat after = frame;
  if (enable_visual_isp != 0) {
    const int32_t fallback_preset = (isp_params && isp_params->preset > 0) ? isp_params->preset : 1;
    const auto cfg = BuildMicroIspConfig(fallback_preset, 1, isp_params);
    openscopy::MicroIsp isp;
    isp.SetGlobal3A(openscopy::MicroIsp::EstimateGlobal3AFromFrames({frame}, cfg));
    after = isp.ProcessFrame(frame, cfg);
  }
  openscopy::CalibrationProfile cal;
  cal.um_per_pixel = um_per_pixel;
  after = openscopy::ScaleBar::DrawOverlay(after, cal);
  if (!cv::imwrite(out_after_png, after)) return OS_ERR_IO;
  return OS_OK;
  } catch (...) {
    return OS_ERR_PROCESSING;
  }
}

os_status_t os_prepare_sequence_preview(const char* seq_dir_utf8,
                                        const char* out_dir_utf8,
                                        double preview_fps,
                                        int32_t max_thumbs,
                                        int32_t thumb_max_dim,
                                        char* out_json_utf8,
                                        int32_t json_buf_cap,
                                        int32_t* out_written_len) {
  if (!seq_dir_utf8 || !out_dir_utf8 || !out_json_utf8 || json_buf_cap <= 0) {
    return OS_ERR_INVALID_ARG;
  }
  try {
    const fs::path fs_in = Utf8ToPath(seq_dir_utf8);
    const fs::path fs_out = Utf8ToPath(out_dir_utf8);
    if (!fs::exists(fs_in) || !fs::is_directory(fs_in)) return OS_ERR_IO;

    std::error_code ec;
    fs::create_directories(fs_out, ec);

    const double safe_fps = std::clamp(preview_fps > 0.1 ? preview_fps : 12.0, 1.0, 60.0);
    openscopy::ImageSequenceSource seq(seq_dir_utf8, 1.0 / safe_fps);
    if (!seq.Open()) return OS_ERR_IO;

    const auto meta = seq.Metadata();
    const auto file_paths = seq.FilePaths();
    const int64_t total_frames = static_cast<int64_t>(file_paths.size());
    if (total_frames <= 0 || meta.width <= 0 || meta.height <= 0) {
      seq.Close();
      return OS_ERR_IO;
    }

    // Enforce even frame dimensions so H.264/MSMF writers never reject odd-sized microscopy TIFFs.
    const int enc_w = std::max(2, meta.width & ~1);
    const int enc_h = std::max(2, meta.height & ~1);
    const std::string video_path = PathToU8(fs_out / "seq_preview.mp4");
    cv::VideoWriter writer;
    if (!OpenH264OrFallbackWriter(writer, video_path, safe_fps, cv::Size(enc_w, enc_h))) {
      seq.Close();
      return OS_ERR_IO;
    }

    const int32_t clamped_thumbs = std::clamp(max_thumbs > 0 ? max_thumbs : 16, 2, 32);
    const int32_t thumb_count = static_cast<int32_t>(std::min<int64_t>(total_frames, clamped_thumbs));
    const int32_t max_dim = std::clamp(thumb_max_dim > 0 ? thumb_max_dim : 136, 48, 320);

    std::vector<int64_t> thumb_indices;
    thumb_indices.reserve(static_cast<size_t>(thumb_count));
    if (thumb_count == 1) {
      thumb_indices.push_back(0);
    } else {
      for (int32_t ti = 0; ti < thumb_count; ++ti) {
        const int64_t idx =
            static_cast<int64_t>(std::llround(static_cast<double>(ti) * (total_frames - 1) /
                                              static_cast<double>(thumb_count - 1)));
        if (thumb_indices.empty() || thumb_indices.back() != idx) {
          thumb_indices.push_back(idx);
        }
      }
    }

    struct ThumbItem {
      int64_t index = 0;
      std::string file_name;
      std::string thumb_path;
    };
    std::vector<ThumbItem> thumbs;
    thumbs.reserve(thumb_indices.size());
    size_t next_thumb_pos = 0;

    openscopy::FramePacket pkt;
    int64_t written_frames = 0;
    while (seq.NextFrame(pkt)) {
      cv::Mat raw_frame = pkt.bgr;
      cv::Mat enc_frame;
      if (raw_frame.cols == enc_w && raw_frame.rows == enc_h) {
        enc_frame = raw_frame;
      } else if (raw_frame.cols >= enc_w && raw_frame.rows >= enc_h &&
                 (raw_frame.cols - enc_w) <= 1 && (raw_frame.rows - enc_h) <= 1) {
        enc_frame = raw_frame(cv::Rect(0, 0, enc_w, enc_h));
      } else {
        // Aspect-preserving letterbox for folders containing mixed-resolution images.
        enc_frame = cv::Mat::zeros(enc_h, enc_w, CV_8UC3);
        const double sc = std::min(static_cast<double>(enc_w) / std::max(1, raw_frame.cols),
                                   static_cast<double>(enc_h) / std::max(1, raw_frame.rows));
        const int rw = std::clamp(static_cast<int>(std::lround(raw_frame.cols * sc)), 1, enc_w);
        const int rh = std::clamp(static_cast<int>(std::lround(raw_frame.rows * sc)), 1, enc_h);
        cv::Mat resized;
        cv::resize(raw_frame, resized, cv::Size(rw, rh), 0.0, 0.0, cv::INTER_AREA);
        resized.copyTo(enc_frame(cv::Rect((enc_w - rw) / 2, (enc_h - rh) / 2, rw, rh)));
      }
      writer.write(enc_frame);

      if (next_thumb_pos < thumb_indices.size() && pkt.index == thumb_indices[next_thumb_pos]) {
        const double scale =
            std::min(1.0, static_cast<double>(max_dim) /
                              static_cast<double>(std::max(raw_frame.cols, raw_frame.rows)));
        cv::Mat small;
        if (scale < 0.999) {
          cv::resize(raw_frame, small, cv::Size(), scale, scale, cv::INTER_AREA);
        } else {
          small = raw_frame;
        }
        std::ostringstream tname;
        tname << "thumb_" << std::setw(4) << std::setfill('0') << pkt.index << ".png";
        const std::string tpath = PathToU8(fs_out / tname.str());
        if (cv::imwrite(tpath, small)) {
          const std::string fname =
              (pkt.index >= 0 && static_cast<size_t>(pkt.index) < file_paths.size())
                  ? PathToU8(Utf8ToPath(file_paths[static_cast<size_t>(pkt.index)]).filename())
                  : tname.str();
          thumbs.push_back({pkt.index, fname, tpath});
        }
        ++next_thumb_pos;
      }
      ++written_frames;
    }
    writer.release();
    seq.Close();
    if (written_frames <= 0) return OS_ERR_PROCESSING;

    const double dur_sec = static_cast<double>(written_frames) / safe_fps;
    std::ostringstream js;
    js << std::fixed << std::setprecision(3) << "{\n"
       << "  \"ok\": true,\n"
       << "  \"video_path\": \"" << EscJsonStr(video_path) << "\",\n"
       << "  \"frame_count\": " << written_frames << ",\n"
       << "  \"fps\": " << std::setprecision(2) << safe_fps << ",\n"
       << "  \"width\": " << enc_w << ",\n"
       << "  \"height\": " << enc_h << ",\n"
       << "  \"duration_sec\": " << std::setprecision(3) << dur_sec << ",\n"
       << "  \"frame_names\": [";
    for (size_t i = 0; i < static_cast<size_t>(written_frames) && i < file_paths.size(); ++i) {
      if (i) js << ", ";
      js << "\"" << EscJsonStr(PathToU8(Utf8ToPath(file_paths[i]).filename())) << "\"";
    }
    js << "],\n  \"thumbs\": [";
    for (size_t i = 0; i < thumbs.size(); ++i) {
      if (i) js << ", ";
      js << "{\"frame_index\": " << thumbs[i].index << ", \"file_name\": \""
         << EscJsonStr(thumbs[i].file_name) << "\", \"thumb_path\": \""
         << EscJsonStr(thumbs[i].thumb_path) << "\"}";
    }
    js << "]\n}\n";

    const std::string out_s = js.str();
    const int32_t needed = static_cast<int32_t>(out_s.size()) + 1;
    if (out_written_len) *out_written_len = needed;
    if (needed > json_buf_cap) return OS_ERR_BUFFER_TOO_SMALL;
    std::memcpy(out_json_utf8, out_s.data(), out_s.size());
    out_json_utf8[out_s.size()] = '\0';
    return OS_OK;
  } catch (...) {
    return OS_ERR_PROCESSING;
  }
}

os_status_t os_preview_frame_isp(const char* input_path,
                                 double normalized_pos,
                                 int32_t auto_crop_eyepiece,
                                 int32_t isp_preset,
                                 double um_per_pixel,
                                 const char* out_before_png,
                                 const char* out_after_png) {
  os_isp_params_t p{};
  p.use_custom_params = 0;
  p.preset = isp_preset;
  return os_preview_frame_isp_ex(input_path, normalized_pos, auto_crop_eyepiece,
                                 isp_preset > 0 ? 1 : 0, &p, um_per_pixel, out_before_png,
                                 out_after_png);
}

int64_t os_pipeline_begin_job(void) {
  return g_pipeline_job_seq.fetch_add(1, std::memory_order_acq_rel) + 1;
}

void os_pipeline_cancel_job(int64_t job_id) {
  const int64_t target =
      job_id > 0 ? job_id : g_pipeline_job_seq.load(std::memory_order_acquire);
  int64_t cur = g_pipeline_cancelled_seq.load(std::memory_order_acquire);
  while (cur < target &&
         !g_pipeline_cancelled_seq.compare_exchange_weak(cur, target, std::memory_order_acq_rel)) {
  }
}

os_status_t os_run_pipeline(const char* input_path,
                            const char* output_dir,
                            const os_pipeline_options_t* options,
                            os_pipeline_progress_cb_t progress_cb,
                            void* user_data,
                            char* out_json_utf8,
                            int32_t json_buf_cap,
                            int32_t* out_written_len) {
  if (!input_path || !output_dir || !out_json_utf8 || json_buf_cap <= 0) return OS_ERR_INVALID_ARG;
  const fs::path fs_in = Utf8ToPath(input_path);
  const fs::path fs_out = Utf8ToPath(output_dir);
  if (!fs::exists(fs_in)) return OS_ERR_IO;

  const int64_t my_job = g_pipeline_job_seq.load(std::memory_order_acquire);
  auto check_cancel = [&]() {
    if (my_job > 0 && g_pipeline_cancelled_seq.load(std::memory_order_acquire) >= my_job) {
      throw PipelineCancelledSignal{};
    }
  };

  try {
  const auto t_start = std::chrono::steady_clock::now();
  std::error_code ec;
  fs::create_directories(fs_out, ec);

  os_pipeline_options_t opt{};
  opt.enable_visual_isp = 1;
  opt.isp_preset = 1;
  opt.enable_global_3a = 1;
  opt.stack_max_frames = 20;
  opt.timelapse_sampling = 1;
  opt.timelapse_stab_mode = 2;
  opt.timelapse_target_sec = 10.0;
  opt.recognize_stride = 2;
  if (options) opt = *options;

  const bool is_dir = fs::is_directory(fs_in);
  const bool is_img = !is_dir && IsImageFileExt(fs_in);
  const bool want_ai =
      opt.enable_ai_recognize != 0 && opt.model_dir && opt.model_dir[0] != '\0' &&
      openscopy::InferSession::IsOrtEnabled();
  const int total_steps = 1 + (opt.recon_mode > 0 ? 1 : 0) + (opt.enable_visual_isp ? 1 : 0) +
                          (want_ai ? 1 : 0);
  int cur_step = 1;
  auto notify = [&](double p01, const char* label) {
    check_cancel();
    if (progress_cb) {
      progress_cb(std::min(cur_step, total_steps), total_steps, std::clamp(p01, 0.0, 1.0), label,
                  user_data);
    }
  };

  openscopy::CalibrationProfile cal;
  cal.um_per_pixel = opt.um_per_pixel;
  if (opt.objective_label) cal.objective_label = opt.objective_label;
  if (opt.illumination_label) cal.illumination_label = opt.illumination_label;

  // Stage 1: Deterministic geometric crop (manual FOV overrides auto eyepiece detection).
  notify(0.05, "几何视野检测与对齐");
  openscopy::EyepieceCrop crop;
  const bool produces_video = (!is_img && opt.recon_mode != 2);
  const bool manual_crop_req =
      opt.use_manual_crop != 0 && opt.manual_crop_w_norm > 1e-3 && opt.manual_crop_h_norm > 1e-3;
  if (manual_crop_req) {
    crop = BuildManualFovCrop(fs_in, opt, produces_video);
  } else if (opt.auto_crop_eyepiece != 0) {
    crop = ProbeEyepieceCrop(fs_in);
  }
  const bool manual_crop_applied = manual_crop_req && crop.valid;
  const int64_t est_in_frames =
      (opt.recon_mode == 2 || opt.recon_mode == 3) ? EstimateInputFrameCount(fs_in) : 1;
  int64_t pre_frames_seen = 0;
  const auto crop_fn = [&](const cv::Mat& m, int64_t) -> cv::Mat {
    check_cancel();
    ++pre_frames_seen;
    if ((opt.recon_mode == 2 || opt.recon_mode == 3) && (pre_frames_seen % 8) == 0) {
      const double frac =
          std::clamp(static_cast<double>(pre_frames_seen) / static_cast<double>(est_in_frames),
                     0.0, 1.0);
      notify(0.10 + 0.35 * frac,
             opt.recon_mode == 2 ? "多焦面配准与焦点堆叠" : "延时去闪烁与防漂移合成");
    }
    return crop.valid ? openscopy::MicroIsp::CropFrame(m, crop) : m;
  };
  if (opt.auto_crop_eyepiece != 0 || manual_crop_applied) ++cur_step;

  const openscopy::MicroIspConfig isp_cfg =
      BuildMicroIspConfig(opt.isp_preset, opt.enable_global_3a, &opt.isp_params);

  std::string primary_out;
  std::string annotated_out;
  std::string before_prev = PathToU8(fs_out / "aligned_before.png");
  std::string after_prev = PathToU8(fs_out / "after_preview.png");
  std::string depth_out;
  std::string results_json;
  bool is_video_out = false;
  int out_w = 0, out_h = 0;
  int frames_proc = 0;
  int unique_tracks = 0;
  double sharpness_gain = 1.0;
  double flicker_before = 0.0, flicker_after = 0.0;
  std::ostringstream metrics_zh;
  std::ostringstream metrics_en;

  openscopy::RecognizeOptions rec_opts;
  rec_opts.device_pref = MapDevicePref(opt.device_pref);
  rec_opts.frame_stride = std::max(1, opt.recognize_stride > 0 ? opt.recognize_stride : 2);
  rec_opts.um_per_pixel = opt.um_per_pixel;

  if (opt.recon_mode == 2 && !is_img && !is_dir) {
    // Stage 2B: Streaming Focus Stack on geometry-cropped natural-color frames.
    notify(0.20, "多焦面配准与焦点堆叠");
    openscopy::FocusStackConfig scfg;
    scfg.max_frames = opt.stack_max_frames > 0 ? opt.stack_max_frames : 20;
    scfg.fusion_mode =
        opt.stack_fusion_mode == 1 ? openscopy::FusionMode::kDMap : openscopy::FusionMode::kPMax;
    scfg.trim_start_sec = opt.trim_start_sec;
    scfg.trim_end_sec = opt.trim_end_sec;

    auto sres = openscopy::FocusStacker::StackVideo(input_path, scfg, crop_fn);
    if (sres.fused_bgr.empty()) return OS_ERR_PROCESSING;
    ++cur_step;

    const std::string stage2_nat = PathToU8(fs_out / "stage2_stacked_natural.png");
    cv::imwrite(stage2_nat, sres.fused_bgr);
    cv::imwrite(before_prev, sres.best_single_bgr.empty() ? sres.fused_bgr : sres.best_single_bgr);
    if (!sres.depth_map_vis.empty()) {
      depth_out = PathToU8(fs_out / "depth_map.png");
      cv::imwrite(depth_out, sres.depth_map_vis);
    }

    // Branch 3A: Visual ISP + Honest ScaleBar for human display.
    cv::Mat disp = sres.fused_bgr;
    if (opt.enable_visual_isp != 0) {
      notify(0.65, "显微画质显影");
      openscopy::MicroIsp isp;
      isp.SetGlobal3A(openscopy::MicroIsp::EstimateGlobal3AFromFrames({sres.fused_bgr}, isp_cfg));
      disp = isp.ProcessFrame(sres.fused_bgr, isp_cfg);
      ++cur_step;
    }
    disp = openscopy::ScaleBar::DrawOverlay(disp, cal);
    primary_out = PathToU8(fs_out / "clean_output.png");
    cv::imwrite(primary_out, disp);
    after_prev = primary_out;
    out_w = disp.cols;
    out_h = disp.rows;
    frames_proc = sres.keyframes_selected;
    sharpness_gain = sres.sharpness_gain;

    // Branch 3B: V5 AI Recognition on natural-color stacked image (zero ISP domain shift).
    if (want_ai) {
      notify(0.85, "V5 物种识别与计数");
      const fs::path ai_dir = fs_out / "ai";
      const auto rrep =
          openscopy::OfflineRecognizeJob::RunImage(stage2_nat, PathToU8(ai_dir), opt.model_dir, rec_opts);
      if (rrep.ok) {
        results_json = PathToU8(ai_dir / "results.json");
        if (opt.burn_annotations != 0) {
          openscopy::MicroPipeline draw_pipe;
          if (draw_pipe.Load(opt.model_dir, rec_opts) == openscopy::PackageStatus::kOk) {
            std::vector<openscopy::SpecimenDetection> dets;
            double ims = 0.0;
            draw_pipe.RunFrame(sres.fused_bgr, dets, nullptr, 30.0, opt.um_per_pixel, &ims);
            annotated_out = PathToU8(fs_out / "annotated_output.png");
            cv::imwrite(annotated_out, draw_pipe.DrawAnnotations(disp, dets, ims, -1));
          }
        }
      }
    }
    metrics_zh << "融合 " << sres.keyframes_selected << " 帧 · 清晰度增益 " << std::fixed
               << std::setprecision(2) << sres.sharpness_gain << "×";
    if (crop.valid) metrics_zh << " · 已去目镜黑圈";
    metrics_en << "Fused " << sres.keyframes_selected << " keyframes · sharpness gain "
               << std::fixed << std::setprecision(2) << sres.sharpness_gain << "x";
    if (crop.valid) metrics_en << " · eyepiece cropped";
  } else if (opt.recon_mode == 3 && !is_img) {
    // Stage 2C: Streaming Time-Lapse on geometry-cropped natural-color frames (internal duplicate ISP off).
    notify(0.20, "延时去闪烁与防漂移合成");
    openscopy::TimelapseConfig tcfg;
    tcfg.sampling_mode = opt.timelapse_sampling == 0
                             ? openscopy::TimelapseSamplingMode::kStride
                             : (opt.timelapse_sampling == 2
                                    ? openscopy::TimelapseSamplingMode::kAdaptive
                                    : openscopy::TimelapseSamplingMode::kWindowAvg);
    tcfg.stab_mode = opt.timelapse_stab_mode == 0
                         ? openscopy::TimelapseStabMode::kOff
                         : (opt.timelapse_stab_mode == 1 ? openscopy::TimelapseStabMode::kLock
                                                         : openscopy::TimelapseStabMode::kSmoothPath);
    tcfg.target_duration_sec = opt.timelapse_target_sec > 0.0 ? opt.timelapse_target_sec : 10.0;
    tcfg.capture_interval_sec = is_dir ? 60.0 : 0.0;
    tcfg.trim_start_sec = opt.trim_start_sec;
    tcfg.trim_end_sec = opt.trim_end_sec;
    tcfg.show_timecode_hud = false;

    const std::string stage2_mp4 = PathToU8(fs_out / "stage2_timelapse_natural.mp4");
    const auto trep = openscopy::TimelapseEngine::ProcessPath(input_path, stage2_mp4, tcfg, crop_fn);
    if (!trep.ok) return OS_ERR_PROCESSING;
    ++cur_step;
    flicker_before = trep.flicker_before;
    flicker_after = trep.flicker_after;

    // Branch 3B: V5 AI on geometry-stabilized natural-color timelapse video.
    if (want_ai) {
      notify(0.55, "V5 物种跟踪与统计");
      const fs::path ai_dir = fs_out / "ai";
      rec_opts.frame_stride = 1;
      const auto rrep =
          openscopy::OfflineRecognizeJob::RunVideo(stage2_mp4, PathToU8(ai_dir), opt.model_dir, rec_opts);
      if (rrep.ok) {
        results_json = PathToU8(ai_dir / "results.json");
        unique_tracks = rrep.unique_tracks;
        if (opt.burn_annotations != 0) annotated_out = PathToU8(ai_dir / "annotated.mp4");
      }
      ++cur_step;
    }

    // Branch 3A: Visual ISP + ScaleBar on the compact (~240 frames) timelapse output.
    notify(0.80, "显微画质显影封装");
    openscopy::VideoFileSource tl_src(stage2_mp4);
    if (!tl_src.Open()) return OS_ERR_IO;
    const auto tl_meta = tl_src.Metadata();
    openscopy::MicroIsp isp;
    if (opt.enable_visual_isp != 0 && isp_cfg.global_3a_lock) {
      isp.SetGlobal3A(openscopy::MicroIsp::EstimateGlobal3A(stage2_mp4, isp_cfg, 24));
    }
    primary_out = PathToU8(fs_out / "clean_output.mp4");
    cv::VideoWriter writer;
    openscopy::FramePacket pkt;
    const int64_t mid_idx = std::max<int64_t>(0, tl_meta.frame_count / 2);
    int64_t fi = 0;
    const int64_t tl_total = std::max<int64_t>(1, tl_meta.frame_count);
    while (tl_src.NextFrame(pkt)) {
      check_cancel();
      const cv::Mat nat = pkt.bgr;
      cv::Mat disp = (opt.enable_visual_isp != 0) ? isp.ProcessFrame(nat, isp_cfg) : nat;
      disp = openscopy::ScaleBar::DrawOverlay(disp, cal);
      if (!writer.isOpened()) {
        if (!OpenH264OrFallbackWriter(writer, primary_out, tl_meta.fps, disp.size())) return OS_ERR_IO;
        out_w = disp.cols;
        out_h = disp.rows;
      }
      if (fi == mid_idx) {
        cv::imwrite(before_prev, nat);
        cv::imwrite(after_prev, disp);
      }
      writer.write(disp);
      ++fi;
      if ((fi % 5) == 0) {
        const double frac = std::clamp(static_cast<double>(fi) / static_cast<double>(tl_total), 0.0, 1.0);
        notify(0.76 + 0.22 * frac, "显微画质显影封装");
      }
    }
    tl_src.Close();
    if (writer.isOpened()) writer.release();
    is_video_out = true;
    frames_proc = trep.output_frames;
    metrics_zh << trep.input_frames << "→" << trep.output_frames << " 帧 (" << std::fixed
               << std::setprecision(1) << trep.effective_speedup << "×) · 闪烁 ΔL* "
               << std::setprecision(2) << trep.flicker_before << "→" << trep.flicker_after;
    metrics_en << trep.input_frames << "->" << trep.output_frames << " frames (" << std::fixed
               << std::setprecision(1) << trep.effective_speedup << "x) · flicker dL* "
               << std::setprecision(2) << trep.flicker_before << "->" << trep.flicker_after;
  } else if (is_img) {
    // Single image: Stage 1 Crop -> Parallel Branch 3A Visual ISP || Branch 3B Natural-Color V5 AI.
    cv::Mat img = cv::imread(input_path, cv::IMREAD_COLOR);
    if (img.empty()) return OS_ERR_IO;
    cv::Mat geom = crop_fn(img, 0);
    cv::imwrite(before_prev, geom);

    cv::Mat disp = geom;
    if (opt.enable_visual_isp != 0) {
      notify(0.45, "显微画质显影");
      openscopy::MicroIsp isp;
      isp.SetGlobal3A(openscopy::MicroIsp::EstimateGlobal3AFromFrames({geom}, isp_cfg));
      disp = isp.ProcessFrame(geom, isp_cfg);
      ++cur_step;
    }
    disp = openscopy::ScaleBar::DrawOverlay(disp, cal);
    primary_out = PathToU8(fs_out / "clean_output.png");
    cv::imwrite(primary_out, disp);
    after_prev = primary_out;
    out_w = disp.cols;
    out_h = disp.rows;
    frames_proc = 1;

    if (want_ai) {
      notify(0.80, "V5 物种识别");
      const fs::path ai_dir = fs_out / "ai";
      const auto rrep =
          openscopy::OfflineRecognizeJob::RunImage(before_prev, PathToU8(ai_dir), opt.model_dir, rec_opts);
      if (rrep.ok) {
        results_json = PathToU8(ai_dir / "results.json");
        if (opt.burn_annotations != 0) {
          openscopy::MicroPipeline draw_pipe;
          if (draw_pipe.Load(opt.model_dir, rec_opts) == openscopy::PackageStatus::kOk) {
            std::vector<openscopy::SpecimenDetection> dets;
            double ims = 0.0;
            draw_pipe.RunFrame(geom, dets, nullptr, 30.0, opt.um_per_pixel, &ims);
            annotated_out = PathToU8(fs_out / "annotated_output.png");
            cv::imwrite(annotated_out, draw_pipe.DrawAnnotations(disp, dets, ims, -1));
          }
        }
      }
    }
    metrics_zh << out_w << "×" << out_h << " 静态显微成片";
    if (crop.valid) metrics_zh << " · 已去目镜黑圈";
    metrics_en << out_w << "x" << out_h << " enhanced microscopy still";
    if (crop.valid) metrics_en << " · eyepiece cropped";
  } else {
    // Video (recon_mode == 0 None or 1 Stabilize): 4-stage async pipeline
    // (HW Decode || Fused Stabilize+GPU-ISP || Async DirectML V5 AI || HW H.264 Encode).
    openscopy::VideoFileSource src(input_path);
    if (!src.Open()) return OS_ERR_IO;
    const auto meta = src.Metadata();
    const double fps = meta.fps > 0.1 ? meta.fps : 30.0;
    const bool use_trim = (opt.trim_end_sec > opt.trim_start_sec && opt.trim_end_sec > 0.0);

    openscopy::MicroIsp isp;
    openscopy::Global3AStats global_3a_stats;
    std::unique_ptr<openscopy::MicroPipeline> ai_pipe;
    openscopy::IoUTracker tracker;
    std::vector<std::string> ai_frame_rows;
    std::map<std::string, int> cls_en_cnt, cls_zh_cnt;
    double ai_sum_ms = 0.0;
    int ai_frames = 0;

    // Overlap ONNX DirectML session warm-up with Global 3A pre-scan and OpenCL cache init.
    std::thread ai_loader;
    if (want_ai) {
      ai_loader = std::thread([&]() {
        auto p = std::make_unique<openscopy::MicroPipeline>();
        if (p->Load(opt.model_dir, rec_opts) == openscopy::PackageStatus::kOk) {
          tracker = p->MakeTracker();
          ai_pipe = std::move(p);
        }
      });
    }
    if (opt.enable_visual_isp != 0 && isp_cfg.global_3a_lock) {
      global_3a_stats = openscopy::MicroIsp::EstimateGlobal3A(
          input_path, isp_cfg, 8, crop.valid ? crop.roi : cv::Rect{});
      isp.SetGlobal3A(global_3a_stats);
    }
    if (ai_loader.joinable()) ai_loader.join();
    check_cancel();

    primary_out = PathToU8(fs_out / "clean_output.mp4");
    const bool burn_ann = (ai_pipe != nullptr && opt.burn_annotations != 0);
    if (burn_ann) {
      annotated_out = PathToU8(fs_out / "annotated_output.mp4");
    }

    const int64_t est_total =
        meta.frame_count > 0 ? meta.frame_count : static_cast<int64_t>(std::max(1.0, fps * 10.0));
    const int64_t mid_target = std::max<int64_t>(0, est_total / 4);
    const bool use_gpu = openscopy::GpuAccelerator::Instance().IsAvailable();
    const bool use_cpu_batch = (!use_gpu && opt.enable_visual_isp != 0 && isp_cfg.global_3a_lock &&
                                isp_cfg.virtual_stain_mode != 1 && !isp_cfg.enable_focus_peaking);

    struct RawItem {
      int64_t raw_i = 0;
      int seq_idx = 0;
      double ts_ms = 0.0;
      cv::Mat bgr;
    };
    struct EncItem {
      int64_t raw_i = 0;
      int seq_idx = 0;
      cv::Mat disp;
      cv::Mat nat_preview;
    };
    struct AiItem {
      int seq_idx = 0;
      double ts_ms = 0.0;
      bool run_infer = false;
      cv::Mat geom;
      cv::Mat disp_for_burn;
    };

    BoundedQueue<RawItem> raw_q(6);
    BoundedQueue<EncItem> enc_q(6);
    BoundedQueue<AiItem> ai_q(6);

    std::atomic<bool> stop_flag{false};
    std::atomic<int> err_status{static_cast<int>(OS_OK)};
    auto trigger_abort = [&](os_status_t st) {
      int expected = static_cast<int>(OS_OK);
      err_status.compare_exchange_strong(expected, static_cast<int>(st));
      stop_flag.store(true, std::memory_order_release);
      raw_q.Abort();
      enc_q.Abort();
      ai_q.Abort();
    };
    auto poll_cancel = [&]() -> bool {
      if (stop_flag.load(std::memory_order_acquire)) return true;
      if (my_job > 0 && g_pipeline_cancelled_seq.load(std::memory_order_acquire) >= my_job) {
        trigger_abort(OS_ERR_CANCELLED);
        return true;
      }
      return false;
    };

    // Stage 1 Thread: Hardware-accelerated video decode + optional eyepiece crop.
    std::thread decode_thread([&]() {
      try {
        openscopy::FramePacket pkt;
        int64_t raw_i = 0;
        int seq_idx = 0;
        while (!poll_cancel() && src.NextFrame(pkt)) {
          const double ts_sec = pkt.timestamp_ms * 0.001;
          ++raw_i;
          if (use_trim && ts_sec < opt.trim_start_sec) continue;
          if (use_trim && ts_sec > opt.trim_end_sec) break;
          cv::Mat cropped = crop.valid ? openscopy::MicroIsp::CropFrame(pkt.bgr, crop) : std::move(pkt.bgr);
          if (!raw_q.Push(RawItem{raw_i, seq_idx++, pkt.timestamp_ms, std::move(cropped)})) break;
        }
      } catch (...) {
        trigger_abort(OS_ERR_PROCESSING);
      }
      raw_q.Close();
    });

    // Stage 2 Thread: Stabilize trajectory + fused GPU ISP (or 4-frame parallel CPU batch fallback).
    std::thread process_thread([&]() {
      try {
        openscopy::LiveStabilizer stab;
        auto warp_nat = [&](const cv::Mat& bgr, const cv::Mat& warp) -> cv::Mat {
          if (warp.empty()) return bgr;
          cv::Mat out;
          if (!openscopy::GpuAccelerator::Instance().WarpAffineBgr(bgr, warp, out, false, true)) {
            cv::warpAffine(bgr, out, warp, bgr.size(), cv::INTER_LINEAR, cv::BORDER_REFLECT);
          }
          return out;
        };

        auto emit_frame = [&](const RawItem& item, const cv::Mat& warp, cv::Mat&& disp) {
          const bool need_ai_infer = (ai_pipe != nullptr && (item.seq_idx % rec_opts.frame_stride == 0));
          const bool need_preview = (item.seq_idx == mid_target);
          cv::Mat nat_aligned;
          if (need_ai_infer || need_preview) {
            nat_aligned = warp_nat(item.bgr, warp);
          }
          if (ai_pipe && (need_ai_infer || burn_ann)) {
            AiItem a;
            a.seq_idx = item.seq_idx;
            a.ts_ms = item.ts_ms;
            a.run_infer = need_ai_infer;
            if (need_ai_infer) a.geom = nat_aligned;
            if (burn_ann) a.disp_for_burn = disp;
            if (!ai_q.Push(std::move(a))) return false;
          }
          EncItem e;
          e.raw_i = item.raw_i;
          e.seq_idx = item.seq_idx;
          e.disp = std::move(disp);
          if (need_preview) e.nat_preview = std::move(nat_aligned);
          return enc_q.Push(std::move(e));
        };

        if (use_cpu_batch) {
          constexpr int kBatch = 4;
          std::vector<RawItem> batch;
          std::vector<cv::Mat> warps;
          std::vector<double> zooms;
          std::vector<cv::Mat> disps;
          batch.reserve(kBatch);
          auto flush_batch = [&]() -> bool {
            const int bn = static_cast<int>(batch.size());
            if (bn == 0) return true;
            disps.resize(bn);
            cv::parallel_for_(cv::Range(0, bn), [&](const cv::Range& r) {
              openscopy::MicroIsp local_isp;
              local_isp.SetGlobal3A(global_3a_stats);
              for (int k = r.start; k < r.end; ++k) {
                openscopy::CalibrationProfile fcal = cal;
                fcal.zoom_factor = zooms[k];
                const cv::Mat* wp = warps[k].empty() ? nullptr : &warps[k];
                cv::Mat d = local_isp.ProcessFrameFusedWarp(batch[k].bgr, isp_cfg, wp);
                disps[k] = openscopy::ScaleBar::DrawOverlay(d, fcal);
              }
            });
            for (int k = 0; k < bn; ++k) {
              if (poll_cancel() || !emit_frame(batch[k], warps[k], std::move(disps[k]))) return false;
            }
            batch.clear();
            warps.clear();
            zooms.clear();
            return true;
          };

          RawItem item;
          while (!poll_cancel() && raw_q.Pop(item)) {
            cv::Mat warp;
            double zoom = 1.0;
            if (opt.recon_mode == 1) stab.ComputeWarp(item.bgr, warp, nullptr, &zoom);
            batch.push_back(std::move(item));
            warps.push_back(std::move(warp));
            zooms.push_back(zoom);
            if (static_cast<int>(batch.size()) >= kBatch) {
              if (!flush_batch()) break;
            }
          }
          if (!poll_cancel()) (void)flush_batch();
        } else {
          RawItem item;
          while (!poll_cancel() && raw_q.Pop(item)) {
            cv::Mat warp;
            double zoom = 1.0;
            if (opt.recon_mode == 1) stab.ComputeWarp(item.bgr, warp, nullptr, &zoom);
            openscopy::CalibrationProfile fcal = cal;
            fcal.zoom_factor = zoom;

            cv::Mat disp;
            if (opt.enable_visual_isp != 0) {
              const cv::Mat* wp = warp.empty() ? nullptr : &warp;
              disp = isp.ProcessFrameFusedWarp(item.bgr, isp_cfg, wp);
            } else {
              disp = warp_nat(item.bgr, warp);
            }
            disp = openscopy::ScaleBar::DrawOverlay(disp, fcal);
            if (!emit_frame(item, warp, std::move(disp))) break;
          }
        }
      } catch (...) {
        trigger_abort(OS_ERR_PROCESSING);
      }
      enc_q.Close();
      ai_q.Close();
    });

    // Stage 3 Thread (optional): Concurrent V5 ONNX recognition + optional annotated video writer.
    std::thread ai_thread;
    if (ai_pipe) {
      ai_thread = std::thread([&]() {
        cv::VideoWriter ann_writer;
        try {
          std::vector<openscopy::SpecimenDetection> last_dets;
          double last_infer_ms = 0.0;
          AiItem item;
          while (!poll_cancel() && ai_q.Pop(item)) {
            if (item.run_infer && !item.geom.empty()) {
              std::vector<openscopy::SpecimenDetection> dets;
              double ims = 0.0;
              if (ai_pipe->RunFrame(item.geom, dets, &tracker, fps / rec_opts.frame_stride,
                                    opt.um_per_pixel, &ims)) {
                ai_sum_ms += ims;
                ++ai_frames;
                last_dets = dets;
                last_infer_ms = ims;

                std::ostringstream fj;
                fj << std::fixed << "{\"frame\":" << (item.seq_idx + 1)
                   << ",\"ts_ms\":" << std::setprecision(1) << item.ts_ms
                   << ",\"ms\":" << std::setprecision(2) << ims << ",\"detections\":[";
                for (size_t di = 0; di < dets.size(); ++di) {
                  const auto& d = dets[di];
                  const std::string& en = ai_pipe->ClassName(d.class_id, false);
                  const std::string& zh = ai_pipe->ClassName(d.class_id, true);
                  cls_en_cnt[en]++;
                  cls_zh_cnt[zh.empty() ? en : zh]++;
                  if (di) fj << ",";
                  fj << "{\"bbox_norm\":[" << std::setprecision(5)
                     << (d.bbox_px.x / std::max(1, item.geom.cols)) << ","
                     << (d.bbox_px.y / std::max(1, item.geom.rows)) << ","
                     << (d.bbox_px.br().x / std::max(1, item.geom.cols)) << ","
                     << (d.bbox_px.br().y / std::max(1, item.geom.rows))
                     << "],\"class_id\":" << d.class_id << ",\"pred_class\":\"" << EscJsonStr(en)
                     << "\",\"pred_zh\":\"" << EscJsonStr(zh.empty() ? en : zh)
                     << "\",\"conf\":" << std::setprecision(4) << d.conf
                     << ",\"track_id\":" << d.track_id << ",\"speed_px_s\":" << std::setprecision(1)
                     << d.speed_px_s;
                  if (opt.um_per_pixel > 0.0) {
                    fj << ",\"size_um\":" << d.size_um << ",\"speed_um_s\":" << d.speed_um_s;
                  }
                  fj << "}";
                }
                fj << "]}";
                ai_frame_rows.push_back(fj.str());
              }
            }
            if (burn_ann && !item.disp_for_burn.empty()) {
              if (!ann_writer.isOpened()) {
                OpenH264OrFallbackWriter(ann_writer, annotated_out, fps, item.disp_for_burn.size());
              }
              if (ann_writer.isOpened()) {
                ann_writer.write(ai_pipe->DrawAnnotations(item.disp_for_burn, last_dets,
                                                          last_infer_ms, item.seq_idx + 1));
              }
            }
          }
        } catch (...) {
          trigger_abort(OS_ERR_PROCESSING);
        }
        if (ann_writer.isOpened()) ann_writer.release();
      });
    }

    // Stage 4 (Caller Thread): Hardware H.264 encode + preview capture + thread-safe progress callback.
    cv::VideoWriter clean_writer;
    bool saved_preview = false;
    try {
      EncItem item;
      while (!poll_cancel() && enc_q.Pop(item)) {
        if (!clean_writer.isOpened()) {
          if (!OpenH264OrFallbackWriter(clean_writer, primary_out, fps, item.disp.size())) {
            trigger_abort(OS_ERR_IO);
            break;
          }
          out_w = item.disp.cols;
          out_h = item.disp.rows;
        }
        clean_writer.write(item.disp);

        if (!saved_preview && !item.nat_preview.empty()) {
          cv::imwrite(before_prev, item.nat_preview);
          cv::imwrite(after_prev, item.disp);
          saved_preview = true;
        }
        ++frames_proc;
        if ((frames_proc % 5) == 0) {
          if (poll_cancel()) break;
          if (progress_cb) {
            const double prog = std::clamp(
                0.10 + 0.85 * static_cast<double>(item.raw_i) / std::max<int64_t>(1, est_total),
                0.10, 0.96);
            progress_cb(std::min(cur_step, total_steps), total_steps, prog, "GPU 异步流式渲染视频",
                        user_data);
          }
        }
      }
    } catch (...) {
      trigger_abort(OS_ERR_PROCESSING);
    }

    if (decode_thread.joinable()) decode_thread.join();
    if (process_thread.joinable()) process_thread.join();
    if (ai_thread.joinable()) ai_thread.join();
    src.Close();
    if (clean_writer.isOpened()) clean_writer.release();

    const os_status_t pipe_err = static_cast<os_status_t>(err_status.load());
    if (pipe_err == OS_ERR_CANCELLED) throw PipelineCancelledSignal{};
    if (pipe_err != OS_OK) return pipe_err;
    if (frames_proc == 0) return OS_ERR_PROCESSING;

    if (!saved_preview) {
      int32_t pw = 0, ph = 0;
      double pd = 0.0;
      os_extract_video_frame_png(primary_out.c_str(), 0.25, after_prev.c_str(), &pw, &ph, &pd);
      cv::imwrite(before_prev, cv::imread(after_prev));
    }

    if (ai_pipe) {
      unique_tracks = tracker.UniqueTrackCount();
      const fs::path ai_dir = fs_out / "ai";
      fs::create_directories(ai_dir, ec);
      const fs::path rj_path = ai_dir / "results.json";
      std::ofstream jf(rj_path, std::ios::binary);
      jf << std::fixed << "{\"summary\":{\"model\":\"" << EscJsonStr(ai_pipe->Package().name)
         << "\",\"provider\":\"" << EscJsonStr(ai_pipe->Provider())
         << "\",\"frames\":" << ai_frames << ",\"unique_tracks\":" << unique_tracks
         << ",\"calibrated\":" << (opt.um_per_pixel > 0.0 ? "true" : "false")
         << ",\"avg_infer_ms\":" << std::setprecision(2)
         << (ai_frames > 0 ? ai_sum_ms / ai_frames : 0.0) << ",\"class_counts\":{";
      size_t ci = 0;
      for (const auto& [k, v] : cls_en_cnt) jf << (ci++ ? "," : "") << "\"" << EscJsonStr(k) << "\":" << v;
      jf << "},\"class_counts_zh\":{";
      size_t zi = 0;
      for (const auto& [k, v] : cls_zh_cnt) jf << (zi++ ? "," : "") << "\"" << EscJsonStr(k) << "\":" << v;
      jf << "}},\"frames\":[";
      for (size_t ri = 0; ri < ai_frame_rows.size(); ++ri) {
        jf << (ri ? ",\n" : "\n") << ai_frame_rows[ri];
      }
      jf << "\n]}\n";
      jf.close();
      results_json = PathToU8(rj_path);
    }

    is_video_out = true;
    metrics_zh << "已渲染 " << frames_proc << " 帧 (" << out_w << "×" << out_h << ")";
    if (crop.valid) metrics_zh << (manual_crop_applied ? " · 已手动裁切视野" : " · 已去目镜黑圈");
    if (opt.recon_mode == 1) metrics_zh << " · 相位稳像";
    if (ai_pipe) metrics_zh << " · 跟踪个体 " << unique_tracks << " 个";
    metrics_en << "Rendered " << frames_proc << " frames (" << out_w << "x" << out_h << ")";
    if (crop.valid) metrics_en << (manual_crop_applied ? " · FOV cropped" : " · eyepiece cropped");
    if (opt.recon_mode == 1) metrics_en << " · stabilized";
    if (ai_pipe) metrics_en << " · " << unique_tracks << " tracked specimens";
  }

  notify(1.0, "处理完成");
  const double elapsed_ms =
      std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t_start).count();

  std::ostringstream js;
  js << std::fixed << std::setprecision(2) << "{\n"
     << "  \"ok\": true,\n"
     << "  \"is_video_output\": " << (is_video_out ? "true" : "false") << ",\n"
     << "  \"primary_output_path\": \"" << EscJsonStr(primary_out) << "\",\n"
     << "  \"annotated_output_path\": \"" << EscJsonStr(annotated_out) << "\",\n"
     << "  \"before_preview_path\": \"" << EscJsonStr(before_prev) << "\",\n"
     << "  \"after_preview_path\": \"" << EscJsonStr(after_prev) << "\",\n"
     << "  \"depth_map_path\": \"" << EscJsonStr(depth_out) << "\",\n"
     << "  \"results_json_path\": \"" << EscJsonStr(results_json) << "\",\n"
     << "  \"output_width\": " << out_w << ",\n"
     << "  \"output_height\": " << out_h << ",\n"
     << "  \"frames_processed\": " << frames_proc << ",\n"
     << "  \"unique_tracks\": " << unique_tracks << ",\n"
     << "  \"sharpness_gain\": " << sharpness_gain << ",\n"
     << "  \"flicker_before\": " << flicker_before << ",\n"
     << "  \"flicker_after\": " << flicker_after << ",\n"
     << "  \"eyepiece_cropped\": " << (crop.valid ? "true" : "false") << ",\n"
     << "  \"isp_backend\": \"" << EscJsonStr(openscopy::MicroIsp::ActiveBackendName()) << "\",\n"
     << "  \"elapsed_ms\": " << std::setprecision(1) << elapsed_ms << ",\n"
     << "  \"metrics_summary_zh\": \"" << EscJsonStr(metrics_zh.str()) << "\",\n"
     << "  \"metrics_summary_en\": \"" << EscJsonStr(metrics_en.str()) << "\"\n"
     << "}\n";

  const std::string out_s = js.str();
  const int32_t needed = static_cast<int32_t>(out_s.size()) + 1;
  if (out_written_len) *out_written_len = needed;
  if (needed > json_buf_cap) return OS_ERR_BUFFER_TOO_SMALL;
  std::memcpy(out_json_utf8, out_s.data(), out_s.size());
  out_json_utf8[out_s.size()] = '\0';
  return OS_OK;
  } catch (const PipelineCancelledSignal&) {
    std::error_code cec;
    fs::remove_all(fs_out, cec);
    return OS_ERR_CANCELLED;
  } catch (...) {
    return OS_ERR_PROCESSING;
  }
}

}  // extern "C"

namespace {

// Multi-frame ROI stabilizer: 7-frame sliding majority vote + 0.10 hysteresis switching,
// min_confirm_frames gate, ByteTrack two-tier continuation, dormant re-ID memory, and track NMS.
class StabilizedRoiTracker {
 public:
  void Reset() {
    next_id_ = 1;
    steps_since_reset_ = 0;
    last_ts_ms_ = -1.0;
    tracks_.clear();
  }

  bool HasConfirmedTracks(int min_confirm) const {
    for (const auto& tr : tracks_) {
      if (tr.hits >= min_confirm && tr.missed <= 6) return true;
    }
    return false;
  }

  std::vector<os_live_roi_v2_t> Update(const std::vector<openscopy::SpecimenDetection>& high_dets,
                                       const std::vector<openscopy::SpecimenDetection>& low_dets,
                                       double ts_ms,
                                       int frame_w,
                                       int frame_h,
                                       double um_per_pixel,
                                       int min_confirm_frames = 2,
                                       int vote_window = 7,
                                       double switch_hysteresis = 0.10) {
    const double fw = std::max(1, frame_w);
    const double fh = std::max(1, frame_h);
    const int min_confirm = std::max(1, min_confirm_frames);
    const int win_cap = std::max(1, vote_window);
    const float hyst = static_cast<float>(std::max(0.0, switch_hysteresis));
    const double dt_sec =
        (last_ts_ms_ >= 0.0 && ts_ms > last_ts_ms_)
            ? std::clamp((ts_ms - last_ts_ms_) * 0.001, 0.016, 0.50)
            : (1.0 / 15.0);
    last_ts_ms_ = ts_ms;

    auto score_pair = [&](const Track& tr, const openscopy::SpecimenDetection& d,
                          bool strict_tier) -> double {
      const double rcx = d.bbox_px.x + d.bbox_px.width * 0.5;
      const double rcy = d.bbox_px.y + d.bbox_px.height * 0.5;
      const double rw = std::max(2.0, d.bbox_px.width);
      const double rh = std::max(2.0, d.bbox_px.height);
      const double lead = tr.missed == 0 ? 0.75 : 0.40;
      const double pcx = tr.cx + tr.vx * dt_sec * lead;
      const double pcy = tr.cy + tr.vy * dt_sec * lead;
      const cv::Rect2d pred_box(pcx - tr.w * 0.5, pcy - tr.h * 0.5, tr.w, tr.h);
      const cv::Rect2d cur_box(tr.cx - tr.w * 0.5, tr.cy - tr.h * 0.5, tr.w, tr.h);
      const double iou = std::max(openscopy::MicroPipeline::BoxIoU(d.bbox_px, pred_box),
                                  openscopy::MicroPipeline::BoxIoU(d.bbox_px, cur_box));
      const double diag = std::max(12.0, std::hypot(tr.w, tr.h));
      const double dist_ratio = std::hypot(rcx - pcx, rcy - pcy) / diag;
      const double d_area = rw * rh;
      const double t_area = std::max(4.0, tr.w * tr.h);
      const double area_ratio = std::min(d_area, t_area) / std::max(d_area, t_area);
      const double cls_bonus = (d.class_id == tr.committed_class) ? 0.08 : 0.0;

      if (strict_tier) {
        if (iou >= 0.28) return iou + cls_bonus;
        if (dist_ratio < 0.36 && area_ratio >= 0.45) {
          return 0.24 * (1.0 - dist_ratio / 0.36) + cls_bonus;
        }
        return 0.0;
      }
      if (iou >= 0.16) return iou + cls_bonus;
      const double max_dist = (tr.missed <= 3) ? 0.82 : 0.55;
      if (dist_ratio < max_dist && area_ratio >= 0.30) {
        return 0.24 * (1.0 - dist_ratio / max_dist) + cls_bonus;
      }
      return 0.0;
    };

    auto apply_match = [&](Track& tr, const openscopy::SpecimenDetection& d, bool is_high_tier) {
      const double rcx = d.bbox_px.x + d.bbox_px.width * 0.5;
      const double rcy = d.bbox_px.y + d.bbox_px.height * 0.5;
      const double rw = std::max(2.0, d.bbox_px.width);
      const double rh = std::max(2.0, d.bbox_px.height);
      const double rmaj = d.morph.major_px > 1.0 ? d.morph.major_px : std::max(rw, rh);
      const double rmin = d.morph.minor_px > 1.0 ? d.morph.minor_px : std::min(rw, rh);
      const double rarea = d.morph.area_px2 > 1.0 ? d.morph.area_px2 : (0.7854 * rmaj * rmin);
      const double rcirc = d.morph.circularity > 0.0 ? d.morph.circularity : 0.75;
      const double rang_rad = d.morph.angle_deg * (CV_PI / 180.0);

      const double prev_cx = tr.cx;
      const double prev_cy = tr.cy;
      const double disp = std::hypot(rcx - tr.cx, rcy - tr.cy);
      const double diag = std::max(12.0, std::hypot(tr.w, tr.h));
      const double disp_ratio = disp / diag;
      const double a_pos = std::clamp(0.40 + 1.35 * disp_ratio, 0.40, 0.90);
      const double a_sz = std::clamp(0.26 + 0.75 * disp_ratio, 0.26, 0.70);
      const double eff_dt = dt_sec * std::max(1, tr.missed + 1);
      const double inst_vx = (rcx - tr.cx) / eff_dt;
      const double inst_vy = (rcy - tr.cy) / eff_dt;
      tr.vx = 0.50 * inst_vx + 0.50 * tr.vx;
      tr.vy = 0.50 * inst_vy + 0.50 * tr.vy;
      tr.cx = a_pos * rcx + (1.0 - a_pos) * tr.cx;
      tr.cy = a_pos * rcy + (1.0 - a_pos) * tr.cy;
      tr.w = a_sz * rw + (1.0 - a_sz) * tr.w;
      tr.h = a_sz * rh + (1.0 - a_sz) * tr.h;
      tr.speed_px_s = std::hypot(tr.vx, tr.vy);

      tr.path_len_px += std::hypot(tr.cx - prev_cx, tr.cy - prev_cy);
      tr.elapsed_sec += dt_sec;

      tr.major_px = 0.36 * rmaj + 0.64 * tr.major_px;
      tr.minor_px = 0.36 * rmin + 0.64 * tr.minor_px;
      tr.area_px2 = 0.36 * rarea + 0.64 * tr.area_px2;
      tr.circularity = 0.32 * rcirc + 0.68 * tr.circularity;
      tr.cos2a = 0.38 * std::cos(2.0 * rang_rad) + 0.62 * tr.cos2a;
      tr.sin2a = 0.38 * std::sin(2.0 * rang_rad) + 0.62 * tr.sin2a;

      AppendTrailPoint(tr, tr.cx, tr.cy, ts_ms, false);

      int obs_cls = d.class_id;
      if (!d.scores.empty()) {
        obs_cls = static_cast<int>(std::max_element(d.scores.begin(), d.scores.end()) -
                                   d.scores.begin());
      }
      if (tr.scores.size() == d.scores.size() && !d.scores.empty()) {
        const float alpha = is_high_tier ? 0.38f : 0.18f;
        for (size_t k = 0; k < tr.scores.size(); ++k) {
          tr.scores[k] = alpha * d.scores[k] + (1.0f - alpha) * tr.scores[k];
        }
      }

      if (is_high_tier || obs_cls == tr.committed_class) {
        tr.vote_ring.push_back(obs_cls);
        while (static_cast<int>(tr.vote_ring.size()) > win_cap) tr.vote_ring.pop_front();
      }
      if (is_high_tier) tr.hits++;
      tr.missed = 0;

      // 7-frame sliding majority vote + 0.10 hysteresis switching.
      if (!tr.vote_ring.empty()) {
        std::map<int, int> counts;
        for (int c_id : tr.vote_ring) counts[c_id]++;
        int cand_cls = tr.committed_class;
        int best_votes = -1;
        float best_ema = -1.0f;
        for (const auto& [c_id, cnt] : counts) {
          const float s = (c_id >= 0 && c_id < static_cast<int>(tr.scores.size()))
                              ? tr.scores[static_cast<size_t>(c_id)]
                              : 0.0f;
          if (cnt > best_votes || (cnt == best_votes && s > best_ema)) {
            best_votes = cnt;
            best_ema = s;
            cand_cls = c_id;
          }
        }
        if (cand_cls != tr.committed_class) {
          const int cur_votes = counts[tr.committed_class];
          const float cur_ema =
              (tr.committed_class >= 0 && tr.committed_class < static_cast<int>(tr.scores.size()))
                  ? tr.scores[static_cast<size_t>(tr.committed_class)]
                  : 0.0f;
          if (tr.hits <= 2) {
            if (best_votes > cur_votes || (best_votes == cur_votes && best_ema > cur_ema)) {
              tr.committed_class = cand_cls;
            }
          } else {
            const int min_maj = (static_cast<int>(tr.vote_ring.size()) + 1) / 2;
            if (best_votes > cur_votes && best_votes >= min_maj && best_ema >= cur_ema + hyst) {
              tr.committed_class = cand_cls;
            }
          }
        }
      }
      if (!tr.scores.empty() && tr.committed_class >= 0 &&
          tr.committed_class < static_cast<int>(tr.scores.size())) {
        tr.conf = tr.scores[static_cast<size_t>(tr.committed_class)];
      } else {
        tr.conf = 0.5f * d.conf + 0.5f * tr.conf;
      }
    };

    // Stage 1: Greedy global-best association against high-confidence detections.
    struct CandPair {
      double score;
      size_t ti;
      size_t di;
    };
    std::vector<CandPair> hi_pairs;
    for (size_t ti = 0; ti < tracks_.size(); ++ti) {
      for (size_t di = 0; di < high_dets.size(); ++di) {
        const double sc = score_pair(tracks_[ti], high_dets[di], false);
        if (sc > 0.16) hi_pairs.push_back({sc, ti, di});
      }
    }
    std::sort(hi_pairs.begin(), hi_pairs.end(),
              [](const CandPair& a, const CandPair& b) { return a.score > b.score; });

    std::vector<bool> track_used(tracks_.size(), false);
    std::vector<bool> hi_used(high_dets.size(), false);
    for (const auto& cp : hi_pairs) {
      if (track_used[cp.ti] || hi_used[cp.di]) continue;
      track_used[cp.ti] = true;
      hi_used[cp.di] = true;
      apply_match(tracks_[cp.ti], high_dets[cp.di], true);
    }

    // Stage 2: ByteTrack continuation for unmatched already-confirmed tracks on brief blur/focus dips.
    if (!low_dets.empty()) {
      std::vector<CandPair> lo_pairs;
      for (size_t ti = 0; ti < tracks_.size(); ++ti) {
        if (track_used[ti]) continue;
        if (tracks_[ti].hits < min_confirm || tracks_[ti].missed > 5) continue;
        for (size_t di = 0; di < low_dets.size(); ++di) {
          const double sc = score_pair(tracks_[ti], low_dets[di], true);
          if (sc > 0.20) lo_pairs.push_back({sc, ti, di});
        }
      }
      std::sort(lo_pairs.begin(), lo_pairs.end(),
                [](const CandPair& a, const CandPair& b) { return a.score > b.score; });
      std::vector<bool> lo_used(low_dets.size(), false);
      for (const auto& cp : lo_pairs) {
        if (track_used[cp.ti] || lo_used[cp.di]) continue;
        track_used[cp.ti] = true;
        lo_used[cp.di] = true;
        apply_match(tracks_[cp.ti], low_dets[cp.di], false);
      }
    }

    // Spawn tentative tracks only from unmatched high-tier detections (never from low_dets).
    for (size_t di = 0; di < high_dets.size(); ++di) {
      if (hi_used[di]) continue;
      const auto& d = high_dets[di];
      const double rcx = d.bbox_px.x + d.bbox_px.width * 0.5;
      const double rcy = d.bbox_px.y + d.bbox_px.height * 0.5;
      const double rw = std::max(2.0, d.bbox_px.width);
      const double rh = std::max(2.0, d.bbox_px.height);
      const double rmaj = d.morph.major_px > 1.0 ? d.morph.major_px : std::max(rw, rh);
      const double rmin = d.morph.minor_px > 1.0 ? d.morph.minor_px : std::min(rw, rh);
      const double rarea = d.morph.area_px2 > 1.0 ? d.morph.area_px2 : (0.7854 * rmaj * rmin);
      const double rcirc = d.morph.circularity > 0.0 ? d.morph.circularity : 0.75;
      const double rang_rad = d.morph.angle_deg * (CV_PI / 180.0);

      Track nt;
      nt.cx = rcx;
      nt.cy = rcy;
      nt.origin_cx = rcx;
      nt.origin_cy = rcy;
      nt.w = rw;
      nt.h = rh;
      nt.major_px = rmaj;
      nt.minor_px = rmin;
      nt.area_px2 = rarea;
      nt.circularity = rcirc;
      nt.cos2a = std::cos(2.0 * rang_rad);
      nt.sin2a = std::sin(2.0 * rang_rad);
      nt.scores = d.scores;
      nt.committed_class = d.class_id;
      nt.vote_ring.push_back(d.class_id);
      nt.conf = d.conf;
      // Bootstrap initial paused/seek frame for clear targets while requiring strict multi-frame confirmation during playback.
      nt.hits = (steps_since_reset_ == 0 && d.conf >= 0.62f) ? min_confirm : 1;
      nt.missed = 0;
      AppendTrailPoint(nt, rcx, rcy, ts_ms, true);
      tracks_.push_back(std::move(nt));
      track_used.push_back(true);
    }
    ++steps_since_reset_;

    for (auto& tr : tracks_) {
      if (tr.hits >= min_confirm && tr.id == 0) tr.id = next_id_++;
    }

    // Stage 3: Two-stage coasting (visible hold <= 3 ticks; dormant re-ID memory <= 14 ticks).
    for (size_t i = 0; i < tracks_.size();) {
      auto& tr = tracks_[i];
      if (!track_used[i]) {
        tr.missed++;
        const int max_keep = (tr.hits >= min_confirm) ? 14 : 1;
        if (tr.missed > max_keep) {
          tracks_.erase(tracks_.begin() + static_cast<std::ptrdiff_t>(i));
          track_used.erase(track_used.begin() + static_cast<std::ptrdiff_t>(i));
          continue;
        }
        if (tr.missed <= 3) {
          tr.cx = std::clamp(tr.cx + tr.vx * dt_sec * 0.35, tr.w * 0.25, fw - tr.w * 0.25);
          tr.cy = std::clamp(tr.cy + tr.vy * dt_sec * 0.35, tr.h * 0.25, fh - tr.h * 0.25);
        }
      }
      ++i;
    }

    // Stage 4: Track-level NMS deduplication when two tracks converge onto the same organism.
    for (size_t i = 0; i < tracks_.size(); ++i) {
      for (size_t j = i + 1; j < tracks_.size();) {
        const cv::Rect2d bi(tracks_[i].cx - tracks_[i].w * 0.5, tracks_[i].cy - tracks_[i].h * 0.5,
                            tracks_[i].w, tracks_[i].h);
        const cv::Rect2d bj(tracks_[j].cx - tracks_[j].w * 0.5, tracks_[j].cy - tracks_[j].h * 0.5,
                            tracks_[j].w, tracks_[j].h);
        const double iou = openscopy::MicroPipeline::BoxIoU(bi, bj);
        if (iou > 0.52) {
          const bool keep_i = (tracks_[i].hits > tracks_[j].hits) ||
                              (tracks_[i].hits == tracks_[j].hits && tracks_[i].id < tracks_[j].id);
          if (keep_i) {
            tracks_.erase(tracks_.begin() + static_cast<std::ptrdiff_t>(j));
            continue;
          } else {
            tracks_.erase(tracks_.begin() + static_cast<std::ptrdiff_t>(i));
            --i;
            break;
          }
        }
        ++j;
      }
    }

    std::vector<os_live_roi_v2_t> out;
    for (const auto& tr : tracks_) {
      // Strictly enforce min_confirm_frames and hide dormant tracks (missed > 3).
      if (tr.hits < min_confirm || tr.missed > 3) continue;
      const float x1 = static_cast<float>(std::clamp((tr.cx - tr.w * 0.5) / fw, 0.0, 1.0));
      const float y1 = static_cast<float>(std::clamp((tr.cy - tr.h * 0.5) / fh, 0.0, 1.0));
      const float x2 = static_cast<float>(std::clamp((tr.cx + tr.w * 0.5) / fw, 0.0, 1.0));
      const float y2 = static_cast<float>(std::clamp((tr.cy + tr.h * 0.5) / fh, 0.0, 1.0));
      if (x2 > x1 + 1e-4f && y2 > y1 + 1e-4f) {
        const float decay =
            tr.missed == 0 ? 1.0f : (tr.missed == 1 ? 0.94f : (tr.missed == 2 ? 0.86f : 0.78f));
        const double net_disp_px = std::hypot(tr.cx - tr.origin_cx, tr.cy - tr.origin_cy);
        const double mean_spd_px =
            tr.elapsed_sec > 1e-3 ? (tr.path_len_px / tr.elapsed_sec) : tr.speed_px_s;
        const double lin =
            tr.path_len_px > 2.0 ? std::clamp(net_disp_px / tr.path_len_px, 0.0, 1.0) : 1.0;
        const double ang_deg = 0.5 * std::atan2(tr.sin2a, tr.cos2a) * (180.0 / CV_PI);

        os_live_roi_v2_t r{};
        r.x1_norm = x1;
        r.y1_norm = y1;
        r.x2_norm = x2;
        r.y2_norm = y2;
        r.conf = tr.conf * decay;
        r.major_px = static_cast<float>(tr.major_px);
        r.minor_px = static_cast<float>(std::min(tr.major_px, tr.minor_px));
        r.angle_deg = static_cast<float>(ang_deg);
        r.area_px2 = static_cast<float>(tr.area_px2);
        r.circularity = static_cast<float>(std::clamp(tr.circularity, 0.01, 1.0));
        r.speed_px_s = static_cast<float>(tr.speed_px_s);
        r.mean_speed_px_s = static_cast<float>(mean_spd_px);
        r.path_len_px = static_cast<float>(tr.path_len_px);
        r.net_disp_px = static_cast<float>(net_disp_px);
        r.linearity = static_cast<float>(lin);

        if (um_per_pixel > 0.0) {
          const double u = um_per_pixel;
          r.major_um = static_cast<float>(r.major_px * u);
          r.minor_um = static_cast<float>(r.minor_px * u);
          r.area_um2 = static_cast<float>(r.area_px2 * u * u);
          r.speed_um_s = static_cast<float>(r.speed_px_s * u);
          r.mean_speed_um_s = static_cast<float>(r.mean_speed_px_s * u);
          r.path_len_um = static_cast<float>(r.path_len_px * u);
          r.net_disp_um = static_cast<float>(r.net_disp_px * u);
        }

        r.track_id = tr.id;
        r.class_id = tr.committed_class;
        r.coasting = tr.missed;

        const int n_trail = std::min(static_cast<int>(tr.trail.size()), OS_LIVE_TRAIL_MAX);
        r.trail_count = n_trail;
        const size_t base = tr.trail.size() - static_cast<size_t>(n_trail);
        for (int k = 0; k < n_trail; ++k) {
          r.trail_x_norm[k] = static_cast<float>(std::clamp(tr.trail[base + k].x / fw, 0.0, 1.0));
          r.trail_y_norm[k] = static_cast<float>(std::clamp(tr.trail[base + k].y / fh, 0.0, 1.0));
        }
        if (r.trail_count > 0) {
          r.trail_x_norm[r.trail_count - 1] = static_cast<float>(std::clamp(tr.cx / fw, 0.0, 1.0));
          r.trail_y_norm[r.trail_count - 1] = static_cast<float>(std::clamp(tr.cy / fh, 0.0, 1.0));
        }
        out.push_back(r);
      }
    }
    return out;
  }

 private:
  struct Track {
    int id = 0;
    double cx = 0.0, cy = 0.0, w = 0.0, h = 0.0;
    double origin_cx = 0.0, origin_cy = 0.0;
    double vx = 0.0, vy = 0.0;
    double speed_px_s = 0.0;
    double path_len_px = 0.0;
    double elapsed_sec = 0.0;
    double major_px = 0.0, minor_px = 0.0, area_px2 = 0.0, circularity = 0.75;
    double cos2a = 1.0, sin2a = 0.0;
    double last_trail_ts_ms = -1e9;
    std::vector<cv::Point2d> trail;
    std::vector<float> scores;
    std::deque<int> vote_ring;
    int committed_class = 0;
    float conf = 0.0f;
    int hits = 0;
    int missed = 0;
  };

  static void AppendTrailPoint(Track& tr, double x, double y, double ts_ms, bool force) {
    if (!force && !tr.trail.empty()) {
      const auto& back = tr.trail.back();
      const double d = std::hypot(x - back.x, y - back.y);
      if (d < 2.2 && (ts_ms - tr.last_trail_ts_ms) < 110.0) return;
    }
    if (static_cast<int>(tr.trail.size()) >= OS_LIVE_TRAIL_MAX) {
      tr.trail.erase(tr.trail.begin());
    }
    tr.trail.emplace_back(x, y);
    tr.last_trail_ts_ms = ts_ms;
  }

  int next_id_ = 1;
  int steps_since_reset_ = 0;
  double last_ts_ms_ = -1.0;
  std::vector<Track> tracks_;
};

os_live_roi_t ToLegacyLiveRoi(const os_live_roi_v2_t& v2) {
  os_live_roi_t r{};
  r.x1_norm = v2.x1_norm;
  r.y1_norm = v2.y1_norm;
  r.x2_norm = v2.x2_norm;
  r.y2_norm = v2.y2_norm;
  r.conf = v2.conf;
  r.size_um = v2.major_um;
  r.speed_px_s = v2.speed_px_s;
  r.track_id = v2.track_id;
  r.class_id = v2.class_id;
  r.coasting = v2.coasting;
  return r;
}

void ExtractRgbaPatchAround(const cv::Mat& img,
                            cv::Point2d center_px,
                            uint8_t* out_rgba,
                            int32_t patch_side) {
  if (!out_rgba || patch_side <= 0 || img.empty()) return;
  const int side = std::clamp(static_cast<int>(patch_side), 3, 64);
  const int half = side / 2;
  const int cx = static_cast<int>(std::llround(center_px.x));
  const int cy = static_cast<int>(std::llround(center_px.y));

  cv::Mat bgr8;
  if (img.depth() == CV_8U && img.channels() == 3) {
    bgr8 = img;
  } else if (img.depth() == CV_8U && img.channels() == 1) {
    cv::cvtColor(img, bgr8, cv::COLOR_GRAY2BGR);
  } else if (img.depth() == CV_8U && img.channels() == 4) {
    cv::cvtColor(img, bgr8, cv::COLOR_BGRA2BGR);
  } else if (img.depth() == CV_16U) {
    cv::Mat tmp8;
    img.convertTo(tmp8, CV_8U, 1.0 / 257.0);
    if (tmp8.channels() == 1) {
      cv::cvtColor(tmp8, bgr8, cv::COLOR_GRAY2BGR);
    } else if (tmp8.channels() == 4) {
      cv::cvtColor(tmp8, bgr8, cv::COLOR_BGRA2BGR);
    } else {
      bgr8 = tmp8;
    }
  } else {
    return;
  }

  size_t dst = 0;
  for (int dy = 0; dy < side; ++dy) {
    const int sy = std::clamp(cy - half + dy, 0, bgr8.rows - 1);
    const auto* row = bgr8.ptr<cv::Vec3b>(sy);
    for (int dx = 0; dx < side; ++dx) {
      const int sx = std::clamp(cx - half + dx, 0, bgr8.cols - 1);
      const cv::Vec3b px = row[sx];
      out_rgba[dst++] = px[2];
      out_rgba[dst++] = px[1];
      out_rgba[dst++] = px[0];
      out_rgba[dst++] = 255;
    }
  }
}

void SnapNormalizedAndSample(const cv::Mat& view_img,
                             double x_norm,
                             double y_norm,
                             int32_t radius_px,
                             double* out_x_norm,
                             double* out_y_norm,
                             double* out_strength,
                             int32_t* out_snapped,
                             uint8_t* out_rgba_patch,
                             int32_t patch_side) {
  const double cx_n = std::clamp(x_norm, 0.0, 1.0);
  const double cy_n = std::clamp(y_norm, 0.0, 1.0);
  if (view_img.empty() || view_img.cols < 2 || view_img.rows < 2) {
    if (out_x_norm) *out_x_norm = cx_n;
    if (out_y_norm) *out_y_norm = cy_n;
    if (out_strength) *out_strength = 0.0;
    if (out_snapped) *out_snapped = 0;
    return;
  }

  const double w = static_cast<double>(view_img.cols);
  const double h = static_cast<double>(view_img.rows);
  const cv::Point2d q_px(cx_n * (w - 1.0), cy_n * (h - 1.0));
  openscopy::EdgeSnapResult sr;
  if (radius_px > 0) {
    sr = openscopy::ScaleBar::SnapEdgeSubpixel(view_img, q_px, radius_px);
  } else {
    sr.snapped_px = q_px;
  }
  const cv::Point2d final_px = sr.snapped ? sr.snapped_px : q_px;

  if (out_x_norm) *out_x_norm = std::clamp(final_px.x / std::max(1.0, w - 1.0), 0.0, 1.0);
  if (out_y_norm) *out_y_norm = std::clamp(final_px.y / std::max(1.0, h - 1.0), 0.0, 1.0);
  if (out_strength) *out_strength = sr.edge_strength;
  if (out_snapped) *out_snapped = sr.snapped ? 1 : 0;
  if (out_rgba_patch && patch_side > 0) {
    ExtractRgbaPatchAround(view_img, final_px, out_rgba_patch, patch_side);
  }
}

}  // namespace

struct os_live_video_session_t {
  std::mutex mu;
  std::string model_dir;
  openscopy::DevicePreference device_pref = openscopy::DevicePreference::kAuto;
  std::string provider = "None";
  std::vector<std::string> names_en;
  std::vector<std::string> names_zh;

  bool is_open = false;
  bool is_static_image = false;
  bool is_sequence_dir = false;
  cv::VideoCapture cap;
  cv::Mat static_bgr;
  std::vector<fs::path> seq_files;

  int width = 0;
  int height = 0;
  double fps = 30.0;
  int64_t total_frames = 0;
  double duration_sec = 0.0;
  openscopy::EyepieceCrop crop;

  int64_t decoded_idx = -1;
  cv::Mat decoded_bgr;
  int64_t last_inferred_idx = -1;
  double last_um_per_pixel = -1.0;
  double last_infer_ms = 0.0;
  double last_query_ts_ms = -1.0;
  std::vector<os_live_roi_v2_t> cached_rois;
  StabilizedRoiTracker stabilizer;

  void SyncMetadataFromPipe(const openscopy::MicroPipeline* pipe) {
    if (!pipe) return;
    provider = pipe->Provider();
    const int k = static_cast<int>(pipe->Package().taxonomy.size());
    if (static_cast<int>(names_en.size()) != k) {
      names_en.resize(k);
      names_zh.resize(k);
      for (int i = 0; i < k; ++i) {
        names_en[i] = pipe->ClassName(i, false);
        names_zh[i] = pipe->ClassName(i, true);
        if (names_zh[i].empty()) names_zh[i] = names_en[i];
      }
    }
  }
};

extern "C" {

os_status_t os_live_video_session_create(const char* model_dir,
                                         int32_t device_pref,
                                         os_live_video_session_t** out_session) {
  if (!out_session) return OS_ERR_INVALID_ARG;
  *out_session = nullptr;
  auto s = std::make_unique<os_live_video_session_t>();
  if (model_dir) s->model_dir = model_dir;
  s->device_pref = MapDevicePref(device_pref);
  if (!s->model_dir.empty() && openscopy::InferSession::IsOrtEnabled()) {
    std::unique_lock<std::mutex> lk;
    if (auto* pipe = AcquireSharedPipelineLocked(s->model_dir, s->device_pref, lk)) {
      s->SyncMetadataFromPipe(pipe);
    }
  }
  *out_session = s.release();
  return OS_OK;
}

os_status_t os_live_video_session_open(os_live_video_session_t* session,
                                       const char* media_path,
                                       int32_t auto_crop_eyepiece) {
  if (!session || !media_path) return OS_ERR_INVALID_ARG;
  const fs::path fs_in = Utf8ToPath(media_path);
  if (!fs::exists(fs_in)) return OS_ERR_IO;

  std::lock_guard<std::mutex> lk(session->mu);
  if (session->cap.isOpened()) session->cap.release();
  session->static_bgr.release();
  session->seq_files.clear();
  session->decoded_bgr.release();
  session->decoded_idx = -1;
  session->last_inferred_idx = -1;
  session->last_query_ts_ms = -1.0;
  session->cached_rois.clear();
  session->stabilizer.Reset();
  session->crop = {};
  session->is_open = false;
  session->is_static_image = false;
  session->is_sequence_dir = false;

  cv::Mat first_frame;
  if (fs::is_directory(fs_in)) {
    for (const auto& entry : fs::directory_iterator(fs_in)) {
      if (entry.is_regular_file() && IsImageFileExt(entry.path())) {
        session->seq_files.push_back(entry.path());
      }
    }
    std::sort(session->seq_files.begin(), session->seq_files.end());
    if (session->seq_files.empty()) return OS_ERR_IO;
    first_frame = cv::imread(PathToU8(session->seq_files.front()), cv::IMREAD_COLOR);
    if (first_frame.empty()) return OS_ERR_IO;
    session->is_sequence_dir = true;
    session->fps = 12.0;
    session->total_frames = static_cast<int64_t>(session->seq_files.size());
    session->duration_sec = session->total_frames / session->fps;
    session->decoded_bgr = first_frame;
    session->decoded_idx = 0;
  } else if (IsImageFileExt(fs_in)) {
    first_frame = cv::imread(media_path, cv::IMREAD_COLOR);
    if (first_frame.empty()) return OS_ERR_IO;
    session->is_static_image = true;
    session->static_bgr = first_frame;
    session->fps = 30.0;
    session->total_frames = 1;
    session->duration_sec = 0.0;
    session->decoded_bgr = first_frame;
    session->decoded_idx = 0;
  } else {
    if (!session->cap.open(media_path)) return OS_ERR_IO;
    const double raw_fps = session->cap.get(cv::CAP_PROP_FPS);
    session->fps = raw_fps > 0.5 ? raw_fps : 30.0;
    session->total_frames =
        std::max<int64_t>(1, static_cast<int64_t>(session->cap.get(cv::CAP_PROP_FRAME_COUNT)));
    session->duration_sec = session->total_frames / session->fps;
    if (!session->cap.read(first_frame) || first_frame.empty()) return OS_ERR_IO;
    session->decoded_bgr = first_frame;
    session->decoded_idx = 0;
  }

  session->width = first_frame.cols;
  session->height = first_frame.rows;
  if (auto_crop_eyepiece != 0) {
    session->crop = openscopy::MicroIsp::DetectEyepieceCircle(first_frame);
  }
  session->is_open = true;
  return OS_OK;
}

os_status_t os_live_video_session_step_v2(os_live_video_session_t* session,
                                          double playback_ts_ms,
                                          double um_per_pixel,
                                          os_live_roi_v2_t* out_rois,
                                          int32_t capacity,
                                          int32_t* out_count,
                                          os_live_step_info_t* out_info) {
  if (!session || !out_count) return OS_ERR_INVALID_ARG;
  std::lock_guard<std::mutex> lk(session->mu);
  if (!session->is_open) return OS_ERR_INVALID_ARG;

  const double clamped_ms = std::max(0.0, playback_ts_ms);
  int64_t target_idx = 0;
  if (!session->is_static_image && session->total_frames > 1) {
    target_idx = std::clamp<int64_t>(
        static_cast<int64_t>(std::llround((clamped_ms * 0.001) * session->fps)),
        0,
        session->total_frames - 1);
  }

  // Return cached stabilized ROIs immediately when paused on the exact same video frame.
  if (target_idx == session->last_inferred_idx &&
      std::abs(um_per_pixel - session->last_um_per_pixel) < 1e-9) {
    *out_count = static_cast<int32_t>(session->cached_rois.size());
    const int32_t n = (out_rois && capacity > 0) ? std::min(*out_count, capacity) : 0;
    for (int32_t i = 0; i < n; ++i) out_rois[i] = session->cached_rois[i];
    if (out_info) {
      out_info->video_width = session->width;
      out_info->video_height = session->height;
      out_info->video_fps = session->fps;
      out_info->video_duration_sec = session->duration_sec;
      out_info->frame_ts_ms = clamped_ms;
      out_info->infer_ms = 0.0;
      out_info->eyepiece_cropped = session->crop.valid ? 1 : 0;
    }
    return OS_OK;
  }

  // Reset temporal tracker on backward loop wrap or large user seek jumps (> 1.5 s).
  if (session->last_query_ts_ms >= 0.0 &&
      (clamped_ms < session->last_query_ts_ms - 120.0 ||
       std::abs(clamped_ms - session->last_query_ts_ms) > 1500.0)) {
    session->stabilizer.Reset();
  }
  session->last_query_ts_ms = clamped_ms;

  if (session->is_static_image) {
    session->decoded_bgr = session->static_bgr;
    session->decoded_idx = 0;
  } else if (session->is_sequence_dir) {
    if (target_idx != session->decoded_idx) {
      cv::Mat img = cv::imread(PathToU8(session->seq_files[static_cast<size_t>(target_idx)]),
                               cv::IMREAD_COLOR);
      if (!img.empty()) {
        session->decoded_bgr = std::move(img);
        session->decoded_idx = target_idx;
      }
    }
  } else if (target_idx != session->decoded_idx) {
    const int64_t delta = target_idx - session->decoded_idx;
    cv::Mat frame;
    if (delta > 0 && delta <= 24) {
      for (int64_t s = 0; s < delta - 1; ++s) {
        if (!session->cap.grab()) break;
      }
      if (session->cap.read(frame) && !frame.empty()) {
        session->decoded_bgr = std::move(frame);
        session->decoded_idx = target_idx;
      }
    } else {
      session->cap.set(cv::CAP_PROP_POS_FRAMES, static_cast<double>(target_idx));
      if (session->cap.read(frame) && !frame.empty()) {
        session->decoded_bgr = std::move(frame);
        session->decoded_idx = target_idx;
      }
    }
  }

  double infer_ms = 0.0;
  if (!session->decoded_bgr.empty() && !session->model_dir.empty() &&
      openscopy::InferSession::IsOrtEnabled()) {
    const cv::Mat roi_bgr = session->crop.valid
                                ? openscopy::MicroIsp::CropFrame(session->decoded_bgr, session->crop)
                                : session->decoded_bgr;
    std::vector<openscopy::SpecimenDetection> high_dets;
    std::vector<openscopy::SpecimenDetection> low_dets;
    int min_confirm = session->is_static_image ? 1 : 2;
    int vote_win = 7;
    double switch_hyst = 0.10;
    bool ran = false;
    {
      std::unique_lock<std::mutex> pipe_lk;
      if (auto* pipe =
              AcquireSharedPipelineLocked(session->model_dir, session->device_pref, pipe_lk)) {
        const auto& tcfg = pipe->Package().tracker;
        if (!session->is_static_image) {
          min_confirm = std::max(2, tcfg.min_confirm_frames);
        }
        vote_win = std::max(1, tcfg.vote_window);
        switch_hyst = std::max(0.0, tcfg.switch_hysteresis);
        if (session->stabilizer.HasConfirmedTracks(min_confirm)) {
          ran = pipe->RunFrameTwoTier(roi_bgr, high_dets, low_dets, 0.25, 0.08, um_per_pixel,
                                      &infer_ms);
        } else {
          ran = pipe->RunFrame(roi_bgr, high_dets, nullptr, session->fps, um_per_pixel, &infer_ms);
        }
        session->SyncMetadataFromPipe(pipe);
      }
    }
    if (ran) {
      if (session->crop.valid) {
        for (auto& d : high_dets) {
          d.bbox_px.x += session->crop.roi.x;
          d.bbox_px.y += session->crop.roi.y;
        }
        for (auto& d : low_dets) {
          d.bbox_px.x += session->crop.roi.x;
          d.bbox_px.y += session->crop.roi.y;
        }
      }
      session->cached_rois =
          session->stabilizer.Update(high_dets, low_dets, clamped_ms, session->width,
                                     session->height, um_per_pixel, min_confirm, vote_win,
                                     switch_hyst);
    }
  } else {
    session->cached_rois.clear();
  }

  session->last_inferred_idx = target_idx;
  session->last_um_per_pixel = um_per_pixel;
  session->last_infer_ms = infer_ms;

  *out_count = static_cast<int32_t>(session->cached_rois.size());
  const int32_t n = (out_rois && capacity > 0) ? std::min(*out_count, capacity) : 0;
  for (int32_t i = 0; i < n; ++i) out_rois[i] = session->cached_rois[i];
  if (out_info) {
    out_info->video_width = session->width;
    out_info->video_height = session->height;
    out_info->video_fps = session->fps;
    out_info->video_duration_sec = session->duration_sec;
    out_info->frame_ts_ms = clamped_ms;
    out_info->infer_ms = infer_ms;
    out_info->eyepiece_cropped = session->crop.valid ? 1 : 0;
  }
  return OS_OK;
}

os_status_t os_live_video_session_step(os_live_video_session_t* session,
                                       double playback_ts_ms,
                                       double um_per_pixel,
                                       os_live_roi_t* out_rois,
                                       int32_t capacity,
                                       int32_t* out_count,
                                       os_live_step_info_t* out_info) {
  if (!session || !out_count) return OS_ERR_INVALID_ARG;
  std::vector<os_live_roi_v2_t> tmp(capacity > 0 ? static_cast<size_t>(capacity) : 0);
  const os_status_t st = os_live_video_session_step_v2(
      session, playback_ts_ms, um_per_pixel, tmp.empty() ? nullptr : tmp.data(), capacity,
      out_count, out_info);
  if (st != OS_OK) return st;
  const int32_t n = (out_rois && capacity > 0) ? std::min(*out_count, capacity) : 0;
  for (int32_t i = 0; i < n; ++i) out_rois[i] = ToLegacyLiveRoi(tmp[static_cast<size_t>(i)]);
  return OS_OK;
}

os_status_t os_live_video_session_snap_point(os_live_video_session_t* session,
                                             double x_norm,
                                             double y_norm,
                                             int32_t radius_px,
                                             int32_t use_eyepiece_crop_space,
                                             double* out_x_norm,
                                             double* out_y_norm,
                                             double* out_strength,
                                             int32_t* out_snapped,
                                             uint8_t* out_rgba_patch,
                                             int32_t patch_side) {
  if (!session) return OS_ERR_INVALID_ARG;
  std::lock_guard<std::mutex> lk(session->mu);
  if (!session->is_open || session->decoded_bgr.empty()) return OS_ERR_INVALID_ARG;
  const cv::Mat view = (use_eyepiece_crop_space != 0 && session->crop.valid)
                           ? openscopy::MicroIsp::CropFrame(session->decoded_bgr, session->crop)
                           : session->decoded_bgr;
  SnapNormalizedAndSample(view, x_norm, y_norm, radius_px, out_x_norm, out_y_norm, out_strength,
                          out_snapped, out_rgba_patch, patch_side);
  return OS_OK;
}

os_status_t os_snap_image_edge_point(const char* image_path_utf8,
                                     double x_norm,
                                     double y_norm,
                                     int32_t radius_px,
                                     double* out_x_norm,
                                     double* out_y_norm,
                                     double* out_strength,
                                     int32_t* out_snapped,
                                     uint8_t* out_rgba_patch,
                                     int32_t patch_side) {
  if (!image_path_utf8 || image_path_utf8[0] == '\0') return OS_ERR_INVALID_ARG;
  static std::mutex cache_mu;
  static std::string cached_path;
  static fs::file_time_type cached_mtime{};
  static cv::Mat cached_img;

  cv::Mat img;
  {
    std::lock_guard<std::mutex> lk(cache_mu);
    const fs::path p = Utf8ToPath(image_path_utf8);
    std::error_code ec;
    if (!fs::exists(p, ec)) return OS_ERR_IO;
    const auto mt = fs::last_write_time(p, ec);
    if (cached_path == image_path_utf8 && mt == cached_mtime && !cached_img.empty()) {
      img = cached_img;
    } else {
      img = cv::imread(PathToU8(p), cv::IMREAD_UNCHANGED);
      if (img.empty()) return OS_ERR_IO;
      cached_path = image_path_utf8;
      cached_mtime = mt;
      cached_img = img;
    }
  }
  SnapNormalizedAndSample(img, x_norm, y_norm, radius_px, out_x_norm, out_y_norm, out_strength,
                          out_snapped, out_rgba_patch, patch_side);
  return OS_OK;
}

os_status_t os_export_calibrated_tiff(const char* input_image_path_utf8,
                                      const char* output_tiff_path_utf8,
                                      double um_per_pixel,
                                      const char* objective_label_ascii,
                                      const char* illumination_label_ascii,
                                      int32_t burn_scale_bar) {
  if (!input_image_path_utf8 || !output_tiff_path_utf8 ||
      input_image_path_utf8[0] == '\0' || output_tiff_path_utf8[0] == '\0') {
    return OS_ERR_INVALID_ARG;
  }
  try {
    const fs::path fs_in = Utf8ToPath(input_image_path_utf8);
    if (!fs::exists(fs_in)) return OS_ERR_IO;
    cv::Mat img = cv::imread(PathToU8(fs_in), cv::IMREAD_UNCHANGED);
    if (img.empty()) return OS_ERR_IO;

    openscopy::CalibrationProfile cal;
    cal.um_per_pixel = um_per_pixel;
    if (objective_label_ascii) cal.objective_label = objective_label_ascii;
    if (illumination_label_ascii) cal.illumination_label = illumination_label_ascii;

    if (burn_scale_bar != 0 && img.depth() == CV_8U && img.channels() == 3) {
      img = openscopy::ScaleBar::DrawOverlay(img, cal);
    }
    std::string err;
    return openscopy::ScaleBar::WriteCalibratedTiff(img, output_tiff_path_utf8, cal, &err)
               ? OS_OK
               : OS_ERR_IO;
  } catch (...) {
    return OS_ERR_PROCESSING;
  }
}

const char* os_live_video_session_provider(const os_live_video_session_t* session) {
  return session ? session->provider.c_str() : "None";
}

const char* os_live_video_session_class_name(const os_live_video_session_t* session,
                                             int32_t class_id,
                                             int32_t zh) {
  if (!session || class_id < 0) return "";
  const auto& vec = (zh != 0) ? session->names_zh : session->names_en;
  if (static_cast<size_t>(class_id) >= vec.size()) return "";
  return vec[static_cast<size_t>(class_id)].c_str();
}

void os_live_video_session_destroy(os_live_video_session_t* session) { delete session; }

}  // extern "C"

namespace {

cv::Mat ReadSingleRepresentativeFrame(const fs::path& p, const std::string& u8_path) {
  if (fs::is_directory(p)) {
    openscopy::ImageSequenceSource seq(u8_path, 1.0);
    if (!seq.Open()) return {};
    const int64_t total = std::max<int64_t>(1, seq.Metadata().frame_count);
    for (int64_t i = 0; i < total / 2; ++i) {
      if (!seq.SkipFrame()) break;
    }
    openscopy::FramePacket pkt;
    if (!seq.NextFrame(pkt)) return {};
    seq.Close();
    return pkt.bgr;
  }
  if (IsImageFileExt(p)) {
    return cv::imread(u8_path, cv::IMREAD_COLOR);
  }
  cv::VideoCapture cap(u8_path);
  if (!cap.isOpened()) return {};
  const int64_t total = static_cast<int64_t>(cap.get(cv::CAP_PROP_FRAME_COUNT));
  if (total > 2) cap.set(cv::CAP_PROP_POS_FRAMES, static_cast<double>(total / 2));
  cv::Mat f;
  if (!cap.read(f) || f.empty()) {
    cap.set(cv::CAP_PROP_POS_FRAMES, 0.0);
    cap.read(f);
  }
  return f;
}

cv::Mat ComposeSideBySideFrame(const cv::Mat& left_in,
                               const cv::Mat& right_in,
                               const std::string& left_lbl,
                               const std::string& right_lbl,
                               int max_total_w,
                               int max_total_h,
                               bool even_dims) {
  const int panel_h = std::max({16, left_in.rows, right_in.rows});
  auto fit_height = [&](const cv::Mat& src) {
    const double sc = static_cast<double>(panel_h) / std::max(1, src.rows);
    const int w = std::max(16, static_cast<int>(std::lround(src.cols * sc)));
    if (w == src.cols && panel_h == src.rows) return src;
    cv::Mat out;
    cv::resize(src, out, cv::Size(w, panel_h), 0.0, 0.0,
               sc < 1.0 ? cv::INTER_AREA : cv::INTER_CUBIC);
    return out;
  };

  const cv::Mat left_fit = fit_height(left_in);
  const cv::Mat right_fit = fit_height(right_in);

  const int bar_h = std::clamp(panel_h / 14, 30, 44);
  const double font_sc = std::clamp(bar_h / 48.0, 0.48, 0.82);

  auto build_panel = [&](const cv::Mat& img, const std::string& lbl, const cv::Scalar& accent) {
    cv::Mat p(panel_h + bar_h, img.cols, CV_8UC3, cv::Scalar(16, 20, 26));
    img.copyTo(p(cv::Rect(0, 0, img.cols, panel_h)));
    int base = 0;
    double eff_sc = font_sc;
    int thick = (bar_h >= 40 && eff_sc >= 0.65) ? 2 : 1;
    cv::Size tsz = cv::getTextSize(lbl, cv::FONT_HERSHEY_SIMPLEX, eff_sc, thick, &base);
    const int max_tw = std::max(24, img.cols - 34);
    if (tsz.width > max_tw) {
      eff_sc = std::max(0.32, eff_sc * (static_cast<double>(max_tw) / tsz.width));
      thick = 1;
      tsz = cv::getTextSize(lbl, cv::FONT_HERSHEY_SIMPLEX, eff_sc, thick, &base);
    }
    const int ty = panel_h + (bar_h + tsz.height) / 2 - 1;
    cv::circle(p, cv::Point(14, panel_h + bar_h / 2), 4, accent, cv::FILLED, cv::LINE_AA);
    cv::putText(p, lbl, cv::Point(26, ty), cv::FONT_HERSHEY_SIMPLEX, eff_sc,
                cv::Scalar(235, 240, 246), thick, cv::LINE_AA);
    return p;
  };

  cv::Mat pl = build_panel(left_fit, left_lbl, cv::Scalar(130, 142, 160));
  cv::Mat pr = build_panel(right_fit, right_lbl, cv::Scalar(248, 189, 56));
  cv::Mat sep(pl.rows, 4, CV_8UC3, cv::Scalar(48, 58, 74));
  cv::Mat combined;
  const std::vector<cv::Mat> parts = {pl, sep, pr};
  cv::hconcat(parts, combined);

  double scale = 1.0;
  if (max_total_w > 0 && combined.cols > max_total_w) {
    scale = std::min(scale, static_cast<double>(max_total_w) / combined.cols);
  }
  if (max_total_h > 0 && combined.rows > max_total_h) {
    scale = std::min(scale, static_cast<double>(max_total_h) / combined.rows);
  }
  if (scale < 0.999) {
    const int nw = std::max(4, static_cast<int>(std::lround(combined.cols * scale)));
    const int nh = std::max(4, static_cast<int>(std::lround(combined.rows * scale)));
    cv::resize(combined, combined, cv::Size(nw, nh), 0.0, 0.0, cv::INTER_AREA);
  }
  if (even_dims) {
    const int ew = std::max(2, combined.cols & ~1);
    const int eh = std::max(2, combined.rows & ~1);
    if (ew != combined.cols || eh != combined.rows) {
      combined = combined(cv::Rect(0, 0, ew, eh)).clone();
    }
  }
  return combined;
}

}  // namespace

extern "C" {

os_status_t os_export_side_by_side(const char* left_before_path,
                                   const char* right_after_path,
                                   const char* output_path,
                                   const char* left_label_ascii,
                                   const char* right_label_ascii,
                                   int32_t auto_crop_left_eyepiece,
                                   double extra_um_per_pixel,
                                   const char* objective_label_ascii,
                                   const char* illumination_label_ascii) {
  if (!left_before_path || !right_after_path || !output_path ||
      left_before_path[0] == '\0' || right_after_path[0] == '\0' || output_path[0] == '\0') {
    return OS_ERR_INVALID_ARG;
  }
  try {
    const fs::path fs_left = Utf8ToPath(left_before_path);
    const fs::path fs_right = Utf8ToPath(right_after_path);
    const fs::path fs_out = Utf8ToPath(output_path);
    if (!fs::exists(fs_left) || !fs::exists(fs_right)) return OS_ERR_IO;
    if (fs_out.has_parent_path()) {
      std::error_code ec;
      fs::create_directories(fs_out.parent_path(), ec);
    }

    const std::string l_lbl =
        (left_label_ascii && left_label_ascii[0] != '\0') ? left_label_ascii : "Original";
    const std::string r_lbl =
        (right_label_ascii && right_label_ascii[0] != '\0') ? right_label_ascii : "OpenScopy";

    openscopy::CalibrationProfile extra_cal;
    extra_cal.um_per_pixel = extra_um_per_pixel;
    if (objective_label_ascii) extra_cal.objective_label = objective_label_ascii;
    if (illumination_label_ascii) extra_cal.illumination_label = illumination_label_ascii;
    const bool draw_extra_cal =
        extra_cal.um_per_pixel > 0.0 || !extra_cal.objective_label.empty() ||
        !extra_cal.illumination_label.empty();

    if (IsImageFileExt(fs_out)) {
      cv::Mat left = ReadSingleRepresentativeFrame(fs_left, left_before_path);
      cv::Mat right = ReadSingleRepresentativeFrame(fs_right, right_after_path);
      if (left.empty() || right.empty()) return OS_ERR_IO;
      if (auto_crop_left_eyepiece != 0) {
        const auto crop = openscopy::MicroIsp::DetectEyepieceCircle(left);
        if (crop.valid) left = openscopy::MicroIsp::CropFrame(left, crop);
      }
      if (draw_extra_cal) right = openscopy::ScaleBar::DrawOverlay(right, extra_cal);
      const cv::Mat out = ComposeSideBySideFrame(left, right, l_lbl, r_lbl, 3840, 2160, false);
      return cv::imwrite(output_path, out) ? OS_OK : OS_ERR_IO;
    }

    openscopy::VideoFileSource right_src(right_after_path);
    if (!right_src.Open()) return OS_ERR_IO;
    const auto r_meta = right_src.Metadata();
    const double fps = r_meta.fps > 0.1 ? r_meta.fps : 30.0;

    std::unique_ptr<openscopy::IFrameSource> left_src;
    if (fs::is_directory(fs_left)) {
      left_src = std::make_unique<openscopy::ImageSequenceSource>(left_before_path, 1.0 / fps);
    } else {
      left_src = std::make_unique<openscopy::VideoFileSource>(left_before_path);
    }
    const bool left_is_single_img = !fs::is_directory(fs_left) && IsImageFileExt(fs_left);
    cv::Mat static_left;
    if (left_is_single_img) {
      static_left = cv::imread(left_before_path, cv::IMREAD_COLOR);
      if (static_left.empty()) return OS_ERR_IO;
    } else if (!left_src->Open()) {
      return OS_ERR_IO;
    }

    const int64_t n_right = std::max<int64_t>(1, r_meta.frame_count);
    const int64_t n_left =
        left_is_single_img ? 1 : std::max<int64_t>(1, left_src->Metadata().frame_count);
    const bool resample_left = (!left_is_single_img && n_right > 1 && n_left > n_right * 6 / 5);

    openscopy::EyepieceCrop left_crop;
    bool crop_probed = false;
    cv::Mat last_left = static_left;
    int64_t left_cursor = -1;
    cv::VideoWriter writer;
    int written = 0;

    openscopy::FramePacket rpkt;
    int64_t ri = 0;
    while (right_src.NextFrame(rpkt)) {
      if (!left_is_single_img) {
        const int64_t target_li =
            resample_left
                ? static_cast<int64_t>(std::llround(
                      static_cast<double>(std::min(ri, n_right - 1)) *
                      static_cast<double>(n_left - 1) / static_cast<double>(n_right - 1)))
                : (left_cursor + 1);
        while (left_cursor + 1 < target_li) {
          if (!left_src->SkipFrame()) break;
          ++left_cursor;
        }
        openscopy::FramePacket lpkt;
        if (left_cursor < target_li && left_src->NextFrame(lpkt)) {
          last_left = std::move(lpkt.bgr);
          ++left_cursor;
        }
      }
      if (last_left.empty()) last_left = rpkt.bgr;
      if (auto_crop_left_eyepiece != 0 && !crop_probed) {
        left_crop = openscopy::MicroIsp::DetectEyepieceCircle(last_left);
        crop_probed = true;
      }
      const cv::Mat left_use =
          left_crop.valid ? openscopy::MicroIsp::CropFrame(last_left, left_crop) : last_left;
      const cv::Mat right_use =
          draw_extra_cal ? openscopy::ScaleBar::DrawOverlay(rpkt.bgr, extra_cal) : rpkt.bgr;

      // Clamp to 1920x1080 even dimensions so Windows Media Foundation H.264 encoder always opens.
      const cv::Mat comp = ComposeSideBySideFrame(left_use, right_use, l_lbl, r_lbl, 1920, 1080, true);
      if (!writer.isOpened()) {
        if (!OpenH264OrFallbackWriter(writer, output_path, fps, comp.size())) {
          right_src.Close();
          if (!left_is_single_img) left_src->Close();
          return OS_ERR_IO;
        }
      }
      writer.write(comp);
      ++written;
      ++ri;
    }
    if (writer.isOpened()) writer.release();
    right_src.Close();
    if (!left_is_single_img) left_src->Close();
    return written > 0 ? OS_OK : OS_ERR_PROCESSING;
  } catch (...) {
    return OS_ERR_PROCESSING;
  }
}

}  // extern "C"
