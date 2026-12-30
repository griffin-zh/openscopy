import 'dart:ffi';
import 'package:ffi/ffi.dart';

// Exact mirrors of openscopy/include/openscopy/openscopy_c_api.h structs.

final class OsStackOptions extends Struct {
  @Int32()
  external int maxFrames;
  @Int32()
  external int alignFrames;
  @Int32()
  external int fusionMode;
  @Int32()
  external int enableMicroMotion;
  @Int32()
  external int autoCropValidRoi;
  @Double()
  external double maxAlignmentResidual;
  @Double()
  external double umPerPixel;
  external Pointer<Utf8> objectiveLabel;
  external Pointer<Utf8> illuminationLabel;
}

final class OsStackReport extends Struct {
  @Int32()
  external int totalFramesRead;
  @Int32()
  external int keyframesSelected;
  @Int32()
  external int blurFramesDropped;
  @Int32()
  external int fallbackTriggered;
  @Double()
  external double motionLockedRatio;
  @Double()
  external double sharpnessBestSingle;
  @Double()
  external double sharpnessStacked;
  @Double()
  external double sharpnessGain;
  @Double()
  external double elapsedMs;
}

final class OsEnhanceOptions extends Struct {
  @Int32()
  external int blindFlatField;
  @Int32()
  external int autoCropEyepiece;
  @Int32()
  external int autoWhiteBalance;
  @Int32()
  external int stabilize;
  @Int32()
  external int timelapseStride;
  @Int32()
  external int ispPreset;
  @Int32()
  external int enableGlobal3a;
  @Double()
  external double umPerPixel;
  external Pointer<Utf8> flatRefPath;
  external Pointer<Utf8> objectiveLabel;
  external Pointer<Utf8> illuminationLabel;
}

final class OsEnhanceReport extends Struct {
  @Int32()
  external int framesProcessed;
  @Int32()
  external int framesWritten;
  @Int32()
  external int eyepieceCropApplied;
  @Double()
  external double p50FrameMs;
  @Double()
  external double p95FrameMs;
  @Double()
  external double effectiveFps;
}

final class OsTimelapseOptions extends Struct {
  @Int32()
  external int samplingMode;
  @Double()
  external double targetDurationSec;
  @Double()
  external double outputFps;
  @Double()
  external double captureIntervalSec;
  @Int32()
  external int windowAvgFrames;
  @Int32()
  external int enableDeflicker;
  @Int32()
  external int enableColorSmooth;
  @Int32()
  external int enableDriftLock;
  @Int32()
  external int stabMode;
  @Double()
  external double zoomStart;
  @Double()
  external double zoomEnd;
  @Double()
  external double zoomAnchorX;
  @Double()
  external double zoomAnchorY;
  @Int32()
  external int showTimecodeHud;
  @Double()
  external double umPerPixel;
  external Pointer<Utf8> objectiveLabel;
  external Pointer<Utf8> illuminationLabel;
}

final class OsTimelapseReport extends Struct {
  @Int32()
  external int inputFrames;
  @Int32()
  external int outputFrames;
  @Double()
  external double physicalDurationSec;
  @Double()
  external double effectiveSpeedup;
  @Double()
  external double flickerBefore;
  @Double()
  external double flickerAfter;
  @Double()
  external double colorJitterBefore;
  @Double()
  external double colorJitterAfter;
  @Double()
  external double maxDriftPx;
  @Double()
  external double trajJitterBefore;
  @Double()
  external double trajJitterAfter;
  @Double()
  external double elapsedMs;
}

final class OsRecognizeOptions extends Struct {
  @Int32()
  external int devicePref;
  @Int32()
  external int frameStride;
  @Int32()
  external int maxFrames;
  @Float()
  external double confOverride;
  @Double()
  external double umPerPixel;
  @Int32()
  external int enforceCommercialGate;
}

final class OsRecognizeReport extends Struct {
  @Int32()
  external int framesProcessed;
  @Int32()
  external int uniqueTracks;
  @Double()
  external double avgInferMs;
  @Double()
  external double elapsedMs;
}

final class OsAdviseOptions extends Struct {
  external Pointer<Utf8> modelDir;
  external Pointer<Utf8> previewDir;
  @Double()
  external double umPerPixel;
  @Int32()
  external int devicePref;
}

final class OsIspParams extends Struct {
  @Int32()
  external int useCustomParams;
  @Int32()
  external int preset;
  @Int32()
  external int enableDpc;
  @Float()
  external double lscStrength;
  @Float()
  external double cacFringeStrength;
  @Int32()
  external int enableAe;
  @Int32()
  external int enableAwb;
  @Int32()
  external int global3aLock;
  @Float()
  external double exposureEv;
  @Float()
  external double wbTemperature;
  @Float()
  external double wbTint;
  @Float()
  external double contrast;
  @Float()
  external double highlights;
  @Float()
  external double shadows;
  @Float()
  external double whites;
  @Float()
  external double blacks;
  @Float()
  external double clarity;
  @Int32()
  external int enablePseudoPhase;
  @Float()
  external double lumaDenoiseStrength;
  @Float()
  external double chromaDenoiseStrength;
  @Float()
  external double vibrance;
  @Float()
  external double saturation;
  @Int32()
  external int enableDarkfieldBlackFloor;
  @Float()
  external double darkfieldBlackFloor;
}

final class OsPipelineOptions extends Struct {
  @Double()
  external double trimStartSec;
  @Double()
  external double trimEndSec;
  @Int32()
  external int autoCropEyepiece;
  @Int32()
  external int reconMode;
  @Int32()
  external int stackMaxFrames;
  @Int32()
  external int stackFusionMode;
  @Int32()
  external int timelapseSampling;
  @Int32()
  external int timelapseStabMode;
  @Double()
  external double timelapseTargetSec;
  @Int32()
  external int enableVisualIsp;
  @Int32()
  external int ispPreset;
  @Int32()
  external int enableGlobal3a;
  @Int32()
  external int enableAiRecognize;
  @Int32()
  external int recognizeStride;
  @Int32()
  external int devicePref;
  @Int32()
  external int burnAnnotations;
  @Double()
  external double umPerPixel;
  external Pointer<Utf8> modelDir;
  external Pointer<Utf8> objectiveLabel;
  external Pointer<Utf8> illuminationLabel;
  external OsIspParams ispParams;
  @Int32()
  external int useManualCrop;
  @Double()
  external double manualCropXNorm;
  @Double()
  external double manualCropYNorm;
  @Double()
  external double manualCropWNorm;
  @Double()
  external double manualCropHNorm;
}

final class OsLiveRoi extends Struct {
  @Float()
  external double x1Norm;
  @Float()
  external double y1Norm;
  @Float()
  external double x2Norm;
  @Float()
  external double y2Norm;
  @Float()
  external double conf;
  @Float()
  external double sizeUm;
  @Float()
  external double speedPxS;
  @Int32()
  external int trackId;
  @Int32()
  external int classId;
  @Int32()
  external int coasting;
}

final class OsLiveRoiV2 extends Struct {
  @Float()
  external double x1Norm;
  @Float()
  external double y1Norm;
  @Float()
  external double x2Norm;
  @Float()
  external double y2Norm;
  @Float()
  external double conf;
  @Float()
  external double majorPx;
  @Float()
  external double minorPx;
  @Float()
  external double angleDeg;
  @Float()
  external double areaPx2;
  @Float()
  external double circularity;
  @Float()
  external double majorUm;
  @Float()
  external double minorUm;
  @Float()
  external double areaUm2;
  @Float()
  external double speedPxS;
  @Float()
  external double meanSpeedPxS;
  @Float()
  external double pathLenPx;
  @Float()
  external double netDispPx;
  @Float()
  external double linearity;
  @Float()
  external double speedUmS;
  @Float()
  external double meanSpeedUmS;
  @Float()
  external double pathLenUm;
  @Float()
  external double netDispUm;
  @Int32()
  external int trackId;
  @Int32()
  external int classId;
  @Int32()
  external int coasting;
  @Int32()
  external int trailCount;
  @Array(16)
  external Array<Float> trailXNorm;
  @Array(16)
  external Array<Float> trailYNorm;
}

final class OsLiveStepInfo extends Struct {
  @Int32()
  external int videoWidth;
  @Int32()
  external int videoHeight;
  @Double()
  external double videoFps;
  @Double()
  external double videoDurationSec;
  @Double()
  external double frameTsMs;
  @Double()
  external double inferMs;
  @Int32()
  external int eyepieceCropped;
}

typedef OsStackExNative = Int32 Function(
  Pointer<Utf8>,
  Pointer<Utf8>,
  Pointer<Utf8>,
  Pointer<Utf8>,
  Pointer<OsStackOptions>,
  Pointer<OsStackReport>,
);
typedef OsStackExDart = int Function(
  Pointer<Utf8>,
  Pointer<Utf8>,
  Pointer<Utf8>,
  Pointer<Utf8>,
  Pointer<OsStackOptions>,
  Pointer<OsStackReport>,
);

typedef OsEnhanceNative = Int32 Function(
  Pointer<Utf8>,
  Pointer<Utf8>,
  Pointer<OsEnhanceOptions>,
  Pointer<OsEnhanceReport>,
);
typedef OsEnhanceDart = int Function(
  Pointer<Utf8>,
  Pointer<Utf8>,
  Pointer<OsEnhanceOptions>,
  Pointer<OsEnhanceReport>,
);

typedef OsTimelapseNative = Int32 Function(
  Pointer<Utf8>,
  Pointer<Utf8>,
  Pointer<OsTimelapseOptions>,
  Pointer<OsTimelapseReport>,
);
typedef OsTimelapseDart = int Function(
  Pointer<Utf8>,
  Pointer<Utf8>,
  Pointer<OsTimelapseOptions>,
  Pointer<OsTimelapseReport>,
);

typedef OsScaleBarNative = Int32 Function(Double, Double, Int32, Pointer<Double>);
typedef OsScaleBarDart = int Function(double, double, int, Pointer<Double>);

typedef OsRecognizeVideoNative = Int32 Function(
  Pointer<Utf8>,
  Pointer<Utf8>,
  Pointer<Utf8>,
  Pointer<OsRecognizeOptions>,
  Pointer<OsRecognizeReport>,
);
typedef OsRecognizeVideoDart = int Function(
  Pointer<Utf8>,
  Pointer<Utf8>,
  Pointer<Utf8>,
  Pointer<OsRecognizeOptions>,
  Pointer<OsRecognizeReport>,
);

typedef OsAnalyzeMediaNative = Int32 Function(
  Pointer<Utf8>,
  Pointer<OsAdviseOptions>,
  Pointer<Utf8>,
  Int32,
  Pointer<Int32>,
);
typedef OsAnalyzeMediaDart = int Function(
  Pointer<Utf8>,
  Pointer<OsAdviseOptions>,
  Pointer<Utf8>,
  int,
  Pointer<Int32>,
);

typedef OsExtractFrameNative = Int32 Function(
  Pointer<Utf8>,
  Double,
  Pointer<Utf8>,
  Pointer<Int32>,
  Pointer<Int32>,
  Pointer<Double>,
);
typedef OsExtractFrameDart = int Function(
  Pointer<Utf8>,
  double,
  Pointer<Utf8>,
  Pointer<Int32>,
  Pointer<Int32>,
  Pointer<Double>,
);

typedef OsRunPipelineNative = Int32 Function(
  Pointer<Utf8>,
  Pointer<Utf8>,
  Pointer<OsPipelineOptions>,
  Pointer<Void>,
  Pointer<Void>,
  Pointer<Utf8>,
  Int32,
  Pointer<Int32>,
);
typedef OsRunPipelineDart = int Function(
  Pointer<Utf8>,
  Pointer<Utf8>,
  Pointer<OsPipelineOptions>,
  Pointer<Void>,
  Pointer<Void>,
  Pointer<Utf8>,
  int,
  Pointer<Int32>,
);

typedef OsPreviewFrameIspNative = Int32 Function(
  Pointer<Utf8>,
  Double,
  Int32,
  Int32,
  Double,
  Pointer<Utf8>,
  Pointer<Utf8>,
);
typedef OsPreviewFrameIspDart = int Function(
  Pointer<Utf8>,
  double,
  int,
  int,
  double,
  Pointer<Utf8>,
  Pointer<Utf8>,
);

typedef OsPipelineProgressCbNative = Void Function(
  Int32,
  Int32,
  Double,
  Pointer<Utf8>,
  Pointer<Void>,
);

typedef OsPipelineBeginJobNative = Int64 Function();
typedef OsPipelineBeginJobDart = int Function();

typedef OsPipelineCancelJobNative = Void Function(Int64);
typedef OsPipelineCancelJobDart = void Function(int);

typedef OsPreviewFrameIspExNative = Int32 Function(
  Pointer<Utf8>,
  Double,
  Int32,
  Int32,
  Pointer<OsIspParams>,
  Double,
  Pointer<Utf8>,
  Pointer<Utf8>,
);
typedef OsPreviewFrameIspExDart = int Function(
  Pointer<Utf8>,
  double,
  int,
  int,
  Pointer<OsIspParams>,
  double,
  Pointer<Utf8>,
  Pointer<Utf8>,
);

typedef OsPrepareSequencePreviewNative = Int32 Function(
  Pointer<Utf8>,
  Pointer<Utf8>,
  Double,
  Int32,
  Int32,
  Pointer<Utf8>,
  Int32,
  Pointer<Int32>,
);
typedef OsPrepareSequencePreviewDart = int Function(
  Pointer<Utf8>,
  Pointer<Utf8>,
  double,
  int,
  int,
  Pointer<Utf8>,
  int,
  Pointer<Int32>,
);

typedef OsLiveSessionCreateNative = Int32 Function(
  Pointer<Utf8>,
  Int32,
  Pointer<Pointer<Void>>,
);
typedef OsLiveSessionCreateDart = int Function(
  Pointer<Utf8>,
  int,
  Pointer<Pointer<Void>>,
);

typedef OsLiveSessionOpenNative = Int32 Function(
  Pointer<Void>,
  Pointer<Utf8>,
  Int32,
);
typedef OsLiveSessionOpenDart = int Function(
  Pointer<Void>,
  Pointer<Utf8>,
  int,
);

typedef OsLiveSessionStepNative = Int32 Function(
  Pointer<Void>,
  Double,
  Double,
  Pointer<OsLiveRoi>,
  Int32,
  Pointer<Int32>,
  Pointer<OsLiveStepInfo>,
);
typedef OsLiveSessionStepDart = int Function(
  Pointer<Void>,
  double,
  double,
  Pointer<OsLiveRoi>,
  int,
  Pointer<Int32>,
  Pointer<OsLiveStepInfo>,
);

typedef OsLiveSessionProviderNative = Pointer<Utf8> Function(Pointer<Void>);
typedef OsLiveSessionProviderDart = Pointer<Utf8> Function(Pointer<Void>);

typedef OsLiveSessionClassNameNative = Pointer<Utf8> Function(Pointer<Void>, Int32, Int32);
typedef OsLiveSessionClassNameDart = Pointer<Utf8> Function(Pointer<Void>, int, int);

typedef OsLiveSessionDestroyNative = Void Function(Pointer<Void>);
typedef OsLiveSessionDestroyDart = void Function(Pointer<Void>);

typedef OsExportSideBySideNative = Int32 Function(
  Pointer<Utf8>,
  Pointer<Utf8>,
  Pointer<Utf8>,
  Pointer<Utf8>,
  Pointer<Utf8>,
  Int32,
  Double,
  Pointer<Utf8>,
  Pointer<Utf8>,
);
typedef OsExportSideBySideDart = int Function(
  Pointer<Utf8>,
  Pointer<Utf8>,
  Pointer<Utf8>,
  Pointer<Utf8>,
  Pointer<Utf8>,
  int,
  double,
  Pointer<Utf8>,
  Pointer<Utf8>,
);

typedef OsLiveSessionStepV2Native = Int32 Function(
  Pointer<Void>,
  Double,
  Double,
  Pointer<OsLiveRoiV2>,
  Int32,
  Pointer<Int32>,
  Pointer<OsLiveStepInfo>,
);
typedef OsLiveSessionStepV2Dart = int Function(
  Pointer<Void>,
  double,
  double,
  Pointer<OsLiveRoiV2>,
  int,
  Pointer<Int32>,
  Pointer<OsLiveStepInfo>,
);

typedef OsLiveSessionSnapPointNative = Int32 Function(
  Pointer<Void>,
  Double,
  Double,
  Int32,
  Int32,
  Pointer<Double>,
  Pointer<Double>,
  Pointer<Double>,
  Pointer<Int32>,
  Pointer<Uint8>,
  Int32,
);
typedef OsLiveSessionSnapPointDart = int Function(
  Pointer<Void>,
  double,
  double,
  int,
  int,
  Pointer<Double>,
  Pointer<Double>,
  Pointer<Double>,
  Pointer<Int32>,
  Pointer<Uint8>,
  int,
);

typedef OsSnapImageEdgePointNative = Int32 Function(
  Pointer<Utf8>,
  Double,
  Double,
  Int32,
  Pointer<Double>,
  Pointer<Double>,
  Pointer<Double>,
  Pointer<Int32>,
  Pointer<Uint8>,
  Int32,
);
typedef OsSnapImageEdgePointDart = int Function(
  Pointer<Utf8>,
  double,
  double,
  int,
  Pointer<Double>,
  Pointer<Double>,
  Pointer<Double>,
  Pointer<Int32>,
  Pointer<Uint8>,
  int,
);

typedef OsExportCalibratedTiffNative = Int32 Function(
  Pointer<Utf8>,
  Pointer<Utf8>,
  Double,
  Pointer<Utf8>,
  Pointer<Utf8>,
  Int32,
);
typedef OsExportCalibratedTiffDart = int Function(
  Pointer<Utf8>,
  Pointer<Utf8>,
  double,
  Pointer<Utf8>,
  Pointer<Utf8>,
  int,
);

OsLiveSessionStepV2Dart? _lookupStepV2(DynamicLibrary lib) {
  try {
    return lib.lookupFunction<OsLiveSessionStepV2Native, OsLiveSessionStepV2Dart>(
        'os_live_video_session_step_v2');
  } catch (_) {
    return null;
  }
}

OsLiveSessionSnapPointDart? _lookupSessionSnap(DynamicLibrary lib) {
  try {
    return lib.lookupFunction<OsLiveSessionSnapPointNative, OsLiveSessionSnapPointDart>(
        'os_live_video_session_snap_point');
  } catch (_) {
    return null;
  }
}

OsSnapImageEdgePointDart? _lookupImageSnap(DynamicLibrary lib) {
  try {
    return lib.lookupFunction<OsSnapImageEdgePointNative, OsSnapImageEdgePointDart>(
        'os_snap_image_edge_point');
  } catch (_) {
    return null;
  }
}

OsExportCalibratedTiffDart? _lookupExportTiff(DynamicLibrary lib) {
  try {
    return lib.lookupFunction<OsExportCalibratedTiffNative, OsExportCalibratedTiffDart>(
        'os_export_calibrated_tiff');
  } catch (_) {
    return null;
  }
}

class OpenScopyBindings {
  OpenScopyBindings(DynamicLibrary lib)
      : stackVideoEx = lib.lookupFunction<OsStackExNative, OsStackExDart>('os_stack_video_ex'),
        enhanceVideo = lib.lookupFunction<OsEnhanceNative, OsEnhanceDart>('os_enhance_video'),
        buildTimelapse =
            lib.lookupFunction<OsTimelapseNative, OsTimelapseDart>('os_build_timelapse'),
        scaleBarPixels =
            lib.lookupFunction<OsScaleBarNative, OsScaleBarDart>('os_scale_bar_pixels'),
        recognizeVideo = lib.lookupFunction<OsRecognizeVideoNative, OsRecognizeVideoDart>(
            'os_recognize_video'),
        analyzeMedia =
            lib.lookupFunction<OsAnalyzeMediaNative, OsAnalyzeMediaDart>('os_analyze_media'),
        extractVideoFramePng = lib.lookupFunction<OsExtractFrameNative, OsExtractFrameDart>(
            'os_extract_video_frame_png'),
        runPipeline =
            lib.lookupFunction<OsRunPipelineNative, OsRunPipelineDart>('os_run_pipeline'),
        pipelineBeginJob = lib.lookupFunction<OsPipelineBeginJobNative, OsPipelineBeginJobDart>(
            'os_pipeline_begin_job'),
        pipelineCancelJob =
            lib.lookupFunction<OsPipelineCancelJobNative, OsPipelineCancelJobDart>(
                'os_pipeline_cancel_job'),
        previewFrameIsp = lib.lookupFunction<OsPreviewFrameIspNative, OsPreviewFrameIspDart>(
            'os_preview_frame_isp'),
        previewFrameIspEx =
            lib.lookupFunction<OsPreviewFrameIspExNative, OsPreviewFrameIspExDart>(
                'os_preview_frame_isp_ex'),
        prepareSequencePreview =
            lib.lookupFunction<OsPrepareSequencePreviewNative, OsPrepareSequencePreviewDart>(
                'os_prepare_sequence_preview'),
        liveSessionCreate =
            lib.lookupFunction<OsLiveSessionCreateNative, OsLiveSessionCreateDart>(
                'os_live_video_session_create'),
        liveSessionOpen = lib.lookupFunction<OsLiveSessionOpenNative, OsLiveSessionOpenDart>(
            'os_live_video_session_open'),
        liveSessionStep = lib.lookupFunction<OsLiveSessionStepNative, OsLiveSessionStepDart>(
            'os_live_video_session_step'),
        liveSessionStepV2 = _lookupStepV2(lib),
        liveSessionSnapPoint = _lookupSessionSnap(lib),
        liveSessionProvider =
            lib.lookupFunction<OsLiveSessionProviderNative, OsLiveSessionProviderDart>(
                'os_live_video_session_provider'),
        liveSessionClassName =
            lib.lookupFunction<OsLiveSessionClassNameNative, OsLiveSessionClassNameDart>(
                'os_live_video_session_class_name'),
        liveSessionDestroy =
            lib.lookupFunction<OsLiveSessionDestroyNative, OsLiveSessionDestroyDart>(
                'os_live_video_session_destroy'),
        exportSideBySide =
            lib.lookupFunction<OsExportSideBySideNative, OsExportSideBySideDart>(
                'os_export_side_by_side'),
        snapImageEdgePoint = _lookupImageSnap(lib),
        exportCalibratedTiff = _lookupExportTiff(lib);

  final OsStackExDart stackVideoEx;
  final OsEnhanceDart enhanceVideo;
  final OsTimelapseDart buildTimelapse;
  final OsScaleBarDart scaleBarPixels;
  final OsRecognizeVideoDart recognizeVideo;
  final OsAnalyzeMediaDart analyzeMedia;
  final OsExtractFrameDart extractVideoFramePng;
  final OsRunPipelineDart runPipeline;
  final OsPipelineBeginJobDart pipelineBeginJob;
  final OsPipelineCancelJobDart pipelineCancelJob;
  final OsPreviewFrameIspDart previewFrameIsp;
  final OsPreviewFrameIspExDart previewFrameIspEx;
  final OsPrepareSequencePreviewDart prepareSequencePreview;
  final OsLiveSessionCreateDart liveSessionCreate;
  final OsLiveSessionOpenDart liveSessionOpen;
  final OsLiveSessionStepDart liveSessionStep;
  final OsLiveSessionStepV2Dart? liveSessionStepV2;
  final OsLiveSessionSnapPointDart? liveSessionSnapPoint;
  final OsLiveSessionProviderDart liveSessionProvider;
  final OsLiveSessionClassNameDart liveSessionClassName;
  final OsLiveSessionDestroyDart liveSessionDestroy;
  final OsExportSideBySideDart exportSideBySide;
  final OsSnapImageEdgePointDart? snapImageEdgePoint;
  final OsExportCalibratedTiffDart? exportCalibratedTiff;
}
