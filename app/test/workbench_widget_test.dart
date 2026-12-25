import 'dart:async';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'package:openscope_studio/ffi/openscope_engine.dart';
import 'package:openscope_studio/main.dart';
import 'package:openscope_studio/models/calibration_profile.dart';
import 'package:openscope_studio/models/media_tree_node.dart';
import 'package:openscope_studio/models/triage_models.dart';
import 'package:openscope_studio/state/workbench_controller.dart';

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
          sizeUm: umPerPixel > 0 ? 120.0 : 0.0,
        ),
      ],
    );
  }

  @override
  Future<void> dispose() async {}
}

class _FakeOpenScopeEngine implements OpenScopeEngine {
  int analyzeCalls = 0;
  int pipelineCalls = 0;
  int previewIspCalls = 0;
  Duration triageDelay = Duration.zero;
  PipelineRunOptions? lastPipelineOpts;
  MicroIspParams? lastPreviewIspParams;
  final _FakeLiveRecognizerSession liveSession = _FakeLiveRecognizerSession();

  @override
  bool get isAvailable => true;

  @override
  String get libraryPath => 'fake_openscope_c_api.dll';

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
    return MediaTriageReport(
      ok: true,
      error: '',
      inputPath: inputPath,
      mediaType: 'video',
      width: 1280,
      height: 720,
      fps: 30.0,
      frameCount: 180,
      durationSec: 6.0,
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
      ),
      recommendedIspPreset: 'brightfield',
      summaryZh: isPollen
          ? '已导入 1280×720 显微扫焦视频，含目镜黑圈与花粉目标。'
          : '已导入 1280×720 活体显微视频，含目镜黑圈与水熊虫。',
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
      ),
      elapsedMs: 110.0,
    );
  }

  @override
  Future<PipelineRunResult> runPipeline({
    required String inputPath,
    required String outputDir,
    required PipelineRunOptions options,
    double fallbackFps = 30.0,
  }) async {
    pipelineCalls++;
    lastPipelineOpts = options;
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
      aiResults: AiRecognitionResults(
        uniqueTracks: 2,
        classCountsZh: isVideoOut ? const {'水熊虫': 2} : const {'花粉': 3},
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
}

void main() {
  testWidgets(
      'v4 Workstation: recursive folder tree, non-blocking playback + default live ML ROI, Focus-Stack modal, and Pro Camera-Raw',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1480, 920);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final tmpDir = Directory.systemTemp.createTempSync('openscope_ui_v4_test_');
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

    final engine = _FakeOpenScopeEngine()..triageDelay = const Duration(milliseconds: 120);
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
      OpenScopeStudioApp(controller: controller, enableEmbeddedVideoPlayer: false),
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
    expect(engine.lastPreviewIspParams?.useCustomParams, isTrue);

    await tester.tap(find.byKey(const Key('btn_pro_render_pipeline')));
    await tester.pumpAndSettle();
    expect(controller.canDualCompareVideos, isTrue);
    expect(find.text('双视频并排同步'), findsOneWidget);
    expect(find.byKey(const Key('shared_video_seek_slider')), findsOneWidget);
  });

  test('Focus Stack hot-recovers when initial workRootDir denies directory creation (Low-IL errno=5 guard)',
      () async {
    final tmpDir = Directory.systemTemp.createTempSync('openscope_lowil_guard_');
    addTearDown(() => tmpDir.deleteSync(recursive: true));

    // Create a regular file where a directory is expected so Directory.createSync throws FileSystemException!
    final blockedFileAsDir = File(p.join(tmpDir.path, 'blocked_temp_root'))
      ..writeAsStringSync('not_a_directory');
    final validFallback = p.join(tmpDir.path, 'valid_workspace');

    final resolved = resolveWritableWorkRoot(
      candidates: [
        p.join(blockedFileAsDir.path, 'openscope_studio_workspace'),
        validFallback,
      ],
    );
    expect(p.normalize(resolved), p.normalize(validFallback));

    final pollenVid = p.join(tmpDir.path, 'pollen_sweep.mp4');
    File(pollenVid).writeAsStringSync('vid');
    final engine = _FakeOpenScopeEngine();
    final controller = WorkbenchController(
      engine: engine,
      workRootDir: p.join(blockedFileAsDir.path, 'openscope_studio_workspace'),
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
    expect(p.equals(controller.workRootDir, p.join(blockedFileAsDir.path, 'openscope_studio_workspace')),
        isFalse);
  });
}
