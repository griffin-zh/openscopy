import 'dart:math' as math;

import '../ffi/openscopy_engine.dart';
import '../models/triage_models.dart';

String _f(double v) => v.toStringAsFixed(5);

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

int _stainModeForPreset(int preset) {
  if (preset == 4) return 1; // Virtual Rheinberg
  if (preset == 5) return 2; // Virtual GFP
  return 0;
}

// Generates a compact mpv GLSL user shader (//!HOOK MAIN) implementing all 6 Micro-ISP stages
// on GPU during live video playback. Returns null when ISP is bypassed or strictly neutral.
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

  double linR, linG, linB;
  double dpcTh;
  double lscGain;
  double cacStr;
  double ldciW;
  double texStr;
  double pseudoStr;
  double lumaNr;
  double chromaNr;
  double satGain;
  double blackFloorLim;
  int stainMode;

  if (isDelta) {
    final curLin = enableIsp ? _linearRgbGains(params, diagnostics) : (r: 1.0, g: 1.0, b: 1.0);
    final renLin =
        renOn ? _linearRgbGains(renderedParams, diagnostics) : (r: 1.0, g: 1.0, b: 1.0);
    linR = (curLin.r / renLin.r).clamp(0.1, 6.0);
    linG = (curLin.g / renLin.g).clamp(0.1, 6.0);
    linB = (curLin.b / renLin.b).clamp(0.1, 6.0);

    dpcTh = (enableIsp && params.enableDpc && !(renOn && renderedParams.enableDpc)) ? 0.08 : 0.0;
    final curLsc = (enableIsp && !isDarkfield) ? params.lscStrength.clamp(0.0, 1.0) : 0.0;
    final renLsc = (renOn && !isDarkfield) ? renderedParams.lscStrength.clamp(0.0, 1.0) : 0.0;
    lscGain = ((curLsc - renLsc) * vignetteDrop * 1.45).clamp(-0.6, 0.8);

    final curCac = enableIsp ? params.cacFringeStrength.clamp(0.0, 1.0) : 0.0;
    final renCac = renOn ? renderedParams.cacFringeStrength.clamp(0.0, 1.0) : 0.0;
    cacStr = math.max(0.0, curCac - renCac);

    final curLdci = enableIsp ? params.ldciStrength.clamp(0.0, 0.85) : 0.0;
    final renLdci = renOn ? renderedParams.ldciStrength.clamp(0.0, 0.85) : 0.0;
    ldciW = (curLdci - renLdci).clamp(-0.85, 0.85);

    final curTex = enableIsp ? params.textureStrength.clamp(0.0, 1.0) : 0.0;
    final renTex = renOn ? renderedParams.textureStrength.clamp(0.0, 1.0) : 0.0;
    texStr = (curTex - renTex).clamp(-0.9, 1.2);

    final curPh = (enableIsp && params.enablePseudoPhase) ? 1.0 : 0.0;
    final renPh = (renOn && renderedParams.enablePseudoPhase) ? 1.0 : 0.0;
    pseudoStr = math.max(0.0, curPh - renPh);

    final curLnr = enableIsp ? params.lumaDenoiseStrength.clamp(0.0, 1.0) : 0.0;
    final renLnr = renOn ? renderedParams.lumaDenoiseStrength.clamp(0.0, 1.0) : 0.0;
    lumaNr = math.max(0.0, curLnr - renLnr);

    final curCnr = enableIsp ? params.chromaDenoiseStrength.clamp(0.0, 1.0) : 0.0;
    final renCnr = renOn ? renderedParams.chromaDenoiseStrength.clamp(0.0, 1.0) : 0.0;
    chromaNr = math.max(0.0, curCnr - renCnr);

    final curSat = enableIsp ? params.saturationGain.clamp(0.5, 1.8) : 1.0;
    final renSat = renOn ? renderedParams.saturationGain.clamp(0.5, 1.8) : 1.0;
    satGain = (curSat / math.max(0.1, renSat)).clamp(0.35, 2.2);

    final curFl = (enableIsp && params.enableDarkfieldBlackFloor)
        ? params.darkfieldBlackFloor.clamp(0.0, 0.25)
        : 0.0;
    final renFl = (renOn && renderedParams.enableDarkfieldBlackFloor)
        ? renderedParams.darkfieldBlackFloor.clamp(0.0, 0.25)
        : 0.0;
    blackFloorLim = math.max(0.0, curFl - renFl) * 2.2;

    final curStain = enableIsp ? _stainModeForPreset(params.preset) : 0;
    final renStain = renOn ? _stainModeForPreset(renderedParams.preset) : 0;
    stainMode = (curStain != renStain) ? curStain : 0;
  } else {
    final lin = _linearRgbGains(params, diagnostics);
    linR = lin.r;
    linG = lin.g;
    linB = lin.b;
    dpcTh = params.enableDpc ? (params.preset == 3 ? 0.055 : 0.08) : 0.0;
    lscGain = isDarkfield ? 0.0 : params.lscStrength.clamp(0.0, 1.0) * vignetteDrop * 1.45;
    cacStr = params.cacFringeStrength.clamp(0.0, 1.0);
    pseudoStr = params.enablePseudoPhase ? 1.0 : 0.0;
    ldciW = (params.ldciStrength + (params.enablePseudoPhase ? 0.25 : 0.0)).clamp(0.0, 0.85);
    texStr = (params.textureStrength + (params.enablePseudoPhase ? 0.25 : 0.0)).clamp(0.0, 1.35);
    lumaNr = params.lumaDenoiseStrength.clamp(0.0, 1.0);
    chromaNr = params.chromaDenoiseStrength.clamp(0.0, 1.0);
    satGain = params.saturationGain.clamp(0.5, 1.8);
    blackFloorLim =
        params.enableDarkfieldBlackFloor ? params.darkfieldBlackFloor.clamp(0.0, 0.25) * 2.2 : 0.0;
    stainMode = _stainModeForPreset(params.preset);
  }

  final neutral = (linR - 1.0).abs() < 1e-3 &&
      (linG - 1.0).abs() < 1e-3 &&
      (linB - 1.0).abs() < 1e-3 &&
      dpcTh < 1e-4 &&
      lscGain.abs() < 1e-3 &&
      cacStr < 1e-3 &&
      ldciW.abs() < 1e-3 &&
      texStr.abs() < 1e-3 &&
      pseudoStr < 1e-3 &&
      lumaNr < 1e-3 &&
      chromaNr < 1e-3 &&
      (satGain - 1.0).abs() < 1e-3 &&
      blackFloorLim < 1e-3 &&
      stainMode == 0;
  if (neutral) return null;

  final invertGfp = isDarkfield ? 0.0 : 1.0;

  return '''
//!HOOK MAIN
//!BIND HOOKED
//!DESC OpenScopy Live Micro-ISP

const float kDpcTh = ${_f(dpcTh)};
const float kLscGain = ${_f(lscGain)};
const float kCacStr = ${_f(cacStr)};
const vec3 kLinGain = vec3(${_f(linR)}, ${_f(linG)}, ${_f(linB)});
const float kLdciW = ${_f(ldciW)};
const float kTexStr = ${_f(texStr)};
const float kPseudoStr = ${_f(pseudoStr)};
const float kLumaNr = ${_f(lumaNr)};
const float kChromaNr = ${_f(chromaNr)};
const float kSatGain = ${_f(satGain)};
const float kBlackLim = ${_f(blackFloorLim)};
const float kStainMode = ${_f(stainMode.toDouble())};
const float kInvertGfp = ${_f(invertGfp)};

float luma(vec3 c) {
    return dot(c, vec3(0.299, 0.587, 0.114));
}

vec3 srgbToLin(vec3 c) {
    return pow(max(c, vec3(0.0)), vec3(2.2));
}

vec3 linToSrgbSoft(vec3 x) {
    // Soft-shoulder highlight rolloff matching C++ LinearRgb32FToSrgb8U.
    vec3 soft = vec3(
        x.r <= 0.85 ? x.r : 0.85 + 0.15 * (1.0 - exp(-(x.r - 0.85) / 0.15)),
        x.g <= 0.85 ? x.g : 0.85 + 0.15 * (1.0 - exp(-(x.g - 0.85) / 0.15)),
        x.b <= 0.85 ? x.b : 0.85 + 0.15 * (1.0 - exp(-(x.b - 0.85) / 0.15))
    );
    return pow(clamp(soft, vec3(0.0), vec3(1.0)), vec3(1.0 / 2.2));
}

vec3 applyLinearTone(vec3 srgb, vec2 uv) {
    vec3 lin = srgbToLin(srgb);
    if (abs(kLscGain) > 0.001) {
        vec2 d = (uv - vec2(0.5)) * 2.0;
        float r2 = clamp(dot(d, d) * 0.5, 0.0, 1.0);
        lin *= max(0.2, 1.0 + kLscGain * r2);
    }
    return linToSrgbSoft(lin * kLinGain);
}

vec4 hook() {
    vec4 orig = HOOKED_tex(HOOKED_pos);
    vec3 c0 = orig.rgb;
    vec3 cl = HOOKED_texOff(vec2(-1.0, 0.0)).rgb;
    vec3 cr = HOOKED_texOff(vec2(1.0, 0.0)).rgb;
    vec3 cu = HOOKED_texOff(vec2(0.0, -1.0)).rgb;
    vec3 cd = HOOKED_texOff(vec2(0.0, 1.0)).rgb;

    // Stage 1: isolated hot/dead pixel guard preserving 1px flagella.
    if (kDpcTh > 0.001) {
        vec3 mn = min(min(cl, cr), min(cu, cd));
        vec3 mx = max(max(cl, cr), max(cu, cd));
        vec3 gh = abs(cl - cr);
        vec3 gv = abs(cu - cd);
        vec3 repl = mix(0.5 * (cl + cr), 0.5 * (cu + cd), step(gv, gh));
        vec3 isSpike = max(step(mx + vec3(kDpcTh), c0), step(c0, mn - vec3(kDpcTh)));
        c0 = mix(c0, repl, isSpike);
    }

    // Stage 3: edge-gated axial chromatic fringe suppression.
    if (kCacStr > 0.001) {
        float gmag = abs(cr.g - cl.g) + abs(cd.g - cu.g);
        float wEdge = clamp((gmag - 0.06) / 0.20, 0.0, 1.0) * kCacStr;
        if (wEdge > 0.001) {
            float avgDr = 0.25 * ((cl.r - cl.g) + (cr.r - cr.g) + (cu.r - cu.g) + (cd.r - cd.g));
            float avgDb = 0.25 * ((cl.b - cl.g) + (cr.b - cr.g) + (cu.b - cu.g) + (cd.b - cd.g));
            c0.r = max(0.0, mix(c0.r, c0.g + avgDr, wEdge));
            c0.b = max(0.0, mix(c0.b, c0.g + avgDb, wEdge));
        }
    }

    // Stage 2 & 4: LSC + Linear-RGB AE/AWB/EV/Temp/Tint.
    vec3 t0 = applyLinearTone(c0, HOOKED_pos);
    float y0 = luma(t0);
    float cb0 = (t0.b - y0) * 0.564;
    float cr0 = (t0.r - y0) * 0.713;

    // Stage 5: local dynamic contrast (LDCI), noise-gated texture sharpness, luma NR, pseudo-phase.
    float yOut = y0;
    float yWide = y0;
    float edgeMag = 0.0;
    if (abs(kLdciW) > 0.001 || abs(kTexStr) > 0.001 || kLumaNr > 0.001 ||
        kPseudoStr > 0.001 || kChromaNr > 0.001 || kStainMode > 0.5) {
        vec3 tl = applyLinearTone(cl, HOOKED_pos + vec2(-1.0, 0.0) * HOOKED_pt);
        vec3 tr = applyLinearTone(cr, HOOKED_pos + vec2(1.0, 0.0) * HOOKED_pt);
        vec3 tu = applyLinearTone(cu, HOOKED_pos + vec2(0.0, -1.0) * HOOKED_pt);
        vec3 td = applyLinearTone(cd, HOOKED_pos + vec2(0.0, 1.0) * HOOKED_pt);
        float yl = luma(tl);
        float yr = luma(tr);
        float yu = luma(tu);
        float yd = luma(td);
        edgeMag = abs(yr - yl) + abs(yd - yu);

        // Edge-preserving bilateral base for luma NR + noise-gated texture detail.
        float sig = 0.045 + 0.075 * kLumaNr;
        float invSig2 = 1.0 / max(sig * sig, 0.0004);
        float wl = exp(-(yl - y0) * (yl - y0) * invSig2);
        float wr = exp(-(yr - y0) * (yr - y0) * invSig2);
        float wu = exp(-(yu - y0) * (yu - y0) * invSig2);
        float wd = exp(-(yd - y0) * (yd - y0) * invSig2);
        float wSum = 1.0 + wl + wr + wu + wd;
        float yBase = (y0 + wl * yl + wr * yr + wu * yu + wd * yd) / wSum;

        // Wide neighborhood mean for local dynamic contrast (LDCI) and Rheinberg background.
        if (abs(kLdciW) > 0.001 || kStainMode > 0.5) {
            float w1 = luma(applyLinearTone(HOOKED_texOff(vec2(-6.0, -4.0)).rgb, HOOKED_pos));
            float w2 = luma(applyLinearTone(HOOKED_texOff(vec2(6.0, -4.0)).rgb, HOOKED_pos));
            float w3 = luma(applyLinearTone(HOOKED_texOff(vec2(-6.0, 4.0)).rgb, HOOKED_pos));
            float w4 = luma(applyLinearTone(HOOKED_texOff(vec2(6.0, 4.0)).rgb, HOOKED_pos));
            float w5 = luma(applyLinearTone(HOOKED_texOff(vec2(-24.0, 0.0)).rgb, HOOKED_pos));
            float w6 = luma(applyLinearTone(HOOKED_texOff(vec2(24.0, 0.0)).rgb, HOOKED_pos));
            float w7 = luma(applyLinearTone(HOOKED_texOff(vec2(0.0, -24.0)).rgb, HOOKED_pos));
            float w8 = luma(applyLinearTone(HOOKED_texOff(vec2(0.0, 24.0)).rgb, HOOKED_pos));
            yWide = 0.125 * (w1 + w2 + w3 + w4 + w5 + w6 + w7 + w8);
        }

        // Apply LDCI on base layer so highlights and shadows remain natural.
        float midWeight = clamp(1.0 - abs(yBase - 0.5) * 1.05, 0.28, 1.0);
        float yLdci = clamp(yBase + kLdciW * 1.10 * (yBase - yWide) * midWeight, 0.0, 1.0);

        // Noise-gated detail recomposition (attenuates flat noise, boosts cell-wall edges).
        float det = y0 - yBase;
        float dz = 0.012 + 0.018 * kLumaNr;
        float nrKeep = 1.0 - 0.85 * kLumaNr;
        float texGain = max(0.15, 1.0 + 1.65 * kTexStr);
        float tEdge = clamp((abs(det) - dz) / max(dz, 0.005), 0.0, 1.0);
        float effGain = mix(nrKeep, texGain, tEdge);
        float detEnh = clamp(det * effGain, -0.18, 0.18);

        yOut = yLdci + detEnh;
        if (kPseudoStr > 0.001) {
            float relief = clamp((yr - yl + yd - yu) * 0.34, -0.08, 0.08);
            yOut += kPseudoStr * relief;
        }
        yOut = clamp(yOut, 0.0, 1.0);

        // Stage 6a: edge-guided chroma denoise without blurring luma.
        if (kChromaNr > 0.001) {
            float cbl = (tl.b - yl) * 0.564;
            float cbr = (tr.b - yr) * 0.564;
            float cbu = (tu.b - yu) * 0.564;
            float cbd = (td.b - yd) * 0.564;
            float crl = (tl.r - yl) * 0.713;
            float crr = (tr.r - yr) * 0.713;
            float cru = (tu.r - yu) * 0.713;
            float crd = (td.r - yd) * 0.713;
            float cbAvg = (cb0 + wl * cbl + wr * cbr + wu * cbu + wd * cbd) / wSum;
            float crAvg = (cr0 + wl * crl + wr * crr + wu * cru + wd * crd) / wSum;
            cb0 = mix(cb0, cbAvg, kChromaNr);
            cr0 = mix(cr0, crAvg, kChromaNr);
        }
    }

    // Stage 6b & 6c: darkfield black floor gate + tapered saturation.
    if (kBlackLim > 0.001 && yOut < kBlackLim) {
        float st = smoothstep(0.0, kBlackLim, yOut);
        yOut *= st;
        cb0 *= st;
        cr0 *= st;
    }
    if (abs(kSatGain - 1.0) > 0.001) {
        float sw = clamp((yOut - 0.04) / 0.08, 0.0, 1.0) * clamp((0.98 - yOut) / 0.08, 0.0, 1.0);
        float effSat = 1.0 + sw * (kSatGain - 1.0);
        cb0 *= effSat;
        cr0 *= effSat;
    }

    vec3 outRgb = clamp(vec3(
        yOut + 1.403 * cr0,
        yOut - 0.344 * cb0 - 0.714 * cr0,
        yOut + 1.773 * cb0
    ), vec3(0.0), vec3(1.0));

    // Stage 6d: optional virtual optical staining LUTs (Rheinberg / GFP).
    if (kStainMode > 0.5 && kStainMode < 1.5) {
        float localDark = clamp((yWide - yOut) / 0.28, 0.0, 1.0);
        float edgeGlow = clamp(edgeMag / 0.42, 0.0, 1.0);
        float spec = clamp(0.65 * localDark + 0.85 * edgeGlow, 0.0, 1.0);
        float bgW = 1.0 - spec;
        outRgb = clamp(vec3(
            bgW * (0.03 + 0.06 * yOut) + spec * (0.85 + 0.15 * edgeGlow),
            bgW * (0.06 + 0.20 * yOut) + spec * (0.62 + 0.25 * edgeGlow),
            bgW * (0.18 + 0.62 * yOut) + spec * 0.14
        ), vec3(0.0), vec3(1.0));
    } else if (kStainMode >= 1.5) {
        float v = kInvertGfp > 0.5 ? clamp((0.82 - yOut) * 1.35, 0.0, 1.0) : yOut;
        outRgb = clamp(vec3(v * v * 0.35, pow(max(v, 0.0), 0.85), v * 0.18), vec3(0.0), vec3(1.0));
    }

    return vec4(outRgb, orig.a);
}
''';
}
