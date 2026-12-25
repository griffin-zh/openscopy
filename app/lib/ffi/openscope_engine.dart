import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

import 'openscope_bindings.dart';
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
    this.lscStrength = 0.85,
    this.cacFringeStrength = 0.70,
    this.enableAe = true,
    this.enableAwb = true,
    this.global3aLock = true,
    this.exposureEv = 0.0,
    this.wbTemperature = 0.0,
    this.wbTint = 0.0,
    this.ldciStrength = 0.28,
    this.textureStrength = 0.45,
    this.enablePseudoPhase = false,
    this.lumaDenoiseStrength = 0.45,
    this.chromaDenoiseStrength = 0.60,
    this.saturationGain = 1.08,
    this.enableDarkfieldBlackFloor = false,
    this.darkfieldBlackFloor = 0.06,
  });

  // Mirrors C++ SimpleIspConfig::FromPreset defaults so sliders match each preset accurately.
  factory MicroIspParams.fromPreset(int preset, {bool global3aLock = true}) {
    switch (preset) {
      case 2: // Pseudo-Phase
        return MicroIspParams(
          preset: 2,
          global3aLock: global3aLock,
          ldciStrength: 0.48,
          textureStrength: 0.55,
          enablePseudoPhase: true,
          saturationGain: 1.04,
        );
      case 3: // Darkfield
        return MicroIspParams(
          preset: 3,
          global3aLock: global3aLock,
          lscStrength: 0.0,
          cacFringeStrength: 0.55,
          enableAwb: false,
          ldciStrength: 0.18,
          textureStrength: 0.40,
          lumaDenoiseStrength: 0.50,
          chromaDenoiseStrength: 0.70,
          saturationGain: 1.12,
          enableDarkfieldBlackFloor: true,
          darkfieldBlackFloor: 0.065,
        );
      case 4: // Virtual Rheinberg
        return MicroIspParams(
          preset: 4,
          global3aLock: global3aLock,
          ldciStrength: 0.48,
          textureStrength: 0.55,
          enablePseudoPhase: true,
          saturationGain: 1.04,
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
  final double ldciStrength;
  final double textureStrength;
  final bool enablePseudoPhase;
  final double lumaDenoiseStrength;
  final double chromaDenoiseStrength;
  final double saturationGain;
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
    double? ldciStrength,
    double? textureStrength,
    bool? enablePseudoPhase,
    double? lumaDenoiseStrength,
    double? chromaDenoiseStrength,
    double? saturationGain,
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
      ldciStrength: ldciStrength ?? this.ldciStrength,
      textureStrength: textureStrength ?? this.textureStrength,
      enablePseudoPhase: enablePseudoPhase ?? this.enablePseudoPhase,
      lumaDenoiseStrength: lumaDenoiseStrength ?? this.lumaDenoiseStrength,
      chromaDenoiseStrength: chromaDenoiseStrength ?? this.chromaDenoiseStrength,
      saturationGain: saturationGain ?? this.saturationGain,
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
    ..ldciStrength = src.ldciStrength
    ..textureStrength = src.textureStrength
    ..enablePseudoPhase = src.enablePseudoPhase ? 1 : 0
    ..lumaDenoiseStrength = src.lumaDenoiseStrength
    ..chromaDenoiseStrength = src.chromaDenoiseStrength
    ..saturationGain = src.saturationGain
    ..enableDarkfieldBlackFloor = src.enableDarkfieldBlackFloor ? 1 : 0
    ..darkfieldBlackFloor = src.darkfieldBlackFloor;
}

class PipelineRunOptions {
  const PipelineRunOptions({
    this.trimStartSec = 0.0,
    this.trimEndSec = 0.0,
    this.autoCropEyepiece = false,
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

class PipelineRunResult {
  const PipelineRunResult({
    required this.ok,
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
    this.aiResults = const AiRecognitionResults(),
    this.error = '',
  });

  final bool ok;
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
  final AiRecognitionResults aiResults;
  final String error;
}

class FrameIspPreview {
  const FrameIspPreview({required this.beforePngPath, required this.afterPngPath});
  final String beforePngPath;
  final String afterPngPath;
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
  Future<void> dispose();
}

class ScaleBarCalc {
  const ScaleBarCalc({required this.barPixels, required this.barUm});

  final int barPixels;
  final double barUm;
  bool get valid => barPixels > 0 && barUm > 0;
}

abstract class OpenScopeEngine {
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
  });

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

  ScaleBarCalc computeScaleBar({
    required double umPerPixel,
    required double zoomFactor,
    required int imageWidth,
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
    default:
      return '内核错误 ($code)';
  }
}

// Resolves openscope_c_api.dll from exe directory, env override, or local repo build folders.
String resolveNativeLibraryPath({String? explicitPath}) {
  if (explicitPath != null && explicitPath.isNotEmpty && File(explicitPath).existsSync()) {
    return explicitPath;
  }
  final env = Platform.environment['OPENSCOPE_C_API_DLL'];
  if (env != null && env.isNotEmpty && File(env).existsSync()) return env;

  final libName = Platform.isWindows
      ? 'openscope_c_api.dll'
      : (Platform.isMacOS ? 'libopenscope_c_api.dylib' : 'libopenscope_c_api.so');

  final exeDir = p.dirname(Platform.resolvedExecutable);
  final cwd = Directory.current.path;
  final candidates = <String>[
    p.join(exeDir, libName),
    p.join(cwd, libName),
    p.join(cwd, '..', 'build-ort-dml', libName),
    p.join(cwd, '..', 'build-ort-cuda', libName),
    p.join(cwd, '..', 'build-installed', libName),
    p.join(cwd, 'openscope', 'build-ort-dml', libName),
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
OpenScopeBindings _openBindings(String libPath) {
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
  return OpenScopeBindings(DynamicLibrary.open(libPath));
}

class NativeOpenScopeEngine implements OpenScopeEngine {
  NativeOpenScopeEngine({String? explicitLibraryPath})
      : _libraryPath = resolveNativeLibraryPath(explicitPath: explicitLibraryPath);

  final String _libraryPath;
  OpenScopeBindings? _syncBindings;

  OpenScopeBindings _openSync() {
    return _syncBindings ??= _openBindings(_libraryPath);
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
  }) async {
    final libPath = _libraryPath;
    return Isolate.run<PipelineRunResult>(() {
      final b = _openBindings(libPath);
      final inPtr = inputPath.toNativeUtf8();
      final outPtr = outputDir.toNativeUtf8();
      final modPtr = options.modelDir.isEmpty ? nullptr : options.modelDir.toNativeUtf8();
      final objPtr = options.objectiveLabel.toNativeUtf8();
      final illPtr = options.illuminationLabel.toNativeUtf8();
      final copts = calloc<OsPipelineOptions>();
      final written = calloc<Int32>();
      var cap = 65536;
      var buf = calloc<Uint8>(cap);
      try {
        copts.ref
          ..trimStartSec = options.trimStartSec
          ..trimEndSec = options.trimEndSec
          ..autoCropEyepiece = options.autoCropEyepiece ? 1 : 0
          ..reconMode = options.reconMode
          ..stackMaxFrames = options.stackMaxFrames
          ..stackFusionMode = options.stackFusionMode
          ..timelapseSampling = options.timelapseSampling
          ..timelapseStabMode = options.timelapseStabMode
          ..timelapseTargetSec = options.timelapseTargetSec
          ..enableVisualIsp = options.enableVisualIsp ? 1 : 0
          ..ispPreset = options.ispPreset
          ..enableGlobal3a = options.enableGlobal3a ? 1 : 0
          ..enableAiRecognize = options.enableAiRecognize ? 1 : 0
          ..recognizeStride = options.recognizeStride
          ..devicePref = options.devicePref
          ..burnAnnotations = options.burnAnnotations ? 1 : 0
          ..umPerPixel = options.umPerPixel
          ..modelDir = modPtr
          ..objectiveLabel = objPtr
          ..illuminationLabel = illPtr;
        _writeOsIspParams(copts.ref.ispParams, options.ispParams);
        var rc = b.runPipeline(
          inPtr,
          outPtr,
          copts,
          nullptr,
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
            nullptr,
            nullptr,
            buf.cast<Utf8>(),
            cap,
            written,
          );
        }
        if (rc != 0) {
          return PipelineRunResult(ok: false, error: _statusMessage(rc));
        }
        final j = _decodeJsonMap(buf.cast<Utf8>().toDartString());
        final rjPath = j['results_json_path'] as String? ?? '';
        var aiRes = const AiRecognitionResults();
        if (rjPath.isNotEmpty && File(rjPath).existsSync()) {
          aiRes = AiRecognitionResults.fromJsonString(
            File(rjPath).readAsStringSync(),
            fallbackFps: fallbackFps,
          );
        }
        return PipelineRunResult(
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
          aiResults: aiRes,
        );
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
    });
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
    final runIsp = enableVisualIsp && ispPreset > 0;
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

  OpenScopeBindings? bindings;
  if (init.libraryPath.isNotEmpty && File(init.libraryPath).existsSync()) {
    bindings = _openBindings(init.libraryPath);
  }

  Pointer<Void> session = nullptr;
  String activeMediaPath = '';
  const roiCap = 64;
  final roisBuf = calloc<OsLiveRoi>(roiCap);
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
      final rc = b.liveSessionStep(session, tsMs, ump, roisBuf, roiCap, cntBuf, infoBuf);
      if (rc != 0) {
        replyPort?.send([reqId, null]);
        return;
      }
      final total = cntBuf.value;
      final n = total < roiCap ? total : roiCap;
      final boxes = <DetectionBox>[];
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
          speedUmS: ump > 0.0 ? r.speedPxS * ump : 0.0,
        ));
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
    }
  });
}
