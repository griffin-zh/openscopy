# OpenScopy Core (Phase 0 · C++20 High-Performance Microscopy Video & Image Engine)

Pure native C++20 headless engine (`openscopy_core`) + C ABI (`include/openscopy/openscopy_c_api.h`) + CLI (`openscopy_cli`) for offline microscopy video/image post-processing (Mode 2), designed with a unified `IFrameSource` boundary so live hardware capture (Mode 1) and cross-platform UI shells (Flutter / Qt6) plug in with zero core rewrites.

## Architecture & Algorithm Docs

- [Product & Functional Design (`docs/functional-design.md`)](docs/functional-design.md)
- [System Architecture (`docs/architecture.md`)](docs/architecture.md)
- [Video Focus Stacking v3 Algorithm Design (`docs/focus-stacking-v3-design.md`)](docs/focus-stacking-v3-design.md)
- [Microscopy Time-Lapse Algorithm Design (`docs/timelapse-design.md`)](docs/timelapse-design.md)
- [Simple Micro-ISP Lightweight Image Pipeline Design (`docs/simple-isp-design.md`)](docs/simple-isp-design.md)
- [Curated Real Test Dataset (`data/manifest.json`)](data/manifest.json)

## Build & Test (Windows MSVC + vcpkg Installed)

```powershell
cmd /c "call D:\tools\VS_2022\Community\VC\Auxiliary\Build\vcvars64.bat && cd /d D:\work\dev\macroscopy\openscopy && cmake --preset windows-installed-release && cmake --build --preset windows-installed-release && ctest --preset windows-installed-release --verbose"
```

## CLI Quickstart

```powershell
# Inspect video metadata, eyepiece circle detection, and sharpness curve
.\build-installed\openscopy_cli.exe inspect --input <video.mp4>

# Video-to-focus-stack (auto keyframe selection + alignment + Laplacian pyramid fusion + motion fallback)
.\build-installed\openscopy_cli.exe stack --input <sweep.mp4> --out stacked.png --compare cmp.png --um-per-px 0.5 --objective 40x

# Live organism video enhancement (auto eyepiece crop + flat-field + AWB + phase-correlation stabilize + scale bar)
.\build-installed\openscopy_cli.exe enhance --input <live.mp4> --out enhanced.mp4 --preview cmp.png --blind-flat --auto-crop --awb --stabilize --um-per-px 0.5 --objective 40x

# Benchmark realtime ISP + peaking + stabilizer throughput (target <= 16.67 ms/frame for 60fps)
.\build-installed\openscopy_cli.exe bench --input <live.mp4> --frames 120 --blind-flat --peaking --stabilize
```
