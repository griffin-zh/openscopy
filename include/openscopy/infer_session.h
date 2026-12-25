#pragma once

#include <cstdint>
#include <memory>
#include <string>
#include <vector>

namespace openscopy {

enum class DevicePreference {
  kAuto = 0,
  kGpu = 1,
  kCpu = 2,
};

enum class ExecutionProviderKind {
  kNone = 0,
  kDirectML = 1,
  kCuda = 2,
  kCoreML = 3,
  kCpu = 4,
};

struct SessionConfig {
  DevicePreference device_pref = DevicePreference::kAuto;
  int device_id = 0;
  // 0 picks half of hardware_concurrency (leaving headroom for the ISP thread).
  int intra_op_threads = 0;
  // Optional CPU-optimized ONNX path (e.g. INT8 QDQ) loaded automatically if GPU EPs fall back to CPU.
  std::string cpu_fallback_model_path;
};

struct TensorSpec {
  std::string name;
  std::vector<int64_t> shape;
};

struct TensorView {
  std::string name;
  std::vector<int64_t> shape;
  const float* data = nullptr;
  size_t numel = 0;
};

struct TensorBuffer {
  std::string name;
  std::vector<int64_t> shape;
  std::vector<float> data;
};

// PIMPL wrapper over a single ONNX Runtime session with probe-verified EP fallback.
class InferSession {
 public:
  InferSession();
  ~InferSession();

  InferSession(const InferSession&) = delete;
  InferSession& operator=(const InferSession&) = delete;
  InferSession(InferSession&&) noexcept;
  InferSession& operator=(InferSession&&) noexcept;

  static bool IsOrtEnabled();
  static std::string ProviderToString(ExecutionProviderKind kind);
  static bool IsGpuProvider(ExecutionProviderKind kind);

  // Creates a session and runs a zero-tensor probe before declaring the EP active.
  bool Create(const std::string& onnx_path_utf8,
              const SessionConfig& cfg = {},
              std::string* err = nullptr);
  void Destroy();

  // Runs inference; falls back to CPU once if a GPU provider fails at runtime.
  bool Run(const std::vector<TensorView>& inputs,
           std::vector<TensorBuffer>& outputs,
           std::string* err = nullptr);

  bool IsReady() const;
  ExecutionProviderKind ActiveProvider() const;
  std::string ActiveProviderName() const;
  const std::string& ActiveModelPath() const;
  std::string FallbackReason() const;
  const std::vector<TensorSpec>& Inputs() const;
  const std::vector<TensorSpec>& Outputs() const;

 private:
  struct Impl;
  std::unique_ptr<Impl> impl_;
};

}  // namespace openscopy
