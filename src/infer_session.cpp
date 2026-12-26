#include "openscopy/infer_session.h"

#include <algorithm>
#include <cctype>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <sstream>
#include <thread>

#ifdef OPENSCOPY_WITH_ORT
#include <onnxruntime_cxx_api.h>
#if defined(_WIN32) && defined(OPENSCOPY_ORT_HAS_DML)
#include <dml_provider_factory.h>
#endif
#endif

namespace openscopy {

namespace {

int ResolveIntraThreads(int requested) {
  if (requested > 0) return requested;
  const unsigned cores = std::thread::hardware_concurrency();
  // Cap default CPU threads so background ORT inference does not starve OpenCV's preview pool.
  return std::clamp(static_cast<int>(cores / 4), 2, 4);
}

std::string ToLower(std::string s) {
  std::transform(s.begin(), s.end(), s.begin(),
                 [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
  return s;
}

// Deterministic fault-injection hook for fallback verification (disabled unless env var is set).
bool IsInjectedFailure(ExecutionProviderKind kind) {
  const char* env = std::getenv("OPENSCOPY_ORT_FAIL_EP");
  if (!env || env[0] == '\0') return false;
  std::string token;
  if (kind == ExecutionProviderKind::kDirectML) token = "dml";
  else if (kind == ExecutionProviderKind::kCuda) token = "cuda";
  else if (kind == ExecutionProviderKind::kCoreML) token = "coreml";
  else return false;

  std::stringstream ss(ToLower(env));
  std::string item;
  while (std::getline(ss, item, ',')) {
    if (item == token || item == "all" || item == "gpu") return true;
  }
  return false;
}

#ifdef OPENSCOPY_WITH_ORT
// Process-wide immortal singleton Env avoids duplicate ORT pools and DLL_PROCESS_DETACH teardown races.
Ort::Env& SharedOrtEnv() {
  static Ort::Env* env = new Ort::Env(ORT_LOGGING_LEVEL_WARNING, "openscopy_ort");
  return *env;
}

std::filesystem::path Utf8ToPath(const std::string& utf8) {
  return std::filesystem::path(
      std::u8string(reinterpret_cast<const char8_t*>(utf8.data()), utf8.size()));
}

#ifdef _WIN32
bool HasNonAscii(const std::string& utf8) {
  return std::any_of(utf8.begin(), utf8.end(), [](unsigned char c) { return c >= 0x80; });
}

bool ReadFileBytes(const std::filesystem::path& path, std::vector<char>& out) {
  std::ifstream ifs(path, std::ios::binary | std::ios::ate);
  if (!ifs) return false;
  const auto sz = ifs.tellg();
  if (sz <= 0) return false;
  out.resize(static_cast<size_t>(sz));
  ifs.seekg(0, std::ios::beg);
  return static_cast<bool>(ifs.read(out.data(), sz));
}
#endif

bool HasAvailableProvider(const std::string& provider_name) {
  const auto avail = Ort::GetAvailableProviders();
  return std::find(avail.begin(), avail.end(), provider_name) != avail.end();
}
#endif

}  // namespace

struct InferSession::Impl {
  std::string model_path_utf8;
  std::string active_model_path_utf8;
  SessionConfig cfg;
  ExecutionProviderKind active_provider = ExecutionProviderKind::kNone;
  std::vector<std::string> fallback_reasons;
  std::vector<TensorSpec> inputs;
  std::vector<TensorSpec> outputs;

#ifdef OPENSCOPY_WITH_ORT
  std::unique_ptr<Ort::Session> session;
  Ort::MemoryInfo mem_info{Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault)};
  std::vector<std::string> input_names;
  std::vector<std::string> output_names;
  std::vector<const char*> input_name_ptrs;
  std::vector<const char*> output_name_ptrs;

  std::vector<ExecutionProviderKind> BuildCandidateChain(DevicePreference pref) const {
    if (pref == DevicePreference::kCpu) return {ExecutionProviderKind::kCpu};
    std::vector<ExecutionProviderKind> chain;
#if defined(_WIN32)
#if defined(OPENSCOPY_ORT_HAS_DML)
    chain.push_back(ExecutionProviderKind::kDirectML);
#endif
#if defined(OPENSCOPY_ORT_HAS_CUDA)
    chain.push_back(ExecutionProviderKind::kCuda);
#endif
#elif defined(__APPLE__)
    chain.push_back(ExecutionProviderKind::kCoreML);
#else
#if defined(OPENSCOPY_ORT_HAS_CUDA)
    chain.push_back(ExecutionProviderKind::kCuda);
#endif
#endif
    chain.push_back(ExecutionProviderKind::kCpu);
    return chain;
  }

  bool TryCreateForProvider(ExecutionProviderKind kind, std::string& fail_reason) {
    if (IsInjectedFailure(kind)) {
      fail_reason = ProviderToString(kind) + ": injected failure via OPENSCOPY_ORT_FAIL_EP";
      return false;
    }

    try {
      Ort::SessionOptions opts;
      opts.SetGraphOptimizationLevel(GraphOptimizationLevel::ORT_ENABLE_ALL);
      opts.SetIntraOpNumThreads(ResolveIntraThreads(cfg.intra_op_threads));
      if (kind == ExecutionProviderKind::kCpu) {
        // Prevent x64 non-VNNI AVX2 VPMADDUBSW 16-bit saturation on full-range U8S8 QDQ weights;
        // ORT gates this on MlasPlatformU8S8Overflow(), so VNNI/ARM CPUs keep full speed.
        opts.AddConfigEntry("session.x64quantprecision", "1");
      }

      if (kind == ExecutionProviderKind::kDirectML) {
#if defined(_WIN32) && defined(OPENSCOPY_ORT_HAS_DML)
        // DirectML requires sequential execution and disabled mem-pattern to avoid D3D12 crashes.
        opts.DisableMemPattern();
        opts.SetExecutionMode(ExecutionMode::ORT_SEQUENTIAL);
        const OrtDmlApi* dml_api = nullptr;
        Ort::Status st(Ort::GetApi().GetExecutionProviderApi(
            "DML", ORT_API_VERSION, reinterpret_cast<const void**>(&dml_api)));
        if (!st.IsOK() || !dml_api) {
          fail_reason = "DirectML: provider API unavailable";
          return false;
        }
        Ort::Status app_st(dml_api->SessionOptionsAppendExecutionProvider_DML(opts, cfg.device_id));
        if (!app_st.IsOK()) {
          fail_reason = "DirectML: " + app_st.GetErrorMessage();
          return false;
        }
#else
        fail_reason = "DirectML: not enabled in this build";
        return false;
#endif
      } else if (kind == ExecutionProviderKind::kCuda) {
#if defined(OPENSCOPY_ORT_HAS_CUDA)
        if (!HasAvailableProvider("CUDAExecutionProvider")) {
          fail_reason = "CUDA: provider not registered in ORT binary";
          return false;
        }
        OrtCUDAProviderOptions cuda_opts{};
        cuda_opts.device_id = cfg.device_id;
        opts.AppendExecutionProvider_CUDA(cuda_opts);
#else
        fail_reason = "CUDA: not enabled in this build";
        return false;
#endif
      } else if (kind == ExecutionProviderKind::kCoreML) {
#if defined(__APPLE__)
        opts.AppendExecutionProvider("CoreML", {});
#else
        fail_reason = "CoreML: unsupported platform";
        return false;
#endif
      }

      const std::string& chosen_model_utf8 =
          (kind == ExecutionProviderKind::kCpu && !cfg.cpu_fallback_model_path.empty())
              ? cfg.cpu_fallback_model_path
              : model_path_utf8;
      const auto fs_path = Utf8ToPath(chosen_model_utf8);
      std::unique_ptr<Ort::Session> cand_sess;
#ifdef _WIN32
      // Load non-ASCII paths via UTF-16 ifstream into memory so ORT's internal ModelPath
      // never triggers Windows ANSI code-page conversion failures on cross-locale paths.
      if (HasNonAscii(chosen_model_utf8)) {
        std::vector<char> model_bytes;
        if (!ReadFileBytes(fs_path, model_bytes)) {
          fail_reason = ProviderToString(kind) + ": failed to read model file";
          return false;
        }
        cand_sess = std::make_unique<Ort::Session>(
            SharedOrtEnv(), model_bytes.data(), model_bytes.size(), opts);
      } else {
        cand_sess = std::make_unique<Ort::Session>(SharedOrtEnv(), fs_path.c_str(), opts);
      }
#else
      cand_sess = std::make_unique<Ort::Session>(SharedOrtEnv(), fs_path.c_str(), opts);
#endif

      Ort::AllocatorWithDefaultOptions alloc;
      std::vector<TensorSpec> in_specs;
      std::vector<TensorSpec> out_specs;
      std::vector<std::string> in_names;
      std::vector<std::string> out_names;
      const size_t n_in = cand_sess->GetInputCount();
      const size_t n_out = cand_sess->GetOutputCount();
      for (size_t i = 0; i < n_in; ++i) {
        auto name = cand_sess->GetInputNameAllocated(i, alloc);
        auto info = cand_sess->GetInputTypeInfo(i).GetTensorTypeAndShapeInfo();
        in_names.emplace_back(name.get());
        in_specs.push_back({in_names.back(), info.GetShape()});
      }
      for (size_t i = 0; i < n_out; ++i) {
        auto name = cand_sess->GetOutputNameAllocated(i, alloc);
        auto info = cand_sess->GetOutputTypeInfo(i).GetTensorTypeAndShapeInfo();
        out_names.emplace_back(name.get());
        out_specs.push_back({out_names.back(), info.GetShape()});
      }

      // Probe run with a minimal zero tensor catches missing kernels (e.g. Blackwell sm_120) or bad drivers.
      std::vector<std::vector<float>> probe_bufs(n_in);
      std::vector<Ort::Value> probe_vals;
      std::vector<const char*> in_ptrs, out_ptrs;
      for (const auto& s : in_names) in_ptrs.push_back(s.c_str());
      for (const auto& s : out_names) out_ptrs.push_back(s.c_str());
      probe_vals.reserve(n_in);
      for (size_t i = 0; i < n_in; ++i) {
        std::vector<int64_t> shape = in_specs[i].shape;
        size_t numel = 1;
        for (auto& d : shape) {
          if (d <= 0) d = 1;
          numel *= static_cast<size_t>(d);
        }
        probe_bufs[i].assign(numel, 0.0f);
        probe_vals.push_back(Ort::Value::CreateTensor<float>(
            mem_info, probe_bufs[i].data(), probe_bufs[i].size(), shape.data(), shape.size()));
      }
      (void)cand_sess->Run(Ort::RunOptions{nullptr}, in_ptrs.data(), probe_vals.data(),
                           probe_vals.size(), out_ptrs.data(), out_ptrs.size());

      session = std::move(cand_sess);
      inputs = std::move(in_specs);
      outputs = std::move(out_specs);
      input_names = std::move(in_names);
      output_names = std::move(out_names);
      input_name_ptrs.clear();
      output_name_ptrs.clear();
      for (const auto& s : input_names) input_name_ptrs.push_back(s.c_str());
      for (const auto& s : output_names) output_name_ptrs.push_back(s.c_str());
      active_provider = kind;
      active_model_path_utf8 = chosen_model_utf8;
      return true;
    } catch (const Ort::Exception& e) {
      fail_reason = ProviderToString(kind) + ": " + e.what();
      return false;
    } catch (const std::exception& e) {
      fail_reason = ProviderToString(kind) + ": " + e.what();
      return false;
    }
  }

  bool RunOnce(const std::vector<TensorView>& in_views, std::vector<TensorBuffer>& out_bufs) {
    std::vector<const char*> in_ptrs;
    std::vector<Ort::Value> in_vals;
    in_ptrs.reserve(in_views.size());
    in_vals.reserve(in_views.size());
    for (const auto& tv : in_views) {
      in_ptrs.push_back(tv.name.c_str());
      in_vals.push_back(Ort::Value::CreateTensor<float>(
          mem_info, const_cast<float*>(tv.data), tv.numel, tv.shape.data(), tv.shape.size()));
    }
    auto ort_outs = session->Run(Ort::RunOptions{nullptr}, in_ptrs.data(), in_vals.data(),
                                 in_vals.size(), output_name_ptrs.data(), output_name_ptrs.size());
    out_bufs.resize(ort_outs.size());
    for (size_t i = 0; i < ort_outs.size(); ++i) {
      auto info = ort_outs[i].GetTensorTypeAndShapeInfo();
      const auto shape = info.GetShape();
      const size_t count = info.GetElementCount();
      const float* ptr = ort_outs[i].GetTensorData<float>();
      out_bufs[i].name = output_names[i];
      out_bufs[i].shape = shape;
      out_bufs[i].data.assign(ptr, ptr + count);
    }
    return true;
  }
#endif
};

InferSession::InferSession() : impl_(std::make_unique<Impl>()) {}
InferSession::~InferSession() = default;
InferSession::InferSession(InferSession&&) noexcept = default;
InferSession& InferSession::operator=(InferSession&&) noexcept = default;

bool InferSession::IsOrtEnabled() {
#ifdef OPENSCOPY_WITH_ORT
  return true;
#else
  return false;
#endif
}

std::string InferSession::ProviderToString(ExecutionProviderKind kind) {
  switch (kind) {
    case ExecutionProviderKind::kDirectML: return "DirectML";
    case ExecutionProviderKind::kCuda: return "CUDA";
    case ExecutionProviderKind::kCoreML: return "CoreML";
    case ExecutionProviderKind::kCpu: return "CPU";
    default: return "None";
  }
}

bool InferSession::IsGpuProvider(ExecutionProviderKind kind) {
  return kind == ExecutionProviderKind::kDirectML || kind == ExecutionProviderKind::kCuda ||
         kind == ExecutionProviderKind::kCoreML;
}

bool InferSession::Create(const std::string& onnx_path_utf8,
                          const SessionConfig& cfg,
                          std::string* err) {
  Destroy();
  impl_->model_path_utf8 = onnx_path_utf8;
  impl_->cfg = cfg;
#ifdef OPENSCOPY_WITH_ORT
  const auto chain = impl_->BuildCandidateChain(cfg.device_pref);
  for (auto kind : chain) {
    std::string reason;
    if (impl_->TryCreateForProvider(kind, reason)) return true;
    impl_->fallback_reasons.push_back(reason);
  }
  if (err) *err = FallbackReason();
  return false;
#else
  (void)onnx_path_utf8;
  (void)cfg;
  if (err) *err = "ONNX Runtime support disabled (build with -DOPENSCOPY_WITH_ORT=ON)";
  return false;
#endif
}

void InferSession::Destroy() {
#ifdef OPENSCOPY_WITH_ORT
  impl_->session.reset();
  impl_->input_names.clear();
  impl_->output_names.clear();
  impl_->input_name_ptrs.clear();
  impl_->output_name_ptrs.clear();
#endif
  impl_->inputs.clear();
  impl_->outputs.clear();
  impl_->fallback_reasons.clear();
  impl_->active_model_path_utf8.clear();
  impl_->active_provider = ExecutionProviderKind::kNone;
}

bool InferSession::Run(const std::vector<TensorView>& inputs,
                       std::vector<TensorBuffer>& outputs,
                       std::string* err) {
#ifdef OPENSCOPY_WITH_ORT
  if (!impl_->session) {
    if (err) *err = "Session not initialized";
    return false;
  }
  try {
    return impl_->RunOnce(inputs, outputs);
  } catch (const Ort::Exception& e) {
    if (!IsGpuProvider(impl_->active_provider)) {
      if (err) *err = e.what();
      return false;
    }
    impl_->fallback_reasons.push_back(ProviderToString(impl_->active_provider) +
                                      " runtime error: " + e.what());
    impl_->session.reset();
    impl_->active_provider = ExecutionProviderKind::kNone;
    std::string cpu_err;
    if (!impl_->TryCreateForProvider(ExecutionProviderKind::kCpu, cpu_err)) {
      if (err) *err = cpu_err;
      return false;
    }
    try {
      return impl_->RunOnce(inputs, outputs);
    } catch (const Ort::Exception& e2) {
      if (err) *err = e2.what();
      return false;
    }
  }
#else
  (void)inputs;
  (void)outputs;
  if (err) *err = "ONNX Runtime support disabled";
  return false;
#endif
}

bool InferSession::IsReady() const {
#ifdef OPENSCOPY_WITH_ORT
  return impl_->session != nullptr;
#else
  return false;
#endif
}

ExecutionProviderKind InferSession::ActiveProvider() const { return impl_->active_provider; }

std::string InferSession::ActiveProviderName() const {
  return ProviderToString(impl_->active_provider);
}

const std::string& InferSession::ActiveModelPath() const { return impl_->active_model_path_utf8; }

std::string InferSession::FallbackReason() const {
  std::string out;
  for (size_t i = 0; i < impl_->fallback_reasons.size(); ++i) {
    if (i) out += "; ";
    out += impl_->fallback_reasons[i];
  }
  return out;
}

const std::vector<TensorSpec>& InferSession::Inputs() const { return impl_->inputs; }
const std::vector<TensorSpec>& InferSession::Outputs() const { return impl_->outputs; }

}  // namespace openscopy
