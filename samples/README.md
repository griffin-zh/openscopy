# OpenScopy Built-In Procedural Demo Samples (`CC0-1.0 OR Apache-2.0`)

All `.mp4` files in `samples/` are **100% procedurally generated from mathematical optical models** via [`scripts/generate_demo_samples.py`](../scripts/generate_demo_samples.py) (zero scraped community footage, zero third-party copyright claims) and are dual-licensed under **CC0-1.0 OR Apache-2.0**.

| File | Scenario | Automated Triage Signature |
| --- | --- | --- |
| `01_eyepiece_live_demo.mp4` | Handheld smartphone-through-eyepiece clip with circular black border, warm halogen cast, radial vignetting, lateral chromatic aberration, and swimming translucent specimens | `eyepiece_detected: true`, `recon_mode: "stabilize"` |
| `02_pollen_focus_sweep_demo.mp4` | Optical Z-focus sweep across multi-depth pollen grains with realistic depth-dependent defocus PSF | `recon_mode: "focus_stack"` (`~7.3x` stacked sharpness gain) |
| `03_darkfield_crystal_demo.mp4` | DIY darkfield / crossed-polarizer crystal growth with low-light Bayer chroma noise on black ground | `is_darkfield: true`, `isp_preset: "darkfield"` |

---

# 内置程序化免版权演示样片（`CC0-1.0 OR Apache-2.0`）

本目录下的全部 `.mp4` 样片均由 [`scripts/generate_demo_samples.py`](../scripts/generate_demo_samples.py) 基于光学数学模型 100% 程序化合成（不含任何第三方社区实拍视频，无任何版权限制），采用 **CC0-1.0 或 Apache-2.0** 双许可授权，可供首页新手剧本一键开箱体验及自由分发。
