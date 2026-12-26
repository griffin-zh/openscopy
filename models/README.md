# OpenScopy Optional Model Packages (`models/`)

All ONNX model weights in this directory are ignored by `.gitignore` and are **never bundled** in the OpenScopy source repository or default Apache-2.0 portable binary releases.

OpenScopy works out of the box without any model package (eyepiece crop, GPU Micro-ISP, video focus stacking, stabilization, time-lapse, and calibrated scale bar all run natively with zero ML dependencies). To enable optional live organism detection & classification, place a `schema_version = 2` model package directory here or select it from the top bar in OpenScopy Studio.

## Expected Package Layout (`schema_version = 2`)

```text
models/
├── v5_acc_1024/                 # Desktop accuracy preset (1024x1024, 14 classes)
│   ├── model_fp16.onnx          # GPU (DirectML / CUDA / CoreML) FP16 variant
│   ├── model_int8_qdq.onnx      # CPU / NPU Static QDQ INT8 variant
│   ├── taxonomy.json            # Class id / English name / Chinese name
│   └── model_manifest.json      # Variants, SHA-256, preprocessing, postprocessing & license fields
└── v5_edge_768/                 # Lightweight edge preset (768x768 Static QDQ INT8)
```

## License Gate (`OPENSCOPY_COMMERCIAL_BUILD`)

Each `model_manifest.json` declares `"license"` and `"commercial_ok"`. Research model packages trained on non-commercial academic datasets (such as EMDS-6/7 or SinfNet) or AGPL-3.0 training frameworks must set `"commercial_ok": false`. Builds compiled with `-DOPENSCOPY_COMMERCIAL_BUILD=ON` enforce a hard runtime gate and return `OS_ERR_LICENSE_BLOCKED` if a non-commercial or AGPL model package is loaded.

---

## 中文说明

本目录用于存放可选的本地 ONNX 显微识别模型包（已被 `.gitignore` 忽略，**不随开源代码仓或默认绿色安装包分发**）。未配置模型包时，OpenScopy 的去黑圈、GPU 显微画质管线、视频焦点堆叠、稳像延时与物理比例尺等全部核心功能均可正常使用。开启 `-DOPENSCOPY_COMMERCIAL_BUILD=ON` 的商业构建会自动校验 `model_manifest.json` 中的 `commercial_ok` 与许可证字段，拒绝加载非商用或 `AGPL` 权重。
