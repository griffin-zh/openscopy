import 'dart:math' as math;

import '../ffi/openscopy_engine.dart';
import '../models/triage_models.dart';
import 'isp_color_tone_math.dart';

const List<double> kIdentityColorMatrix = <double>[
  1, 0, 0, 0, 0,
  0, 1, 0, 0, 0,
  0, 0, 1, 0, 0,
  0, 0, 0, 1, 0,
];

({
  List<double> wbMat,
  double expGain,
  double contrastSlope,
  double toneBias,
  double satGain,
}) _effectiveMatrixTerms(MicroIspParams p, MediaDiagnostics? diag) {
  final ae = (p.enableAe && diag != null) ? diag.g3aAeGain.clamp(0.35, 3.20) : 1.0;
  final evScale = math.pow(2.0, p.exposureEv.clamp(-2.0, 2.0)).toDouble();
  final expGain = (ae * evScale).clamp(0.05, 8.0);
  final wbMat = computePlanckBradfordWbMatrix(
    wbTemperature: p.wbTemperature,
    wbTint: p.wbTint,
    awbR: (p.enableAwb && diag != null) ? diag.g3aAwbR.clamp(0.35, 2.80) : 1.0,
    awbG: (p.enableAwb && diag != null) ? diag.g3aAwbG.clamp(0.35, 2.80) : 1.0,
    awbB: (p.enableAwb && diag != null) ? diag.g3aAwbB.clamp(0.35, 2.80) : 1.0,
  );

  // Linearize mid-tone slope & bias from dng_gtm + local tone + black floor for Skia 4x5 fallback.
  final statScale =
      (p.enableAe ? 1.0 : (1.0 / math.max(diag?.g3aAeGain ?? 1.0, 0.05))) * evScale;
  final lut = buildOutputReferredGtmLut65(
    contrast: p.contrast,
    whites: p.whites,
    blacks: p.blacks,
    p98: ((diag?.gtmP98 ?? 0.50) * statScale).clamp(0.02, 1.0),
    mean: ((diag?.gtmMean ?? 0.25) * statScale).clamp(0.0, 1.0),
    p95Pre: ((diag?.gtmP95Pre ?? 0.50) * statScale).clamp(0.02, 1.0),
    shadow10: diag?.gtmShadow10 ?? 0.05,
    stdev: diag?.gtmStdev ?? 0.15,
  );
  double gtmSlope = 1.0;
  double gtmMid = 0.0;
  if (!isIdentityLut65(lut)) {
    final yLo = math.pow(evalLut65(lut, 0.08).clamp(0.0, 1.0), 1.0 / 2.2).toDouble();
    final yHi = math.pow(evalLut65(lut, 0.72).clamp(0.0, 1.0), 1.0 / 2.2).toDouble();
    final sLo = math.pow(0.08, 1.0 / 2.2).toDouble();
    final sHi = math.pow(0.72, 1.0 / 2.2).toDouble();
    gtmSlope = ((yHi - yLo) / (sHi - sLo)).clamp(0.45, 1.85);
    gtmMid = math.pow(evalLut65(lut, 0.214).clamp(0.0, 1.0), 1.0 / 2.2).toDouble() -
        math.pow(0.214, 1.0 / 2.2).toDouble();
  }

  final shBias = p.shadows.clamp(-100.0, 100.0) * 0.0007 + p.highlights.clamp(-100.0, 100.0) * 0.0005;
  final floorShift = p.enableDarkfieldBlackFloor ? -p.darkfieldBlackFloor * 0.45 : 0.0;
  final toneBias = (gtmMid + shBias + floorShift).clamp(-0.25, 0.25);

  final vibFactor = 1.0 + p.vibrance.clamp(-100.0, 100.0) * 0.0055;
  final satFactor = 1.0 + p.saturation.clamp(-100.0, 100.0) * 0.01;
  final satGain = math.max(0.0, vibFactor * satFactor);

  return (
    wbMat: wbMat,
    expGain: expGain,
    contrastSlope: gtmSlope,
    toneBias: toneBias,
    satGain: satGain,
  );
}

List<double> _composeSrgb4x5({
  required List<double> wbMat,
  required double expGain,
  required double contrastSlope,
  required double toneBias,
  required double satGain,
}) {
  const invGamma = 1.0 / 2.2;
  // Project linear 3x3 WB * expGain onto display-domain 3x3 around mid-gray.
  final gScale = math.pow(expGain.clamp(0.05, 8.0), invGamma).toDouble();
  final rVec = mulMat3Vec(wbMat, const [1.0, 0.0, 0.0]);
  final gVec = mulMat3Vec(wbMat, const [0.0, 1.0, 0.0]);
  final bVec = mulMat3Vec(wbMat, const [0.0, 0.0, 1.0]);

  double sgnPow(double v) => v <= 0.0 ? 0.0 : math.pow(v, invGamma).toDouble();
  // Diagonal dominance preserving exact neutral gray scaling (wbMat * [1,1,1] -> neutral).
  final nOut = mulMat3Vec(wbMat, const [1.0, 1.0, 1.0]);
  final nr = sgnPow(nOut[0]) * gScale;
  final ng = sgnPow(nOut[1]) * gScale;
  final nb = sgnPow(nOut[2]) * gScale;

  // Keep slight off-diagonal Bradford chromatic adaptation cross-terms normalized to row sum.
  List<double> normRow(double targetSum, double c0, double c1, double c2) {
    final s = c0 + c1 + c2;
    if (s.abs() < 1e-6) return <double>[targetSum, 0.0, 0.0];
    final k = targetSum / s;
    return <double>[c0 * k, c1 * k, c2 * k];
  }

  final row0 = normRow(nr, rVec[0], gVec[0], bVec[0]);
  final row1 = normRow(ng, rVec[1], gVec[1], bVec[1]);
  final row2 = normRow(nb, rVec[2], gVec[2], bVec[2]);
  final mWb = <double>[
    row0[0], row0[1], row0[2],
    row1[0], row1[1], row1[2],
    row2[0], row2[1], row2[2],
  ];

  final s = satGain.clamp(0.0, 2.5);
  final invS = 1.0 - s;
  const lr = 0.2126, lg = 0.7152, lb = 0.0722;
  final mSat = <double>[
    invS * lr + s, invS * lg, invS * lb,
    invS * lr, invS * lg + s, invS * lb,
    invS * lr, invS * lg, invS * lb + s,
  ];
  final m3 = mulMat3(mSat, mWb);

  final slope = contrastSlope.clamp(0.40, 2.00);
  final offset = ((0.5 * (1.0 - slope)) + toneBias) * 255.0;

  return <double>[
    m3[0] * slope, m3[1] * slope, m3[2] * slope, 0.0, offset,
    m3[3] * slope, m3[4] * slope, m3[5] * slope, 0.0, offset,
    m3[6] * slope, m3[7] * slope, m3[8] * slope, 0.0, offset,
    0.0, 0.0, 0.0, 1.0, 0.0,
  ];
}

// Builds a live 4x5 Skia sRGB ColorFilter matrix fallback when mpv GLSL shader is inactive.
List<double>? buildLiveVideoColorMatrix({
  required bool enableIsp,
  required MicroIspParams params,
  MediaDiagnostics? diagnostics,
  bool? renderedEnableIsp,
  MicroIspParams? renderedParams,
}) {
  if (renderedParams != null) {
    final renEnabled = renderedEnableIsp ?? true;
    final cur = enableIsp
        ? _effectiveMatrixTerms(params, diagnostics)
        : (
            wbMat: kIdentityMat3,
            expGain: 1.0,
            contrastSlope: 1.0,
            toneBias: 0.0,
            satGain: 1.0,
          );
    final ren = renEnabled
        ? _effectiveMatrixTerms(renderedParams, diagnostics)
        : (
            wbMat: kIdentityMat3,
            expGain: 1.0,
            contrastSlope: 1.0,
            toneBias: 0.0,
            satGain: 1.0,
          );

    final dWb = mulMat3(cur.wbMat, invertMat3(ren.wbMat));
    final dExp = cur.expGain / math.max(0.05, ren.expGain);
    final dSlope = cur.contrastSlope / math.max(0.2, ren.contrastSlope);
    final dBias = cur.toneBias - ren.toneBias;
    final dSat = ren.satGain <= 1e-3 ? cur.satGain : (cur.satGain / ren.satGain);

    if (isIdentityMat3(dWb) &&
        (dExp - 1.0).abs() < 1e-3 &&
        (dSlope - 1.0).abs() < 2e-3 &&
        dBias.abs() < 1e-3 &&
        (dSat - 1.0).abs() < 1e-3) {
      return null;
    }
    return _composeSrgb4x5(
      wbMat: dWb,
      expGain: dExp,
      contrastSlope: dSlope,
      toneBias: dBias,
      satGain: dSat,
    );
  }

  if (!enableIsp) return null;
  final t = _effectiveMatrixTerms(params, diagnostics);
  if (isIdentityMat3(t.wbMat) &&
      (t.expGain - 1.0).abs() < 1e-3 &&
      (t.contrastSlope - 1.0).abs() < 2e-3 &&
      t.toneBias.abs() < 1e-3 &&
      (t.satGain - 1.0).abs() < 1e-3) {
    return null;
  }
  return _composeSrgb4x5(
    wbMat: t.wbMat,
    expGain: t.expGain,
    contrastSlope: t.contrastSlope,
    toneBias: t.toneBias,
    satGain: t.satGain,
  );
}
