import 'dart:math' as math;

import '../ffi/openscope_engine.dart';
import '../models/triage_models.dart';

const List<double> kIdentityColorMatrix = <double>[
  1, 0, 0, 0, 0,
  0, 1, 0, 0, 0,
  0, 0, 1, 0, 0,
  0, 0, 0, 1, 0,
];

({double r, double g, double b}) _linearRgbGains(
  MicroIspParams p,
  MediaDiagnostics? diag,
) {
  final evScale = math.pow(2.0, p.exposureEv.clamp(-2.0, 2.0)).toDouble();
  final temp = p.wbTemperature.clamp(-1.0, 1.0);
  final tint = p.wbTint.clamp(-1.0, 1.0);
  final rTrim = (1.0 + 0.35 * temp) * (1.0 + 0.125 * tint);
  final gTrim = (1.0 - 0.25 * tint);
  final bTrim = (1.0 - 0.35 * temp) * (1.0 + 0.125 * tint);

  final ae = (p.enableAe && diag != null) ? diag.g3aAeGain.clamp(0.45, 2.80) : 1.0;
  final awbR = (p.enableAwb && diag != null) ? diag.g3aAwbR.clamp(0.50, 2.40) : 1.0;
  final awbG = (p.enableAwb && diag != null) ? diag.g3aAwbG.clamp(0.50, 2.40) : 1.0;
  final awbB = (p.enableAwb && diag != null) ? diag.g3aAwbB.clamp(0.50, 2.40) : 1.0;

  return (
    r: (ae * awbR * evScale * rTrim).clamp(0.05, 8.0),
    g: (ae * awbG * evScale * gTrim).clamp(0.05, 8.0),
    b: (ae * awbB * evScale * bTrim).clamp(0.05, 8.0),
  );
}

List<double> _composeSrgbMatrix({
  required double linR,
  required double linG,
  required double linB,
  required double sat,
  required double blackFloorShift,
}) {
  // Convert linear-RGB stage gains into display sRGB multipliers for Skia ColorFilter.
  const invGamma = 1.0 / 2.2;
  final gr = math.pow(linR.clamp(0.05, 8.0), invGamma).toDouble();
  final gg = math.pow(linG.clamp(0.05, 8.0), invGamma).toDouble();
  final gb = math.pow(linB.clamp(0.05, 8.0), invGamma).toDouble();

  final s = sat.clamp(0.35, 2.20);
  final invS = 1.0 - s;
  const lr = 0.2126;
  const lg = 0.7152;
  const lb = 0.0722;

  final shift = blackFloorShift.clamp(-0.15, 0.15);
  final scale = 1.0 / (1.0 - shift);
  final offset = -shift * 255.0 * scale;

  return <double>[
    ((invS * lr + s) * gr) * scale, (invS * lg * gg) * scale, (invS * lb * gb) * scale, 0, offset,
    (invS * lr * gr) * scale, ((invS * lg + s) * gg) * scale, (invS * lb * gb) * scale, 0, offset,
    (invS * lr * gr) * scale, (invS * lg * gg) * scale, ((invS * lb + s) * gb) * scale, 0, offset,
    0, 0, 0, 1, 0,
  ];
}

// Builds a live 4x5 sRGB color matrix matching C++ SimpleMicroIsp light, WB, saturation, and black floor.
List<double>? buildLiveVideoColorMatrix({
  required bool enableIsp,
  required MicroIspParams params,
  MediaDiagnostics? diagnostics,
  bool? renderedEnableIsp,
  MicroIspParams? renderedParams,
}) {
  if (renderedParams != null) {
    final renEnabled = renderedEnableIsp ?? true;
    final curLin = enableIsp ? _linearRgbGains(params, diagnostics) : (r: 1.0, g: 1.0, b: 1.0);
    final renLin =
        renEnabled ? _linearRgbGains(renderedParams, diagnostics) : (r: 1.0, g: 1.0, b: 1.0);
    final curSat = enableIsp ? params.saturationGain : 1.0;
    final renSat = renEnabled ? renderedParams.saturationGain : 1.0;
    final curFloor =
        (enableIsp && params.enableDarkfieldBlackFloor) ? params.darkfieldBlackFloor * 0.55 : 0.0;
    final renFloor = (renEnabled && renderedParams.enableDarkfieldBlackFloor)
        ? renderedParams.darkfieldBlackFloor * 0.55
        : 0.0;

    final linR = curLin.r / renLin.r;
    final linG = curLin.g / renLin.g;
    final linB = curLin.b / renLin.b;
    final satRatio = curSat / math.max(0.1, renSat);
    final floorDelta = curFloor - renFloor;

    if ((linR - 1.0).abs() < 1e-3 &&
        (linG - 1.0).abs() < 1e-3 &&
        (linB - 1.0).abs() < 1e-3 &&
        (satRatio - 1.0).abs() < 1e-3 &&
        floorDelta.abs() < 1e-3) {
      return null;
    }
    return _composeSrgbMatrix(
      linR: linR,
      linG: linG,
      linB: linB,
      sat: satRatio,
      blackFloorShift: floorDelta,
    );
  }

  if (!enableIsp) return null;
  final lin = _linearRgbGains(params, diagnostics);
  final floor = params.enableDarkfieldBlackFloor ? params.darkfieldBlackFloor * 0.55 : 0.0;
  if ((lin.r - 1.0).abs() < 1e-3 &&
      (lin.g - 1.0).abs() < 1e-3 &&
      (lin.b - 1.0).abs() < 1e-3 &&
      (params.saturationGain - 1.0).abs() < 1e-3 &&
      floor.abs() < 1e-3) {
    return null;
  }
  return _composeSrgbMatrix(
    linR: lin.r,
    linG: lin.g,
    linB: lin.b,
    sat: params.saturationGain,
    blackFloorShift: floor,
  );
}
