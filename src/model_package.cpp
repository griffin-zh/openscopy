#include "openscopy/model_package.h"

#include <algorithm>
#include <array>
#include <cctype>
#include <cstdint>
#include <filesystem>
#include <fstream>
#include <iomanip>
#include <map>
#include <sstream>

namespace openscopy {

namespace {

std::filesystem::path Utf8Path(const std::string& s) {
  return std::filesystem::path(std::u8string(reinterpret_cast<const char8_t*>(s.data()), s.size()));
}

std::string PathToUtf8(const std::filesystem::path& p) {
  const auto u8 = p.u8string();
  return std::string(reinterpret_cast<const char*>(u8.data()), u8.size());
}

bool ReadTextFile(const std::filesystem::path& p, std::string& out) {
  std::ifstream ifs(p, std::ios::binary);
  if (!ifs) return false;
  std::ostringstream ss;
  ss << ifs.rdbuf();
  out = ss.str();
  return true;
}

// Minimal self-contained JSON value + recursive-descent parser to avoid external JSON deps.
struct Json {
  enum class Type { kNull, kBool, kNumber, kString, kArray, kObject };
  Type type = Type::kNull;
  bool b = false;
  double n = 0.0;
  std::string s;
  std::vector<Json> arr;
  std::map<std::string, Json> obj;

  const Json* Get(const std::string& k) const {
    if (type != Type::kObject) return nullptr;
    auto it = obj.find(k);
    return it == obj.end() ? nullptr : &it->second;
  }
  // Missing or non-object keys yield an empty object so lookups fall back to defaults.
  const Json& Obj(const std::string& k) const {
    static const Json kEmpty;
    const auto* v = Get(k);
    return (v && v->type == Type::kObject) ? *v : kEmpty;
  }
  std::string Str(const std::string& k, const std::string& def = "") const {
    const auto* v = Get(k);
    return (v && v->type == Type::kString) ? v->s : def;
  }
  double Num(const std::string& k, double def = 0.0) const {
    const auto* v = Get(k);
    return (v && v->type == Type::kNumber) ? v->n : def;
  }
  bool Bool(const std::string& k, bool def = false) const {
    const auto* v = Get(k);
    return (v && v->type == Type::kBool) ? v->b : def;
  }
};

class JsonParser {
 public:
  explicit JsonParser(const std::string& src) : src_(src) {}

  bool Parse(Json& out) {
    SkipWs();
    if (!ParseValue(out)) return false;
    SkipWs();
    return pos_ == src_.size();
  }

 private:
  void SkipWs() {
    while (pos_ < src_.size() && std::isspace(static_cast<unsigned char>(src_[pos_]))) ++pos_;
  }
  bool Consume(char c) {
    SkipWs();
    if (pos_ < src_.size() && src_[pos_] == c) {
      ++pos_;
      return true;
    }
    return false;
  }

  static void AppendUtf8(std::string& dst, uint32_t cp) {
    if (cp <= 0x7F) {
      dst.push_back(static_cast<char>(cp));
    } else if (cp <= 0x7FF) {
      dst.push_back(static_cast<char>(0xC0 | (cp >> 6)));
      dst.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
    } else if (cp <= 0xFFFF) {
      dst.push_back(static_cast<char>(0xE0 | (cp >> 12)));
      dst.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
      dst.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
    } else {
      dst.push_back(static_cast<char>(0xF0 | (cp >> 18)));
      dst.push_back(static_cast<char>(0x80 | ((cp >> 12) & 0x3F)));
      dst.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
      dst.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
    }
  }

  bool ParseString(std::string& out) {
    if (!Consume('"')) return false;
    out.clear();
    while (pos_ < src_.size()) {
      char c = src_[pos_++];
      if (c == '"') return true;
      if (c == '\\') {
        if (pos_ >= src_.size()) return false;
        char e = src_[pos_++];
        switch (e) {
          case '"': out.push_back('"'); break;
          case '\\': out.push_back('\\'); break;
          case '/': out.push_back('/'); break;
          case 'b': out.push_back('\b'); break;
          case 'f': out.push_back('\f'); break;
          case 'n': out.push_back('\n'); break;
          case 'r': out.push_back('\r'); break;
          case 't': out.push_back('\t'); break;
          case 'u': {
            if (pos_ + 4 > src_.size()) return false;
            uint32_t cp = static_cast<uint32_t>(std::stoul(src_.substr(pos_, 4), nullptr, 16));
            pos_ += 4;
            AppendUtf8(out, cp);
            break;
          }
          default: return false;
        }
      } else {
        out.push_back(c);
      }
    }
    return false;
  }

  bool ParseValue(Json& out) {
    SkipWs();
    if (pos_ >= src_.size()) return false;
    const char c = src_[pos_];
    if (c == '"') {
      out.type = Json::Type::kString;
      return ParseString(out.s);
    }
    if (c == '{') {
      out.type = Json::Type::kObject;
      ++pos_;
      if (Consume('}')) return true;
      while (true) {
        std::string key;
        if (!ParseString(key) || !Consume(':')) return false;
        Json val;
        if (!ParseValue(val)) return false;
        out.obj[std::move(key)] = std::move(val);
        if (Consume('}')) return true;
        if (!Consume(',')) return false;
      }
    }
    if (c == '[') {
      out.type = Json::Type::kArray;
      ++pos_;
      if (Consume(']')) return true;
      while (true) {
        Json val;
        if (!ParseValue(val)) return false;
        out.arr.push_back(std::move(val));
        if (Consume(']')) return true;
        if (!Consume(',')) return false;
      }
    }
    if (src_.compare(pos_, 4, "true") == 0) {
      out.type = Json::Type::kBool;
      out.b = true;
      pos_ += 4;
      return true;
    }
    if (src_.compare(pos_, 5, "false") == 0) {
      out.type = Json::Type::kBool;
      out.b = false;
      pos_ += 5;
      return true;
    }
    if (src_.compare(pos_, 4, "null") == 0) {
      out.type = Json::Type::kNull;
      pos_ += 4;
      return true;
    }
    char* end_ptr = nullptr;
    const double num = std::strtod(src_.c_str() + pos_, &end_ptr);
    if (end_ptr == src_.c_str() + pos_) return false;
    out.type = Json::Type::kNumber;
    out.n = num;
    pos_ = static_cast<size_t>(end_ptr - src_.c_str());
    return true;
  }

  const std::string& src_;
  size_t pos_ = 0;
};

// Standard FIPS 180-4 SHA-256 to avoid OpenSSL dependency.
class Sha256 {
 public:
  void Update(const uint8_t* data, size_t len) {
    total_bits_ += static_cast<uint64_t>(len) * 8ULL;
    size_t i = 0;
    if (buf_len_ > 0) {
      const size_t take = std::min(len, 64 - buf_len_);
      std::copy(data, data + take, buf_ + buf_len_);
      buf_len_ += take;
      i += take;
      if (buf_len_ == 64) {
        Transform(buf_);
        buf_len_ = 0;
      }
    }
    for (; i + 64 <= len; i += 64) Transform(data + i);
    if (i < len) {
      buf_len_ = len - i;
      std::copy(data + i, data + len, buf_);
    }
  }

  std::string HexDigest() {
    buf_[buf_len_++] = 0x80;
    if (buf_len_ > 56) {
      std::fill(buf_ + buf_len_, buf_ + 64, 0);
      Transform(buf_);
      buf_len_ = 0;
    }
    std::fill(buf_ + buf_len_, buf_ + 56, 0);
    for (int i = 0; i < 8; ++i) {
      buf_[63 - i] = static_cast<uint8_t>((total_bits_ >> (i * 8)) & 0xFF);
    }
    Transform(buf_);
    std::ostringstream oss;
    oss << std::hex << std::setfill('0');
    for (uint32_t h : state_) oss << std::setw(8) << h;
    return oss.str();
  }

 private:
  static inline uint32_t Rotr(uint32_t x, uint32_t n) { return (x >> n) | (x << (32 - n)); }

  void Transform(const uint8_t block[64]) {
    static constexpr uint32_t K[64] = {
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2};
    uint32_t w[64];
    for (int i = 0; i < 16; ++i) {
      w[i] = (static_cast<uint32_t>(block[i * 4]) << 24) |
             (static_cast<uint32_t>(block[i * 4 + 1]) << 16) |
             (static_cast<uint32_t>(block[i * 4 + 2]) << 8) |
             static_cast<uint32_t>(block[i * 4 + 3]);
    }
    for (int i = 16; i < 64; ++i) {
      const uint32_t s0 = Rotr(w[i - 15], 7) ^ Rotr(w[i - 15], 18) ^ (w[i - 15] >> 3);
      const uint32_t s1 = Rotr(w[i - 2], 17) ^ Rotr(w[i - 2], 19) ^ (w[i - 2] >> 10);
      w[i] = w[i - 16] + s0 + w[i - 7] + s1;
    }
    uint32_t a = state_[0], b = state_[1], c = state_[2], d = state_[3];
    uint32_t e = state_[4], f = state_[5], g = state_[6], h = state_[7];
    for (int i = 0; i < 64; ++i) {
      const uint32_t s1 = Rotr(e, 6) ^ Rotr(e, 11) ^ Rotr(e, 25);
      const uint32_t ch = (e & f) ^ ((~e) & g);
      const uint32_t t1 = h + s1 + ch + K[i] + w[i];
      const uint32_t s0 = Rotr(a, 2) ^ Rotr(a, 13) ^ Rotr(a, 22);
      const uint32_t maj = (a & b) ^ (a & c) ^ (b & c);
      const uint32_t t2 = s0 + maj;
      h = g; g = f; f = e; e = d + t1;
      d = c; c = b; b = a; a = t1 + t2;
    }
    state_[0] += a; state_[1] += b; state_[2] += c; state_[3] += d;
    state_[4] += e; state_[5] += f; state_[6] += g; state_[7] += h;
  }

  uint32_t state_[8] = {0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
                        0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19};
  uint8_t buf_[64] = {};
  size_t buf_len_ = 0;
  uint64_t total_bits_ = 0;
};

bool CheckLicenseGate(bool commercial_ok, const std::string& license, bool enforce_gate, std::string* err) {
#ifdef OPENSCOPY_COMMERCIAL_BUILD
  enforce_gate = true;
#endif
  if (!enforce_gate) return true;
  std::string lower = license;
  std::transform(lower.begin(), lower.end(), lower.begin(),
                 [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
  if (!commercial_ok || lower.find("agpl") != std::string::npos) {
    if (err) *err = "Model package blocked by commercial license gate (" + license + ")";
    return false;
  }
  return true;
}

std::vector<ModelVariant> ParseVariants(const Json& root) {
  std::vector<ModelVariant> out;
  const auto* arr = root.Get("variants");
  if (!arr || arr->type != Json::Type::kArray) return out;
  for (const auto& item : arr->arr) {
    if (item.type != Json::Type::kObject) continue;
    ModelVariant v;
    v.id = item.Str("id");
    v.file = item.Str("file");
    v.sha256 = item.Str("sha256");
    if (const auto* prefs = item.Get("prefer_on"); prefs && prefs->type == Json::Type::kArray) {
      for (const auto& p : prefs->arr) {
        if (p.type == Json::Type::kString) v.prefer_on.push_back(p.s);
      }
    }
    if (!v.file.empty()) out.push_back(std::move(v));
  }
  return out;
}

}  // namespace

std::string ComputeFileSha256(const std::string& path_utf8) {
  std::ifstream ifs(Utf8Path(path_utf8), std::ios::binary);
  if (!ifs) return {};
  Sha256 sha;
  std::array<uint8_t, 65536> buf{};
  while (ifs) {
    ifs.read(reinterpret_cast<char*>(buf.data()), static_cast<std::streamsize>(buf.size()));
    const auto n = static_cast<size_t>(ifs.gcount());
    if (n > 0) sha.Update(buf.data(), n);
  }
  return sha.HexDigest();
}

PackageStatus ResolveModelVariant(const std::string& root_dir,
                                  const std::vector<ModelVariant>& variants,
                                  bool prefer_gpu,
                                  ModelVariant* out_variant,
                                  std::string* out_model_path,
                                  std::string* err) {
  if (variants.empty()) {
    if (err) *err = "No model variants listed in manifest";
    return PackageStatus::kInvalidManifest;
  }
  const std::string target = prefer_gpu ? "gpu" : "cpu";
  const auto base = Utf8Path(root_dir);

  const ModelVariant* chosen = nullptr;
  for (const auto& v : variants) {
    const auto p = base / Utf8Path(v.file);
    if (!std::filesystem::is_regular_file(p)) continue;
    if (std::find(v.prefer_on.begin(), v.prefer_on.end(), target) != v.prefer_on.end()) {
      chosen = &v;
      break;
    }
  }
  if (!chosen) {
    for (const auto& v : variants) {
      if (std::filesystem::is_regular_file(base / Utf8Path(v.file))) {
        chosen = &v;
        break;
      }
    }
  }
  if (!chosen) {
    if (err) *err = "No variant ONNX file exists under " + root_dir;
    return PackageStatus::kIoError;
  }

  const std::string model_path = PathToUtf8(base / Utf8Path(chosen->file));
  if (!chosen->sha256.empty()) {
    const std::string actual = ComputeFileSha256(model_path);
    if (actual != chosen->sha256) {
      if (err) {
        *err = "SHA-256 mismatch for " + chosen->file + " (expected " + chosen->sha256 + ", got " +
               actual + ")";
      }
      return PackageStatus::kChecksumMismatch;
    }
  }
  if (out_variant) *out_variant = *chosen;
  if (out_model_path) *out_model_path = model_path;
  return PackageStatus::kOk;
}


namespace {

PackageStatus ReadJson(const std::filesystem::path& p, Json& out, std::string* err) {
  std::string text;
  if (!ReadTextFile(p, text)) {
    if (err) *err = "Failed to read " + PathToUtf8(p);
    return PackageStatus::kIoError;
  }
  if (!JsonParser(text).Parse(out)) {
    if (err) *err = "Invalid JSON in " + PathToUtf8(p);
    return PackageStatus::kInvalidManifest;
  }
  return PackageStatus::kOk;
}

}  // namespace

PackageStatus LoadDetectorPackage(const std::string& dir_utf8,
                                  DetectorPackage* out_pkg,
                                  std::string* err,
                                  bool enforce_commercial_gate) {
  if (!out_pkg) return PackageStatus::kInvalidManifest;
  const auto base = Utf8Path(dir_utf8);
  Json root;
  if (auto st = ReadJson(base / "model_manifest.json", root, err); st != PackageStatus::kOk) return st;
  if (root.type != Json::Type::kObject || root.Num("schema_version") != 2.0 ||
      root.Str("task") != "detect_classify") {
    if (err) *err = "Expected schema_version=2 and task='detect_classify' in " + dir_utf8;
    return PackageStatus::kInvalidManifest;
  }

  DetectorPackage pkg;
  pkg.root_dir = dir_utf8;
  pkg.name = root.Str("name");
  pkg.license = root.Str("license");
  pkg.commercial_ok = root.Bool("commercial_ok", false);
  if (!CheckLicenseGate(pkg.commercial_ok, pkg.license, enforce_commercial_gate, err)) {
    return PackageStatus::kLicenseBlocked;
  }
  pkg.variants = ParseVariants(root);
  if (pkg.variants.empty()) {
    if (err) *err = "Manifest has no variants";
    return PackageStatus::kInvalidManifest;
  }

  const Json& in = root.Obj("input");
  pkg.input_name = in.Str("name", pkg.input_name);
  if (const auto* sh = in.Get("shape"); sh && sh->type == Json::Type::kArray && sh->arr.size() == 4) {
    pkg.input_size = static_cast<int>(sh->arr[3].n);
    if (sh->arr[2].n != sh->arr[3].n) {
      if (err) *err = "Only square letterbox inputs are supported";
      return PackageStatus::kInvalidManifest;
    }
  }
  pkg.pad_value = static_cast<int>(in.Obj("letterbox").Num("pad_value", 0.0));

  const Json& pp = root.Obj("postprocess");
  auto& p = pkg.postprocess;
  p.conf = pp.Num("conf", p.conf);
  p.margin = pp.Num("margin", p.margin);
  p.nms_iou = pp.Num("nms_iou", p.nms_iou);
  p.min_roi_px = pp.Num("min_roi_px", p.min_roi_px);
  p.max_det = static_cast<int>(pp.Num("max_det", p.max_det));
  p.min_box_px = pp.Num("min_box_px", p.min_box_px);
  p.suppress_wrappers = pp.Bool("suppress_wrappers", p.suppress_wrappers);
  p.wrapper_child_area_ratio = pp.Num("wrapper_child_area_ratio", p.wrapper_child_area_ratio);
  p.wrapper_child_cover = pp.Num("wrapper_child_cover", p.wrapper_child_cover);
  p.wrapper_min_children = static_cast<int>(pp.Num("wrapper_min_children", p.wrapper_min_children));

  const Json& tr = root.Obj("tracker");
  pkg.tracker.iou = tr.Num("iou", pkg.tracker.iou);
  pkg.tracker.max_missed = static_cast<int>(tr.Num("max_missed", pkg.tracker.max_missed));
  pkg.tracker.ema_alpha = tr.Num("ema_alpha", pkg.tracker.ema_alpha);
  pkg.tracker.vote_window =
      std::max(1, static_cast<int>(tr.Num("vote_window", pkg.tracker.vote_window)));
  pkg.tracker.switch_hysteresis =
      std::max(0.0, tr.Num("switch_hysteresis", pkg.tracker.switch_hysteresis));
  pkg.tracker.min_confirm_frames =
      std::max(1, static_cast<int>(tr.Num("min_confirm_frames", pkg.tracker.min_confirm_frames)));

  Json tax;
  if (auto st = ReadJson(base / Utf8Path(root.Str("taxonomy", "taxonomy.json")), tax, err);
      st != PackageStatus::kOk) {
    return st;
  }
  if (tax.type == Json::Type::kArray) {
    for (const auto& e : tax.arr) {
      pkg.taxonomy.push_back({static_cast<int>(e.Num("id", -1.0)), e.Str("name"), e.Str("zh")});
    }
  }
  std::sort(pkg.taxonomy.begin(), pkg.taxonomy.end(),
            [](const TaxonomyEntry& a, const TaxonomyEntry& b) { return a.id < b.id; });
  // Class ids index the score vector directly, so they must be dense.
  bool dense = !pkg.taxonomy.empty();
  for (size_t i = 0; i < pkg.taxonomy.size(); ++i) dense &= pkg.taxonomy[i].id == static_cast<int>(i);
  if (!dense) {
    if (err) *err = "Taxonomy must list dense class ids 0..K-1";
    return PackageStatus::kInvalidManifest;
  }

  *out_pkg = std::move(pkg);
  return PackageStatus::kOk;
}

}  // namespace openscopy
