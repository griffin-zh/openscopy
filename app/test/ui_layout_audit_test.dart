import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart' as rendering;
import 'package:flutter/services.dart' show ByteData, FontLoader;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'package:openscopy_studio/ffi/openscopy_engine.dart';
import 'package:openscopy_studio/l10n/app_strings.dart';
import 'package:openscopy_studio/main.dart';
import 'package:openscopy_studio/models/calibration_profile.dart';
import 'package:openscopy_studio/models/metrology_models.dart';
import 'package:openscopy_studio/models/triage_models.dart';
import 'package:openscopy_studio/state/workbench_controller.dart';
import 'package:openscopy_studio/widgets/advisor_panel.dart';
import 'package:openscopy_studio/widgets/calibration_dialog.dart';
import 'package:openscopy_studio/widgets/pro_pipeline_panel.dart';

class _AuditLiveSession implements LiveRecognizerSession {
  String openedPath = '';

  @override
  Future<bool> configure({required String modelDir, int devicePref = 0}) async => true;

  @override
  Future<bool> openMedia(String mediaPath, {bool autoCropEyepiece = true}) async {
    openedPath = mediaPath;
    return true;
  }

  @override
  Future<LiveRecognitionSnapshot?> stepAtMs(
    double playbackTsMs, {
    double umPerPixel = 0.0,
  }) async {
    return LiveRecognitionSnapshot(
      mediaPath: openedPath,
      videoWidth: 1280,
      videoHeight: 720,
      videoFps: 30.0,
      videoDurationSec: 12.5,
      frameTsMs: playbackTsMs,
      inferMs: 11.2,
      provider: 'DirectML',
      eyepieceCropped: true,
      boxes: [
        DetectionBox(
          x1Norm: 0.24,
          y1Norm: 0.26,
          x2Norm: 0.52,
          y2Norm: 0.64,
          predClass: 'ciliate',
          predZh: '草履虫',
          conf: 0.93,
          trackId: 1,
          majorPx: 148.0,
          minorPx: 44.0,
          angleDeg: 32.0,
          areaPx2: 5110.0,
          circularity: 0.52,
          sizeUm: umPerPixel > 0 ? 148.0 * umPerPixel : 0.0,
          minorUm: umPerPixel > 0 ? 44.0 * umPerPixel : 0.0,
          speedPxS: 185.0,
          speedUmS: umPerPixel > 0 ? 185.0 * umPerPixel : 0.0,
          trailNorm: const [
            Offset(0.31, 0.39),
            Offset(0.34, 0.42),
            Offset(0.38, 0.45),
          ],
        ),
        DetectionBox(
          x1Norm: 0.58,
          y1Norm: 0.36,
          x2Norm: 0.78,
          y2Norm: 0.70,
          predClass: 'rotifer',
          predZh: '轮虫',
          conf: 0.87,
          trackId: 2,
          majorPx: 162.0,
          minorPx: 58.0,
          angleDeg: -24.0,
          areaPx2: 7380.0,
          circularity: 0.61,
          sizeUm: umPerPixel > 0 ? 162.0 * umPerPixel : 0.0,
          minorUm: umPerPixel > 0 ? 58.0 * umPerPixel : 0.0,
          speedPxS: 96.0,
          speedUmS: umPerPixel > 0 ? 96.0 * umPerPixel : 0.0,
          trailNorm: const [
            Offset(0.64, 0.50),
            Offset(0.66, 0.52),
            Offset(0.68, 0.53),
          ],
        ),
      ],
    );
  }

  @override
  Future<EdgeSnapSample?> snapActiveFramePoint(
    Offset normPoint, {
    int radiusPx = 10,
    bool croppedSpace = false,
    int patchSide = 21,
  }) async =>
      EdgeSnapSample(pointNorm: normPoint);

  @override
  Future<void> dispose() async {}
}

class _AuditOpenScopyEngine implements OpenScopyEngine {
  _AuditOpenScopyEngine({
    required this.beforeSamplePng,
    required this.afterSamplePng,
  });

  final String beforeSamplePng;
  final String afterSamplePng;
  Completer<void>? pipelineHold;
  bool forceStaticOutput = false;
  final _AuditLiveSession liveSession = _AuditLiveSession();

  @override
  bool get isAvailable => true;

  @override
  String get libraryPath => 'audit_openscopy_c_api.dll';

  @override
  Future<LiveRecognizerSession> createLiveRecognizer({
    required String modelDir,
    int devicePref = 0,
  }) async =>
      liveSession;

  @override
  Future<MediaTriageReport> analyzeMedia({
    required String inputPath,
    String modelDir = '',
    required String previewDir,
    double umPerPixel = 0.0,
    int devicePref = 0,
  }) async {
    final isPollen = inputPath.contains('pollen');
    final isSeq = Directory(inputPath).existsSync();
    return MediaTriageReport(
      ok: true,
      error: '',
      inputPath: inputPath,
      mediaType: isSeq ? 'image_sequence' : 'video',
      width: 1280,
      height: 720,
      fps: isSeq ? 12.0 : 30.0,
      frameCount: isSeq ? 10 : 375,
      durationSec: isSeq ? 10.0 / 12.0 : 12.5,
      diagnostics: MediaDiagnostics(
        eyepieceDetected: true,
        isDarkfield: false,
        isLowContrast: true,
        colorCastStrength: 0.24,
        vignetteDrop: 0.19,
        flickerDl: 0.48,
        clippedRatio: 0.02,
        maxSharpness: 540.0,
        lpDrift: 0.035,
        zSweepGain: isPollen ? 1.84 : 1.18,
        jitterPx: 1.45,
        calibrated: umPerPixel > 0,
        mlExecuted: true,
        mlProvider: 'DirectML',
        detectedBioCount: 3,
        detectedArtifactCount: 1,
        fastMovingBio: !isPollen,
        topClassesZh: isPollen ? const ['花粉', '植物组织'] : const ['草履虫', '轮虫'],
        topClassesEn: isPollen
            ? const ['pollen', 'plant_cell_tissue']
            : const ['ciliate', 'rotifer'],
      ),
      recommendedIspPreset: 'pseudo_phase',
      summaryZh: isPollen
          ? '已导入 1280×720 手机目镜扫焦显微视频，检出纵深焦点变化 1.84× 与花粉样本。'
          : '已导入 1280×720 明场透明活体视频，检出目镜暗角、轻微手抖及草履虫/轮虫活动。',
      summaryEn: isPollen
          ? 'Imported 1280x720 eyepiece Z-sweep video with 1.84x depth gain and pollen grains.'
          : 'Imported 1280x720 translucent live video with eyepiece vignette, shake, and ciliates/rotifers.',
      previewRawPath: beforeSamplePng,
      previewEnhancedPath: afterSamplePng,
      previewAnnotatedPath: afterSamplePng,
      warnings: [
        const HealthWarning(
          code: 'low_sharpness',
          titleZh: '部分帧存在离焦软边',
          tipZh: '建议启用多尺度焦点堆叠或局部对比度增强以恢复纤毛与细胞壁细节。',
          titleEn: 'Partial soft focus across frames',
          tipEn: 'Enable multi-scale focus stacking or local contrast to recover cilia and cell walls.',
        ),
        if (umPerPixel <= 0)
          const HealthWarning(
            code: 'uncalibrated',
            titleZh: '尚未绑定物镜物理标定',
            tipZh: '未标定时系统绝不虚构微米数。',
            titleEn: 'Objective physical calibration not set',
            tipEn: 'OpenScopy never fabricates micrometer scale bars without calibration.',
          ),
      ],
      recipes: const [],
      sharpnessCurve: const [0.18, 0.36, 0.62, 0.91, 1.0, 0.84, 0.55, 0.29],
      pipelinePlan: OrderedPipelinePlan(
        autoCropEyepiece: true,
        reconMode: isPollen ? 'focus_stack' : 'stabilize',
        stackFusionMode: 0,
        stackMaxFrames: 24,
        enableVisualIsp: true,
        ispPreset: 'pseudo_phase',
        enableAiRecognize: true,
        planSummaryZh: '推荐 4 步显微处理管线',
        stepsZh: const [
          '自动裁去手机目镜黑圈',
          '多焦面对齐与全焦面融合',
          '伪相衬平场与白平衡显影',
          '原始色度 V5 物种识别与计数',
        ],
        planSummaryEn: 'Recommended 4-step microscopy pipeline',
        stepsEn: const [
          'Auto-crop circular eyepiece black border',
          'Align focal planes & fuse all-in-focus image',
          'Pseudo-phase flat-field & Global 3A grading',
          'Natural-color V5 specimen detection & count',
        ],
      ),
      elapsedMs: 118.0,
    );
  }

  @override
  void cancelActivePipeline() {
    if (pipelineHold != null && !pipelineHold!.isCompleted) {
      pipelineHold!.complete();
    }
  }

  @override
  Future<PipelineRunResult> runPipeline({
    required String inputPath,
    required String outputDir,
    required PipelineRunOptions options,
    double fallbackFps = 30.0,
    void Function(PipelineProgress)? onProgress,
  }) async {
    onProgress?.call(const PipelineProgress(
      stepIndex: 2,
      totalSteps: 4,
      progress01: 0.42,
      stageLabel: '多焦面配准与焦点堆叠',
    ));
    if (pipelineHold != null && !pipelineHold!.isCompleted) {
      await pipelineHold!.future;
    }
    Directory(outputDir).createSync(recursive: true);
    final isVideoOut = !forceStaticOutput && options.reconMode != 2;
    final outFile = p.join(outputDir, isVideoOut ? 'clean_output.mp4' : 'clean_output.png');
    final beforeFile = p.join(outputDir, 'aligned_before.png');
    File(afterSamplePng).copySync(outFile);
    File(beforeSamplePng).copySync(beforeFile);

    return PipelineRunResult(
      ok: true,
      isVideoOutput: isVideoOut,
      primaryOutputPath: outFile,
      beforePreviewPath: beforeFile,
      afterPreviewPath: outFile,
      outputWidth: 1280,
      outputHeight: 720,
      framesProcessed: isVideoOut ? 375 : 24,
      uniqueTracks: 3,
      sharpnessGain: isVideoOut ? 1.12 : 3.68,
      eyepieceCropped: options.autoCropEyepiece,
      elapsedMs: 845.0,
      metricsSummaryZh: isVideoOut
          ? '已渲染 375 帧 (1280×720) · 相位稳像 · 稳定跟踪 3 个目标'
          : '融合 24 关键焦面 · 清晰度增益 3.68× · 已裁去目镜黑圈',
      metricsSummaryEn: isVideoOut
          ? 'Rendered 375 frames (1280x720) · phase-stabilized · 3 tracked specimens'
          : 'Fused 24 focal planes · sharpness gain 3.68x · eyepiece cropped',
      aiResults: AiRecognitionResults(
        uniqueTracks: 3,
        classCountsZh: isVideoOut ? const {'草履虫': 2, '轮虫': 1} : const {'花粉': 3},
        classCountsEn: isVideoOut
            ? const {'ciliate': 2, 'rotifer': 1}
            : const {'pollen': 3},
        frames: const [
          FrameDetectionEntry(
            frameIndex: 12,
            tsMs: 400.0,
            boxes: [
              DetectionBox(
                x1Norm: 0.24,
                y1Norm: 0.26,
                x2Norm: 0.52,
                y2Norm: 0.64,
                predClass: 'ciliate',
                predZh: '草履虫',
                conf: 0.93,
                trackId: 1,
              ),
            ],
          ),
          FrameDetectionEntry(
            frameIndex: 75,
            tsMs: 2500.0,
            boxes: [
              DetectionBox(
                x1Norm: 0.58,
                y1Norm: 0.36,
                x2Norm: 0.78,
                y2Norm: 0.70,
                predClass: 'rotifer',
                predZh: '轮虫',
                conf: 0.88,
                trackId: 2,
              ),
            ],
          ),
        ],
        staticBoxes: const [
          DetectionBox(
            x1Norm: 0.26,
            y1Norm: 0.22,
            x2Norm: 0.56,
            y2Norm: 0.68,
            predClass: 'pollen',
            predZh: '花粉',
            conf: 0.95,
            trackId: 1,
          ),
        ],
      ),
    );
  }

  @override
  Future<FrameIspPreview?> previewFrameIsp({
    required String inputPath,
    required double normalizedPos,
    required bool autoCropEyepiece,
    required int ispPreset,
    MicroIspParams? ispParams,
    bool enableVisualIsp = true,
    required double umPerPixel,
    required String outBeforePng,
    required String outAfterPng,
  }) async {
    File(beforeSamplePng).copySync(outBeforePng);
    File(afterSamplePng).copySync(outAfterPng);
    return FrameIspPreview(beforePngPath: outBeforePng, afterPngPath: outAfterPng);
  }

  @override
  Future<SequencePreviewBundle?> prepareSequencePreview({
    required String seqDir,
    required String outDir,
    double previewFps = 12.0,
    int maxThumbs = 16,
    int thumbMaxDim = 136,
  }) async {
    Directory(outDir).createSync(recursive: true);
    final vidPath = p.join(outDir, 'seq_preview.mp4');
    File(vidPath).writeAsStringSync('audit_seq_mp4');
    final names = List.generate(10, (i) => 'timepoint_t${i.toString().padLeft(3, '0')}.tif');
    final thumbs = <SequenceThumb>[];
    for (var i = 0; i < names.length; i++) {
      final tp = p.join(outDir, 'thumb_$i.png');
      File(i.isEven ? beforeSamplePng : afterSamplePng).copySync(tp);
      thumbs.add(SequenceThumb(frameIndex: i, fileName: names[i], thumbPath: tp));
    }
    return SequencePreviewBundle(
      ok: true,
      videoPath: vidPath,
      frameCount: names.length,
      fps: previewFps,
      width: 1280,
      height: 720,
      durationSec: names.length / previewFps,
      frameNames: names,
      thumbs: thumbs,
    );
  }

  @override
  ScaleBarCalc computeScaleBar({
    required double umPerPixel,
    required double zoomFactor,
    required int imageWidth,
  }) =>
      umPerPixel <= 0
          ? const ScaleBarCalc(barPixels: 0, barUm: 0)
          : const ScaleBarCalc(barPixels: 140, barUm: 50.0);

  @override
  Future<bool> exportSideBySide({
    required String beforePath,
    required String afterPath,
    required String outputPath,
    String leftLabel = 'Original',
    String rightLabel = 'OpenScopy',
    bool autoCropLeftEyepiece = false,
    double extraUmPerPixel = 0.0,
    String objectiveLabel = '',
    String illuminationLabel = '',
  }) async =>
      true;

  @override
  Future<EdgeSnapSample?> snapImagePoint({
    required String imagePath,
    required Offset normPoint,
    int radiusPx = 10,
    int patchSide = 21,
  }) async =>
      EdgeSnapSample(pointNorm: normPoint);

  @override
  Future<bool> exportCalibratedTiff({
    required String inputImagePath,
    required String outputTiffPath,
    double umPerPixel = 0.0,
    String objectiveLabel = '',
    String illuminationLabel = '',
    bool burnScaleBar = false,
  }) async =>
      true;

  @override
  Future<StackResult> stackVideo({
    required String inputPath,
    required String outputImagePath,
    required String bestSinglePath,
    required String depthMapPath,
    int maxFrames = 25,
    int fusionMode = 0,
    bool alignFrames = true,
    bool enableMicroMotion = true,
    bool autoCrop = true,
    double umPerPixel = 0.0,
    String objectiveLabel = '',
    String illuminationLabel = '',
  }) async =>
      throw UnimplementedError();

  @override
  Future<EnhanceResult> enhanceVideo({
    required String inputPath,
    required String outputVideoPath,
    int ispPreset = 1,
    bool autoCropEyepiece = false,
    bool blindFlatField = true,
    bool autoWhiteBalance = true,
    bool stabilize = false,
    bool enableGlobal3a = true,
    double umPerPixel = 0.0,
    String flatRefPath = '',
    String objectiveLabel = '',
    String illuminationLabel = '',
  }) async =>
      throw UnimplementedError();

  @override
  Future<TimelapseResult> buildTimelapse({
    required String inputPath,
    required String outputVideoPath,
    int samplingMode = 1,
    double targetDurationSec = 10.0,
    double outputFps = 24.0,
    double captureIntervalSec = 0.0,
    int stabMode = 2,
    bool enableDeflicker = true,
    bool enableColorSmooth = true,
    double zoomStart = 1.0,
    double zoomEnd = 1.0,
    bool showTimecodeHud = true,
    double umPerPixel = 0.0,
    String objectiveLabel = '',
    String illuminationLabel = '',
  }) async =>
      throw UnimplementedError();

  @override
  Future<RecognizeVideoResult> recognizeVideo({
    required String inputPath,
    required String outputDir,
    required String modelDir,
    int devicePref = 0,
    int frameStride = 1,
    int maxFrames = 0,
    double confOverride = -1.0,
    double umPerPixel = 0.0,
  }) async =>
      throw UnimplementedError();

  @override
  Future<String?> extractVideoFramePng({
    required String videoPath,
    required double normalizedPos,
    required String outPngPath,
  }) async =>
      null;
}

// Loads real desktop fonts on Windows so glyph advances and PNG snapshots match openscopy_studio.exe
// instead of flutter_test's square-block Ahem fallback.
Future<List<String>> _loadDesktopSystemFontsIfAvailable() async {
  final loaded = <String>[];
  final envFlutter = Platform.environment['FLUTTER_ROOT'] ?? '';
  // flutter_tester.exe lives under <flutter>/bin/cache/artifacts/engine/<arch>/flutter_tester.exe.
  final inferredCacheDir = p.normalize(
    p.join(p.dirname(Platform.resolvedExecutable), '..', '..', '..'),
  );
  final specs = <String, List<String>>{
    // Override flutter_test's pre-registered 'Roboto' -> Ahem mapping with Segoe UI on Windows.
    'Roboto': [r'C:\Windows\Fonts\segoeui.ttf', r'C:\Windows\Fonts\segoeuib.ttf'],
    'Segoe UI': [r'C:\Windows\Fonts\segoeui.ttf', r'C:\Windows\Fonts\segoeuib.ttf'],
    'Microsoft YaHei UI': [
      r'C:\Windows\Fonts\msyh.ttc',
      r'C:\Windows\Fonts\msyhbd.ttc',
      r'C:\Windows\Fonts\simhei.ttf',
    ],
    'Consolas': [r'C:\Windows\Fonts\consola.ttf', r'C:\Windows\Fonts\consolab.ttf'],
    'MaterialIcons': [
      if (envFlutter.isNotEmpty)
        p.join(envFlutter, 'bin', 'cache', 'artifacts', 'material_fonts', 'materialicons-regular.otf'),
      if (envFlutter.isNotEmpty)
        p.join(envFlutter, 'bin', 'cache', 'artifacts', 'material_fonts', 'MaterialIcons-Regular.otf'),
      p.join(inferredCacheDir, 'material_fonts', 'materialicons-regular.otf'),
      p.join(inferredCacheDir, 'material_fonts', 'MaterialIcons-Regular.otf'),
      r'D:\tools\flutter\bin\cache\artifacts\material_fonts\materialicons-regular.otf',
      r'D:\tools\flutter\bin\cache\artifacts\material_fonts\MaterialIcons-Regular.otf',
    ],
  };

  for (final entry in specs.entries) {
    final existing = entry.value.where((fp) => File(fp).existsSync()).toList();
    if (existing.isEmpty) continue;
    try {
      final loader = FontLoader(entry.key);
      var added = 0;
      for (final fp in existing) {
        final bytes = File(fp).readAsBytesSync();
        loader.addFont(Future<ByteData>.value(ByteData.sublistView(bytes)));
        added++;
      }
      if (added > 0) {
        await loader.load();
        loaded.add(entry.key);
      }
    } catch (_) {}
  }
  return loaded;
}

Future<void> _writeSyntheticMicroscopyPng(String outPath, {required bool enhanced}) async {
  const w = 640;
  const h = 360;
  final rec = ui.PictureRecorder();
  final canvas = Canvas(rec, Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()));

  canvas.drawRect(
    Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
    Paint()..color = enhanced ? const Color(0xFFE5EDF5) : const Color(0xFFC8C2B0),
  );
  if (!enhanced) {
    // Simulate smartphone eyepiece circular dark border on raw frame.
    final vignette = Paint()
      ..shader = ui.Gradient.radial(
        const Offset(w * 0.5, h * 0.5),
        h * 0.62,
        const [Color(0x00000000), Color(0xCC090B0E), Color(0xFF050709)],
        const [0.68, 0.90, 1.0],
      );
    canvas.drawRect(Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()), vignette);
  }

  final cellPaint = Paint()
    ..color = enhanced ? const Color(0xFF0F766E) : const Color(0x88526B5C)
    ..style = PaintingStyle.fill;
  final wallPaint = Paint()
    ..color = enhanced ? const Color(0xFF134E4A) : const Color(0x77334155)
    ..style = PaintingStyle.stroke
    ..strokeWidth = enhanced ? 3.0 : 1.5;

  canvas.drawOval(const Rect.fromLTWH(165, 96, 168, 128), cellPaint);
  canvas.drawOval(const Rect.fromLTWH(165, 96, 168, 128), wallPaint);
  canvas.drawCircle(
    const Offset(246, 158),
    24,
    Paint()..color = enhanced ? const Color(0xFF0284C7) : const Color(0x66475569),
  );
  canvas.drawOval(const Rect.fromLTWH(375, 132, 118, 112), cellPaint);
  canvas.drawOval(const Rect.fromLTWH(375, 132, 118, 112), wallPaint);

  final pic = rec.endRecording();
  final img = await pic.toImage(w, h);
  final png = await img.toByteData(format: ui.ImageByteFormat.png);
  img.dispose();
  File(outPath)
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(png!.buffer.asUint8List());
}

class _GlobalTokenCollector {
  final Map<String, int> fontSizes = {};
  final Map<String, int> bgColors = {};
  final Map<String, int> borderColors = {};
  final Map<String, int> borderRadii = {};

  void recordElement(Element el) {
    final w = el.widget;
    if (w is Text) {
      final fs = w.style?.fontSize;
      if (fs != null) _bump(fontSizes, fs.toStringAsFixed(1));
    } else if (w is RichText) {
      final fs = w.text.style?.fontSize;
      if (fs != null) _bump(fontSizes, fs.toStringAsFixed(1));
    }

    if (w is Container) {
      if (w.color != null) _bump(bgColors, _hex(w.color!));
      final dec = w.decoration;
      if (dec is BoxDecoration) _recordBoxDecoration(dec);
    } else if (w is DecoratedBox) {
      final dec = w.decoration;
      if (dec is BoxDecoration) _recordBoxDecoration(dec);
    } else if (w is Material) {
      if (w.color != null) _bump(bgColors, _hex(w.color!));
      final sh = w.shape;
      if (sh is RoundedRectangleBorder) {
        if (sh.side.style != BorderStyle.none && sh.side.width > 0) {
          _bump(borderColors, _hex(sh.side.color));
        }
        final br = sh.borderRadius;
        if (br is BorderRadius) _recordRadius(br);
      }
    }
  }

  void _recordBoxDecoration(BoxDecoration dec) {
    if (dec.color != null) _bump(bgColors, _hex(dec.color!));
    final b = dec.border;
    if (b is Border) {
      for (final side in [b.top, b.right, b.bottom, b.left]) {
        if (side.style != BorderStyle.none && side.width > 0) {
          _bump(borderColors, _hex(side.color));
        }
      }
    }
    final br = dec.borderRadius;
    if (br is BorderRadius) _recordRadius(br);
  }

  void _recordRadius(BorderRadius br) {
    if (br == BorderRadius.zero) return;
    final radii = {br.topLeft.x, br.topRight.x, br.bottomLeft.x, br.bottomRight.x}
        .where((r) => r > 0)
        .toList();
    for (final r in radii) {
      _bump(borderRadii, r.toStringAsFixed(1));
    }
  }

  static void _bump(Map<String, int> m, String k) => m[k] = (m[k] ?? 0) + 1;
}

String _hex(Color c) {
  final a = (c.a * 255.0).round().clamp(0, 255);
  final r = (c.r * 255.0).round().clamp(0, 255);
  final g = (c.g * 255.0).round().clamp(0, 255);
  final b = (c.b * 255.0).round().clamp(0, 255);
  return '#${a.toRadixString(16).padLeft(2, '0')}'
          '${r.toRadixString(16).padLeft(2, '0')}'
          '${g.toRadixString(16).padLeft(2, '0')}'
          '${b.toRadixString(16).padLeft(2, '0')}'
      .toUpperCase();
}

final RegExp _kDynamicMetricPattern = RegExp(
  r'(\d+:\d{2}\.\d{2})|([+-]?\d+(?:\.\d+)?\s*(?:%|ms|px|µm|um|EV|fps|帧|frames|s|秒|×|x)\b)',
  caseSensitive: false,
);
final RegExp _kCjkPattern = RegExp(r'[\u4E00-\u9FFF]');

bool _isInteractiveControlWidget(Widget w) =>
    w is ButtonStyleButton ||
    w is IconButton ||
    w is SegmentedButton ||
    w is RawChip ||
    w is Switch ||
    w is DropdownButtonFormField;

String _describeContext(Element el) {
  final parts = <String>[];
  el.visitAncestorElements((anc) {
    final k = anc.widget.key;
    if (k is ValueKey) {
      parts.add('key:${k.value}');
    }
    final t = anc.widget.runtimeType.toString();
    if (t == 'AdvisorPanel' ||
        t == 'ProCameraRawPanel' ||
        t == 'ProPipelineNodeStrip' ||
        t == 'MediaBinPanel' ||
        t == 'ComparisonViewer' ||
        t == 'HomePlaybookView' ||
        t == 'StaticResultModal' ||
        t == 'CalibrationDialog' ||
        t == 'RenderProgressCard' ||
        t == 'AlertDialog') {
      parts.add(t);
    }
    return parts.length < 3;
  });
  return parts.isEmpty ? el.widget.runtimeType.toString() : parts.join(' < ');
}

Future<Map<String, dynamic>> _auditCurrentScreen({
  required WidgetTester tester,
  required String stateId,
  required String localeCode,
  required Size viewport,
  required double textScale,
  required GlobalKey repaintKey,
  required String snapshotDir,
  required _GlobalTokenCollector tokenCollector,
  bool runA11yGuidelines = false,
  bool exportPng = false,
}) async {
  final layoutException = tester.takeException();
  final windowRect = Offset.zero & viewport;

  final horizontalBarOverflows = <Map<String, dynamic>>[];
  final controlWrapOrTruncations = <Map<String, dynamic>>[];
  final sub12pxTexts = <Map<String, dynamic>>[];
  final undersizedTargets = <Map<String, dynamic>>[];
  final proportionalNumbers = <Map<String, dynamic>>[];
  final siblingOverlaps = <Map<String, dynamic>>[];
  var subPixelTextCount = 0;
  var totalParagraphCount = 0;

  final panelBorderedBoxes = <String, int>{
    'MediaBinPanel': 0,
    'AdvisorPanel': 0,
    'ProCameraRawPanel': 0,
  };
  final inspectorControlLeftXs = <double>[];
  final inspectorTrackLeftXs = <double>[];

  Rect? primaryCanvasRect;

  void walk(Element el) {
    tokenCollector.recordElement(el);

    final ro = el.renderObject;
    if (ro is! rendering.RenderBox || !ro.hasSize || !ro.attached) {
      el.visitChildren(walk);
      return;
    }
    final size = ro.size;
    if (size.isEmpty) {
      el.visitChildren(walk);
      return;
    }
    final topLeft = ro.localToGlobal(Offset.zero);
    final globalRect = topLeft & size;
    final visibleInWindow = globalRect.overlaps(windowRect);

    // 1. Detect hidden horizontal scroll overflow on non-filmstrip toolbars.
    if (el is StatefulElement && el.state is ScrollableState) {
      final st = el.state as ScrollableState;
      final axis = axisDirectionToAxis(st.widget.axisDirection);
      if (axis == Axis.horizontal && st.position.hasContentDimensions) {
        final maxExt = st.position.maxScrollExtent;
        var insideFilmstrip = false;
        el.visitAncestorElements((anc) {
          if (anc.widget.key == const Key('sequence_filmstrip')) {
            insideFilmstrip = true;
            return false;
          }
          return true;
        });
        if (!insideFilmstrip && maxExt > 0.5) {
          horizontalBarOverflows.add({
            'context': _describeContext(el),
            'barTopPx': double.parse(globalRect.top.toStringAsFixed(1)),
            'viewportWidthPx': double.parse(globalRect.width.toStringAsFixed(1)),
            'hiddenOverflowPx': double.parse(maxExt.toStringAsFixed(1)),
          });
        }
      }
    }

    // 2. Capture primary media canvas area inside ComparisonViewer (excluding modal overlay stage).
    if (el.widget is Container && (el.widget as Container).color == const Color(0xFF080A0D)) {
      var insideModal = false;
      el.visitAncestorElements((anc) {
        if (anc.widget.key == const Key('static_result_modal')) {
          insideModal = true;
          return false;
        }
        return true;
      });
      if (!insideModal) {
        primaryCanvasRect = globalRect;
      }
    }

    // 3. Count bordered containers ("box-in-box" visual noise) inside side panels.
    if (visibleInWindow && (el.widget is Container || el.widget is Material || el.widget is DecoratedBox)) {
      var hasBorder = false;
      final w = el.widget;
      if (w is Container && w.decoration is BoxDecoration) {
        final b = (w.decoration as BoxDecoration).border;
        hasBorder = b != null;
      } else if (w is DecoratedBox && w.decoration is BoxDecoration) {
        final b = (w.decoration as BoxDecoration).border;
        hasBorder = b != null;
      } else if (w is Material && w.shape is RoundedRectangleBorder) {
        final s = (w.shape as RoundedRectangleBorder).side;
        hasBorder = s.style != BorderStyle.none && s.width > 0;
      }
      if (hasBorder) {
        el.visitAncestorElements((anc) {
          final t = anc.widget.runtimeType.toString();
          if (panelBorderedBoxes.containsKey(t)) {
            panelBorderedBoxes[t] = panelBorderedBoxes[t]! + 1;
            return false;
          }
          return true;
        });
      }
    }

    // 4. Track left alignment rails inside right inspector panels.
    if (visibleInWindow) {
      var inRightInspector = false;
      el.visitAncestorElements((anc) {
        if (anc.widget is AdvisorPanel || anc.widget is ProCameraRawPanel) {
          inRightInspector = true;
          return false;
        }
        return true;
      });
      if (inRightInspector) {
        if (el.widget is DropdownButtonFormField || el.widget is SwitchListTile) {
          inspectorControlLeftXs.add(double.parse(globalRect.left.toStringAsFixed(1)));
        } else if (el.widget is Slider) {
          // Slider paints its active track inset by the overlay radius from the widget box edge.
          final theme = SliderTheme.of(el);
          final overlayW =
              theme.overlayShape?.getPreferredSize(true, false).width ?? 48.0;
          final trackLeft = globalRect.left + overlayW * 0.5;
          inspectorTrackLeftXs.add(double.parse(trackLeft.toStringAsFixed(1)));
        }
      }
    }

    // 5. Inspect hit-target dimensions on interactive controls.
    if (visibleInWindow) {
      final w = el.widget;
      var checkTarget = _isInteractiveControlWidget(w);
      if (!checkTarget && w is InkWell && w.onTap != null) {
        // Exclude large structural cards/tree rows (>220px wide & >32px tall) when checking tiny hit targets.
        var insideStandardButton = false;
        el.visitAncestorElements((anc) {
          if (_isInteractiveControlWidget(anc.widget)) {
            insideStandardButton = true;
            return false;
          }
          return true;
        });
        if (!insideStandardButton && (size.height < 28.0 || size.width < 28.0)) {
          checkTarget = true;
        }
      }
      if (checkTarget && (size.height < 28.0 || size.width < 28.0)) {
        undersizedTargets.add({
          'widget': w.runtimeType.toString(),
          'context': _describeContext(el),
          'widthPx': double.parse(size.width.toStringAsFixed(1)),
          'heightPx': double.parse(size.height.toStringAsFixed(1)),
          'belowWcag24px': size.height < 24.0 || size.width < 24.0,
        });
      }
    }

    // 6. Inspect RenderParagraphs for wrapping, ellipsis truncation, micro-fonts, sub-pixel coords, and tabular digits.
    if (visibleInWindow && ro is rendering.RenderParagraph) {
      final plain = ro.text.toPlainText().trim();
      if (plain.isNotEmpty) {
        totalParagraphCount++;
        if (textScale == 1.0 &&
            ((topLeft.dx - topLeft.dx.roundToDouble()).abs() > 0.05 ||
                (topLeft.dy - topLeft.dy.roundToDouble()).abs() > 0.05)) {
          subPixelTextCount++;
        }

        final style = ro.text.style;
        final fs = style?.fontSize ?? 14.0;
        // Skip MaterialIcons glyph paragraphs.
        final isIconGlyph = (style?.fontFamily ?? '').contains('MaterialIcons') ||
            (plain.runes.length == 1 && plain.runes.first >= 0xE000);

        if (!isIconGlyph) {
          if (fs < 11.5) {
            sub12pxTexts.add({
              'text': plain.length > 36 ? '${plain.substring(0, 36)}...' : plain,
              'fontSize': fs,
              'context': _describeContext(el),
            });
          }

          final tp = TextPainter(
            text: ro.text,
            textDirection: ro.textDirection,
            textScaler: ro.textScaler,
            maxLines: ro.maxLines,
            ellipsis: ro.overflow == TextOverflow.ellipsis ? '…' : null,
          )..layout(maxWidth: ro.constraints.maxWidth);
          final lines = tp.computeLineMetrics().length;
          final truncated = tp.didExceedMaxLines || ro.didExceedMaxLines;

          var insideCompactControl = false;
          el.visitAncestorElements((anc) {
            final aw = anc.widget;
            if (_isInteractiveControlWidget(aw)) {
              insideCompactControl = true;
              return false;
            }
            if (aw is Container &&
                anc.renderObject is rendering.RenderBox &&
                (anc.renderObject as rendering.RenderBox).hasSize &&
                (anc.renderObject as rendering.RenderBox).size.height <= 46.0) {
              insideCompactControl = true;
              return false;
            }
            return true;
          });

          if (insideCompactControl && (lines > 1 || truncated)) {
            controlWrapOrTruncations.add({
              'text': plain.length > 48 ? '${plain.substring(0, 48)}...' : plain,
              'lines': lines,
              'truncated': truncated,
              'maxWidthPx': double.parse(ro.constraints.maxWidth.toStringAsFixed(1)),
              'context': _describeContext(el),
            });
          }

          if (_kDynamicMetricPattern.hasMatch(plain)) {
            final fam = style?.fontFamily ?? '';
            final feats = style?.fontFeatures ?? const <ui.FontFeature>[];
            final hasTnum = feats.any((f) => f.feature == 'tnum' && f.value == 1);
            final hasMono = fam.toLowerCase().contains('consolas') ||
                fam.toLowerCase().contains('mono');
            final mixedCjkWithMono = hasMono && _kCjkPattern.hasMatch(plain) && !hasTnum;
            if ((!hasMono && !hasTnum) || mixedCjkWithMono) {
              proportionalNumbers.add({
                'text': plain.length > 42 ? '${plain.substring(0, 42)}...' : plain,
                'fontFamily': fam.isEmpty ? 'default-proportional' : fam,
                'hasTabularFeature': hasTnum,
                'mixedCjkMonoFallback': mixedCjkWithMono,
                'context': _describeContext(el),
              });
            }
          }
        }
      }
    }

    // 7. Check sibling bounding-box overlap inside Row / Column / Wrap.
    if (visibleInWindow && (ro is rendering.RenderFlex || ro is rendering.RenderWrap)) {
      final childRects = <Rect>[];
      final childElements = <Element>[];
      el.visitChildren((ch) {
        final cro = ch.renderObject;
        if (cro is rendering.RenderBox && cro.hasSize && !cro.size.isEmpty) {
          childRects.add(cro.localToGlobal(Offset.zero) & cro.size);
          childElements.add(ch);
        }
      });
      for (var i = 0; i < childRects.length; i++) {
        for (var j = i + 1; j < childRects.length; j++) {
          final inter = childRects[i].intersect(childRects[j]);
          if (inter.width > 1.0 && inter.height > 1.0) {
            siblingOverlaps.add({
              'parent': ro.runtimeType.toString(),
              'context': _describeContext(el),
              'overlapWidthPx': double.parse(inter.width.toStringAsFixed(1)),
              'overlapHeightPx': double.parse(inter.height.toStringAsFixed(1)),
              'childA': childElements[i].widget.runtimeType.toString(),
              'childB': childElements[j].widget.runtimeType.toString(),
            });
          }
        }
      }
    }

    el.visitChildren(walk);
  }

  tester.binding.rootElement!.visitChildren(walk);

  String? contrastFailureReason;
  String? labelFailureReason;
  if (runA11yGuidelines) {
    final sem = tester.ensureSemantics();
    try {
      final cEval = await textContrastGuideline.evaluate(tester);
      if (!cEval.passed) contrastFailureReason = cEval.reason;
      final lEval = await labeledTapTargetGuideline.evaluate(tester);
      if (!lEval.passed) labelFailureReason = lEval.reason;
    } finally {
      sem.dispose();
    }
  }

  String? snapshotFile;
  if (exportPng) {
    // Allow any asynchronous native Skia asset/GIF frame decode to finish before capturing pixels.
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pump();
    final boundaryFinder = find.byKey(repaintKey);
    if (boundaryFinder.evaluate().isNotEmpty) {
      final boundary =
          tester.renderObject<rendering.RenderRepaintBoundary>(boundaryFinder);
      final outPng = p.join(
        snapshotDir,
        '${stateId}_${localeCode}_${viewport.width.round()}x${viewport.height.round()}_s${(textScale * 100).round()}.png',
      );
      await tester.runAsync(() async {
        final img = await boundary.toImage(pixelRatio: 1.0);
        final bd = await img.toByteData(format: ui.ImageByteFormat.png);
        img.dispose();
        if (bd != null) {
          File(outPng)
            ..parent.createSync(recursive: true)
            ..writeAsBytesSync(bd.buffer.asUint8List());
        }
      });
      if (File(outPng).existsSync()) snapshotFile = outPng;
    }
  }

  final windowArea = viewport.width * viewport.height;
  final canvasArea = primaryCanvasRect != null
      ? (primaryCanvasRect!.width * primaryCanvasRect!.height)
      : 0.0;
  final canvasRatio = windowArea > 0 ? canvasArea / windowArea : 0.0;

  final distinctControlXs = inspectorControlLeftXs.toSet().toList()..sort();
  final distinctTrackXs = inspectorTrackLeftXs.toSet().toList()..sort();
  double sliderRailDriftPx = 0.0;
  if (distinctControlXs.isNotEmpty && distinctTrackXs.isNotEmpty) {
    sliderRailDriftPx = (distinctTrackXs.first - distinctControlXs.first).abs();
  }

  return {
    'stateId': stateId,
    'locale': localeCode,
    'viewport': '${viewport.width.round()}x${viewport.height.round()}',
    'textScale': textScale,
    'hardLayoutException': layoutException?.toString(),
    'canvasMetrics': primaryCanvasRect == null
        ? null
        : {
            'widthPx': double.parse(primaryCanvasRect!.width.toStringAsFixed(1)),
            'heightPx': double.parse(primaryCanvasRect!.height.toStringAsFixed(1)),
            'widthRatioPct':
                double.parse((primaryCanvasRect!.width / viewport.width * 100).toStringAsFixed(1)),
            'heightRatioPct': double.parse(
                (primaryCanvasRect!.height / viewport.height * 100).toStringAsFixed(1)),
            'areaRatioPct': double.parse((canvasRatio * 100).toStringAsFixed(1)),
          },
    'horizontalBarOverflows': horizontalBarOverflows,
    'controlWrapOrTruncations': controlWrapOrTruncations,
    'sub12pxTexts': sub12pxTexts,
    'undersizedTargets': undersizedTargets,
    'proportionalDynamicNumbers': proportionalNumbers,
    'siblingOverlaps': siblingOverlaps,
    'subPixelTextCount': subPixelTextCount,
    'totalParagraphCount': totalParagraphCount,
    'panelBorderedBoxes': panelBorderedBoxes,
    'inspectorAlignment': {
      'controlLeftRailsPx': distinctControlXs,
      'sliderTrackLeftRailsPx': distinctTrackXs,
      'sliderToControlRailDriftPx': double.parse(sliderRailDriftPx.toStringAsFixed(1)),
    },
    'a11yContrastFailure': contrastFailureReason,
    'a11yLabelFailure': labelFailureReason,
    'snapshotPng': snapshotFile,
  };
}

String _buildMarkdownSummary(Map<String, dynamic> report) {
  final sb = StringBuffer()
    ..writeln('# OpenScopy Studio Quantitative UI Layout Audit Report')
    ..writeln()
    ..writeln('- Generated At: `${report['generatedAt']}`')
    ..writeln('- Loaded Real Desktop System Fonts: `${report['loadedFonts']}`')
    ..writeln('- Total Snapshots Audited: `${(report['snapshots'] as List).length}`')
    ..writeln();

  final tok = report['globalTokenEntropy'] as Map<String, dynamic>;
  sb
    ..writeln('## 1. Global Design-System Token Entropy')
    ..writeln('- Distinct Font Sizes (`${(tok['fontSizes'] as Map).length}`): `${(tok['fontSizes'] as Map).keys.toList()}`')
    ..writeln('- Distinct Surface/Background Hex Colors (`${(tok['bgColors'] as Map).length}`): `${(tok['bgColors'] as Map).keys.toList()}`')
    ..writeln('- Distinct Border Hex Colors (`${(tok['borderColors'] as Map).length}`): `${(tok['borderColors'] as Map).keys.toList()}`')
    ..writeln('- Distinct Border Radii (`${(tok['borderRadii'] as Map).length}`): `${(tok['borderRadii'] as Map).keys.toList()}`')
    ..writeln();

  sb
    ..writeln('## 2. Per-Scenario Matrix Summary')
    ..writeln('| State | Locale | Viewport | Scale | Canvas Area % | Bar Overflows | Trunc/Wraps | <12px Texts | <28px Targets | Non-Tabular # | Slider Drift |')
    ..writeln('|---|---|---|---|---:|---:|---:|---:|---:|---:|---:|');

  for (final raw in (report['snapshots'] as List)) {
    final s = raw as Map<String, dynamic>;
    final cm = s['canvasMetrics'] as Map<String, dynamic>?;
    final align = s['inspectorAlignment'] as Map<String, dynamic>;
    sb.writeln(
      '| `${s['stateId']}` | `${s['locale']}` | `${s['viewport']}` | `${s['textScale']}x` '
      '| ${cm != null ? "${cm['areaRatioPct']}% (${cm['widthPx']}x${cm['heightPx']})" : "-"} '
      '| ${(s['horizontalBarOverflows'] as List).length} '
      '| ${(s['controlWrapOrTruncations'] as List).length} '
      '| ${(s['sub12pxTexts'] as List).length} '
      '| ${(s['undersizedTargets'] as List).length} '
      '| ${(s['proportionalDynamicNumbers'] as List).length} '
      '| ${align['sliderToControlRailDriftPx']} px |',
    );
  }
  return sb.toString();
}

void main() {
  testWidgets(
      'Comprehensive quantitative UI layout audit across states, EN/ZH locales, viewports, and text scales',
      (WidgetTester tester) async {
    final loadedFonts = await _loadDesktopSystemFontsIfAvailable();

    final tmpDir = Directory.systemTemp.createTempSync('openscopy_layout_audit_');
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
      try {
        tmpDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    final beforePng = p.join(tmpDir.path, 'fixtures', 'before_specimen.png');
    final afterPng = p.join(tmpDir.path, 'fixtures', 'after_specimen.png');
    await tester.runAsync(() async {
      await _writeSyntheticMicroscopyPng(beforePng, enhanced: false);
      await _writeSyntheticMicroscopyPng(afterPng, enhanced: true);
    });

    // Build realistic multi-folder dataset + sample playbooks so every card & tree badge renders.
    final sampleDir = Directory(p.join(tmpDir.path, 'samples'))..createSync(recursive: true);
    for (final demoName in const [
      'pond_ciliates.mp4',
      'pollen_zsweep.mp4',
      'tardigrade_handheld.mp4',
      'crystal_growth_timelapse.mp4',
    ]) {
      File(p.join(sampleDir.path, demoName)).writeAsStringSync('sample_vid');
    }

    final mediaRoot = Directory(p.join(tmpDir.path, 'pond_field_2026'))..createSync(recursive: true);
    final dirLive = Directory(p.join(mediaRoot.path, '01_pond_drop_40x'))..createSync();
    final dirStack = Directory(p.join(mediaRoot.path, '02_pine_pollen_100x'))..createSync();
    final dirSeq = Directory(p.join(mediaRoot.path, '03_division_timelapse_seq'))..createSync();

    final ciliateClip = p.join(dirLive.path, 'paramecium_rotifer_40x_brightfield.mp4');
    final pollenClip = p.join(dirStack.path, 'pine_pollen_zsweep_100x.mp4');
    File(ciliateClip).writeAsStringSync('vid_live');
    File(pollenClip).writeAsStringSync('vid_stack');
    for (var i = 0; i < 10; i++) {
      File(p.join(dirSeq.path, 'timepoint_t${i.toString().padLeft(3, '0')}.tif'))
          .writeAsStringSync('tif_frame');
    }

    final outAuditDir = p.join(Directory.current.path, 'test_results', 'layout_audit');
    final snapDir = p.join(outAuditDir, 'snapshots');
    Directory(snapDir).createSync(recursive: true);

    final tokenCollector = _GlobalTokenCollector();
    final allSnapshots = <Map<String, dynamic>>[];
    final repaintKey = GlobalKey();

    final configs = <({Size size, double scale, bool exportPng})>[
      (size: const Size(1280, 720), scale: 1.0, exportPng: true),
      (size: const Size(1280, 720), scale: 1.2, exportPng: true),
      (size: const Size(1440, 900), scale: 1.0, exportPng: false),
      (size: const Size(1920, 1080), scale: 1.0, exportPng: true),
    ];

    for (final locale in const [AppLocale.zh, AppLocale.en]) {
      final locCode = locale == AppLocale.zh ? 'zh' : 'en';

      for (final cfg in configs) {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = cfg.size;
        tester.platformDispatcher.textScaleFactorTestValue = cfg.scale;

        final workDir = Directory(
          p.join(tmpDir.path, 'ws_${locCode}_${cfg.size.width.round()}_${(cfg.scale * 100).round()}'),
        )..createSync(recursive: true);

        final engine = _AuditOpenScopyEngine(
          beforeSamplePng: beforePng,
          afterSamplePng: afterPng,
        );
        final controller = WorkbenchController(
          engine: engine,
          workRootDir: workDir.path,
          defaultModelDir: workDir.path,
          sampleDataDir: sampleDir.path,
          calibrationStore: CalibrationStore(p.join(workDir.path, 'cal.json')),
          locale: locale,
        );

        await tester.pumpWidget(
          RepaintBoundary(
            key: repaintKey,
            child: OpenScopyStudioApp(
              controller: controller,
              enableEmbeddedVideoPlayer: false,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // State 1: Home Playbook View
        allSnapshots.add(await _auditCurrentScreen(
          tester: tester,
          stateId: '01_home_playbook',
          localeCode: locCode,
          viewport: cfg.size,
          textScale: cfg.scale,
          repaintKey: repaintKey,
          snapshotDir: snapDir,
          tokenCollector: tokenCollector,
          runA11yGuidelines: cfg.size == const Size(1280, 720) && cfg.scale == 1.0,
          exportPng: cfg.exportPng,
        ));

        // Import recursive folder tree + select pollen Z-sweep clip for Guided Focus Stack + Ruler.
        await controller.importFolderTree(mediaRoot.path, autoSelectFirst: false);
        await controller.loadMedia(pollenClip);
        await tester.pumpAndSettle();
        controller.toggleRulerTool();
        controller.setRulerPoints(const Offset(0.22, 0.52), const Offset(0.48, 0.52));
        await tester.pumpAndSettle();

        // State 2: Guided Mode + Folder Tree + Focus Stack Controls + Ruler Overlay
        allSnapshots.add(await _auditCurrentScreen(
          tester: tester,
          stateId: '02_guided_focus_stack',
          localeCode: locCode,
          viewport: cfg.size,
          textScale: cfg.scale,
          repaintKey: repaintKey,
          snapshotDir: snapDir,
          tokenCollector: tokenCollector,
          runA11yGuidelines: cfg.size == const Size(1280, 720) && cfg.scale == 1.0,
          exportPng: cfg.exportPng,
        ));
        controller.clearRuler();

        // State 3: StaticResultModal Focus Stack Lightbox
        await controller.runOrderedPipeline();
        await tester.pumpAndSettle();
        expect(controller.showStaticResultModal, isTrue);
        allSnapshots.add(await _auditCurrentScreen(
          tester: tester,
          stateId: '03_static_result_modal',
          localeCode: locCode,
          viewport: cfg.size,
          textScale: cfg.scale,
          repaintKey: repaintKey,
          snapshotDir: snapDir,
          tokenCollector: tokenCollector,
          runA11yGuidelines: cfg.size == const Size(1280, 720) && cfg.scale == 1.0,
          exportPng: cfg.exportPng,
        ));
        controller.dismissStaticResultModal();
        await tester.pumpAndSettle();

        // Switch to live ciliate clip -> Pro Camera-Raw Mode with active background RenderProgressCard!
        await controller.loadMedia(ciliateClip);
        await tester.pumpAndSettle();
        controller.setWorkspaceTab(WorkspaceTab.proPipeline);
        await tester.pumpAndSettle();

        engine.pipelineHold = Completer<void>();
        final renderFuture = controller.runOrderedPipeline();
        await tester.pump(const Duration(milliseconds: 30));

        // State 4: Pro Pipeline + Camera-Raw Sliders + Active RenderProgressCard
        allSnapshots.add(await _auditCurrentScreen(
          tester: tester,
          stateId: '04_pro_isp_rendering',
          localeCode: locCode,
          viewport: cfg.size,
          textScale: cfg.scale,
          repaintKey: repaintKey,
          snapshotDir: snapDir,
          tokenCollector: tokenCollector,
          runA11yGuidelines: cfg.size == const Size(1280, 720) && cfg.scale == 1.0,
          exportPng: cfg.exportPng,
        ));

        // Complete background video render -> enters Dual-Video Synchronized Comparison + Output Bar!
        engine.pipelineHold!.complete();
        await renderFuture;
        await tester.pumpAndSettle();
        expect(controller.canDualCompareVideos, isTrue);

        // Scroll Pro inspector to Section 04 (AI, Calibration & Telemetry) while Dual-Video Sync is active.
        controller.setActiveProNode(ProPipelineNode.aiMetrology);
        await tester.pumpAndSettle();

        // State 5: Dual-Video Sync Compare + Species Seek Chips + Output Export Bar + Pro Section 04
        allSnapshots.add(await _auditCurrentScreen(
          tester: tester,
          stateId: '05_dual_video_sync_pro04',
          localeCode: locCode,
          viewport: cfg.size,
          textScale: cfg.scale,
          repaintKey: repaintKey,
          snapshotDir: snapDir,
          tokenCollector: tokenCollector,
          runA11yGuidelines: cfg.size == const Size(1280, 720) && cfg.scale == 1.0,
          exportPng: cfg.exportPng,
        ));

        // State 6: Multi-frame Image Sequence + Filmstrip
        controller.setWorkspaceTab(WorkspaceTab.guided);
        await controller.loadMedia(dirSeq.path);
        await tester.pumpAndSettle();
        allSnapshots.add(await _auditCurrentScreen(
          tester: tester,
          stateId: '06_sequence_filmstrip',
          localeCode: locCode,
          viewport: cfg.size,
          textScale: cfg.scale,
          repaintKey: repaintKey,
          snapshotDir: snapDir,
          tokenCollector: tokenCollector,
          exportPng: cfg.exportPng,
        ));

        // State 7: CalibrationDialog on 1280x720
        if (cfg.size == const Size(1280, 720)) {
          await tester.tap(find.byKey(const Key('btn_calibration')));
          await tester.pumpAndSettle();
          allSnapshots.add(await _auditCurrentScreen(
            tester: tester,
            stateId: '07_calibration_dialog',
            localeCode: locCode,
            viewport: cfg.size,
            textScale: cfg.scale,
            repaintKey: repaintKey,
            snapshotDir: snapDir,
            tokenCollector: tokenCollector,
            exportPng: cfg.exportPng,
          ));
          Navigator.of(tester.element(find.byType(CalibrationDialog))).pop();
          await tester.pumpAndSettle();
        }

        // Unmount before disposing controller so widget listeners detach cleanly.
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
      }
    }

    Map<String, int> sortMapKeys(Map<String, int> src) {
      final keys = src.keys.toList()
        ..sort((a, b) {
          final na = double.tryParse(a);
          final nb = double.tryParse(b);
          if (na != null && nb != null) return na.compareTo(nb);
          return a.compareTo(b);
        });
      return {for (final k in keys) k: src[k]!};
    }

    final fullReport = <String, dynamic>{
      'generatedAt': DateTime.now().toIso8601String(),
      'loadedFonts': loadedFonts,
      'globalTokenEntropy': {
        'fontSizes': sortMapKeys(tokenCollector.fontSizes),
        'bgColors': sortMapKeys(tokenCollector.bgColors),
        'borderColors': sortMapKeys(tokenCollector.borderColors),
        'borderRadii': sortMapKeys(tokenCollector.borderRadii),
      },
      'snapshots': allSnapshots,
    };

    final jsonPath = p.join(outAuditDir, 'ui_layout_audit_report.json');
    final mdPath = p.join(outAuditDir, 'ui_layout_audit_report.md');
    File(jsonPath).writeAsStringSync(const JsonEncoder.withIndent('  ').convert(fullReport));
    File(mdPath).writeAsStringSync(_buildMarkdownSummary(fullReport));

    // Hard CI layout & visual-order regression gates across all 52 audited snapshots.
    expect((tokenCollector.bgColors).length, lessThanOrEqualTo(12));
    expect((tokenCollector.borderColors).length, lessThanOrEqualTo(5));
    expect((tokenCollector.borderRadii).length, lessThanOrEqualTo(4));

    for (final s in allSnapshots) {
      final tag = '${s['stateId']} (${s['locale']} ${s['viewport']} @ ${s['textScale']}x)';
      expect(s['hardLayoutException'], isNull, reason: 'Hard layout exception in $tag');
      expect((s['siblingOverlaps'] as List), isEmpty, reason: 'Sibling overlap in $tag');
      expect((s['sub12pxTexts'] as List), isEmpty, reason: 'Sub-12px micro-font in $tag');
      expect((s['undersizedTargets'] as List), isEmpty, reason: 'Undersized <28px tap target in $tag');
      expect(
        (s['proportionalDynamicNumbers'] as List),
        isEmpty,
        reason: 'Non-tabular dynamic numbers in $tag',
      );
      expect(s['a11yLabelFailure'], isNull, reason: 'Missing semantic tap label in $tag');
      expect(s['a11yContrastFailure'], isNull, reason: 'WCAG AA contrast failure in $tag');

      final align = s['inspectorAlignment'] as Map<String, dynamic>;
      expect(
        (align['sliderToControlRailDriftPx'] as num).toDouble(),
        lessThanOrEqualTo(2.0),
        reason: 'Slider-to-control rail drift > 2px in $tag',
      );

      final borders = s['panelBorderedBoxes'] as Map<String, dynamic>;
      expect(
        (borders['AdvisorPanel'] as num).toInt(),
        lessThanOrEqualTo(10),
        reason: 'AdvisorPanel border noise > 10 in $tag',
      );

      if ((s['textScale'] as num).toDouble() == 1.0) {
        expect(
          (s['horizontalBarOverflows'] as List),
          isEmpty,
          reason: 'Silent horizontal toolbar overflow at 1.0x in $tag: ${s['horizontalBarOverflows']}',
        );
      }
    }
    expect(File(jsonPath).existsSync(), isTrue);
    expect(File(mdPath).existsSync(), isTrue);
  });
}
