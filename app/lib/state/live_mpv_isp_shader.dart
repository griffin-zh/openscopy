import 'dart:math' as math;

import '../ffi/openscopy_engine.dart';
import '../models/triage_models.dart';
import 'isp_color_tone_math.dart';

String _f(double v) => v.toStringAsFixed(5);

int _stainModeForPreset(int preset) {
  if (preset == 4) return 1; // Virtual Rheinberg
  if (preset == 5) return 2; // Virtual GFP
  return 0;
}

double _effectiveExpGain(MicroIspParams p, MediaDiagnostics? diag) {
  final ae = (p.enableAe && diag != null) ? diag.g3aAeGain.clamp(0.35, 3.20) : 1.0;
  return (ae * math.pow(2.0, p.exposureEv.clamp(-2.0, 2.0)).toDouble()).clamp(0.05, 8.0);
}

List<double> _effectiveWbMat(MicroIspParams p, MediaDiagnostics? diag) {
  return computePlanckBradfordWbMatrix(
    wbTemperature: p.wbTemperature,
    wbTint: p.wbTint,
    awbR: (p.enableAwb && diag != null) ? diag.g3aAwbR.clamp(0.35, 2.80) : 1.0,
    awbG: (p.enableAwb && diag != null) ? diag.g3aAwbG.clamp(0.35, 2.80) : 1.0,
    awbB: (p.enableAwb && diag != null) ? diag.g3aAwbB.clamp(0.35, 2.80) : 1.0,
  );
}

List<double> _effectiveGtmLut(MicroIspParams p, MediaDiagnostics? diag) {
  final evScale = math.pow(2.0, p.exposureEv.clamp(-2.0, 2.0)).toDouble();
  final statScale =
      (p.enableAe ? 1.0 : (1.0 / math.max(diag?.g3aAeGain ?? 1.0, 0.05))) * evScale;
  return buildOutputReferredGtmLut65(
    contrast: p.contrast,
    whites: p.whites,
    blacks: p.blacks,
    p98: ((diag?.gtmP98 ?? 0.50) * statScale).clamp(0.02, 1.0),
    mean: ((diag?.gtmMean ?? 0.25) * statScale).clamp(0.0, 1.0),
    p95Pre: ((diag?.gtmP95Pre ?? 0.50) * statScale).clamp(0.02, 1.0),
    shadow10: diag?.gtmShadow10 ?? 0.05,
    stdev: diag?.gtmStdev ?? 0.15,
  );
}

String _v4(double a, double b, double c, double d) =>
    'vec4(${_f(a)}, ${_f(b)}, ${_f(c)}, ${_f(d)})';

String _buildEvalGtmGlsl(List<double> gtmLut, bool hasGtm) {
  if (!hasGtm) {
    return '''
float evalGtm(float x) {
    return x;
}''';
  }
  // 16-segment perceptual sqrt(x) piecewise-linear curve expressed as 4 branch-free SIMD vec4
  // ReLU hinges: zero arrays, zero if/else branches, <0.25 LSB accuracy, ~30x faster D3DCompile.
  const segments = 16;
  final knots = List<double>.generate(segments + 1, (k) {
    final p = k / segments;
    return evalLut65(gtmLut, p * p);
  });
  final d = List<double>.generate(segments, (k) => knots[k + 1] - knots[k]);
  return '''
const float kGtmY0 = ${_f(knots[0])};
const vec4 kGtmD0 = ${_v4(d[0], d[1], d[2], d[3])};
const vec4 kGtmD1 = ${_v4(d[4], d[5], d[6], d[7])};
const vec4 kGtmD2 = ${_v4(d[8], d[9], d[10], d[11])};
const vec4 kGtmD3 = ${_v4(d[12], d[13], d[14], d[15])};

float evalGtm(float x) {
    float t = sqrt(clamp(x, 0.0, 1.0)) * 16.0;
    float y = kGtmY0
        + dot(kGtmD0, clamp(vec4(t) - vec4(0.0, 1.0, 2.0, 3.0), 0.0, 1.0))
        + dot(kGtmD1, clamp(vec4(t) - vec4(4.0, 5.0, 6.0, 7.0), 0.0, 1.0))
        + dot(kGtmD2, clamp(vec4(t) - vec4(8.0, 9.0, 10.0, 11.0), 0.0, 1.0))
        + dot(kGtmD3, clamp(vec4(t) - vec4(12.0, 13.0, 14.0, 15.0), 0.0, 1.0));
    return clamp(y, 0.0, 1.0) + max(0.0, x - 1.0);
}''';
}

// Generates an mpv GLSL user shader (//!HOOK MAIN) compatible with GLSL ES 1.00 (ANGLE GLES 2.0)
// and desktop OpenGL, executing the 6-stage linear-light Micro-ISP pipeline on GPU.
String? buildLiveMpvMicroIspShader({
  required bool enableIsp,
  required MicroIspParams params,
  MediaDiagnostics? diagnostics,
  bool? renderedEnableIsp,
  MicroIspParams? renderedParams,
}) {
  final isDelta = renderedParams != null;
  final renOn = renderedEnableIsp ?? true;
  if (!isDelta && !enableIsp) return null;

  final isDarkfield = diagnostics?.isDarkfield ?? (params.preset == 3);
  final vignetteDrop = (diagnostics?.vignetteDrop ?? 0.18).clamp(0.06, 0.45);

  List<double> wbMat;
  double expGain;
  List<double> gtmLut;
  double dpcTh;
  double lscGain;
  double cacStr;
  double shadows;
  double highlights;
  double clarity;
  double pseudoStr;
  double lumaNr;
  double chromaNr;
  double vibrance;
  double saturation;
  double blackFloorLin;
  int stainMode;

  if (isDelta) {
    final curWb = enableIsp ? _effectiveWbMat(params, diagnostics) : kIdentityMat3;
    final renWb = renOn ? _effectiveWbMat(renderedParams, diagnostics) : kIdentityMat3;
    wbMat = mulMat3(curWb, invertMat3(renWb));

    final curExp = enableIsp ? _effectiveExpGain(params, diagnostics) : 1.0;
    final renExp = renOn ? _effectiveExpGain(renderedParams, diagnostics) : 1.0;
    expGain = (curExp / math.max(0.05, renExp)).clamp(0.1, 8.0);

    final curLut = enableIsp
        ? _effectiveGtmLut(params, diagnostics)
        : List<double>.generate(kDartGtmLutSize + 1, (i) => i / kDartGtmLutSize);
    final renLut = renOn
        ? _effectiveGtmLut(renderedParams, diagnostics)
        : List<double>.generate(kDartGtmLutSize + 1, (i) => i / kDartGtmLutSize);
    gtmLut = composeDeltaGtmLut65(curLut, renLut);

    dpcTh = (enableIsp && params.enableDpc && !(renOn && renderedParams.enableDpc)) ? 0.08 : 0.0;
    final curLsc = (enableIsp && !isDarkfield) ? params.lscStrength.clamp(0.0, 1.0) : 0.0;
    final renLsc = (renOn && !isDarkfield) ? renderedParams.lscStrength.clamp(0.0, 1.0) : 0.0;
    lscGain = ((curLsc - renLsc) * vignetteDrop * 1.45).clamp(-0.6, 0.8);

    final curCac = enableIsp ? params.cacFringeStrength.clamp(0.0, 1.0) : 0.0;
    final renCac = renOn ? renderedParams.cacFringeStrength.clamp(0.0, 1.0) : 0.0;
    cacStr = math.max(0.0, curCac - renCac);

    final curSh = enableIsp ? params.shadows.clamp(-100.0, 100.0) : 0.0;
    final renSh = renOn ? renderedParams.shadows.clamp(-100.0, 100.0) : 0.0;
    shadows = (curSh - renSh).clamp(-100.0, 100.0);

    final curHl = enableIsp ? params.highlights.clamp(-100.0, 100.0) : 0.0;
    final renHl = renOn ? renderedParams.highlights.clamp(-100.0, 100.0) : 0.0;
    highlights = (curHl - renHl).clamp(-100.0, 100.0);

    final curCl = enableIsp ? params.clarity.clamp(-100.0, 100.0) : 0.0;
    final renCl = renOn ? renderedParams.clarity.clamp(-100.0, 100.0) : 0.0;
    clarity = (curCl - renCl).clamp(-100.0, 100.0);

    final curPh = (enableIsp && params.enablePseudoPhase) ? 1.0 : 0.0;
    final renPh = (renOn && renderedParams.enablePseudoPhase) ? 1.0 : 0.0;
    pseudoStr = math.max(0.0, curPh - renPh);

    final curLnr = enableIsp ? params.lumaDenoiseStrength.clamp(0.0, 1.0) : 0.0;
    final renLnr = renOn ? renderedParams.lumaDenoiseStrength.clamp(0.0, 1.0) : 0.0;
    lumaNr = math.max(0.0, curLnr - renLnr);

    final curCnr = enableIsp ? params.chromaDenoiseStrength.clamp(0.0, 1.0) : 0.0;
    final renCnr = renOn ? renderedParams.chromaDenoiseStrength.clamp(0.0, 1.0) : 0.0;
    chromaNr = math.max(0.0, curCnr - renCnr);

    final curVib = enableIsp ? params.vibrance.clamp(-100.0, 100.0) : 0.0;
    final renVib = renOn ? renderedParams.vibrance.clamp(-100.0, 100.0) : 0.0;
    vibrance = (curVib - renVib).clamp(-100.0, 100.0);

    final curSatG = enableIsp ? (1.0 + params.saturation.clamp(-100.0, 100.0) * 0.01) : 1.0;
    final renSatG =
        renOn ? (1.0 + renderedParams.saturation.clamp(-100.0, 100.0) * 0.01) : 1.0;
    saturation = renSatG <= 1e-3
        ? (curSatG - 1.0) * 100.0
        : (((curSatG / renSatG) - 1.0) * 100.0).clamp(-100.0, 120.0);

    final curFl = (enableIsp && params.enableDarkfieldBlackFloor)
        ? params.darkfieldBlackFloor.clamp(0.002, 0.20)
        : 0.0;
    final renFl = (renOn && renderedParams.enableDarkfieldBlackFloor)
        ? renderedParams.darkfieldBlackFloor.clamp(0.002, 0.20)
        : 0.0;
    blackFloorLin = math.max(0.0, curFl - renFl) * 0.35;

    final curStain = enableIsp ? _stainModeForPreset(params.preset) : 0;
    final renStain = renOn ? _stainModeForPreset(renderedParams.preset) : 0;
    stainMode = (curStain != renStain) ? curStain : 0;
  } else {
    wbMat = _effectiveWbMat(params, diagnostics);
    expGain = _effectiveExpGain(params, diagnostics);
    gtmLut = _effectiveGtmLut(params, diagnostics);
    dpcTh = params.enableDpc ? (params.preset == 3 ? 0.055 : 0.08) : 0.0;
    lscGain = isDarkfield ? 0.0 : params.lscStrength.clamp(0.0, 1.0) * vignetteDrop * 1.45;
    cacStr = params.cacFringeStrength.clamp(0.0, 1.0);
    shadows = params.shadows.clamp(-100.0, 100.0);
    highlights = params.highlights.clamp(-100.0, 100.0);
    clarity = params.clarity.clamp(-100.0, 100.0);
    pseudoStr = params.enablePseudoPhase ? 1.0 : 0.0;
    lumaNr = params.lumaDenoiseStrength.clamp(0.0, 1.0);
    chromaNr = params.chromaDenoiseStrength.clamp(0.0, 1.0);
    vibrance = params.vibrance.clamp(-100.0, 100.0);
    saturation = params.saturation.clamp(-100.0, 100.0);
    blackFloorLin = params.enableDarkfieldBlackFloor
        ? params.darkfieldBlackFloor.clamp(0.002, 0.20) * 0.35
        : 0.0;
    stainMode = _stainModeForPreset(params.preset);
  }

  final hasGtm = !isIdentityLut65(gtmLut);
  final neutral = isIdentityMat3(wbMat) &&
      (expGain - 1.0).abs() < 1e-3 &&
      !hasGtm &&
      dpcTh < 1e-4 &&
      lscGain.abs() < 1e-3 &&
      cacStr < 1e-3 &&
      shadows.abs() < 0.1 &&
      highlights.abs() < 0.1 &&
      clarity.abs() < 0.1 &&
      pseudoStr < 1e-3 &&
      lumaNr < 1e-3 &&
      chromaNr < 1e-3 &&
      vibrance.abs() < 0.1 &&
      saturation.abs() < 0.1 &&
      blackFloorLin < 1e-4 &&
      stainMode == 0;
  if (neutral) return null;

  final evalGtmGlsl = _buildEvalGtmGlsl(gtmLut, hasGtm);
  final sNorm = shadows * 0.01;
  final hNorm = highlights * 0.01;
  final invertGfp = isDarkfield ? 0.0 : 1.0;
  final needNeighbors4 = dpcTh > 1e-3 ||
      cacStr > 1e-3 ||
      sNorm.abs() > 1e-3 ||
      hNorm.abs() > 1e-3 ||
      clarity.abs() > 0.1 ||
      lumaNr > 1e-3 ||
      pseudoStr > 1e-3 ||
      chromaNr > 1e-3 ||
      stainMode > 0;
  final needWide8 =
      sNorm.abs() > 1e-3 || hNorm.abs() > 1e-3 || clarity.abs() > 0.1 || stainMode == 1;

  return '''
//!HOOK MAIN
//!BIND HOOKED
//!DESC OpenScopy Linear Micro-ISP

const float kDpcTh = ${_f(dpcTh)};
const float kLscGain = ${_f(lscGain)};
const float kCacStr = ${_f(cacStr)};
const vec3 kWbRowR = vec3(${_f(wbMat[0])}, ${_f(wbMat[1])}, ${_f(wbMat[2])});
const vec3 kWbRowG = vec3(${_f(wbMat[3])}, ${_f(wbMat[4])}, ${_f(wbMat[5])});
const vec3 kWbRowB = vec3(${_f(wbMat[6])}, ${_f(wbMat[7])}, ${_f(wbMat[8])});
const vec3 kWbLuma = 0.2126 * kWbRowR + 0.7152 * kWbRowG + 0.0722 * kWbRowB;
const float kExpGain = ${_f(expGain)};
const int kHasGtm = ${hasGtm ? 1 : 0};
const float kSNorm = ${_f(sNorm)};
const float kHNorm = ${_f(hNorm)};
const float kClarity = ${_f(clarity)};
const float kPseudoStr = ${_f(pseudoStr)};
const float kLumaNr = ${_f(lumaNr)};
const float kChromaNr = ${_f(chromaNr)};
const float kVibrance = ${_f(vibrance)};
const float kSaturation = ${_f(saturation)};
const float kBlackFloorLin = ${_f(blackFloorLin)};
const float kStainMode = ${_f(stainMode.toDouble())};
const float kInvertGfp = ${_f(invertGfp)};

float luma709(vec3 linRgb) {
    return dot(linRgb, vec3(0.2126, 0.7152, 0.0722));
}

float srgbChToLin(float c) {
    c = max(c, 0.0);
    return (c <= 0.04045) ? (c / 12.92) : pow((c + 0.055) / 1.055, 2.4);
}

vec3 srgbToLin(vec3 c) {
    return vec3(srgbChToLin(c.r), srgbChToLin(c.g), srgbChToLin(c.b));
}

vec3 fastSrgbToLin(vec3 c) {
    c = max(c, vec3(0.0));
    return c * c * (vec3(0.715) + vec3(0.285) * c);
}

float linChToSrgb(float l) {
    l = clamp(l, 0.0, 1.0);
    return (l <= 0.0031308) ? (12.92 * l) : (1.055 * pow(l, 1.0 / 2.4) - 0.055);
}

vec3 linToSrgb(vec3 l) {
    return vec3(linChToSrgb(l.r), linChToSrgb(l.g), linChToSrgb(l.b));
}

$evalGtmGlsl

float lscFactor(vec2 uv) {
    if (abs(kLscGain) <= 0.001) return 1.0;
    vec2 d = (uv - vec2(0.5)) * 2.0;
    float r2 = clamp(dot(d, d) * 0.5, 0.0, 1.0);
    return max(0.2, 1.0 + kLscGain * r2);
}

vec3 applyStage2And4(vec3 lin, float lsc) {
    lin *= lsc;
    vec3 w = max(vec3(0.0), vec3(dot(kWbRowR, lin), dot(kWbRowG, lin), dot(kWbRowB, lin)) * kExpGain);
    if (kHasGtm != 0) {
        w = vec3(evalGtm(w.r), evalGtm(w.g), evalGtm(w.b));
    }
    return w;
}

float tapScalarLuma(vec2 off, float lsc) {
    vec3 lin = fastSrgbToLin(HOOKED_texOff(off).rgb) * lsc;
    float yw = max(0.0, dot(kWbLuma, lin) * kExpGain);
    return (kHasGtm != 0) ? evalGtm(yw) : yw;
}

vec2 accumTap(vec2 accSum, float v, float center, float invSig2) {
    float dv = v - center;
    float wb = exp(-dv * dv * invSig2);
    return accSum + vec2(wb * v, wb);
}

float remapPerceptualBase(float pBase, float sNorm, float hNorm) {
    float pb = clamp(pBase, 0.0, 1.0);
    float om = 1.0 - pb;
    float ws = pb * om * om * om;
    float deltaS = ((sNorm >= 0.0) ? (1.35 * sNorm) : (0.78 * sNorm)) * ws;
    float p3 = pb * pb * pb;
    float deltaH = (hNorm >= 0.0)
        ? (0.85 * hNorm * p3 * om)
        : (hNorm * (0.85 * p3 * om + 0.16 * p3 * pb));
    float headroom = 0.0;
    if (pBase > 1.0) {
        float hComp = (hNorm < 0.0) ? (1.0 + 0.65 * hNorm) : 1.0;
        headroom = (pBase - 1.0) * hComp;
    }
    return max(0.0, pb + deltaS + deltaH + headroom);
}

vec4 hook() {
    vec4 orig = HOOKED_tex(HOOKED_pos);
    vec3 c0 = srgbToLin(orig.rgb);
    float lsc = lscFactor(HOOKED_pos);
${needNeighbors4 ? '''
    vec3 cl = fastSrgbToLin(HOOKED_texOff(vec2(-1.0, 0.0)).rgb);
    vec3 cr = fastSrgbToLin(HOOKED_texOff(vec2(1.0, 0.0)).rgb);
    vec3 cu = fastSrgbToLin(HOOKED_texOff(vec2(0.0, -1.0)).rgb);
    vec3 cd = fastSrgbToLin(HOOKED_texOff(vec2(0.0, 1.0)).rgb);
''' : ''}
${dpcTh > 1e-3 ? '''
    {
        vec3 mn = min(min(cl, cr), min(cu, cd));
        vec3 mx = max(max(cl, cr), max(cu, cd));
        vec3 gh = abs(cl - cr);
        vec3 gv = abs(cu - cd);
        vec3 repl = mix(0.5 * (cl + cr), 0.5 * (cu + cd), step(gv, gh));
        vec3 isSpike = max(step(mx + vec3(kDpcTh), c0), step(c0, mn - vec3(kDpcTh)));
        c0 = mix(c0, repl, isSpike);
    }
''' : ''}
${cacStr > 1e-3 ? '''
    {
        float gmag = abs(cr.g - cl.g) + abs(cd.g - cu.g);
        float wEdge = clamp((gmag - 0.04) / 0.16, 0.0, 1.0) * kCacStr;
        if (wEdge > 0.001) {
            float avgDr = 0.25 * ((cl.r - cl.g) + (cr.r - cr.g) + (cu.r - cu.g) + (cd.r - cd.g));
            float avgDb = 0.25 * ((cl.b - cl.g) + (cr.b - cr.g) + (cu.b - cu.g) + (cd.b - cd.g));
            c0.r = max(0.0, mix(c0.r, c0.g + avgDr, wEdge));
            c0.b = max(0.0, mix(c0.b, c0.g + avgDb, wEdge));
        }
    }
''' : ''}
    vec3 rgb = applyStage2And4(c0, lsc);
    float lum = max(0.0, luma709(rgb));
    float lBaseWide = lum;
    float edgeMag = 0.0;

${(sNorm.abs() > 1e-3 || hNorm.abs() > 1e-3 || clarity.abs() > 0.1 || lumaNr > 1e-3 || pseudoStr > 1e-3 || chromaNr > 1e-3 || stainMode == 1) ? '''
    {
        float yl = (kHasGtm != 0) ? evalGtm(max(0.0, dot(kWbLuma, cl * lsc) * kExpGain)) : max(0.0, dot(kWbLuma, cl * lsc) * kExpGain);
        float yr = (kHasGtm != 0) ? evalGtm(max(0.0, dot(kWbLuma, cr * lsc) * kExpGain)) : max(0.0, dot(kWbLuma, cr * lsc) * kExpGain);
        float yu = (kHasGtm != 0) ? evalGtm(max(0.0, dot(kWbLuma, cu * lsc) * kExpGain)) : max(0.0, dot(kWbLuma, cu * lsc) * kExpGain);
        float yd = (kHasGtm != 0) ? evalGtm(max(0.0, dot(kWbLuma, cd * lsc) * kExpGain)) : max(0.0, dot(kWbLuma, cd * lsc) * kExpGain);
        edgeMag = abs(yr - yl) + abs(yd - yu);

        float sigF = 0.025 + 0.095 * kLumaNr;
        float invSigF2 = 1.0 / max(sigF * sigF, 0.0003);
        float wl = exp(-(yl - lum) * (yl - lum) * invSigF2);
        float wr = exp(-(yr - lum) * (yr - lum) * invSigF2);
        float wu = exp(-(yu - lum) * (yu - lum) * invSigF2);
        float wd = exp(-(yd - lum) * (yd - lum) * invSigF2);
        float wSum = 1.0 + wl + wr + wu + wd;
        float lFine = max(0.0, (lum + wl * yl + wr * yr + wu * yu + wd * yd) / wSum);

        float lBase = lFine;
        ${needWide8 ? '''
        {
            float m1 = tapScalarLuma(vec2(-5.0, -5.0), lsc);
            float m2 = tapScalarLuma(vec2(5.0, -5.0), lsc);
            float m3 = tapScalarLuma(vec2(-5.0, 5.0), lsc);
            float m4 = tapScalarLuma(vec2(5.0, 5.0), lsc);
            float f1 = tapScalarLuma(vec2(-16.0, 0.0), lsc);
            float f2 = tapScalarLuma(vec2(16.0, 0.0), lsc);
            float f3 = tapScalarLuma(vec2(0.0, -16.0), lsc);
            float f4 = tapScalarLuma(vec2(0.0, 16.0), lsc);
            float invSigB2 = 1.0 / 0.045;
            vec2 bAccSum = vec2(lFine, 1.0);
            bAccSum = accumTap(bAccSum, m1, lFine, invSigB2);
            bAccSum = accumTap(bAccSum, m2, lFine, invSigB2);
            bAccSum = accumTap(bAccSum, m3, lFine, invSigB2);
            bAccSum = accumTap(bAccSum, m4, lFine, invSigB2);
            bAccSum = accumTap(bAccSum, f1, lFine, invSigB2);
            bAccSum = accumTap(bAccSum, f2, lFine, invSigB2);
            bAccSum = accumTap(bAccSum, f3, lFine, invSigB2);
            bAccSum = accumTap(bAccSum, f4, lFine, invSigB2);
            lBase = max(0.0, bAccSum.x / bAccSum.y);
            lBaseWide = 0.125 * (m1 + m2 + m3 + m4 + f1 + f2 + f3 + f4);
        }
        ''' : ''}

        float pLum = sqrt(lum);
        float pFine = sqrt(lFine);
        float pBase = sqrt(lBase);

        float dz = 0.010 + 0.036 * kLumaNr;
        float dFine = pLum - pFine;
        if (kLumaNr > 0.001) {
            float nrKeep = 1.0 - 0.94 * kLumaNr;
            float tNr = clamp((abs(dFine) - dz) / max(dz, 0.001), 0.0, 1.0);
            dFine *= mix(nrKeep, 1.0, tNr);
        }

        float dMid = pFine - pBase;
        if (kClarity > 0.1) {
            float gate = (kLumaNr > 0.001) ? clamp((abs(dMid) - 0.55 * dz) / max(0.65 * dz, 0.001), 0.0, 1.0) : 1.0;
            float pbC = clamp(pBase, 0.0, 1.0);
            float cap = 0.15 * clamp(4.0 * pbC * (1.0 - pbC), 0.18, 1.0);
            float boost = dMid * (kClarity * 0.01 * 1.15) * gate;
            float eb = exp(2.0 * clamp(boost / max(cap, 1e-4), -10.0, 10.0));
            dMid += cap * ((eb - 1.0) / (eb + 1.0));
        } else if (kClarity < -0.1) {
            dMid *= (1.0 + (kClarity * 0.01) * 0.72);
        }

        if (abs(kSNorm) > 1e-3 || abs(kHNorm) > 1e-3) {
            pBase = remapPerceptualBase(pBase, kSNorm, kHNorm);
        }

        float relP = (kPseudoStr > 0.001) ? clamp((yr - yl + yd - yu) * 0.15, -0.045, 0.045) * kPseudoStr : 0.0;
        float pOut = max(0.0, pBase + dMid + dFine + relP);
        float lOut = pOut * pOut;
        float ratio = (lum > 1e-6) ? (lOut / lum) : 1.0;
        rgb *= ratio;
        if (ratio > 1.0) {
            float maxCh = max(rgb.r, max(rgb.g, rgb.b));
            float tgt = min(lOut, 1.0);
            if (maxCh > 1.0 && tgt < 1.0 && maxCh - tgt > 1e-6) {
                float t = clamp((maxCh - 1.0) / (maxCh - tgt), 0.0, 1.0);
                rgb = mix(rgb, vec3(tgt), t);
            }
        }

        ${chromaNr > 1e-3 ? '''
        {
            vec3 tl = max(vec3(0.0), vec3(dot(kWbRowR, cl * lsc), dot(kWbRowG, cl * lsc), dot(kWbRowB, cl * lsc)) * kExpGain);
            vec3 tr = max(vec3(0.0), vec3(dot(kWbRowR, cr * lsc), dot(kWbRowG, cr * lsc), dot(kWbRowB, cr * lsc)) * kExpGain);
            vec3 tu = max(vec3(0.0), vec3(dot(kWbRowR, cu * lsc), dot(kWbRowG, cu * lsc), dot(kWbRowB, cu * lsc)) * kExpGain);
            vec3 td = max(vec3(0.0), vec3(dot(kWbRowR, cd * lsc), dot(kWbRowG, cd * lsc), dot(kWbRowB, cd * lsc)) * kExpGain);
            float ytl = luma709(tl), ytr = luma709(tr), ytu = luma709(tu), ytd = luma709(td);
            float yCur = luma709(rgb);
            float drAvg = ((rgb.r - yCur) + wl * (tl.r - ytl) + wr * (tr.r - ytr) + wu * (tu.r - ytu) + wd * (td.r - ytd)) / wSum;
            float dbAvg = ((rgb.b - yCur) + wl * (tl.b - ytl) + wr * (tr.b - ytr) + wu * (tu.b - ytu) + wd * (td.b - ytd)) / wSum;
            float drNew = mix(rgb.r - yCur, drAvg, kChromaNr);
            float dbNew = mix(rgb.b - yCur, dbAvg, kChromaNr);
            rgb.r = max(0.0, yCur + drNew);
            rgb.b = max(0.0, yCur + dbNew);
            rgb.g = max(0.0, (yCur - 0.2126 * rgb.r - 0.0722 * rgb.b) / 0.7152);
        }
        ''' : ''}
    }
''' : ''}

    if (kBlackFloorLin > 1e-4) {
        float yCur = luma709(rgb);
        if (yCur < kBlackFloorLin) {
            float st = smoothstep(0.0, kBlackFloorLin, yCur);
            rgb *= st;
        }
    }

    if (abs(kVibrance) > 0.1 || abs(kSaturation) > 0.1) {
        float yCur = luma709(rgb);
        float maxCh = max(rgb.r, max(rgb.g, rgb.b));
        float minCh = min(rgb.r, min(rgb.g, rgb.b));
        float curSat = (maxCh > 1e-4) ? clamp((maxCh - minCh) / maxCh, 0.0, 1.0) : 0.0;
        float vibScale = 1.0 + (kVibrance * 0.01) * (1.0 - curSat);
        float satScale = max(0.0, 1.0 + kSaturation * 0.01);
        float total = max(0.0, vibScale * satScale);
        rgb = max(vec3(0.0), vec3(yCur) + (rgb - vec3(yCur)) * total);
        if (total > 1.0) {
            float maxOut = max(rgb.r, max(rgb.g, rgb.b));
            float tgt = min(yCur, 1.0);
            if (maxOut > 1.0 && tgt < 1.0 && maxOut - tgt > 1e-6) {
                float t = clamp((maxOut - 1.0) / (maxOut - tgt), 0.0, 1.0);
                rgb = mix(rgb, vec3(tgt), t);
            }
        }
    }

    vec3 outSrgb = linToSrgb(rgb);
    if (kStainMode > 0.5 && kStainMode < 1.5) {
        float yS = dot(outSrgb, vec3(0.299, 0.587, 0.114));
        float yW = linChToSrgb(lBaseWide);
        float localDark = clamp((yW - yS) / 0.28, 0.0, 1.0);
        float edgeGlow = clamp(edgeMag / 0.28, 0.0, 1.0);
        float spec = clamp(0.65 * localDark + 0.85 * edgeGlow, 0.0, 1.0);
        float bgW = 1.0 - spec;
        outSrgb = clamp(vec3(
            bgW * (0.03 + 0.06 * yS) + spec * (0.85 + 0.15 * edgeGlow),
            bgW * (0.06 + 0.20 * yS) + spec * (0.62 + 0.25 * edgeGlow),
            bgW * (0.18 + 0.62 * yS) + spec * 0.14
        ), vec3(0.0), vec3(1.0));
    } else if (kStainMode >= 1.5) {
        float yS = dot(outSrgb, vec3(0.299, 0.587, 0.114));
        float v = kInvertGfp > 0.5 ? clamp((0.82 - yS) * 1.35, 0.0, 1.0) : yS;
        outSrgb = clamp(vec3(v * v * 0.35, pow(max(v, 1e-5), 0.85), v * 0.18), vec3(0.0), vec3(1.0));
    }

    return vec4(outSrgb, orig.a);
}
''';
}
