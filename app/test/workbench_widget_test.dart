import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'package:openscopy_studio/ffi/openscopy_engine.dart';
import 'package:openscopy_studio/l10n/app_strings.dart';
import 'package:openscopy_studio/main.dart';
import 'package:openscopy_studio/models/calibration_profile.dart';
import 'package:openscopy_studio/models/media_tree_node.dart';
import 'package:openscopy_studio/models/metrology_models.dart';
import 'package:openscopy_studio/models/triage_models.dart';
import 'package:openscopy_studio/state/live_color_matrix.dart';
import 'package:openscopy_studio/state/live_mpv_isp_shader.dart';
import 'package:openscopy_studio/state/workbench_controller.dart';
import 'package:openscopy_studio/widgets/fov_crop_dialog.dart';

class _FakeLiveRecognizerSession implements LiveRecognizerSession {
  String openedPath = '';
  int stepCalls = 0;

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
    stepCalls++;
    return LiveRecognitionSnapshot(
      mediaPath: openedPath,
      videoWidth: 1280,
      videoHeight: 720,
      videoFps: 30.0,
      videoDurationSec: 6.0,
      frameTsMs: playbackTsMs,
      inferMs: 28.0,
      provider: 'DirectML',
      eyepieceCropped: true,
      boxes: [
        DetectionBox(
          x1Norm: 0.25,
          y1Norm: 0.30,
          x2Norm: 0.55,
          y2Norm: 0.65,
          predClass: 'ciliate',
          predZh: '纤毛虫',
          conf: 0.89,
          trackId: 1,
          majorPx: 240.0,
          minorPx: 72.0,
          angleDeg: 35.0,
          areaPx2: 13570.0,
          circularity: 0.56,
          sizeUm: umPerPixel > 0 ? 240.0 * umPerPixel : 0.0,
          minorUm: umPerPixel > 0 ? 72.0 * umPerPixel : 0.0,
          speedPxS: 150.0,
          speedUmS: umPerPixel > 0 ? 150.0 * umPerPixel : 0.0,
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
      EdgeSnapSample(pointNorm: normPoint, snapped: radiusPx > 0, edgeStrength: 42.0);

  @override
  Future<void> dispose() async {}
}

class _FakeOpenScopyEngine implements OpenScopyEngine {
  int analyzeCalls = 0;
  int pipelineCalls = 0;
  int previewIspCalls = 0;
  int cancelCalls = 0;
  int exportSbsCalls = 0;
  int exportTiffCalls = 0;
  double lastTiffUmPerPx = -1.0;
  int simulatedRawWidth = 1280;
  int simulatedRawHeight = 720;
  int? simulatedCroppedSize;
  bool _cancelPending = false;
  Duration triageDelay = Duration.zero;
  Completer<void>? pipelineHold;
  void Function(PipelineProgress)? activeProgressSink;
  PipelineRunOptions? lastPipelineOpts;
  MicroIspParams? lastPreviewIspParams;
  final _FakeLiveRecognizerSession liveSession = _FakeLiveRecognizerSession();

  @override
  bool get isAvailable => true;

  @override
  String get libraryPath => 'fake_openscopy_c_api.dll';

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
    analyzeCalls++;
    if (triageDelay > Duration.zero) {
      await Future<void>.delayed(triageDelay);
    }
    final calibrated = umPerPixel > 0.0;
    final isPollen = inputPath.contains('pollen');
    final isSeq = Directory(inputPath).existsSync();
    return MediaTriageReport(
      ok: true,
      error: '',
      inputPath: inputPath,
      mediaType: isSeq ? 'image_sequence' : 'video',
      width: simulatedRawWidth,
      height: simulatedRawHeight,
      fps: isSeq ? 0.016 : 30.0,
      frameCount: isSeq ? 10 : 180,
      durationSec: isSeq ? 600.0 : 6.0,
      diagnostics: MediaDiagnostics(
        eyepieceDetected: true,
        isDarkfield: false,
        isLowContrast: false,
        colorCastStrength: 0.22,
        vignetteDrop: 0.16,
        flickerDl: 0.4,
        clippedRatio: 0.01,
        maxSharpness: 520.0,
        lpDrift: 0.03,
        zSweepGain: isPollen ? 1.65 : 1.12,
        jitterPx: 1.2,
        calibrated: calibrated,
        mlExecuted: true,
        mlProvider: 'DirectML',
        detectedBioCount: 1,
        detectedArtifactCount: 0,
        fastMovingBio: !isPollen,
        topClassesZh: [isPollen ? '花粉' : '水熊虫'],
        topClassesEn: [isPollen ? 'pollen' : 'tardigrade'],
      ),
      recommendedIspPreset: 'brightfield',
      summaryZh: isPollen
          ? '已导入 1280×720 显微扫焦视频，含目镜黑圈与花粉目标。'
          : '已导入 1280×720 活体显微视频，含目镜黑圈与水熊虫。',
      summaryEn: isPollen
          ? 'Imported 1280x720 focus-sweep clip with eyepiece border and pollen.'
          : 'Imported 1280x720 live microscopy video with eyepiece border and tardigrade.',
      previewRawPath: '',
      previewEnhancedPath: '',
      previewAnnotatedPath: '',
      warnings: calibrated
          ? const []
          : const [
              HealthWarning(
                code: 'uncalibrated',
                titleZh: '尚未绑定物镜物理标定',
                tipZh: '未标定时系统绝不虚构微米数。',
                titleEn: 'Objective physical calibration not set',
                tipEn: 'OpenScopy never fabricates micrometer scale bars without calibration.',
              ),
            ],
      recipes: const [],
      sharpnessCurve: const [0.25, 0.55, 0.92, 1.0, 0.68, 0.30],
      pipelinePlan: OrderedPipelinePlan(
        autoCropEyepiece: true,
        reconMode: isPollen ? 'focus_stack' : 'stabilize',
        stackFusionMode: 0,
        stackMaxFrames: 20,
        enableVisualIsp: true,
        ispPreset: 'brightfield',
        enableAiRecognize: true,
        planSummaryZh: '推荐按序执行管线',
        stepsZh: const ['裁去手机目镜黑圈', '扫焦合成全焦面静态大图', '明场平场与白平衡显影', '原始色度 AI 物种识别'],
        planSummaryEn: 'Recommended 4-step pipeline',
        stepsEn: const [
          'Auto-crop eyepiece black border',
          'Fuse Z-sweep all-in-focus image',
          'Brightfield flat-field & Global 3A grading',
          'Natural-color AI specimen tracking',
        ],
      ),
      elapsedMs: 110.0,
    );
  }

  @override
  void cancelActivePipeline() {
    cancelCalls++;
    _cancelPending = true;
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
    pipelineCalls++;
    lastPipelineOpts = options;
    _cancelPending = false;
    activeProgressSink = onProgress;
    onProgress?.call(const PipelineProgress(
      stepIndex: 1,
      totalSteps: 3,
      progress01: 0.12,
      stageLabel: '几何视野检测与对齐',
    ));
    if (pipelineHold != null && !pipelineHold!.isCompleted) {
      await pipelineHold!.future;
    }
    activeProgressSink = null;
    if (_cancelPending) {
      return const PipelineRunResult(ok: false, cancelled: true, error: '已取消出片');
    }
    final isVideoOut = options.reconMode != 2;
    final outFile = p.join(outputDir, isVideoOut ? 'clean_output.mp4' : 'clean_output.png');
    final beforeFile = p.join(outputDir, 'aligned_before.png');
    const png1x1 = <int>[
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
      0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
      0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
      0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
      0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
      0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
    ];
    File(outFile).writeAsBytesSync(png1x1);
    File(beforeFile).writeAsBytesSync(png1x1);
    return PipelineRunResult(
      ok: true,
      isVideoOutput: isVideoOut,
      primaryOutputPath: outFile,
      beforePreviewPath: beforeFile,
      afterPreviewPath: outFile,
      outputWidth: 960,
      outputHeight: 720,
      framesProcessed: 20,
      uniqueTracks: 2,
      sharpnessGain: isVideoOut ? 1.0 : 3.45,
      eyepieceCropped: options.autoCropEyepiece,
      elapsedMs: 820.0,
      metricsSummaryZh: isVideoOut
          ? '已渲染 180 帧 (960×720) · 相位稳像 · 跟踪个体 2 个'
          : '融合 20 帧 · 清晰度增益 3.45× · 已去目镜黑圈',
      metricsSummaryEn: isVideoOut
          ? 'Rendered 180 frames (960x720) · stabilized · 2 tracked specimens'
          : 'Fused 20 keyframes · sharpness gain 3.45x · eyepiece cropped',
      aiResults: AiRecognitionResults(
        uniqueTracks: 2,
        classCountsZh: isVideoOut ? const {'水熊虫': 2} : const {'花粉': 3},
        classCountsEn: isVideoOut ? const {'tardigrade': 2} : const {'pollen': 3},
        staticBoxes: const [
          DetectionBox(
            x1Norm: 0.2,
            y1Norm: 0.2,
            x2Norm: 0.5,
            y2Norm: 0.6,
            predClass: 'pollen',
            predZh: '花粉',
            conf: 0.91,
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
    previewIspCalls++;
    lastPreviewIspParams = ispParams;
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
    const png1x1 = <int>[
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
      0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
      0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
      0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
      0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
      0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
    ];
    Directory(outDir).createSync(recursive: true);
    final vidPath = p.join(outDir, 'seq_preview.mp4');
    File(vidPath).writeAsStringSync('fake_seq_video');
    final files = Directory(seqDir)
        .listSync()
        .whereType<File>()
        .map((f) => p.basename(f.path))
        .toList()
      ..sort();
    final n = files.isEmpty ? 10 : files.length;
    final names = files.isEmpty ? List.generate(n, (i) => 't00$i.tif') : files;
    final thumbs = <SequenceThumb>[];
    for (var i = 0; i < n; i++) {
      final tp = p.join(outDir, 'thumb_$i.png');
      File(tp).writeAsBytesSync(png1x1);
      thumbs.add(SequenceThumb(frameIndex: i, fileName: names[i], thumbPath: tp));
    }
    return SequencePreviewBundle(
      ok: true,
      videoPath: vidPath,
      frameCount: n,
      fps: previewFps,
      width: 696,
      height: 520,
      durationSec: n / previewFps,
      frameNames: names,
      thumbs: thumbs,
    );
  }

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

  @override
  ScaleBarCalc computeScaleBar({
    required double umPerPixel,
    required double zoomFactor,
    required int imageWidth,
  }) {
    if (umPerPixel <= 0) return const ScaleBarCalc(barPixels: 0, barUm: 0);
    return const ScaleBarCalc(barPixels: 125, barUm: 50.0);
  }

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
  }) async {
    exportSbsCalls++;
    File(outputPath)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('sbs:$leftLabel|$rightLabel');
    return true;
  }

  @override
  Future<EdgeSnapSample?> snapImagePoint({
    required String imagePath,
    required Offset normPoint,
    int radiusPx = 10,
    int patchSide = 21,
  }) async =>
      EdgeSnapSample(pointNorm: normPoint, snapped: radiusPx > 0, edgeStrength: 48.0);

  @override
  Future<bool> exportCalibratedTiff({
    required String inputImagePath,
    required String outputTiffPath,
    double umPerPixel = 0.0,
    String objectiveLabel = '',
    String illuminationLabel = '',
    bool burnScaleBar = false,
  }) async {
    exportTiffCalls++;
    lastTiffUmPerPx = umPerPixel;
    File(outputTiffPath)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(
        umPerPixel > 0 ? 'ImageJ=1.54f\nunit=um\num=$umPerPixel' : 'OpenScopy uncalibrated',
      );
    return true;
  }
}

void main() {
  testWidgets(
      'v4 Workstation: recursive folder tree, non-blocking playback + default live ML ROI, Focus-Stack modal, and Pro Camera-Raw',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1480, 920);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final tmpDir = Directory.systemTemp.createTempSync('openscopy_ui_v4_test_');
    addTearDown(() => tmpDir.deleteSync(recursive: true));

    // Build a multi-level folder tree with 2 video folders + 1 10-frame _seq folder.
    final rootMedia = Directory(p.join(tmpDir.path, 'micro_dataset'))..createSync(recursive: true);
    final dirLive = Directory(p.join(rootMedia.path, '01_live'))..createSync();
    final dirStack = Directory(p.join(rootMedia.path, '02_stack'))..createSync();
    final dirSeq = Directory(p.join(rootMedia.path, '03_timelapse_seq'))..createSync();

    final tardigradePath = p.join(dirLive.path, 'tardigrade_clip.mp4');
    final pollenPath = p.join(dirStack.path, 'pollen_sweep.mp4');
    File(tardigradePath).writeAsStringSync('raw_vid_a');
    File(pollenPath).writeAsStringSync('raw_vid_b');
    for (var i = 0; i < 10; i++) {
      File(p.join(dirSeq.path, 't00$i.tif')).writeAsStringSync('seq_frame');
    }

    final engine = _FakeOpenScopyEngine()..triageDelay = const Duration(milliseconds: 120);
    final calFile = p.join(tmpDir.path, 'cal.json');
    final controller = WorkbenchController(
      engine: engine,
      workRootDir: tmpDir.path,
      defaultModelDir: tmpDir.path,
      sampleDataDir: '',
      calibrationStore: CalibrationStore(calFile),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      OpenScopyStudioApp(controller: controller, enableEmbeddedVideoPlayer: false),
    );

    // 1. Recursive folder tree scan aggregates 10-frame _seq folder into 1 sequence node.
    unawaited(controller.importFolderTree(rootMedia.path, autoSelectFirst: true));
    await tester.pump(const Duration(milliseconds: 15));

    expect(controller.folderTrees.length, 1);
    final leaves = controller.folderTrees.first.flattenSelectableNodes();
    expect(leaves.length, 3); // 2 mp4 videos + 1 aggregated imageSequence!
    expect(leaves.last.kind, MediaNodeKind.imageSequence);
    expect(leaves.last.sequenceFrameCount, 10);

    // 2. Non-blocking playback + default real-time ML ROI BEFORE background triage completes!
    expect(controller.busy, isFalse);
    expect(controller.triageRunning, isTrue);
    expect(controller.showAiOverlay, isTrue);
    expect(find.textContaining('视频源已就绪：tardigrade_clip.mp4'), findsOneWidget);
    expect(find.byKey(const Key('live_roi_overlay_paint')), findsOneWidget);
    expect(find.textContaining('实时ROI (DirectML · 1)'), findsOneWidget);

    // Preemptively click pollen_sweep.mp4 in the folder tree BEFORE tardigrade triage finishes!
    await tester.tap(find.byKey(const Key('tree_media_pollen_sweep.mp4')));
    await tester.pump(const Duration(milliseconds: 10));
    expect(controller.busy, isFalse);
    expect(controller.currentInputPath, p.normalize(pollenPath));
    expect(find.textContaining('视频源已就绪：pollen_sweep.mp4'), findsOneWidget);

    // Wait for background triage of pollen_sweep.mp4 to finish; stale tardigrade must not overwrite.
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
    expect(controller.currentInputPath, p.normalize(pollenPath));
    expect(controller.triageRunning, isFalse);
    expect(controller.stage2ReconMode, 2); // focus_stack for pollen

    // 3. Interactive 2-point ruler metrology & calibration round-trip.
    controller.toggleRulerTool();
    controller.setRulerPoints(const Offset(0.20, 0.50), const Offset(0.40, 0.50));
    await tester.pumpAndSettle();
    expect(controller.rulerDistancePx, closeTo(256.0, 1e-4));
    expect(controller.rulerDistanceUm, 0.0);

    await tester.tap(find.byKey(const Key('btn_calibrate_from_ruler')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('cal_um_input')), '102.4');
    await tester.tap(find.byKey(const Key('cal_save_btn')));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
    expect(controller.activeProfile.isCalibrated, isTrue);
    expect(controller.rulerDistanceUm, closeTo(102.4, 1e-3));
    controller.clearRuler();
    await tester.pumpAndSettle();

    // 4. Focus Stack pops up StaticResultModal directly (no 3D depth map).
    engine.triageDelay = Duration.zero;
    await tester.tap(find.byKey(const Key('btn_run_pipeline')));
    await tester.pumpAndSettle();
    expect(controller.showStaticResultModal, isTrue);
    expect(find.byKey(const Key('static_result_modal')), findsOneWidget);
    expect(find.textContaining('3D高度图'), findsNothing);
    await tester.tap(find.byKey(const Key('btn_close_static_modal')));
    await tester.pumpAndSettle();

    // 5. Click tardigrade_clip.mp4 in tree, switch to Pro Camera-Raw page, and render Dual-Video Sync.
    await tester.tap(find.byKey(const Key('tree_media_tardigrade_clip.mp4')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('专业管线 (Micro-ISP)'));
    await tester.pumpAndSettle();
    expect(controller.isProMode, isTrue);

    await controller.updateCameraRawParams(
      controller.ispParams.copyWith(exposureEv: 0.35, wbTemperature: 0.25),
    );
    await tester.pumpAndSettle();
    expect(controller.displayMode, ViewportDisplayMode.videoPlayer);
    expect(controller.ispParams.useCustomParams, isTrue);
    expect(controller.liveRawMpvIspShader, isNotNull);

    await tester.tap(find.byKey(const Key('btn_pro_render_pipeline')));
    await tester.pumpAndSettle();
    expect(controller.canDualCompareVideos, isTrue);
    expect(find.text('双屏并排'), findsOneWidget);
    expect(find.byKey(const Key('shared_video_seek_slider')), findsOneWidget);
  });

  test('Focus Stack hot-recovers when initial workRootDir denies directory creation (Low-IL errno=5 guard)',
      () async {
    final tmpDir = Directory.systemTemp.createTempSync('openscopy_lowil_guard_');
    addTearDown(() => tmpDir.deleteSync(recursive: true));

    // Create a regular file where a directory is expected so Directory.createSync throws FileSystemException!
    final blockedFileAsDir = File(p.join(tmpDir.path, 'blocked_temp_root'))
      ..writeAsStringSync('not_a_directory');
    final validFallback = p.join(tmpDir.path, 'valid_workspace');

    final resolved = resolveWritableWorkRoot(
      candidates: [
        p.join(blockedFileAsDir.path, 'openscopy_studio_workspace'),
        validFallback,
      ],
    );
    expect(p.normalize(resolved), p.normalize(validFallback));

    final pollenVid = p.join(tmpDir.path, 'pollen_sweep.mp4');
    File(pollenVid).writeAsStringSync('vid');
    final engine = _FakeOpenScopyEngine();
    final controller = WorkbenchController(
      engine: engine,
      workRootDir: p.join(blockedFileAsDir.path, 'openscopy_studio_workspace'),
      defaultModelDir: tmpDir.path,
      sampleDataDir: '',
      calibrationStore: CalibrationStore(p.join(tmpDir.path, 'cal.json')),
    );
    addTearDown(controller.dispose);

    await controller.loadMedia(pollenVid);
    controller.setStage2ReconMode(2); // focus_stack
    await controller.runOrderedPipeline();

    expect(controller.errorMessage, isEmpty);
    expect(controller.hasStaticResultOutput, isTrue);
    expect(controller.showStaticResultModal, isTrue);
    expect(p.equals(controller.workRootDir, p.join(blockedFileAsDir.path, 'openscopy_studio_workspace')),
        isFalse);
  });

  testWidgets(
      'Guided mode allows manual Focus Stack / Timelapse switch and Pro node strip auto-scrolls inspector',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1440, 820);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final tmpDir = Directory.systemTemp.createTempSync('openscopy_ui_guided_scroll_');
    addTearDown(() => tmpDir.deleteSync(recursive: true));

    final clipPath = p.join(tmpDir.path, 'tardigrade_live.mp4');
    File(clipPath).writeAsStringSync('vid');

    final engine = _FakeOpenScopyEngine();
    final controller = WorkbenchController(
      engine: engine,
      workRootDir: tmpDir.path,
      defaultModelDir: tmpDir.path,
      sampleDataDir: '',
      calibrationStore: CalibrationStore(p.join(tmpDir.path, 'cal.json')),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      OpenScopyStudioApp(controller: controller, enableEmbeddedVideoPlayer: false),
    );
    await controller.loadMedia(clipPath);
    await tester.pumpAndSettle();

    // Auto-recommended mode for tardigrade_live.mp4 is stabilize (1).
    expect(controller.recommendedReconMode, 1);
    expect(controller.stage2ReconMode, 1);

    // Manually switch to Focus Stack directly from Guided panel.
    await tester.tap(find.byKey(const Key('guided_mode_stack')));
    await tester.pumpAndSettle();
    expect(controller.stage2ReconMode, 2);
    expect(find.byKey(const Key('guided_stack_fusion_dropdown')), findsOneWidget);
    expect(find.textContaining('一键合成全焦面大图'), findsOneWidget);

    // Manually switch to Timelapse directly from Guided panel.
    await tester.tap(find.byKey(const Key('guided_mode_timelapse')));
    await tester.pumpAndSettle();
    expect(controller.stage2ReconMode, 3);
    expect(find.byKey(const Key('guided_timelapse_sec_slider')), findsOneWidget);

    // Restore auto-recommended mode.
    await tester.tap(find.byKey(const Key('btn_guided_restore_rec')));
    await tester.pumpAndSettle();
    expect(controller.stage2ReconMode, 1);

    // Switch to Pro Pipeline and verify node strip taps auto-scroll the right inspector.
    await tester.tap(find.byKey(const Key('btn_switch_to_pro')));
    await tester.pumpAndSettle();
    final scrollFinder = find.byKey(const Key('pro_inspector_scroll'));
    expect(scrollFinder, findsOneWidget);
    final scrollCtrl = tester.widget<SingleChildScrollView>(scrollFinder).controller!;

    // Tap node 04 -> inspector scrolls down to AI/Metrology section.
    await tester.tap(find.byKey(const Key('pro_node_04')));
    await tester.pumpAndSettle();
    expect(controller.activeProNode, ProPipelineNode.aiMetrology);
    expect(scrollCtrl.offset, greaterThan(150.0));

    // Tap node 01 -> inspector scrolls back to top.
    await tester.tap(find.byKey(const Key('pro_node_01')));
    await tester.pumpAndSettle();
    expect(controller.activeProNode, ProPipelineNode.cropTrim);
    expect(scrollCtrl.offset, lessThan(20.0));

    // Manual scroll away then re-tap already-selected node 01 -> still scrolls back to top.
    scrollCtrl.jumpTo(300.0);
    await tester.pump();
    expect(scrollCtrl.offset, closeTo(300.0, 1.0));
    await tester.tap(find.byKey(const Key('pro_node_01')));
    await tester.pumpAndSettle();
    expect(scrollCtrl.offset, lessThan(20.0));
  });

  testWidgets('Adjusting Light & WB during video playback keeps playback live and updates ColorFiltered matrix',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1440, 860);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    // Pure math checks matching C++ MicroIsp Stage 4 & Stage 6 sign conventions.
    final mBrightWarm = buildLiveVideoColorMatrix(
      enableIsp: true,
      params: const MicroIspParams.neutral(exposureEv: 1.0, wbTemperature: 0.8),
    )!;
    final mDarkCool = buildLiveVideoColorMatrix(
      enableIsp: true,
      params: const MicroIspParams.neutral(exposureEv: -1.0, wbTemperature: -0.8),
    )!;
    // Row sums for neutral gray R, G, B output are at [0..2], [5..7], [10..12].
    final warmR = mBrightWarm[0] + mBrightWarm[1] + mBrightWarm[2];
    final warmB = mBrightWarm[10] + mBrightWarm[11] + mBrightWarm[12];
    final coolR = mDarkCool[0] + mDarkCool[1] + mDarkCool[2];
    final coolB = mDarkCool[10] + mDarkCool[11] + mDarkCool[12];
    expect(warmR, greaterThan(warmB));
    expect(coolB, greaterThan(coolR));
    expect(mBrightWarm[5] + mBrightWarm[6] + mBrightWarm[7],
        greaterThan((mDarkCool[5] + mDarkCool[6] + mDarkCool[7]) * 1.5));

    // Strict neutral config produces null matrix and null GLSL shader.
    expect(
      buildLiveVideoColorMatrix(enableIsp: true, params: const MicroIspParams.neutral()),
      isNull,
    );
    expect(
      buildLiveMpvMicroIspShader(enableIsp: true, params: const MicroIspParams.neutral()),
      isNull,
    );

    // Post-render delta matrix & delta GLSL shader are null when unchanged, non-null when sliders change.
    const ren = MicroIspParams(exposureEv: 0.2, wbTemperature: 0.1, contrast: 20.0);
    expect(
      buildLiveVideoColorMatrix(
        enableIsp: true,
        params: ren,
        renderedEnableIsp: true,
        renderedParams: ren,
      ),
      isNull,
    );
    expect(
      buildLiveMpvMicroIspShader(
        enableIsp: true,
        params: ren,
        renderedEnableIsp: true,
        renderedParams: ren,
      ),
      isNull,
    );
    final delta = buildLiveVideoColorMatrix(
      enableIsp: true,
      params: ren.copyWith(exposureEv: 1.0),
      renderedEnableIsp: true,
      renderedParams: ren,
    );
    expect(delta, isNotNull);
    expect(delta![5] + delta[6] + delta[7], greaterThan(1.2));

    // Widget integration: adjusting Exposure & WB in Pro Pipeline video playback keeps videoPlayer mode.
    final tmpDir = Directory.systemTemp.createTempSync('openscopy_ui_live_wb_');
    addTearDown(() => tmpDir.deleteSync(recursive: true));
    final clipPath = p.join(tmpDir.path, 'tardigrade_live.mp4');
    File(clipPath).writeAsStringSync('vid');

    final engine = _FakeOpenScopyEngine();
    final controller = WorkbenchController(
      engine: engine,
      workRootDir: tmpDir.path,
      defaultModelDir: tmpDir.path,
      sampleDataDir: '',
      calibrationStore: CalibrationStore(p.join(tmpDir.path, 'cal.json')),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      OpenScopyStudioApp(controller: controller, enableEmbeddedVideoPlayer: false),
    );
    await controller.loadMedia(clipPath);
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('btn_switch_to_pro')));
    await tester.pumpAndSettle();
    expect(controller.displayMode, ViewportDisplayMode.videoPlayer);

    // Scroll to Micro-ISP section and adjust Exposure EV + WB Temperature sliders directly.
    await tester.tap(find.byKey(const Key('pro_node_03')));
    await tester.pumpAndSettle();
    final evSliderFinder = find.byKey(const Key('slider_exposure_ev'));
    await tester.ensureVisible(evSliderFinder);
    await tester.pumpAndSettle();
    tester.widget<Slider>(evSliderFinder).onChanged!(0.9);
    await tester.pumpAndSettle();

    final wbSliderFinder = find.byKey(const Key('slider_wb_temp'));
    await tester.ensureVisible(wbSliderFinder);
    await tester.pumpAndSettle();
    tester.widget<Slider>(wbSliderFinder).onChanged!(0.7);
    await tester.pumpAndSettle();

    // Must remain in live videoPlayer A/B split-wipe mode during grading without requiring full render.
    expect(controller.displayMode, ViewportDisplayMode.videoPlayer);
    expect(controller.canLiveAbGradeVideo, isTrue);
    expect(controller.hasVideoAbCompare, isTrue);
    expect(controller.videoCompareLayout, VideoCompareLayout.splitWipe);
    expect(find.byKey(const Key('video_ab_compare_switcher')), findsOneWidget);
    expect(find.textContaining('光影 / 白平衡生效中'), findsNothing);
    final liveMat = controller.activeEnhPlayerColorMatrix!;
    expect(liveMat[0] + liveMat[1] + liveMat[2],
        greaterThan(liveMat[10] + liveMat[11] + liveMat[12]));
    expect(liveMat[5] + liveMat[6] + liveMat[7], greaterThan(1.2));
    final cf = tester.widget<ColorFiltered>(find.byKey(const Key('live_video_color_filter')));
    expect(cf.colorFilter, ColorFilter.matrix(liveMat));

    // Switching A/B layout to Original Only shows identity color; back to Split-Wipe restores live grade.
    controller.setVideoCompareLayout(VideoCompareLayout.singleOriginal);
    await tester.pumpAndSettle();
    final cfOrig = tester.widget<ColorFiltered>(find.byKey(const Key('live_video_color_filter')));
    expect(cfOrig.colorFilter, const ColorFilter.matrix(kIdentityColorMatrix));
    controller.setVideoCompareLayout(VideoCompareLayout.splitWipe);
    await tester.pumpAndSettle();

    // Record CNN inference call count & opened media path BEFORE grading adjustments:
    // CNN detection in A/B grading must run strictly on the original raw media only.
    final rawOpenedBeforeGrading = engine.liveSession.openedPath;
    final cnnStepCallsBeforeGrading = engine.liveSession.stepCalls;
    expect(p.equals(rawOpenedBeforeGrading, clipPath), isTrue);

    // Adjusting Tone (Contrast, Highlights, Shadows, Whites, Blacks), Color (Vibrance, Saturation),
    // and Detail (Clarity) must stay in live playback and update the mpv GPU Micro-ISP shader.
    for (final entry in const <(String, double)>[
      ('slider_contrast', 42.0),
      ('slider_highlights', -48.0),
      ('slider_shadows', 36.0),
      ('slider_whites', 20.0),
      ('slider_blacks', -18.0),
      ('slider_vibrance', 30.0),
      ('slider_saturation', -15.0),
      ('slider_clarity', 55.0),
    ]) {
      final f = find.byKey(Key(entry.$1));
      await tester.ensureVisible(f);
      await tester.pumpAndSettle();
      tester.widget<Slider>(f).onChanged!(entry.$2);
      await tester.pumpAndSettle();
    }

    // CNN inference session must remain bound strictly to the original raw file and never re-run on slider drags.
    expect(p.equals(engine.liveSession.openedPath, clipPath), isTrue);
    expect(engine.liveSession.stepCalls, equals(cnnStepCallsBeforeGrading));

    expect(controller.displayMode, ViewportDisplayMode.videoPlayer);
    final shaderSrc = controller.liveRawMpvIspShader;
    expect(shaderSrc, isNotNull);
    expect(shaderSrc!, contains('//!HOOK MAIN'));
    expect(shaderSrc, contains('const int kHasGtm = 1;'));
    expect(shaderSrc, contains('const vec4 kGtmD0 ='));
    expect(shaderSrc, isNot(contains('if (t < 8.0)')));
    expect(shaderSrc, contains('const float kClarity = 55.00000;'));
    expect(shaderSrc, contains('const float kVibrance = 30.00000;'));
    expect(shaderSrc, contains('const float kSaturation = -15.00000;'));
    // Must stay strict GLSL ES 1.00 (no array constructors / dynamic indexing) for Windows ANGLE GLES 2.0.
    expect(shaderSrc, isNot(contains('float[65](')));
    expect(shaderSrc, isNot(contains('float[8](')));
    expect(shaderSrc, isNot(contains('kGtmLut[')));
    expect(
      buildLiveMpvMicroIspShader(
        enableIsp: false,
        params: const MicroIspParams(contrast: 45.0, clarity: 60.0),
      ),
      isNull,
    );

    // Bypassing Node 03 immediately removes live color filter & shader while staying in videoPlayer mode.
    await tester.tap(find.byKey(const Key('btn_bypass_isp_node')));
    await tester.pumpAndSettle();
    expect(controller.displayMode, ViewportDisplayMode.videoPlayer);
    expect(controller.liveRawVideoColorMatrix, isNull);
    expect(controller.liveRawMpvIspShader, isNull);
    expect(find.text('原视频实时预览'), findsOneWidget);
  });

  testWidgets('Image sequence opens in playable sequence viewport with clickable thumbnail filmstrip',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1440, 860);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final tmpDir = Directory.systemTemp.createTempSync('openscopy_ui_seq_filmstrip_');
    addTearDown(() => tmpDir.deleteSync(recursive: true));
    final seqDir = Directory(p.join(tmpDir.path, '04_ctc_seq'))..createSync();
    for (var i = 0; i < 10; i++) {
      File(p.join(seqDir.path, 't00$i.tif')).writeAsStringSync('frame_$i');
    }

    final engine = _FakeOpenScopyEngine();
    final controller = WorkbenchController(
      engine: engine,
      workRootDir: tmpDir.path,
      defaultModelDir: tmpDir.path,
      sampleDataDir: '',
      calibrationStore: CalibrationStore(p.join(tmpDir.path, 'cal.json')),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      OpenScopyStudioApp(controller: controller, enableEmbeddedVideoPlayer: false),
    );
    await controller.loadMedia(seqDir.path);
    await tester.pumpAndSettle();

    expect(controller.isActiveImageSequence, isTrue);
    expect(controller.activeSequencePreview, isNotNull);
    expect(controller.displayMode, ViewportDisplayMode.videoPlayer);
    expect(find.byKey(const Key('sequence_filmstrip')), findsOneWidget);
    expect(find.textContaining('图像序列（共 10 帧'), findsOneWidget);
    expect(find.byKey(const Key('shared_video_seek_slider')), findsOneWidget);

    // Click thumbnail #6 (frameIndex = 5 -> t005.tif) and verify playback timeline seeks accurately.
    await tester.tap(find.byKey(const Key('seq_thumb_5')));
    await tester.pumpAndSettle();
    expect(controller.playbackPositionSec, greaterThan(0.35));
    expect(find.textContaining('t005.tif'), findsWidgets);
  });

  testWidgets(
      'One-click pipeline runs non-blocking: right spinner, left tree echo, Pro strip echo, and live clip switching',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1480, 880);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final tmpDir = Directory.systemTemp.createTempSync('openscopy_ui_nonblocking_');
    addTearDown(() => tmpDir.deleteSync(recursive: true));
    final rootMedia = Directory(p.join(tmpDir.path, 'media'))..createSync();
    final pollenPath = p.join(rootMedia.path, 'pollen_sweep.mp4');
    final tardigradePath = p.join(rootMedia.path, 'tardigrade_clip.mp4');
    File(pollenPath).writeAsStringSync('vid_a');
    File(tardigradePath).writeAsStringSync('vid_b');

    final hold = Completer<void>();
    final engine = _FakeOpenScopyEngine()..pipelineHold = hold;
    final controller = WorkbenchController(
      engine: engine,
      workRootDir: tmpDir.path,
      defaultModelDir: tmpDir.path,
      sampleDataDir: '',
      calibrationStore: CalibrationStore(p.join(tmpDir.path, 'cal.json')),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      OpenScopyStudioApp(controller: controller, enableEmbeddedVideoPlayer: false),
    );
    await controller.importFolderTree(rootMedia.path, autoSelectFirst: true);
    await tester.pumpAndSettle();
    expect(controller.currentInputPath, p.normalize(pollenPath));

    // Trigger 1-click export on pollen_sweep.mp4 while holding it mid-flight.
    await tester.tap(find.byKey(const Key('btn_run_pipeline')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(controller.busy, isTrue);
    expect(controller.isActiveClipRendering, isTrue);
    expect(find.byKey(const Key('right_panel_render_spinner')), findsOneWidget);
    expect(find.byKey(const Key('tree_rendering_badge_pollen_sweep.mp4')), findsOneWidget);

    // While pollen_sweep.mp4 is still rendering, switch to tardigrade_clip.mp4 and use playback controls!
    await tester.tap(find.byKey(const Key('tree_media_tardigrade_clip.mp4')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(controller.currentInputPath, p.normalize(tardigradePath));
    expect(controller.isActiveClipRendering, isFalse);
    // Left tree still echoes rendering badge on pollen_sweep.mp4.
    expect(find.byKey(const Key('tree_rendering_badge_pollen_sweep.mp4')), findsOneWidget);
    // Center playback button remains tappable and unblocked.
    await tester.tap(find.byKey(const Key('btn_play_pause')));
    await tester.pump();

    // Switching to Pro Pipeline echoes rendering status in both top strip and right panel.
    await tester.tap(find.byKey(const Key('btn_switch_to_pro')));
    await tester.pump();
    expect(find.byKey(const Key('pro_strip_rendering_badge')), findsOneWidget);
    expect(find.byKey(const Key('right_panel_render_spinner')), findsOneWidget);

    // Finish background render of pollen_sweep.mp4: must NOT hijack active tardigrade_clip.mp4 viewport!
    hold.complete();
    await tester.pumpAndSettle();
    expect(controller.busy, isFalse);
    expect(controller.currentInputPath, p.normalize(tardigradePath));
    expect(controller.showStaticResultModal, isFalse);
    expect(controller.clipEntryForPath(pollenPath)?.pipelineOutput?.ok, isTrue);
  });

  test('MediaTreeNode keeps unrelated specimen photo folder expanded while folding numbered sequences', () {
    final tmpDir = Directory.systemTemp.createTempSync('openscopy_tree_seq_guard_');
    addTearDown(() => tmpDir.deleteSync(recursive: true));

    final goldenInputs = Directory(p.join(tmpDir.path, 'golden_inputs'))..createSync();
    const names = [
      '01_tardigrade.png',
      '02_diatom.png',
      '03_spores.png',
      '04_darkfield_daphnia.png',
      '05_ciliate.png',
      '06_rotifer.png',
      '07_ciliate_divides.png',
      '08_water_bear.png',
      '09_neg_empty.png',
    ];
    for (final n in names) {
      File(p.join(goldenInputs.path, n)).writeAsStringSync('img');
    }
    final realSeq = Directory(p.join(tmpDir.path, '04_ctc_seq'))..createSync();
    for (var i = 0; i < 10; i++) {
      File(p.join(realSeq.path, 't00$i.tif')).writeAsStringSync('seq');
    }

    final goldenNode = MediaTreeNode.scanDirectory(goldenInputs.path)!;
    expect(goldenNode.kind, MediaNodeKind.folder);
    expect(goldenNode.children.length, 9);
    expect(goldenNode.children.every((c) => c.kind == MediaNodeKind.mediaFile && !c.isVideoFile), isTrue);

    final seqNode = MediaTreeNode.scanDirectory(realSeq.path)!;
    expect(seqNode.kind, MediaNodeKind.imageSequence);
    expect(seqNode.sequenceFrameCount, 10);
  });

  testWidgets(
      'Background render shows determinate progress bar and requires confirmation before force-cancelling',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1480, 880);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final tmpDir = Directory.systemTemp.createTempSync('openscopy_ui_progress_cancel_');
    addTearDown(() => tmpDir.deleteSync(recursive: true));
    final rootMedia = Directory(p.join(tmpDir.path, 'media'))..createSync();
    final clipPath = p.join(rootMedia.path, 'tardigrade_clip.mp4');
    File(clipPath).writeAsStringSync('vid');

    final hold = Completer<void>();
    final engine = _FakeOpenScopyEngine()..pipelineHold = hold;
    final controller = WorkbenchController(
      engine: engine,
      workRootDir: tmpDir.path,
      defaultModelDir: tmpDir.path,
      sampleDataDir: '',
      calibrationStore: CalibrationStore(p.join(tmpDir.path, 'cal.json')),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      OpenScopyStudioApp(controller: controller, enableEmbeddedVideoPlayer: false),
    );
    await controller.importFolderTree(rootMedia.path, autoSelectFirst: true);
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('btn_run_pipeline')));
    await tester.pump();

    // Push real-time progress update and verify determinate bar + percentage in right & left panels.
    engine.activeProgressSink?.call(const PipelineProgress(
      stepIndex: 2,
      totalSteps: 3,
      progress01: 0.42,
      stageLabel: '按序流式渲染视频',
    ));
    await tester.pump();
    final bar = tester.widget<LinearProgressIndicator>(
      find.byKey(const Key('right_panel_render_progress')),
    );
    expect(bar.value, closeTo(0.42, 1e-6));
    expect(find.text('42%'), findsOneWidget);
    expect(find.text('出片中 42%'), findsOneWidget);

    // Tap force-cancel -> confirmation dialog MUST appear and NOT cancel yet.
    await tester.tap(find.byKey(const Key('btn_force_cancel_pipeline')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byKey(const Key('dialog_confirm_cancel_pipeline')), findsOneWidget);
    expect(engine.cancelCalls, 0);
    expect(controller.busy, isTrue);

    // Dismissing dialog ("继续出片") keeps background export running.
    await tester.tap(find.byKey(const Key('btn_cancel_dialog_keep')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byKey(const Key('dialog_confirm_cancel_pipeline')), findsNothing);
    expect(engine.cancelCalls, 0);
    expect(controller.busy, isTrue);

    // Confirming force-cancel ("确认强制取消") cancels cleanly with no error banner.
    await tester.tap(find.byKey(const Key('btn_force_cancel_pipeline')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.byKey(const Key('btn_cancel_dialog_confirm')));
    await tester.pumpAndSettle();
    expect(engine.cancelCalls, 1);
    expect(controller.busy, isFalse);
    expect(controller.errorMessage, isEmpty);
    expect(controller.lastOutput, isNull);
  });

  testWidgets(
      'English mode renders zero CJK characters across Home, Guided, Pro, Dialogs, and exports Side-by-Side',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1520, 940);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final tmpDir = Directory.systemTemp.createTempSync('openscopy_ui_en_i18n_');
    addTearDown(() => tmpDir.deleteSync(recursive: true));

    // Locale resolution & persistence contract.
    final settingsRoot = Directory(p.join(tmpDir.path, 'settings_root'))..createSync();
    expect(
      resolveInitialAppLocale(settingsRoot.path, systemLocaleOverride: 'en-US'),
      AppLocale.en,
    );
    expect(
      resolveInitialAppLocale(settingsRoot.path, systemLocaleOverride: 'de-DE'),
      AppLocale.en,
    );
    expect(
      resolveInitialAppLocale(settingsRoot.path, systemLocaleOverride: 'zh-CN'),
      AppLocale.zh,
    );

    final mediaRoot = Directory(p.join(tmpDir.path, 'samples'))..createSync();
    final pollenPath = p.join(mediaRoot.path, 'pollen_sweep.mp4');
    final livePath = p.join(mediaRoot.path, 'tardigrade_clip.mp4');
    File(pollenPath).writeAsStringSync('vid_p');
    File(livePath).writeAsStringSync('vid_l');

    final engine = _FakeOpenScopyEngine();
    final controller = WorkbenchController(
      engine: engine,
      workRootDir: settingsRoot.path,
      defaultModelDir: settingsRoot.path,
      sampleDataDir: mediaRoot.path,
      calibrationStore: CalibrationStore(p.join(settingsRoot.path, 'cal.json')),
      locale: AppLocale.zh,
    );
    addTearDown(controller.dispose);

    final cjkRx = RegExp(r'[\u4e00-\u9fff]');
    List<String> findUnexpectedCjkStrings() {
      final hits = <String>[];
      for (final w in tester.allWidgets) {
        String? s;
        if (w is Text) {
          s = w.data ?? w.textSpan?.toPlainText();
        } else if (w is RichText) {
          s = w.text.toPlainText();
        }
        if (s != null && s.trim() != '中文' && cjkRx.hasMatch(s)) {
          hits.add(s);
        }
      }
      return hits;
    }

    await tester.pumpWidget(
      OpenScopyStudioApp(controller: controller, enableEmbeddedVideoPlayer: false),
    );
    await tester.pumpAndSettle();

    // Switch live from Chinese -> English via top-bar button and verify persistence.
    await tester.tap(find.byKey(const Key('btn_toggle_locale')));
    await tester.pumpAndSettle();
    expect(controller.locale, AppLocale.en);
    expect(
      resolveInitialAppLocale(settingsRoot.path, systemLocaleOverride: 'zh-CN'),
      AppLocale.en,
    );
    expect(findUnexpectedCjkStrings(), isEmpty);

    // 1. Artifact Reference Guide dialog in English.
    await tester.tap(find.byKey(const Key('btn_artifact_guide')));
    await tester.pumpAndSettle();
    expect(findUnexpectedCjkStrings(), isEmpty);
    await tester.tap(find.text('Got It'));
    await tester.pumpAndSettle();

    // 2. Import folder tree, Guided panel, Ruler & Calibration Dialog in English.
    await controller.importFolderTree(mediaRoot.path, autoSelectFirst: true);
    await tester.pumpAndSettle();
    controller.toggleRulerTool();
    await tester.pumpAndSettle();
    expect(findUnexpectedCjkStrings(), isEmpty);

    await tester.tap(find.byKey(const Key('btn_calibration')));
    await tester.pumpAndSettle();
    expect(findUnexpectedCjkStrings(), isEmpty);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    controller.clearRuler();
    await tester.pumpAndSettle();

    // 3. Focus Stack StaticResultModal + Side-by-Side export in English.
    await tester.tap(find.byKey(const Key('btn_run_pipeline')));
    await tester.pumpAndSettle();
    expect(controller.showStaticResultModal, isTrue);
    expect(find.byKey(const Key('btn_export_sbs_png')), findsOneWidget);
    expect(findUnexpectedCjkStrings(), isEmpty);
    final sbsPngOut = p.join(tmpDir.path, 'sbs_out.png');
    expect(await controller.exportSideBySideComparison(sbsPngOut), isTrue);
    expect(File(sbsPngOut).existsSync(), isTrue);
    expect(engine.exportSbsCalls, 1);
    await tester.tap(find.byKey(const Key('btn_close_static_modal')));
    await tester.pumpAndSettle();

    // 4. Pro Pipeline, Micro-ISP grading, and Dual-Video output action bar in English.
    await tester.tap(find.byKey(const Key('tree_media_tardigrade_clip.mp4')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('btn_switch_to_pro')));
    await tester.pumpAndSettle();
    expect(findUnexpectedCjkStrings(), isEmpty);

    await tester.tap(find.byKey(const Key('btn_pro_render_pipeline')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('btn_export_sbs_mp4')), findsOneWidget);
    expect(findUnexpectedCjkStrings(), isEmpty);

    // Toggle back to Chinese cleanly.
    await tester.tap(find.byKey(const Key('btn_toggle_locale')));
    await tester.pumpAndSettle();
    expect(controller.locale, AppLocale.zh);
    expect(find.text('双屏并排'), findsOneWidget);
  });

  test(
      'P0-P2 Metrology: crop-invariant um/px, BoxFit projection, 5 vector tools, hemocytometer density, and UTF-8 BOM CSV',
      () async {
    final tmpDir = Directory.systemTemp.createTempSync('openscopy_metrology_p0_p2_');
    addTearDown(() => tmpDir.deleteSync(recursive: true));

    final clip1080 = p.join(tmpDir.path, 'pollen_1080.mp4');
    final clip4k = p.join(tmpDir.path, 'pollen_4k.mp4');
    File(clip1080).writeAsStringSync('vid_1080');
    File(clip4k).writeAsStringSync('vid_4k');

    final engine = _FakeOpenScopyEngine()
      ..simulatedRawWidth = 1920
      ..simulatedRawHeight = 1080;
    final controller = WorkbenchController(
      engine: engine,
      workRootDir: p.join(tmpDir.path, 'ws'),
    );
    addTearDown(controller.dispose);

    await controller.loadMedia(clip1080);
    expect(controller.rawSensorWidth, 1920);

    // 1. Calibrate 200 px = 100 um on 1920x1080 raw video -> 0.50 um/px.
    controller.setRulerPoints(const Offset(0.25, 0.50), const Offset(0.25 + 200.0 / 1920.0, 0.50));
    expect(controller.rulerDistancePx, closeTo(200.0, 1e-3));
    final cal = controller.saveCalibrationFromRuler(
      knownUm: 100.0,
      name: '40x Stage Micrometer',
      objectiveLabel: '40x',
      illuminationLabel: 'Brightfield',
    );
    expect(cal, isNotNull);
    expect(controller.effectiveUmPerPixel, closeTo(0.50, 1e-6));

    // Simulate Stage 1 Eyepiece Crop producing a 960x960 cropped Focus Stack image:
    // physical pixel pitch MUST stay 0.50 um/px (0% drift, never doubled to 1.00 um/px!).
    controller.activeClip!.pipelineOutput = PipelineRunResult(
      ok: true,
      isVideoOutput: false,
      primaryOutputPath: clip1080,
      outputWidth: 960,
      outputHeight: 960,
      eyepieceCropped: true,
    );
    controller.showStaticResultModal = true;
    expect(controller.activeImageWidth, 960);
    expect(controller.rawSensorWidth, 1920);
    expect(controller.effectiveUmPerPixel, closeTo(0.50, 1e-6));

    // Full-FOV 4K (3840x2160) capture on the same objective MUST rescale um/px to 0.25.
    engine
      ..simulatedRawWidth = 3840
      ..simulatedRawHeight = 2160;
    await controller.loadMedia(clip4k);
    expect(controller.rawSensorWidth, 3840);
    expect(controller.effectiveUmPerPixel, closeTo(0.25, 1e-6));

    // Switch back to 1080p clip for 960x960 cropped canvas geometry verification.
    engine
      ..simulatedRawWidth = 1920
      ..simulatedRawHeight = 1080;
    await controller.loadMedia(clip1080);
    controller.showStaticResultModal = true;
    controller.clearAllMeasurements();

    // 2. BoxFit.contain projection: 960x960 square inside 1280x720 stage sits at x=[280, 1000].
    final xf = BoxFitImageTransform.fromViewport(
      viewportSize: const Size(1280, 720),
      canvasWidth: 960,
      canvasHeight: 960,
    );
    expect(xf.imageRect.left, closeTo(280.0, 1e-4));
    expect(xf.imageRect.width, closeTo(720.0, 1e-4));
    final nLeft = xf.screenToImageNorm(const Offset(280.0, 360.0));
    final nRight = xf.screenToImageNorm(const Offset(1000.0, 360.0));
    expect(MetrologyGeometry.lineDistancePx(nLeft, nRight, 960, 960), closeTo(960.0, 1e-4));

    // 3. All 5 vector geometry primitives + collinear safeguard.
    // M1: Line 200 px -> 100.0 um.
    final mLine = controller.addCompletedMeasurement(
      MetrologyTool.line,
      const [Offset(0.10, 0.20), Offset(0.10 + 200.0 / 960.0, 0.20)],
    );
    expect(
      mLine.evaluate(canvasWidth: 960, canvasHeight: 960, umPerPixel: 0.50, zh: true).primaryVal,
      closeTo(100.0, 1e-3),
    );

    // M2: Parallel rail perpendicular distance (horizontal base y=100, point at y=180 -> 80 px = 40 um).
    final mPar = controller.addCompletedMeasurement(
      MetrologyTool.parallel,
      const [
        Offset(100.0 / 960.0, 100.0 / 960.0),
        Offset(500.0 / 960.0, 100.0 / 960.0),
        Offset(320.0 / 960.0, 180.0 / 960.0),
      ],
    );
    expect(
      mPar.evaluate(canvasWidth: 960, canvasHeight: 960, umPerPixel: 0.50, zh: true).primaryVal,
      closeTo(40.0, 1e-3),
    );

    // M3: 3-point circle around (480, 480) radius 100 px -> diameter 200 px = 100.0 um.
    final mCir = controller.addCompletedMeasurement(
      MetrologyTool.circle3Pt,
      const [
        Offset(380.0 / 960.0, 480.0 / 960.0),
        Offset(480.0 / 960.0, 380.0 / 960.0),
        Offset(580.0 / 960.0, 480.0 / 960.0),
      ],
    );
    expect(
      mCir.evaluate(canvasWidth: 960, canvasHeight: 960, umPerPixel: 0.50, zh: true).primaryVal,
      closeTo(100.0, 1e-3),
    );
    expect(
      MetrologyGeometry.fitCircle3Pt(
        const Offset(0.1, 0.1),
        const Offset(0.2, 0.2),
        const Offset(0.3, 0.3),
        960,
        960,
      ).valid,
      isFalse,
    );

    // M4: 3-point angle -> 90.0 deg.
    final mAng = controller.addCompletedMeasurement(
      MetrologyTool.angle3Pt,
      const [
        Offset(600.0 / 960.0, 300.0 / 960.0),
        Offset(300.0 / 960.0, 300.0 / 960.0),
        Offset(300.0 / 960.0, 600.0 / 960.0),
      ],
    );
    expect(
      mAng.evaluate(canvasWidth: 960, canvasHeight: 960, umPerPixel: 0.50, zh: true).primaryVal,
      closeTo(90.0, 1e-3),
    );

    // M5: Polygon 200x100 px rectangle -> 20000 px^2 * 0.25 = 5000 um^2, perim 600 px = 300 um.
    final mPoly = controller.addCompletedMeasurement(
      MetrologyTool.polygonArea,
      const [
        Offset(100.0 / 960.0, 100.0 / 960.0),
        Offset(300.0 / 960.0, 100.0 / 960.0),
        Offset(300.0 / 960.0, 200.0 / 960.0),
        Offset(100.0 / 960.0, 200.0 / 960.0),
      ],
    );
    final polyEv = mPoly.evaluate(canvasWidth: 960, canvasHeight: 960, umPerPixel: 0.50, zh: true);
    expect(polyEv.primaryVal, closeTo(5000.0, 1e-2));
    expect(polyEv.secondaryVal, closeTo(300.0, 1e-2));
    expect(controller.measurements.length, 5);

    // 4. Neubauer 0.10 mm hemocytometer chamber volume concentration:
    // 1 cell in 1.0 mm x 1.0 mm FOV (2000x2000 px @ 0.50 um/px) at 0.10 mm depth = 10,000 cells/mL.
    final pop = PopulationMetrologySummary.compute(
      boxes: const [
        DetectionBox(
          x1Norm: 0.2,
          y1Norm: 0.2,
          x2Norm: 0.3,
          y2Norm: 0.3,
          predClass: 'chlorella',
          predZh: '小球藻',
          conf: 0.92,
          trackId: 1,
          sizeUm: 8.5,
          minorUm: 8.2,
        ),
      ],
      canvasWidth: 2000,
      canvasHeight: 2000,
      umPerPixel: 0.50,
      zh: true,
      chamberDepthMm: 0.10,
    );
    expect(pop.fovAreaMm2, closeTo(1.0, 1e-6));
    expect(pop.densityPerMm2, closeTo(1.0, 1e-6));
    expect(pop.cellsPerMl, closeTo(10000.0, 1e-2));
    expect(pop.d50Length, closeTo(8.5, 1e-4));

    // 5. Export UTF-8 with BOM CSV & calibrated ImageJ TIFF.
    controller.setUseHemocytometerChamber(true);
    final csvPath = p.join(tmpDir.path, 'report.csv');
    expect(await controller.exportMetrologyCsv(csvPath), isTrue);
    final csvBytes = File(csvPath).readAsBytesSync();
    expect(csvBytes.sublist(0, 3), equals([0xEF, 0xBB, 0xBF]));
    final csvText = String.fromCharCodes(csvBytes.sublist(3));
    expect(csvText, contains('Summary,ScaleFactor,0.500000,um/px'));
    expect(csvText, contains('M3'));
    expect(csvText, contains('M5'));

    final tifPath = p.join(tmpDir.path, 'calibrated.tif');
    expect(await controller.exportCalibratedImageJTiff(tifPath), isTrue);
    expect(engine.exportTiffCalls, 1);
    expect(engine.lastTiffUmPerPx, closeTo(0.50, 1e-6));
  });

  testWidgets(
      'Media bin removes imported folders and standalone clips without touching disk files',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1480, 880);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final tmpDir = Directory.systemTemp.createTempSync('openscopy_remove_bin_');
    addTearDown(() => tmpDir.deleteSync(recursive: true));

    final dirA = Directory(p.join(tmpDir.path, 'folder_a'))..createSync();
    final dirB = Directory(p.join(tmpDir.path, 'folder_b'))..createSync();
    final clipA = p.join(dirA.path, 'tardigrade_a.mp4');
    final clipB = p.join(dirB.path, 'pollen_b.mp4');
    final standalone = p.join(tmpDir.path, 'single_clip.mp4');
    File(clipA).writeAsStringSync('vid_a');
    File(clipB).writeAsStringSync('vid_b');
    File(standalone).writeAsStringSync('vid_s');

    final engine = _FakeOpenScopyEngine();
    final controller = WorkbenchController(
      engine: engine,
      workRootDir: p.join(tmpDir.path, 'ws'),
      sampleDataDir: '',
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      OpenScopyStudioApp(controller: controller, enableEmbeddedVideoPlayer: false),
    );
    await controller.importFolderTree(dirA.path, autoSelectFirst: true);
    await controller.importFolderTree(dirB.path, autoSelectFirst: false);
    await controller.loadMedia(standalone);
    await tester.pumpAndSettle();

    expect(controller.folderTrees.length, 2);
    expect(find.byKey(const Key('btn_remove_folder_folder_a')), findsOneWidget);
    expect(find.byKey(const Key('btn_remove_folder_folder_b')), findsOneWidget);

    // Remove folder_a via UI button; disk files MUST stay intact.
    await tester.tap(find.byKey(const Key('btn_remove_folder_folder_a')));
    await tester.pumpAndSettle();
    expect(controller.folderTrees.length, 1);
    expect(find.byKey(const Key('btn_remove_folder_folder_a')), findsNothing);
    expect(Directory(dirA.path).existsSync(), isTrue);
    expect(File(clipA).existsSync(), isTrue);

    // Remove standalone clip while active -> switches to remaining folder_b clip.
    final standaloneIdx = controller.standaloneClipIndices.first;
    await tester.tap(find.byKey(Key('btn_remove_clip_$standaloneIdx')));
    await tester.pumpAndSettle();
    expect(File(standalone).existsSync(), isTrue);
    expect(controller.currentInputPath, p.normalize(clipB));

    // Remove last folder_b -> returns to empty home view.
    await tester.tap(find.byKey(const Key('btn_remove_folder_folder_b')));
    await tester.pumpAndSettle();
    expect(controller.folderTrees, isEmpty);
    expect(controller.clips, isEmpty);
    expect(controller.hasActiveSelection, isFalse);
    expect(Directory(dirB.path).existsSync(), isTrue);
  });

  testWidgets(
      'Playback shortcuts Space/F/B/Arrow/I/O work on stage and yield when typing in TextField',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1480, 880);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final tmpDir = Directory.systemTemp.createTempSync('openscopy_shortcuts_');
    addTearDown(() => tmpDir.deleteSync(recursive: true));
    final clipPath = p.join(tmpDir.path, 'tardigrade_clip.mp4');
    File(clipPath).writeAsStringSync('vid');

    final engine = _FakeOpenScopyEngine();
    final controller = WorkbenchController(
      engine: engine,
      workRootDir: p.join(tmpDir.path, 'ws'),
      sampleDataDir: '',
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      OpenScopyStudioApp(controller: controller, enableEmbeddedVideoPlayer: false),
    );
    await controller.loadMedia(clipPath);
    await tester.pumpAndSettle();

    // Space toggles play -> pause.
    expect(find.text('播放'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(find.text('暂停'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(find.text('播放'), findsOneWidget);

    // F and ArrowRight step forward by +1 frame (1/30 s ~= 0.033s).
    final t0 = controller.playbackPositionSec;
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.pump();
    final t1 = controller.playbackPositionSec;
    expect(t1, greaterThan(t0 + 0.02));

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    final t2 = controller.playbackPositionSec;
    expect(t2, greaterThan(t1 + 0.02));

    // B and ArrowLeft step backward by -1 frame.
    await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
    await tester.pump();
    expect(controller.playbackPositionSec, closeTo(t1, 0.005));

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    expect(controller.playbackPositionSec, closeTo(t0, 0.005));

    // I / O set trim In/Out points.
    controller.updatePlaybackPositionSec(1.2);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyI);
    await tester.pump();
    expect(controller.trimStartSec, closeTo(1.2, 0.01));

    controller.updatePlaybackPositionSec(3.6);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyO);
    await tester.pump();
    expect(controller.trimEndSec, closeTo(3.6, 0.01));

    // Open CalibrationDialog (modal + TextField): shortcuts MUST NOT step playback!
    await tester.tap(find.byKey(const Key('btn_calibration')));
    await tester.pumpAndSettle();
    final beforeDialogSec = controller.playbackPositionSec;
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(controller.playbackPositionSec, closeTo(beforeDialogSec, 1e-6));
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
  });

  testWidgets(
      'Zoom control, crop_image FOV dialog, cropped PNG bytes, and quick clip export work end-to-end',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1480, 880);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final tmpDir = Directory.systemTemp.createTempSync('openscopy_fov_zoom_');
    addTearDown(() {
      try {
        tmpDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    // Generate a real 120x80 PNG via runAsync so engine image encoding does not stall FakeAsync.
    final rawPng = (await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.drawRect(const Rect.fromLTWH(0, 0, 120, 80), Paint()..color = const Color(0xFF102030));
      canvas.drawRect(const Rect.fromLTWH(30, 20, 60, 40), Paint()..color = const Color(0xFF20E040));
      final pic = recorder.endRecording();
      final img = await pic.toImage(120, 80);
      final bytes = (await img.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
      img.dispose();

      // Verify cropPngBytesNorm delegates to crop_image and produces exact 60x40 cropped PNG.
      final croppedBytes =
          await cropPngBytesNorm(bytes, const Rect.fromLTRB(0.25, 0.25, 0.75, 0.75));
      expect(croppedBytes, isNotNull);
      final decCodec = await ui.instantiateImageCodec(croppedBytes!);
      final decImg = (await decCodec.getNextFrame()).image;
      expect(decImg.width, 60);
      expect(decImg.height, 40);
      decImg.dispose();
      return bytes;
    }))!;

    final clipPath = p.join(tmpDir.path, 'tardigrade_clip.mp4');
    final previewPng = p.join(tmpDir.path, 'frame_preview.png');
    File(clipPath).writeAsStringSync('vid');
    File(previewPng).writeAsBytesSync(rawPng);

    final engine = _FakeOpenScopyEngine();
    final controller = WorkbenchController(
      engine: engine,
      workRootDir: p.join(tmpDir.path, 'ws'),
      sampleDataDir: '',
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      OpenScopyStudioApp(controller: controller, enableEmbeddedVideoPlayer: false),
    );
    await controller.loadMedia(clipPath);
    await tester.pumpAndSettle();

    // Zoom button toggles 1.0x -> 2.0x, key 0 resets to 1.0x.
    final zoomBtn = find.byKey(const Key('btn_zoom_reset'));
    expect(find.byKey(const Key('video_zoom_viewer')), findsOneWidget);
    expect(find.descendant(of: zoomBtn, matching: find.text('1.0×')), findsOneWidget);
    await tester.tap(zoomBtn);
    await tester.pump();
    expect(find.descendant(of: zoomBtn, matching: find.text('2.0×')), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit0);
    await tester.pump();
    expect(find.descendant(of: zoomBtn, matching: find.text('1.0×')), findsOneWidget);

    // Supply a preview PNG so FovCropDialog opens crop_image cleanly without live mpv.
    controller.activeClip!.instantPreview = FrameIspPreview(
      beforePngPath: previewPng,
      afterPngPath: previewPng,
    );
    await tester.tap(find.byKey(const Key('btn_open_fov_crop')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byKey(const Key('fov_crop_image_widget')), findsOneWidget);

    await tester.tap(find.byKey(const Key('btn_fov_dialog_apply')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(controller.hasManualCrop, isTrue);
    expect(controller.manualCropNorm!.width, closeTo(0.8, 0.02));

    // Export quick clip passes trim range + manual FOV crop to engine.runPipeline.
    controller.setTrimRange(1.0, 3.0);
    final outClip = p.join(tmpDir.path, 'exported_clip.mp4');
    expect(await tester.runAsync(() => controller.exportQuickClip(outClip)), isTrue);
    expect(File(outClip).existsSync(), isTrue);
    expect(engine.lastPipelineOpts?.trimStartSec, closeTo(1.0, 1e-6));
    expect(engine.lastPipelineOpts?.trimEndSec, closeTo(3.0, 1e-6));
    expect(engine.lastPipelineOpts?.manualCropNorm, isNotNull);
  });
}
