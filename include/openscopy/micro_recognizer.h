#pragma once

#include <condition_variable>
#include <cstdint>
#include <deque>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include <opencv2/core.hpp>

#include "openscopy/infer_session.h"
#include "openscopy/model_package.h"
#include "openscopy/simple_isp.h"

namespace openscopy {

struct LetterboxInfo {
  double scale = 1.0;
  int pad_x = 0;
  int pad_y = 0;
  int new_w = 0;
  int new_h = 0;
};

struct SpecimenMorphometry {
  double major_px = 0.0;       // Max Feret's caliper length
  double minor_px = 0.0;       // Orthogonal true body width
  double angle_deg = 0.0;      // Major axis angle in [-90, +90] degrees
  double area_px2 = 0.0;       // Projected contour area
  double perimeter_px = 0.0;
  double circularity = 0.0;    // (0, 1], 1.0 for perfect circle
  double aspect_ratio = 1.0;   // major / minor >= 1.0
  bool from_contour = false;   // false when falling back to inscribed ellipse
};

struct SpecimenDetection {
  cv::Rect2d bbox_px;            // original-image pixels
  float roi_side_canvas = 0.0f;  // max(w, h) on the letterbox canvas
  int class_id = -1;
  float conf = 0.0f;             // EMA-smoothed top-1 score when tracked
  float margin = 0.0f;           // raw top1 - top2 of the kept anchor
  std::vector<float> scores;     // raw class scores of the kept anchor
  int track_id = 0;              // 0 when untracked
  double speed_px_s = 0.0;
  SpecimenMorphometry morph;
  // 0 when uncalibrated (never fabricate micrometers).
  double size_um = 0.0;
  double minor_um = 0.0;
  double area_um2 = 0.0;
  double speed_um_s = 0.0;
};

struct RecognizeOptions {
  DevicePreference device_pref = DevicePreference::kAuto;
  int intra_op_threads = 0;
  float conf_override = -1.0f;  // < 0 uses manifest postprocess.conf
  int frame_stride = 1;
  int max_frames = 0;  // 0 = all
  double um_per_pixel = 0.0;
  bool enforce_commercial_gate = false;
};

struct OfflineRecognizeReport {
  bool ok = false;
  PackageStatus load_status = PackageStatus::kOk;
  std::string note;
  std::string provider;
  std::string variant;
  std::string fallback_reason;
  int frames_processed = 0;
  int unique_tracks = 0;
  double avg_infer_ms = 0.0;
  double elapsed_ms = 0.0;
  std::map<std::string, int> class_counts;  // per-frame detection counts
};

// Mirrors SimpleMicroTracker in ml/infer_v5_1stage.py (sliding majority vote + hysteresis).
class IoUTracker {
 public:
  explicit IoUTracker(const TrackerConfig& cfg = {}) : cfg_(cfg) {}

  void Reset();
  void Update(std::vector<SpecimenDetection>& dets, double fps);
  int UniqueTrackCount() const { return next_confirmed_id_ - 1; }

 private:
  struct Track {
    int public_id = 0;
    cv::Rect2d bbox;
    double vx = 0.0;
    double vy = 0.0;
    std::vector<float> scores;
    std::deque<int> vote_ring;
    int committed_class = 0;
    double speed_px_s = 0.0;
    int hits = 0;
    int missed = 0;
  };

  TrackerConfig cfg_;
  int next_id_ = 1;
  int next_confirmed_id_ = 1;
  std::map<int, Track> tracks_;
};

// V5 single-stage detect+classify engine (one ONNX session, mirrors SingleStageMicroPipeline).
class MicroPipeline {
 public:
  PackageStatus Load(const std::string& model_dir,
                     const RecognizeOptions& opts = {},
                     std::string* err = nullptr);
  bool IsLoaded() const { return session_.IsReady(); }

  static cv::Mat Letterbox(const cv::Mat& bgr, int target, int pad_value, LetterboxInfo* info);
  // IoU with areas floored at 1 px, as used by the tracker.
  static double BoxIoU(const cv::Rect2d& a, const cv::Rect2d& b);
  // Same contract as cv::dnn::NMSBoxes on Rect2d.
  static std::vector<int> NmsBoxes(const std::vector<cv::Rect2d>& boxes,
                                   const std::vector<float>& scores,
                                   float score_thr,
                                   float iou_thr);
  static void SuppressWrappers(std::vector<SpecimenDetection>& dets, const PostprocessConfig& pp);
  // Decodes a [1, 4+K, N] or [1, N, 4+K] output into gated detections in original pixels.
  static bool Postprocess(const TensorBuffer& out,
                          int num_classes,
                          const LetterboxInfo& lb,
                          const cv::Size& orig,
                          const PostprocessConfig& pp,
                          std::vector<SpecimenDetection>& dets,
                          std::string* err = nullptr);

  bool RunFrame(const cv::Mat& bgr,
                std::vector<SpecimenDetection>& dets,
                IoUTracker* tracker = nullptr,
                double fps = 30.0,
                double um_per_pixel = 0.0,
                double* infer_ms = nullptr,
                std::string* err = nullptr);

  // Single-pass inference returning high-confidence detections plus low-threshold track-continuation candidates.
  bool RunFrameTwoTier(const cv::Mat& bgr,
                       std::vector<SpecimenDetection>& high_dets,
                       std::vector<SpecimenDetection>& low_dets,
                       double low_conf_thr,
                       double low_margin_thr,
                       double um_per_pixel = 0.0,
                       double* infer_ms = nullptr,
                       std::string* err = nullptr);

  static SceneObservation BuildSceneObservation(int64_t frame_idx,
                                                const cv::Size& frame_size,
                                                const std::vector<SpecimenDetection>& dets);

  // Extracts rotation-invariant Feret body length/width, contour area, and circularity inside bbox_px.
  static SpecimenMorphometry ExtractRoiMorphometry(const cv::Mat& bgr, const cv::Rect2d& bbox_px);

  cv::Mat DrawAnnotations(const cv::Mat& bgr,
                          const std::vector<SpecimenDetection>& dets,
                          double infer_ms,
                          int frame_idx = -1) const;

  const DetectorPackage& Package() const { return pkg_; }
  IoUTracker MakeTracker() const { return IoUTracker(pkg_.tracker); }
  const std::string& ClassName(int class_id, bool zh = false) const;
  std::string Provider() const { return session_.ActiveProviderName(); }
  bool IsGpu() const { return InferSession::IsGpuProvider(session_.ActiveProvider()); }
  const std::string& Variant() const {
    return (!IsGpu() && !cpu_variant_.id.empty()) ? cpu_variant_.id : variant_.id;
  }
  std::string FallbackReason() const { return session_.FallbackReason(); }

 private:
  DetectorPackage pkg_;  // postprocess.conf already reflects conf_override
  ModelVariant variant_;
  ModelVariant cpu_variant_;
  InferSession session_;
};

class OfflineRecognizeJob {
 public:
  static OfflineRecognizeReport RunVideo(const std::string& input_video_path,
                                         const std::string& output_dir,
                                         const std::string& model_dir,
                                         const RecognizeOptions& opts = {});
  static OfflineRecognizeReport RunImage(const std::string& input_image_path,
                                         const std::string& output_dir,
                                         const std::string& model_dir,
                                         const RecognizeOptions& opts = {});
  // Images are processed in sorted filename order; use_tracker treats them as a 30 fps sequence.
  static OfflineRecognizeReport RunImageDir(const std::string& input_dir,
                                            const std::string& output_dir,
                                            const std::string& model_dir,
                                            const RecognizeOptions& opts = {},
                                            bool use_tracker = false);
};

struct LiveRecognizeStats {
  int64_t frames_submitted = 0;
  int64_t frames_inferred = 0;
  double avg_infer_ms = 0.0;
  double detect_fps = 0.0;
  std::string provider;
  std::string fallback_reason;
};

// Single-slot mailbox worker: never blocks the preview/ISP thread.
class LiveRecognizeWorker {
 public:
  LiveRecognizeWorker() = default;
  ~LiveRecognizeWorker();
  LiveRecognizeWorker(const LiveRecognizeWorker&) = delete;
  LiveRecognizeWorker& operator=(const LiveRecognizeWorker&) = delete;

  bool Start(std::shared_ptr<MicroPipeline> pipeline, double um_per_pixel = 0.0);
  void Stop();
  // Overwrites any unconsumed pending frame and returns immediately.
  void SubmitFrame(const cv::Mat& bgr, int64_t frame_index, double timestamp_ms);

  std::vector<SpecimenDetection> LatestDetections() const;
  SceneObservation LatestSceneObservation() const;
  LiveRecognizeStats Stats() const;

 private:
  void WorkerLoop();

  std::shared_ptr<MicroPipeline> pipeline_;
  double um_per_pixel_ = 0.0;

  std::mutex in_mu_;
  std::condition_variable in_cv_;
  bool running_ = false;
  bool has_pending_ = false;
  cv::Mat pending_bgr_;
  int64_t pending_frame_idx_ = -1;
  double pending_ts_ms_ = 0.0;

  mutable std::mutex out_mu_;
  std::vector<SpecimenDetection> latest_dets_;
  SceneObservation latest_obs_;
  int64_t frames_submitted_ = 0;
  int64_t frames_inferred_ = 0;
  double sum_infer_ms_ = 0.0;
  double first_infer_wall_ms_ = -1.0;
  double last_infer_wall_ms_ = -1.0;

  std::thread worker_;
};

}  // namespace openscopy
