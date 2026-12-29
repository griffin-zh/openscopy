#pragma once

#include <string>
#include <vector>

namespace openscopy {

enum class PackageStatus {
  kOk = 0,
  kIoError = 1,
  kInvalidManifest = 2,
  kChecksumMismatch = 3,
  kLicenseBlocked = 4,
};

struct ModelVariant {
  std::string id;
  std::string file;
  std::string sha256;
  std::vector<std::string> prefer_on;
};

struct TaxonomyEntry {
  int id = 0;
  std::string name;
  std::string zh;
};

// Defaults mirror ml/infer_v5_1stage.py (preset v5_acc).
struct PostprocessConfig {
  double conf = 0.45;
  double margin = 0.15;
  double nms_iou = 0.50;
  double min_roi_px = 100.0;  // canvas pixels
  int max_det = 100;
  double min_box_px = 8.0;    // original-image pixels
  bool suppress_wrappers = true;
  double wrapper_child_area_ratio = 0.80;
  double wrapper_child_cover = 0.68;
  int wrapper_min_children = 2;
};

struct TrackerConfig {
  double iou = 0.25;
  int max_missed = 10;
  double ema_alpha = 0.45;
  int vote_window = 7;
  double switch_hysteresis = 0.10;
  int min_confirm_frames = 1;
};

// Single-stage detect+classify package (model_manifest.json schema_version 2).
struct DetectorPackage {
  std::string root_dir;
  std::string name;
  std::string license;
  bool commercial_ok = false;
  std::vector<ModelVariant> variants;
  std::string input_name = "images";
  int input_size = 1024;
  int pad_value = 0;
  std::vector<TaxonomyEntry> taxonomy;  // sorted by id, ids must be 0..K-1
  PostprocessConfig postprocess;
  TrackerConfig tracker;
};

std::string ComputeFileSha256(const std::string& path_utf8);

// Picks the first existing variant preferring the requested device and verifies its SHA-256.
PackageStatus ResolveModelVariant(const std::string& root_dir,
                                  const std::vector<ModelVariant>& variants,
                                  bool prefer_gpu,
                                  ModelVariant* out_variant,
                                  std::string* out_model_path,
                                  std::string* err = nullptr);

PackageStatus LoadDetectorPackage(const std::string& dir_utf8,
                                  DetectorPackage* out_pkg,
                                  std::string* err = nullptr,
                                  bool enforce_commercial_gate = false);

}  // namespace openscopy
