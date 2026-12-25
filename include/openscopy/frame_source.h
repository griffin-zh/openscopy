#pragma once

#include <cstdint>
#include <string>
#include <vector>

#include <opencv2/core.hpp>
#include <opencv2/videoio.hpp>

namespace openscopy {

struct VideoMetadata {
  int width = 0;
  int height = 0;
  double fps = 30.0;
  int64_t frame_count = 0;
  // Physical time spacing between consecutive input frames (seconds).
  double capture_interval_sec = 1.0 / 30.0;
};

struct FramePacket {
  cv::Mat bgr;
  int64_t index = 0;
  double timestamp_ms = 0.0;
};

// Unified frame source boundary so Mode 1 (live UVC/SDK capture) and
// Mode 2 (offline video/image sequence import) share the exact same downstream pipeline.
class IFrameSource {
 public:
  virtual ~IFrameSource() = default;
  virtual bool Open() = 0;
  virtual bool NextFrame(FramePacket& out_frame) = 0;
  virtual bool SkipFrame() = 0;
  virtual VideoMetadata Metadata() const = 0;
  virtual void Close() = 0;
};

class VideoFileSource final : public IFrameSource {
 public:
  explicit VideoFileSource(std::string file_path);
  ~VideoFileSource() override;

  bool Open() override;
  bool NextFrame(FramePacket& out_frame) override;
  bool SkipFrame() override;
  bool SeekFrame(int64_t target_frame_idx);
  VideoMetadata Metadata() const override;
  void Close() override;

 private:
  std::string file_path_;
  cv::VideoCapture cap_;
  VideoMetadata meta_;
  int64_t frame_idx_ = 0;
};

// Reads raw multi-hour microscopy image sequences (.tif/.png/.jpg, 8-bit or 16-bit)
// in natural numeric order with locked global percentile contrast mapping.
class ImageSequenceSource final : public IFrameSource {
 public:
  ImageSequenceSource(std::string dir_path, double capture_interval_sec = 60.0);
  ~ImageSequenceSource() override = default;

  bool Open() override;
  bool NextFrame(FramePacket& out_frame) override;
  bool SkipFrame() override;
  bool SeekFrame(int64_t target_frame_idx);
  VideoMetadata Metadata() const override;
  void Close() override;
  const std::vector<std::string>& FilePaths() const { return files_; }

 private:
  cv::Mat ConvertToBgr8U(const cv::Mat& raw) const;

  std::string dir_path_;
  double capture_interval_sec_ = 60.0;
  std::vector<std::string> files_;
  VideoMetadata meta_;
  int64_t frame_idx_ = 0;
  bool is_high_bit_depth_ = false;
  double global_low_ = 0.0;
  double global_high_ = 65535.0;
};

}  // namespace openscopy
