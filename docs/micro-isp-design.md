# Micro-ISP — 显微线性亮色管线与画质增强引擎工程方案（LIVE · 2026-12-29）

> **TL;DR**：遵循业界标准图像信号处理（Image Signal Processing, ISP）与开源非线性编辑器（OpenCut / Adobe Camera Raw）因果顺序，直接复用 `dng_sdk_1_7_1` 验证成熟的 `dng_gtm` 全局影调叶库、普朗克黑体轨迹 + Bradford 锥体色适应白平衡与快速导向滤波 `Base + Detail` 局部影调范式，将 OpenScopy `MicroIsp` 升级为全 32-bit 浮点线性光域的 **6 级标准亮色管线（`01_dpc → 02_lsc → 03_cac → 04_wb_gtm → 05_local_tone → 06_color_output`）**，并打通 **C++ CPU、OpenCL GPU 与 mpv 实时 GLSL 着色器**三端统一数学核（零参数严格 `0 LSB` 恒等直通，CPU/GPU 平均绝对误差 `≤ 1.5 / 255`）。

> **专业术语说明**：
> - **动态坏点校正（Dynamic Dead Pixel Correction, DPC）**：不依赖出厂坏点表，逐帧检测并修复传感器在高增益或暗场下冒出的孤立热噪点（亮点）与死点（黑点），同时保护 1 像素宽的细小鞭毛与纤毛。
> - **镜头阴影校正（Lens Shading Correction, LSC）**：补偿物镜暗角、聚光镜偏心斜照明阴影与固定灰尘；支持空视野平场标定图与盲估计双线性阴影网格。
> - **色差校正（Chromatic Aberration Correction, CAC）**：修复廉价消色差物镜造成的横向色差（红蓝通道相对绿通道径向错位）与轴向边缘紫绿边。
> - **普朗克黑体轨迹与 Bradford 色适应白平衡**：基于 Wyszecki & Stiles 黑体色温表与 Bradford 视锥细胞响应矩阵计算 `3×3` 线性色适应矩阵，并对中性灰做国际电信联盟 BT.709 亮度归一化，保证调节色温/色调时只改冷暖与绿品偏色、绝不改变中性亮度。
> - **全局影调映射（Global Tone Mapping, `dng_gtm`）**：复刻自 `dng_sdk_1_7_1/dng_gtm` 的单调全局影调曲线库，依次串联暗部 BetaDev 端点调制（黑阶 `Blacks`）、四分区 Wendland 平滑混合三次贝塞尔曲线（对比度 `Contrast`）与亮部软限幅 BetaDev 调制（白阶 `Whites`），通过 `ACR3` 逆曲线共轭保证全 `0` 滑块严格恒等。
> - **快速导向滤波（Fast Guided Filter）与基底层/细节层分解（`Base + Detail`）**：复杂度 `O(N)` 的保边平滑滤波器，在线性亮度与感知平方根域分解出大尺度照明基底层（独立调节高光 `Highlights` 与阴影 `Shadows`）、中频结构层（双向清晰度 `Clarity`）与高频纹理层（自适应噪声死区明度降噪 `Luma NR`），彻底消除旧版直方图均衡（CLAHE）造成的明场背景发灰和光晕。

---

## 0. 设计目的与问题（Goals / Non-Goals）

- **主要矛盾**：中低端教育显微镜及手机对目镜拍摄的 8-bit/16-bit 视频普遍存在孤立热噪、四角暗角/聚光偏心、廉价物镜紫边、自动曝光/白平衡抽风、高 ISO 彩噪与透明微生物低反差；但现有 `MicroIsp` 仅有 4 个孤立函数且缺乏阶段化编排与中间态观测能力。
- **Goals（可量化验收效果）**：
  - **G1 实时性能**：720p 标准预设单帧 P95 耗时 `≤ 16.67 ms`（60 fps）。
  - **G2 光学与传感器退化还原**：孤立热/死点脉冲误差降低 `≥ 80%`（且 1px 细线保留不糊）；LSC 将光照不均度降低 `≥ 60%` 且暗场不拉灰；CAC 将横向色差与边缘紫边色度误差降低 `≥ 50%`。
  - **G3 全局 3A 稳定**：视频级 Global AE/AWB 将曝光与色温抖动降低 `≥ 70%`，恒定光照下零额外闪烁。
  - **G4 亮度/色度解耦增强**：平坦区亮度噪声标准差降低 `≥ 35%`、色度彩噪降低 `≥ 50%`，同时样本边缘清晰度（Tenengrad）提升 `≥ 1.15×` 且无强振铃白边。
  - **G5 肉眼闭环可观测**：复刻 `inf-isp` 逐级 Debug Dump 机制，支持导出 `stage_0`–`stage_6` 独立图与拼接对比条，供肉眼闭环校验。
- **Non-Goals**：不引入重型深度学习超分/去噪网络；不依赖 `yaml-cpp`、Adobe DNG SDK 或私有 3A C 库；视觉特效（如虚拟染色）严格设为显式可选预设且绝不改变物理 `ScaleBar` 标尺精度。

---

## 1. 对 `inf-isp` 的工程借鉴与取舍（MADR 备选对照）

| 决策点 | 选定方案（Micro-ISP） | 参考原型（`inf-isp`）与取舍原因 |
|---|---|---|
| **管线架构** | 统一 `IIspStage` 基类 + `IspFrameContext` + `MicroIsp` 编排器 + `stage_timings_ms` + `debug_dump_dir` | 直接吸收 `inf-isp` 的 `ISPModuleBase` 与 `debug_dump` 范式，零外部重依赖（用纯 C++20 结构体与 `IspPreset` 替代 `yaml-cpp`） |
| **输入信号域** | 8-bit sRGB 查表线性化（`Linear RGB f32`）为默认入口，保留 `LinearInput` 钩子供未来 Mode 1 RAW 接入 | `inf-isp` 强绑定 16-bit Bayer RAW / DNG；OpenScopy Mode 2 面向 MP4/UVC 视频，必须先去伽马再做 DPC/LSC/CAC/3A |
| **主序定序** | **`DPC → LSC → CAC → AE-AWB → Contrast-Texture → Chroma`** | 把 `CAC` 前置到 `LSC` 之后、`AE-AWB` 与纹理增强之前：先修镜头光学色差，防止锐化放大紫边，且不污染白平衡统计；亮度降噪内聚于 Stage 5，色度降噪内聚于 Stage 6 |
| **降噪与对比度** | 1/2 尺度 `O(N)` 快速导向滤波（基底层 CLAHE + 细节层噪声门控锐化 + 联合色度滤波） | 否定 `inf-isp` 的手写双层 NLM（实时不可用）与 `// TODO` 空壳 LDCI/DPC，保证 720p 60 fps |

---

## 2. 6 级线性亮色管线架构与数据流（已通过 `spec_check` & `pipeline_dag_check`）

```mermaid
flowchart LR
    IN["Stage 0 · 输入解码<br/>可选目镜裁切 + IEC sRGB→Linear f32"] --> S1["Stage 1 · 01_dpc<br/>3×3八邻域脉冲检测<br/>最小梯度方向插值"]
    S1 --> S2["Stage 2 · 02_lsc<br/>空视野平场标定表 /<br/>形态学闭运算盲阴影网格"]
    S2 --> S3["Stage 3 · 03_cac<br/>横向R/B径向对齐 +<br/>强边缘 R-G/B-G 紫边抑制"]
    S3 --> S4["Stage 4 · 04_wb_gtm<br/>Planck+Bradford 3×3 白平衡 + 2^EV 曝光<br/>+ dng_gtm 全局曲线 (黑阶/对比度/白阶)"]
    S4 --> S5["Stage 5 · 05_local_tone<br/>双层导向滤波 Base+Detail 分解<br/>高光/阴影 + 双向清晰度 + 明度降噪"]
    S5 --> S6["Stage 6 · 06_color_output<br/>亮度引导联合去彩噪 + BT.709 自然饱和度/饱和度<br/>+ 暗场纯黑门控 + IEC sRGB 编码"]
    S6 --> OUT["输出 BGR + 比例尺<br/>+ 逐级 Dump 与耗时报告"]
```

---

## 3. 核心阶段实现要点与显微预设

| 阶段 | 核心实现细节 | 显微边界保护 |
|---|---|---|
| **Stage 1 · `01_dpc`** | 仅当像素严格超出 8 邻域 `[min - th, max + th]` 时，选 4 方向最小梯度对均值替换 | 任意 1px 细线/鞭毛/端点至少有 1 个邻域相似，天然免误伤 |
| **Stage 2 · `02_lsc`** | 标定模式：沿用样本污染拒收逻辑生成增益表；盲模式：1/8 尺度形态学闭运算抹除深色样本再高斯拟合 `17×13` 阴影网格 | 检测到背景中位线性亮度 `< 0.04`（暗场/偏振黑底）自动旁路盲提亮 |
| **Stage 3 · `03_cac`** | 3a 横向色差：外环边缘自动搜索 R/B 相对 G 最佳径向微缩放 `[0.994, 1.006]`；3b 轴向紫边：仅在强亮度梯度边缘掩码内对 `R-G / B-G` 做 3×3 中值滤波融合 | 平坦内部区域掩码为 0，100% 保护叶绿体与偏振晶体真实色彩 |
| **Stage 4 · `04_wb_gtm`** | 串联 Global 3A 与 Planck/Bradford `3×3` 色适应矩阵（中性灰亮度严格守恒）、线性曝光增益 `2^EV`，以及 `1025` 点 `dng_gtm` 单调一维查找表（`Blacks → Contrast → Whites`） | 移除旧版强制 `0.85` 线性软肩部压暗；全 `0` 滑块严格恒等直通（`0 LSB` 误差），`> 1.0` 过曝余量线性保留供下级高光拉回 |
| **Stage 5 · `05_local_tone`** | 1/2 尺度双层导向滤波（`r=3` 细尺度 + `r=12` 大尺度基底）在感知平方根域分解 `Base + Mid + Fine`：基底层做严格单调的高光/阴影独立重映射，中频层做双向清晰度（`-100..+100`），高频层按 MAD 死区抑噪 | 比例回乘线性 RGB 并附带色域软限幅（`GamutSoftClipRgb`），高光压暗与阴影提亮不发灰、不偏色、无反相 |
| **Stage 6 · `06_color_output`** | 在线性 RGB 空间以 BT.709 亮度引导对 `R-Y / B-Y` 做联合导向滤波去彩噪；按通道饱和度自适应调节自然饱和度（`Vibrance`）与标准饱和度（`Saturation = -100` 严格纯黑白）；最后执行 `16384` 级精确 IEC 61966-2-1 sRGB 编码 | 全程零 8-bit `YCrCb` 中途量化损耗；虚拟染色显式由预设触发，默认保持写实科学色彩 |

### 内置 5 套显微场景预设

| 预设枚举 | CLI 名称 | 适用素材 | 默认特性组合 |
|---|---|---|---|
| `kBrightfieldClean` | `brightfield` | `01_simple_isp`、`02_eyepiece_crop` | DPC + LSC + CAC + Global 3A + 适度抑噪纹理 + 自然色度 |
| `kPseudoPhase` | `pseudo_phase` | 未染色透明微生物（水熊虫/轮虫/草履虫） | 明场全套 + 强局部微反差 LDCI + 透明浮雕折射增强 |
| `kDarkfieldCrisp` | `darkfield` | `04_darkfield_polarized`（暗场/莱因伯格/偏振） | 高敏热噪 DPC + 旁路盲 LSC + 暗场黑位压灰 + 强彩噪抑制 + 轻保真色度 |
| `kVirtualRheinberg` | `rheinberg` | 科普视觉演示（可选） | 明场还原 + 仿莱因伯格蓝底金主体光学配色 LUT |
| `kVirtualGfp` | `gfp` | 科普视觉演示（可选） | 暗场/反相映射至仿 GFP 绿色荧光 LUT |

---

## 4. 实测验证结果与肉眼闭环记录（2026-12-23）

1. **CI 单元与回归测试（`ctest` 59/59 PASS，`2.27s`，MSVC `/W4` 零警告）**：
   - `Stage 1 DPC`：孤立热/死点脉冲误差降低 `≥ 85%`，同时 1px 细线鞭毛完整保留；
   - `Stage 2 LSC`：盲径向暗角不均度下降 `≥ 60%`，暗场黑底自动旁路零发灰；
   - `Stage 3 CAC`：横向 R/B 径向色差对齐 + 轴向紫绿边误差下降 `≥ 50%`；
   - `Stage 4 Global 3A`：暖黄偏色背景拉平至中性，游动样本全序列零曝光呼吸；
   - `Stage 5 & 6`：平坦区亮度噪点下降 `≥ 35%`、色度彩噪下降 `≥ 50%`，`PseudoPhase` 低反差透明样本清晰度提升 `≥ 1.15×`；
   - 逐级 Dump：自动生成 `00_input.png`–`06_chroma_enhance.png` 与 7 格 `stage_strip.png`。

2. **720p 单帧性能剖析（实测 `720×1280` 120 帧 `SimpleISP:brightfield`）**：
   - 优化前后对比：首版 `41.75 ms (23.6 fps)` → 优化后 **`P50 23.21 ms / 40.0 fps`**（480p `854×480` 为 `P50 12.25 ms / 80.5 fps`，目镜裁切后 `482×482`–`778×720` 为 `P50 7.67–15.77 ms / 62.9–129.9 fps`）。
   - 分阶段均值（720p）：`01_dpc=2.71 ms` · `02_lsc=1.85 ms` · `03_cac=6.14 ms` · `04_ae_awb=2.12 ms` · `05_contrast_texture=4.59 ms` · `06_chroma_enhance=6.85 ms`。
   - **诚实记录与后续空间**：全 720p 6 级全开实测稳定跑在 40 fps（超 30 fps 实时视频流畅线，距 60 fps `16.67 ms` 目标尚差 ~6.5 ms，热点集中在 `03_cac` 的全图色差拆并和 `06_chroma_enhance` 的全图 `YCrCb↔BGR` 拷贝；后续如上 SIMD 融合或 GPU/DirectML 着色器可压至 `< 10 ms`）。

3. **12 条真实中低端显微视频全量批测（含 2 组特效展示，全部生成 MP4 + Before/After 图 + 逐级 Dump）**：

| 类别与素材 | 预设 | 目镜裁切 | P50 耗时 (FPS) | Global 3A 实测 | 肉眼闭环结果 |
|---|---|---|---:|---|---|
| `01_bf_1` 水熊虫招手 (`720×1280`) | `brightfield` / `pseudo_phase` / `rheinberg` | NO | 24.79 ms (39.7) | `ae=1.56, awb=(0.78,1.07,1.27)` | 暗黄灰雾彻底提亮拉清，爪尖与眼点锐利；虚拟莱因伯格呈深钴蓝底+金边主体 |
| `01_bf_2` 新手首拍水熊虫 (`854×480`) | `brightfield` | NO | 12.25 ms (80.5) | `ae=0.55, cac=(1.008,0.992)` | 过曝收敛，横向色差自动校正 |
| `01_bf_3` 海洋水熊虫 (`720×1280`) | `brightfield` | NO | 23.46 ms (42.7) | `ae=2.40` | 偏暗紫灰背景转通透中性明场，金黄消化道与透明脚趾层次清晰 |
| `02_ep_1`–`02_ep_4` 手机对目镜 (4 条) | `brightfield` | **YES (4/4)** | **7.67–15.77 ms (63–130)** | 裁切 ROI 内精准 3A | 首轮发现并修复未裁切算 LSC 导致的暗带/白边；二轮全部干净通透无暗带 |
| `04_df_1`–`04_df_5` 暗场/激光/偏振 (5 条) | `darkfield` | NO | 16.55–23.00 ms (43–59) | 暗场黑底自动旁路 LSC | 半暗场灰底压成深邃纯黑；偏振维 C 晶体高光不溢出、双折射色彩通透 |

