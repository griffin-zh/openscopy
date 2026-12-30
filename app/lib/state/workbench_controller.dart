import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show Offset, Rect;
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../ffi/openscopy_engine.dart';
import '../l10n/app_strings.dart';
import '../models/calibration_profile.dart';
import '../models/media_tree_node.dart';
import '../models/metrology_models.dart';
import '../models/playbooks.dart';
import '../models/triage_models.dart';
import 'live_color_matrix.dart';
import 'live_mpv_isp_shader.dart';

enum WorkspaceTab { guided, proPipeline }

enum ViewportDisplayMode { videoPlayer, splitCompare }

enum VideoCompareLayout { sideBySide, splitWipe, singleEnhanced, singleOriginal }

enum ProPipelineNode { cropTrim, spatioTemporal, microIsp, aiMetrology }

// Probes candidate directories with actual subdirectory + file creation so Low-IL / restricted-Temp
// and DENY-Delete-Child environments always resolve a writable workspace without errno=5.
String resolveWritableWorkRoot({
  List<String>? candidates,
  Set<String> exclude = const {},
}) {
  final env = Platform.environment;
  final normExclude = exclude.map(p.normalize).toSet();
  final dirs = candidates ??
      <String>[
        if ((env['OPENSCOPY_WORK_ROOT'] ?? '').trim().isNotEmpty)
          env['OPENSCOPY_WORK_ROOT']!.trim(),
        if ((env['LOCALAPPDATA'] ?? '').isNotEmpty)
          p.join(env['LOCALAPPDATA']!, 'OpenScopyStudio'),
        if ((env['USERPROFILE'] ?? '').isNotEmpty)
          p.join(env['USERPROFILE']!, 'AppData', 'LocalLow', 'OpenScopyStudio'),
        p.join(Directory.systemTemp.path, 'openscopy_studio_workspace'),
        p.join(p.dirname(Platform.resolvedExecutable), 'workspace'),
        p.join(Directory.current.path, 'openscopy_workspace'),
      ];
  for (final dirPath in dirs) {
    if (dirPath.trim().isEmpty || normExclude.contains(p.normalize(dirPath))) {
      continue;
    }
    try {
      final dir = Directory(dirPath)..createSync(recursive: true);
      final subProbe = Directory(p.join(dir.path, '.probe_sub'))..createSync(recursive: true);
      final probe = File(p.join(subProbe.path, '.write_probe'));
      probe.writeAsStringSync('ok');
      // Best-effort cleanup: never reject a writable directory if ACL denies child deletion.
      try {
        probe.deleteSync();
        subProbe.deleteSync();
      } catch (_) {}
      return dir.path;
    } catch (_) {
      continue;
    }
  }
  return p.join(Directory.systemTemp.path, 'openscopy_studio_workspace');
}

class MediaClipEntry {
  MediaClipEntry({
    required this.inputPath,
    this.triage,
    this.pipelineOutput,
    this.instantPreview,
    this.sequencePreview,
    this.renderedIspParams,
    this.renderedEnableIsp = true,
  });

  final String inputPath;
  MediaTriageReport? triage;
  PipelineRunResult? pipelineOutput;
  FrameIspPreview? instantPreview;
  SequencePreviewBundle? sequencePreview;
  MicroIspParams? renderedIspParams;
  bool renderedEnableIsp;
  Rect? manualCropNorm;
  final List<MetrologyMeasurement> measurements = [];
  int nextMeasurementSeq = 1;

  String get fileName => p.basename(inputPath);
}

// Workstation state controller:
// - Recursive directory tree explorer + individual clip list;
// - Non-blocking (<1ms) media selection with generation-token background MediaAdvisor triage;
// - Default-on real-time temporally stabilized ML ROI stream via persistent background Isolate;
// - Guided & Pro Camera-Raw Micro-ISP pipeline orchestration.
class WorkbenchController extends ChangeNotifier {
  WorkbenchController({
    required this.engine,
    required String workRootDir,
    String? defaultModelDir,
    String? sampleDataDir,
    CalibrationStore? calibrationStore,
    AppLocale locale = AppLocale.zh,
  })  : _workRootDir = workRootDir,
        _modelDir = defaultModelDir ?? _autoFindDir(['models/v5_acc_1024', '../models/v5_acc_1024']),
        _sampleDataDir =
            sampleDataDir ?? _autoFindDir(['samples', '../samples', 'data', '../data', '../data/openscopy/data', '../../data/openscopy/data']),
        _demoSampleDir = sampleDataDir ?? _autoFindDir(['samples', '../samples']),
        _extraDataDir = sampleDataDir ?? _autoFindDir(['data', '../data', '../data/openscopy/data', '../../data/openscopy/data']),
        _calStore = calibrationStore ??
            CalibrationStore(p.join(workRootDir, 'calibration_profiles.json')) {
    _locale = locale;
    _profiles = _calStore.load();
    _activeProfile = _profiles.first;
  }

  final OpenScopyEngine engine;
  String _workRootDir;
  String get workRootDir => _workRootDir;
  AppLocale _locale = AppLocale.zh;
  final CalibrationStore _calStore;
  final String _sampleDataDir;
  final String _demoSampleDir;
  final String _extraDataDir;
  bool _exportingComparison = false;
  bool _exportingClip = false;

  String _modelDir;
  List<CalibrationProfile> _profiles = [CalibrationProfile.uncalibrated];
  CalibrationProfile _activeProfile = CalibrationProfile.uncalibrated;

  final List<MediaClipEntry> _clips = [];
  int _activeClipIndex = -1;

  // Recursive directory trees imported by the user.
  final List<MediaTreeNode> _folderTrees = [];
  final Set<String> _expandedFolders = {};

  bool showMediaBin = true;
  WorkspaceTab workspaceTab = WorkspaceTab.guided;
  ProPipelineNode activeProNode = ProPipelineNode.microIsp;
  int _proNodeScrollSeq = 0;
  ViewportDisplayMode displayMode = ViewportDisplayMode.videoPlayer;
  VideoCompareLayout videoCompareLayout = VideoCompareLayout.sideBySide;
  bool _userPickedCompareLayout = false;
  bool showStaticResultModal = false;

  // Real-time ML ROI overlay is enabled by default whenever a video plays.
  bool showAiOverlay = true;
  final ValueNotifier<LiveRecognitionSnapshot> liveRoiNotifier =
      ValueNotifier<LiveRecognitionSnapshot>(LiveRecognitionSnapshot.empty);

  LiveRecognizerSession? _liveSession;
  Future<LiveRecognizerSession>? _liveSessionCreating;
  String _liveOpenedPath = '';
  bool _liveStepInFlight = false;
  DateTime _lastLiveStepWall = DateTime.fromMillisecondsSinceEpoch(0);

  // Generation token incremented on every media switch so stale background tasks self-cancel.
  int _selectionToken = 0;
  bool _triageRunning = false;
  Future<void>? _triageInFlight;
  bool _sequencePreviewLoading = false;
  Future<void>? _sequencePreviewInFlight;
  Future<void>? _liveBindInFlight;

  bool rulerActive = false;
  Offset? rulerStartNorm;
  Offset? rulerEndNorm;
  MetrologyTool activeMetrologyTool = MetrologyTool.line;
  bool edgeSnapEnabled = true;
  bool showAiMorphCalipers = true;
  bool useHemocytometerChamber = false;
  double chamberDepthMm = 0.10;
  String? selectedMeasurementId;
  final List<Offset> draftPointsNorm = [];
  Offset? draftHoverNorm;
  final List<MetrologyMeasurement> _scratchMeasurements = [];
  int _scratchMeasurementSeq = 1;
  final ValueNotifier<EdgeSnapSample?> loupeSampleNotifier =
      ValueNotifier<EdgeSnapSample?>(null);

  // Non-blocking background pipeline render state scoped to the target clip path.
  String? _renderingClipPath;
  String _busyMessage = '';
  double _renderProgress = 0.0;
  String _renderStageLabel = '';
  int _renderStepIndex = 0;
  int _renderTotalSteps = 0;
  bool _renderCancelling = false;
  String _errorMessage = '';

  double trimStartSec = 0.0;
  double trimEndSec = 0.0;
  bool stage1AutoCrop = false;
  int stage2ReconMode = 0; // 0=none, 1=stabilize, 2=focus_stack, 3=timelapse
  int stackFusionMode = 0; // 0=PMax, 1=DMap
  int stackMaxFrames = 20;
  int timelapseSamplingMode = 1;
  int timelapseStabMode = 2;
  double timelapseTargetSec = 10.0;
  bool stage3aEnableIsp = true;
  int enhancePreset = 1;
  bool enhanceGlobal3a = true;
  MicroIspParams ispParams = MicroIspParams.fromPreset(1);
  bool stage3bEnableAi = false;
  int recognizeDevicePref = 0;
  int recognizeStride = 2;
  bool burnAnnotationsOnExport = false;

  double playbackPositionSec = 0.0;
  int _previewSeq = 0;
  bool _previewInFlight = false;
  bool _previewPending = false;
  bool _disposed = false;

  // Getters
  AppLocale get locale => _locale;
  bool get isZh => _locale == AppLocale.zh;
  bool get exportingComparison => _exportingComparison;
  bool get exportingClip => _exportingClip;
  Rect? get manualCropNorm => activeClip?.manualCropNorm;
  bool get hasManualCrop => manualCropNorm != null;
  String get modelDir => _modelDir;
  String get sampleDataDir => _sampleDataDir;
  List<CalibrationProfile> get profiles => List.unmodifiable(_profiles);
  CalibrationProfile get activeProfile => _activeProfile;
  List<MediaClipEntry> get clips => List.unmodifiable(_clips);
  List<MediaTreeNode> get folderTrees => List.unmodifiable(_folderTrees);
  int get activeClipIndex => _activeClipIndex;
  int get selectionToken => _selectionToken;
  bool get triageRunning => _triageRunning;
  bool get sequencePreviewLoading => _sequencePreviewLoading;
  bool get hasActiveSelection => activeClip != null;
  MediaClipEntry? get activeClip =>
      (_activeClipIndex >= 0 && _activeClipIndex < _clips.length) ? _clips[_activeClipIndex] : null;
  String? get currentInputPath => activeClip?.inputPath;
  MediaTriageReport? get triage => activeClip?.triage;
  PipelineRunResult? get lastOutput => activeClip?.pipelineOutput;
  FrameIspPreview? get instantPreview => activeClip?.instantPreview;
  SequencePreviewBundle? get activeSequencePreview => activeClip?.sequencePreview;
  bool get isActiveImageSequence {
    final raw = currentInputPath ?? '';
    if (raw.isEmpty) return false;
    if (triage != null) return triage!.mediaType == 'image_sequence';
    return Directory(raw).existsSync();
  }
  bool get busy => _renderingClipPath != null;
  String? get renderingClipPath => _renderingClipPath;
  String? get renderingClipName =>
      _renderingClipPath != null ? p.basename(_renderingClipPath!) : null;
  bool isClipRendering(String path) =>
      _renderingClipPath != null && p.equals(_renderingClipPath!, path);
  bool get isActiveClipRendering =>
      currentInputPath != null && isClipRendering(currentInputPath!);
  String get busyMessage => _busyMessage;
  double get renderProgress => _renderProgress;
  String get renderStageLabel => translateBackendStageLabel(_renderStageLabel, isZh);
  int get renderStepIndex => _renderStepIndex;
  int get renderTotalSteps => _renderTotalSteps;
  bool get renderCancelling => _renderCancelling;
  String get errorMessage => translateBackendError(_errorMessage, isZh);
  bool get isProMode => workspaceTab == WorkspaceTab.proPipeline;
  int get proNodeScrollSeq => _proNodeScrollSeq;
  int get recommendedReconMode => _reconNameToInt(triage?.pipelinePlan.reconMode ?? 'none');

  // Live GPU color filter fallback for single-video playback (used when mpv GLSL shader is inactive).
  List<double>? get liveRawVideoColorMatrix {
    if (!isProMode && !ispParams.useCustomParams) return null;
    return buildLiveVideoColorMatrix(
      enableIsp: stage3aEnableIsp,
      params: ispParams,
      diagnostics: triage?.diagnostics,
    );
  }

  // Full 6-stage mpv GPU GLSL shader for real-time Micro-ISP video playback.
  String? get liveRawMpvIspShader {
    if (!isProMode && !ispParams.useCustomParams) return null;
    return buildLiveMpvMicroIspShader(
      enableIsp: stage3aEnableIsp,
      params: ispParams,
      diagnostics: triage?.diagnostics,
    );
  }

  // Delta color filter fallback for already-rendered video when user adjusts sliders after rendering.
  List<double>? get liveEnhancedVideoDeltaMatrix {
    final clip = activeClip;
    if (!canDualCompareVideos || clip == null || clip.renderedIspParams == null) return null;
    return buildLiveVideoColorMatrix(
      enableIsp: stage3aEnableIsp,
      params: ispParams,
      diagnostics: triage?.diagnostics,
      renderedEnableIsp: clip.renderedEnableIsp,
      renderedParams: clip.renderedIspParams,
    );
  }

  // Delta mpv GPU GLSL shader for already-rendered video when user tweaks Micro-ISP after rendering.
  String? get liveEnhancedMpvIspDeltaShader {
    final clip = activeClip;
    if (!canDualCompareVideos || clip == null || clip.renderedIspParams == null) return null;
    return buildLiveMpvMicroIspShader(
      enableIsp: stage3aEnableIsp,
      params: ispParams,
      diagnostics: triage?.diagnostics,
      renderedEnableIsp: clip.renderedEnableIsp,
      renderedParams: clip.renderedIspParams,
    );
  }

  // Color matrix applied to the B (graded) player: delta after render, or full live grade before render.
  List<double>? get activeEnhPlayerColorMatrix {
    if (canDualCompareVideos) return liveEnhancedVideoDeltaMatrix;
    if (canLiveAbGradeVideo) return liveRawVideoColorMatrix;
    return null;
  }

  // GLSL shader applied to the B (graded) player: delta after render, or full live grade before render.
  String? get activeEnhPlayerMpvShader {
    if (canDualCompareVideos) return liveEnhancedMpvIspDeltaShader;
    if (canLiveAbGradeVideo) return liveRawMpvIspShader;
    return null;
  }

  // Standalone clips that do not belong to any imported recursive folder tree.
  List<int> get standaloneClipIndices {
    final res = <int>[];
    for (var i = 0; i < _clips.length; i++) {
      final cp = p.normalize(_clips[i].inputPath);
      final inTree = _folderTrees.any((t) {
        final tp = p.normalize(t.path);
        return p.equals(cp, tp) || p.isWithin(tp, cp);
      });
      if (!inTree) res.add(i);
    }
    return res;
  }

  MediaClipEntry? clipEntryForPath(String path) {
    final idx = _clips.indexWhere((c) => p.equals(c.inputPath, path));
    return idx >= 0 ? _clips[idx] : null;
  }

  bool isFolderExpanded(String dirPath) => _expandedFolders.contains(p.normalize(dirPath));

  void toggleFolderExpanded(String dirPath) {
    final norm = p.normalize(dirPath);
    if (!_expandedFolders.remove(norm)) {
      _expandedFolders.add(norm);
    }
    notifyListeners();
  }

  Future<void> importFolderTree(String dirPath, {bool autoSelectFirst = true}) async {
    final tree = MediaTreeNode.scanDirectory(dirPath);
    if (tree == null) {
      _errorMessage = isZh
          ? '所选文件夹下未发现支持的显微视频或图像：$dirPath'
          : 'No supported microscopy videos or images found in: $dirPath';
      notifyListeners();
      return;
    }

    _errorMessage = '';
    final normRoot = p.normalize(tree.path);
    final existingIdx = _folderTrees.indexWhere((t) => p.equals(t.path, normRoot));
    if (existingIdx >= 0) {
      _folderTrees[existingIdx] = tree;
    } else {
      _folderTrees.add(tree);
    }

    if (tree.kind == MediaNodeKind.folder) {
      _expandedFolders.add(normRoot);
      for (final ch in tree.children) {
        if (ch.kind == MediaNodeKind.folder) {
          _expandedFolders.add(p.normalize(ch.path));
        }
      }
    }
    notifyListeners();

    if (autoSelectFirst) {
      final leaves = tree.flattenSelectableNodes();
      if (leaves.isNotEmpty) {
        await loadMedia(leaves.first.path);
      }
    }
  }

  // Removes an imported folder tree from the workbench only; never deletes files on disk.
  bool removeFolderTree(String rootPath) {
    final normRoot = p.normalize(rootPath);
    final treeIdx = _folderTrees.indexWhere((t) => p.equals(t.path, normRoot));
    if (treeIdx < 0) return false;

    bool isInsideRoot(String target) {
      final norm = p.normalize(target);
      return p.equals(norm, normRoot) || p.isWithin(normRoot, norm);
    }

    if (_renderingClipPath != null && isInsideRoot(_renderingClipPath!)) {
      _errorMessage = isZh
          ? '该文件夹内有素材正在后台出片，请先取消渲染后再移除'
          : 'A clip in this folder is currently rendering; cancel it before removing.';
      notifyListeners();
      return false;
    }

    final prevActivePath = currentInputPath;
    final activeWasRemoved = prevActivePath != null && isInsideRoot(prevActivePath);

    _folderTrees.removeAt(treeIdx);
    _expandedFolders.removeWhere(isInsideRoot);
    _clips.removeWhere((c) => isInsideRoot(c.inputPath));
    _errorMessage = '';

    if (activeWasRemoved) {
      _reselectAfterRemoval();
    } else if (prevActivePath != null) {
      _activeClipIndex = _clips.indexWhere((c) => p.equals(c.inputPath, prevActivePath));
      notifyListeners();
    } else {
      notifyListeners();
    }
    return true;
  }

  // Removes a standalone clip from the workbench only; never deletes files on disk.
  bool removeClip(String inputPath) {
    final idx = _clips.indexWhere((c) => p.equals(c.inputPath, inputPath));
    if (idx < 0) return false;
    if (isClipRendering(inputPath)) {
      _errorMessage = isZh
          ? '该素材正在后台出片，请先取消渲染后再移除'
          : 'This clip is currently rendering; cancel it before removing.';
      notifyListeners();
      return false;
    }

    final prevActivePath = currentInputPath;
    final activeWasRemoved = prevActivePath != null && p.equals(prevActivePath, inputPath);
    _clips.removeAt(idx);
    _errorMessage = '';

    if (activeWasRemoved) {
      _reselectAfterRemoval();
    } else if (prevActivePath != null) {
      _activeClipIndex = _clips.indexWhere((c) => p.equals(c.inputPath, prevActivePath));
      notifyListeners();
    } else {
      notifyListeners();
    }
    return true;
  }

  void _reselectAfterRemoval() {
    if (_clips.isNotEmpty) {
      unawaited(loadMedia(_clips.first.inputPath));
      return;
    }
    for (final tree in _folderTrees) {
      final leaves = tree.flattenSelectableNodes();
      if (leaves.isNotEmpty) {
        unawaited(loadMedia(leaves.first.path));
        return;
      }
    }
    clearMedia();
  }

  void setManualCropNorm(Rect? crop) {
    final clip = activeClip;
    if (clip == null) return;
    if (crop == null) {
      if (clip.manualCropNorm == null) return;
      clip.manualCropNorm = null;
      notifyListeners();
      return;
    }
    final l = crop.left.clamp(0.0, 0.98);
    final t = crop.top.clamp(0.0, 0.98);
    final r = crop.right.clamp(l + 0.02, 1.0);
    final b = crop.bottom.clamp(t + 0.02, 1.0);
    final full = l <= 0.005 && t <= 0.005 && r >= 0.995 && b >= 0.995;
    clip.manualCropNorm = full ? null : Rect.fromLTRB(l, t, r, b);
    notifyListeners();
  }

  void clearManualCrop() => setManualCropNorm(null);

  void setTrimInAtCurrent() {
    final maxDur = triage?.durationSec ?? liveRoiNotifier.value.videoDurationSec;
    final end = (trimEndSec > playbackPositionSec + 0.05)
        ? trimEndSec
        : (maxDur > playbackPositionSec ? maxDur : playbackPositionSec);
    setTrimRange(playbackPositionSec, end);
  }

  void setTrimOutAtCurrent() {
    final start = trimStartSec < playbackPositionSec ? trimStartSec : 0.0;
    setTrimRange(start, playbackPositionSec);
  }

  void clearTrimRange() {
    final maxDur = triage?.durationSec ?? liveRoiNotifier.value.videoDurationSec;
    trimStartSec = 0.0;
    trimEndSec = maxDur > 0.0 ? maxDur : 0.0;
    notifyListeners();
  }

  bool get hasCustomTrimRange {
    final maxDur = triage?.durationSec ?? liveRoiNotifier.value.videoDurationSec;
    if (maxDur <= 0.1) return false;
    return trimStartSec > 0.05 || (trimEndSec > 0.05 && trimEndSec < maxDur - 0.05);
  }

  // Fast local clip export reusing the existing C++ pipeline without overwriting main preview state.
  Future<bool> exportQuickClip(
    String outputMp4Path, {
    bool applyIsp = true,
    bool drawScaleBar = false,
  }) async {
    final clip = activeClip;
    final srcPath = originalPlayableVideoPath.isNotEmpty
        ? originalPlayableVideoPath
        : (clip?.inputPath ?? '');
    if (clip == null || srcPath.isEmpty || _exportingClip || _renderingClipPath != null) {
      return false;
    }

    _exportingClip = true;
    _errorMessage = '';
    notifyListeners();
    final tmpDir = _ensureWorkSubdir([
      'quick_clips',
      'clip_${DateTime.now().millisecondsSinceEpoch}',
    ]);
    try {
      final maxDur = clip.triage?.durationSec ?? liveRoiNotifier.value.videoDurationSec;
      final useTrim = maxDur > 0.0 &&
          (trimStartSec > 0.05 || (trimEndSec > 0.0 && trimEndSec < maxDur - 0.05));
      final res = await engine.runPipeline(
        inputPath: srcPath,
        outputDir: tmpDir,
        fallbackFps: clip.triage?.fps ?? 30.0,
        options: PipelineRunOptions(
          trimStartSec: useTrim ? trimStartSec : 0.0,
          trimEndSec: useTrim ? trimEndSec : 0.0,
          autoCropEyepiece: false,
          manualCropNorm: clip.manualCropNorm,
          reconMode: 0,
          enableVisualIsp: applyIsp && stage3aEnableIsp,
          ispPreset: enhancePreset,
          enableGlobal3a: enhanceGlobal3a,
          ispParams: ispParams,
          enableAiRecognize: false,
          umPerPixel: drawScaleBar ? effectiveUmPerPixel : 0.0,
          objectiveLabel: drawScaleBar ? _activeProfile.objectiveLabel : '',
          illuminationLabel: drawScaleBar ? _activeProfile.illuminationLabel : '',
        ),
      );
      if (!res.ok || res.primaryOutputPath.isEmpty || !File(res.primaryOutputPath).existsSync()) {
        if (res.error.isNotEmpty) _errorMessage = res.error;
        return false;
      }
      final dst = File(outputMp4Path);
      dst.parent.createSync(recursive: true);
      await File(res.primaryOutputPath).copy(dst.path);
      return true;
    } catch (e) {
      _errorMessage = isZh ? '视频片段导出异常：$e' : 'Clip export error: $e';
      return false;
    } finally {
      _exportingClip = false;
      try {
        Directory(tmpDir).deleteSync(recursive: true);
      } catch (_) {}
      if (!_disposed) notifyListeners();
    }
  }

  bool get hasStaticResultOutput {
    final out = lastOutput;
    return out != null &&
        out.ok &&
        !out.isVideoOutput &&
        out.primaryOutputPath.isNotEmpty &&
        File(out.primaryOutputPath).existsSync();
  }

  bool get hasEnhancedVideoOutput {
    final out = lastOutput;
    return out != null &&
        out.ok &&
        out.isVideoOutput &&
        out.primaryOutputPath.isNotEmpty &&
        File(out.primaryOutputPath).existsSync();
  }

  // Checks path extension or cached sequence preview video so playback starts immediately.
  String get originalPlayableVideoPath {
    final raw = currentInputPath ?? '';
    if (raw.isEmpty) return '';
    final seqVid = activeClip?.sequencePreview?.videoPath ?? '';
    if (seqVid.isNotEmpty && File(seqVid).existsSync()) return seqVid;
    final isVid = triage != null ? (triage!.mediaType == 'video') : MediaTreeNode.isVideoPath(raw);
    if (isVid && File(raw).existsSync()) return raw;
    return '';
  }

  String get enhancedPlayableVideoPath {
    final out = lastOutput;
    if (hasEnhancedVideoOutput && out != null) return out.primaryOutputPath;
    return '';
  }

  bool get canDualCompareVideos =>
      originalPlayableVideoPath.isNotEmpty && enhancedPlayableVideoPath.isNotEmpty;

  // Live A/B video comparison while grading in Pro mode before a full render exists.
  bool get canLiveAbGradeVideo =>
      isProMode &&
      stage3aEnableIsp &&
      originalPlayableVideoPath.isNotEmpty &&
      !canDualCompareVideos;

  bool get hasVideoAbCompare => canDualCompareVideos || canLiveAbGradeVideo;

  // Uncropped source frame dimensions; cropping an eyepiece ROI must never alter sensor um/px.
  int get rawSensorWidth {
    final trW = triage?.width ?? 0;
    if (trW > 0) return trW;
    final seqW = activeClip?.sequencePreview?.width ?? 0;
    if (seqW > 0) return seqW;
    final liveW = liveRoiNotifier.value.videoWidth;
    if (liveW > 0) return liveW;
    return lastOutput?.outputWidth ?? 0;
  }

  int get rawSensorHeight {
    final trH = triage?.height ?? 0;
    if (trH > 0) return trH;
    final seqH = activeClip?.sequencePreview?.height ?? 0;
    if (seqH > 0) return seqH;
    final liveH = liveRoiNotifier.value.videoHeight;
    if (liveH > 0) return liveH;
    return lastOutput?.outputHeight ?? 0;
  }

  bool get isMeasuringCroppedOutput {
    final out = lastOutput;
    if (out == null || out.outputWidth <= 0 || out.outputHeight <= 0) return false;
    if (showStaticResultModal && hasStaticResultOutput) return true;
    if (displayMode == ViewportDisplayMode.videoPlayer) {
      return canDualCompareVideos && videoCompareLayout != VideoCompareLayout.singleOriginal;
    }
    return instantPreview == null;
  }

  int get activeImageWidth {
    if (isMeasuringCroppedOutput) return lastOutput!.outputWidth;
    final rw = rawSensorWidth;
    return rw > 0 ? rw : (lastOutput?.outputWidth ?? 0);
  }

  int get activeImageHeight {
    if (isMeasuringCroppedOutput) return lastOutput!.outputHeight;
    final rh = rawSensorHeight;
    return rh > 0 ? rh : (lastOutput?.outputHeight ?? 0);
  }

  double get effectiveUmPerPixel =>
      _activeProfile.effectiveUmPerPixel(rawSensorWidth > 0 ? rawSensorWidth : activeImageWidth);

  List<MetrologyMeasurement> get measurements =>
      List.unmodifiable(activeClip?.measurements ?? _scratchMeasurements);

  List<MetrologyMeasurement> get _mutableMeasurements =>
      activeClip?.measurements ?? _scratchMeasurements;

  MetrologyMeasurement? get selectedMeasurement {
    final id = selectedMeasurementId;
    if (id == null) return null;
    for (final m in _mutableMeasurements) {
      if (m.id == id) return m;
    }
    return null;
  }

  List<DetectionBox> get activeDetectionsForMetrology {
    final out = lastOutput;
    if (out != null && out.ok) {
      final fromOut = out.aiResults.boxesAtMs(
        playbackPositionSec * 1000.0,
        isStaticImage: !out.isVideoOutput,
      );
      if (fromOut.isNotEmpty) return fromOut;
    }
    return liveRoiNotifier.value.boxes;
  }

  PopulationMetrologySummary get activePopulationSummary =>
      PopulationMetrologySummary.compute(
        boxes: activeDetectionsForMetrology,
        canvasWidth: activeImageWidth > 0 ? activeImageWidth : 1280,
        canvasHeight: activeImageHeight > 0 ? activeImageHeight : 720,
        umPerPixel: effectiveUmPerPixel,
        zh: isZh,
        chamberDepthMm: useHemocytometerChamber ? chamberDepthMm : 0.0,
      );

  String get compareBeforePath {
    final inst = instantPreview;
    if (inst != null && File(inst.beforePngPath).existsSync()) return inst.beforePngPath;
    final out = lastOutput;
    if (out != null && File(out.beforePreviewPath).existsSync()) return out.beforePreviewPath;
    return triage?.previewRawPath ?? '';
  }

  String get compareAfterPath {
    final inst = instantPreview;
    if (inst != null && File(inst.afterPngPath).existsSync()) return inst.afterPngPath;
    final out = lastOutput;
    if (out != null && File(out.afterPreviewPath).existsSync()) return out.afterPreviewPath;
    return triage?.previewEnhancedPath ?? '';
  }

  double get rulerDistancePx {
    final a = rulerStartNorm;
    final b = rulerEndNorm;
    final w = activeImageWidth;
    final h = activeImageHeight;
    if (a == null || b == null || w <= 0 || h <= 0) return 0.0;
    final dx = (b.dx - a.dx) * w;
    final dy = (b.dy - a.dy) * h;
    return math.sqrt(dx * dx + dy * dy);
  }

  double get rulerDistanceUm {
    final ump = effectiveUmPerPixel;
    if (ump <= 0.0) return 0.0;
    return rulerDistancePx * ump;
  }

  bool get currentPlanProducesStaticImage {
    if (stage2ReconMode == 2) return true;
    final raw = currentInputPath ?? '';
    if (triage != null) return triage!.mediaType == 'image';
    return raw.isNotEmpty && MediaTreeNode.isImagePath(raw);
  }

  List<String> get activeOrderedStepLabels {
    final steps = <String>[];
    if (isZh) {
      if (hasManualCrop) {
        steps.add('手动视野裁切 (FOV)');
      } else if (stage1AutoCrop) {
        steps.add('裁去手机目镜黑圈');
      }
      switch (stage2ReconMode) {
        case 1:
          steps.add('活体画面相位防抖稳像');
        case 2:
          steps.add(stackFusionMode == 1 ? '扫焦合成全焦面静态大图 (深度引导融合)' : '扫焦合成全焦面静态大图 (多尺度极大值)');
        case 3:
          steps.add('去闪烁防漂移延时浓缩');
      }
      if (stage3aEnableIsp) {
        steps.add(ispParams.useCustomParams
            ? 'Micro-ISP 显微调色 (${ispPresetLabel(enhancePreset, zh: true)} + 自定义微调)'
            : '显微画质显影 (${ispPresetLabel(enhancePreset, zh: true)})');
      }
      if (stage3bEnableAi) {
        steps.add('原始色度 V5 物种识别与统计');
      }
      if (_activeProfile.isCalibrated) {
        steps.add('叠加真实微米比例尺 (${_activeProfile.displayName(true)})');
      }
      if (steps.isEmpty) steps.add('直通导出原始画面');
    } else {
      if (hasManualCrop) {
        steps.add('Manual FOV crop');
      } else if (stage1AutoCrop) {
        steps.add('Auto-crop eyepiece black border');
      }
      switch (stage2ReconMode) {
        case 1:
          steps.add('Phase-correlation video stabilization');
        case 2:
          steps.add(stackFusionMode == 1
              ? 'Z-sweep all-in-focus stack (Depth-Map Guided)'
              : 'Z-sweep all-in-focus stack (Multi-Scale PMax)');
        case 3:
          steps.add('Deflickered & drift-stabilized time-lapse');
      }
      if (stage3aEnableIsp) {
        steps.add(ispParams.useCustomParams
            ? 'Micro-ISP grading (${ispPresetLabel(enhancePreset, zh: false)} + custom)'
            : 'Micro-ISP grading (${ispPresetLabel(enhancePreset, zh: false)})');
      }
      if (stage3bEnableAi) {
        steps.add('Natural-color AI specimen tracking');
      }
      if (_activeProfile.isCalibrated) {
        steps.add('Overlay calibrated um scale bar (${_activeProfile.displayName(false)})');
      }
      if (steps.isEmpty) steps.add('Pass-through original export');
    }
    return steps;
  }

  static String ispPresetLabelZh(int preset) => ispPresetLabel(preset, zh: true);

  static String ispPresetLabel(int preset, {required bool zh}) {
    if (zh) {
      switch (preset) {
        case 2:
          return '伪相衬浮雕';
        case 3:
          return '暗场护黑降噪';
        case 4:
          return '莱因伯格暗场';
        case 5:
          return '荧光绿增强';
        default:
          return '明场平场与白平衡';
      }
    }
    switch (preset) {
      case 2:
        return 'Pseudo-Phase Relief';
      case 3:
        return 'Darkfield Denoise';
      case 4:
        return 'Virtual Rheinberg';
      case 5:
        return 'Virtual GFP';
      default:
        return 'Brightfield Flat-Field & AWB';
    }
  }

  String resolveSamplePath(String relPath) {
    if (relPath.isEmpty) return '';
    for (final base in [_demoSampleDir, _sampleDataDir, _extraDataDir]) {
      if (base.isEmpty) continue;
      final full = p.normalize(p.join(base, relPath));
      if (File(full).existsSync() || Directory(full).existsSync()) return full;
    }
    return '';
  }

  String resolvePlaybookSamplePath(MicroPlaybook pb) {
    if (pb.demoRelPath.isNotEmpty) {
      final demo = resolveSamplePath(pb.demoRelPath);
      if (demo.isNotEmpty) return demo;
    }
    return resolveSamplePath(pb.sampleRelPath);
  }

  void setLocale(AppLocale next) {
    if (_locale == next) return;
    _locale = next;
    saveAppLocalePreference(_workRootDir, _locale);
    notifyListeners();
  }

  void toggleLocale() {
    setLocale(_locale == AppLocale.zh ? AppLocale.en : AppLocale.zh);
  }

  Future<bool> exportSideBySideComparison(String outputPath) async {
    final out = lastOutput;
    final inPath = currentInputPath ?? '';
    if (out == null || !out.ok || inPath.isEmpty || _exportingComparison) return false;

    final String before = !out.isVideoOutput &&
            out.beforePreviewPath.isNotEmpty &&
            File(out.beforePreviewPath).existsSync()
        ? out.beforePreviewPath
        : (Directory(inPath).existsSync() && originalPlayableVideoPath.isNotEmpty
            ? originalPlayableVideoPath
            : inPath);
    final String after = out.primaryOutputPath;
    if (!File(after).existsSync()) return false;

    final rightLbl = !out.isVideoOutput && stage2ReconMode == 2
        ? 'OpenScopy Focus Stack'
        : 'OpenScopy Enhanced';

    _exportingComparison = true;
    notifyListeners();
    try {
      return await engine.exportSideBySide(
        beforePath: before,
        afterPath: after,
        outputPath: outputPath,
        leftLabel: !out.isVideoOutput && stage2ReconMode == 2 ? 'Best Single Frame' : 'Original',
        rightLabel: rightLbl,
      );
    } finally {
      _exportingComparison = false;
      if (!_disposed) notifyListeners();
    }
  }

  void toggleMediaBin() {
    showMediaBin = !showMediaBin;
    notifyListeners();
  }

  void setWorkspaceTab(WorkspaceTab tab) {
    workspaceTab = tab;
    if (tab == WorkspaceTab.proPipeline && !canDualCompareVideos && !_userPickedCompareLayout) {
      videoCompareLayout = VideoCompareLayout.splitWipe;
    }
    notifyListeners();
  }

  void setActiveProNode(ProPipelineNode node) {
    activeProNode = node;
    _proNodeScrollSeq++;
    notifyListeners();
  }

  void setDisplayMode(ViewportDisplayMode mode) {
    displayMode = mode;
    notifyListeners();
  }

  void setVideoCompareLayout(VideoCompareLayout layout) {
    videoCompareLayout = layout;
    _userPickedCompareLayout = true;
    displayMode = ViewportDisplayMode.videoPlayer;
    notifyListeners();
  }

  void openStaticResultModal() {
    if (hasStaticResultOutput) {
      showStaticResultModal = true;
      notifyListeners();
    }
  }

  void dismissStaticResultModal() {
    if (showStaticResultModal) {
      showStaticResultModal = false;
      notifyListeners();
    }
  }

  void toggleAiOverlay() {
    showAiOverlay = !showAiOverlay;
    notifyListeners();
    if (showAiOverlay) {
      unawaited(_pumpLiveRecognitionStep(force: true));
    }
  }

  void toggleRulerTool() {
    rulerActive = !rulerActive;
    draftPointsNorm.clear();
    draftHoverNorm = null;
    loupeSampleNotifier.value = null;
    if (rulerActive) {
      if (_mutableMeasurements.isEmpty) {
        const a = Offset(0.30, 0.50);
        const b = Offset(0.70, 0.50);
        final id = _allocateMeasurementId();
        _mutableMeasurements.add(MetrologyMeasurement(
          id: id,
          tool: MetrologyTool.line,
          pointsNorm: const [a, b],
          timestampSec: playbackPositionSec,
        ));
        selectedMeasurementId = id;
        rulerStartNorm = a;
        rulerEndNorm = b;
      } else {
        _syncLegacyRulerEndpointsFromSelection();
      }
    }
    notifyListeners();
  }

  void setMetrologyTool(MetrologyTool tool) {
    activeMetrologyTool = tool;
    draftPointsNorm.clear();
    draftHoverNorm = null;
    loupeSampleNotifier.value = null;
    if (!rulerActive) rulerActive = true;
    notifyListeners();
  }

  void toggleEdgeSnap() {
    edgeSnapEnabled = !edgeSnapEnabled;
    if (!edgeSnapEnabled) loupeSampleNotifier.value = null;
    notifyListeners();
  }

  void toggleAiMorphCalipers() {
    showAiMorphCalipers = !showAiMorphCalipers;
    notifyListeners();
  }

  void setUseHemocytometerChamber(bool enabled) {
    useHemocytometerChamber = enabled;
    notifyListeners();
  }

  String _allocateMeasurementId() {
    final clip = activeClip;
    if (clip != null) {
      return 'M${clip.nextMeasurementSeq++}';
    }
    return 'M${_scratchMeasurementSeq++}';
  }

  void _syncLegacyRulerEndpointsFromSelection() {
    final sel = selectedMeasurement;
    if (sel != null && sel.tool == MetrologyTool.line && sel.pointsNorm.length >= 2) {
      rulerStartNorm = sel.pointsNorm[0];
      rulerEndNorm = sel.pointsNorm[1];
      return;
    }
    for (var i = _mutableMeasurements.length - 1; i >= 0; i--) {
      final m = _mutableMeasurements[i];
      if (m.tool == MetrologyTool.line && m.pointsNorm.length >= 2) {
        rulerStartNorm = m.pointsNorm[0];
        rulerEndNorm = m.pointsNorm[1];
        return;
      }
    }
  }

  void selectMeasurement(String? id) {
    selectedMeasurementId = id;
    _syncLegacyRulerEndpointsFromSelection();
    notifyListeners();
  }

  MetrologyMeasurement addCompletedMeasurement(
    MetrologyTool tool,
    List<Offset> pointsNorm,
  ) {
    final clamped = [
      for (final pt in pointsNorm)
        Offset(pt.dx.clamp(0.0, 1.0), pt.dy.clamp(0.0, 1.0)),
    ];
    final id = _allocateMeasurementId();
    final item = MetrologyMeasurement(
      id: id,
      tool: tool,
      pointsNorm: clamped,
      timestampSec: playbackPositionSec,
    );
    _mutableMeasurements.add(item);
    selectedMeasurementId = id;
    draftPointsNorm.clear();
    draftHoverNorm = null;
    if (tool == MetrologyTool.line && clamped.length >= 2) {
      rulerStartNorm = clamped[0];
      rulerEndNorm = clamped[1];
    }
    notifyListeners();
    return item;
  }

  void addDraftPoint(Offset normPoint) {
    final pt = Offset(normPoint.dx.clamp(0.0, 1.0), normPoint.dy.clamp(0.0, 1.0));
    draftPointsNorm.add(pt);
    draftHoverNorm = pt;
    final needed = activeMetrologyTool.fixedPointCount;
    if (needed > 0 && draftPointsNorm.length >= needed) {
      addCompletedMeasurement(activeMetrologyTool, List<Offset>.from(draftPointsNorm));
      return;
    }
    notifyListeners();
  }

  void updateDraftHover(Offset? normPoint) {
    draftHoverNorm = normPoint == null
        ? null
        : Offset(normPoint.dx.clamp(0.0, 1.0), normPoint.dy.clamp(0.0, 1.0));
    notifyListeners();
  }

  void finishPolygonDraft() {
    if (activeMetrologyTool == MetrologyTool.polygonArea && draftPointsNorm.length >= 3) {
      addCompletedMeasurement(
        MetrologyTool.polygonArea,
        List<Offset>.from(draftPointsNorm),
      );
    } else {
      draftPointsNorm.clear();
      draftHoverNorm = null;
      notifyListeners();
    }
  }

  void cancelDraftMeasurement() {
    if (draftPointsNorm.isEmpty && draftHoverNorm == null) return;
    draftPointsNorm.clear();
    draftHoverNorm = null;
    loupeSampleNotifier.value = null;
    notifyListeners();
  }

  void updateMeasurementVertex(String id, int vertexIndex, Offset nextNorm) {
    final list = _mutableMeasurements;
    final idx = list.indexWhere((m) => m.id == id);
    if (idx < 0) return;
    final cur = list[idx];
    if (vertexIndex < 0 || vertexIndex >= cur.pointsNorm.length) return;
    final pts = List<Offset>.from(cur.pointsNorm);
    pts[vertexIndex] = Offset(nextNorm.dx.clamp(0.0, 1.0), nextNorm.dy.clamp(0.0, 1.0));
    list[idx] = cur.copyWith(pointsNorm: pts);
    selectedMeasurementId = id;
    _syncLegacyRulerEndpointsFromSelection();
    notifyListeners();
  }

  void deleteMeasurement(String id) {
    _mutableMeasurements.removeWhere((m) => m.id == id);
    if (selectedMeasurementId == id) {
      selectedMeasurementId =
          _mutableMeasurements.isNotEmpty ? _mutableMeasurements.last.id : null;
    }
    _syncLegacyRulerEndpointsFromSelection();
    notifyListeners();
  }

  void clearAllMeasurements() {
    _mutableMeasurements.clear();
    draftPointsNorm.clear();
    draftHoverNorm = null;
    selectedMeasurementId = null;
    rulerStartNorm = null;
    rulerEndNorm = null;
    loupeSampleNotifier.value = null;
    notifyListeners();
  }

  void setRulerPoints(Offset startNorm, Offset endNorm) {
    final a = Offset(startNorm.dx.clamp(0.0, 1.0), startNorm.dy.clamp(0.0, 1.0));
    final b = Offset(endNorm.dx.clamp(0.0, 1.0), endNorm.dy.clamp(0.0, 1.0));
    rulerStartNorm = a;
    rulerEndNorm = b;
    final sel = selectedMeasurement;
    if (sel != null && sel.tool == MetrologyTool.line) {
      final idx = _mutableMeasurements.indexWhere((m) => m.id == sel.id);
      if (idx >= 0) {
        _mutableMeasurements[idx] = sel.copyWith(pointsNorm: [a, b]);
      }
    } else {
      final id = _allocateMeasurementId();
      _mutableMeasurements.add(MetrologyMeasurement(
        id: id,
        tool: MetrologyTool.line,
        pointsNorm: [a, b],
        timestampSec: playbackPositionSec,
      ));
      selectedMeasurementId = id;
    }
    notifyListeners();
  }

  void clearRuler() {
    draftPointsNorm.clear();
    draftHoverNorm = null;
    loupeSampleNotifier.value = null;
    rulerStartNorm = null;
    rulerEndNorm = null;
    rulerActive = false;
    notifyListeners();
  }

  Future<EdgeSnapSample> snapAndSamplePoint(
    Offset rawNorm, {
    String? staticImagePath,
    int patchSide = 21,
  }) async {
    final clamped = Offset(rawNorm.dx.clamp(0.0, 1.0), rawNorm.dy.clamp(0.0, 1.0));
    final radius = edgeSnapEnabled ? 10 : 0;

    String imgCandidate = staticImagePath ?? '';
    if (imgCandidate.isEmpty) {
      if (showStaticResultModal && hasStaticResultOutput) {
        imgCandidate = lastOutput!.primaryOutputPath;
      } else if (displayMode == ViewportDisplayMode.splitCompare && compareAfterPath.isNotEmpty) {
        imgCandidate = compareAfterPath;
      }
    }

    EdgeSnapSample? sample;
    if (imgCandidate.isNotEmpty && File(imgCandidate).existsSync()) {
      sample = await engine.snapImagePoint(
        imagePath: imgCandidate,
        normPoint: clamped,
        radiusPx: radius,
        patchSide: patchSide,
      );
    } else if (_liveSession != null) {
      final croppedSpace = isMeasuringCroppedOutput && (lastOutput?.eyepieceCropped ?? false);
      sample = await _liveSession!.snapActiveFramePoint(
        clamped,
        radiusPx: radius,
        croppedSpace: croppedSpace,
        patchSide: patchSide,
      );
    }
    final resolved = sample ?? EdgeSnapSample(pointNorm: clamped);
    loupeSampleNotifier.value = resolved;
    return resolved;
  }

  void hideLoupe() {
    if (loupeSampleNotifier.value != null) {
      loupeSampleNotifier.value = null;
    }
  }

  Future<bool> exportCalibratedImageJTiff(
    String outputTiffPath, {
    String? sourceImagePath,
    bool burnScaleBar = false,
  }) async {
    String src = sourceImagePath ?? '';
    if (src.isEmpty) {
      if (hasStaticResultOutput) {
        src = lastOutput!.primaryOutputPath;
      } else if (compareAfterPath.isNotEmpty && File(compareAfterPath).existsSync()) {
        src = compareAfterPath;
      } else if (currentInputPath != null &&
          MediaTreeNode.isImagePath(currentInputPath!) &&
          File(currentInputPath!).existsSync()) {
        src = currentInputPath!;
      }
    }
    if (src.isEmpty || !File(src).existsSync()) return false;
    return engine.exportCalibratedTiff(
      inputImagePath: src,
      outputTiffPath: outputTiffPath,
      umPerPixel: effectiveUmPerPixel,
      objectiveLabel: _activeProfile.objectiveLabel,
      illuminationLabel: _activeProfile.illuminationLabel,
      burnScaleBar: burnScaleBar,
    );
  }

  Future<bool> exportMetrologyCsv(String outputCsvPath) async {
    try {
      final bytes = MetrologyCsvExporter.buildUtf8BomCsv(
        mediaName: activeClip?.fileName ?? 'OpenScopy',
        rawSensorWidth: rawSensorWidth > 0 ? rawSensorWidth : activeImageWidth,
        canvasWidth: activeImageWidth > 0 ? activeImageWidth : 1280,
        canvasHeight: activeImageHeight > 0 ? activeImageHeight : 720,
        calibrationName: _activeProfile.displayName(isZh),
        umPerPixel: effectiveUmPerPixel,
        chamberDepthMm: useHemocytometerChamber ? chamberDepthMm : 0.0,
        measurements: measurements,
        detections: activeDetectionsForMetrology,
        zh: isZh,
      );
      final f = File(outputCsvPath);
      f.parent.createSync(recursive: true);
      await f.writeAsBytes(bytes, flush: true);
      return true;
    } catch (_) {
      return false;
    }
  }

  // Driven at ~20Hz during playback: steps live ROI tracking without triggering widget tree rebuilds.
  void onPlaybackClockTick(double sec) {
    playbackPositionSec = sec < 0.0 ? 0.0 : sec;
    if (showAiOverlay) {
      unawaited(_pumpLiveRecognitionStep());
    }
  }

  void updatePlaybackPositionSec(double sec) {
    playbackPositionSec = sec < 0.0 ? 0.0 : sec;
    notifyListeners();
    if (showAiOverlay) {
      unawaited(_pumpLiveRecognitionStep(force: true));
    }
  }

  void setTrimRange(double startSec, double endSec) {
    final maxDur = triage?.durationSec ?? 0.0;
    trimStartSec = startSec.clamp(0.0, maxDur > 0 ? maxDur : startSec);
    trimEndSec = endSec.clamp(trimStartSec, maxDur > 0 ? maxDur : endSec);
    notifyListeners();
  }

  void setStage2ReconMode(int mode) {
    stage2ReconMode = mode;
    notifyListeners();
  }

  void setStackFusionMode(int mode) {
    stackFusionMode = mode;
    notifyListeners();
  }

  void setStackMaxFrames(int frames) {
    stackMaxFrames = frames;
    notifyListeners();
  }

  void setTimelapseTargetSec(double sec) {
    timelapseTargetSec = sec;
    notifyListeners();
  }

  void setStage3bEnableAi(bool enabled) {
    stage3bEnableAi = enabled;
    notifyListeners();
  }

  void setRecognizeDevicePref(int pref) {
    recognizeDevicePref = pref;
    notifyListeners();
    if (_liveSession != null) {
      unawaited(_liveSession!.configure(modelDir: _effectiveModelDir, devicePref: pref));
    }
  }

  void setBurnAnnotationsOnExport(bool burn) {
    burnAnnotationsOnExport = burn;
    notifyListeners();
  }

  void setModelDir(String dir) {
    _modelDir = dir;
    notifyListeners();
    if (_liveSession != null) {
      unawaited(_liveSession!.configure(
        modelDir: _effectiveModelDir,
        devicePref: recognizeDevicePref,
      ));
    }
  }

  String get _effectiveModelDir => Directory(_modelDir).existsSync() ? _modelDir : '';

  void clearMedia() {
    _selectionToken++;
    _triageRunning = false;
    _activeClipIndex = -1;
    showStaticResultModal = false;
    liveRoiNotifier.value = LiveRecognitionSnapshot.empty;
    _errorMessage = '';
    notifyListeners();
  }

  Future<void> selectClip(int index) async {
    if (index < 0 || index >= _clips.length) return;
    await loadMedia(_clips[index].inputPath);
  }

  Future<void> focusRenderingClip() async {
    final target = _renderingClipPath;
    if (target != null && target.isNotEmpty) {
      await loadMedia(target);
    }
  }

  void selectCalibration(CalibrationProfile profile) {
    _activeProfile = profile;
    notifyListeners();
    if (currentInputPath != null && !isActiveClipRendering) {
      unawaited(loadMedia(currentInputPath!, forceRetriage: true));
    }
  }

  void saveCalibrationProfile(CalibrationProfile profile) {
    final idx = _profiles.indexWhere((e) => e.id == profile.id);
    if (idx >= 0) {
      _profiles[idx] = profile;
    } else {
      _profiles.add(profile);
    }
    _calStore.save(_profiles);
    _activeProfile = profile;
    notifyListeners();
    if (currentInputPath != null && !isActiveClipRendering) {
      unawaited(loadMedia(currentInputPath!, forceRetriage: true));
    }
  }

  CalibrationProfile? saveCalibrationFromRuler({
    required double knownUm,
    required String name,
    String objectiveLabel = '',
    String illuminationLabel = '',
  }) {
    final px = rulerDistancePx;
    if (knownUm <= 0.0 || px <= 1e-3) return null;
    final profile = CalibrationProfile(
      id: 'cal_${DateTime.now().millisecondsSinceEpoch}',
      name: name.trim().isEmpty ? (isZh ? '画布拉线标定' : 'Ruler Calibration') : name.trim(),
      objectiveLabel: objectiveLabel.trim(),
      illuminationLabel: illuminationLabel.trim(),
      umPerPixel: knownUm / px,
      // Anchor refWidth to the uncropped raw sensor width so Stage 1 cropping never rescales um/px.
      refWidth: rawSensorWidth > 0
          ? rawSensorWidth
          : (activeImageWidth > 0 ? activeImageWidth : 1280),
    );
    saveCalibrationProfile(profile);
    return profile;
  }

  void deleteCalibrationProfile(String id) {
    if (id == CalibrationProfile.uncalibrated.id) return;
    _profiles.removeWhere((e) => e.id == id);
    if (_activeProfile.id == id) _activeProfile = CalibrationProfile.uncalibrated;
    _calStore.save(_profiles);
    notifyListeners();
  }

  // Non-blocking media load:
  // 1) Immediately activates the clip & mounts the video player (<1ms, _busy stays false!);
  // 2) Immediately binds the live stabilized ML ROI session in parallel;
  // 3) Runs MediaAdvisor guided triage asynchronously in background with generation-token cancellation.
  Future<void> loadMedia(String inputPath, {bool forceRetriage = false}) async {
    if (_disposed) return;

    // If a multi-folder root directory (not a single leaf image sequence) is dropped/passed, load as tree!
    if (Directory(inputPath).existsSync()) {
      final tree = MediaTreeNode.scanDirectory(inputPath);
      if (tree != null && tree.kind == MediaNodeKind.folder) {
        await importFolderTree(inputPath, autoSelectFirst: true);
        return;
      }
    }

    final myToken = ++_selectionToken;
    var idx = _clips.indexWhere((c) => p.equals(c.inputPath, inputPath));
    if (idx < 0) {
      _clips.add(MediaClipEntry(inputPath: inputPath));
      idx = _clips.length - 1;
    }

    _activeClipIndex = idx;
    final entry = _clips[idx];
    entry.instantPreview = null;
    showStaticResultModal = false;
    draftPointsNorm.clear();
    draftHoverNorm = null;
    loupeSampleNotifier.value = null;
    selectedMeasurementId =
        entry.measurements.isNotEmpty ? entry.measurements.last.id : null;
    _syncLegacyRulerEndpointsFromSelection();
    _errorMessage = '';
    playbackPositionSec = 0.0;
    liveRoiNotifier.value = LiveRecognitionSnapshot.empty;

    final isDir = Directory(inputPath).existsSync();
    final hasCachedSeqVid = entry.sequencePreview != null &&
        File(entry.sequencePreview!.videoPath).existsSync();
    final isVid = hasCachedSeqVid ||
        (entry.triage != null
            ? entry.triage!.mediaType == 'video'
            : (!isDir && MediaTreeNode.isVideoPath(inputPath)));
    displayMode = isVid ? ViewportDisplayMode.videoPlayer : ViewportDisplayMode.splitCompare;

    if (isDir && !hasCachedSeqVid) {
      unawaited(_prepareSequencePreviewForClip(myToken, entry));
    } else {
      _sequencePreviewLoading = false;
    }

    // Kick off default real-time stabilized ML ROI stream immediately without waiting for triage.
    unawaited(_bindLiveRecognizerToClip(myToken, inputPath));

    if (entry.triage != null && !forceRetriage) {
      _triageRunning = false;
      _applyPlanFromReport(entry.triage!);
      notifyListeners();
      return;
    }

    _triageRunning = true;
    notifyListeners();

    // Single-flight latest-wins coalescer: wait for any active triage isolate before spawning a new
    // one, so scrolling across 20+ clips spawns at most 2 isolates (first + final) instead of N.
    while (_triageInFlight != null) {
      try {
        await _triageInFlight;
      } catch (_) {}
      if (_disposed || myToken != _selectionToken) return;
    }

    final completer = Completer<void>();
    _triageInFlight = completer.future;
    try {
      final previewDir =
          _ensureWorkSubdir(['previews', '${DateTime.now().millisecondsSinceEpoch}_$myToken']);
      final rep = await engine.analyzeMedia(
        inputPath: inputPath,
        modelDir: _effectiveModelDir,
        previewDir: previewDir,
        umPerPixel: _activeProfile.isCalibrated ? _activeProfile.umPerPixel : 0.0,
        devicePref: recognizeDevicePref,
      );
      if (_disposed) return;
      if (rep.ok) {
        entry.triage = rep;
      }
      // Generation-token guard: ignore stale triage if user already switched to another clip.
      if (myToken != _selectionToken) return;

      if (!rep.ok) {
        _errorMessage =
            rep.error.isEmpty ? (isZh ? '素材体检失败' : 'Media triage failed') : rep.error;
      } else {
        _applyPlanFromReport(rep);
        displayMode = originalPlayableVideoPath.isNotEmpty
            ? ViewportDisplayMode.videoPlayer
            : ViewportDisplayMode.splitCompare;
      }
    } catch (e) {
      if (myToken == _selectionToken && !_disposed) {
        _errorMessage = isZh ? '后台引导分析异常：$e' : 'Background triage error: $e';
      }
    } finally {
      _triageInFlight = null;
      completer.complete();
      if (myToken == _selectionToken && !_disposed) {
        _triageRunning = false;
        notifyListeners();
      }
    }
  }

  Future<void> _prepareSequencePreviewForClip(int token, MediaClipEntry entry) async {
    if (_disposed) return;
    _sequencePreviewLoading = true;
    notifyListeners();

    while (_sequencePreviewInFlight != null) {
      try {
        await _sequencePreviewInFlight;
      } catch (_) {}
      if (_disposed || token != _selectionToken) return;
    }

    final completer = Completer<void>();
    _sequencePreviewInFlight = completer.future;
    try {
      final outDir = _ensureWorkSubdir([
        'seq_previews',
        '${DateTime.now().millisecondsSinceEpoch}_$token',
      ]);
      final bundle = await engine.prepareSequencePreview(
        seqDir: entry.inputPath,
        outDir: outDir,
      );
      if (_disposed) return;
      if (bundle != null && bundle.ok) {
        entry.sequencePreview = bundle;
        if (token == _selectionToken) {
          displayMode = ViewportDisplayMode.videoPlayer;
        }
      }
    } catch (_) {
      // Non-fatal: keep static keyframe fallback if sequence preview encoding fails.
    } finally {
      _sequencePreviewInFlight = null;
      completer.complete();
      if (token == _selectionToken && !_disposed) {
        _sequencePreviewLoading = false;
        notifyListeners();
      }
    }
  }

  Future<LiveRecognizerSession?> _ensureLiveSession() async {
    if (_disposed) return null;
    if (_liveSession != null) return _liveSession;
    _liveSessionCreating ??= engine.createLiveRecognizer(
      modelDir: _effectiveModelDir,
      devicePref: recognizeDevicePref,
    );
    try {
      _liveSession = await _liveSessionCreating;
      return _liveSession;
    } catch (_) {
      _liveSessionCreating = null;
      return null;
    }
  }

  Future<void> _bindLiveRecognizerToClip(int token, String mediaPath) async {
    if (!File(mediaPath).existsSync() && !Directory(mediaPath).existsSync()) return;
    while (_liveBindInFlight != null) {
      try {
        await _liveBindInFlight;
      } catch (_) {}
      if (_disposed || token != _selectionToken) return;
    }
    final completer = Completer<void>();
    _liveBindInFlight = completer.future;
    try {
      final sess = await _ensureLiveSession();
      if (sess == null || _disposed || token != _selectionToken) return;
      final opened = await sess.openMedia(mediaPath, autoCropEyepiece: true);
      if (!opened || _disposed || token != _selectionToken) return;
      _liveOpenedPath = mediaPath;
    } finally {
      _liveBindInFlight = null;
      completer.complete();
    }
    if (!_disposed && token == _selectionToken && showAiOverlay) {
      await _pumpLiveRecognitionStep(force: true);
    }
  }

  Future<void> _pumpLiveRecognitionStep({bool force = false}) async {
    if (_disposed || !showAiOverlay || _liveStepInFlight) return;
    final curPath = currentInputPath ?? '';
    if (curPath.isEmpty || _liveOpenedPath != curPath) return;

    final now = DateTime.now();
    if (!force && now.difference(_lastLiveStepWall).inMilliseconds < 42) return;

    final sess = _liveSession;
    if (sess == null) return;

    final myToken = _selectionToken;
    final queryMs = playbackPositionSec * 1000.0;
    _liveStepInFlight = true;
    _lastLiveStepWall = now;
    try {
      final snap = await sess.stepAtMs(queryMs, umPerPixel: effectiveUmPerPixel);
      if (!_disposed && myToken == _selectionToken && snap != null) {
        liveRoiNotifier.value = snap;
      }
    } catch (_) {
      // Non-fatal: keep playing video cleanly even if a single frame decode/infer fails.
    } finally {
      _liveStepInFlight = false;
    }
  }

  void resetToRecommendedPlan() {
    final rep = triage;
    if (rep == null) return;
    _applyPlanFromReport(rep);
    notifyListeners();
  }

  void resetCameraRawToPresetDefaults() {
    ispParams = MicroIspParams.fromPreset(enhancePreset, global3aLock: enhanceGlobal3a);
    notifyListeners();
    if (displayMode != ViewportDisplayMode.videoPlayer || originalPlayableVideoPath.isEmpty) {
      _scheduleThrottledPreview(switchToFrameCompare: true);
    }
  }

  void _applyPlanFromReport(MediaTriageReport rep) {
    final plan = rep.pipelinePlan;
    trimStartSec = 0.0;
    trimEndSec = rep.durationSec > 0.0 ? rep.durationSec : 0.0;

    if (plan.stepsZh.isNotEmpty || plan.reconMode != 'none' || plan.autoCropEyepiece) {
      stage1AutoCrop = plan.autoCropEyepiece;
      stage2ReconMode = _reconNameToInt(plan.reconMode);
      stackFusionMode = plan.stackFusionMode;
      stackMaxFrames = plan.stackMaxFrames > 0 ? plan.stackMaxFrames : 20;
      timelapseSamplingMode = plan.timelapseMode == 'stride' ? 0 : 1;
      timelapseStabMode = plan.timelapseStab == 'lock' ? 1 : 2;
      timelapseTargetSec = plan.timelapseTargetSec > 0 ? plan.timelapseTargetSec : 10.0;
      stage3aEnableIsp = plan.enableVisualIsp;
      enhancePreset = _ispPresetNameToInt(plan.ispPreset);
      stage3bEnableAi = plan.enableAiRecognize;
    } else {
      stage1AutoCrop = rep.diagnostics.eyepieceDetected;
      enhancePreset = _ispPresetNameToInt(rep.recommendedIspPreset);
      stage3aEnableIsp = true;
      stage2ReconMode = 0;
      for (final r in rep.recipes) {
        if (r.tier == ActionTier.recommended) {
          if (r.actionId == 'focus_stack') {
            stage2ReconMode = 2;
            stackFusionMode = r.fusionMode;
            break;
          } else if (r.actionId == 'timelapse') {
            stage2ReconMode = 3;
            timelapseSamplingMode = r.timelapseMode == 'stride' ? 0 : 1;
            timelapseStabMode = r.timelapseStab == 'lock' ? 1 : 2;
            break;
          } else if (r.actionId == 'quick_enhance' && r.stabilize) {
            stage2ReconMode = 1;
          }
        }
      }
      stage3bEnableAi = rep.diagnostics.mlExecuted && rep.diagnostics.detectedBioCount > 0;
    }
    ispParams = MicroIspParams.fromPreset(enhancePreset, global3aLock: enhanceGlobal3a);
  }

  Future<void> updateInstantIspConfig({
    bool? autoCrop,
    bool? enableIsp,
    int? preset,
    bool switchToFrameCompare = false,
  }) async {
    if (autoCrop != null) stage1AutoCrop = autoCrop;
    if (enableIsp != null) stage3aEnableIsp = enableIsp;
    if (preset != null) {
      enhancePreset = preset;
      ispParams = MicroIspParams.fromPreset(preset, global3aLock: enhanceGlobal3a);
    }
    if (switchToFrameCompare) {
      displayMode = ViewportDisplayMode.splitCompare;
    }
    notifyListeners();
    if (!switchToFrameCompare &&
        displayMode == ViewportDisplayMode.videoPlayer &&
        originalPlayableVideoPath.isNotEmpty) {
      return;
    }
    await _scheduleThrottledPreview(switchToFrameCompare: switchToFrameCompare);
  }

  Future<void> updateCameraRawParams(
    MicroIspParams next, {
    bool switchToFrameCompare = false,
  }) async {
    ispParams = next.copyWith(useCustomParams: true, preset: enhancePreset);
    enhanceGlobal3a = ispParams.global3aLock;
    if (switchToFrameCompare) {
      displayMode = ViewportDisplayMode.splitCompare;
    }
    notifyListeners();
    if (!switchToFrameCompare &&
        displayMode == ViewportDisplayMode.videoPlayer &&
        originalPlayableVideoPath.isNotEmpty) {
      return;
    }
    await _scheduleThrottledPreview(switchToFrameCompare: switchToFrameCompare);
  }

  Future<void> _scheduleThrottledPreview({bool switchToFrameCompare = false}) async {
    if (_previewInFlight) {
      _previewPending = true;
      return;
    }
    _previewInFlight = true;
    try {
      do {
        _previewPending = false;
        await refreshPausedFramePreview(switchToFrameCompare: switchToFrameCompare);
      } while (_previewPending);
    } finally {
      _previewInFlight = false;
    }
  }

  Future<void> refreshPausedFramePreview({
    double? normalizedPos,
    bool switchToFrameCompare = false,
  }) async {
    final clip = activeClip;
    if (clip == null) return;
    // Image sequences use preview playback duration rather than multi-hour physical capture span.
    final seqDur = clip.sequencePreview?.durationSec ?? 0.0;
    final durSec = seqDur > 0.05
        ? seqDur
        : (clip.triage?.durationSec ?? liveRoiNotifier.value.videoDurationSec);
    final norm = normalizedPos ??
        ((durSec > 0.1) ? (playbackPositionSec / durSec).clamp(0.0, 1.0) : 0.0);
    _previewSeq++;
    final dir = _ensureWorkSubdir(['instant_preview']);
    final bPath = p.join(dir, 'before_$_previewSeq.png');
    final aPath = p.join(dir, 'after_$_previewSeq.png');
    final prev = await engine.previewFrameIsp(
      inputPath: clip.inputPath,
      normalizedPos: norm,
      autoCropEyepiece: stage1AutoCrop,
      ispPreset: stage3aEnableIsp ? enhancePreset : 0,
      ispParams: ispParams,
      enableVisualIsp: stage3aEnableIsp,
      umPerPixel: effectiveUmPerPixel,
      outBeforePng: bPath,
      outAfterPng: aPath,
    );
    if (prev != null && !_disposed) {
      clip.instantPreview = prev;
      final isVid = originalPlayableVideoPath.isNotEmpty;
      if (switchToFrameCompare || !isVid) {
        displayMode = ViewportDisplayMode.splitCompare;
      }
      notifyListeners();
    }
  }

  Future<void> runOrderedPipeline() async {
    final clip = activeClip;
    if (clip == null || _renderingClipPath != null) return;
    if (stage3bEnableAi && _effectiveModelDir.isEmpty) {
      _errorMessage = isZh
          ? '已勾选 V5 物种识别，但未找到本地模型包目录（models/v5_acc_1024）'
          : 'AI recognition is enabled, but no local ONNX model package directory is configured.';
      notifyListeners();
      return;
    }

    final targetPath = p.normalize(clip.inputPath);
    final runEnableIsp = stage3aEnableIsp;
    final runIspParams = ispParams;
    _renderingClipPath = targetPath;
    _busyMessage = isZh
        ? '正在按序运行管线：${activeOrderedStepLabels.join(" → ")}'
        : 'Running pipeline: ${activeOrderedStepLabels.join(" -> ")}';
    _renderProgress = 0.0;
    _renderStepIndex = 0;
    _renderTotalSteps = activeOrderedStepLabels.length;
    _renderStageLabel = '正在启动管线...';
    _renderCancelling = false;
    _errorMessage = '';
    notifyListeners();

    try {
      final outDir = _ensureWorkSubdir([
        'outputs',
        'pipe_${DateTime.now().millisecondsSinceEpoch}',
      ]);

      final maxDur = clip.triage?.durationSec ?? liveRoiNotifier.value.videoDurationSec;
      final useTrim =
          maxDur > 0.0 && (trimStartSec > 0.05 || (trimEndSec > 0.0 && trimEndSec < maxDur - 0.05));
      final res = await engine.runPipeline(
        inputPath: clip.inputPath,
        outputDir: outDir,
        fallbackFps: clip.triage?.fps ?? 30.0,
        onProgress: (prog) {
          if (_disposed || _renderCancelling) return;
          _renderProgress = prog.progress01.clamp(0.0, 1.0);
          _renderStepIndex = prog.stepIndex;
          _renderTotalSteps = prog.totalSteps;
          if (prog.stageLabel.isNotEmpty) _renderStageLabel = prog.stageLabel;
          notifyListeners();
        },
        options: PipelineRunOptions(
          trimStartSec: useTrim ? trimStartSec : 0.0,
          trimEndSec: useTrim ? trimEndSec : 0.0,
          autoCropEyepiece: stage1AutoCrop,
          manualCropNorm: clip.manualCropNorm,
          reconMode: stage2ReconMode,
          stackMaxFrames: stackMaxFrames,
          stackFusionMode: stackFusionMode,
          timelapseSampling: timelapseSamplingMode,
          timelapseStabMode: timelapseStabMode,
          timelapseTargetSec: timelapseTargetSec,
          enableVisualIsp: runEnableIsp,
          ispPreset: enhancePreset,
          enableGlobal3a: enhanceGlobal3a,
          ispParams: runIspParams,
          enableAiRecognize: stage3bEnableAi,
          recognizeStride: recognizeStride,
          devicePref: recognizeDevicePref,
          burnAnnotations: burnAnnotationsOnExport,
          umPerPixel: effectiveUmPerPixel,
          modelDir: stage3bEnableAi ? _effectiveModelDir : '',
          objectiveLabel: _activeProfile.objectiveLabel,
          illuminationLabel: _activeProfile.illuminationLabel,
        ),
      );
      if (_disposed) return;
      final stillViewingTarget =
          currentInputPath != null && p.equals(currentInputPath!, targetPath);
      if (res.cancelled) {
        _errorMessage = '';
      } else if (!res.ok) {
        _errorMessage =
            res.error.isEmpty ? (isZh ? '管线运行失败' : 'Pipeline execution failed') : res.error;
      } else {
        clip.pipelineOutput = res;
        clip.instantPreview = null;
        if (res.isVideoOutput) {
          clip.renderedEnableIsp = runEnableIsp;
          clip.renderedIspParams = runIspParams;
          if (stillViewingTarget) {
            showStaticResultModal = false;
            displayMode = ViewportDisplayMode.videoPlayer;
            videoCompareLayout = VideoCompareLayout.sideBySide;
          }
        } else if (stillViewingTarget) {
          showStaticResultModal = true;
          if (originalPlayableVideoPath.isEmpty) {
            displayMode = ViewportDisplayMode.splitCompare;
          }
        }
      }
    } catch (e) {
      if (!_disposed && !_renderCancelling) {
        _errorMessage = isZh ? '管线执行异常：$e' : 'Pipeline execution error: $e';
      }
    } finally {
      _renderingClipPath = null;
      _busyMessage = '';
      _renderProgress = 0.0;
      _renderStageLabel = '';
      _renderStepIndex = 0;
      _renderTotalSteps = 0;
      _renderCancelling = false;
      if (!_disposed) notifyListeners();
    }
  }

  void cancelRunningPipeline() {
    if (_renderingClipPath == null || _renderCancelling) return;
    _renderCancelling = true;
    _renderStageLabel = '正在强制取消并清理临时文件...';
    engine.cancelActivePipeline();
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    final sess = _liveSession;
    _liveSession = null;
    if (sess != null) {
      unawaited(sess.dispose());
    }
    liveRoiNotifier.dispose();
    loupeSampleNotifier.dispose();
    super.dispose();
  }

  // Ensures a writable output subdirectory; hot-switches _workRootDir if initial path hits errno=5.
  String _ensureWorkSubdir(List<String> relSegments) {
    final primary = p.joinAll([_workRootDir, ...relSegments]);
    try {
      Directory(primary).createSync(recursive: true);
      return primary;
    } on FileSystemException {
      _workRootDir = resolveWritableWorkRoot(exclude: {_workRootDir});
      final fallback = p.joinAll([_workRootDir, ...relSegments]);
      Directory(fallback).createSync(recursive: true);
      return fallback;
    }
  }

  static int _reconNameToInt(String mode) {
    switch (mode) {
      case 'stabilize':
        return 1;
      case 'focus_stack':
        return 2;
      case 'timelapse':
        return 3;
      default:
        return 0;
    }
  }

  static int _ispPresetNameToInt(String name) {
    switch (name) {
      case 'pseudo_phase':
        return 2;
      case 'darkfield':
        return 3;
      case 'rheinberg':
        return 4;
      case 'gfp':
        return 5;
      default:
        return 1;
    }
  }

  static String _autoFindDir(List<String> rels) {
    final seeds = <String>[Directory.current.path, p.dirname(Platform.resolvedExecutable)];
    for (final seed in seeds) {
      var dir = p.normalize(seed);
      for (var depth = 0; depth < 8; depth++) {
        for (final rel in rels) {
          final full = p.normalize(p.join(dir, rel));
          if (Directory(full).existsSync()) return full;
        }
        final parent = p.dirname(dir);
        if (parent == dir) break;
        dir = parent;
      }
    }
    return '';
  }
}
