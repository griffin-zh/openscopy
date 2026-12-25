# OpenScope Models Directory

本目录用于本地开发与自动化验证期间存放模型包，**所有 ONNX 模型权重包均被 `.gitignore` 忽略，不随开源代码库直接提交**（CI 通过 GitHub Release 资产包按需拉取；测试金标图位于 `data/golden_v5/`）。

## 目录规范（V5 单阶段 14 类显微检测+分类，`schema_version = 2`）

```text
models/
├── v5_acc_1024/                 # 默认旗舰单阶段 14 类模型包（YOLO11m @ 1024×1024）
│   ├── model_fp16.onnx          # 桌面 GPU (DirectML / CUDA / CoreML) 半精度变体
│   ├── model_int8_qdq.onnx      # CPU / 移动端 NPU (QNN / XNNPACK) Static QDQ INT8 变体
│   ├── taxonomy.json            # 14 类 id / name / zh 定义
│   └── model_manifest.json      # schema_version=2，含变体路由、预处理、后处理门禁、跟踪参数、SHA-256 与授权字段
└── v5_edge_768/                 # 可选端侧轻量模型包（YOLO11s @ 768×768 Static QDQ INT8）
```

## 授权合规门禁

当模型包 `model_manifest.json` 标记 `commercial_ok: false` 或包含 `AGPL-3.0` 许可声明时，开启 `OPENSCOPE_COMMERCIAL_BUILD=ON` 编译的商业发行构建会自动拒绝加载该模型包（返回 `OS_ERR_LICENSE_BLOCKED`）。
