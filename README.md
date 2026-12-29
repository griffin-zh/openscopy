# OpenScopy Studio

**Open-Source GPU-Accelerated Microscopy Video & Image Post-Processing Workstation**

[English](README.md) | [简体中文](README_ZH.md) | [License: Apache-2.0](LICENSE)

OpenScopy turns raw hobbyist, student, and teaching-lab microscopy captures—shaky smartphone-through-eyepiece clips, shallow depth-of-field fine-focus sweeps, noisy DIY darkfield footage, and multi-hour 8/16-bit TIFF sequences—into clean, stabilized, calibrated plates and videos in seconds, with **zero Python or ImageJ/Fiji macro scripting**.

---

## Visual Before & After

### 1. Video Z-Sweep Focus Stacking (Extended Depth of Field)
Roll fine focus smoothly across a thick 3D specimen (`blur -> sharp -> blur` in a 2–5 s video clip); OpenScopy automatically selects keyframes, aligns sub-pixel drift, and fuses all focal planes into a single high-resolution still:

![Video Focus Stacking Comparison](docs/assets/compare_focus_stack.png)

### 2. Smartphone Eyepiece Auto-Crop, Flat-Field & Phase-Correlation Stabilization
Record directly through any microscope eyepiece with a handheld phone—no adapter tuning or manual cropping needed:

![Smartphone Eyepiece Micro-ISP Comparison](docs/assets/compare_eyepiece_isp.png)

### 3. DIY Darkfield & Polarized Crystal Black-Floor Grading
Suppress low-light CMOS chroma noise on darkfield backgrounds while keeping birefringent crystal edges and glowing pond organisms vivid:

![Darkfield Black-Floor Micro-ISP Comparison](docs/assets/compare_darkfield.png)

---

## Key Capabilities

| Workflow | What OpenScopy Automates |
| --- | --- |
| **Guided Triage & 1-Click Playbooks** | Native C++20 `MediaAdvisor` probes eyepiece geometry, radial vignetting, color cast, Z-sweep sharpness gain, inter-frame jitter, and flicker in `< 150 ms` to recommend the right pipeline automatically. |
| **Video Z-Sweep Focus Stacking v3** | Sub-pixel registration + multi-scale Laplacian pyramid maximum (`PMax`) and regularized depth-map (`DMap`) fusion on OpenCL GPU, with motion guardrails against swimming organisms. |
| **6-Stage Camera-Raw Micro-ISP** | Linear-light defective pixel suppression, blind lens-shading / flat-field correction, lateral & axial chromatic aberration cleanup, global 3A white-balance lock, local detail contrast (`CLAHE` + noise-gated guided filter), and darkfield black-floor chroma denoise—plus `< 16 ms` real-time GLSL live video grading in the viewport. |
| **Dual-Video Sync & 1-Click Side-by-Side Export** | Compare original vs. enhanced video on a single shared timeline (Side-by-Side or interactive Split-Wipe), then export a labeled **Before vs. After PNG or H.264 MP4** in one click for sharing on `r/microscopy`, teaching slides, or lab notes. |
| **Deflickered Time-Lapse & 16-Bit TIFF Sequences** | Condense multi-minute crystallization clips or multi-hour numbered 8/16-bit TIFF/PNG folders with rolling illumination deflicker, stage-drift lock, and an interactive frame filmstrip. |
| **Honest 2-Point Micrometer Calibration** | Drag the canvas ruler across a stage micrometer once to save objective calibration profiles (`4x / 10x / 40x / 100x`). OpenScopy **never fabricates micrometer (`um`) scale bars** when uncalibrated. |
| **Bilingual Desktop UI (`EN / 中文`)** | Automatically matches English or Chinese OS locale on first launch, with an instant top-bar `EN / 中文` switch and built-in non-biological artifact reference cards (air bubbles vs. cells, cotton fibers vs. nematodes). |
| **Pluggable Local ONNX Specimen Tracking** | Optional C ABI / ONNX Runtime DirectML & CPU hook for user-supplied local detection/classification model packages (not bundled in the default `Apache-2.0` release; see [`models/README.md`](models/README.md)). |

---

## GPU Acceleration & Pipeline Throughput

OpenScopy loads OpenCL 1.2 dynamically at runtime (`OpenCL.dll` on Windows, `libOpenCL.so.1` on Linux) with **zero external GPU SDK build dependencies**, fusing all 6 Micro-ISP stages into persistent VRAM buffers inside a 4-stage bounded asynchronous video pipeline (`Hardware Decode -> Fused Stabilize + GPU Micro-ISP -> Async AI -> Hardware H.264 Encode`), and falls back cleanly to multi-core CPU (`OPENSCOPY_ISP_BACKEND=cpu`) on headless or virtual machines.

Measured on **NVIDIA GeForce RTX 5060 Ti + AMD Ryzen 7 7800X3D** (`720x1280` brightfield footage):

| Benchmark | CPU Serial Baseline | OpenCL GPU + 4-Stage Async Pipeline | Speedup |
| --- | ---: | ---: | ---: |
| **6-Stage `SimpleMicroIsp` (`720x1280` per frame)** | `26.83 ms` (P50) / `31.56 ms` (P95) | **`1.32 ms` (P50) / `1.43 ms` (P95)** | **20.3x – 22.1x** |
| **1,246-Frame Clip (`41.5 s`, Stabilize + Micro-ISP + H.264)** | `~49.0 s` | **`12.79 s`** (`~97 fps` end-to-end) | **~3.8x – 4.0x** |

All GPU kernels are continuously gated against the C++20 reference implementation (`MAE <= 1.5 / 255` across all presets and fusion modes).

---

## Quickstart (Windows x64 Installer or Portable)

### Option A: Guided Installer (Recommended)
1. Open [GitHub Releases](https://github.com/griffin-zh/openscopy/releases) and download **`OpenScopy-Studio-v<version>-win64-setup.exe`**.
2. Run the setup wizard (defaults to per-user installation with no administrator privileges required; you can also choose all-users installation).
   > **SmartScreen Note**: Open-source builds are not yet EV code-signed. After verifying the accompanying `.sha256` checksum, click **More info -> Run anyway** if Windows SmartScreen prompts.
3. Launch **OpenScopy Studio** from the Start Menu or Desktop shortcut.

### Option B: Portable Archive (No Installation)
1. Download **`OpenScopy-Studio-v<version>-win64-portable.zip`** from [GitHub Releases](https://github.com/griffin-zh/openscopy/releases) and extract anywhere.
2. Launch **`openscopy_studio.exe`** (all Visual C++ runtime DLLs are bundled app-locally).

### First Run
1. Click any built-in copyright-free starter playbook on the Home screen—or drag and drop your own `.mp4 / .mov / .avi / .png / .tif` file or multi-folder dataset directly onto the window.
2. Click **1-Click Render** in **Guided** mode (or fine-tune sliders in **Pro (Micro-ISP)** mode), then click **Export Compare MP4 / Export Side-by-Side PNG** to share.

> **Clean Directory Convention**: Temporary previews, shader caches, and calibration profiles are stored under `%LOCALAPPDATA%\OpenScopyStudio` (never cluttering the installation or extracted portable folder).

---

## Headless C++20 CLI (`openscopy_cli`)

Every algorithm in the desktop workstation is backed by the zero-UI native library (`openscopy_core` + C ABI `openscopy_c_api`) and scriptable via `openscopy_cli`:

```powershell
# 1. Automated clip triage & recommended pipeline plan (bilingual JSON)
.\openscopy_cli.exe advise --input samples/02_pollen_focus_sweep_demo.mp4

# 2. Full ordered pipeline: Z-sweep focus stacking + brightfield Micro-ISP
.\openscopy_cli.exe pipeline --input samples/02_pollen_focus_sweep_demo.mp4 --out out_stack --recon focus_stack --preset brightfield

# 3. Smartphone eyepiece auto-crop + stabilization + Micro-ISP + calibrated scale bar
.\openscopy_cli.exe pipeline --input samples/01_eyepiece_live_demo.mp4 --out out_live --auto-crop --recon stabilize --preset brightfield --um-per-px 0.65 --objective 40x

# 4. Export labeled Side-by-Side (Before vs. After) PNG or H.264 MP4
.\openscopy_cli.exe compare --before out_stack/before_preview.png --after out_stack/stacked_output.png --out compare_stack.png --left-label "Best Single Z-Frame" --right-label "OpenScopy Focus Stack"

# 5. Benchmark Micro-ISP frame latency ( reports active OpenCL GPU or CPU backend )
.\openscopy_cli.exe bench --input samples/01_eyepiece_live_demo.mp4 --frames 120 --simple-isp --preset brightfield
```

---

## Build from Source

### Prerequisites
- **Windows 10/11 x64**, Visual Studio 2022 (`Desktop development with C++`), CMake `>= 3.20`, Ninja
- **vcpkg** with OpenCV 4:
  ```powershell
  vcpkg install "opencv4[core,jpeg,png,tiff,msmf,thread]:x64-windows"
  ```
- **Flutter SDK** (`stable >= 3.24`) for the desktop workstation UI (`app/`)

### 1. Build & Test C++20 Core + C ABI
```powershell
# Core build without external ONNX Runtime SDK
cmake -S . -B build-installed `
  -DCMAKE_TOOLCHAIN_FILE="$env:VCPKG_ROOT/scripts/buildsystems/vcpkg.cmake" `
  -DOPENSCOPY_WITH_ORT=OFF -DCMAKE_BUILD_TYPE=Release
cmake --build build-installed --config Release
ctest --test-dir build-installed -C Release --output-on-failure
```
*(Optional: see [`.github/workflows/openscopy-ci.yml`](.github/workflows/openscopy-ci.yml) to enable `-DOPENSCOPY_WITH_ORT=ON -DOPENSCOPY_ORT_FLAVOR=directml` with NuGet `Microsoft.ML.OnnxRuntime.DirectML`.)*

### 2. Build & Package Flutter Desktop Workstation
```powershell
# Run static analysis and widget + native FFI tests
Push-Location app
flutter pub get
flutter analyze
flutter test test/workbench_widget_test.dart test/ffi_integration_test.dart
Pop-Location

# Build self-contained Windows x64 Release bundle, portable .zip, and Inno Setup installer .exe
pwsh -NoProfile -File app/tool/build_windows.ps1 -Config Release -BuildName 0.1.0 -BuildNumber 1
pwsh -NoProfile -File scripts/package_release_win64.ps1 -Version 0.1.0
pwsh -NoProfile -File scripts/package_installer_win64.ps1 -Version 0.1.0
# Optional: verify silent install, installed CLI smoke check, and silent uninstall
pwsh -NoProfile -File scripts/verify_installer_win64.ps1 -InstallerPath dist/OpenScopy-Studio-v0.1.0-win64-setup.exe
```

> **Automated GitHub Releases**: Pushing a semantic version tag (e.g. `git tag v0.1.0 && git push origin v0.1.0`) or manually triggering [`.github/workflows/openscopy-release.yml`](.github/workflows/openscopy-release.yml) automatically builds, tests, packages, verifies, and publishes both the installer `.exe` and portable `.zip` with SHA-256 checksums.

---

## Architecture & Algorithm Design Docs

- [Product & Functional Design](docs/functional-design.md)
- [System Architecture & C ABI Boundary](docs/architecture.md)
- [Simple Micro-ISP 6-Stage Pipeline Design](docs/simple-isp-design.md)
- [Video Focus Stacking v3 Design](docs/focus-stacking-v3-design.md)
- [Microscopy Time-Lapse Deflicker & Drift Design](docs/timelapse-design.md)
- [Optional Local ONNX Model Package Schema](models/README.md)
- [Built-In Procedural Demo Media (`CC0 / Apache-2.0`)](samples/README.md)

---

## License, Model Isolation & Non-Medical Disclaimer

- **Source Code & Portable Binaries**: Licensed under the **[Apache License 2.0](LICENSE)** (see [`NOTICE`](NOTICE) for third-party attributions).
- **Clean Distribution Hygiene**: The default portable release and repository contain **zero non-commercial/AGPL model weights** and **zero scraped community footage**. When loading third-party ONNX packages locally, `OPENSCOPY_COMMERCIAL_BUILD=1` strictly rejects manifests marked `commercial_ok: false`.
- **Educational & Hobbyist Scope Only**: OpenScopy is designed exclusively for microscopy imaging enhancement, education, and optical metrology. **It is NOT a medical device and must never be used for human clinical, blood, or parasitological diagnosis.**
