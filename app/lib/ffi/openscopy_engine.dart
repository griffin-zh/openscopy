import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' show Offset, Rect;
import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

import 'openscopy_bindings.dart';
import '../models/metrology_models.dart';
import '../models/triage_models.dart';

Map<String, dynamic> _decodeJsonMap(String raw) =>
    (jsonDecode(raw) as Map<String, dynamic>?) ?? const {};

class StackResult {
  const StackResult({
    required this.ok,
    required this.outputImagePath,
    required this.bestSinglePath,
    required this.depthMapPath,
    required this.keyframesSelected,
    required this.sharpnessGain,
    required this.fallbackTriggered,
    required this.elapsedMs,
    this.error = '',
  });

  final bool ok;
  final String outputImagePath;
  final String bestSinglePath;
  final String depthMapPath;
  final int keyframesSelected;
  final double sharpnessGain;
  final bool fallbackTriggered;
  final double elapsedMs;
  final String error;
}

class EnhanceResult {
  const EnhanceResult({
    required this.ok,
    required this.outputVideoPath,
    required this.framesProcessed,
    required this.eyepieceCropApplied,
    required this.p95FrameMs,
    required this.effectiveFps,
    this.error = '',
  });

  final bool ok;
  final String outputVideoPath;
  final int framesProcessed;
  final bool eyepieceCropApplied;
  final double p95FrameMs;
  final double effectiveFps;
  final String error;
}

class TimelapseResult {
  const TimelapseResult({
    required this.ok,
    required this.outputVideoPath,
    required this.inputFrames,
    required this.outputFrames,
    required this.effectiveSpeedup,
    required this.flickerBefore,
    required this.flickerAfter,
    required this.elapsedMs,
    this.error = '',
  });

  final bool ok;
  final String outputVideoPath;
  final int inputFrames;
  final int outputFrames;
  final double effectiveSpeedup;
  final double flickerBefore;
  final double flickerAfter;
  final double elapsedMs;
  final String error;
}

class RecognizeVideoResult {
  const RecognizeVideoResult({
    required this.ok,
    required this.outputDir,
    required this.outputVideoPath,
    required this.summaryJsonPath,
    required this.framesProcessed,
    required this.uniqueTracks,
    required this.avgInferMs,
    required this.elapsedMs,
    this.error = '',
  });

  final bool ok;
  final String outputDir;
  final String outputVideoPath;
  final String summaryJsonPath;
  final int framesProcessed;
  final int uniqueTracks;
  final double avgInferMs;
  final double elapsedMs;
  final String error;
}

class MicroIspParams {
  const MicroIspParams({
    this.useCustomParams = false,
    this.preset = 1,
    this.enableDpc = true,
    this.lscStrength = 0.75,
    this.cacFringeStrength = 0.70,
    this.enableAe = true,
    this.enableAwb = true,
    this.global3aLock = true,
    this.exposureEv = 0.0,
    this.wbTemperature = 0.0,
    this.wbTint = 0.0,
    this.contrast = 12.0,
    this.highlights = -10.0,
    this.shadows = 10.0,
    this.whites = 8.0,
    this.blacks = -6.0,
    this.clarity = 18.0,
    this.enablePseudoPhase = false,
    this.lumaDenoiseStrength = 0.35,
    this.chromaDenoiseStrength = 0.55,
    this.vibrance = 12.0,
    this.saturation = 0.0,
    this.enableDarkfieldBlackFloor = false,
    this.darkfieldBlackFloor = 0.04,
  });

  const MicroIspParams.neutral({
    this.useCustomParams = true,
    this.preset = 0,
    this.enableDpc = false,
    this.lscStrength = 0.0,
    this.cacFringeStrength = 0.0,
    this.enableAe = false,
    this.enableAwb = false,
    this.global3aLock = true,
    this.exposureEv = 0.0,
    this.wbTemperature = 0.0,
    this.wbTint = 0.0,
    this.contrast = 0.0,
    this.highlights = 0.0,
    this.shadows = 0.0,
    this.whites = 0.0,
    this.blacks = 0.0,
    this.clarity = 0.0,
    this.enablePseudoPhase = false,
    this.lumaDenoiseStrength = 0.0,
    this.chromaDenoiseStrength = 0.0,
    this.vibrance = 0.0,
    this.saturation = 0.0,
    this.enableDarkfieldBlackFloor = false,
    this.darkfieldBlackFloor = 0.04,
  });

  // Mirrors C++ MicroIspConfig::FromPreset defaults so sliders match each preset accurately.
  factory MicroIspParams.fromPreset(int preset, {bool global3aLock = true}) {
    switch (preset) {
      case 0: // Custom neutral
        return MicroIspParams.neutral(global3aLock: global3aLock);
      case 2: // Pseudo-Phase
        return MicroIspParams(
          preset: 2,
          global3aLock: global3aLock,
          contrast: 20.0,
          highlights: -15.0,
          shadows: 18.0,
          clarity: 45.0,
          enablePseudoPhase: true,
          vibrance: 6.0,
        );
      case 3: // Darkfield
        return MicroIspParams(
          preset: 3,
          global3aLock: global3aLock,
          lscStrength: 0.0,
          cacFringeStrength: 0.55,
          enableAwb: false,
          contrast: 16.0,
          highlights: -22.0,
          shadows: 6.0,
          whites: 5.0,
          blacks: -16.0,
          clarity: 16.0,
          lumaDenoiseStrength: 0.45,
          chromaDenoiseStrength: 0.70,
          vibrance: 15.0,
          saturation: 5.0,
          enableDarkfieldBlackFloor: true,
          darkfieldBlackFloor: 0.04,
        );
      case 4: // Virtual Rheinberg
        return MicroIspParams(
          preset: 4,
          global3aLock: global3aLock,
          contrast: 20.0,
          highlights: -15.0,
          shadows: 18.0,
          clarity: 45.0,
          enablePseudoPhase: true,
          vibrance: 6.0,
        );
      case 5: // Virtual GFP
        return MicroIspParams(preset: 5, global3aLock: global3aLock);
      default: // Brightfield Clean
        return MicroIspParams(preset: 1, global3aLock: global3aLock);
    }
  }

  final bool useCustomParams;
  final int preset;
  final bool enableDpc;
  final double lscStrength;
  final double cacFringeStrength;
  final bool enableAe;
  final bool enableAwb;
  final bool global3aLock;
  final double exposureEv;
  final double wbTemperature;
  final double wbTint;
  final double contrast;
  final double highlights;
  final double shadows;
  final double whites;
  final double blacks;
  final double clarity;
  final bool enablePseudoPhase;
  final double lumaDenoiseStrength;
  final double chromaDenoiseStrength;
  final double vibrance;
  final double saturation;
  final bool enableDarkfieldBlackFloor;
  final double darkfieldBlackFloor;

  MicroIspParams copyWith({
    bool? useCustomParams,
    int? preset,
    bool? enableDpc,
    double? lscStrength,
    double? cacFringeStrength,
    bool? enableAe,
    bool? enableAwb,
    bool? global3aLock,
    double? exposureEv,
    double? wbTemperature,
    double? wbTint,
    double? contrast,
    double? highlights,
    double? shadows,
    double? whites,
    double? blacks,
    double? clarity,
    bool? enablePseudoPhase,
    double? lumaDenoiseStrength,
    double? chromaDenoiseStrength,
    double? vibrance,
    double? saturation,
    bool? enableDarkfieldBlackFloor,
    double? darkfieldBlackFloor,
  }) {
    return MicroIspParams(
      useCustomParams: useCustomParams ?? this.useCustomParams,
      preset: preset ?? this.preset,
      enableDpc: enableDpc ?? this.enableDpc,
      lscStrength: lscStrength ?? this.lscStrength,
      cacFringeStrength: cacFringeStrength ?? this.cacFringeStrength,
      enableAe: enableAe ?? this.enableAe,
      enableAwb: enableAwb ?? this.enableAwb,
      global3aLock: global3aLock ?? this.global3aLock,
      exposureEv: exposureEv ?? this.exposureEv,
      wbTemperature: wbTemperature ?? this.wbTemperature,
      wbTint: wbTint ?? this.wbTint,
      contrast: contrast ?? this.contrast,
      highlights: highlights ?? this.highlights,
      shadows: shadows ?? this.shadows,
      whites: whites ?? this.whites,
      blacks: blacks ?? this.blacks,
      clarity: clarity ?? this.clarity,
      enablePseudoPhase: enablePseudoPhase ?? this.enablePseudoPhase,
      lumaDenoiseStrength: lumaDenoiseStrength ?? this.lumaDenoiseStrength,
      chromaDenoiseStrength: chromaDenoiseStrength ?? this.chromaDenoiseStrength,
      vibrance: vibrance ?? this.vibrance,
      saturation: saturation ?? this.saturation,
      enableDarkfieldBlackFloor:
          enableDarkfieldBlackFloor ?? this.enableDarkfieldBlackFloor,
      darkfieldBlackFloor: darkfieldBlackFloor ?? this.darkfieldBlackFloor,
    );
  }
}

void _writeOsIspParams(OsIspParams dst, MicroIspParams src) {
  dst
    ..useCustomParams = src.useCustomParams ? 1 : 0
    ..preset = src.preset
    ..enableDpc = src.enableDpc ? 1 : 0
    ..lscStrength = src.lscStrength
    ..cacFringeStrength = src.cacFringeStrength
    ..enableAe = src.enableAe ? 1 : 0
    ..enableAwb = src.enableAwb ? 1 : 0
    ..global3aLock = src.global3aLock ? 1 : 0
    ..exposureEv = src.exposureEv
    ..wbTemperature = src.wbTemperature
    ..wbTint = src.wbTint
    ..contrast = src.contrast
    ..highlights = src.highlights
    ..shadows = src.shadows
    ..whites = src.whites
    ..blacks = src.blacks
    ..clarity = src.clarity
    ..enablePseudoPhase = src.enablePseudoPhase ? 1 : 0
    ..lumaDenoiseStrength = src.lumaDenoiseStrength
    ..chromaDenoiseStrength = src.chromaDenoiseStrength
    ..vibrance = src.vibrance
    ..saturation = src.saturation
    ..enableDarkfieldBlackFloor = src.enableDarkfieldBlackFloor ? 1 : 0
    ..darkfieldBlackFloor = src.darkfieldBlackFloor;
}

class PipelineRunOptions {
  const PipelineRunOptions({
    this.trimStartSec = 0.0,
    this.trimEndSec = 0.0,
    this.autoCropEyepiece = false,
    this.manualCropNorm,
    this.reconMode = 0,
    this.stackMaxFrames = 20,
    this.stackFusionMode = 0,
    this.timelapseSampling = 1,
    this.timelapseStabMode = 2,
    this.timelapseTargetSec = 10.0,
    this.enableVisualIsp = true,
    this.ispPreset = 1,
    this.enableGlobal3a = true,
    this.ispParams = const MicroIspParams(),
    this.enableAiRecognize = false,
    this.recognizeStride = 2,
    this.devicePref = 0,
    this.burnAnnotations = false,
    this.umPerPixel = 0.0,
    this.modelDir = '',
    this.objectiveLabel = '',
    this.illuminationLabel = '',
  });

  final double trimStartSec;
  final double trimEndSec;
  final bool autoCropEyepiece;
  final Rect? manualCropNorm;
  final int reconMode; // 0=none, 1=stabilize, 2=focus_stack, 3=timelapse
  final int stackMaxFrames;
  final int stackFusionMode;
  final int timelapseSampling;
  final int timelapseStabMode;
  final double timelapseTargetSec;
  final bool enableVisualIsp;
  final int ispPreset;
  final bool enableGlobal3a;
  final MicroIspParams ispParams;
  final bool enableAiRecognize;
  final int recognizeStride;
  final int devicePref;
  final bool burnAnnotations;
  final double umPerPixel;
  final String modelDir;
  final String objectiveLabel;
  final String illuminationLabel;
}

class PipelineProgress {
  const PipelineProgress({
    required this.stepIndex,
    required this.totalSteps,
    required this.progress01,
    required this.stageLabel,
  });

  final int stepIndex;
  final int totalSteps;
  final double progress01;
  final String stageLabel;
}

class PipelineRunResult {
  const PipelineRunResult({
    required this.ok,
    this.cancelled = false,
    this.isVideoOutput = false,
    this.primaryOutputPath = '',
    this.annotatedOutputPath = '',
    this.beforePreviewPath = '',
    this.afterPreviewPath = '',
    this.depthMapPath = '',
    this.resultsJsonPath = '',
    this.outputWidth = 0,
    this.outputHeight = 0,
    this.framesProcessed = 0,
    this.uniqueTracks = 0,
    this.sharpnessGain = 1.0,
    this.eyepieceCropped = false,
    this.elapsedMs = 0.0,
    this.metricsSummaryZh = '',
    this.metricsSummaryEn = '',
    this.aiResults = const AiRecognitionResults(),
    this.error = '',
  });

  final bool ok;
  final bool cancelled;
  final bool isVideoOutput;
  final String primaryOutputPath;
  final String annotatedOutputPath;
  final String beforePreviewPath;
  final String afterPreviewPath;
  final String depthMapPath;
  final String resultsJsonPath;
  final int outputWidth;
  final int outputHeight;
  final int framesProcessed;
  final int uniqueTracks;
  final double sharpnessGain;
  final bool eyepieceCropped;
  final double elapsedMs;
  final String metricsSummaryZh;
  final String metricsSummaryEn;
  final AiRecognitionResults aiResults;
  final String error;

  String metricsSummary(bool zh) {
    if (zh) return metricsSummaryZh;
    if (metricsSummaryEn.isNotEmpty) return metricsSummaryEn;
    if (isVideoOutput) {
      return 'Rendered $framesProcessed frames (${outputWidth}x$outputHeight)';
    }
    return 'Fused $framesProcessed keyframes · sharpness gain ${sharpnessGain.toStringAsFixed(2)}x';
  }
}

class FrameIspPreview {
  const FrameIspPreview({required this.beforePngPath, required this.afterPngPath});
  final String beforePngPath;
  final String afterPngPath;
}

class SequenceThumb {
  const SequenceThumb({
    required this.frameIndex,
    required this.fileName,
    required this.thumbPath,
  });

  final int frameIndex;
  final String fileName;
  final String thumbPath;

  factory SequenceThumb.fromJson(Map<String, dynamic> j) => SequenceThumb(
        frameIndex: (j['frame_index'] as num?)?.toInt() ?? 0,
        fileName: j['file_name'] as String? ?? '',
        thumbPath: j['thumb_path'] as String? ?? '',
      );
}

class SequencePreviewBundle {
  const SequencePreviewBundle({
    required this.ok,
    required this.videoPath,
    required this.frameCount,
    required this.fps,
    required this.width,
    required this.height,
    required this.durationSec,
    required this.frameNames,
    required this.thumbs,
  });

  final bool ok;
  final String videoPath;
  final int frameCount;
  final double fps;
  final int width;
  final int height;
  final double durationSec;
  final List<String> frameNames;
  final List<SequenceThumb> thumbs;

  int frameIndexForSec(double sec) {
    if (frameCount <= 1) return 0;
    final safeFps = fps > 0.1 ? fps : 12.0;
    return (sec * safeFps).round().clamp(0, frameCount - 1);
  }

  double secForFrame(int index) {
    if (frameCount <= 1) return 0.0;
    final clamped = index.clamp(0, frameCount - 1);
    final safeFps = fps > 0.1 ? fps : 12.0;
    return clamped / safeFps;
  }

  String fileNameAt(int index) {
    if (frameNames.isEmpty) return '#${index + 1}';
    return frameNames[index.clamp(0, frameNames.length - 1)];
  }

  factory SequencePreviewBundle.fromJson(Map<String, dynamic> j) => SequencePreviewBundle(
        ok: j['ok'] as bool? ?? false,
        videoPath: j['video_path'] as String? ?? '',
        frameCount: (j['frame_count'] as num?)?.toInt() ?? 0,
        fps: (j['fps'] as num?)?.toDouble() ?? 12.0,
        width: (j['width'] as num?)?.toInt() ?? 0,
        height: (j['height'] as num?)?.toInt() ?? 0,
        durationSec: (j['duration_sec'] as num?)?.toDouble() ?? 0.0,
        frameNames:
            ((j['frame_names'] as List<dynamic>?) ?? const []).map((e) => e.toString()).toList(),
        thumbs: ((j['thumbs'] as List<dynamic>?) ?? const [])
            .map((e) => SequenceThumb.fromJson(e as Map<String, dynamic>))
            .toList(),
      );
}

class LiveRecognitionSnapshot {
  const LiveRecognitionSnapshot({
    this.mediaPath = '',
    this.boxes = const [],
    this.videoWidth = 0,
    this.videoHeight = 0,
    this.videoFps = 30.0,
    this.videoDurationSec = 0.0,
    this.frameTsMs = 0.0,
    this.inferMs = 0.0,
    this.provider = '',
    this.eyepieceCropped = false,
  });

  static const empty = LiveRecognitionSnapshot();

  final String mediaPath;
  final List<DetectionBox> boxes;
  final int videoWidth;
  final int videoHeight;
  final double videoFps;
  final double videoDurationSec;
  final double frameTsMs;
  final double inferMs;
  final String provider;
  final bool eyepieceCropped;
}

abstract class LiveRecognizerSession {
  Future<bool> configure({required String modelDir, int devicePref = 0});
  Future<bool> openMedia(String mediaPath, {bool autoCropEyepiece = true});
  Future<LiveRecognitionSnapshot?> stepAtMs(double playbackTsMs, {double umPerPixel = 0.0});
  Future<EdgeSnapSample?> snapActiveFramePoint(
    Offset normPoint, {
    int radiusPx = 10,
    bool croppedSpace = false,
    int patchSide = 21,
  });
  Future<void> dispose();
}

class ScaleBarCalc {
  const ScaleBarCalc({required this.barPixels, required this.barUm});

  final int barPixels;
  final double barUm;
  bool get valid => barPixels > 0 && barUm > 0;
}

abstract class OpenScopyEngine {
  bool get isAvailable;
  String get libraryPath;

  Future<LiveRecognizerSession> createLiveRecognizer({
    required String modelDir,
    int devicePref = 0,
  });

  Future<MediaTriageReport> analyzeMedia({
    required String inputPath,
    String modelDir = '',
    required String previewDir,
    double umPerPixel = 0.0,
    int devicePref = 0,
  });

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
  });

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
  });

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
  });

  Future<RecognizeVideoResult> recognizeVideo({
    required String inputPath,
    required String outputDir,
    required String modelDir,
    int devicePref = 0,
    int frameStride = 1,
    int maxFrames = 0,
    double confOverride = -1.0,
    double umPerPixel = 0.0,
  });

  Future<String?> extractVideoFramePng({
    required String videoPath,
    required double normalizedPos,
    required String outPngPath,
  });

  Future<PipelineRunResult> runPipeline({
    required String inputPath,
    required String outputDir,
    required PipelineRunOptions options,
    double fallbackFps = 30.0,
    void Function(PipelineProgress)? onProgress,
  });

  void cancelActivePipeline();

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
  });

  Future<SequencePreviewBundle?> prepareSequencePreview({
    required String seqDir,
    required String outDir,
    double previewFps = 12.0,
    int maxThumbs = 16,
    int thumbMaxDim = 136,
  });

  ScaleBarCalc computeScaleBar({
    required double umPerPixel,
    required double zoomFactor,
    required int imageWidth,
  });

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
  });

  Future<EdgeSnapSample?> snapImagePoint({
    required String imagePath,
    required Offset normPoint,
    int radiusPx = 10,
    int patchSide = 21,
  });

  Future<bool> exportCalibratedTiff({
    required String inputImagePath,
    required String outputTiffPath,
    double umPerPixel = 0.0,
    String objectiveLabel = '',
    String illuminationLabel = '',
    bool burnScaleBar = false,
  });
}

String _statusMessage(int code) {
  switch (code) {
    case 0:
      return 'OK';
    case 1:
      return '参数无效';
    case 2:
      return '无法读取或写入文件';
    case 3:
      return '平场参考图包含样本纹理，已被安全拒绝';
    case 4:
      return '内核处理失败';
    case 5:
      return '模型包校验失败（清单或哈希异常）';
    case 6:
      return '模型授权被商业构建拦截';
    case 7:
      return '当前构建未启用 ONNX Runtime';
    case 9:
      return '已取消出片';
    default:
      return '内核错误 ($code)';
  }
}

// Resolves openscopy_c_api.dll from exe directory, env override, or local repo build folders.
String resolveNativeLibraryPath({String? explicitPath}) {
  if (explicitPath != null && explicitPath.isNotEmpty && File(explicitPath).existsSync()) {
    return explicitPath;
  }
  final env = Platform.environment['OPENSCOPY_C_API_DLL'];
  if (env != null && env.isNotEmpty && File(env).existsSync()) return env;

  final libName = Platform.isWindows
      ? 'openscopy_c_api.dll'
      : (Platform.isMacOS ? 'libopenscopy_c_api.dylib' : 'libopenscopy_c_api.so');

  final exeDir = p.dirname(Platform.resolvedExecutable);
  final cwd = Directory.current.path;
  final candidates = <String>[
    p.join(exeDir, libName),
    p.join(cwd, libName),
    p.join(cwd, '..', 'build-ort-dml', libName),
    p.join(cwd, '..', 'build-ort-cuda', libName),
    p.join(cwd, '..', 'build-installed', libName),
    p.join(cwd, 'openscopy', 'build-ort-dml', libName),
    p.join(cwd, 'build-ort-dml', libName),
  ];
  for (final c in candidates) {
    final norm = p.normalize(c);
    if (File(norm).existsSync()) return norm;
  }
  return libName;
}

typedef _SetDllDirectoryNative = Int32 Function(Pointer<Utf16> pathName);
typedef _SetDllDirectoryDart = int Function(Pointer<Utf16> pathName);

// Adds the library directory to the Windows DLL search path so sibling runtime
// DLLs (OpenCV / ORT / DirectML) resolve when running outside the exe folder.
OpenScopyBindings _openBindings(String libPath) {
  if (Platform.isWindows) {
    final dir = p.dirname(libPath);
    if (dir.isNotEmpty && dir != '.') {
      final k32 = DynamicLibrary.open('kernel32.dll');
      final setDllDir = k32.lookupFunction<_SetDllDirectoryNative, _SetDllDirectoryDart>(
        'SetDllDirectoryW',
      );
      final dirPtr = dir.toNativeUtf16();
      try {
        setDllDir(dirPtr);
      } finally {
        calloc.free(dirPtr);
      }
    }
  }
  return OpenScopyBindings(DynamicLibrary.open(libPath));
}

class NativeOpenScopyEngine implements OpenScopyEngine {
  NativeOpenScopyEngine({String? explicitLibraryPath})
      : _libraryPath = resolveNativeLibraryPath(explicitPath: explicitLibraryPath);

  final String _libraryPath;
  OpenScopyBindings? _syncBindings;
  int _activePipelineJobId = 0;

  OpenScopyBindings _openSync() {
    return _syncBindings ??= _openBindings(_libraryPath);
  }

  @override
  void cancelActivePipeline() {
    if (!isAvailable) return;
    _openSync().pipelineCancelJob(_activePipelineJobId);
  }

  @override
  String get libraryPath => _libraryPath;

  @override
  bool get isAvailable => File(_libraryPath).existsSync();

  @override
  Future<MediaTriageReport> analyzeMedia({
    required String inputPath,
    String modelDir = '',
    required String previewDir,
    double umPerPixel = 0.0,
    int devicePref = 0,
  }) async {
    final libPath = _libraryPath;
    final rawJson = await Isolate.run<String>(() {
      final b = _openBindings(libPath);
      final inPtr = inputPath.toNativeUtf8();
      final modPtr = modelDir.isEmpty ? nullptr : modelDir.toNativeUtf8();
      final prevPtr = previewDir.isEmpty ? nullptr : previewDir.toNativeUtf8();
      final opts = calloc<OsAdviseOptions>();
      final written = calloc<Int32>();
      var cap = 131072;
      var buf = calloc<Uint8>(cap);
      try {
        opts.ref.modelDir = modPtr;
        opts.ref.previewDir = prevPtr;
        opts.ref.umPerPixel = umPerPixel;
        opts.ref.devicePref = devicePref;
        var rc = b.analyzeMedia(inPtr, opts, buf.cast<Utf8>(), cap, written);
        if (rc == 8 && written.value > cap) {
          calloc.free(buf);
          cap = written.value + 16;
          buf = calloc<Uint8>(cap);
          rc = b.analyzeMedia(inPtr, opts, buf.cast<Utf8>(), cap, written);
        }
        return buf.cast<Utf8>().toDartString();
      } finally {
        calloc.free(buf);
        calloc.free(written);
        calloc.free(opts);
        calloc.free(inPtr);
        if (modPtr != nullptr) calloc.free(modPtr);
        if (prevPtr != nullptr) calloc.free(prevPtr);
      }
    });
    return MediaTriageReport.fromJsonString(rawJson);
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
  }) async {
    final libPath = _libraryPath;
    return Isolate.run<StackResult>(() {
      final b = _openBindings(libPath);
      final inPtr = inputPath.toNativeUtf8();
      final outPtr = outputImagePath.toNativeUtf8();
      final bestPtr = bestSinglePath.toNativeUtf8();
      final depthPtr = depthMapPath.toNativeUtf8();
      final objPtr = objectiveLabel.toNativeUtf8();
      final illPtr = illuminationLabel.toNativeUtf8();
      final opts = calloc<OsStackOptions>();
      final rep = calloc<OsStackReport>();
      try {
        opts.ref
          ..maxFrames = maxFrames
          ..alignFrames = alignFrames ? 1 : 0
          ..fusionMode = fusionMode
          ..enableMicroMotion = enableMicroMotion ? 1 : 0
          ..autoCropValidRoi = autoCrop ? 1 : 0
          ..maxAlignmentResidual = 0.0
          ..umPerPixel = umPerPixel
          ..objectiveLabel = objPtr
          ..illuminationLabel = illPtr;
        final rc = b.stackVideoEx(inPtr, outPtr, bestPtr, depthPtr, opts, rep);
        return StackResult(
          ok: rc == 0,
          outputImagePath: outputImagePath,
          bestSinglePath: bestSinglePath,
          depthMapPath: File(depthMapPath).existsSync() ? depthMapPath : '',
          keyframesSelected: rep.ref.keyframesSelected,
          sharpnessGain: rep.ref.sharpnessGain,
          fallbackTriggered: rep.ref.fallbackTriggered != 0,
          elapsedMs: rep.ref.elapsedMs,
          error: rc == 0 ? '' : _statusMessage(rc),
        );
      } finally {
        calloc.free(rep);
        calloc.free(opts);
        calloc.free(illPtr);
        calloc.free(objPtr);
        calloc.free(depthPtr);
        calloc.free(bestPtr);
        calloc.free(outPtr);
        calloc.free(inPtr);
      }
    });
  }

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
  }) async {
    final libPath = _libraryPath;
    return Isolate.run<EnhanceResult>(() {
      final b = _openBindings(libPath);
      final inPtr = inputPath.toNativeUtf8();
      final outPtr = outputVideoPath.toNativeUtf8();
      final flatPtr = flatRefPath.isEmpty ? nullptr : flatRefPath.toNativeUtf8();
      final objPtr = objectiveLabel.toNativeUtf8();
      final illPtr = illuminationLabel.toNativeUtf8();
      final opts = calloc<OsEnhanceOptions>();
      final rep = calloc<OsEnhanceReport>();
      try {
        opts.ref
          ..blindFlatField = blindFlatField ? 1 : 0
          ..autoCropEyepiece = autoCropEyepiece ? 1 : 0
          ..autoWhiteBalance = autoWhiteBalance ? 1 : 0
          ..stabilize = stabilize ? 1 : 0
          ..timelapseStride = 1
          ..ispPreset = ispPreset
          ..enableGlobal3a = enableGlobal3a ? 1 : 0
          ..umPerPixel = umPerPixel
          ..flatRefPath = flatPtr
          ..objectiveLabel = objPtr
          ..illuminationLabel = illPtr;
        final rc = b.enhanceVideo(inPtr, outPtr, opts, rep);
        return EnhanceResult(
          ok: rc == 0,
          outputVideoPath: outputVideoPath,
          framesProcessed: rep.ref.framesProcessed,
          eyepieceCropApplied: rep.ref.eyepieceCropApplied != 0,
          p95FrameMs: rep.ref.p95FrameMs,
          effectiveFps: rep.ref.effectiveFps,
          error: rc == 0 ? '' : _statusMessage(rc),
        );
      } finally {
        calloc.free(rep);
        calloc.free(opts);
        calloc.free(illPtr);
        calloc.free(objPtr);
        if (flatPtr != nullptr) calloc.free(flatPtr);
        calloc.free(outPtr);
        calloc.free(inPtr);
      }
    });
  }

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
  }) async {
    final libPath = _libraryPath;
    return Isolate.run<TimelapseResult>(() {
      final b = _openBindings(libPath);
      final inPtr = inputPath.toNativeUtf8();
      final outPtr = outputVideoPath.toNativeUtf8();
      final objPtr = objectiveLabel.toNativeUtf8();
      final illPtr = illuminationLabel.toNativeUtf8();
      final opts = calloc<OsTimelapseOptions>();
      final rep = calloc<OsTimelapseReport>();
      try {
        opts.ref
          ..samplingMode = samplingMode
          ..targetDurationSec = targetDurationSec
          ..outputFps = outputFps
          ..captureIntervalSec = captureIntervalSec
          ..windowAvgFrames = 4
          ..enableDeflicker = enableDeflicker ? 1 : 0
          ..enableColorSmooth = enableColorSmooth ? 1 : 0
          ..enableDriftLock = stabMode > 0 ? 1 : 0
          ..stabMode = stabMode
          ..zoomStart = zoomStart
          ..zoomEnd = zoomEnd
          ..zoomAnchorX = 0.5
          ..zoomAnchorY = 0.5
          ..showTimecodeHud = showTimecodeHud ? 1 : 0
          ..umPerPixel = umPerPixel
          ..objectiveLabel = objPtr
          ..illuminationLabel = illPtr;
        final rc = b.buildTimelapse(inPtr, outPtr, opts, rep);
        return TimelapseResult(
          ok: rc == 0,
          outputVideoPath: outputVideoPath,
          inputFrames: rep.ref.inputFrames,
          outputFrames: rep.ref.outputFrames,
          effectiveSpeedup: rep.ref.effectiveSpeedup,
          flickerBefore: rep.ref.flickerBefore,
          flickerAfter: rep.ref.flickerAfter,
          elapsedMs: rep.ref.elapsedMs,
          error: rc == 0 ? '' : _statusMessage(rc),
        );
      } finally {
        calloc.free(rep);
        calloc.free(opts);
        calloc.free(illPtr);
        calloc.free(objPtr);
        calloc.free(outPtr);
        calloc.free(inPtr);
      }
    });
  }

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
  }) async {
    final libPath = _libraryPath;
    return Isolate.run<RecognizeVideoResult>(() {
      final b = _openBindings(libPath);
      final inPtr = inputPath.toNativeUtf8();
      final outPtr = outputDir.toNativeUtf8();
      final modPtr = modelDir.toNativeUtf8();
      final opts = calloc<OsRecognizeOptions>();
      final rep = calloc<OsRecognizeReport>();
      try {
        opts.ref
          ..devicePref = devicePref
          ..frameStride = frameStride
          ..maxFrames = maxFrames
          ..confOverride = confOverride
          ..umPerPixel = umPerPixel
          ..enforceCommercialGate = 0;
        final rc = b.recognizeVideo(inPtr, outPtr, modPtr, opts, rep);
        return RecognizeVideoResult(
          ok: rc == 0,
          outputDir: outputDir,
          outputVideoPath: p.join(outputDir, 'annotated.mp4'),
          summaryJsonPath: p.join(outputDir, 'results.json'),
          framesProcessed: rep.ref.framesProcessed,
          uniqueTracks: rep.ref.uniqueTracks,
          avgInferMs: rep.ref.avgInferMs,
          elapsedMs: rep.ref.elapsedMs,
          error: rc == 0 ? '' : _statusMessage(rc),
        );
      } finally {
        calloc.free(rep);
        calloc.free(opts);
        calloc.free(modPtr);
        calloc.free(outPtr);
        calloc.free(inPtr);
      }
    });
  }

  @override
  Future<String?> extractVideoFramePng({
    required String videoPath,
    required double normalizedPos,
    required String outPngPath,
  }) async {
    final libPath = _libraryPath;
    return Isolate.run<String?>(() {
      final b = _openBindings(libPath);
      final vPtr = videoPath.toNativeUtf8();
      final oPtr = outPngPath.toNativeUtf8();
      final w = calloc<Int32>();
      final h = calloc<Int32>();
      final dur = calloc<Double>();
      try {
        final rc = b.extractVideoFramePng(vPtr, normalizedPos, oPtr, w, h, dur);
        return rc == 0 ? outPngPath : null;
      } finally {
        calloc.free(dur);
        calloc.free(h);
        calloc.free(w);
        calloc.free(oPtr);
        calloc.free(vPtr);
      }
    });
  }

  @override
  Future<PipelineRunResult> runPipeline({
    required String inputPath,
    required String outputDir,
    required PipelineRunOptions options,
    double fallbackFps = 30.0,
    void Function(PipelineProgress)? onProgress,
  }) async {
    final libPath = _libraryPath;
    // Register job ID on the UI isolate first so immediate cancellation never races with worker startup.
    _activePipelineJobId = _openSync().pipelineBeginJob();
    final rx = ReceivePort();
    final done = Completer<PipelineRunResult>();
    late final StreamSubscription<dynamic> sub;
    sub = rx.listen((msg) {
      if (msg is List && msg.isNotEmpty && msg[0] == 'progress') {
        onProgress?.call(PipelineProgress(
          stepIndex: msg[1] as int,
          totalSteps: msg[2] as int,
          progress01: msg[3] as double,
          stageLabel: msg[4] as String,
        ));
      } else if (msg is PipelineRunResult) {
        if (!done.isCompleted) done.complete(msg);
      } else if (msg is List && msg.isNotEmpty && msg[0] == 'error') {
        if (!done.isCompleted) {
          done.complete(PipelineRunResult(ok: false, error: msg[1].toString()));
        }
      }
    });

    try {
      await Isolate.spawn<_PipelineWorkerArgs>(
        _pipelineWorkerEntry,
        _PipelineWorkerArgs(
          replyPort: rx.sendPort,
          libPath: libPath,
          inputPath: inputPath,
          outputDir: outputDir,
          options: options,
          fallbackFps: fallbackFps,
        ),
      );
      return await done.future;
    } finally {
      await sub.cancel();
      rx.close();
    }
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
    final libPath = _libraryPath;
    final effectiveParams = ispParams ?? MicroIspParams.fromPreset(ispPreset);
    final runIsp = enableVisualIsp && (ispPreset > 0 || effectiveParams.useCustomParams);
    return Isolate.run<FrameIspPreview?>(() {
      final b = _openBindings(libPath);
      final inPtr = inputPath.toNativeUtf8();
      final bPtr = outBeforePng.toNativeUtf8();
      final aPtr = outAfterPng.toNativeUtf8();
      final cIsp = calloc<OsIspParams>();
      try {
        _writeOsIspParams(cIsp.ref, effectiveParams);
        final rc = b.previewFrameIspEx(
          inPtr,
          normalizedPos,
          autoCropEyepiece ? 1 : 0,
          runIsp ? 1 : 0,
          cIsp,
          umPerPixel,
          bPtr,
          aPtr,
        );
        if (rc != 0) return null;
        return FrameIspPreview(beforePngPath: outBeforePng, afterPngPath: outAfterPng);
      } finally {
        calloc.free(cIsp);
        calloc.free(aPtr);
        calloc.free(bPtr);
        calloc.free(inPtr);
      }
    });
  }

  @override
  Future<SequencePreviewBundle?> prepareSequencePreview({
    required String seqDir,
    required String outDir,
    double previewFps = 12.0,
    int maxThumbs = 16,
    int thumbMaxDim = 136,
  }) async {
    final libPath = _libraryPath;
    return Isolate.run<SequencePreviewBundle?>(() {
      final b = _openBindings(libPath);
      final inPtr = seqDir.toNativeUtf8();
      final outPtr = outDir.toNativeUtf8();
      final written = calloc<Int32>();
      var cap = 131072;
      var buf = calloc<Uint8>(cap);
      try {
        var rc = b.prepareSequencePreview(
          inPtr,
          outPtr,
          previewFps,
          maxThumbs,
          thumbMaxDim,
          buf.cast<Utf8>(),
          cap,
          written,
        );
        if (rc == 8 && written.value > cap) {
          calloc.free(buf);
          cap = written.value + 16;
          buf = calloc<Uint8>(cap);
          rc = b.prepareSequencePreview(
            inPtr,
            outPtr,
            previewFps,
            maxThumbs,
            thumbMaxDim,
            buf.cast<Utf8>(),
            cap,
            written,
          );
        }
        if (rc != 0) return null;
        final j = _decodeJsonMap(buf.cast<Utf8>().toDartString());
        final bundle = SequencePreviewBundle.fromJson(j);
        return bundle.ok ? bundle : null;
      } finally {
        calloc.free(buf);
        calloc.free(written);
        calloc.free(outPtr);
        calloc.free(inPtr);
      }
    });
  }

  @override
  ScaleBarCalc computeScaleBar({
    required double umPerPixel,
    required double zoomFactor,
    required int imageWidth,
  }) {
    if (!isAvailable || umPerPixel <= 0.0 || imageWidth <= 0) {
      return const ScaleBarCalc(barPixels: 0, barUm: 0.0);
    }
    final b = _openSync();
    final outUm = calloc<Double>();
    try {
      final px = b.scaleBarPixels(umPerPixel, zoomFactor, imageWidth, outUm);
      return ScaleBarCalc(barPixels: px, barUm: outUm.value);
    } finally {
      calloc.free(outUm);
    }
  }

  @override
  Future<LiveRecognizerSession> createLiveRecognizer({
    required String modelDir,
    int devicePref = 0,
  }) async {
    return _NativeIsolateLiveRecognizer.spawn(
      libraryPath: _libraryPath,
      modelDir: modelDir,
      devicePref: devicePref,
    );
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
    if (!isAvailable) return false;
    final libPath = _libraryPath;
    return Isolate.run<bool>(() {
      final b = _openBindings(libPath);
      final lp = beforePath.toNativeUtf8();
      final rp = afterPath.toNativeUtf8();
      final op = outputPath.toNativeUtf8();
      final ll = leftLabel.toNativeUtf8();
      final rl = rightLabel.toNativeUtf8();
      final obj = objectiveLabel.isEmpty ? nullptr : objectiveLabel.toNativeUtf8();
      final ill = illuminationLabel.isEmpty ? nullptr : illuminationLabel.toNativeUtf8();
      try {
        final rc = b.exportSideBySide(
          lp,
          rp,
          op,
          ll,
          rl,
          autoCropLeftEyepiece ? 1 : 0,
          extraUmPerPixel,
          obj,
          ill,
        );
        return rc == 0 && File(outputPath).existsSync();
      } finally {
        if (ill != nullptr) calloc.free(ill);
        if (obj != nullptr) calloc.free(obj);
        calloc.free(rl);
        calloc.free(ll);
        calloc.free(op);
        calloc.free(rp);
        calloc.free(lp);
      }
    });
  }

  @override
  Future<EdgeSnapSample?> snapImagePoint({
    required String imagePath,
    required Offset normPoint,
    int radiusPx = 10,
    int patchSide = 21,
  }) async {
    if (!isAvailable || imagePath.isEmpty || !File(imagePath).existsSync()) return null;
    final b = _openSync();
    final fn = b.snapImageEdgePoint;
    if (fn == null) return null;

    final pPtr = imagePath.toNativeUtf8();
    final ox = calloc<Double>();
    final oy = calloc<Double>();
    final ostr = calloc<Double>();
    final osnap = calloc<Int32>();
    final pBytes = patchSide > 0 ? patchSide * patchSide * 4 : 0;
    final patchPtr = pBytes > 0 ? calloc<Uint8>(pBytes) : nullptr;
    try {
      final rc = fn(
        pPtr,
        normPoint.dx,
        normPoint.dy,
        radiusPx,
        ox,
        oy,
        ostr,
        osnap,
        patchPtr,
        patchSide,
      );
      if (rc != 0) return null;
      Uint8List? rgba;
      if (patchPtr != nullptr && pBytes > 0) {
        rgba = Uint8List.fromList(patchPtr.asTypedList(pBytes));
      }
      return EdgeSnapSample(
        pointNorm: Offset(ox.value, oy.value),
        snapped: osnap.value != 0,
        edgeStrength: ostr.value,
        rgbaPatch: rgba,
        patchSide: patchSide,
      );
    } finally {
      if (patchPtr != nullptr) calloc.free(patchPtr);
      calloc.free(osnap);
      calloc.free(ostr);
      calloc.free(oy);
      calloc.free(ox);
      calloc.free(pPtr);
    }
  }

  @override
  Future<bool> exportCalibratedTiff({
    required String inputImagePath,
    required String outputTiffPath,
    double umPerPixel = 0.0,
    String objectiveLabel = '',
    String illuminationLabel = '',
    bool burnScaleBar = false,
  }) async {
    if (!isAvailable) return false;
    final libPath = _libraryPath;
    return Isolate.run<bool>(() {
      final b = _openBindings(libPath);
      final fn = b.exportCalibratedTiff;
      if (fn == null) return false;
      final ip = inputImagePath.toNativeUtf8();
      final op = outputTiffPath.toNativeUtf8();
      final obj = objectiveLabel.isEmpty ? nullptr : objectiveLabel.toNativeUtf8();
      final ill = illuminationLabel.isEmpty ? nullptr : illuminationLabel.toNativeUtf8();
      try {
        final rc = fn(ip, op, umPerPixel, obj, ill, burnScaleBar ? 1 : 0);
        return rc == 0 && File(outputTiffPath).existsSync();
      } finally {
        if (ill != nullptr) calloc.free(ill);
        if (obj != nullptr) calloc.free(obj);
        calloc.free(op);
        calloc.free(ip);
      }
    });
  }
}

// Persistent background Isolate owning one native os_live_video_session_t* so real-time
// playback ROI detection keeps continuous temporal stabilizer state with zero UI jank.
class _NativeIsolateLiveRecognizer implements LiveRecognizerSession {
  _NativeIsolateLiveRecognizer._(this._isolate, this._cmdPort, this._responses);

  final Isolate _isolate;
  final SendPort _cmdPort;
  final ReceivePort _responses;
  final Map<int, Completer<Object?>> _pending = {};
  int _nextReqId = 1;
  bool _disposed = false;

  static Future<_NativeIsolateLiveRecognizer> spawn({
    required String libraryPath,
    required String modelDir,
    required int devicePref,
  }) async {
    final handshake = ReceivePort();
    final iso = await Isolate.spawn<_LiveIsoInit>(
      _liveWorkerMain,
      _LiveIsoInit(handshake.sendPort, libraryPath, modelDir, devicePref),
    );
    final cmdPort = await handshake.first as SendPort;
    handshake.close();

    final respPort = ReceivePort();
    cmdPort.send(['bind_reply', respPort.sendPort]);
    final client = _NativeIsolateLiveRecognizer._(iso, cmdPort, respPort);
    respPort.listen((msg) {
      if (msg is List && msg.length == 2) {
        final id = msg[0] as int;
        final val = msg[1];
        client._pending.remove(id)?.complete(val);
      }
    });
    return client;
  }

  Future<T?> _rpc<T>(List<Object?> payload) async {
    if (_disposed) return null;
    final id = _nextReqId++;
    final c = Completer<Object?>();
    _pending[id] = c;
    _cmdPort.send([id, ...payload]);
    final res = await c.future;
    return res as T?;
  }

  @override
  Future<bool> configure({required String modelDir, int devicePref = 0}) async {
    return (await _rpc<bool>(['configure', modelDir, devicePref])) ?? false;
  }

  @override
  Future<bool> openMedia(String mediaPath, {bool autoCropEyepiece = true}) async {
    return (await _rpc<bool>(['open', mediaPath, autoCropEyepiece])) ?? false;
  }

  @override
  Future<LiveRecognitionSnapshot?> stepAtMs(
    double playbackTsMs, {
    double umPerPixel = 0.0,
  }) async {
    return _rpc<LiveRecognitionSnapshot>(['step', playbackTsMs, umPerPixel]);
  }

  @override
  Future<EdgeSnapSample?> snapActiveFramePoint(
    Offset normPoint, {
    int radiusPx = 10,
    bool croppedSpace = false,
    int patchSide = 21,
  }) async {
    return _rpc<EdgeSnapSample>([
      'snap',
      normPoint.dx,
      normPoint.dy,
      radiusPx,
      croppedSpace,
      patchSide,
    ]);
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    try {
      _cmdPort.send(['shutdown']);
    } catch (_) {}
    for (final c in _pending.values) {
      if (!c.isCompleted) c.complete(null);
    }
    _pending.clear();
    _responses.close();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    _isolate.kill(priority: Isolate.immediate);
  }
}

class _LiveIsoInit {
  const _LiveIsoInit(this.handshake, this.libraryPath, this.modelDir, this.devicePref);
  final SendPort handshake;
  final String libraryPath;
  final String modelDir;
  final int devicePref;
}

void _liveWorkerMain(_LiveIsoInit init) {
  final inbox = ReceivePort();
  init.handshake.send(inbox.sendPort);

  OpenScopyBindings? bindings;
  if (init.libraryPath.isNotEmpty && File(init.libraryPath).existsSync()) {
    bindings = _openBindings(init.libraryPath);
  }

  Pointer<Void> session = nullptr;
  String activeMediaPath = '';
  const roiCap = 64;
  final roisBuf = calloc<OsLiveRoi>(roiCap);
  final roisV2Buf = calloc<OsLiveRoiV2>(roiCap);
  final cntBuf = calloc<Int32>();
  final infoBuf = calloc<OsLiveStepInfo>();

  void recreateSession(String modelDir, int devicePref) {
    final b = bindings;
    if (b == null) return;
    if (session != nullptr) {
      b.liveSessionDestroy(session);
      session = nullptr;
    }
    final mPtr = modelDir.toNativeUtf8();
    final outSess = calloc<Pointer<Void>>();
    try {
      if (b.liveSessionCreate(mPtr, devicePref, outSess) == 0) {
        session = outSess.value;
      }
    } finally {
      calloc.free(outSess);
      calloc.free(mPtr);
    }
  }

  recreateSession(init.modelDir, init.devicePref);
  SendPort? replyPort;

  inbox.listen((raw) {
    if (raw is! List || raw.isEmpty) return;
    if (raw[0] == 'bind_reply') {
      replyPort = raw[1] as SendPort;
      return;
    }
    if (raw[0] == 'shutdown') {
      if (bindings != null && session != nullptr) {
        bindings.liveSessionDestroy(session);
        session = nullptr;
      }
      calloc.free(infoBuf);
      calloc.free(cntBuf);
      calloc.free(roisV2Buf);
      calloc.free(roisBuf);
      inbox.close();
      return;
    }

    final reqId = raw[0] as int;
    final op = raw[1] as String;
    final b = bindings;

    if (op == 'configure') {
      final modelDir = raw[2] as String;
      final devicePref = raw[3] as int;
      recreateSession(modelDir, devicePref);
      if (activeMediaPath.isNotEmpty && b != null && session != nullptr) {
        final pPtr = activeMediaPath.toNativeUtf8();
        b.liveSessionOpen(session, pPtr, 1);
        calloc.free(pPtr);
      }
      replyPort?.send([reqId, session != nullptr]);
    } else if (op == 'open') {
      final path = raw[2] as String;
      final autoCrop = raw[3] as bool;
      if (b == null || session == nullptr) {
        replyPort?.send([reqId, false]);
        return;
      }
      final pPtr = path.toNativeUtf8();
      try {
        final rc = b.liveSessionOpen(session, pPtr, autoCrop ? 1 : 0);
        if (rc == 0) activeMediaPath = path;
        replyPort?.send([reqId, rc == 0]);
      } finally {
        calloc.free(pPtr);
      }
    } else if (op == 'step') {
      final tsMs = raw[2] as double;
      final ump = raw[3] as double;
      if (b == null || session == nullptr || activeMediaPath.isEmpty) {
        replyPort?.send([reqId, null]);
        return;
      }
      final stepV2 = b.liveSessionStepV2;
      final boxes = <DetectionBox>[];
      if (stepV2 != null) {
        final rc = stepV2(session, tsMs, ump, roisV2Buf, roiCap, cntBuf, infoBuf);
        if (rc != 0) {
          replyPort?.send([reqId, null]);
          return;
        }
        final total = cntBuf.value;
        final n = total < roiCap ? total : roiCap;
        for (var i = 0; i < n; i++) {
          final r = (roisV2Buf + i).ref;
          final enPtr = b.liveSessionClassName(session, r.classId, 0);
          final zhPtr = b.liveSessionClassName(session, r.classId, 1);
          final en = enPtr == nullptr ? '' : enPtr.toDartString();
          final zh = zhPtr == nullptr ? en : zhPtr.toDartString();
          final tCnt = r.trailCount.clamp(0, 16);
          final trail = <Offset>[
            for (var k = 0; k < tCnt; k++) Offset(r.trailXNorm[k], r.trailYNorm[k]),
          ];
          boxes.add(DetectionBox(
            x1Norm: r.x1Norm,
            y1Norm: r.y1Norm,
            x2Norm: r.x2Norm,
            y2Norm: r.y2Norm,
            predClass: en,
            predZh: zh.isEmpty ? en : zh,
            conf: r.conf,
            trackId: r.trackId,
            majorPx: r.majorPx,
            minorPx: r.minorPx,
            angleDeg: r.angleDeg,
            areaPx2: r.areaPx2,
            circularity: r.circularity,
            sizeUm: r.majorUm,
            minorUm: r.minorUm,
            areaUm2: r.areaUm2,
            speedPxS: r.speedPxS,
            meanSpeedPxS: r.meanSpeedPxS,
            pathLenPx: r.pathLenPx,
            netDispPx: r.netDispPx,
            linearity: r.linearity,
            speedUmS: r.speedUmS,
            meanSpeedUmS: r.meanSpeedUmS,
            pathLenUm: r.pathLenUm,
            netDispUm: r.netDispUm,
            coasting: r.coasting != 0,
            trailNorm: trail,
          ));
        }
      } else {
        final rc = b.liveSessionStep(session, tsMs, ump, roisBuf, roiCap, cntBuf, infoBuf);
        if (rc != 0) {
          replyPort?.send([reqId, null]);
          return;
        }
        final total = cntBuf.value;
        final n = total < roiCap ? total : roiCap;
        for (var i = 0; i < n; i++) {
          final r = (roisBuf + i).ref;
          final enPtr = b.liveSessionClassName(session, r.classId, 0);
          final zhPtr = b.liveSessionClassName(session, r.classId, 1);
          final en = enPtr == nullptr ? '' : enPtr.toDartString();
          final zh = zhPtr == nullptr ? en : zhPtr.toDartString();
          boxes.add(DetectionBox(
            x1Norm: r.x1Norm,
            y1Norm: r.y1Norm,
            x2Norm: r.x2Norm,
            y2Norm: r.y2Norm,
            predClass: en,
            predZh: zh.isEmpty ? en : zh,
            conf: r.conf,
            trackId: r.trackId,
            sizeUm: r.sizeUm,
            speedPxS: r.speedPxS,
            speedUmS: ump > 0.0 ? r.speedPxS * ump : 0.0,
            coasting: r.coasting != 0,
          ));
        }
      }
      final provPtr = b.liveSessionProvider(session);
      final prov = provPtr == nullptr ? '' : provPtr.toDartString();
      final info = infoBuf.ref;
      replyPort?.send([
        reqId,
        LiveRecognitionSnapshot(
          mediaPath: activeMediaPath,
          boxes: boxes,
          videoWidth: info.videoWidth,
          videoHeight: info.videoHeight,
          videoFps: info.videoFps,
          videoDurationSec: info.videoDurationSec,
          frameTsMs: info.frameTsMs,
          inferMs: info.inferMs,
          provider: prov,
          eyepieceCropped: info.eyepieceCropped != 0,
        ),
      ]);
    } else if (op == 'snap') {
      final xn = raw[2] as double;
      final yn = raw[3] as double;
      final rad = raw[4] as int;
      final cropped = raw[5] as bool;
      final side = raw[6] as int;
      final fn = b?.liveSessionSnapPoint;
      if (fn == null || session == nullptr || activeMediaPath.isEmpty) {
        replyPort?.send([reqId, null]);
        return;
      }
      final ox = calloc<Double>();
      final oy = calloc<Double>();
      final ostr = calloc<Double>();
      final osnap = calloc<Int32>();
      final pBytes = side > 0 ? side * side * 4 : 0;
      final patchPtr = pBytes > 0 ? calloc<Uint8>(pBytes) : nullptr;
      try {
        final rc = fn(
          session,
          xn,
          yn,
          rad,
          cropped ? 1 : 0,
          ox,
          oy,
          ostr,
          osnap,
          patchPtr,
          side,
        );
        if (rc != 0) {
          replyPort?.send([reqId, null]);
          return;
        }
        Uint8List? rgba;
        if (patchPtr != nullptr && pBytes > 0) {
          rgba = Uint8List.fromList(patchPtr.asTypedList(pBytes));
        }
        replyPort?.send([
          reqId,
          EdgeSnapSample(
            pointNorm: Offset(ox.value, oy.value),
            snapped: osnap.value != 0,
            edgeStrength: ostr.value,
            rgbaPatch: rgba,
            patchSide: side,
          ),
        ]);
      } finally {
        if (patchPtr != nullptr) calloc.free(patchPtr);
        calloc.free(osnap);
        calloc.free(ostr);
        calloc.free(oy);
        calloc.free(ox);
      }
    }
  });
}

class _PipelineWorkerArgs {
  const _PipelineWorkerArgs({
    required this.replyPort,
    required this.libPath,
    required this.inputPath,
    required this.outputDir,
    required this.options,
    required this.fallbackFps,
  });

  final SendPort replyPort;
  final String libPath;
  final String inputPath;
  final String outputDir;
  final PipelineRunOptions options;
  final double fallbackFps;
}

SendPort? _workerProgressPort;

void _nativePipelineProgressTrampoline(
  int stepIdx,
  int totalSteps,
  double progress01,
  Pointer<Utf8> labelPtr,
  Pointer<Void> userData,
) {
  final label = labelPtr == nullptr ? '' : labelPtr.toDartString();
  _workerProgressPort?.send(<Object>[
    'progress',
    stepIdx,
    totalSteps,
    progress01.clamp(0.0, 1.0),
    label,
  ]);
}

void _pipelineWorkerEntry(_PipelineWorkerArgs args) {
  _workerProgressPort = args.replyPort;
  try {
    final b = _openBindings(args.libPath);
    final inPtr = args.inputPath.toNativeUtf8();
    final outPtr = args.outputDir.toNativeUtf8();
    final modPtr =
        args.options.modelDir.isEmpty ? nullptr : args.options.modelDir.toNativeUtf8();
    final objPtr = args.options.objectiveLabel.toNativeUtf8();
    final illPtr = args.options.illuminationLabel.toNativeUtf8();
    final copts = calloc<OsPipelineOptions>();
    final written = calloc<Int32>();
    var cap = 65536;
    var buf = calloc<Uint8>(cap);
    final cbPtr = Pointer.fromFunction<OsPipelineProgressCbNative>(
      _nativePipelineProgressTrampoline,
    );
    try {
      copts.ref
        ..trimStartSec = args.options.trimStartSec
        ..trimEndSec = args.options.trimEndSec
        ..autoCropEyepiece = args.options.autoCropEyepiece ? 1 : 0
        ..reconMode = args.options.reconMode
        ..stackMaxFrames = args.options.stackMaxFrames
        ..stackFusionMode = args.options.stackFusionMode
        ..timelapseSampling = args.options.timelapseSampling
        ..timelapseStabMode = args.options.timelapseStabMode
        ..timelapseTargetSec = args.options.timelapseTargetSec
        ..enableVisualIsp = args.options.enableVisualIsp ? 1 : 0
        ..ispPreset = args.options.ispPreset
        ..enableGlobal3a = args.options.enableGlobal3a ? 1 : 0
        ..enableAiRecognize = args.options.enableAiRecognize ? 1 : 0
        ..recognizeStride = args.options.recognizeStride
        ..devicePref = args.options.devicePref
        ..burnAnnotations = args.options.burnAnnotations ? 1 : 0
        ..umPerPixel = args.options.umPerPixel
        ..modelDir = modPtr
        ..objectiveLabel = objPtr
        ..illuminationLabel = illPtr
        ..useManualCrop = args.options.manualCropNorm != null ? 1 : 0
        ..manualCropXNorm = args.options.manualCropNorm?.left ?? 0.0
        ..manualCropYNorm = args.options.manualCropNorm?.top ?? 0.0
        ..manualCropWNorm = args.options.manualCropNorm?.width ?? 0.0
        ..manualCropHNorm = args.options.manualCropNorm?.height ?? 0.0;
      _writeOsIspParams(copts.ref.ispParams, args.options.ispParams);
      var rc = b.runPipeline(
        inPtr,
        outPtr,
        copts,
        cbPtr.cast<Void>(),
        nullptr,
        buf.cast<Utf8>(),
        cap,
        written,
      );
      if (rc == 8 && written.value > cap) {
        calloc.free(buf);
        cap = written.value + 16;
        buf = calloc<Uint8>(cap);
        rc = b.runPipeline(
          inPtr,
          outPtr,
          copts,
          cbPtr.cast<Void>(),
          nullptr,
          buf.cast<Utf8>(),
          cap,
          written,
        );
      }
      if (rc == 9) {
        args.replyPort.send(const PipelineRunResult(ok: false, cancelled: true, error: '已取消出片'));
        return;
      }
      if (rc != 0) {
        args.replyPort.send(PipelineRunResult(ok: false, error: _statusMessage(rc)));
        return;
      }
      final j = _decodeJsonMap(buf.cast<Utf8>().toDartString());
      final rjPath = j['results_json_path'] as String? ?? '';
      var aiRes = const AiRecognitionResults();
      if (rjPath.isNotEmpty && File(rjPath).existsSync()) {
        aiRes = AiRecognitionResults.fromJsonString(
          File(rjPath).readAsStringSync(),
          fallbackFps: args.fallbackFps,
        );
      }
      args.replyPort.send(PipelineRunResult(
        ok: j['ok'] as bool? ?? true,
        isVideoOutput: j['is_video_output'] as bool? ?? false,
        primaryOutputPath: j['primary_output_path'] as String? ?? '',
        annotatedOutputPath: j['annotated_output_path'] as String? ?? '',
        beforePreviewPath: j['before_preview_path'] as String? ?? '',
        afterPreviewPath: j['after_preview_path'] as String? ?? '',
        depthMapPath: j['depth_map_path'] as String? ?? '',
        resultsJsonPath: rjPath,
        outputWidth: (j['output_width'] as num?)?.toInt() ?? 0,
        outputHeight: (j['output_height'] as num?)?.toInt() ?? 0,
        framesProcessed: (j['frames_processed'] as num?)?.toInt() ?? 0,
        uniqueTracks: (j['unique_tracks'] as num?)?.toInt() ?? 0,
        sharpnessGain: (j['sharpness_gain'] as num?)?.toDouble() ?? 1.0,
        eyepieceCropped: j['eyepiece_cropped'] as bool? ?? false,
        elapsedMs: (j['elapsed_ms'] as num?)?.toDouble() ?? 0.0,
        metricsSummaryZh: j['metrics_summary_zh'] as String? ?? '',
        metricsSummaryEn: j['metrics_summary_en'] as String? ?? '',
        aiResults: aiRes,
      ));
    } finally {
      calloc.free(buf);
      calloc.free(written);
      calloc.free(copts);
      calloc.free(illPtr);
      calloc.free(objPtr);
      if (modPtr != nullptr) calloc.free(modPtr);
      calloc.free(outPtr);
      calloc.free(inPtr);
    }
  } catch (e) {
    args.replyPort.send(<Object>['error', '$e']);
  } finally {
    _workerProgressPort = null;
  }
}
