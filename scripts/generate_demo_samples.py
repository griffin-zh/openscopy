#!/usr/bin/env python3
# Copyright 2026 griffin-zh
# Licensed under the Apache License, Version 2.0.
# Procedurally generates lightweight copyright-free (CC0 / Apache-2.0) microscopy demo clips.

from pathlib import Path
import cv2
import numpy as np


def _open_h264_writer(out_path: Path, fps: float, size: tuple[int, int]) -> cv2.VideoWriter:
    out_path.parent.mkdir(parents=True, exist_ok=True)
    candidates = [
        (cv2.CAP_MSMF, "H264"),
        (cv2.CAP_MSMF, "avc1"),
        (cv2.CAP_ANY, "avc1"),
        (cv2.CAP_ANY, "mp4v"),
    ]
    for api_pref, fourcc_tag in candidates:
        writer = cv2.VideoWriter(
            str(out_path),
            api_pref,
            cv2.VideoWriter_fourcc(*fourcc_tag),
            fps,
            size,
        )
        if writer.isOpened():
            return writer
    raise RuntimeError(f"Failed to open VideoWriter for {out_path}")


def generate_eyepiece_live_demo(out_path: Path) -> None:
    w, h, fps, n_frames = 560, 420, 24.0, 42
    rng = np.random.default_rng(202601)
    yy, xx = np.mgrid[0:h, 0:w].astype(np.float32)
    cx0, cy0, radius = w * 0.5, h * 0.5, 170.0

    organisms = [
        {"x": 210.0, "y": 170.0, "vx": 1.85, "vy": 1.05, "rx": 30.0, "ry": 16.0, "ang": 22.0},
        {"x": 340.0, "y": 240.0, "vx": -1.65, "vy": -0.90, "rx": 25.0, "ry": 14.0, "ang": -35.0},
        {"x": 270.0, "y": 270.0, "vx": 1.05, "vy": -1.45, "rx": 20.0, "ry": 12.0, "ang": 58.0},
        {"x": 255.0, "y": 145.0, "vx": -1.20, "vy": 1.25, "rx": 17.0, "ry": 11.0, "ang": 12.0},
    ]

    base_tex = cv2.GaussianBlur(
        rng.normal(0.0, 2.0, size=(h, w, 3)).astype(np.float32), (3, 3), 0.8
    )
    writer = _open_h264_writer(out_path, fps, (w, h))
    try:
        for fi in range(n_frames):
            jx = float(4.2 * np.sin(fi * 0.85) + rng.normal(0.0, 1.2))
            jy = float(3.6 * np.cos(fi * 1.05) + rng.normal(0.0, 1.2))

            # Warm halogen brightfield background with radial vignetting inside eyepiece circle.
            canvas = np.full((h, w, 3), (154, 198, 224), dtype=np.float32) + np.roll(base_tex, fi * 2, axis=1)

            specimen_layer = np.zeros((h, w, 3), dtype=np.uint8)
            for idx, org in enumerate(organisms):
                ox = int(round(org["x"] + fi * org["vx"] + jx))
                oy = int(round(org["y"] + fi * org["vy"] + jy))
                ang = org["ang"] + fi * (1.8 if idx % 2 == 0 else -1.5)
                rx, ry = int(org["rx"]), int(org["ry"])

                cv2.ellipse(specimen_layer, (ox, oy), (rx, ry), ang, 0, 360, (54, 48, 42), 2, cv2.LINE_AA)
                cv2.ellipse(specimen_layer, (ox, oy), (max(4, rx - 4), max(3, ry - 3)), ang, 0, 360, (24, 28, 30), -1, cv2.LINE_AA)
                for k in (-1, 0, 1):
                    nx = int(ox + k * rx * 0.34 * np.cos(np.deg2rad(ang)))
                    ny = int(oy + k * rx * 0.34 * np.sin(np.deg2rad(ang)))
                    cv2.circle(specimen_layer, (nx, ny), max(3, ry // 4), (62, 58, 48), -1, cv2.LINE_AA)
                    cv2.circle(specimen_layer, (nx, ny), max(2, ry // 5), (85, 76, 60), 1, cv2.LINE_AA)

            canvas -= specimen_layer.astype(np.float32)

            # Simulate lateral chromatic aberration before cropping.
            b_ch = np.roll(canvas[:, :, 0], -2, axis=1)
            g_ch = canvas[:, :, 1]
            r_ch = np.roll(canvas[:, :, 2], 2, axis=1)
            aberrated = np.stack([b_ch, g_ch, r_ch], axis=-1)

            dist2 = ((xx - (cx0 + jx * 0.45)) ** 2 + (yy - (cy0 + jy * 0.45)) ** 2) / (radius ** 2)
            vig = np.clip(1.0 - 0.42 * dist2, 0.35, 1.0)[..., None]
            edge_mask = np.clip((1.03 - np.sqrt(dist2)) * 22.0, 0.0, 1.0)[..., None]
            frame = np.clip(aberrated * vig * edge_mask, 0.0, 255.0).astype(np.uint8)
            writer.write(frame)
    finally:
        writer.release()


def _draw_pollen_grain(size: int, seed: int, tint_bgr: tuple[int, int, int]) -> tuple[np.ndarray, np.ndarray]:
    rng = np.random.default_rng(seed)
    layer = np.zeros((size, size, 3), dtype=np.float32)
    alpha = np.zeros((size, size), dtype=np.float32)
    c = size // 2
    r_core = int(size * 0.27)

    cv2.circle(alpha, (c, c), r_core + 3, 0.92, -1, cv2.LINE_AA)
    cv2.circle(layer, (c, c), r_core + 3, tint_bgr, -1, cv2.LINE_AA)
    cv2.circle(layer, (c, c), r_core, (tint_bgr[0] * 0.72, tint_bgr[1] * 0.78, tint_bgr[2] * 0.84), 2, cv2.LINE_AA)

    # Crisp exine spikes and micro-reticulation pores so in-focus planes have high Laplacian energy.
    n_spikes = 28
    for i in range(n_spikes):
        theta = (2.0 * np.pi * i) / n_spikes
        p0 = (int(round(c + (r_core - 1) * np.cos(theta))), int(round(c + (r_core - 1) * np.sin(theta))))
        p1 = (int(round(c + (r_core + 11) * np.cos(theta))), int(round(c + (r_core + 11) * np.sin(theta))))
        cv2.line(alpha, p0, p1, 0.95, 2, cv2.LINE_AA)
        cv2.line(layer, p0, p1, (38, 62, 98), 2, cv2.LINE_AA)

    for _ in range(55):
        rr = rng.uniform(0.0, r_core * 0.82)
        th = rng.uniform(0.0, 2.0 * np.pi)
        px, py = int(round(c + rr * np.cos(th))), int(round(c + rr * np.sin(th)))
        cv2.circle(layer, (px, py), 2, (42, 74, 118), 1, cv2.LINE_AA)
        cv2.circle(layer, (px, py), 1, (155, 195, 228), -1, cv2.LINE_AA)

    return layer, np.clip(alpha, 0.0, 1.0)


def generate_pollen_focus_sweep_demo(out_path: Path) -> None:
    w, h, fps, n_frames = 560, 420, 24.0, 28
    specs = [
        (118, 105, 112, 0.14, (72, 122, 176), 11),
        (280, 100, 104, 0.30, (66, 132, 184), 22),
        (438, 114, 110, 0.48, (78, 118, 168), 33),
        (170, 224, 124, 0.62, (64, 112, 172), 44),
        (376, 218, 120, 0.78, (70, 126, 182), 55),
        (122, 328, 106, 0.88, (74, 120, 170), 66),
        (294, 324, 114, 0.40, (62, 128, 178), 77),
        (442, 320, 104, 0.22, (76, 116, 166), 88),
    ]
    objects = []
    for cx, cy, sz, z0, col, seed in specs:
        spr, alp = _draw_pollen_grain(sz, seed, col)
        objects.append((cx, cy, sz, z0, spr, alp))

    yy, xx = np.mgrid[0:h, 0:w].astype(np.float32)
    bg_vig = 1.0 - 0.16 * (((xx - w * 0.5) / (w * 0.6)) ** 2 + ((yy - h * 0.5) / (h * 0.6)) ** 2)
    base_bg = np.stack([204.0 * bg_vig, 218.0 * bg_vig, 226.0 * bg_vig], axis=-1)

    writer = _open_h264_writer(out_path, fps, (w, h))
    try:
        for fi in range(n_frames):
            z_plane = fi / max(1, n_frames - 1)
            canvas = base_bg.copy()
            for cx, cy, sz, z0, spr, alp in objects:
                dz = abs(z_plane - z0)
                sigma = 0.0 if dz < 0.035 else float(0.8 + 15.5 * dz)
                if sigma > 0.35:
                    k = int(2 * round(sigma * 2.2) + 1)
                    k = max(3, min(45, k | 1))
                    spr_b = cv2.GaussianBlur(spr, (k, k), sigma)
                    alp_b = cv2.GaussianBlur(alp, (k, k), sigma)
                else:
                    spr_b, alp_b = spr, alp

                x0, y0 = cx - sz // 2, cy - sz // 2
                x1, y1 = x0 + sz, y0 + sz
                cx0, cy0 = max(0, x0), max(0, y0)
                cx1, cy1 = min(w, x1), min(h, y1)
                sx0, sy0 = cx0 - x0, cy0 - y0
                sx1, sy1 = sx0 + (cx1 - cx0), sy0 + (cy1 - cy0)

                roi = canvas[cy0:cy1, cx0:cx1]
                a = alp_b[sy0:sy1, sx0:sx1][..., None]
                roi[:] = roi * (1.0 - a) + spr_b[sy0:sy1, sx0:sx1] * a

            writer.write(np.clip(canvas, 0.0, 255.0).astype(np.uint8))
    finally:
        writer.release()


def generate_darkfield_crystal_demo(out_path: Path) -> None:
    w, h, fps, n_frames = 560, 420, 24.0, 32
    rng = np.random.default_rng(202603)
    fans = [
        (148, 210, -0.45, 0.55, 180.0, 19),
        (408, 224, 2.35, 3.35, 170.0, 17),
        (284, 114, 0.95, 1.95, 145.0, 15),
    ]
    coarse_noise = rng.normal(0.0, 1.0, size=(h // 2, w // 2, 3)).astype(np.float32)

    writer = _open_h264_writer(out_path, fps, (w, h))
    try:
        for fi in range(n_frames):
            growth = 0.72 + 0.28 * (fi / max(1, n_frames - 1))
            phase = fi * 0.12

            # Spatially correlated Bayer chroma noise on darkfield black ground.
            shifted = np.roll(coarse_noise, (fi * 3, fi * 5), axis=(0, 1))
            up = cv2.resize(shifted, (w, h), interpolation=cv2.INTER_LINEAR)
            bg = np.empty((h, w, 3), dtype=np.float32)
            bg[:, :, 0] = 6.5 + up[:, :, 0] * 4.8
            bg[:, :, 1] = 4.2 + up[:, :, 1] * 2.2
            bg[:, :, 2] = 7.2 + up[:, :, 2] * 5.0
            canvas = np.clip(bg, 0.0, 36.0).astype(np.uint8)

            crystal = np.zeros((h, w, 3), dtype=np.uint8)
            for ox, oy, a0, a1, max_len, rays in fans:
                for ri in range(rays):
                    t = ri / max(1, rays - 1)
                    ang = a0 + t * (a1 - a0)
                    length = max_len * growth * (0.72 + 0.28 * np.sin(ri * 1.9 + 0.4))
                    ex = int(round(ox + length * np.cos(ang)))
                    ey = int(round(oy + length * np.sin(ang)))

                    # Birefringent retardation color along polarized crystal needles.
                    b = int(np.clip(145 + 105 * np.sin(t * 4.2 + phase), 40, 255))
                    g = int(np.clip(155 + 95 * np.sin(t * 4.2 + phase + 2.0), 45, 255))
                    r = int(np.clip(150 + 100 * np.sin(t * 4.2 + phase + 4.1), 45, 255))
                    cv2.line(crystal, (ox, oy), (ex, ey), (b, g, r), 2, cv2.LINE_AA)

                    if ri % 2 == 0:
                        mx = int(round(ox + length * 0.62 * np.cos(ang)))
                        my = int(round(oy + length * 0.62 * np.sin(ang)))
                        bx = int(round(mx + length * 0.24 * np.cos(ang + 0.34)))
                        by = int(round(my + length * 0.24 * np.sin(ang + 0.34)))
                        cv2.line(crystal, (mx, my), (bx, by), (min(255, b + 25), min(255, g + 20), r), 1, cv2.LINE_AA)

            glow = cv2.GaussianBlur(crystal, (9, 9), 2.4)
            merged = np.clip(canvas.astype(np.int16) + crystal.astype(np.int16) + (glow // 3), 0, 255).astype(np.uint8)
            writer.write(merged)
    finally:
        writer.release()


def main() -> None:
    repo_root = Path(__file__).resolve().parents[1]
    samples_dir = repo_root / "samples"
    samples_dir.mkdir(parents=True, exist_ok=True)

    c1 = samples_dir / "01_eyepiece_live_demo.mp4"
    c2 = samples_dir / "02_pollen_focus_sweep_demo.mp4"
    c3 = samples_dir / "03_darkfield_crystal_demo.mp4"

    generate_eyepiece_live_demo(c1)
    generate_pollen_focus_sweep_demo(c2)
    generate_darkfield_crystal_demo(c3)

    total_kb = sum(p.stat().st_size for p in (c1, c2, c3)) / 1024.0
    for p in (c1, c2, c3):
        print(f"Generated {p.name}: {p.stat().st_size / 1024.0:.1f} KB")
    print(f"Total procedural demo samples size: {total_kb:.1f} KB")
    if total_kb > 3072.0:
        raise RuntimeError(f"Demo samples exceeded 3 MB budget ({total_kb:.1f} KB)")


if __name__ == "__main__":
    main()
