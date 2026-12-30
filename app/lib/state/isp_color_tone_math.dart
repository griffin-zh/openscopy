import 'dart:math' as math;

import '../ffi/openscopy_engine.dart';
import '../models/triage_models.dart';

const List<double> kIdentityMat3 = <double>[
  1.0, 0.0, 0.0,
  0.0, 1.0, 0.0,
  0.0, 0.0, 1.0,
];

class _Ruvt {
  const _Ruvt(this.r, this.u, this.v, this.t);
  final double r;
  final double u;
  final double v;
  final double t;
}

// Wyszecki & Stiles blackbody locus table matching C++ isp_color_tone.cpp.
const List<_Ruvt> _kPlanckTable = <_Ruvt>[
  _Ruvt(0, 0.18006, 0.26352, -0.24341),
  _Ruvt(10, 0.18066, 0.26589, -0.25479),
  _Ruvt(20, 0.18133, 0.26846, -0.26876),
  _Ruvt(30, 0.18208, 0.27119, -0.28539),
  _Ruvt(40, 0.18293, 0.27407, -0.30470),
  _Ruvt(50, 0.18388, 0.27709, -0.32675),
  _Ruvt(60, 0.18494, 0.28021, -0.35156),
  _Ruvt(70, 0.18611, 0.28342, -0.37915),
  _Ruvt(80, 0.18740, 0.28668, -0.40955),
  _Ruvt(90, 0.18880, 0.28997, -0.44278),
  _Ruvt(100, 0.19032, 0.29326, -0.47888),
  _Ruvt(125, 0.19462, 0.30141, -0.58204),
  _Ruvt(150, 0.19962, 0.30921, -0.70471),
  _Ruvt(175, 0.20525, 0.31647, -0.84901),
  _Ruvt(200, 0.21142, 0.32312, -1.01820),
  _Ruvt(225, 0.21807, 0.32909, -1.21680),
  _Ruvt(250, 0.22511, 0.33439, -1.45120),
  _Ruvt(275, 0.23247, 0.33904, -1.72980),
  _Ruvt(300, 0.24010, 0.34308, -2.06370),
  _Ruvt(325, 0.24702, 0.34655, -2.46810),
  _Ruvt(350, 0.25591, 0.34951, -2.96410),
  _Ruvt(375, 0.26400, 0.35200, -3.58140),
  _Ruvt(400, 0.27218, 0.35407, -4.36330),
  _Ruvt(425, 0.28039, 0.35577, -5.37620),
  _Ruvt(450, 0.28863, 0.35714, -6.72620),
  _Ruvt(475, 0.29685, 0.35823, -8.59550),
  _Ruvt(500, 0.30505, 0.35907, -11.3240),
  _Ruvt(525, 0.31320, 0.35968, -15.6280),
  _Ruvt(550, 0.32129, 0.36011, -23.3250),
  _Ruvt(575, 0.32931, 0.36038, -40.7700),
  _Ruvt(600, 0.33724, 0.36051, -116.450),
];

(double, double) _miredAndTintToXY(double mired, double uvOffset) {
  final r = mired.clamp(5.0, 595.0);
  for (var idx = 0; idx <= 29; idx++) {
    if (r < _kPlanckTable[idx + 1].r || idx == 29) {
      final span = _kPlanckTable[idx + 1].r - _kPlanckTable[idx].r;
      final f = (_kPlanckTable[idx + 1].r - r) / math.max(span, 1e-9);
      var u = _kPlanckTable[idx].u * f + _kPlanckTable[idx + 1].u * (1.0 - f);
      var v = _kPlanckTable[idx].v * f + _kPlanckTable[idx + 1].v * (1.0 - f);

      final t1 = _kPlanckTable[idx].t;
      final t2 = _kPlanckTable[idx + 1].t;
      final l1 = math.sqrt(1.0 + t1 * t1);
      final l2 = math.sqrt(1.0 + t2 * t2);
      final uu3 = (1.0 / l1) * f + (1.0 / l2) * (1.0 - f);
      final vv3 = (t1 / l1) * f + (t2 / l2) * (1.0 - f);
      final l3 = math.max(1e-9, math.sqrt(uu3 * uu3 + vv3 * vv3));
      u += (uu3 / l3) * uvOffset;
      v += (vv3 / l3) * uvOffset;

      final denom = u - 4.0 * v + 2.0;
      return (1.5 * u / denom, v / denom);
    }
  }
  return (0.3127, 0.3290);
}

List<double> _xyToXyz((double, double) xy) {
  final y = math.max(1e-6, xy.$2);
  return <double>[xy.$1 / y, 1.0, (1.0 - xy.$1 - xy.$2) / y];
}

List<double> mulMat3(List<double> a, List<double> b) {
  final out = List<double>.filled(9, 0.0);
  for (var r = 0; r < 3; r++) {
    for (var c = 0; c < 3; c++) {
      out[r * 3 + c] =
          a[r * 3] * b[c] + a[r * 3 + 1] * b[3 + c] + a[r * 3 + 2] * b[6 + c];
    }
  }
  return out;
}

List<double> mulMat3Vec(List<double> m, List<double> v) => <double>[
      m[0] * v[0] + m[1] * v[1] + m[2] * v[2],
      m[3] * v[0] + m[4] * v[1] + m[5] * v[2],
      m[6] * v[0] + m[7] * v[1] + m[8] * v[2],
    ];

List<double> invertMat3(List<double> m) {
  final a = m[0], b = m[1], c = m[2];
  final d = m[3], e = m[4], f = m[5];
  final g = m[6], h = m[7], i = m[8];
  final c00 = e * i - f * h;
  final c01 = -(d * i - f * g);
  final c02 = d * h - e * g;
  final det = a * c00 + b * c01 + c * c02;
  if (det.abs() < 1e-12) return List<double>.from(kIdentityMat3);
  final inv = 1.0 / det;
  return <double>[
    c00 * inv, (c * h - b * i) * inv, (b * f - c * e) * inv,
    c01 * inv, (a * i - c * g) * inv, (c * d - a * f) * inv,
    c02 * inv, (b * g - a * h) * inv, (a * e - b * d) * inv,
  ];
}

bool isIdentityMat3(List<double> m, {double eps = 1e-3}) {
  for (var i = 0; i < 9; i++) {
    if ((m[i] - kIdentityMat3[i]).abs() > eps) return false;
  }
  return true;
}

// Row-major 3x3 linear-RGB white balance matrix matching C++ ComputePlanckBradfordWbMatrix.
List<double> computePlanckBradfordWbMatrix({
  required double wbTemperature,
  required double wbTint,
  double awbR = 1.0,
  double awbG = 1.0,
  double awbB = 1.0,
}) {
  final temp = wbTemperature.clamp(-1.0, 1.0);
  final tint = wbTint.clamp(-1.0, 1.0);
  final gr = math.max(0.05, awbR);
  final gg = math.max(0.05, awbG);
  final gb = math.max(0.05, awbB);

  final awbNeutral =
      (gr - 1.0).abs() < 1e-4 && (gg - 1.0).abs() < 1e-4 && (gb - 1.0).abs() < 1e-4;
  if (awbNeutral && temp.abs() < 1e-4 && tint.abs() < 1e-4) {
    return List<double>.from(kIdentityMat3);
  }

  final awbLuma = math.max(1e-6, 0.2126729 * gr + 0.7151522 * gg + 0.0721750 * gb);
  final awbDiag = <double>[
    gr / awbLuma, 0.0, 0.0,
    0.0, gg / awbLuma, 0.0,
    0.0, 0.0, gb / awbLuma,
  ];

  var adapt = List<double>.from(kIdentityMat3);
  if (temp.abs() >= 1e-4 || tint.abs() >= 1e-4) {
    const srgbToXyz = <double>[
      0.4124564, 0.3575761, 0.1804375,
      0.2126729, 0.7151522, 0.0721750,
      0.0193339, 0.1191920, 0.9503041,
    ];
    final xyzToSrgb = invertMat3(srgbToXyz);
    const bradford = <double>[
      0.8951, 0.2664, -0.1614,
      -0.7502, 1.7135, 0.0367,
      0.0389, -0.0685, 1.0296,
    ];
    final bradfordInv = invertMat3(bradford);

    const refMired = 1.0e6 / 6500.0;
    final xyzRef = _xyToXyz(_miredAndTintToXY(refMired, 0.0));
    final xyzDst = _xyToXyz(_miredAndTintToXY(refMired + temp * 115.0, tint * 0.030));
    final lmsRef = mulMat3Vec(bradford, xyzRef);
    final lmsDst = mulMat3Vec(bradford, xyzDst);
    final coneScale = <double>[
      lmsDst[0] / math.max(1e-6, lmsRef[0]), 0.0, 0.0,
      0.0, lmsDst[1] / math.max(1e-6, lmsRef[1]), 0.0,
      0.0, 0.0, lmsDst[2] / math.max(1e-6, lmsRef[2]),
    ];

    adapt = mulMat3(
      xyzToSrgb,
      mulMat3(bradfordInv, mulMat3(coneScale, mulMat3(bradford, srgbToXyz))),
    );
    final neutralOut = mulMat3Vec(adapt, const <double>[1.0, 1.0, 1.0]);
    final yOut =
        0.2126729 * neutralOut[0] + 0.7151522 * neutralOut[1] + 0.0721750 * neutralOut[2];
    if (yOut > 1e-6) {
      for (var i = 0; i < 9; i++) {
        adapt[i] /= yOut;
      }
    }
  }
  return mulMat3(adapt, awbDiag);
}

// Pure-Dart port of dng_gtm curve modulation for live shader & unit test parity.
const List<double> _kAcr3Px = <double>[
  0.000000, 0.036309, 0.114773,
  0.126463,
  0.138152, 0.191785,
  0.275141,
  0.358498, 0.470605,
  0.630587,
  0.790570, 0.946616, 1.000000,
];

const List<double> _kAcr3Py = <double>[
  0.000000, 0.016181, 0.235330,
  0.263371,
  0.291413, 0.433905,
  0.560893,
  0.687882, 0.803973,
  0.887474,
  0.970976, 0.992392, 1.000000,
];

double _acr3EvalSeg(double x, int seg, List<double> px, List<double> py) {
  final base = seg * 3;
  final p0x = px[base], p1x = px[base + 1], p2x = px[base + 2], p3x = px[base + 3];
  final p0y = py[base], p1y = py[base + 1], p2y = py[base + 2], p3y = py[base + 3];
  var t = (x - p0x) / math.max(p3x - p0x, 1e-15);
  for (var i = 0; i < 6; i++) {
    final u = 1.0 - t;
    final xt = u * u * u * p0x + 3.0 * u * u * t * p1x + 3.0 * u * t * t * p2x + t * t * t * p3x;
    final dxt =
        3.0 * u * u * (p1x - p0x) + 6.0 * u * t * (p2x - p1x) + 3.0 * t * t * (p3x - p2x);
    if (dxt.abs() < 1e-15) break;
    t = (t - (xt - x) / dxt).clamp(0.0, 1.0);
  }
  final u = 1.0 - t;
  return u * u * u * p0y + 3.0 * u * u * t * p1y + 3.0 * u * t * t * p2y + t * t * t * p3y;
}

double acr3Evaluate(double x) {
  if (x <= 0.0) return 0.0;
  if (x >= 1.0) return 1.0;
  var seg = 0;
  if (x >= 0.630587) {
    seg = 3;
  } else if (x >= 0.275141) {
    seg = 2;
  } else if (x >= 0.126463) {
    seg = 1;
  }
  return _acr3EvalSeg(x, seg, _kAcr3Px, _kAcr3Py);
}

double acr3EvaluateInverse(double y) {
  if (y <= 0.0) return 0.0;
  if (y >= 1.0) return 1.0;
  var seg = 0;
  if (y >= 0.887474) {
    seg = 3;
  } else if (y >= 0.560893) {
    seg = 2;
  } else if (y >= 0.263371) {
    seg = 1;
  }
  return _acr3EvalSeg(y, seg, _kAcr3Py, _kAcr3Px);
}

double _tanh(double z) {
  if (z > 20.0) return 1.0;
  if (z < -20.0) return -1.0;
  final e2 = math.exp(2.0 * z);
  return (e2 - 1.0) / (e2 + 1.0);
}

double _betadevSoft(double x, double a, double alpha, double beta) {
  if (x <= 0.0 || x >= 1.0) return x;
  var dev = a * math.pow(x, alpha) * math.pow(1.0 - x, beta);
  if (dev > 0.0) {
    final hr = 1.0 - x;
    dev = hr * _tanh(dev / hr);
  } else if (dev < 0.0) {
    dev = -x * _tanh(-dev / x);
  }
  return (x + dev).clamp(0.0, 1.0);
}

double _betadevHard(double x, double a, double alpha, double beta) {
  final xs = math.max(x, 1e-12);
  if (xs >= 1.0) return 1.0;
  final dev = a * math.pow(xs, alpha) * math.pow(1.0 - xs, beta);
  return (x + dev).clamp(0.0, 1.0);
}

List<double> _computeContrastTheta(
  double contrast,
  double p98,
  double mean,
  double shadow10,
  double stdev,
) {
  const thetaBase = <double>[
    0.1183, 0.8515, 0.8368,
    0.4393, 0.4575, 0.8532, 0.9488,
    0.5877, 1.0059, 0.7975, 0.9085,
    0.8337, 1.1851, 0.9749,
  ];
  const kappa = <double>[
    -0.5, -0.7, -0.5,
    0.0, -0.5, -0.7, -0.3,
    0.3, 0.7, 0.5, 0.0,
    0.5, 0.7, 0.5,
  ];
  const kappaExtra = <double>[
    -2.0, 0.5, 0.0,
    0.0, -1.5, 0.4, 0.0,
    0.0, 0.0, 0.0, 0.0,
    0.0, 0.0, 0.0,
  ];
  const alpha = <double>[0.3546, -0.1480, 0.1231, 0.2990];
  const beta = <double>[-2.0000, 1.9976, -0.5295, -0.8412];
  const alphaExtra = <double>[0.1774, -0.6899, 0.0, 0.0];
  const zoneOf = <int>[0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3];

  final feat = <double>[shadow10, mean, stdev, p98];
  final scale = List<double>.generate(4, (z) => alpha[z] * (1.0 + beta[z] * feat[z]));
  final c = contrast / 100.0;
  final th = List<double>.generate(
    14,
    (i) =>
        thetaBase[i] +
        c * scale[zoneOf[i]] * kappa[i] +
        c * alphaExtra[zoneOf[i]] * shadow10 * kappaExtra[i],
  );

  if (th[0] < 0.0) th[0] = 0.0;
  if (th[1] < th[0]) th[1] = th[0];
  if (th[2] < th[1]) th[2] = th[1];
  if (th[4] < th[3]) th[4] = th[3];
  if (th[5] < th[4]) th[5] = th[4];
  if (th[6] < th[5]) th[6] = th[5];
  if (th[8] < th[7]) th[8] = th[7];
  if (th[9] < th[8]) th[9] = th[8];
  if (th[10] < th[9]) th[10] = th[9];
  if (th[13] > 1.0) th[13] = 1.0;
  if (th[12] > th[13]) th[12] = th[13];
  if (th[11] > th[12]) th[11] = th[12];
  return th;
}

double _zoneBlendEval(double x, List<double> th) {
  if (x <= 0.0) return 0.0;
  if (x >= 1.0) return 1.0;
  const zc = <double>[0.0, 0.375, 0.625, 1.0];
  const zr = <double>[0.5, 0.375, 0.375, 0.5];
  const za = <double>[0.0, 0.0, 0.25, 0.5];
  const zb = <double>[0.5, 0.75, 1.0, 1.0];

  final w = List<double>.filled(4, 0.0);
  var wsum = 0.0;
  for (var z = 0; z < 4; z++) {
    final d = (x - zc[z]) / zr[z];
    final wh = 1.0 - d * d;
    w[z] = wh > 0.0 ? wh * wh : 0.0;
    wsum += w[z];
  }
  final invW = wsum < 1e-12 ? 1.0 : 1.0 / wsum;
  final zy = <List<double>>[
    <double>[0.0, th[0], th[1], th[2]],
    <double>[th[3], th[4], th[5], th[6]],
    <double>[th[7], th[8], th[9], th[10]],
    <double>[th[11], th[12], th[13], 1.0],
  ];

  var y = 0.0;
  for (var z = 0; z < 4; z++) {
    final t = ((x - za[z]) / (zb[z] - za[z])).clamp(0.0, 1.0);
    final u = 1.0 - t;
    final yz = u * u * u * zy[z][0] +
        3.0 * u * u * t * zy[z][1] +
        3.0 * u * t * t * zy[z][2] +
        t * t * t * zy[z][3];
    y += (w[z] * invW) * yz;
  }
  return y.clamp(0.0, 1.0);
}

const int kDartGtmLutSize = 64;

List<double> buildOutputReferredGtmLut65({
  required double contrast,
  required double whites,
  required double blacks,
  double p98 = 0.50,
  double mean = 0.25,
  double p95Pre = 0.50,
  double shadow10 = 0.05,
  double stdev = 0.15,
}) {
  final c = contrast.clamp(-100.0, 100.0);
  final w = whites.clamp(-100.0, 100.0);
  final b = blacks.clamp(-100.0, 100.0);
  if (c.abs() < 1e-3 && w.abs() < 1e-3 && b.abs() < 1e-3) {
    return List<double>.generate(kDartGtmLutSize + 1, (i) => i / kDartGtmLutSize);
  }

  final th = c.abs() >= 1e-3 ? _computeContrastTheta(c, p98, mean, shadow10, stdev) : null;
  final p95Post = acr3Evaluate(p95Pre.clamp(0.0, 1.0));

  double bA = 0.0, bAlpha = 1.0;
  if (b.abs() >= 1e-3) {
    final neg = b < 0.0;
    final cA = neg
        ? const <double>[9.2137e-03, 1.5630e-04, 3.1142e-06, 0.0767, 0.6126]
        : const <double>[7.4052e-04, 2.0359e-04, -1.3490e-06, -0.0279, 0.2251];
    final cAl = neg
        ? const <double>[9.0000e-01, -1.5347e-03, 4.1953e-05, -0.0051, 0.2545]
        : const <double>[9.7522e-01, -1.4207e-03, -1.3409e-05, -0.0106, 0.1968];
    bA = (cA[0] * b + cA[1] * b * b + cA[2] * b * b * b) *
        (1.0 + cA[3] * shadow10 + cA[4] * b * shadow10 / 100.0);
    bAlpha = (cAl[0] + cAl[1] * b + cAl[2] * b * b) *
        (1.0 + cAl[3] * shadow10 + cAl[4] * b * shadow10 / 100.0);
  }

  double wA = 0.0, wAlpha = 1.0, wBeta = 1.0;
  if (w < -1e-3) {
    final t = w.abs() / 100.0;
    wAlpha = 1.9160;
    wBeta = 1.0642 - 0.5728 * t;
    wA = -0.6360 * math.pow(t, 0.4863);
  } else if (w > 1e-3) {
    final t = w / 100.0;
    wAlpha = 1.2367;
    wBeta = math.max(
      0.01,
      -0.6577 + 1.6578 * t + 0.8163 * (1.0 - p95Post) / math.max(p95Post, 1e-6) * t,
    );
    wA = 1.0608 *
        math.pow(t, 2.9066) *
        (1.0 + 28.2142 * math.pow(math.max(1.0 - p95Post, 1e-6), 2.1925));
  }

  final out = List<double>.filled(kDartGtmLutSize + 1, 0.0);
  var prev = 0.0;
  for (var i = 0; i <= kDartGtmLutSize; i++) {
    final yIn = i / kDartGtmLutSize;
    var x = acr3EvaluateInverse(yIn);
    if (b.abs() >= 1e-3) {
      x = _betadevHard(x, bA, bAlpha, 1.8844);
    }
    var y = th != null ? _zoneBlendEval(x, th) : acr3Evaluate(x);
    if (w.abs() >= 1e-3) {
      y = _betadevSoft(y, wA, wAlpha, wBeta);
    }
    prev = math.max(prev, y.clamp(0.0, 1.0));
    out[i] = prev;
  }
  return out;
}

double evalLut65(List<double> lut, double x) {
  if (x <= 0.0) return lut.first;
  if (x >= 1.0) return lut.last + (x - 1.0);
  final pos = x * kDartGtmLutSize;
  final i0 = math.min(pos.floor(), kDartGtmLutSize - 1);
  final f = pos - i0;
  return lut[i0] + f * (lut[i0 + 1] - lut[i0]);
}

// Computes T_cur(T_ren^-1(y)) so post-render curve adjustments never double-apply tone curves.
List<double> composeDeltaGtmLut65(List<double> curLut, List<double> renLut) {
  final out = List<double>.filled(kDartGtmLutSize + 1, 0.0);
  var j = 0;
  var prev = 0.0;
  for (var i = 0; i <= kDartGtmLutSize; i++) {
    final y = i / kDartGtmLutSize;
    double xInv;
    if (y <= renLut.first) {
      xInv = 0.0;
    } else if (y >= renLut.last) {
      xInv = 1.0;
    } else {
      while (j < kDartGtmLutSize - 1 && renLut[j + 1] < y) {
        j++;
      }
      final span = renLut[j + 1] - renLut[j];
      final t = span > 1e-7 ? ((y - renLut[j]) / span).clamp(0.0, 1.0) : 0.0;
      xInv = (j + t) / kDartGtmLutSize;
    }
    prev = math.max(prev, evalLut65(curLut, xInv).clamp(0.0, 1.0));
    out[i] = prev;
  }
  return out;
}

bool isIdentityLut65(List<double> lut, {double eps = 1.5e-3}) {
  for (var i = 0; i <= kDartGtmLutSize; i++) {
    if ((lut[i] - (i / kDartGtmLutSize)).abs() > eps) return false;
  }
  return true;
}

double srgb8ToLinear(int u8) {
  final c = u8.clamp(0, 255) / 255.0;
  return c <= 0.04045 ? (c / 12.92) : math.pow((c + 0.055) / 1.055, 2.4).toDouble();
}

int linearToSrgb8(double lin) {
  final l = lin.clamp(0.0, 1.0);
  final s = l <= 0.0031308 ? (12.92 * l) : (1.055 * math.pow(l, 1.0 / 2.4) - 0.055);
  return (s * 255.0).round().clamp(0, 255);
}

double remapPerceptualBase(double pBase, double sNorm, double hNorm) {
  final pb = pBase.clamp(0.0, 1.0);
  final om = 1.0 - pb;
  final ws = pb * om * om * om;
  final deltaS = (sNorm >= 0.0 ? 1.35 * sNorm : 0.78 * sNorm) * ws;

  final p3 = pb * pb * pb;
  final deltaH = hNorm >= 0.0
      ? (0.85 * hNorm * p3 * om)
      : (hNorm * (0.85 * p3 * om + 0.16 * p3 * pb));

  var headroom = 0.0;
  if (pBase > 1.0) {
    final hComp = hNorm < 0.0 ? (1.0 + 0.65 * hNorm) : 1.0;
    headroom = (pBase - 1.0) * hComp;
  }
  return math.max(0.0, pb + deltaS + deltaH + headroom);
}

// Reference single-pixel evaluator matching C++ MicroIsp on uniform patches for parity QA.
List<int> evaluateUniformPatchIspRgb(
  int r8,
  int g8,
  int b8,
  MicroIspParams p, {
  MediaDiagnostics? diagnostics,
}) {
  var r = srgb8ToLinear(r8);
  var g = srgb8ToLinear(g8);
  var b = srgb8ToLinear(b8);

  final ae = (p.enableAe && diagnostics != null) ? diagnostics.g3aAeGain.clamp(0.35, 3.20) : 1.0;
  final evScale = math.pow(2.0, p.exposureEv.clamp(-2.0, 2.0)).toDouble();
  final expGain = ae * evScale;
  final wb = computePlanckBradfordWbMatrix(
    wbTemperature: p.wbTemperature,
    wbTint: p.wbTint,
    awbR: (p.enableAwb && diagnostics != null) ? diagnostics.g3aAwbR : 1.0,
    awbG: (p.enableAwb && diagnostics != null) ? diagnostics.g3aAwbG : 1.0,
    awbB: (p.enableAwb && diagnostics != null) ? diagnostics.g3aAwbB : 1.0,
  );
  final wr = math.max(0.0, (wb[0] * r + wb[1] * g + wb[2] * b) * expGain);
  final wg = math.max(0.0, (wb[3] * r + wb[4] * g + wb[5] * b) * expGain);
  final wbCh = math.max(0.0, (wb[6] * r + wb[7] * g + wb[8] * b) * expGain);

  final statScale =
      (p.enableAe ? 1.0 : (1.0 / math.max(diagnostics?.g3aAeGain ?? 1.0, 0.05))) * evScale;
  final lut = buildOutputReferredGtmLut65(
    contrast: p.contrast,
    whites: p.whites,
    blacks: p.blacks,
    p98: ((diagnostics?.gtmP98 ?? 0.50) * statScale).clamp(0.02, 1.0),
    mean: ((diagnostics?.gtmMean ?? 0.25) * statScale).clamp(0.0, 1.0),
    p95Pre: ((diagnostics?.gtmP95Pre ?? 0.50) * statScale).clamp(0.02, 1.0),
    shadow10: diagnostics?.gtmShadow10 ?? 0.05,
    stdev: diagnostics?.gtmStdev ?? 0.15,
  );
  r = evalLut65(lut, wr);
  g = evalLut65(lut, wg);
  b = evalLut65(lut, wbCh);

  final lum = math.max(0.0, 0.2126 * r + 0.7152 * g + 0.0722 * b);
  if (p.shadows.abs() > 1e-3 || p.highlights.abs() > 1e-3) {
    final sNorm = p.shadows.clamp(-100.0, 100.0) * 0.01;
    final hNorm = p.highlights.clamp(-100.0, 100.0) * 0.01;
    final pOut = remapPerceptualBase(math.sqrt(lum), sNorm, hNorm);
    final lOut = pOut * pOut;
    final ratio = lum > 1e-6 ? (lOut / lum) : 1.0;
    r *= ratio;
    g *= ratio;
    b *= ratio;
    if (ratio > 1.0) {
      final maxCh = math.max(r, math.max(g, b));
      final tgt = math.min(lOut, 1.0);
      if (maxCh > 1.0 && tgt < 1.0 && maxCh - tgt > 1e-6) {
        final t = ((maxCh - 1.0) / (maxCh - tgt)).clamp(0.0, 1.0);
        r += t * (tgt - r);
        g += t * (tgt - g);
        b += t * (tgt - b);
      }
    }
  }

  if (p.vibrance.abs() > 1e-3 || p.saturation.abs() > 1e-3) {
    final y = 0.2126 * r + 0.7152 * g + 0.0722 * b;
    final maxCh = math.max(r, math.max(g, b));
    final minCh = math.min(r, math.min(g, b));
    final curSat = maxCh > 1e-4 ? ((maxCh - minCh) / maxCh).clamp(0.0, 1.0) : 0.0;
    final vibScale = 1.0 + (p.vibrance.clamp(-100.0, 100.0) * 0.01) * (1.0 - curSat);
    final satScale = math.max(0.0, 1.0 + p.saturation.clamp(-100.0, 100.0) * 0.01);
    final total = math.max(0.0, vibScale * satScale);
    r = math.max(0.0, y + (r - y) * total);
    g = math.max(0.0, y + (g - y) * total);
    b = math.max(0.0, y + (b - y) * total);
    if (total > 1.0) {
      final maxOut = math.max(r, math.max(g, b));
      final tgt = math.min(y, 1.0);
      if (maxOut > 1.0 && tgt < 1.0 && maxOut - tgt > 1e-6) {
        final t = ((maxOut - 1.0) / (maxOut - tgt)).clamp(0.0, 1.0);
        r += t * (tgt - r);
        g += t * (tgt - g);
        b += t * (tgt - b);
      }
    }
  }

  return <int>[linearToSrgb8(r), linearToSrgb8(g), linearToSrgb8(b)];
}
