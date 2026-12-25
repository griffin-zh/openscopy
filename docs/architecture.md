# OpenScopy Studio — 总体工程架构设计（LIVE / Phase 0 已落地 · 2026-12-22）

> **TL;DR**：构建一套 **C++20 原生无头内核（`openscopy_core`）+ 稳定 C ABI + 跨端薄展示壳** 的开源教育显微镜工作台；**方式 2（离线视频/图像导入后处理）先行**快速吃下 `r/microscopy` 85% 存量用户，并通过统一 `IFrameSource` 接口预留**方式 1（实时硬件采集）**与未来手机/平板平滑复用，全程零 Python 运行时依赖。  
> **配套产品功能文档**：完整双方向边界、纯素材后处理功能规格（F1–F8）、交互工作流与验收标准见 [产品与功能设计文档 (`functional-design.md`)](functional-design.md)。

> **专业术语说明**：
> - **C ABI（C 语言应用程序二进制接口）**：以纯 C 函数与 POD 结构体对外暴露内核能力，隔离 C++ 编译器与跨语言调用细节，供未来 Flutter `dart:ffi`、Qt6 或移动端原生层直接接入。
> - **无头内核（Headless Core）**：完全不依赖任何图形窗口框架的核心计算库，支持命令行驱动与 CI 自动化回归测试。
> - **UVC（USB 视频类免驱协议）**：消费级 USB/带屏显微镜通用免驱协议。
> - **ISP（图像信号处理）**：平场去灰尘与暗角、白平衡、目镜黑圈裁剪、暗场降噪与对焦峰值高亮等像素处理链路。
> - **ONNX Runtime**：跨平台 C++ 机器学习推理引擎，用于在无 Python 环境下加载平行 ML 任务导出的模型包。

---

## 0. 设计目的、主要矛盾与边界（Goals / Non-Goals）

- **主要矛盾**：教育显微镜社区（`r/microscopy` 27,972 帖 / 142,936 评论实证）已进入**视频优先**时代（2026 年视频占 `40.3%`，活体分享占 `61.8%`；51.8% 为手机对目镜、33.2% 为微单/单反），但现有桌面工具要么被原厂硬件锁定且卡顿，要么停留在纯 Python 后期、不支持视频预处理，导致普通用户无法一键出片。
- **Goals（可验证效果）**：
  - **G1 实时吞吐**：`720p/1080p` 实时 ISP + 稳像处理单帧 `P95 ≤ 16.67 ms`（`≥ 60 fps` 吞吐）。
  - **G2 视频一键堆叠**：20 帧扫焦视频端到端焦点堆叠 `≤ 3.0 s`，倾斜样品清晰度增益 `≥ 3.0×`，抗手抖、呼吸缩放与主体微移。
  - **G3 一核多端**：桌面首发（Windows/macOS/Linux）与未来 iOS/iPadOS/Android 及自有硬件 SoC 共享同一套 C++20 核心引擎。
  - **G4 诚实计量与合规**：未标定时绝不输出虚假比例尺；标定后随稳像缩放误差 `≤ 1 px`；非商业 ML 权重与医疗疑病严格隔离。
- **Non-Goals**：
  - 不自建需要长期运营/审核的云端视频社区或账号体系（坚持 Local-First，作品全部外发）；
  - 不做积分/徽章/打卡游戏化机制；
  - 不做防篡改哈希凭证（社区实测提及率 `< 0.2%`）；
  - 不做临床医学诊断承诺，不做计量认证级精密测距承诺。

---

## 1. 商业价值与 Reddit 社区痛点/痒点对齐

| 驱动维度 | `r/microscopy` 实测依据（27,972 帖） | OpenScopy 核心模块 | 商业与生态价值转化 |
|---|---|---|---|
| **零门槛拉新（方式 2 先行）** | 51.8% 手机对目镜 + 33.2% 微单/单反；后处理帖子均赞全库最高（堆叠 42.0 / 调色 35.4 / 延时 32.3） | 扫焦视频一键焦点堆叠 + 圆形目镜自动裁剪 + 双轨平场去灰 + 活体稳像延时 | 零驱动/零硬件门槛占领桌面，放大装机量与社区口碑 |
| **信任与反虚标** | 4x–40x 干镜覆盖 88.0% 实拍；497 条评论打假 2000x/2500x 空放大 | 离线物镜标定预设 + 诚实物理微米比例尺（μm）+ 参数海报水印 | 配套高毛利**测微台尺 + 暗场/偏振光学套件**短期变现 |
| **留存与数据飞轮** | 新手首周吃灰；水样识别占识别求助 46.8%（视频占 49.8%）；现有公开数据集 `EMDS-6/7` 不可商用 | 开源家庭样本任务链（JSON/Markdown）+ 可选 ONNX 多帧初筛 + 用户自愿授权样本导出 | 合法沉淀**可商用的家庭显微样本数据集**，突破非商业许可瓶颈 |
| **硬件转化底座（方式 1 预留）** | 排障中油镜/齐焦（34.5%）+ 对焦（24.4%）占近六成；¥228–¥5,000 主流参照机均无 AF | 统一 `IFrameSource` 后续无缝接入 UVC/ToupTek/手机推流/电动 Z 轴 | 复用 Bambu Studio 路径：软件免费跨品牌，自有快速 AF 硬件作为长期主变现层 |

---

## 2. 技术栈关键选择（MADR 备选对照）

| 层级 | 选定方案 | 被否备选及可复核否决理由 |
|---|---|---|
| **核心计算内核** | **C++20 (`openscopy_core`) + C ABI** | ❌ **Python/Cython**：存在 GIL 并发瓶颈、百兆级打包臃肿、无法平滑移植移动端与嵌入式硬件；<br>❌ **纯 Rust**：消费级相机底层（MediaFoundation/AVFoundation/Camera2）、硬编解码与复杂 CV/光流仍大量依赖 C/C++，桥接成本高且不利于下沉至未来相机 SoC |
| **跨端 UI 壳（Phase 1）** | **推荐 Flutter（Dart 薄壳 + `dart:ffi` + Native GPU Texture 零拷贝）**；备选 Qt 6 | ❌ **Tauri / Electron**：WebView 渲染 60fps 高清纹理存在额外拷贝与延迟天花板；<br>❌ **Dear ImGui（作 C 端正式壳）**：极客风过重且无原生移动端适配（仅适合内部调试）；<br>⚠️ **Qt 6**：桌面体验极佳，但 iOS 静态链接限制下 LGPL-3.0 商用授权成本高 |
| **视频编解码** | Phase 0：OpenCV 4.12 + Windows Media Foundation（H.264 硬件加速）；Phase 1 扩展 FFmpeg C API / VideoToolbox / MediaCodec | 优先复用系统硬解/硬编，保持 CPU 占用低、包体精简 |
| **开源许可边界** | 主仓建议 **Apache-2.0**；任务包 **CC-BY-SA-4.0**；未来自有硬件私有插件走独立进程/C ABI 隔离 | 吸取 Bambu Studio AGPL 争议教训，开工前定死边界，避免事后收紧引发社区反弹 |

---

## 3. 分层系统架构与与平行 ML 任务的合规接口

```mermaid
flowchart LR
    subgraph M1["方式 1 · 实时硬件源 (预留扩展)"]
        H1["UVC / HDMI 采集卡 / ToupTek SDK"]
        H2["手机局域网扫码推流 / 电动 Z 轴"]
    end

    subgraph M2["方式 2 · 离线导入源 (Phase 0 已落地)"]
        F1["本地显微视频 (MP4/MOV)"]
        F2["单图 / 连拍序列 / 空视野平场参考"]
    end

    SRC["IFrameSource 统一帧源接口<br/>include/openscopy/frame_source.h"]

    subgraph CORE["openscopy_core (C++20 跨端无头引擎)"]
        ISP["MicroIsp<br/>双轨平场 · LUT白平衡 · 目镜裁黑圈 · 对焦峰值"]
        FS["FocusStacker v3<br/>预筛 · 光度归一化 · 4-DOF配准 · 光流去重影 · PMax/DMap"]
        STAB["LiveStabilizer<br/>相位相关估移 · 单次等比 warpAffine"]
        CAL["ScaleBar<br/>物理标定 · 缩放误差<=1px · 未标定禁止虚构"]
        ML["ML Plugin Host (Phase 1 · ONNX Runtime C++)<br/>对齐 ml/schema_v1.json 10大类 + 弃权 + 医疗免责拦截"]
    end

    CAPI["稳定 C ABI (openscopy_c_api.h)"]
    CLI["openscopy_cli 无头验证与批处理工具"]
    UI["Phase 1 跨端 UI 壳 (Desktop -> Tablet/Mobile)"]

    M1 -.-> SRC
    M2 --> SRC
    SRC --> ISP
    SRC --> FS
    ISP --> STAB
    STAB --> CAL
    FS --> CAL
    ISP -.-> ML
    CAL --> CAPI
    ML -.-> CAPI
    CAPI --> CLI
    CAPI -.-> UI
```

### 3.1 代码目录落点
- 核心头文件：[include/openscopy/](file:///D:/work/dev/macroscopy/openscopy/include/openscopy/openscopy_c_api.h)（`frame_source.h`、`micro_isp.h`、`focus_stacker.h`、`live_stabilizer.h`、`scale_bar.h`、`openscopy_c_api.h`）
- 核心实现：`src/*.cpp`
- 无头 CLI 与测试：`cli/main.cpp`、`tests/test_core.cpp`
- 分类实拍测试集：[data/manifest.json](file:///D:/work/dev/macroscopy/openscopy/data/manifest.json)（6 功能分类 / 27 条真实 `r/microscopy` 视频）

### 3.2 与平行 ML 任务的合规隔离红线
- 平行仓库 `ml/` 当前使用 `EMDS-6/7`、`SinfNet`、`Kaggle` 数据集，均标记 `commercial_ok: false`（Non-Commercial）；
- 因此 **OpenScopy 主仓与未来商业硬件严禁内置非商业权重**；推理层以 ONNX 插件槽加载带 `model_manifest.json`（含 `license` 与 `commercial_ok` 字段）的独立可选模型包，且对人体体液/寄生虫样本强制触发非医疗诊断免责与棉纤维/气泡伪影对照图鉴。

---

## 4. 可验证性预埋、风险与止损门（Kill-Trigger）

### 4.1 设计态可验证性预埋（不靠人眼看）
- **逻辑成立**：`openscopy_tests` 覆盖全部规格不变量（平场污染拒绝、照明不均匀度下降 `≥60%`、倾斜样本堆叠 `≥3×`、大幅抖动/呼吸缩放/曝光闪烁、局部微移与活体运动锁定、未标定屏蔽假比例尺、稳像缩放标尺误差 `≤1px`、C ABI 一致性）。
- **效果与性能成立**：`openscopy_cli` 提供 `inspect / stack / enhance / bench` 与 `--dump-dir`（输出接触表、光流运动掩码、深度高度图、左右对比图），在 `openscopy/data/` 真实视频集上以数值与视觉双校验。

### 4.2 优先级风险与止损触发器（正负同段）
- **P0 · 纯软件 C++ 跨端维护投入**：放弃 Python 换来了 `85–500 fps` 吞吐与跨端复用，但双栈（C++ + Flutter）构建配置更重。**止损门**：连续 2 个月挤占核心主业时间 `> 30%` 立即冻结。
- **P1 · 真实视频工况多样性远超静态照片**：通过 `openscopy/data/` 6 类 27 条真实视频持续暴露边界坑（如尾段切镜、主体微移），所有已发现坑必须补成 `test_core.cpp` 永久回归用例。
- **P2 · 商业化转化验证**：开源免费缺乏自然叫停机制；发布 90 天内若未出现外部设备兼容/任务包 PR 或用户主动使用反馈，重新评估投入重心。
