#include "openscopy/micro_recognizer.h"

#include <algorithm>
#include <cctype>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <iomanip>
#include <limits>
#include <set>
#include <sstream>

#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#endif

#include <opencv2/imgcodecs.hpp>
#include <opencv2/imgproc.hpp>
#include <opencv2/videoio.hpp>

#include "openscopy/frame_source.h"

namespace openscopy {

namespace fs = std::filesystem;

namespace {

fs::path Utf8FsPath(const std::string& s) {
  return fs::path(std::u8string(reinterpret_cast<const char8_t*>(s.data()), s.size()));
}

std::string FsPathToUtf8(const fs::path& p) {
  const auto u8 = p.u8string();
  return std::string(reinterpret_cast<const char*>(u8.data()), u8.size());
}

double MsSince(std::chrono::steady_clock::time_point t0) {
  return std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
}

double NowWallMs() {
  return std::chrono::duration<double, std::milli>(
             std::chrono::steady_clock::now().time_since_epoch())
      .count();
}

// Matches the reference's corner-based intersection instead of cv::Rect2d operator&.
double InterArea(const cv::Rect2d& a, const cv::Rect2d& b) {
  const double w = std::min(a.br().x, b.br().x) - std::max(a.x, b.x);
  const double h = std::min(a.br().y, b.br().y) - std::max(a.y, b.y);
  return std::max(0.0, w) * std::max(0.0, h);
}

cv::Scalar GroupColor(const std::string& cls) {
  static const std::map<std::string, cv::Scalar> kPalette = {
      {"algae_green", {50, 195, 50}},        {"cyanobacteria", {190, 200, 40}},
      {"diatom", {240, 110, 210}},           {"rotifer", {50, 210, 180}},
      {"ciliate", {240, 200, 40}},           {"flagellate", {250, 170, 50}},
      {"amoeba", {235, 130, 60}},            {"nematode", {80, 190, 255}},
      {"tardigrade", {60, 230, 60}},         {"daphnia_copepod", {60, 220, 120}},
      {"pollen", {40, 190, 245}},            {"plant_cell_tissue", {80, 170, 80}},
      {"mold_fungi_spore", {70, 130, 240}},  {"crystal_mineral", {250, 90, 150}},
  };
  auto it = kPalette.find(cls);
  return it != kPalette.end() ? it->second : cv::Scalar(60, 220, 60);
}

std::string EscapeJson(const std::string& s) {
  std::string out;
  out.reserve(s.size() + 8);
  for (unsigned char c : s) {
    switch (c) {
      case '"': out += "\\\""; break;
      case '\\': out += "\\\\"; break;
      case '\b': out += "\\b"; break;
      case '\f': out += "\\f"; break;
      case '\n': out += "\\n"; break;
      case '\r': out += "\\r"; break;
      case '\t': out += "\\t"; break;
      default:
        if (c < 0x20) {
          char buf[8];
          std::snprintf(buf, sizeof(buf), "\\u%04x", static_cast<unsigned>(c));
          out += buf;
        } else {
          out.push_back(static_cast<char>(c));
        }
        break;
    }
  }
  return out;
}

std::string Fixed(double v, int prec) {
  std::ostringstream os;
  os << std::fixed << std::setprecision(prec) << v;
  return os.str();
}

// Field names mirror ml/infer_v5_1stage.py serialize_dets().
std::string DetectionJson(const MicroPipeline& pipe, const SpecimenDetection& d, const cv::Size& sz,
                          bool calibrated) {
  const double v[4] = {d.bbox_px.x, d.bbox_px.y, d.bbox_px.br().x, d.bbox_px.br().y};
  const double fw = sz.width, fh = sz.height;
  const double norm[4] = {fw, fh, fw, fh};
  std::ostringstream os;
  os << "{\"bbox_px\":[";
  for (int i = 0; i < 4; ++i) os << (i ? "," : "") << Fixed(v[i], 3);
  os << "],\"bbox_norm\":[";
  for (int i = 0; i < 4; ++i) os << (i ? "," : "") << Fixed(v[i] / norm[i], 5);
  os << "],\"roi_side_canvas\":" << Fixed(d.roi_side_canvas, 1) << ",\"class_id\":" << d.class_id
     << ",\"pred_class\":\"" << EscapeJson(pipe.ClassName(d.class_id)) << "\",\"pred_zh\":\""
     << EscapeJson(pipe.ClassName(d.class_id, true)) << "\",\"conf\":" << Fixed(d.conf, 4)
     << ",\"margin\":" << Fixed(d.margin, 4)
     << ",\"major_px\":" << Fixed(d.morph.major_px, 1)
     << ",\"minor_px\":" << Fixed(d.morph.minor_px, 1)
     << ",\"angle_deg\":" << Fixed(d.morph.angle_deg, 1)
     << ",\"area_px2\":" << Fixed(d.morph.area_px2, 1)
     << ",\"circularity\":" << Fixed(d.morph.circularity, 3);
  if (d.track_id > 0) {
    os << ",\"track_id\":" << d.track_id << ",\"speed_px_s\":" << Fixed(d.speed_px_s, 1);
  }
  if (calibrated) {
    os << ",\"size_um\":" << Fixed(d.size_um, 1)
       << ",\"minor_um\":" << Fixed(d.minor_um, 1)
       << ",\"area_um2\":" << Fixed(d.area_um2, 1)
       << ",\"speed_um_s\":" << Fixed(d.speed_um_s, 1);
  }
  os << "}";
  return os.str();
}

// Shared frame loop state for offline jobs; writes results.json in the reference layout.
class OfflineSession {
 public:
  OfflineSession(const std::string& output_dir, const RecognizeOptions& opts)
      : out_dir_(Utf8FsPath(output_dir)), opts_(opts) {}

  bool Load(const std::string& model_dir) {
    std::string err;
    rep.load_status = pipe.Load(model_dir, opts_, &err);
    if (rep.load_status != PackageStatus::kOk) {
      rep.note = err;
      return false;
    }
    fs::create_directories(out_dir_);
    return true;
  }

  // Returns false (with rep.note set) on inference failure.
  bool Process(const cv::Mat& bgr, IoUTracker* tracker, double fps, const std::string& item_head,
               std::vector<SpecimenDetection>& dets, double& ms) {
    std::string err;
    if (!pipe.RunFrame(bgr, dets, tracker, fps, opts_.um_per_pixel, &ms, &err)) {
      rep.note = err;
      return false;
    }
    sum_ms_ += ms;
    std::ostringstream os;
    os << "{" << item_head << ",\"ms\":" << Fixed(ms, 2) << ",\"detections\":[";
    for (size_t i = 0; i < dets.size(); ++i) {
      os << (i ? "," : "") << DetectionJson(pipe, dets[i], bgr.size(), opts_.um_per_pixel > 0.0);
      rep.class_counts[pipe.ClassName(dets[i].class_id)]++;
      const std::string& zh = pipe.ClassName(dets[i].class_id, true);
      counts_zh_[zh.empty() ? pipe.ClassName(dets[i].class_id) : zh]++;
    }
    os << "]}";
    items_.push_back(os.str());
    rep.frames_processed++;
    return true;
  }

  bool Done() const { return opts_.max_frames > 0 && rep.frames_processed >= opts_.max_frames; }
  const fs::path& OutDir() const { return out_dir_; }

  OfflineRecognizeReport Finish(const char* items_key, int unique_tracks) {
    rep.ok = true;
    rep.provider = pipe.Provider();
    rep.variant = pipe.Variant();
    rep.fallback_reason = pipe.FallbackReason();
    rep.unique_tracks = unique_tracks;
    rep.avg_infer_ms = rep.frames_processed ? sum_ms_ / rep.frames_processed : 0.0;
    rep.elapsed_ms = MsSince(start_);

    std::ofstream jf(out_dir_ / "results.json", std::ios::binary);
    jf << "{\"summary\":{\"model\":\"" << EscapeJson(pipe.Package().name) << "\",\"provider\":\""
       << EscapeJson(rep.provider) << "\",\"variant\":\"" << EscapeJson(rep.variant)
       << "\",\"fallback_reason\":\"" << EscapeJson(rep.fallback_reason)
       << "\",\"frames\":" << rep.frames_processed << ",\"unique_tracks\":" << unique_tracks
       << ",\"calibrated\":" << (opts_.um_per_pixel > 0.0 ? "true" : "false")
       << ",\"avg_infer_ms\":" << Fixed(rep.avg_infer_ms, 2)
       << ",\"elapsed_ms\":" << Fixed(rep.elapsed_ms, 2) << ",\"class_counts\":{";
    size_t i = 0;
    for (const auto& [k, v] : rep.class_counts) jf << (i++ ? "," : "") << "\"" << EscapeJson(k) << "\":" << v;
    jf << "},\"class_counts_zh\":{";
    size_t j = 0;
    for (const auto& [k, v] : counts_zh_) jf << (j++ ? "," : "") << "\"" << EscapeJson(k) << "\":" << v;
    jf << "}},\"" << items_key << "\":[";
    for (size_t k = 0; k < items_.size(); ++k) jf << (k ? ",\n" : "\n") << items_[k];
    jf << "\n]}\n";
    return rep;
  }

  MicroPipeline pipe;
  OfflineRecognizeReport rep;

 private:
  fs::path out_dir_;
  RecognizeOptions opts_;
  std::vector<std::string> items_;
  std::map<std::string, int> counts_zh_;
  double sum_ms_ = 0.0;
  std::chrono::steady_clock::time_point start_ = std::chrono::steady_clock::now();
};

OfflineRecognizeReport RunImages(const std::vector<fs::path>& images, const std::string& output_dir,
                                 const std::string& model_dir, const RecognizeOptions& opts,
                                 bool use_tracker) {
  OfflineSession job(output_dir, opts);
  if (!job.Load(model_dir)) return job.rep;
  IoUTracker tracker = job.pipe.MakeTracker();
  for (const auto& p : images) {
    const cv::Mat bgr = cv::imread(FsPathToUtf8(p), cv::IMREAD_COLOR);
    if (bgr.empty()) continue;
    std::vector<SpecimenDetection> dets;
    double ms = 0.0;
    if (!job.Process(bgr, use_tracker ? &tracker : nullptr, 30.0,
                     "\"image\":\"" + EscapeJson(FsPathToUtf8(p.filename())) + "\"", dets, ms)) {
      return job.rep;
    }
    cv::imwrite(FsPathToUtf8(job.OutDir() / (FsPathToUtf8(p.stem()) + "_v5.jpg")),
                job.pipe.DrawAnnotations(bgr, dets, ms, use_tracker ? job.rep.frames_processed : -1),
                {cv::IMWRITE_JPEG_QUALITY, 92});
    if (job.Done()) break;
  }
  return job.Finish("results", use_tracker ? tracker.UniqueTrackCount() : 0);
}

}  // namespace

// ============================================================================
// IoUTracker
// ============================================================================

void IoUTracker::Reset() {
  next_id_ = 1;
  next_confirmed_id_ = 1;
  tracks_.clear();
}

void IoUTracker::Update(std::vector<SpecimenDetection>& dets, double fps) {
  fps = std::max(1.0, fps);
  const double dt = 1.0 / fps;
  const float keep_new = static_cast<float>(cfg_.ema_alpha);
  const float keep_old = static_cast<float>(1.0 - cfg_.ema_alpha);
  const int win_cap = std::max(1, cfg_.vote_window);
  const float hyst = static_cast<float>(std::max(0.0, cfg_.switch_hysteresis));
  const int min_confirm = std::max(1, cfg_.min_confirm_frames);

  struct MatchPair {
    double score;
    int tid;
    size_t det_idx;
  };
  std::vector<MatchPair> pairs;
  for (size_t di = 0; di < dets.size(); ++di) {
    const auto& d = dets[di];
    const cv::Point2d dc = (d.bbox_px.tl() + d.bbox_px.br()) * 0.5;
    const double d_area = std::max(1.0, d.bbox_px.area());
    for (const auto& [id, tr] : tracks_) {
      const cv::Rect2d pred_box(tr.bbox.x + tr.vx * dt * 0.6, tr.bbox.y + tr.vy * dt * 0.6,
                                tr.bbox.width, tr.bbox.height);
      const double iou = std::max(MicroPipeline::BoxIoU(d.bbox_px, tr.bbox),
                                  MicroPipeline::BoxIoU(d.bbox_px, pred_box));
      double match_s = iou;
      if (match_s <= cfg_.iou) {
        const cv::Point2d pc = (pred_box.tl() + pred_box.br()) * 0.5;
        const double diag = std::max(12.0, std::hypot(tr.bbox.width, tr.bbox.height));
        const double dist_ratio = std::hypot(dc.x - pc.x, dc.y - pc.y) / diag;
        const double t_area = std::max(1.0, tr.bbox.area());
        const double area_ratio = std::min(d_area, t_area) / std::max(d_area, t_area);
        if (dist_ratio < 0.72 && area_ratio >= 0.35) {
          match_s = cfg_.iou + 0.16 * (1.0 - dist_ratio / 0.72) +
                    (d.class_id == tr.committed_class ? 0.05 : 0.0);
        }
      }
      if (match_s > cfg_.iou) {
        pairs.push_back({match_s, id, di});
      }
    }
  }
  std::sort(pairs.begin(), pairs.end(),
            [](const MatchPair& a, const MatchPair& b) { return a.score > b.score; });

  std::set<int> matched_tracks;
  std::vector<int> det_tid(dets.size(), 0);
  for (const auto& mp : pairs) {
    if (det_tid[mp.det_idx] > 0 || matched_tracks.count(mp.tid)) continue;
    det_tid[mp.det_idx] = mp.tid;
    matched_tracks.insert(mp.tid);
  }

  std::vector<SpecimenDetection> confirmed_out;
  confirmed_out.reserve(dets.size());
  for (size_t di = 0; di < dets.size(); ++di) {
    auto& d = dets[di];
    int obs_cls = d.class_id;
    if (!d.scores.empty()) {
      obs_cls = static_cast<int>(std::max_element(d.scores.begin(), d.scores.end()) -
                                 d.scores.begin());
    }
    int tid = det_tid[di];
    if (tid > 0) {
      auto& tr = tracks_[tid];
      const cv::Point2d c = (d.bbox_px.tl() + d.bbox_px.br()) * 0.5;
      const cv::Point2d o = (tr.bbox.tl() + tr.bbox.br()) * 0.5;
      const double inst_vx = (c.x - o.x) * fps;
      const double inst_vy = (c.y - o.y) * fps;
      tr.vx = 0.55 * inst_vx + 0.45 * tr.vx;
      tr.vy = 0.55 * inst_vy + 0.45 * tr.vy;
      tr.speed_px_s = 0.6 * std::hypot(inst_vx, inst_vy) + 0.4 * tr.speed_px_s;
      tr.bbox = d.bbox_px;
      for (size_t k = 0; k < tr.scores.size() && k < d.scores.size(); ++k) {
        tr.scores[k] = keep_new * d.scores[k] + keep_old * tr.scores[k];
      }
      tr.vote_ring.push_back(obs_cls);
      while (static_cast<int>(tr.vote_ring.size()) > win_cap) tr.vote_ring.pop_front();
      tr.hits++;
      tr.missed = 0;

      // 7-frame sliding majority vote gated by hysteresis to prevent 1-3 frame class flips.
      std::map<int, int> counts;
      for (int c_id : tr.vote_ring) counts[c_id]++;
      int cand_cls = tr.committed_class;
      int best_votes = -1;
      float best_ema = -1.0f;
      for (const auto& [c_id, cnt] : counts) {
        const float ema_s = (c_id >= 0 && c_id < static_cast<int>(tr.scores.size()))
                                ? tr.scores[static_cast<size_t>(c_id)]
                                : 0.0f;
        if (cnt > best_votes || (cnt == best_votes && ema_s > best_ema)) {
          best_votes = cnt;
          best_ema = ema_s;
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
    } else {
      tid = next_id_++;
      Track nt;
      nt.bbox = d.bbox_px;
      nt.scores = d.scores;
      nt.vote_ring.push_back(obs_cls);
      nt.committed_class = obs_cls;
      nt.hits = 1;
      tracks_[tid] = std::move(nt);
      matched_tracks.insert(tid);
    }

    auto& tr = tracks_[tid];
    if (tr.hits < min_confirm) continue;
    if (tr.public_id == 0) tr.public_id = next_confirmed_id_++;
    d.track_id = tr.public_id;
    d.class_id = tr.committed_class;
    if (!tr.scores.empty() && tr.committed_class >= 0 &&
        tr.committed_class < static_cast<int>(tr.scores.size())) {
      d.conf = tr.scores[static_cast<size_t>(tr.committed_class)];
    }
    d.speed_px_s = tr.speed_px_s;
    confirmed_out.push_back(std::move(d));
  }
  dets = std::move(confirmed_out);

  for (auto it = tracks_.begin(); it != tracks_.end();) {
    if (!matched_tracks.count(it->first)) {
      ++it->second.missed;
      const int max_m = (it->second.hits < min_confirm) ? 1 : cfg_.max_missed;
      if (it->second.missed > max_m) {
        it = tracks_.erase(it);
        continue;
      }
    }
    ++it;
  }
}

// ============================================================================
// MicroPipeline
// ============================================================================

cv::Mat MicroPipeline::Letterbox(const cv::Mat& bgr, int target, int pad_value, LetterboxInfo* info) {
  const double scale = static_cast<double>(target) / std::max(bgr.cols, bgr.rows);
  // nearbyint rounds half to even like Python round().
  const int new_w = std::max(1, static_cast<int>(std::nearbyint(bgr.cols * scale)));
  const int new_h = std::max(1, static_cast<int>(std::nearbyint(bgr.rows * scale)));
  cv::Mat resized;
  cv::resize(bgr, resized, cv::Size(new_w, new_h), 0.0, 0.0,
             scale < 1.0 ? cv::INTER_AREA : cv::INTER_LINEAR);
  cv::Mat canvas(target, target, CV_8UC3, cv::Scalar::all(pad_value));
  const int pad_x = (target - new_w) / 2;
  const int pad_y = (target - new_h) / 2;
  resized.copyTo(canvas(cv::Rect(pad_x, pad_y, new_w, new_h)));
  if (info) *info = {scale, pad_x, pad_y, new_w, new_h};
  return canvas;
}

double MicroPipeline::BoxIoU(const cv::Rect2d& a, const cv::Rect2d& b) {
  const double inter = InterArea(a, b);
  if (inter <= 0.0) return 0.0;
  const double aa = std::max(1.0, a.area());
  const double ab = std::max(1.0, b.area());
  return inter / (aa + ab - inter);
}

std::vector<int> MicroPipeline::NmsBoxes(const std::vector<cv::Rect2d>& boxes,
                                         const std::vector<float>& scores,
                                         float score_thr,
                                         float iou_thr) {
  std::vector<std::pair<float, int>> order;
  for (size_t i = 0; i < scores.size(); ++i) {
    if (scores[i] > score_thr) order.emplace_back(scores[i], static_cast<int>(i));
  }
  std::stable_sort(order.begin(), order.end(),
                   [](const auto& a, const auto& b) { return a.first > b.first; });
  std::vector<int> keep;
  for (const auto& [score, idx] : order) {
    const bool ok = std::all_of(keep.begin(), keep.end(), [&](int k) {
      return 1.0f - static_cast<float>(cv::jaccardDistance(boxes[idx], boxes[k])) <= iou_thr;
    });
    if (ok) keep.push_back(idx);
  }
  return keep;
}

void MicroPipeline::SuppressWrappers(std::vector<SpecimenDetection>& dets,
                                     const PostprocessConfig& pp) {
  if (!pp.suppress_wrappers) return;
  const size_t n = dets.size();
  std::vector<double> areas(n);
  for (size_t i = 0; i < n; ++i) areas[i] = dets[i].bbox_px.area();
  std::vector<bool> drop(n, false);
  for (size_t i = 0; i < n; ++i) {
    int children = 0;
    for (size_t j = 0; j < n; ++j) {
      if (i == j || areas[j] >= areas[i] * pp.wrapper_child_area_ratio) continue;
      const double cover = InterArea(dets[i].bbox_px, dets[j].bbox_px) / std::max(1.0, areas[j]);
      if (cover >= pp.wrapper_child_cover) ++children;
    }
    drop[i] = children >= pp.wrapper_min_children;
  }
  size_t w = 0;
  for (size_t i = 0; i < n; ++i) {
    if (!drop[i]) dets[w++] = std::move(dets[i]);
  }
  dets.resize(w);
}

bool MicroPipeline::Postprocess(const TensorBuffer& out,
                                int num_classes,
                                const LetterboxInfo& lb,
                                const cv::Size& orig,
                                const PostprocessConfig& pp,
                                std::vector<SpecimenDetection>& dets,
                                std::string* err) {
  dets.clear();
  const int64_t ch = 4 + num_classes;
  if (num_classes < 2 || out.shape.size() != 3 || (out.shape[1] != ch && out.shape[2] != ch) ||
      out.data.size() != static_cast<size_t>(out.shape[1] * out.shape[2])) {
    if (err) *err = "Unexpected detector output shape for " + std::to_string(num_classes) + " classes";
    return false;
  }
  const bool channel_major = out.shape[1] == ch;
  const int64_t n = channel_major ? out.shape[2] : out.shape[1];
  const auto at = [&](int64_t i, int64_t c) {
    return channel_major ? out.data[c * n + i] : out.data[i * ch + c];
  };

  // Score gates compare in float32 like the numpy reference.
  const float conf_thr = static_cast<float>(pp.conf);
  const float margin_thr = static_cast<float>(pp.margin);
  const float min_roi = static_cast<float>(pp.min_roi_px);
  struct Cand {
    int64_t anchor;
    int cls;
    float conf, margin, x1, y1, x2, y2, bw, bh;
  };
  std::vector<Cand> cands;
  std::vector<cv::Rect2d> boxes;
  std::vector<float> confs;
  for (int64_t i = 0; i < n; ++i) {
    int top1 = 0;
    for (int c = 1; c < num_classes; ++c) {
      if (at(i, 4 + c) > at(i, 4 + top1)) top1 = c;
    }
    const float s1 = at(i, 4 + top1);
    if (!(s1 >= conf_thr)) continue;
    float s2 = -std::numeric_limits<float>::infinity();
    for (int c = 0; c < num_classes; ++c) {
      if (c != top1) s2 = std::max(s2, at(i, 4 + c));
    }
    const float cx = at(i, 0), cy = at(i, 1), bw = at(i, 2), bh = at(i, 3);
    const float margin = s1 - s2;
    if (!(margin >= margin_thr && std::max(bw, bh) >= min_roi)) continue;
    const float x1 = cx - bw * 0.5f, y1 = cy - bh * 0.5f;
    cands.push_back({i, top1, s1, margin, x1, y1, cx + bw * 0.5f, cy + bh * 0.5f, bw, bh});
    boxes.emplace_back(x1, y1, bw, bh);
    confs.push_back(s1);
  }

  const auto keep = NmsBoxes(boxes, confs, conf_thr, static_cast<float>(pp.nms_iou));
  const double sx = orig.width / std::max(1.0, static_cast<double>(lb.new_w));
  const double sy = orig.height / std::max(1.0, static_cast<double>(lb.new_h));
  const auto map_x = [&](double v) { return std::clamp((v - lb.pad_x) * sx, 0.0, double(orig.width)); };
  const auto map_y = [&](double v) { return std::clamp((v - lb.pad_y) * sy, 0.0, double(orig.height)); };
  for (size_t k = 0; k < keep.size() && k < static_cast<size_t>(pp.max_det); ++k) {
    const Cand& c = cands[keep[k]];
    const double ox1 = map_x(c.x1), oy1 = map_y(c.y1), ox2 = map_x(c.x2), oy2 = map_y(c.y2);
    if (ox2 - ox1 < pp.min_box_px || oy2 - oy1 < pp.min_box_px) continue;
    SpecimenDetection d;
    d.bbox_px = cv::Rect2d(ox1, oy1, ox2 - ox1, oy2 - oy1);
    d.roi_side_canvas = std::max(c.bw, c.bh);
    d.class_id = c.cls;
    d.conf = c.conf;
    d.margin = c.margin;
    d.scores.resize(num_classes);
    for (int j = 0; j < num_classes; ++j) d.scores[j] = at(c.anchor, 4 + j);
    dets.push_back(std::move(d));
  }
  SuppressWrappers(dets, pp);
  return true;
}

PackageStatus MicroPipeline::Load(const std::string& model_dir,
                                  const RecognizeOptions& opts,
                                  std::string* err) {
  session_.Destroy();
  variant_ = {};
  cpu_variant_ = {};
  PackageStatus st = LoadDetectorPackage(model_dir, &pkg_, err, opts.enforce_commercial_gate);
  if (st != PackageStatus::kOk) return st;
  if (opts.conf_override >= 0.0f) pkg_.postprocess.conf = opts.conf_override;

  std::string cpu_model_path;
  st = ResolveModelVariant(pkg_.root_dir, pkg_.variants, /*prefer_gpu=*/false, &cpu_variant_,
                           &cpu_model_path, err);
  if (st != PackageStatus::kOk) return st;

  std::string primary_model_path = cpu_model_path;
  if (opts.device_pref != DevicePreference::kCpu) {
    st = ResolveModelVariant(pkg_.root_dir, pkg_.variants, /*prefer_gpu=*/true, &variant_,
                             &primary_model_path, err);
    if (st != PackageStatus::kOk) return st;
  } else {
    variant_ = cpu_variant_;
  }

  SessionConfig scfg;
  scfg.device_pref = opts.device_pref;
  scfg.intra_op_threads = opts.intra_op_threads;
  // Automatically switch to CPU INT8 variant if GPU probe fails or falls back at runtime.
  scfg.cpu_fallback_model_path = cpu_model_path;
  if (!session_.Create(primary_model_path, scfg, err)) return PackageStatus::kIoError;
  if (!IsGpu()) variant_ = cpu_variant_;

  const int64_t ch = 4 + static_cast<int64_t>(pkg_.taxonomy.size());
  const auto& outs = session_.Outputs();
  if (outs.empty() || outs[0].shape.size() != 3 || (outs[0].shape[1] != ch && outs[0].shape[2] != ch)) {
    if (err) *err = "Model output shape does not match taxonomy size";
    session_.Destroy();
    return PackageStatus::kInvalidManifest;
  }
  return PackageStatus::kOk;
}

bool MicroPipeline::RunFrame(const cv::Mat& bgr,
                             std::vector<SpecimenDetection>& dets,
                             IoUTracker* tracker,
                             double fps,
                             double um_per_pixel,
                             double* infer_ms,
                             std::string* err) {
  dets.clear();
  if (!IsLoaded() || bgr.empty() || bgr.type() != CV_8UC3) {
    if (err) *err = "Pipeline not loaded or input is not 8-bit BGR";
    return false;
  }
  const auto t0 = std::chrono::steady_clock::now();
  const int sz = pkg_.input_size;
  LetterboxInfo lb;
  const cv::Mat canvas = Letterbox(bgr, sz, pkg_.pad_value, &lb);

  const size_t plane = static_cast<size_t>(sz) * sz;
  // Reuse per-thread planar buffer to eliminate 12.58 MB heap allocation + zero-fill per frame.
  thread_local std::vector<float> input;
  input.resize(3 * plane);
  float* dst_r = input.data();
  float* dst_g = dst_r + plane;
  float* dst_b = dst_g + plane;
  cv::parallel_for_(cv::Range(0, sz), [&](const cv::Range& range) {
    for (int y = range.start; y < range.end; ++y) {
      const auto* row = canvas.ptr<cv::Vec3b>(y);
      const size_t row_off = static_cast<size_t>(y) * sz;
      for (int x = 0; x < sz; ++x) {
        const size_t i = row_off + x;
        // Division (not reciprocal multiply) keeps the tensor bit-identical to the reference.
        dst_r[i] = row[x][2] / 255.0f;
        dst_g[i] = row[x][1] / 255.0f;
        dst_b[i] = row[x][0] / 255.0f;
      }
    }
  });
  std::vector<TensorBuffer> outs;
  const TensorView tv{pkg_.input_name, {1, 3, sz, sz}, input.data(), input.size()};
  if (!session_.Run({tv}, outs, err) || outs.empty()) return false;
  if (!Postprocess(outs[0], static_cast<int>(pkg_.taxonomy.size()), lb, bgr.size(),
                   pkg_.postprocess, dets, err)) {
    return false;
  }
  if (tracker) tracker->Update(dets, fps);
  for (auto& d : dets) {
    d.morph = ExtractRoiMorphometry(bgr, d.bbox_px);
    if (um_per_pixel > 0.0) {
      d.size_um = d.morph.major_px * um_per_pixel;
      d.minor_um = d.morph.minor_px * um_per_pixel;
      d.area_um2 = d.morph.area_px2 * um_per_pixel * um_per_pixel;
      d.speed_um_s = d.speed_px_s * um_per_pixel;
    }
  }
  if (infer_ms) *infer_ms = MsSince(t0);
  return true;
}

bool MicroPipeline::RunFrameTwoTier(const cv::Mat& bgr,
                                    std::vector<SpecimenDetection>& high_dets,
                                    std::vector<SpecimenDetection>& low_dets,
                                    double low_conf_thr,
                                    double low_margin_thr,
                                    double um_per_pixel,
                                    double* infer_ms,
                                    std::string* err) {
  high_dets.clear();
  low_dets.clear();
  if (!IsLoaded() || bgr.empty() || bgr.type() != CV_8UC3) {
    if (err) *err = "Pipeline not loaded or input is not 8-bit BGR";
    return false;
  }
  const auto t0 = std::chrono::steady_clock::now();
  const int sz = pkg_.input_size;
  LetterboxInfo lb;
  const cv::Mat canvas = Letterbox(bgr, sz, pkg_.pad_value, &lb);

  const size_t plane = static_cast<size_t>(sz) * sz;
  thread_local std::vector<float> input;
  input.resize(3 * plane);
  float* dst_r = input.data();
  float* dst_g = dst_r + plane;
  float* dst_b = dst_g + plane;
  cv::parallel_for_(cv::Range(0, sz), [&](const cv::Range& range) {
    for (int y = range.start; y < range.end; ++y) {
      const auto* row = canvas.ptr<cv::Vec3b>(y);
      const size_t row_off = static_cast<size_t>(y) * sz;
      for (int x = 0; x < sz; ++x) {
        const size_t i = row_off + x;
        dst_r[i] = row[x][2] / 255.0f;
        dst_g[i] = row[x][1] / 255.0f;
        dst_b[i] = row[x][0] / 255.0f;
      }
    }
  });

  std::vector<TensorBuffer> outs;
  const TensorView tv{pkg_.input_name, {1, 3, sz, sz}, input.data(), input.size()};
  if (!session_.Run({tv}, outs, err) || outs.empty()) return false;

  PostprocessConfig loose_pp = pkg_.postprocess;
  loose_pp.conf = std::min(pkg_.postprocess.conf, low_conf_thr);
  loose_pp.margin = std::min(pkg_.postprocess.margin, low_margin_thr);
  std::vector<SpecimenDetection> all_dets;
  if (!Postprocess(outs[0], static_cast<int>(pkg_.taxonomy.size()), lb, bgr.size(),
                   loose_pp, all_dets, err)) {
    return false;
  }

  const float hi_c = static_cast<float>(pkg_.postprocess.conf);
  const float hi_m = static_cast<float>(pkg_.postprocess.margin);
  for (auto& d : all_dets) {
    d.morph = ExtractRoiMorphometry(bgr, d.bbox_px);
    if (um_per_pixel > 0.0) {
      d.size_um = d.morph.major_px * um_per_pixel;
      d.minor_um = d.morph.minor_px * um_per_pixel;
      d.area_um2 = d.morph.area_px2 * um_per_pixel * um_per_pixel;
    }
    if (d.conf >= hi_c && d.margin >= hi_m) {
      high_dets.push_back(std::move(d));
    } else {
      low_dets.push_back(std::move(d));
    }
  }
  if (infer_ms) *infer_ms = MsSince(t0);
  return true;
}

SpecimenMorphometry MicroPipeline::ExtractRoiMorphometry(const cv::Mat& bgr,
                                                         const cv::Rect2d& bbox_px) {
  SpecimenMorphometry m;
  const double bw = std::max(2.0, bbox_px.width);
  const double bh = std::max(2.0, bbox_px.height);

  auto set_ellipse_fallback = [&]() {
    m.major_px = std::max(bw, bh) * 0.94;
    m.minor_px = std::max(1.5, std::min(bw, bh) * 0.86);
    m.angle_deg = (bw >= bh) ? 0.0 : 90.0;
    m.area_px2 = CV_PI * 0.25 * m.major_px * m.minor_px;
    const double a = m.major_px * 0.5;
    const double b = m.minor_px * 0.5;
    m.perimeter_px =
        CV_PI * (3.0 * (a + b) - std::sqrt(std::max(0.0, (3.0 * a + b) * (a + 3.0 * b))));
    m.circularity =
        std::clamp(4.0 * CV_PI * m.area_px2 / std::max(1.0, m.perimeter_px * m.perimeter_px),
                   0.05, 1.0);
    m.aspect_ratio = m.major_px / std::max(1.0, m.minor_px);
    m.from_contour = false;
  };

  if (bgr.empty() || bw < 6.0 || bh < 6.0) {
    set_ellipse_fallback();
    return m;
  }

  const double pad_x = std::max(3.0, bw * 0.07);
  const double pad_y = std::max(3.0, bh * 0.07);
  const int x0 = std::clamp(static_cast<int>(std::floor(bbox_px.x - pad_x)), 0, bgr.cols - 1);
  const int y0 = std::clamp(static_cast<int>(std::floor(bbox_px.y - pad_y)), 0, bgr.rows - 1);
  const int x1 =
      std::clamp(static_cast<int>(std::ceil(bbox_px.x + bw + pad_x)), x0 + 1, bgr.cols);
  const int y1 =
      std::clamp(static_cast<int>(std::ceil(bbox_px.y + bh + pad_y)), y0 + 1, bgr.rows);
  if (x1 - x0 < 6 || y1 - y0 < 6) {
    set_ellipse_fallback();
    return m;
  }

  cv::Mat patch = bgr(cv::Rect(x0, y0, x1 - x0, y1 - y0));
  const int max_dim = std::max(patch.cols, patch.rows);
  double ds = 1.0;
  cv::Mat work;
  if (max_dim > 96) {
    ds = 96.0 / static_cast<double>(max_dim);
    cv::resize(patch, work, cv::Size(), ds, ds, cv::INTER_AREA);
  } else {
    work = patch;
  }
  const double inv_ds = 1.0 / ds;

  cv::Mat gray;
  if (work.channels() == 3) {
    cv::cvtColor(work, gray, cv::COLOR_BGR2GRAY);
  } else if (work.channels() == 4) {
    cv::cvtColor(work, gray, cv::COLOR_BGRA2GRAY);
  } else {
    gray = work.clone();
  }
  cv::GaussianBlur(gray, gray, cv::Size(3, 3), 0.8);

  // Sample outer perimeter ring to estimate local background luminance for brightfield or darkfield.
  std::vector<uint8_t> ring_vals;
  ring_vals.reserve(static_cast<size_t>((gray.cols + gray.rows) * 4));
  const int ring_t = std::max(1, std::min(gray.cols, gray.rows) / 18);
  for (int y = 0; y < gray.rows; ++y) {
    const auto* row = gray.ptr<uint8_t>(y);
    for (int x = 0; x < gray.cols; ++x) {
      if (x < ring_t || x >= gray.cols - ring_t || y < ring_t || y >= gray.rows - ring_t) {
        ring_vals.push_back(row[x]);
      }
    }
  }
  uint8_t bg_med = 128;
  if (!ring_vals.empty()) {
    const size_t mid = ring_vals.size() / 2;
    std::nth_element(ring_vals.begin(), ring_vals.begin() + static_cast<std::ptrdiff_t>(mid),
                     ring_vals.end());
    bg_med = ring_vals[mid];
  }

  const int ix0 = std::clamp(static_cast<int>(std::floor((bbox_px.x - x0) * ds)), 0, gray.cols - 1);
  const int iy0 = std::clamp(static_cast<int>(std::floor((bbox_px.y - y0) * ds)), 0, gray.rows - 1);
  const int ix1 =
      std::clamp(static_cast<int>(std::ceil((bbox_px.x + bw - x0) * ds)), ix0 + 1, gray.cols);
  const int iy1 =
      std::clamp(static_cast<int>(std::ceil((bbox_px.y + bh - y0) * ds)), iy0 + 1, gray.rows);

  cv::Mat diff_map = cv::Mat::zeros(gray.size(), CV_8U);
  for (int y = iy0; y < iy1; ++y) {
    const auto* gr = gray.ptr<uint8_t>(y);
    auto* dm = diff_map.ptr<uint8_t>(y);
    for (int x = ix0; x < ix1; ++x) {
      dm[x] = static_cast<uint8_t>(std::abs(static_cast<int>(gr[x]) - static_cast<int>(bg_med)));
    }
  }

  const cv::Rect inner_rc(ix0, iy0, ix1 - ix0, iy1 - iy0);
  cv::Mat bin_inner;
  const double otsu_diff =
      cv::threshold(diff_map(inner_rc), bin_inner, 0, 255, cv::THRESH_BINARY | cv::THRESH_OTSU);

  const int ksz = std::clamp((std::min(ix1 - ix0, iy1 - iy0) / 12) | 1, 3, 5);
  const cv::Mat kern = cv::getStructuringElement(cv::MORPH_ELLIPSE, cv::Size(ksz, ksz));

  cv::Mat mask = cv::Mat::zeros(gray.size(), CV_8U);
  if (otsu_diff >= 14.0) {
    // Pure luminance contrast preserves exact 50%-edge geometry without Sobel outer-lobe inflation.
    bin_inner.copyTo(mask(inner_rc));
    cv::morphologyEx(mask, mask, cv::MORPH_CLOSE, kern);
  } else {
    // Ultra-transparent brightfield shell fallback: fuse Sobel membrane energy, then strip 1px halo.
    cv::Mat gx, gy, grad32, grad8;
    cv::Sobel(gray, gx, CV_32F, 1, 0, 3);
    cv::Sobel(gray, gy, CV_32F, 0, 1, 3);
    cv::magnitude(gx, gy, grad32);
    grad32.convertTo(grad8, CV_8U, 0.32);

    cv::Mat energy = diff_map.clone();
    for (int y = iy0; y < iy1; ++y) {
      const auto* ed = grad8.ptr<uint8_t>(y);
      auto* en = energy.ptr<uint8_t>(y);
      for (int x = ix0; x < ix1; ++x) {
        en[x] = std::max(en[x], ed[x]);
      }
    }
    const double otsu_e =
        cv::threshold(energy(inner_rc), bin_inner, 0, 255, cv::THRESH_BINARY | cv::THRESH_OTSU);
    if (otsu_e < 9.0) {
      cv::threshold(energy(inner_rc), bin_inner, 9.0, 255, cv::THRESH_BINARY);
    }
    bin_inner.copyTo(mask(inner_rc));
    cv::morphologyEx(mask, mask, cv::MORPH_CLOSE, kern);
    const cv::Mat er_k = cv::getStructuringElement(cv::MORPH_ELLIPSE, cv::Size(3, 3));
    cv::erode(mask, mask, er_k);
  }

  std::vector<std::vector<cv::Point>> contours;
  // RETR_EXTERNAL naturally treats enclosed transparent vacuoles as filled specimen interior.
  cv::findContours(mask, contours, cv::RETR_EXTERNAL, cv::CHAIN_APPROX_SIMPLE);

  const double box_area_s = static_cast<double>((ix1 - ix0) * (iy1 - iy0));
  const double bcx = 0.5 * (ix0 + ix1);
  const double bcy = 0.5 * (iy0 + iy1);
  const double bdiag = std::max(4.0, std::hypot(ix1 - ix0, iy1 - iy0));

  int best_idx = -1;
  double best_score = 0.0;
  for (size_t i = 0; i < contours.size(); ++i) {
    if (contours[i].size() < 5) continue;
    const double a = cv::contourArea(contours[i]);
    if (a < 0.04 * box_area_s || a > 0.98 * box_area_s) continue;
    const cv::Moments mom = cv::moments(contours[i]);
    double cx = bcx;
    double cy = bcy;
    if (mom.m00 > 1e-3) {
      cx = mom.m10 / mom.m00;
      cy = mom.m01 / mom.m00;
    }
    const double center_w = std::max(0.25, 1.0 - 0.85 * (std::hypot(cx - bcx, cy - bcy) / bdiag));
    const double sc = a * center_w;
    if (sc > best_score) {
      best_score = sc;
      best_idx = static_cast<int>(i);
    }
  }

  if (best_idx < 0) {
    set_ellipse_fallback();
    return m;
  }

  const auto& cnt = contours[static_cast<size_t>(best_idx)];
  std::vector<cv::Point> hull;
  cv::convexHull(cnt, hull);
  if (hull.size() < 3) {
    set_ellipse_fallback();
    return m;
  }

  // Exact Max Feret's caliper diameter across convex hull vertices.
  double max_d2 = 0.0;
  cv::Point p_a = hull[0];
  cv::Point p_b = hull[1];
  for (size_t i = 0; i < hull.size(); ++i) {
    for (size_t j = i + 1; j < hull.size(); ++j) {
      const double dx = static_cast<double>(hull[j].x - hull[i].x);
      const double dy = static_cast<double>(hull[j].y - hull[i].y);
      const double d2 = dx * dx + dy * dy;
      if (d2 > max_d2) {
        max_d2 = d2;
        p_a = hull[i];
        p_b = hull[j];
      }
    }
  }

  const double major_s = std::sqrt(std::max(1.0, max_d2));
  double ux = (p_b.x - p_a.x) / major_s;
  double uy = (p_b.y - p_a.y) / major_s;
  if (ux < 0.0 || (std::abs(ux) < 1e-9 && uy < 0.0)) {
    ux = -ux;
    uy = -uy;
  }

  // Orthogonal true width via projection onto normal (-uy, ux).
  double min_proj = 1e18;
  double max_proj = -1e18;
  for (const auto& pt : hull) {
    const double proj = -uy * pt.x + ux * pt.y;
    min_proj = std::min(min_proj, proj);
    max_proj = std::max(max_proj, proj);
  }
  const double minor_s = std::max(1.5, max_proj - min_proj);

  const double max_allowed = std::hypot(bw, bh) * 1.05;
  m.major_px = std::clamp(major_s * inv_ds, std::max(bw, bh) * 0.35, max_allowed);
  m.minor_px = std::clamp(minor_s * inv_ds, 1.5, m.major_px);
  m.angle_deg = std::atan2(uy, ux) * (180.0 / CV_PI);
  m.area_px2 = std::max(2.0, cv::contourArea(cnt) * inv_ds * inv_ds);
  m.perimeter_px = std::max(4.0, cv::arcLength(cnt, true) * inv_ds);
  m.circularity =
      std::clamp(4.0 * CV_PI * m.area_px2 / (m.perimeter_px * m.perimeter_px), 0.02, 1.0);
  m.aspect_ratio = m.major_px / std::max(1.0, m.minor_px);
  m.from_contour = true;
  return m;
}

SceneObservation MicroPipeline::BuildSceneObservation(int64_t frame_idx,
                                                      const cv::Size& frame_size,
                                                      const std::vector<SpecimenDetection>& dets) {
  SceneObservation obs;
  obs.valid = true;
  obs.frame_index = frame_idx;
  double fg_area = 0.0;
  for (const auto& d : dets) {
    obs.foreground_rois.emplace_back(d.bbox_px);
    obs.roi_class_ids.push_back(d.class_id);
    fg_area += d.bbox_px.area();
  }
  obs.foreground_area_ratio =
      static_cast<float>(std::clamp(fg_area / std::max(1, frame_size.area()), 0.0, 1.0));
  return obs;
}

cv::Mat MicroPipeline::DrawAnnotations(const cv::Mat& bgr,
                                       const std::vector<SpecimenDetection>& dets,
                                       double infer_ms,
                                       int frame_idx) const {
  cv::Mat vis = bgr.clone();
  const int w = vis.cols;
  const int thick = std::max(2, static_cast<int>(std::lround(std::min(vis.rows, w) / 400.0)));
  const double font_sc = std::clamp(std::min(vis.rows, w) / 1100.0, 0.55, 1.0);
  for (const auto& d : dets) {
    const cv::Rect r(cv::Point(static_cast<int>(std::lround(d.bbox_px.x)),
                               static_cast<int>(std::lround(d.bbox_px.y))),
                     cv::Point(static_cast<int>(std::lround(d.bbox_px.br().x)),
                               static_cast<int>(std::lround(d.bbox_px.br().y))));
    const cv::Scalar col = GroupColor(ClassName(d.class_id));
    cv::rectangle(vis, r, col, thick);
    std::ostringstream lbl;
    if (d.track_id > 0) lbl << "#" << d.track_id << " ";
    lbl << ClassName(d.class_id) << " " << Fixed(d.conf, 2);
    if (d.size_um > 0.0) lbl << " " << Fixed(d.size_um, 0) << "um";
    int baseline = 0;
    const cv::Size ts = cv::getTextSize(lbl.str(), cv::FONT_HERSHEY_SIMPLEX, font_sc,
                                        std::max(1, thick - 1), &baseline);
    const int ty = std::max(ts.height + 6, r.y - 4);
    cv::rectangle(vis, cv::Point(r.x, ty - ts.height - 6),
                  cv::Point(std::min(w, r.x + ts.width + 8), ty + 2), col, cv::FILLED);
    cv::putText(vis, lbl.str(), cv::Point(r.x + 4, ty - 2), cv::FONT_HERSHEY_SIMPLEX, font_sc,
                cv::Scalar(15, 15, 15), std::max(1, thick - 1), cv::LINE_AA);
  }
  std::ostringstream hud;
  if (frame_idx >= 0) hud << "F" << std::setw(4) << std::setfill('0') << frame_idx << " | ";
  hud << "V5 1-Stage [" << Provider() << "] | " << Fixed(infer_ms, 1) << "ms ("
      << Fixed(1000.0 / std::max(0.1, infer_ms), 1) << " FPS) | Specimens:" << dets.size();
  cv::rectangle(vis, cv::Point(0, 0), cv::Point(w, 34), cv::Scalar(20, 20, 20), cv::FILLED);
  cv::putText(vis, hud.str(), cv::Point(10, 24), cv::FONT_HERSHEY_SIMPLEX, 0.62,
              cv::Scalar(235, 235, 235), 1, cv::LINE_AA);
  return vis;
}

const std::string& MicroPipeline::ClassName(int class_id, bool zh) const {
  static const std::string kEmpty;
  if (class_id < 0 || class_id >= static_cast<int>(pkg_.taxonomy.size())) return kEmpty;
  return zh ? pkg_.taxonomy[class_id].zh : pkg_.taxonomy[class_id].name;
}

// ============================================================================
// OfflineRecognizeJob
// ============================================================================

OfflineRecognizeReport OfflineRecognizeJob::RunVideo(const std::string& input_video_path,
                                                     const std::string& output_dir,
                                                     const std::string& model_dir,
                                                     const RecognizeOptions& opts) {
  OfflineSession job(output_dir, opts);
  if (!job.Load(model_dir)) return job.rep;
  VideoFileSource src(input_video_path);
  if (!src.Open()) {
    job.rep.note = "Failed to open input video: " + input_video_path;
    return job.rep;
  }
  const auto meta = src.Metadata();
  const int stride = std::max(1, opts.frame_stride);
  const double fps = (meta.fps > 0.1 ? meta.fps : 30.0) / stride;
  const std::string mp4_path = FsPathToUtf8(job.OutDir() / "annotated.mp4");
  cv::VideoWriter writer;
  const int codecs[] = {
      cv::VideoWriter::fourcc('H', '2', '6', '4'),
      cv::VideoWriter::fourcc('a', 'v', 'c', '1'),
      cv::VideoWriter::fourcc('m', 'p', '4', 'v'),
  };
  const cv::Size frame_sz(meta.width, meta.height);
  for (int fourcc : codecs) {
    if (writer.open(mp4_path, cv::CAP_MSMF, fourcc, fps, frame_sz, true) ||
        writer.open(mp4_path, fourcc, fps, frame_sz, true)) {
      break;
    }
  }
  if (!writer.isOpened()) {
    job.rep.note = "Failed to open output video writer: " + mp4_path;
    return job.rep;
  }

  IoUTracker tracker = job.pipe.MakeTracker();
  FramePacket pkt;
  for (int raw_idx = 1; src.NextFrame(pkt); ++raw_idx) {
    if ((raw_idx - 1) % stride != 0) continue;
    std::vector<SpecimenDetection> dets;
    double ms = 0.0;
    const std::string head =
        "\"frame\":" + std::to_string(raw_idx) + ",\"ts_ms\":" + Fixed(pkt.timestamp_ms, 1);
    if (!job.Process(pkt.bgr, &tracker, fps, head, dets, ms)) {
      return job.rep;
    }
    writer.write(job.pipe.DrawAnnotations(pkt.bgr, dets, ms, raw_idx));
    if (job.Done()) break;
  }
  return job.Finish("frames", tracker.UniqueTrackCount());
}

OfflineRecognizeReport OfflineRecognizeJob::RunImage(const std::string& input_image_path,
                                                     const std::string& output_dir,
                                                     const std::string& model_dir,
                                                     const RecognizeOptions& opts) {
  return RunImages({Utf8FsPath(input_image_path)}, output_dir, model_dir, opts, false);
}

OfflineRecognizeReport OfflineRecognizeJob::RunImageDir(const std::string& input_dir,
                                                        const std::string& output_dir,
                                                        const std::string& model_dir,
                                                        const RecognizeOptions& opts,
                                                        bool use_tracker) {
  static const std::set<std::string> kExts = {".png", ".jpg", ".jpeg", ".bmp", ".webp", ".tif", ".tiff"};
  const fs::path dir_path = Utf8FsPath(input_dir);
  if (!fs::is_directory(dir_path)) {
    OfflineRecognizeReport rep;
    rep.note = "Input directory not found: " + input_dir;
    return rep;
  }
  std::vector<fs::path> imgs;
  for (const auto& entry : fs::directory_iterator(dir_path)) {
    std::string ext = FsPathToUtf8(entry.path().extension());
    std::transform(ext.begin(), ext.end(), ext.begin(),
                   [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
    if (entry.is_regular_file() && kExts.count(ext)) imgs.push_back(entry.path());
  }
  std::sort(imgs.begin(), imgs.end());
  return RunImages(imgs, output_dir, model_dir, opts, use_tracker);
}

// ============================================================================
// LiveRecognizeWorker
// ============================================================================

LiveRecognizeWorker::~LiveRecognizeWorker() { Stop(); }

bool LiveRecognizeWorker::Start(std::shared_ptr<MicroPipeline> pipeline, double um_per_pixel) {
  Stop();
  if (!pipeline || !pipeline->IsLoaded()) return false;
  pipeline_ = std::move(pipeline);
  um_per_pixel_ = um_per_pixel;
  {
    std::lock_guard<std::mutex> lk(out_mu_);
    latest_dets_.clear();
    latest_obs_ = {};
    frames_submitted_ = frames_inferred_ = 0;
    sum_infer_ms_ = 0.0;
    first_infer_wall_ms_ = last_infer_wall_ms_ = -1.0;
  }
  {
    std::lock_guard<std::mutex> lk(in_mu_);
    running_ = true;
    has_pending_ = false;
  }
  worker_ = std::thread(&LiveRecognizeWorker::WorkerLoop, this);
  return true;
}

void LiveRecognizeWorker::Stop() {
  {
    std::lock_guard<std::mutex> lk(in_mu_);
    if (!running_) return;
    running_ = false;
  }
  in_cv_.notify_all();
  if (worker_.joinable()) worker_.join();
}

void LiveRecognizeWorker::SubmitFrame(const cv::Mat& bgr, int64_t frame_index, double timestamp_ms) {
  if (bgr.empty()) return;
  {
    std::lock_guard<std::mutex> lk(in_mu_);
    if (!running_) return;
    // Clone decouples the worker from the preview buffer without queuing.
    pending_bgr_ = bgr.clone();
    pending_frame_idx_ = frame_index;
    pending_ts_ms_ = timestamp_ms;
    has_pending_ = true;
  }
  {
    std::lock_guard<std::mutex> lk(out_mu_);
    frames_submitted_++;
  }
  in_cv_.notify_one();
}

void LiveRecognizeWorker::WorkerLoop() {
  const bool gpu = pipeline_->IsGpu();
#ifdef _WIN32
  // CPU inference runs below normal priority so the preview/ISP thread keeps its cores.
  if (!gpu) SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_BELOW_NORMAL);
#endif
  IoUTracker tracker = pipeline_->MakeTracker();
  double last_ts_ms = -1.0;
  while (true) {
    cv::Mat bgr;
    int64_t frame_idx = -1;
    double ts_ms = 0.0;
    {
      std::unique_lock<std::mutex> lk(in_mu_);
      in_cv_.wait(lk, [&] { return !running_ || has_pending_; });
      if (!running_) break;
      bgr = std::move(pending_bgr_);
      frame_idx = pending_frame_idx_;
      ts_ms = pending_ts_ms_;
      has_pending_ = false;
    }
    // Frames are dropped under load, so track speed uses the actual inferred cadence.
    const double fps = (last_ts_ms >= 0.0 && ts_ms > last_ts_ms) ? 1000.0 / (ts_ms - last_ts_ms) : 30.0;
    last_ts_ms = ts_ms;
    std::vector<SpecimenDetection> dets;
    double ms = 0.0;
    if (!pipeline_->RunFrame(bgr, dets, &tracker, fps, um_per_pixel_, &ms)) continue;
    const double wall = NowWallMs();
    {
      std::lock_guard<std::mutex> lk(out_mu_);
      latest_obs_ = MicroPipeline::BuildSceneObservation(frame_idx, bgr.size(), dets);
      latest_dets_ = std::move(dets);
      frames_inferred_++;
      sum_infer_ms_ += ms;
      if (first_infer_wall_ms_ < 0.0) first_infer_wall_ms_ = wall;
      last_infer_wall_ms_ = wall;
    }
    if (!gpu) std::this_thread::sleep_for(std::chrono::milliseconds(15));
  }
}

std::vector<SpecimenDetection> LiveRecognizeWorker::LatestDetections() const {
  std::lock_guard<std::mutex> lk(out_mu_);
  return latest_dets_;
}

SceneObservation LiveRecognizeWorker::LatestSceneObservation() const {
  std::lock_guard<std::mutex> lk(out_mu_);
  return latest_obs_;
}

LiveRecognizeStats LiveRecognizeWorker::Stats() const {
  std::lock_guard<std::mutex> lk(out_mu_);
  LiveRecognizeStats s;
  s.frames_submitted = frames_submitted_;
  s.frames_inferred = frames_inferred_;
  if (frames_inferred_ > 0) {
    s.avg_infer_ms = sum_infer_ms_ / frames_inferred_;
    const double span_s = std::max(1e-3, (last_infer_wall_ms_ - first_infer_wall_ms_) * 0.001);
    s.detect_fps = frames_inferred_ > 1 ? (frames_inferred_ - 1) / span_s
                                        : 1000.0 / std::max(1.0, s.avg_infer_ms);
  }
  if (pipeline_) {
    s.provider = pipeline_->Provider();
    s.fallback_reason = pipeline_->FallbackReason();
  }
  return s;
}

}  // namespace openscopy
