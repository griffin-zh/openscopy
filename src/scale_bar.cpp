#include "openscopy/scale_bar.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iomanip>
#include <sstream>
#include <vector>

#include <opencv2/imgproc.hpp>

namespace openscopy {

ScaleBarLayout ScaleBar::ComputeLayout(const CalibrationProfile& profile, int image_width) {
  ScaleBarLayout layout;
  if (profile.um_per_pixel <= 0.0 || image_width <= 0) {
    return layout;
  }

  const double zoom = std::max(profile.zoom_factor, 1e-6);
  const double effective_um_per_px = profile.um_per_pixel / zoom;
  const double target_um = static_cast<double>(image_width) * 0.15 * effective_um_per_px;

  static constexpr std::array<double, 13> kNiceStepsUm = {
      0.5, 1.0, 2.0, 5.0, 10.0, 20.0, 50.0, 100.0, 200.0, 500.0, 1000.0, 2000.0, 5000.0};

  double chosen_um = kNiceStepsUm.front();
  double best_ratio = 1e9;
  for (double step : kNiceStepsUm) {
    const double ratio = std::abs(std::log(step / std::max(target_um, 1e-6)));
    if (ratio < best_ratio) {
      best_ratio = ratio;
      chosen_um = step;
    }
  }

  const int px = static_cast<int>(std::lround(chosen_um / effective_um_per_px));
  if (px < 8 || px >= image_width / 2) {
    return layout;
  }

  std::ostringstream oss;
  if (chosen_um >= 1000.0) {
    oss << std::fixed << std::setprecision(chosen_um == std::floor(chosen_um) ? 0 : 1)
        << (chosen_um / 1000.0) << " mm";
  } else if (chosen_um < 1.0) {
    oss << std::fixed << std::setprecision(1) << chosen_um << " um";
  } else {
    oss << static_cast<int>(std::lround(chosen_um)) << " um";
  }

  layout.valid = true;
  layout.bar_um = chosen_um;
  layout.bar_pixels = px;
  layout.label = oss.str();
  return layout;
}

cv::Mat ScaleBar::DrawOverlay(const cv::Mat& bgr, const CalibrationProfile& profile) {
  if (bgr.empty()) return {};
  const auto layout = ComputeLayout(profile, bgr.cols);
  cv::Mat out = bgr.clone();

  const double font_scale = std::clamp(bgr.cols / 1280.0 * 0.65, 0.45, 1.1);
  const int thickness = std::max(1, static_cast<int>(std::round(font_scale * 2.2)));
  const int margin = std::max(12, bgr.cols / 45);

  if (layout.valid) {
    int baseline = 0;
    const cv::Size txt_sz =
        cv::getTextSize(layout.label, cv::FONT_HERSHEY_SIMPLEX, font_scale, thickness, &baseline);
    const int bar_h = std::max(4, bgr.rows / 140);
    const int pad = 10;
    const int box_w = std::max(layout.bar_pixels, txt_sz.width) + pad * 2;
    const int box_h = txt_sz.height + bar_h + pad * 2 + 8;
    const cv::Rect badge(std::max(0, bgr.cols - margin - box_w),
                         std::max(0, bgr.rows - margin - box_h),
                         std::min(box_w, bgr.cols),
                         std::min(box_h, bgr.rows));

    cv::Mat roi = out(badge);
    cv::Mat dark(roi.size(), roi.type(), cv::Scalar(15, 15, 15));
    cv::addWeighted(dark, 0.65, roi, 0.35, 0.0, roi);

    const int bar_x0 = badge.x + (badge.width - layout.bar_pixels) / 2;
    const int bar_y0 = badge.y + badge.height - pad - bar_h;
    cv::rectangle(out, cv::Rect(bar_x0, bar_y0, layout.bar_pixels, bar_h),
                  cv::Scalar(255, 255, 255), cv::FILLED);

    const int txt_x = badge.x + (badge.width - txt_sz.width) / 2;
    const int txt_y = bar_y0 - 6;
    cv::putText(out, layout.label, cv::Point(txt_x, txt_y), cv::FONT_HERSHEY_SIMPLEX, font_scale,
                cv::Scalar(255, 255, 255), thickness, cv::LINE_AA);
  }

  // Draw optional optics metadata tag on bottom-left.
  std::string meta;
  if (!profile.objective_label.empty()) meta += profile.objective_label;
  if (!profile.illumination_label.empty()) {
    if (!meta.empty()) meta += " | ";
    meta += profile.illumination_label;
  }
  if (!meta.empty()) {
    int baseline = 0;
    const cv::Size sz =
        cv::getTextSize(meta, cv::FONT_HERSHEY_SIMPLEX, font_scale * 0.85, thickness, &baseline);
    const int pad = 8;
    const cv::Rect badge(margin,
                         std::max(0, bgr.rows - margin - sz.height - pad * 2),
                         std::min(sz.width + pad * 2, bgr.cols - margin),
                         std::min(sz.height + pad * 2, bgr.rows));
    cv::Mat roi = out(badge);
    cv::Mat dark(roi.size(), roi.type(), cv::Scalar(15, 15, 15));
    cv::addWeighted(dark, 0.60, roi, 0.40, 0.0, roi);
    cv::putText(out, meta, cv::Point(badge.x + pad, badge.y + badge.height - pad),
                cv::FONT_HERSHEY_SIMPLEX, font_scale * 0.85, cv::Scalar(240, 240, 240), thickness,
                cv::LINE_AA);
  }

  return out;
}

namespace {

std::filesystem::path Utf8Path(const std::string& s) {
  return std::filesystem::path(
      std::u8string(reinterpret_cast<const char8_t*>(s.data()), s.size()));
}

void PutU16LE(std::vector<uint8_t>& buf, uint16_t v) {
  buf.push_back(static_cast<uint8_t>(v & 0xFF));
  buf.push_back(static_cast<uint8_t>((v >> 8) & 0xFF));
}

void PutU32LE(std::vector<uint8_t>& buf, uint32_t v) {
  buf.push_back(static_cast<uint8_t>(v & 0xFF));
  buf.push_back(static_cast<uint8_t>((v >> 8) & 0xFF));
  buf.push_back(static_cast<uint8_t>((v >> 16) & 0xFF));
  buf.push_back(static_cast<uint8_t>((v >> 24) & 0xFF));
}

uint16_t ReadU16(const uint8_t* p, bool big_endian) {
  return big_endian ? static_cast<uint16_t>((uint16_t(p[0]) << 8) | p[1])
                    : static_cast<uint16_t>(uint16_t(p[0]) | (uint16_t(p[1]) << 8));
}

uint32_t ReadU32(const uint8_t* p, bool big_endian) {
  return big_endian
             ? ((uint32_t(p[0]) << 24) | (uint32_t(p[1]) << 16) | (uint32_t(p[2]) << 8) | p[3])
             : (uint32_t(p[0]) | (uint32_t(p[1]) << 8) | (uint32_t(p[2]) << 16) |
                (uint32_t(p[3]) << 24));
}

float SampleBilinear32F(const cv::Mat& m, double x, double y) {
  const double cx = std::clamp(x, 0.0, static_cast<double>(m.cols - 1));
  const double cy = std::clamp(y, 0.0, static_cast<double>(m.rows - 1));
  const int x0 = static_cast<int>(std::floor(cx));
  const int y0 = static_cast<int>(std::floor(cy));
  const int x1 = std::min(x0 + 1, m.cols - 1);
  const int y1 = std::min(y0 + 1, m.rows - 1);
  const float fx = static_cast<float>(cx - x0);
  const float fy = static_cast<float>(cy - y0);
  const float v00 = m.at<float>(y0, x0);
  const float v10 = m.at<float>(y0, x1);
  const float v01 = m.at<float>(y1, x0);
  const float v11 = m.at<float>(y1, x1);
  const float top = v00 + fx * (v10 - v00);
  const float bot = v01 + fx * (v11 - v01);
  return top + fy * (bot - top);
}

}  // namespace

bool ScaleBar::WriteCalibratedTiff(const cv::Mat& image,
                                   const std::string& utf8_output_path,
                                   const CalibrationProfile& profile,
                                   std::string* err) {
  if (image.empty() || utf8_output_path.empty()) {
    if (err) *err = "Empty image or output path";
    return false;
  }

  cv::Mat work;
  const int depth = image.depth();
  const int ch = image.channels();
  if (depth == CV_8U || depth == CV_16U) {
    if (ch == 1) {
      work = image;
    } else if (ch == 3) {
      // Baseline RGB TIFF stores channels in R-G-B order rather than OpenCV's B-G-R.
      cv::cvtColor(image, work, cv::COLOR_BGR2RGB);
    } else if (ch == 4) {
      cv::cvtColor(image, work, cv::COLOR_BGRA2RGB);
    }
  } else if (depth == CV_32F) {
    cv::Mat tmp8;
    image.convertTo(tmp8, CV_8U, 255.0);
    if (ch == 1) {
      work = tmp8;
    } else if (ch == 3) {
      cv::cvtColor(tmp8, work, cv::COLOR_BGR2RGB);
    } else if (ch == 4) {
      cv::cvtColor(tmp8, work, cv::COLOR_BGRA2RGB);
    }
  }
  if (work.empty()) {
    if (err) *err = "Unsupported image format for TIFF export";
    return false;
  }
  if (!work.isContinuous()) work = work.clone();

  const uint32_t width = static_cast<uint32_t>(work.cols);
  const uint32_t height = static_cast<uint32_t>(work.rows);
  const uint16_t samples = static_cast<uint16_t>(work.channels());
  const uint16_t bits = (work.depth() == CV_16U) ? 16 : 8;
  const uint16_t photometric = (samples == 1) ? 1 : 2;
  const size_t strip_bytes = work.total() * work.elemSize();
  if (strip_bytes > 0xEFFFFFFFULL) {
    if (err) *err = "Image exceeds Classic 32-bit TIFF strip limit";
    return false;
  }

  const double zoom = std::max(profile.zoom_factor, 1e-6);
  const double eff_um_per_px = (profile.um_per_pixel > 0.0) ? (profile.um_per_pixel / zoom) : 0.0;
  const bool calibrated = eff_um_per_px > 1e-9;

  // ImageJ reads Tag 270 key=value lines alongside Tag 282/283 pixels-per-unit rationals.
  std::ostringstream desc_os;
  if (calibrated) {
    desc_os << "ImageJ=1.54f\nunit=um\n";
  } else {
    desc_os << "OpenScopy Studio (uncalibrated)\n";
  }
  if (!profile.objective_label.empty()) desc_os << "objective=" << profile.objective_label << "\n";
  if (!profile.illumination_label.empty()) {
    desc_os << "illumination=" << profile.illumination_label << "\n";
  }
  std::string desc = desc_os.str();
  const std::string software = "OpenScopy Studio";

  uint32_t res_num = 1;
  uint32_t res_den = 1;
  if (calibrated) {
    const double px_per_um = 1.0 / eff_um_per_px;
    if (px_per_um <= 4000.0) {
      res_den = 1000000U;
      res_num = static_cast<uint32_t>(
          std::clamp(std::llround(px_per_um * 1000000.0), 1LL, 4000000000LL));
    } else {
      res_den = 1000U;
      res_num = static_cast<uint32_t>(
          std::clamp(std::llround(px_per_um * 1000.0), 1LL, 4000000000LL));
    }
  }

  struct RawIfdEntry {
    uint16_t tag;
    uint16_t type;
    uint32_t count;
    std::vector<uint8_t> payload;
  };

  auto u16_bytes = [](uint16_t v) {
    return std::vector<uint8_t>{static_cast<uint8_t>(v & 0xFF),
                                static_cast<uint8_t>((v >> 8) & 0xFF)};
  };
  auto u32_bytes = [](uint32_t v) {
    return std::vector<uint8_t>{static_cast<uint8_t>(v & 0xFF),
                                static_cast<uint8_t>((v >> 8) & 0xFF),
                                static_cast<uint8_t>((v >> 16) & 0xFF),
                                static_cast<uint8_t>((v >> 24) & 0xFF)};
  };
  auto rational_bytes = [&](uint32_t num, uint32_t den) {
    std::vector<uint8_t> b;
    PutU32LE(b, num);
    PutU32LE(b, den);
    return b;
  };
  auto ascii_bytes = [](const std::string& s) {
    std::vector<uint8_t> b(s.begin(), s.end());
    b.push_back(0);
    return b;
  };

  std::vector<uint8_t> bps_payload;
  for (uint16_t c = 0; c < samples; ++c) PutU16LE(bps_payload, bits);

  // Tags MUST remain in strictly ascending numeric order per TIFF 6.0 Section 2.
  std::vector<RawIfdEntry> entries = {
      {256, 4, 1, u32_bytes(width)},
      {257, 4, 1, u32_bytes(height)},
      {258, 3, samples, bps_payload},
      {259, 3, 1, u16_bytes(1)},
      {262, 3, 1, u16_bytes(photometric)},
      {270, 2, static_cast<uint32_t>(desc.size() + 1), ascii_bytes(desc)},
      {273, 4, 1, u32_bytes(0)},  // StripOffsets patched once header size is finalized
      {277, 3, 1, u16_bytes(samples)},
      {278, 4, 1, u32_bytes(height)},
      {279, 4, 1, u32_bytes(static_cast<uint32_t>(strip_bytes))},
      {282, 5, 1, rational_bytes(res_num, res_den)},
      {283, 5, 1, rational_bytes(res_num, res_den)},
      {284, 3, 1, u16_bytes(1)},
      {296, 3, 1, u16_bytes(1)},
      {305, 2, static_cast<uint32_t>(software.size() + 1), ascii_bytes(software)},
  };

  const uint32_t ifd_offset = 8U;
  const uint32_t ifd_bytes = 2U + static_cast<uint32_t>(entries.size()) * 12U + 4U;
  uint32_t extra_cursor = ifd_offset + ifd_bytes;

  std::vector<uint8_t> extra_blob;
  std::vector<uint32_t> value_or_off(entries.size(), 0U);
  size_t strip_entry_idx = 0;

  for (size_t i = 0; i < entries.size(); ++i) {
    if (entries[i].tag == 273) strip_entry_idx = i;
    if (entries[i].payload.size() <= 4) {
      uint32_t packed = 0;
      std::memcpy(&packed, entries[i].payload.data(), entries[i].payload.size());
      value_or_off[i] = packed;
    } else {
      value_or_off[i] = extra_cursor + static_cast<uint32_t>(extra_blob.size());
      extra_blob.insert(extra_blob.end(), entries[i].payload.begin(), entries[i].payload.end());
      if (extra_blob.size() & 1U) extra_blob.push_back(0);
    }
  }

  const uint32_t strip_offset = extra_cursor + static_cast<uint32_t>(extra_blob.size());
  value_or_off[strip_entry_idx] = strip_offset;

  std::vector<uint8_t> header;
  header.reserve(strip_offset);
  header.push_back('I');
  header.push_back('I');
  PutU16LE(header, 42);
  PutU32LE(header, ifd_offset);
  PutU16LE(header, static_cast<uint16_t>(entries.size()));
  for (size_t i = 0; i < entries.size(); ++i) {
    PutU16LE(header, entries[i].tag);
    PutU16LE(header, entries[i].type);
    PutU32LE(header, entries[i].count);
    PutU32LE(header, value_or_off[i]);
  }
  PutU32LE(header, 0U);
  header.insert(header.end(), extra_blob.begin(), extra_blob.end());

  const auto fs_out = Utf8Path(utf8_output_path);
  if (fs_out.has_parent_path()) {
    std::error_code ec;
    std::filesystem::create_directories(fs_out.parent_path(), ec);
  }
  std::ofstream ofs(fs_out, std::ios::binary | std::ios::trunc);
  if (!ofs) {
    if (err) *err = "Failed to open output TIFF for writing";
    return false;
  }
  ofs.write(reinterpret_cast<const char*>(header.data()),
            static_cast<std::streamsize>(header.size()));
  ofs.write(reinterpret_cast<const char*>(work.data), static_cast<std::streamsize>(strip_bytes));
  ofs.flush();
  if (!ofs.good()) {
    if (err) *err = "I/O error while writing TIFF strip data";
    return false;
  }
  return true;
}

TiffCalibrationProbe ScaleBar::ProbeTiffCalibration(const std::string& utf8_path) {
  TiffCalibrationProbe res;
  std::ifstream ifs(Utf8Path(utf8_path), std::ios::binary);
  if (!ifs) return res;

  // Read up to 64 KB header + metadata region (sufficient for IFD tags even if placed after small strips).
  ifs.seekg(0, std::ios::end);
  const auto file_len = static_cast<size_t>(ifs.tellg());
  if (file_len < 16) return res;
  const size_t read_cap = std::min<size_t>(file_len, 4 * 1024 * 1024);
  std::vector<uint8_t> buf(read_cap);
  ifs.seekg(0, std::ios::beg);
  ifs.read(reinterpret_cast<char*>(buf.data()), static_cast<std::streamsize>(read_cap));

  bool be = false;
  if (buf[0] == 'I' && buf[1] == 'I') {
    be = false;
  } else if (buf[0] == 'M' && buf[1] == 'M') {
    be = true;
  } else {
    return res;
  }
  if (ReadU16(buf.data() + 2, be) != 42) return res;
  const uint32_t ifd_off = ReadU32(buf.data() + 4, be);
  if (ifd_off + 2 > buf.size()) return res;

  const uint16_t count = ReadU16(buf.data() + ifd_off, be);
  if (ifd_off + 2 + static_cast<size_t>(count) * 12 > buf.size()) return res;

  auto read_scalar = [&](uint16_t type, const uint8_t* val_ptr) -> uint32_t {
    if (type == 3) return ReadU16(val_ptr, be);
    if (type == 4) return ReadU32(val_ptr, be);
    return 0;
  };

  for (uint16_t i = 0; i < count; ++i) {
    const uint8_t* e = buf.data() + ifd_off + 2 + static_cast<size_t>(i) * 12;
    const uint16_t tag = ReadU16(e, be);
    const uint16_t type = ReadU16(e + 2, be);
    const uint32_t cnt = ReadU32(e + 4, be);
    const uint8_t* val_field = e + 8;
    const uint32_t off = ReadU32(val_field, be);

    if (tag == 256) {
      res.width = static_cast<int>(read_scalar(type, val_field));
    } else if (tag == 257) {
      res.height = static_cast<int>(read_scalar(type, val_field));
    } else if (tag == 258) {
      if (cnt == 1) {
        res.bits_per_sample = static_cast<int>(ReadU16(val_field, be));
      } else if (off + 2 <= buf.size()) {
        res.bits_per_sample = static_cast<int>(ReadU16(buf.data() + off, be));
      }
    } else if (tag == 277) {
      res.samples_per_pixel = static_cast<int>(read_scalar(type, val_field));
    } else if (tag == 270 && type == 2 && cnt > 0) {
      const uint8_t* str_p = (cnt <= 4) ? val_field : ((off + cnt <= buf.size()) ? buf.data() + off : nullptr);
      if (str_p) {
        size_t slen = cnt;
        while (slen > 0 && str_p[slen - 1] == 0) --slen;
        res.description.assign(reinterpret_cast<const char*>(str_p), slen);
      }
    } else if ((tag == 282 || tag == 283) && type == 5 && off + 8 <= buf.size()) {
      const uint32_t num = ReadU32(buf.data() + off, be);
      const uint32_t den = ReadU32(buf.data() + off + 4, be);
      const double ratio = den > 0 ? static_cast<double>(num) / static_cast<double>(den) : 0.0;
      if (tag == 282) res.x_pixels_per_unit = ratio;
      if (tag == 283) res.y_pixels_per_unit = ratio;
    }
  }

  res.ok = res.width > 0 && res.height > 0;
  res.has_imagej_um = (res.description.find("ImageJ=") != std::string::npos) &&
                      (res.description.find("unit=um") != std::string::npos ||
                       res.description.find("unit=micron") != std::string::npos);
  if (res.has_imagej_um && res.x_pixels_per_unit > 1e-9) {
    res.um_per_pixel = 1.0 / res.x_pixels_per_unit;
  }
  return res;
}

EdgeSnapResult ScaleBar::SnapEdgeSubpixel(const cv::Mat& bgr_or_gray,
                                          cv::Point2d query_px,
                                          int radius_px) {
  EdgeSnapResult out;
  out.snapped_px = query_px;
  if (bgr_or_gray.empty() || bgr_or_gray.cols < 5 || bgr_or_gray.rows < 5) return out;

  const int r = std::clamp(radius_px, 2, 32);
  const double qx = std::clamp(query_px.x, 0.0, static_cast<double>(bgr_or_gray.cols - 1));
  const double qy = std::clamp(query_px.y, 0.0, static_cast<double>(bgr_or_gray.rows - 1));
  out.snapped_px = cv::Point2d(qx, qy);

  const int pad = r + 3;
  const int x0 = std::max(0, static_cast<int>(std::floor(qx)) - pad);
  const int y0 = std::max(0, static_cast<int>(std::floor(qy)) - pad);
  const int x1 = std::min(bgr_or_gray.cols, static_cast<int>(std::ceil(qx)) + pad + 1);
  const int y1 = std::min(bgr_or_gray.rows, static_cast<int>(std::ceil(qy)) + pad + 1);
  if (x1 - x0 < 5 || y1 - y0 < 5) return out;

  const cv::Mat sub = bgr_or_gray(cv::Rect(x0, y0, x1 - x0, y1 - y0));
  cv::Mat gray8;
  if (sub.channels() == 3) {
    cv::cvtColor(sub, gray8, cv::COLOR_BGR2GRAY);
  } else if (sub.channels() == 4) {
    cv::cvtColor(sub, gray8, cv::COLOR_BGRA2GRAY);
  } else {
    gray8 = sub;
  }
  cv::Mat gray32;
  const double scale = (gray8.depth() == CV_16U) ? (1.0 / 257.0) : 1.0;
  gray8.convertTo(gray32, CV_32F, scale);
  cv::GaussianBlur(gray32, gray32, cv::Size(3, 3), 0.85);

  cv::Mat gx, gy, mag;
  cv::Sobel(gray32, gx, CV_32F, 1, 0, 3);
  cv::Sobel(gray32, gy, CV_32F, 0, 1, 3);
  cv::magnitude(gx, gy, mag);

  const double lqx = qx - x0;
  const double lqy = qy - y0;
  const double r2_max = static_cast<double>(r * r);

  int best_x = -1;
  int best_y = -1;
  double best_score = 0.0;
  float best_raw_mag = 0.0f;

  for (int py = 1; py + 1 < mag.rows; ++py) {
    const double dy = py - lqy;
    const auto* mrow = mag.ptr<float>(py);
    for (int px = 1; px + 1 < mag.cols; ++px) {
      const double dx = px - lqx;
      const double d2 = dx * dx + dy * dy;
      if (d2 > r2_max) continue;
      const float m = mrow[px];
      // Slight radial preference breaks ties in favor of the edge closest to the cursor.
      const double score = static_cast<double>(m) * (1.0 - 0.18 * (d2 / std::max(1.0, r2_max)));
      if (score > best_score) {
        best_score = score;
        best_raw_mag = m;
        best_x = px;
        best_y = py;
      }
    }
  }

  // Reject flat sensor noise (3x3 Sobel sum-weight is 4x; 24.0 corresponds to ~6 levels contrast).
  if (best_x < 0 || best_raw_mag < 24.0f) return out;

  const float vx = gx.at<float>(best_y, best_x);
  const float vy = gy.at<float>(best_y, best_x);
  const double vnorm = std::hypot(static_cast<double>(vx), static_cast<double>(vy));
  double sub_x = static_cast<double>(best_x);
  double sub_y = static_cast<double>(best_y);

  if (vnorm > 1e-4) {
    const double nx = vx / vnorm;
    const double ny = vy / vnorm;
    const double m_minus = SampleBilinear32F(mag, sub_x - nx, sub_y - ny);
    const double m_zero = static_cast<double>(best_raw_mag);
    const double m_plus = SampleBilinear32F(mag, sub_x + nx, sub_y + ny);
    const double denom = m_minus - 2.0 * m_zero + m_plus;
    if (m_zero >= m_minus && m_zero >= m_plus && denom < -1e-4) {
      const double delta = std::clamp(0.5 * (m_minus - m_plus) / denom, -0.65, 0.65);
      sub_x += delta * nx;
      sub_y += delta * ny;
    }
  }

  out.snapped = true;
  out.snapped_px = cv::Point2d(
      std::clamp(x0 + sub_x, 0.0, static_cast<double>(bgr_or_gray.cols - 1)),
      std::clamp(y0 + sub_y, 0.0, static_cast<double>(bgr_or_gray.rows - 1)));
  out.edge_strength = static_cast<double>(best_raw_mag) * 0.25;
  return out;
}

}  // namespace openscopy
