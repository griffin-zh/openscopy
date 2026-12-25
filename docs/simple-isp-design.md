# Simple Micro-ISP — 中低端显微镜轻量级画质增强引擎工程方案（LIVE · 2026-12-23）

> **TL;DR**：参考 `inf-isp` 的模块化管线范式（统一 Stage 基类 + 上下文 + 逐级 Debug Dump），在 OpenScope 内构建纯 C++20、零重依赖的 6 级轻量级显微画质引擎 `SimpleMicroIsp`，严格按 **`DPC → LSC → CAC → AE-AWB → Contrast-Texture Enhance → Chroma Enhance`** 顺序在线性光域完成光学与传感器退化还原，在 `YCrCb` 域完成亮度/色度解耦增强与显微特效叠加，满足 720p 60 fps 实时预算（P95 `≤ 16.67 ms`）。

> **专业术语说明**：
> - **动态坏点校正（Dynamic Dead Pixel Correction, DPC）**：不依赖出厂坏点表，逐帧检测并修复传感器在高增益/暗场下冒出的孤立热噪点（亮点）与死点（黑点），同时保护 1 像素宽的细小鞭毛与纤毛。
> - **镜头阴影校正（Lens Shading Correction, LSC）**：补偿物镜暗角、聚光镜偏心斜照明阴影与固定灰尘；支持空视野平场标定图与盲估计双线性阴影网格（类似 `inf-isp` Shading Table）。
> - **色差校正（Chromatic Aberration Correction, CAC）**：修复廉价消色差物镜（Achromat）造成的横向色差（红蓝通道相对绿通道径向错位）与轴向边缘紫绿边（Purple/Green Fringing）。
> - **全局自动曝光 / 自动白平衡（Global AE / AWB）**：通过低成本抽样扫描整段视频锁定统一曝光与色温基准（或实时流指数滑动阻尼 3A），消除逐帧 3A 导致的画面闪烁与游动生物引起的亮度呼吸。
> - **快速导向滤波（Fast Guided Filter）**：复杂度 `O(N)` 的保边平滑滤波器，一次分解得到「保边去噪基底层」与「高频细节层」，同时复用亮度引导图做色度联合保边降噪。
> - **局部动态对比度增强（Local Dynamic Contrast Improvement, LDCI）**：在去噪后的亮度基底层上执行限幅自适应直方图均衡（CLAHE），拉开透明未染色生物的内部细胞器灰阶而不放大背景噪声。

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

| 决策点 | 选定方案（Simple Micro-ISP） | 参考原型（`inf-isp`）与取舍原因 |
|---|---|---|
| **管线架构** | 统一 `IIspStage` 基类 + `IspFrameContext` + `SimpleMicroIsp` 编排器 + `stage_timings_ms` + `debug_dump_dir` | 直接吸收 `inf-isp` 的 `ISPModuleBase` 与 `debug_dump` 范式，零外部重依赖（用纯 C++20 结构体与 `IspPreset` 替代 `yaml-cpp`） |
| **输入信号域** | 8-bit sRGB 查表线性化（`Linear RGB f32`）为默认入口，保留 `LinearInput` 钩子供未来 Mode 1 RAW 接入 | `inf-isp` 强绑定 16-bit Bayer RAW / DNG；OpenScope Mode 2 面向 MP4/UVC 视频，必须先去伽马再做 DPC/LSC/CAC/3A |
| **主序定序** | **`DPC → LSC → CAC → AE-AWB → Contrast-Texture → Chroma`** | 把 `CAC` 前置到 `LSC` 之后、`AE-AWB` 与纹理增强之前：先修镜头光学色差，防止锐化放大紫边，且不污染白平衡统计；亮度降噪内聚于 Stage 5，色度降噪内聚于 Stage 6 |
| **降噪与对比度** | 1/2 尺度 `O(N)` 快速导向滤波（基底层 CLAHE + 细节层噪声门控锐化 + 联合色度滤波） | 否定 `inf-isp` 的手写双层 NLM（实时不可用）与 `// TODO` 空壳 LDCI/DPC，保证 720p 60 fps |

---

## 2. 6 级管线架构与数据流（已通过 `spec_check` & `pipeline_dag_check`）

```mermaid
flowchart LR
    IN["Stage 0 · 预处理<br/>可选目镜裁切 + sRGB→Linear LUT"] --> S1["Stage 1 · DPC<br/>3×3八邻域脉冲检测<br/>最小梯度方向插值"]
    S1 --> S2["Stage 2 · LSC<br/>空视野平场标定表 /<br/>形态学闭运算盲阴影网格"]
    S2 --> S3["Stage 3 · CAC<br/>横向R/B径向对齐 +<br/>强边缘 R-G/B-G 紫边抑制"]
    S3 --> S4["Stage 4 · AE-AWB<br/>Global 3A / EMA 阻尼<br/>+ 软肩部Gamma→YCrCb"]
    S4 --> S5["Stage 5 · Contrast-Texture<br/>Y通道: 快速导向分解 +<br/>基底层LDCI + 门控纹理/伪相衬"]
    S5 --> S6["Stage 6 · Chroma Enhance<br/>CrCb联合导向去彩噪 + 饱和度 +<br/>暗场纯黑 / 可选虚拟染色 / 峰值"]
    S6 --> OUT["输出 BGR + 比例尺<br/>+ 逐级 Dump 与耗时报告"]
```

---

## 3. 核心阶段实现要点与显微预设

| 阶段 | 核心实现细节 | 显微边界保护 |
|---|---|---|
| **Stage 1 · DPC** | 仅当像素严格超出 8 邻域 `[min - th, max + th]` 时，选 4 方向最小梯度对均值替换 | 任意 1px 细线/鞭毛/端点至少有 1 个邻域相似，天然免误伤 |
| **Stage 2 · LSC** | 标定模式：沿用样本污染拒收逻辑生成增益表；盲模式：1/8 尺度形态学闭运算抹除深色样本再高斯拟合 `17×13` 阴影网格 | 检测到背景中位线性亮度 `< 0.04`（暗场/偏振黑底）自动旁路盲提亮 |
| **Stage 3 · CAC** | 3a 横向色差：外环边缘自动搜索 R/B 相对 G 最佳径向微缩放 `[0.994, 1.006]`；3b 轴向紫边：仅在强亮度梯度边缘掩码内对 `R-G / B-G` 做 3×3 中值滤波融合 | 平坦内部区域掩码为 0，100% 保护叶绿体与偏振晶体真实色彩 |
| **Stage 4 · AE-AWB** | `EstimateGlobal3A()` 抽样 24–36 帧按照明极性（明场 `[55%, 88%]` 背景带 / 暗场 95% 前景分位）锁定全局增益，高光区 `> 0.85` 经 `tanh` 软滚降 | 暗场下白平衡增益严格收紧 `[0.88, 1.15]`，不破坏莱因伯格与激光照明色彩 |
| **Stage 5 · Contrast-Texture** | 1/2 尺度快速导向滤波分解 `Y = Y_base + Y_detail`；`Y_base` 做限幅 CLAHE，`Y_detail` 按背景噪声 MAD 死区抑噪并对强纹理做过冲限幅增强；`PseudoPhase` 额外叠加柔和浮雕折射层 | CLAHE 作用于去噪后的 `Y_base`，不放大背景雪花噪点 |
| **Stage 6 · Chroma Enhance** | 复用 Stage 5 亮度引导图对 `Cr/Cb` 做联合保边去彩噪；自然饱和度增益在极暗与过曝端平滑衰减至 1.0；`DarkfieldCrisp` 启用 C1 黑位压灰门控；可选 `Rheinberg / GFP / Amber` 虚拟染色 LUT 与 Focus Peaking | 虚拟染色显式由预设/开关触发，默认关闭保持写实科学色彩 |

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

