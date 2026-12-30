import 'dart:convert';
import 'dart:ui' show Offset;

import '../l10n/app_strings.dart';

enum ActionTier { recommended, available, locked }

ActionTier _parseTier(String? s) {
  switch (s) {
    case 'recommended':
      return ActionTier.recommended;
    case 'locked':
      return ActionTier.locked;
    default:
      return ActionTier.available;
  }
}

class ActionRecipe {
  const ActionRecipe({
    required this.actionId,
    required this.tier,
    required this.score,
    required this.titleZh,
    required this.reasonZh,
    required this.unlockTipZh,
    this.titleEn = '',
    this.reasonEn = '',
    this.unlockTipEn = '',
    required this.ispPreset,
    required this.autoCrop,
    required this.stabilize,
    required this.fusionMode,
    required this.timelapseMode,
    required this.timelapseStab,
  });

  final String actionId;
  final ActionTier tier;
  final int score;
  final String titleZh;
  final String reasonZh;
  final String unlockTipZh;
  final String titleEn;
  final String reasonEn;
  final String unlockTipEn;
  final String ispPreset;
  final bool autoCrop;
  final bool stabilize;
  final int fusionMode;
  final String timelapseMode;
  final String timelapseStab;

  String title(bool zh) => zh ? titleZh : (titleEn.isNotEmpty ? titleEn : titleZh);
  String reason(bool zh) => zh ? reasonZh : (reasonEn.isNotEmpty ? reasonEn : reasonZh);
  String unlockTip(bool zh) =>
      zh ? unlockTipZh : (unlockTipEn.isNotEmpty ? unlockTipEn : unlockTipZh);

  factory ActionRecipe.fromJson(Map<String, dynamic> j) {
    final p = (j['params'] as Map<String, dynamic>?) ?? const {};
    return ActionRecipe(
      actionId: j['action_id'] as String? ?? '',
      tier: _parseTier(j['tier'] as String?),
      score: (j['score'] as num?)?.toInt() ?? 0,
      titleZh: j['title_zh'] as String? ?? '',
      reasonZh: j['reason_zh'] as String? ?? '',
      unlockTipZh: j['unlock_tip_zh'] as String? ?? '',
      titleEn: j['title_en'] as String? ?? '',
      reasonEn: j['reason_en'] as String? ?? '',
      unlockTipEn: j['unlock_tip_en'] as String? ?? '',
      ispPreset: p['isp_preset'] as String? ?? 'brightfield',
      autoCrop: p['auto_crop'] as bool? ?? false,
      stabilize: p['stabilize'] as bool? ?? false,
      fusionMode: (p['fusion_mode'] as num?)?.toInt() ?? 0,
      timelapseMode: p['timelapse_mode'] as String? ?? 'window_avg',
      timelapseStab: p['timelapse_stab'] as String? ?? 'smooth',
    );
  }
}

class HealthWarning {
  const HealthWarning({
    required this.code,
    required this.titleZh,
    required this.tipZh,
    this.titleEn = '',
    this.tipEn = '',
  });

  final String code;
  final String titleZh;
  final String tipZh;
  final String titleEn;
  final String tipEn;

  String title(bool zh) {
    if (zh) return titleZh;
    if (titleEn.isNotEmpty) return titleEn;
    switch (code) {
      case 'low_sharpness':
        return 'Soft focus across footage (possible defocus)';
      case 'overexposed':
        return 'Clipped highlights (overexposed background)';
      case 'mostly_artifacts':
        return 'Mostly air bubbles or fibers detected';
      case 'uncalibrated':
        return 'Objective physical calibration not set';
      default:
        return titleZh;
    }
  }

  String tip(bool zh) {
    if (zh) return tipZh;
    if (tipEn.isNotEmpty) return tipEn;
    switch (code) {
      case 'low_sharpness':
        return 'Use coarse focus to locate the specimen, then turn fine focus slowly until edges crisp up.';
      case 'overexposed':
        return 'Lower LED brightness or camera exposure so brightfield background stays off-white.';
      case 'mostly_artifacts':
        return 'Lower the coverslip at a 45-degree angle onto the water drop to reduce air bubbles.';
      case 'uncalibrated':
        return 'OpenScopy never fabricates micrometer scale bars without calibration.';
      default:
        return tipZh;
    }
  }

  factory HealthWarning.fromJson(Map<String, dynamic> j) => HealthWarning(
        code: j['code'] as String? ?? '',
        titleZh: j['title_zh'] as String? ?? '',
        tipZh: j['tip_zh'] as String? ?? '',
        titleEn: j['title_en'] as String? ?? '',
        tipEn: j['tip_en'] as String? ?? '',
      );
}

class OrderedPipelinePlan {
  const OrderedPipelinePlan({
    this.autoCropEyepiece = false,
    this.reconMode = 'none',
    this.stackFusionMode = 0,
    this.stackMaxFrames = 20,
    this.timelapseMode = 'window_avg',
    this.timelapseStab = 'smooth',
    this.timelapseTargetSec = 10.0,
    this.enableVisualIsp = true,
    this.ispPreset = 'brightfield',
    this.enableAiRecognize = false,
    this.planSummaryZh = '',
    this.stepsZh = const [],
    this.planSummaryEn = '',
    this.stepsEn = const [],
  });

  final bool autoCropEyepiece;
  final String reconMode;
  final int stackFusionMode;
  final int stackMaxFrames;
  final String timelapseMode;
  final String timelapseStab;
  final double timelapseTargetSec;
  final bool enableVisualIsp;
  final String ispPreset;
  final bool enableAiRecognize;
  final String planSummaryZh;
  final List<String> stepsZh;
  final String planSummaryEn;
  final List<String> stepsEn;

  factory OrderedPipelinePlan.fromJson(Map<String, dynamic> j) => OrderedPipelinePlan(
        autoCropEyepiece: j['auto_crop_eyepiece'] as bool? ?? false,
        reconMode: j['recon_mode'] as String? ?? 'none',
        stackFusionMode: (j['stack_fusion_mode'] as num?)?.toInt() ?? 0,
        stackMaxFrames: (j['stack_max_frames'] as num?)?.toInt() ?? 20,
        timelapseMode: j['timelapse_mode'] as String? ?? 'window_avg',
        timelapseStab: j['timelapse_stab'] as String? ?? 'smooth',
        timelapseTargetSec: (j['timelapse_target_sec'] as num?)?.toDouble() ?? 10.0,
        enableVisualIsp: j['enable_visual_isp'] as bool? ?? true,
        ispPreset: j['isp_preset'] as String? ?? 'brightfield',
        enableAiRecognize: j['enable_ai_recognize'] as bool? ?? false,
        planSummaryZh: j['plan_summary_zh'] as String? ?? '',
        stepsZh:
            ((j['steps_zh'] as List<dynamic>?) ?? const []).map((e) => e.toString()).toList(),
        planSummaryEn: j['plan_summary_en'] as String? ?? '',
        stepsEn:
            ((j['steps_en'] as List<dynamic>?) ?? const []).map((e) => e.toString()).toList(),
      );
}

class DetectionBox {
  const DetectionBox({
    required this.x1Norm,
    required this.y1Norm,
    required this.x2Norm,
    required this.y2Norm,
    required this.predClass,
    required this.predZh,
    required this.conf,
    this.trackId = 0,
    this.majorPx = 0.0,
    this.minorPx = 0.0,
    this.angleDeg = 0.0,
    this.areaPx2 = 0.0,
    this.circularity = 0.0,
    this.sizeUm = 0.0,
    this.minorUm = 0.0,
    this.areaUm2 = 0.0,
    this.speedPxS = 0.0,
    this.meanSpeedPxS = 0.0,
    this.pathLenPx = 0.0,
    this.netDispPx = 0.0,
    this.linearity = 1.0,
    this.speedUmS = 0.0,
    this.meanSpeedUmS = 0.0,
    this.pathLenUm = 0.0,
    this.netDispUm = 0.0,
    this.coasting = false,
    this.trailNorm = const [],
  });

  final double x1Norm;
  final double y1Norm;
  final double x2Norm;
  final double y2Norm;
  final String predClass;
  final String predZh;
  final double conf;
  final int trackId;
  final double majorPx;
  final double minorPx;
  final double angleDeg;
  final double areaPx2;
  final double circularity;
  final double sizeUm;
  final double minorUm;
  final double areaUm2;
  final double speedPxS;
  final double meanSpeedPxS;
  final double pathLenPx;
  final double netDispPx;
  final double linearity;
  final double speedUmS;
  final double meanSpeedUmS;
  final double pathLenUm;
  final double netDispUm;
  final bool coasting;
  final List<Offset> trailNorm;

  String displayLabel(bool zh) =>
      zh ? (predZh.isNotEmpty ? predZh : predClass) : formatClassNameEn(predClass);

  factory DetectionBox.fromJson(Map<String, dynamic> j) {
    final bn = (j['bbox_norm'] as List<dynamic>?) ?? const [0, 0, 0, 0];
    return DetectionBox(
      x1Norm: bn.isNotEmpty ? (bn[0] as num).toDouble() : 0.0,
      y1Norm: bn.length > 1 ? (bn[1] as num).toDouble() : 0.0,
      x2Norm: bn.length > 2 ? (bn[2] as num).toDouble() : 0.0,
      y2Norm: bn.length > 3 ? (bn[3] as num).toDouble() : 0.0,
      predClass: j['pred_class'] as String? ?? '',
      predZh: (j['pred_zh'] as String?)?.isNotEmpty == true
          ? (j['pred_zh'] as String)
          : (j['pred_class'] as String? ?? ''),
      conf: (j['conf'] as num?)?.toDouble() ?? 0.0,
      trackId: (j['track_id'] as num?)?.toInt() ?? 0,
      majorPx: (j['major_px'] as num?)?.toDouble() ?? 0.0,
      minorPx: (j['minor_px'] as num?)?.toDouble() ?? 0.0,
      angleDeg: (j['angle_deg'] as num?)?.toDouble() ?? 0.0,
      areaPx2: (j['area_px2'] as num?)?.toDouble() ?? 0.0,
      circularity: (j['circularity'] as num?)?.toDouble() ?? 0.0,
      sizeUm: (j['size_um'] as num?)?.toDouble() ?? 0.0,
      minorUm: (j['minor_um'] as num?)?.toDouble() ?? 0.0,
      areaUm2: (j['area_um2'] as num?)?.toDouble() ?? 0.0,
      speedPxS: (j['speed_px_s'] as num?)?.toDouble() ?? 0.0,
      speedUmS: (j['speed_um_s'] as num?)?.toDouble() ?? 0.0,
    );
  }
}

class FrameDetectionEntry {
  const FrameDetectionEntry({
    required this.frameIndex,
    required this.tsMs,
    required this.boxes,
  });

  final int frameIndex;
  final double tsMs;
  final List<DetectionBox> boxes;

  factory FrameDetectionEntry.fromJson(Map<String, dynamic> j, double fallbackFps) {
    final fIdx = (j['frame'] as num?)?.toInt() ?? 1;
    final ts = (j['ts_ms'] as num?)?.toDouble() ??
        ((fIdx - 1) * 1000.0 / (fallbackFps > 0.1 ? fallbackFps : 30.0));
    final dets = ((j['detections'] as List<dynamic>?) ?? const [])
        .map((e) => DetectionBox.fromJson(e as Map<String, dynamic>))
        .toList();
    return FrameDetectionEntry(frameIndex: fIdx, tsMs: ts, boxes: dets);
  }
}

class AiRecognitionResults {
  const AiRecognitionResults({
    this.uniqueTracks = 0,
    this.classCountsZh = const {},
    this.classCountsEn = const {},
    this.frames = const [],
    this.staticBoxes = const [],
  });

  final int uniqueTracks;
  final Map<String, int> classCountsZh;
  final Map<String, int> classCountsEn;
  final List<FrameDetectionEntry> frames;
  final List<DetectionBox> staticBoxes;

  Map<String, int> classCounts(bool zh) {
    if (zh) return classCountsZh;
    if (classCountsEn.isNotEmpty) {
      return classCountsEn.map((k, v) => MapEntry(formatClassNameEn(k), v));
    }
    if (staticBoxes.isNotEmpty) {
      final out = <String, int>{};
      for (final b in staticBoxes) {
        final k = formatClassNameEn(b.predClass);
        out[k] = (out[k] ?? 0) + 1;
      }
      return out;
    }
    return const {};
  }

  List<DetectionBox> boxesAtMs(double positionMs, {bool isStaticImage = false}) {
    if (isStaticImage || frames.isEmpty) return staticBoxes;
    FrameDetectionEntry? best;
    var bestDist = 1e12;
    for (final f in frames) {
      final d = (f.tsMs - positionMs).abs();
      if (d < bestDist) {
        bestDist = d;
        best = f;
      }
    }
    if (best == null || bestDist > 600.0) return const [];
    return best.boxes;
  }

  Map<String, double> firstAppearanceSecBySpecies({bool zh = true}) {
    final out = <String, double>{};
    for (final f in frames) {
      for (final b in f.boxes) {
        out.putIfAbsent(b.displayLabel(zh), () => f.tsMs * 0.001);
      }
    }
    return out;
  }

  factory AiRecognitionResults.fromJsonString(String raw, {double fallbackFps = 30.0}) {
    final doc = jsonDecode(raw) as Map<String, dynamic>;
    final sum = (doc['summary'] as Map<String, dynamic>?) ?? doc;
    final rawEn = (sum['class_counts'] as Map<String, dynamic>?) ?? const {};
    final rawZh = (sum['class_counts_zh'] as Map<String, dynamic>?) ?? rawEn;
    final countsZh = rawZh.map((k, v) => MapEntry(k, (v as num).toInt()));
    final countsEn = rawEn.map((k, v) => MapEntry(k, (v as num).toInt()));
    final frameList = ((doc['frames'] as List<dynamic>?) ?? const [])
        .map((e) => FrameDetectionEntry.fromJson(e as Map<String, dynamic>, fallbackFps))
        .toList();
    final resList = (doc['results'] as List<dynamic>?) ?? const [];
    final imgBoxes = resList.isNotEmpty
        ? (((resList.first as Map<String, dynamic>)['detections'] as List<dynamic>?) ?? const [])
            .map((e) => DetectionBox.fromJson(e as Map<String, dynamic>))
            .toList()
        : const <DetectionBox>[];
    return AiRecognitionResults(
      uniqueTracks: (sum['unique_tracks'] as num?)?.toInt() ?? 0,
      classCountsZh: countsZh,
      classCountsEn: countsEn,
      frames: frameList,
      staticBoxes: imgBoxes,
    );
  }
}

class MediaDiagnostics {
  const MediaDiagnostics({
    required this.eyepieceDetected,
    required this.isDarkfield,
    required this.isLowContrast,
    this.g3aAeGain = 1.0,
    this.g3aAwbB = 1.0,
    this.g3aAwbG = 1.0,
    this.g3aAwbR = 1.0,
    this.gtmP98 = 0.50,
    this.gtmMean = 0.25,
    this.gtmP95Pre = 0.50,
    this.gtmShadow10 = 0.05,
    this.gtmStdev = 0.15,
    required this.colorCastStrength,
    required this.vignetteDrop,
    required this.flickerDl,
    required this.clippedRatio,
    required this.maxSharpness,
    required this.lpDrift,
    required this.zSweepGain,
    required this.jitterPx,
    required this.calibrated,
    required this.mlExecuted,
    required this.mlProvider,
    required this.detectedBioCount,
    required this.detectedArtifactCount,
    required this.fastMovingBio,
    required this.topClassesZh,
    this.topClassesEn = const [],
  });

  final bool eyepieceDetected;
  final bool isDarkfield;
  final bool isLowContrast;
  final double g3aAeGain;
  final double g3aAwbB;
  final double g3aAwbG;
  final double g3aAwbR;
  final double gtmP98;
  final double gtmMean;
  final double gtmP95Pre;
  final double gtmShadow10;
  final double gtmStdev;
  final double colorCastStrength;
  final double vignetteDrop;
  final double flickerDl;
  final double clippedRatio;
  final double maxSharpness;
  final double lpDrift;
  final double zSweepGain;
  final double jitterPx;
  final bool calibrated;
  final bool mlExecuted;
  final String mlProvider;
  final int detectedBioCount;
  final int detectedArtifactCount;
  final bool fastMovingBio;
  final List<String> topClassesZh;
  final List<String> topClassesEn;

  List<String> topClassesDisplay(bool zh) {
    if (zh) return topClassesZh;
    if (topClassesEn.isNotEmpty) {
      return topClassesEn.map(formatClassNameEn).toList();
    }
    return const [];
  }

  factory MediaDiagnostics.fromJson(Map<String, dynamic> j) {
    final awb = (j['g3a_awb_gains'] as List<dynamic>?) ?? const [];
    return MediaDiagnostics(
      eyepieceDetected: j['eyepiece_detected'] as bool? ?? false,
      isDarkfield: j['is_darkfield'] as bool? ?? false,
      isLowContrast: j['is_low_contrast'] as bool? ?? false,
      g3aAeGain: (j['g3a_ae_gain'] as num?)?.toDouble() ?? 1.0,
      g3aAwbB: awb.isNotEmpty ? (awb[0] as num).toDouble() : 1.0,
      g3aAwbG: awb.length > 1 ? (awb[1] as num).toDouble() : 1.0,
      g3aAwbR: awb.length > 2 ? (awb[2] as num).toDouble() : 1.0,
      gtmP98: (j['gtm_p98'] as num?)?.toDouble() ?? 0.50,
      gtmMean: (j['gtm_mean'] as num?)?.toDouble() ?? 0.25,
      gtmP95Pre: (j['gtm_p95_pre'] as num?)?.toDouble() ?? 0.50,
      gtmShadow10: (j['gtm_shadow10'] as num?)?.toDouble() ?? 0.05,
      gtmStdev: (j['gtm_stdev'] as num?)?.toDouble() ?? 0.15,
      colorCastStrength: (j['color_cast_strength'] as num?)?.toDouble() ?? 0.0,
      vignetteDrop: (j['vignette_drop'] as num?)?.toDouble() ?? 0.0,
      flickerDl: (j['flicker_dl'] as num?)?.toDouble() ?? 0.0,
      clippedRatio: (j['clipped_ratio'] as num?)?.toDouble() ?? 0.0,
      maxSharpness: (j['max_sharpness'] as num?)?.toDouble() ?? 0.0,
      lpDrift: (j['lp_drift'] as num?)?.toDouble() ?? 0.0,
      zSweepGain: (j['z_sweep_gain'] as num?)?.toDouble() ?? 1.0,
      jitterPx: (j['jitter_px'] as num?)?.toDouble() ?? 0.0,
      calibrated: j['calibrated'] as bool? ?? false,
      mlExecuted: j['ml_executed'] as bool? ?? false,
      mlProvider: j['ml_provider'] as String? ?? '',
      detectedBioCount: (j['detected_bio_count'] as num?)?.toInt() ?? 0,
      detectedArtifactCount: (j['detected_artifact_count'] as num?)?.toInt() ?? 0,
      fastMovingBio: j['fast_moving_bio'] as bool? ?? false,
      topClassesZh:
          ((j['top_classes_zh'] as List<dynamic>?) ?? const []).map((e) => e.toString()).toList(),
      topClassesEn:
          ((j['top_classes'] as List<dynamic>?) ?? const []).map((e) => e.toString()).toList(),
    );
  }
}

class MediaTriageReport {
  const MediaTriageReport({
    required this.ok,
    required this.error,
    required this.inputPath,
    required this.mediaType,
    required this.width,
    required this.height,
    required this.fps,
    required this.frameCount,
    required this.durationSec,
    required this.diagnostics,
    required this.recommendedIspPreset,
    required this.summaryZh,
    this.summaryEn = '',
    required this.previewRawPath,
    required this.previewEnhancedPath,
    required this.previewAnnotatedPath,
    required this.warnings,
    required this.recipes,
    required this.elapsedMs,
    this.sharpnessCurve = const [],
    this.pipelinePlan = const OrderedPipelinePlan(),
  });

  final bool ok;
  final String error;
  final String inputPath;
  final String mediaType;
  final int width;
  final int height;
  final double fps;
  final int frameCount;
  final double durationSec;
  final MediaDiagnostics diagnostics;
  final String recommendedIspPreset;
  final String summaryZh;
  final String summaryEn;
  final String previewRawPath;
  final String previewEnhancedPath;
  final String previewAnnotatedPath;
  final List<HealthWarning> warnings;
  final List<ActionRecipe> recipes;
  final double elapsedMs;
  final List<double> sharpnessCurve;
  final OrderedPipelinePlan pipelinePlan;

  String summary(bool zh) {
    if (zh) return summaryZh;
    if (summaryEn.isNotEmpty) return summaryEn;
    if (mediaType == 'image_sequence') {
      return 'Imported $frameCount-frame microscopy image sequence.';
    }
    if (mediaType == 'video') {
      return 'Imported ${width}x$height microscopy video (${durationSec.toStringAsFixed(1)} s).';
    }
    return 'Imported ${width}x$height microscopy image.';
  }

  factory MediaTriageReport.fromJsonString(String rawJson) {
    final j = jsonDecode(rawJson) as Map<String, dynamic>;
    final m = (j['metadata'] as Map<String, dynamic>?) ?? const {};
    final pr = (j['previews'] as Map<String, dynamic>?) ?? const {};
    return MediaTriageReport(
      ok: j['ok'] as bool? ?? false,
      error: j['error'] as String? ?? '',
      inputPath: j['input_path'] as String? ?? '',
      mediaType: j['media_type'] as String? ?? 'video',
      width: (m['width'] as num?)?.toInt() ?? 0,
      height: (m['height'] as num?)?.toInt() ?? 0,
      fps: (m['fps'] as num?)?.toDouble() ?? 0.0,
      frameCount: (m['frame_count'] as num?)?.toInt() ?? 0,
      durationSec: (m['duration_sec'] as num?)?.toDouble() ?? 0.0,
      diagnostics:
          MediaDiagnostics.fromJson((j['diagnostics'] as Map<String, dynamic>?) ?? const {}),
      recommendedIspPreset: j['recommended_isp_preset'] as String? ?? 'brightfield',
      summaryZh: j['summary_zh'] as String? ?? '',
      summaryEn: j['summary_en'] as String? ?? '',
      previewRawPath: pr['raw'] as String? ?? '',
      previewEnhancedPath: pr['enhanced'] as String? ?? '',
      previewAnnotatedPath: pr['annotated'] as String? ?? '',
      warnings: ((j['warnings'] as List<dynamic>?) ?? const [])
          .map((e) => HealthWarning.fromJson(e as Map<String, dynamic>))
          .toList(),
      recipes: ((j['recipes'] as List<dynamic>?) ?? const [])
          .map((e) => ActionRecipe.fromJson(e as Map<String, dynamic>))
          .toList(),
      elapsedMs: (j['elapsed_ms'] as num?)?.toDouble() ?? 0.0,
      sharpnessCurve: ((j['sharpness_curve'] as List<dynamic>?) ?? const [])
          .map((e) => (e as num).toDouble())
          .toList(),
      pipelinePlan:
          OrderedPipelinePlan.fromJson((j['pipeline_plan'] as Map<String, dynamic>?) ?? const {}),
    );
  }
}
