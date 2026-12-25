#include "openscopy/frame_source.h"

#include <algorithm>
#include <cctype>
#include <cmath>
#include <filesystem>
#include <utility>

#include <opencv2/imgcodecs.hpp>
#include <opencv2/imgproc.hpp>

namespace openscopy {

namespace {

namespace fs = std::filesystem;

bool IsSupportedImageExt(const fs::path& p) {
  std::string ext = p.extension().string();
  std::transform(ext.begin(), ext.end(), ext.begin(),
                 [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
  return ext == ".tif" || ext == ".tiff" || ext == ".png" || ext == ".jpg" || ext == ".jpeg";
}

// Natural alphanumeric comparator so t002.tif sorts before t010.tif and t100.tif.
bool NaturalLess(const std::string& a, const std::string& b) {
  size_t ia = 0, ib = 0;
  while (ia < a.size() && ib < b.size()) {
    if (std::isdigit(static_cast<unsigned char>(a[ia])) &&
        std::isdigit(static_cast<unsigned char>(b[ib]))) {
      size_t ja = ia, jb = ib;
      while (ja < a.size() && std::isdigit(static_cast<unsigned char>(a[ja]))) ++ja;
      while (jb < b.size() && std::isdigit(static_cast<unsigned char>(b[jb]))) ++jb;
      // Compare integer value without overflow by stripping leading zeros.
      size_t sa = ia, sb = ib;
      while (sa < ja && a[sa] == '0') ++sa;
      while (sb < jb && b[sb] == '0') ++sb;
      const size_t la = ja - sa, lb = jb - sb;
      if (la != lb) return la < lb;
      for (size_t k = 0; k < la; ++k) {
        if (a[sa + k] != b[sb + k]) return a[sa + k] < b[sb + k];
      }
      if ((ja - ia) != (jb - ib)) return (ja - ia) < (jb - ib);
      ia = ja;
      ib = jb;
    } else {
      const char ca = static_cast<char>(std::tolower(static_cast<unsigned char>(a[ia])));
      const char cb = static_cast<char>(std::tolower(static_cast<unsigned char>(b[ib])));
      if (ca != cb) return ca < cb;
      ++ia;
      ++ib;
    }
  }
  return ia == a.size() && ib < b.size();
}

}  // namespace

VideoFileSource::VideoFileSource(std::string file_path)
    : file_path_(std::move(file_path)) {}

VideoFileSource::~VideoFileSource() { Close(); }

bool VideoFileSource::Open() {
  Close();
  // Prefer D3D11 hardware-accelerated Media Foundation on Windows, then default MSMF / generic fallback.
  const std::vector<int> hw_params = {
      cv::CAP_PROP_HW_ACCELERATION,
      static_cast<int>(cv::VIDEO_ACCELERATION_D3D11),
  };
  if (!cap_.open(file_path_, cv::CAP_MSMF, hw_params)) {
    if (!cap_.open(file_path_, cv::CAP_MSMF)) {
      if (!cap_.open(file_path_, cv::CAP_ANY)) {
        return false;
      }
    }
  }
  meta_.width = static_cast<int>(cap_.get(cv::CAP_PROP_FRAME_WIDTH));
  meta_.height = static_cast<int>(cap_.get(cv::CAP_PROP_FRAME_HEIGHT));
  const double raw_fps = cap_.get(cv::CAP_PROP_FPS);
  meta_.fps = (raw_fps > 1.0 && raw_fps < 240.0) ? raw_fps : 30.0;
  meta_.frame_count = static_cast<int64_t>(cap_.get(cv::CAP_PROP_FRAME_COUNT));
  meta_.capture_interval_sec = 1.0 / meta_.fps;
  frame_idx_ = 0;
  return meta_.width > 0 && meta_.height > 0;
}

bool VideoFileSource::NextFrame(FramePacket& out_frame) {
  if (!cap_.isOpened()) {
    return false;
  }
  if (!cap_.read(out_frame.bgr) || out_frame.bgr.empty()) {
    return false;
  }
  out_frame.index = frame_idx_++;
  out_frame.timestamp_ms = (static_cast<double>(out_frame.index) * 1000.0) / meta_.fps;
  return true;
}

bool VideoFileSource::SkipFrame() {
  if (!cap_.isOpened() || !cap_.grab()) {
    return false;
  }
  ++frame_idx_;
  return true;
}

bool VideoFileSource::SeekFrame(int64_t target_frame_idx) {
  if (!cap_.isOpened() || target_frame_idx < 0) {
    return false;
  }
  if (!cap_.set(cv::CAP_PROP_POS_FRAMES, static_cast<double>(target_frame_idx))) {
    return false;
  }
  frame_idx_ = target_frame_idx;
  return true;
}

VideoMetadata VideoFileSource::Metadata() const { return meta_; }

void VideoFileSource::Close() {
  if (cap_.isOpened()) {
    cap_.release();
  }
}

ImageSequenceSource::ImageSequenceSource(std::string dir_path, double capture_interval_sec)
    : dir_path_(std::move(dir_path)),
      capture_interval_sec_(capture_interval_sec > 0.0 ? capture_interval_sec : 60.0) {}

bool ImageSequenceSource::Open() {
  Close();
  if (!fs::exists(dir_path_) || !fs::is_directory(dir_path_)) {
    return false;
  }

  for (const auto& entry : fs::directory_iterator(dir_path_)) {
    if (entry.is_regular_file() && IsSupportedImageExt(entry.path())) {
      files_.push_back(entry.path().string());
    }
  }
  if (files_.empty()) {
    return false;
  }
  std::sort(files_.begin(), files_.end(), NaturalLess);

  const cv::Mat first = cv::imread(files_.front(), cv::IMREAD_UNCHANGED);
  if (first.empty()) {
    files_.clear();
    return false;
  }

  meta_.width = first.cols;
  meta_.height = first.rows;
  meta_.frame_count = static_cast<int64_t>(files_.size());
  meta_.capture_interval_sec = capture_interval_sec_;
  meta_.fps = 1.0 / capture_interval_sec_;
  frame_idx_ = 0;

  is_high_bit_depth_ = (first.depth() == CV_16U || first.depth() == CV_32F);
  if (is_high_bit_depth_) {
    // Lock one global [1%, 99%] intensity stretch across sampled frames so 16-bit mapping
    // never introduces artificial per-frame exposure flicker.
    std::vector<float> samples;
    samples.reserve(32768);
    const size_t stride = std::max<size_t>(1, files_.size() / 16);
    for (size_t i = 0; i < files_.size(); i += stride) {
      cv::Mat raw = cv::imread(files_[i], cv::IMREAD_UNCHANGED);
      if (raw.empty()) continue;
      cv::Mat f;
      raw.convertTo(f, CV_32F);
      if (f.channels() > 1) cv::cvtColor(f, f, cv::COLOR_BGR2GRAY);
      const int sy = std::max(1, f.rows / 32);
      const int sx = std::max(1, f.cols / 32);
      for (int y = 0; y < f.rows; y += sy) {
        const float* row = f.ptr<float>(y);
        for (int x = 0; x < f.cols; x += sx) {
          samples.push_back(row[x]);
        }
      }
    }
    if (samples.size() >= 64) {
      std::sort(samples.begin(), samples.end());
      global_low_ = samples[static_cast<size_t>(samples.size() * 0.01)];
      global_high_ = samples[static_cast<size_t>(samples.size() * 0.99)];
      if (global_high_ - global_low_ < 1e-3) {
        global_low_ = samples.front();
        global_high_ = std::max<double>(samples.back(), global_low_ + 1.0);
      }
    }
  }
  return true;
}

cv::Mat ImageSequenceSource::ConvertToBgr8U(const cv::Mat& raw) const {
  cv::Mat img8;
  if (is_high_bit_depth_) {
    const double span = std::max(1e-3, global_high_ - global_low_);
    const double alpha = 255.0 / span;
    const double beta = -global_low_ * alpha;
    raw.convertTo(img8, CV_8U, alpha, beta);
  } else if (raw.depth() != CV_8U) {
    raw.convertTo(img8, CV_8U);
  } else {
    img8 = raw;
  }

  if (img8.channels() == 1) {
    cv::Mat bgr;
    cv::cvtColor(img8, bgr, cv::COLOR_GRAY2BGR);
    return bgr;
  }
  if (img8.channels() == 4) {
    cv::Mat bgr;
    cv::cvtColor(img8, bgr, cv::COLOR_BGRA2BGR);
    return bgr;
  }
  return img8.clone();
}

bool ImageSequenceSource::NextFrame(FramePacket& out_frame) {
  if (frame_idx_ < 0 || static_cast<size_t>(frame_idx_) >= files_.size()) {
    return false;
  }
  const cv::Mat raw = cv::imread(files_[static_cast<size_t>(frame_idx_)], cv::IMREAD_UNCHANGED);
  if (raw.empty()) {
    return false;
  }
  out_frame.bgr = ConvertToBgr8U(raw);
  out_frame.index = frame_idx_++;
  out_frame.timestamp_ms = static_cast<double>(out_frame.index) * capture_interval_sec_ * 1000.0;
  return true;
}

bool ImageSequenceSource::SkipFrame() {
  if (frame_idx_ < 0 || static_cast<size_t>(frame_idx_) >= files_.size()) {
    return false;
  }
  ++frame_idx_;
  return true;
}

bool ImageSequenceSource::SeekFrame(int64_t target_frame_idx) {
  if (target_frame_idx < 0 || static_cast<size_t>(target_frame_idx) >= files_.size()) {
    return false;
  }
  frame_idx_ = target_frame_idx;
  return true;
}

VideoMetadata ImageSequenceSource::Metadata() const { return meta_; }

void ImageSequenceSource::Close() {
  files_.clear();
  frame_idx_ = 0;
}

}  // namespace openscopy
