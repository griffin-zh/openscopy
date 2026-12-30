#!/usr/bin/env python3
"""Item-by-item effect and curve verification for OpenScopy Micro-ISP grading pipeline."""

import ctypes
import json
import os
from pathlib import Path
import subprocess
import tempfile

import cv2
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np


class OsIspParams(ctypes.Structure):
    _fields_ = [
        ("use_custom_params", ctypes.c_int32),
        ("preset", ctypes.c_int32),
        ("enable_dpc", ctypes.c_int32),
        ("lsc_strength", ctypes.c_float),
        ("cac_fringe_strength", ctypes.c_float),
        ("enable_ae", ctypes.c_int32),
        ("enable_awb", ctypes.c_int32),
        ("global_3a_lock", ctypes.c_int32),
        ("exposure_ev", ctypes.c_float),
        ("wb_temperature", ctypes.c_float),
        ("wb_tint", ctypes.c_float),
        ("contrast", ctypes.c_float),
        ("highlights", ctypes.c_float),
        ("shadows", ctypes.c_float),
        ("whites", ctypes.c_float),
        ("blacks", ctypes.c_float),
        ("clarity", ctypes.c_float),
        ("enable_pseudo_phase", ctypes.c_int32),
        ("luma_denoise_strength", ctypes.c_float),
        ("chroma_denoise_strength", ctypes.c_float),
        ("vibrance", ctypes.c_float),
        ("saturation", ctypes.c_float),
        ("enable_darkfield_black_floor", ctypes.c_int32),
        ("darkfield_black_floor", ctypes.c_float),
    ]


def neutral_params(**overrides) -> OsIspParams:
    p = OsIspParams()
    p.use_custom_params = 1
    p.preset = 0
    p.darkfield_black_floor = 0.04
    for k, v in overrides.items():
        setattr(p, k, v)
    return p


class NativeIspRunner:
    def __init__(self, dll_path: Path):
        if hasattr(os, "add_dll_directory"):
            os.add_dll_directory(str(dll_path.parent))
            vcpkg_bin = Path("D:/tools/vcpkg/installed/x64-windows/bin")
            if vcpkg_bin.exists():
                os.add_dll_directory(str(vcpkg_bin))
        self.lib = ctypes.CDLL(str(dll_path))
        self.fn = self.lib.os_preview_frame_isp_ex
        self.fn.argtypes = [
            ctypes.c_char_p,
            ctypes.c_double,
            ctypes.c_int32,
            ctypes.c_int32,
            ctypes.POINTER(OsIspParams),
            ctypes.c_double,
            ctypes.c_char_p,
            ctypes.c_char_p,
        ]
        self.fn.restype = ctypes.c_int32
        self._tmp = tempfile.TemporaryDirectory(prefix="openscopy_isp_verify_")
        self._tmp_dir = Path(self._tmp.name)
        self._seq = 0

    def process_bgr(self, bgr: np.ndarray, params: OsIspParams) -> np.ndarray:
        self._seq += 1
        in_p = self._tmp_dir / f"in_{self._seq}.png"
        b_p = self._tmp_dir / f"b_{self._seq}.png"
        a_p = self._tmp_dir / f"a_{self._seq}.png"
        cv2.imwrite(str(in_p), bgr)
        st = self.fn(
            str(in_p).encode("utf-8"),
            0.0,
            0,
            1,
            ctypes.byref(params),
            0.0,
            str(b_p).encode("utf-8"),
            str(a_p).encode("utf-8"),
        )
        if st != 0:
            raise RuntimeError(f"os_preview_frame_isp_ex failed with status {st}")
        out = cv2.imread(str(a_p), cv2.IMREAD_COLOR)
        for fp in (in_p, b_p, a_p):
            fp.unlink(missing_ok=True)
        return out


def extract_clean_frame(video_path: Path, norm_pos: float, max_w: int = 440) -> np.ndarray:
    cap = cv2.VideoCapture(str(video_path))
    total = max(1, int(cap.get(cv2.CAP_PROP_FRAME_COUNT)))
    idx = min(total - 1, max(0, int(round(norm_pos * (total - 1)))))
    cap.set(cv2.CAP_PROP_POS_FRAMES, idx)
    ok, frame = cap.read()
    cap.release()
    if not ok or frame is None:
        raise RuntimeError(f"Failed to decode frame from {video_path}")
    h, w = frame.shape[:2]
    if w > max_w:
        nh = int(round(h * (max_w / w)))
        frame = cv2.resize(frame, (max_w, nh), interpolation=cv2.INTER_AREA)
    return frame


def tenengrad_sharpness(bgr: np.ndarray) -> float:
    gray = cv2.cvtColor(bgr, cv2.COLOR_BGR2GRAY).astype(np.float32)
    gx = cv2.Sobel(gray, cv2.CV_32F, 1, 0, ksize=3)
    gy = cv2.Sobel(gray, cv2.CV_32F, 0, 1, ksize=3)
    return float(np.mean(gx * gx + gy * gy))


def bt709_luma_srgb(bgr: np.ndarray) -> np.ndarray:
    b = bgr[..., 0].astype(np.float64)
    g = bgr[..., 1].astype(np.float64)
    r = bgr[..., 2].astype(np.float64)
    return 0.0722 * b + 0.7152 * g + 0.2126 * r


def build_contact_sheet(
    runner: NativeIspRunner,
    frame_bgr: np.ndarray,
    rows_spec: list[tuple[str, str, list[float], str]],
    title: str,
    out_path: Path,
) -> dict:
    h, w = frame_bgr.shape[:2]
    pad = 8
    label_w = 185
    header_h = 54
    cell_hdr = 26
    n_cols = 5
    n_rows = len(rows_spec)

    canvas_w = label_w + n_cols * (w + pad) + pad
    canvas_h = header_h + n_rows * (h + cell_hdr + pad) + pad
    canvas = np.full((canvas_h, canvas_w, 3), (20, 24, 30), dtype=np.uint8)

    cv2.putText(
        canvas,
        title,
        (16, 35),
        cv2.FONT_HERSHEY_SIMPLEX,
        0.78,
        (235, 242, 250),
        2,
        cv2.LINE_AA,
    )

    metrics = {}
    for r_idx, (row_label, field, vals, fmt) in enumerate(rows_spec):
        y0 = header_h + r_idx * (h + cell_hdr + pad)
        cv2.putText(
            canvas,
            row_label,
            (14, y0 + cell_hdr + h // 2),
            cv2.FONT_HERSHEY_SIMPLEX,
            0.54,
            (130, 210, 255),
            1,
            cv2.LINE_AA,
        )
        row_lumas = []
        row_sharp = []
        row_sat = []
        for c_idx, val in enumerate(vals):
            x0 = label_w + c_idx * (w + pad)
            p = neutral_params(**{field: float(val)})
            out = runner.process_bgr(frame_bgr, p)

            luma_mean = float(np.mean(bt709_luma_srgb(out)))
            sh = tenengrad_sharpness(out)
            mx = np.max(out.astype(np.float32), axis=2)
            mn = np.min(out.astype(np.float32), axis=2)
            sat_m = float(np.mean((mx - mn) / np.maximum(mx, 1.0)))
            row_lumas.append(round(luma_mean, 2))
            row_sharp.append(round(sh, 2))
            row_sat.append(round(sat_m, 4))

            v_disp = val * 100.0 if field in ("wb_temperature", "wb_tint") else val
            tag = fmt.format(v_disp)
            hdr_col = (120, 235, 165) if abs(val) < 1e-6 else (210, 220, 232)
            cv2.putText(
                canvas,
                f"{tag}  (Y={luma_mean:.1f})",
                (x0 + 4, y0 + 18),
                cv2.FONT_HERSHEY_SIMPLEX,
                0.44,
                hdr_col,
                1,
                cv2.LINE_AA,
            )
            canvas[y0 + cell_hdr : y0 + cell_hdr + h, x0 : x0 + w] = out
            border_c = (85, 195, 125) if abs(val) < 1e-6 else (55, 65, 80)
            cv2.rectangle(
                canvas,
                (x0, y0 + cell_hdr),
                (x0 + w - 1, y0 + cell_hdr + h - 1),
                border_c,
                1,
            )

        metrics[field] = {
            "steps": vals,
            "mean_luma_srgb": row_lumas,
            "tenengrad_sharpness": row_sharp,
            "mean_hsv_sat": row_sat,
        }

    cv2.imwrite(str(out_path), canvas)
    return metrics


def plot_curves_and_color_responses(runner: NativeIspRunner, out_path: Path) -> dict:
    ramp = np.tile(np.arange(256, dtype=np.uint8)[None, :, None], (48, 1, 3))
    xs = np.arange(256)

    plt.style.use("dark_background")
    fig, axes = plt.subplots(3, 3, figsize=(15.5, 12.5), dpi=140)
    fig.suptitle(
        "OpenScopy Micro-ISP Linear Brightness & Color Pipeline — Measured Native Transfer Curves",
        fontsize=14,
        fontweight="bold",
        y=0.985,
    )

    palette = ["#38bdf8", "#818cf8", "#94a3b8", "#fbbf24", "#f87171"]
    curve_report = {}

    tone_specs = [
        ("Exposure (2^EV Linear)", "exposure_ev", [-1.5, -0.75, 0.0, 0.75, 1.5], "{:+.2f} EV"),
        ("Contrast (dng_gtm Zone Bezier)", "contrast", [-100, -50, 0, 50, 100], "{:+.0f}"),
        ("Whites (dng_gtm Soft BetaDev)", "whites", [-100, -50, 0, 50, 100], "{:+.0f}"),
        ("Blacks (dng_gtm Hard BetaDev)", "blacks", [-100, -50, 0, 50, 100], "{:+.0f}"),
        ("Highlights (dng_local_tone Base)", "highlights", [-100, -50, 0, 50, 100], "{:+.0f}"),
        ("Shadows (dng_local_tone Base)", "shadows", [-100, -50, 0, 50, 100], "{:+.0f}"),
    ]

    for idx, (title, field, steps, fmt) in enumerate(tone_specs):
        ax = axes[idx // 3, idx % 3]
        mono_all = True
        mid_vals = []
        for s_val, col in zip(steps, palette):
            out = runner.process_bgr(ramp, neutral_params(**{field: float(s_val)}))
            y_curve = out[24, :, 1].astype(np.float64)
            if np.any(np.diff(y_curve) < 0.0):
                mono_all = False
            mid_vals.append(float(y_curve[128]))
            lw = 1.4 if abs(s_val) < 1e-6 else 2.1
            ls = "--" if abs(s_val) < 1e-6 else "-"
            ax.plot(xs, y_curve, color=col, lw=lw, ls=ls, label=fmt.format(s_val))
        ax.set_title(title, fontsize=10.5, fontweight="bold")
        ax.set_xlim(0, 255)
        ax.set_ylim(0, 258)
        ax.set_xlabel("Input sRGB (0..255)", fontsize=8.5)
        ax.set_ylabel("Output sRGB (0..255)", fontsize=8.5)
        ax.grid(True, alpha=0.22)
        ax.legend(fontsize=7.8, loc="lower right")
        curve_report[field] = {
            "monotonic_across_all_steps": mono_all,
            "midgray_128_outputs": mid_vals,
        }

    # Panel 7 & 8: Planck + Bradford Temp and Tint on neutral mid-gray (128,128,128).
    gray_patch = np.full((48, 48, 3), 128, dtype=np.uint8)
    wb_steps = np.linspace(-1.0, 1.0, 17)
    for ax_idx, (title, field) in enumerate([
        ("WB Temperature (Planck + Bradford)", "wb_temperature"),
        ("WB Tint (Planck + Bradford)", "wb_tint"),
    ]):
        ax = axes[2, ax_idx]
        rs, gs, bs, ys = [], [], [], []
        for v in wb_steps:
            out = runner.process_bgr(gray_patch, neutral_params(**{field: float(v)}))
            b_m, g_m, r_m = [float(np.mean(out[..., c])) for c in range(3)]
            rs.append(r_m)
            gs.append(g_m)
            bs.append(b_m)
            ys.append(0.2126 * r_m + 0.7152 * g_m + 0.0722 * b_m)
        disp_x = wb_steps * 100.0
        ax.plot(disp_x, rs, color="#f87171", lw=2.1, label="R out")
        ax.plot(disp_x, gs, color="#4ade80", lw=2.1, label="G out")
        ax.plot(disp_x, bs, color="#38bdf8", lw=2.1, label="B out")
        ax.plot(disp_x, ys, color="#facc15", lw=1.8, ls="--", label="BT.709 Luma Y")
        ax.set_title(title, fontsize=10.5, fontweight="bold")
        ax.set_xlabel("Slider (-100..+100)", fontsize=8.5)
        ax.set_ylabel("Mid-Gray Output sRGB", fontsize=8.5)
        ax.set_xlim(-100, 100)
        ax.set_ylim(60, 195)
        ax.grid(True, alpha=0.22)
        ax.legend(fontsize=7.8, loc="upper left")
        curve_report[field] = {
            "max_neutral_luma_drift_lsb": round(float(np.max(np.abs(np.array(ys) - ys[8]))), 3),
            "r_span": [round(min(rs), 1), round(max(rs), 1)],
            "b_span": [round(min(bs), 1), round(max(bs), 1)],
        }

    # Panel 9: Vibrance vs Saturation on muted vs vivid specimen patches.
    ax9 = axes[2, 2]
    muted_patch = np.full((48, 48, 3), (118, 134, 152), dtype=np.uint8)
    vivid_patch = np.full((48, 48, 3), (28, 125, 232), dtype=np.uint8)
    col_steps = np.linspace(-100.0, 100.0, 17)

    def patch_sat(img: np.ndarray) -> float:
        b, g, r = [float(np.mean(img[..., c])) for c in range(3)]
        mx = max(r, g, b)
        mn = min(r, g, b)
        return (mx - mn) / max(mx, 1e-5)

    sat_muted_s, sat_vivid_s, vib_muted_s, vib_vivid_s = [], [], [], []
    mono_max_spread = 0
    for sv in col_steps:
        om_s = runner.process_bgr(muted_patch, neutral_params(saturation=float(sv)))
        ov_s = runner.process_bgr(vivid_patch, neutral_params(saturation=float(sv)))
        om_v = runner.process_bgr(muted_patch, neutral_params(vibrance=float(sv)))
        ov_v = runner.process_bgr(vivid_patch, neutral_params(vibrance=float(sv)))
        sat_muted_s.append(patch_sat(om_s))
        sat_vivid_s.append(patch_sat(ov_s))
        vib_muted_s.append(patch_sat(om_v))
        vib_vivid_s.append(patch_sat(ov_v))
        if sv == -100.0:
            p0 = ov_s[24, 24].astype(int)
            mono_max_spread = int(max(p0) - min(p0))

    ax9.plot(col_steps, vib_muted_s, color="#38bdf8", lw=2.2, label="Vibrance (muted specimen)")
    ax9.plot(col_steps, sat_muted_s, color="#38bdf8", lw=1.6, ls=":", label="Saturation (muted specimen)")
    ax9.plot(col_steps, vib_vivid_s, color="#fb923c", lw=2.2, label="Vibrance (vivid crystal)")
    ax9.plot(col_steps, sat_vivid_s, color="#fb923c", lw=1.6, ls=":", label="Saturation (vivid crystal)")
    ax9.set_title("Vibrance vs Saturation (Muted vs Vivid)", fontsize=10.5, fontweight="bold")
    ax9.set_xlabel("Slider (-100..+100)", fontsize=8.5)
    ax9.set_ylabel("Output HSV Saturation", fontsize=8.5)
    ax9.set_xlim(-100, 100)
    ax9.set_ylim(-0.03, 1.03)
    ax9.grid(True, alpha=0.22)
    ax9.legend(fontsize=7.3, loc="lower right")
    curve_report["color_saturation_vibrance"] = {
        "sat_minus100_channel_spread_lsb": mono_max_spread,
        "muted_vibrance_plus100_gain": round(vib_muted_s[-1] / max(vib_muted_s[8], 1e-6), 3),
        "vivid_vibrance_plus100_gain": round(vib_vivid_s[-1] / max(vib_vivid_s[8], 1e-6), 3),
    }

    fig.tight_layout(rect=[0, 0, 1, 0.968])
    fig.savefig(str(out_path))
    plt.close(fig)
    return curve_report


def main() -> None:
    repo = Path(__file__).resolve().parents[1]
    dll_path = repo / "build-ort-dml" / "openscopy_c_api.dll"
    cli_path = repo / "build-ort-dml" / "openscopy_cli.exe"
    out_dir = repo / "test_results" / "isp_grading_verify"
    out_dir.mkdir(parents=True, exist_ok=True)

    runner = NativeIspRunner(dll_path)

    # 1. Plot measured native transfer curves & WB/Vibrance/Saturation response curves.
    curves_png = out_dir / "01_tone_and_color_curves.png"
    curve_metrics = plot_curves_and_color_responses(runner, curves_png)

    # 2. Extract 3 real microscopy frames (brightfield tardigrade, stained pollen, polarized crystals).
    tardigrade = extract_clean_frame(
        repo / "data" / "01_simple_isp" / "01_1nm1u44_tardigrade_waving_at_you.mp4",
        norm_pos=0.35,
        max_w=360,
    )
    crystals = extract_clean_frame(
        repo / "data" / "04_darkfield_polarized" / "05_wei74a_vitamin_c_crystals_shifting_.mp4",
        norm_pos=0.40,
        max_w=360,
    )
    pollen = extract_clean_frame(
        repo / "data" / "03_focus_stack" / "01_1tph0vj_pretty_pollen_or_medieval_ma.mp4",
        norm_pos=0.48,
        max_w=380,
    )

    # Verify exact 0-LSB neutral identity on real microscopy photo.
    tard_neutral = runner.process_bgr(tardigrade, neutral_params())
    neutral_max_diff = int(np.max(np.abs(tardigrade.astype(np.int32) - tard_neutral.astype(np.int32))))

    # 3. 5-column per-slider contact sheet on brightfield tardigrade (all Tone & Detail sliders).
    bf_png = out_dir / "02_brightfield_tardigrade_sliders.png"
    bf_metrics = build_contact_sheet(
        runner,
        tardigrade,
        [
            ("Exposure (EV)", "exposure_ev", [-1.5, -0.75, 0.0, 0.75, 1.5], "{:+.2f} EV"),
            ("Contrast", "contrast", [-100, -50, 0, 50, 100], "{:+.0f}"),
            ("Highlights", "highlights", [-100, -50, 0, 50, 100], "{:+.0f}"),
            ("Shadows", "shadows", [-100, -50, 0, 50, 100], "{:+.0f}"),
            ("Whites", "whites", [-100, -50, 0, 50, 100], "{:+.0f}"),
            ("Blacks", "blacks", [-100, -50, 0, 50, 100], "{:+.0f}"),
            ("Clarity", "clarity", [-100, -50, 0, 50, 100], "{:+.0f}"),
        ],
        "Brightfield Live Tardigrade - Per-Slider Linear Tone & Clarity Response (-100 .. +100)",
        bf_png,
    )

    # 4. 5-column per-slider contact sheet on polarized Vitamin C crystals (WB & Color & Local Tone).
    col_png = out_dir / "03_polarized_crystals_color_sliders.png"
    col_metrics = build_contact_sheet(
        runner,
        crystals,
        [
            ("WB Temp", "wb_temperature", [-1.0, -0.5, 0.0, 0.5, 1.0], "{:+.0f}"),
            ("WB Tint", "wb_tint", [-1.0, -0.5, 0.0, 0.5, 1.0], "{:+.0f}"),
            ("Vibrance", "vibrance", [-100, -50, 0, 50, 100], "{:+.0f}"),
            ("Saturation", "saturation", [-100, -50, 0, 50, 100], "{:+.0f}"),
            ("Highlights", "highlights", [-100, -50, 0, 50, 100], "{:+.0f}"),
            ("Shadows", "shadows", [-100, -50, 0, 50, 100], "{:+.0f}"),
        ],
        "Polarized Vitamin C Crystals - Per-Slider White Balance, Vibrance & Saturation Response",
        col_png,
    )

    # 5. Dump 6-stage causal pipeline strip on real pollen video via openscopy_cli.exe.
    pollen_vid = repo / "data" / "03_focus_stack" / "01_1tph0vj_pretty_pollen_or_medieval_ma.mp4"
    cli_pipe_dir = out_dir / "cli_pollen_dump"
    cli_pipe_dir.mkdir(parents=True, exist_ok=True)
    stage_dump_dir = cli_pipe_dir / "stages"
    subprocess.run(
        [
            str(cli_path),
            "enhance",
            "--input",
            str(pollen_vid),
            "--out",
            str(cli_pipe_dir / "pollen_enh.mp4"),
            "--preset",
            "brightfield",
            "--max-frames",
            "10",
            "--dump-frame",
            "5",
            "--dump-stages",
            str(stage_dump_dir),
        ],
        check=True,
        env={**os.environ, "OPENSCOPY_ISP_BACKEND": "cpu"},
    )
    stage_strip_src = stage_dump_dir / "stage_strip.png"
    stage_strip_dst = out_dir / "04_pollen_6stage_causal_strip.png"
    if stage_strip_src.exists():
        img_s = cv2.imread(str(stage_strip_src), cv2.IMREAD_COLOR)
        cv2.imwrite(str(stage_strip_dst), img_s)

    # Also verify CLI pipeline with custom grading flags on static pollen frame.
    pollen_in = out_dir / "pollen_input_frame.png"
    cv2.imwrite(str(pollen_in), pollen)
    subprocess.run(
        [
            str(cli_path),
            "pipeline",
            "--input",
            str(pollen_in),
            "--out",
            str(cli_pipe_dir / "pipe_custom"),
            "--recon",
            "none",
            "--preset",
            "brightfield",
            "--contrast",
            "24",
            "--highlights",
            "-35",
            "--shadows",
            "28",
            "--clarity",
            "32",
            "--vibrance",
            "25",
        ],
        check=True,
    )

    report = {
        "ok": True,
        "neutral_zero_param_max_abs_diff_lsb": neutral_max_diff,
        "curves": curve_metrics,
        "brightfield_tardigrade_sliders": bf_metrics,
        "polarized_crystals_sliders": col_metrics,
        "artifacts": {
            "curves_png": str(curves_png),
            "brightfield_sliders_png": str(bf_png),
            "polarized_color_sliders_png": str(col_png),
            "pollen_6stage_strip_png": str(stage_strip_dst),
        },
    }
    rep_json = out_dir / "grading_verification_report.json"
    rep_json.write_text(json.dumps(report, indent=2, ensure_ascii=False), encoding="utf-8")
    print(json.dumps(report, indent=2, ensure_ascii=False))


if __name__ == "__main__":
    main()
