# OpenScopy Studio

**开源 GPU 加速显微视频与图像后处理桌面工作站**

[English](README.md) | [简体中文](README_ZH.md) | [开源协议：Apache-2.0](LICENSE)

OpenScopy 面向显微摄影爱好者、高校实验教学与科普创作者，将常见的原始显微素材——**手机直怼目镜拍出的带黑圈抖动视频、厚样本细准焦扫焦视频、高彩噪 DIY 暗场画面、数小时连续连拍的 8/16 位 TIFF 图像序列**——在数秒内一键处理为画面干净、防抖稳定、带真实微米比例尺的成片与左右对比作品，**全程无需编写任何 Python 脚本或折腾 ImageJ / Fiji 宏插件**。

---

## 处理前后直观对比

### 1. 扫焦视频全焦面合成（Focus Stacking，景深扩展焦点堆叠）
高倍物镜景深极浅，单帧只能看清局部平面。保持载物台不动、拧动细准焦螺旋录制 2–5 秒“糊 → 清 → 糊”扫焦视频，OpenScopy 自动抽选关键帧、亚像素对齐并融合所有清晰焦平面：

![扫焦全焦面焦点堆叠前后对比](docs/assets/compare_focus_stack.png)

### 2. 手机直对目镜自动裁黑圈 + 平场白平衡 + 相位防抖
无需购买昂贵三目镜筒，手持手机贴近目镜录完拖入工作台即可自动识别并裁去圆形黑框、校正卤素灯偏黄暗角与横向色差，并消除手抖：

![手机直对目镜去黑圈与显微显影对比](docs/assets/compare_eyepiece_isp.png)

### 3. DIY 暗场与偏振晶体纯黑底降噪增强
在压暗暗场背景彩色噪点的同时保护纯黑底色不下陷、不发灰，完整保留双折射晶体的干涉色彩与活体边缘锐度：

![暗场黑底降噪增强前后对比](docs/assets/compare_darkfield.png)

---

## 核心功能一览

| 工作流模块 | OpenScopy 自动完成的工作 |
| --- | --- |
| **智能体检分诊与新手剧本** | 原生 C++20 `MediaAdvisor` 在 `150 ms` 内自动探测目镜黑圈、径向暗角、色偏强度、Z 轴扫焦清晰度增益、帧间手抖与频闪，自动编排最优出片管线，并内置 3 支免版权开箱样片。 |
| **视频扫焦全焦面堆叠 v3** | 基于亚像素配准 + 多尺度拉普拉斯金字塔极大值融合（`PMax`）与正则化深度引导融合（`DMap`），针对快速游动活体设有防重影保护。 |
| **6 阶段显微图像信号处理管线（Micro-ISP）** | 线性光空间坏点抑制、盲平场暗角校正、横向与轴向色差清理、全局曝光/白平衡锁定、局部对比度增强（限制对比度自适应直方图均衡 `CLAHE` + 噪声门控引导滤波）与暗场护黑联合色度降噪；支持视口内 `< 16 ms` 实时着色器调色预览。 |
| **双视频同步对比与一键导出左右对比片** | 成片渲染后支持单一共享进度条双路帧级同步播放（并排对比或滑动分割对比），并可一键导出带标签的 **左右对比 PNG 大图或 H.264 MP4 视频**，方便直接分享至论坛、实验报告或社交平台。 |
| **去闪烁防漂移延时浓缩与 16 位序列胶片条** | 自动识别多文件夹连拍的 8/16 位 TIFF/PNG 序列（自动生成可点击跳帧缩略图胶片条），消除长时光源频闪与载物台慢速热漂移。 |
| **诚实的两点微米物理标定** | 用画布标尺在测微台尺照片上拉线一次即可保存各物镜档位（`4x / 10x / 40x / 100x`）的微米/像素系数；**未完成物理标定时绝不伪造微米（`um`）比例尺**。 |
| **中英双语桌面界面（`EN / 中文`）** | 首次启动按操作系统语言自动匹配中文或英文，右上角可随时一键热切换 `EN / 中文`，并内置非生物伪影避坑图鉴（气泡 vs 细胞、棉纤维 vs 线虫）。 |
| **可插拔本地 ONNX 模型扩展接口** | 提供标准 C 语言二进制接口（C ABI）与 ONNX Runtime DirectML 显卡推理支持，用户可按 [`models/README.md`](models/README.md) 规范自行挂载本地物种检测/分类模型包（默认开源发行包不捆绑任何受限权重）。 |

---

## 显卡并行加速与流水线实测性能

OpenScopy 在运行时动态加载系统原生 OpenCL 1.2 驱动（跨平台显卡通用并行计算接口，Windows 加载 `OpenCL.dll`，Linux 加载 `libOpenCL.so.1`），**编译期零外部重型显卡开发包依赖**。6 阶段 Micro-ISP 算子在显存内单链路融合，配合 4 级有界队列异步视频流水线（`硬件解码 -> 融合稳像 + GPU Micro-ISP -> 异步 AI -> 硬件 H.264 编码`）；无独立显卡或云端虚拟机环境下可自动回退至多核 CPU（亦可通过环境变量 `OPENSCOPY_ISP_BACKEND=cpu` 强制切换）。

实测平台：**NVIDIA GeForce RTX 5060 Ti + AMD Ryzen 7 7800X3D**（`720x1280` 明场显微视频）：

| 实测项目 | 原单线程 CPU 基线 | OpenCL GPU 融合核 + 4 级异步流水线 | 提速倍数 |
| --- | ---: | ---: | ---: |
| **6 阶段 `SimpleMicroIsp` 单帧耗时（`720x1280`）** | `26.83 ms` (中位数 P50) / `31.56 ms` (P95) | **`1.32 ms` (P50) / `1.43 ms` (P95)** | **20.3x – 22.1x** |
| **1,246 帧全片导出（`41.5 秒`，稳像 + Micro-ISP + H.264）** | `~49.0 s` | **`12.79 s`**（端到端约 `97 fps`） | **~3.8x – 4.0x** |

全部 GPU 计算核均通过与 C++20 参考实现的像素级一致性门控测试（全预设平均绝对误差 `MAE <= 1.5 / 255`）。

---

## 快速上手（Windows x64 安装向导 / 绿色免安装版）

### 方式一：图形化安装向导（推荐）
1. 前往 [GitHub Releases](https://github.com/griffin-zh/openscopy/releases) 下载 **`OpenScopy-Studio-v<版本号>-win64-setup.exe`**。
2. 双击运行安装向导（默认免管理员权限每用户安装，也可在向导中切换为所有用户安装，自动创建开始菜单与桌面快捷方式，并支持系统“应用与功能”标准卸载）。
   > **SmartScreen 提示说明**：开源版本暂未购买商业代码签名证书。核对同页面 `.sha256` 校验值后，如 Windows SmartScreen 弹出提示，点击 **更多信息 -> 仍要运行** 即可。
3. 安装完成后从开始菜单或桌面快捷方式启动 **OpenScopy Studio**。

### 方式二：绿色免安装版（Portable ZIP）
1. 前往 [GitHub Releases](https://github.com/griffin-zh/openscopy/releases) 下载 **`OpenScopy-Studio-v<版本号>-win64-portable.zip`**，解压到任意目录即可。
2. 双击运行 **`openscopy_studio.exe`**（已随目录打包所需 Visual C++ 运行库，干净 Windows 系统开箱即用）。

### 首次体验
1. 直接点击首页任意内置免版权演示剧本体验一键出片，或将你拍摄的 `.mp4 / .mov / .avi / .png / .tif` 文件及连拍文件夹直接拖入窗口。
2. 在 **智能引导** 页点击一键出片（或切换到 **专业管线 (Micro-ISP)** 微调参数），完成后点击 **导出左右对比 MP4 / 导出左右对比图** 即可保存分享。

> **干净目录约定**：运行期临时预览图、着色器缓存与物镜标定配置统一写入系统用户目录 `%LOCALAPPDATA%\OpenScopyStudio`，绝不污染安装目录或绿色解压目录。

---

## 命令行无头工具（`openscopy_cli`）

桌面工作站的全部核心算法均沉淀在零界面依赖的 C++20 核心库（`openscopy_core` 与动态库 `openscopy_c_api`）中，可通过 `openscopy_cli` 批量脚本调用：

```powershell
# 1. 素材智能体检与推荐管线编排（输出中英双语 JSON）
.\openscopy_cli.exe advise --input samples/02_pollen_focus_sweep_demo.mp4

# 2. 扫焦视频一键合成全焦面静态大图 + 明场 Micro-ISP 显影
.\openscopy_cli.exe pipeline --input samples/02_pollen_focus_sweep_demo.mp4 --out out_stack --recon focus_stack --preset brightfield

# 3. 手机目镜视频自动去黑圈 + 相位稳像 + Micro-ISP + 叠加实测微米比例尺
.\openscopy_cli.exe pipeline --input samples/01_eyepiece_live_demo.mp4 --out out_live --auto-crop --recon stabilize --preset brightfield --um-per-px 0.65 --objective 40x

# 4. 导出带标签的左右对比 PNG 静态图或 H.264 MP4 视频
.\openscopy_cli.exe compare --before out_stack/before_preview.png --after out_stack/stacked_output.png --out compare_stack.png --left-label "Best Single Z-Frame" --right-label "OpenScopy Focus Stack"

# 5. 基准测速（自动报告当前启用的 OpenCL 显卡后端或 CPU 后端）
.\openscopy_cli.exe bench --input samples/01_eyepiece_live_demo.mp4 --frames 120 --simple-isp --preset brightfield
```

---

## 从源码编译与打包

### 环境准备
- **Windows 10/11 x64**，Visual Studio 2022（勾选“使用 C++ 的桌面开发”）、CMake `>= 3.20`、Ninja
- **vcpkg** 安装 OpenCV 4：
  ```powershell
  vcpkg install "opencv4[core,jpeg,png,tiff,msmf,thread]:x64-windows"
  ```
- **Flutter SDK**（`stable >= 3.24`，用于构建 `app/` 桌面工作站界面）

### 1. 编译与测试 C++20 核心库及动态接口
```powershell
cmake -S . -B build-installed `
  -DCMAKE_TOOLCHAIN_FILE="$env:VCPKG_ROOT/scripts/buildsystems/vcpkg.cmake" `
  -DOPENSCOPY_WITH_ORT=OFF -DCMAKE_BUILD_TYPE=Release
cmake --build build-installed --config Release
ctest --test-dir build-installed -C Release --output-on-failure
```
*（如需开启本地 ONNX Runtime DirectML 显卡推理支持，可参考 [`.github/workflows/openscopy-ci.yml`](.github/workflows/openscopy-ci.yml) 配置 `-DOPENSCOPY_WITH_ORT=ON -DOPENSCOPY_ORT_FLAVOR=directml`。）*

### 2. 编译桌面端并打包绿色便携归档
```powershell
Push-Location app
flutter pub get
flutter analyze
flutter test test/workbench_widget_test.dart test/ffi_integration_test.dart
Pop-Location

pwsh -NoProfile -File app/tool/build_windows.ps1 -Config Release -BuildName 0.1.0 -BuildNumber 1
pwsh -NoProfile -File scripts/package_release_win64.ps1 -Version 0.1.0
pwsh -NoProfile -File scripts/package_installer_win64.ps1 -Version 0.1.0
# 可选：自动化验证静默安装、安装后 CLI 运行与静默卸载闭环
pwsh -NoProfile -File scripts/verify_installer_win64.ps1 -InstallerPath dist/OpenScopy-Studio-v0.1.0-win64-setup.exe
```

> **GitHub 自动构建发布**：推送语义化版本标签（如 `git tag v0.1.0 && git push origin v0.1.0`）或手动触发 [`.github/workflows/openscopy-release.yml`](.github/workflows/openscopy-release.yml)，将自动完成编译、测试、打包安装包 `.exe` 与便携版 `.zip`、静默安装/卸载门禁验证并发布至 GitHub Releases。

---

## 架构与算法设计文档

- [产品与功能设计说明](docs/functional-design.md)
- [系统分层架构与 C ABI 边界](docs/architecture.md)
- [Simple Micro-ISP 6 阶段轻量显微显影管线设计](docs/simple-isp-design.md)
- [视频扫焦全焦面合成 v3 算法设计](docs/focus-stacking-v3-design.md)
- [显微延时摄影去闪烁与防漂移算法设计](docs/timelapse-design.md)
- [可选本地 ONNX 模型包接入规范](models/README.md)
- [内置程序化免版权演示样片说明（`CC0 / Apache-2.0`）](samples/README.md)

---

## 开源协议、模型合规隔离与非医疗免责声明

- **源码与绿色二进制发行包**：采用 **[Apache License 2.0](LICENSE)** 开源协议（第三方开源组件归属声明详见 [`NOTICE`](NOTICE)）。
- **纯净分发门控**：本代码库与默认绿色便携包**不包含任何非商用 / AGPL 模型权重，也不包含任何未获授权的第三方社区实拍视频**。当用户在本地挂载外部 ONNX 模型包时，开启 `OPENSCOPY_COMMERCIAL_BUILD=1` 将在运行时自动拒绝 `commercial_ok: false` 的非商用模型清单。
- **非医疗用途声明**：OpenScopy 仅用于光学显微影像增强、科普教学与物理几何测量，**不属于医疗器械，严禁用于任何人体血液、临床医学或寄生虫疾病诊断**。
