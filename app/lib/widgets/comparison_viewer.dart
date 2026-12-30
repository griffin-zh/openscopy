import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart'
    show HardwareKeyboard, KeyDownEvent, KeyEvent, KeyRepeatEvent, LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path/path.dart' as p;

import '../ffi/openscopy_engine.dart';
import '../models/triage_models.dart';
import '../state/live_color_matrix.dart';
import '../state/workbench_controller.dart';
import '../theme/ui_tokens.dart';
import 'fov_crop_dialog.dart';
import 'metrology_overlay.dart';

export 'metrology_overlay.dart'
    show
        AiBoxesOverlayPainter,
        MetrologyCanvasLayer,
        MetrologyLoupeLayer,
        MetrologyOverlayWidget,
        MetrologyToolbarDock,
        promptAndExportImageJTiff,
        promptAndExportMetrologyCsv;

// Central workstation media stage:
// - Single video playback before rendering;
// - Dual-video synchronized comparison (Side-by-Side or Live Split-Wipe) with a single Shared Seek Bar
//   once an enhanced video output is produced;
// - Live <50ms single-frame A/B split-wipe preview when tuning Camera-Raw Micro-ISP sliders.
class ComparisonViewer extends StatefulWidget {
  const ComparisonViewer({
    super.key,
    required this.controller,
    required this.onCalibrateFromRuler,
    this.enableEmbeddedVideoPlayer = true,
  });

  final WorkbenchController controller;
  final ValueChanged<double> onCalibrateFromRuler;
  final bool enableEmbeddedVideoPlayer;

  @override
  State<ComparisonViewer> createState() => _ComparisonViewerState();
}

class _ComparisonViewerState extends State<ComparisonViewer> {
  double _split = 0.5;
  double _speed = 1.0;
  bool _loop = true;

  final TransformationController _zoomCtrl = TransformationController();
  double _zoomScale = 1.0;

  Player? _rawPlayer;
  VideoController? _rawVideoCtrl;
  Player? _enhPlayer;
  VideoController? _enhVideoCtrl;

  String _loadedRawPath = '';
  String _loadedEnhPath = '';
  String _openedRawPath = '';
  String _openedEnhPath = '';
  String _playerError = '';
  String _exportNotice = '';
  bool _reopenInFlight = false;
  bool _reopenPending = false;
  bool _disposed = false;

  Timer? _shaderDebounce;
  bool _shaderSyncInFlight = false;
  bool _shaderSyncPending = false;
  String? _lastRawShaderSrc;
  String? _lastEnhShaderSrc;
  bool _rawShaderApplied = false;
  bool _enhShaderApplied = false;
  MicroIspParams? _committedRawIspParams;
  bool _committedRawEnableIsp = false;
  MicroIspParams? _committedEnhIspParams;
  bool _committedEnhEnableIsp = false;
  int _shaderSeq = 0;
  String? _activeRawShaderPath;
  String? _activeEnhShaderPath;

  bool _playing = false;
  Duration _rawPos = Duration.zero;
  Duration _rawDur = Duration.zero;
  Duration _enhPos = Duration.zero;
  Duration _enhDur = Duration.zero;
  DateTime _lastSyncCheck = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastPosSyncWall = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _liveAiTicker;

  final List<StreamSubscription<dynamic>> _subs = [];

  @override
  void initState() {
    super.initState();
    if (widget.enableEmbeddedVideoPlayer) {
      final rawPl = Player(
        configuration: const PlayerConfiguration(logLevel: MPVLogLevel.warn),
      );
      final enhPl = Player(
        configuration: const PlayerConfiguration(logLevel: MPVLogLevel.warn),
      );
      _rawPlayer = rawPl;
      _enhPlayer = enhPl;
      _rawVideoCtrl = VideoController(rawPl);
      _enhVideoCtrl = VideoController(enhPl);

      _subs.addAll([
        rawPl.stream.log.listen((log) => _onMpvLog(log, isEnh: false)),
        enhPl.stream.log.listen((log) => _onMpvLog(log, isEnh: true)),
        rawPl.stream.position.listen((d) {
          _rawPos = d;
          if (!_useEnhAsMaster && mounted) {
            _lastPosSyncWall = DateTime.now();
            setState(() {});
            widget.controller.onPlaybackClockTick(d.inMilliseconds * 0.001);
            if (_isDualActive) _guardDualSync();
          }
        }),
        rawPl.stream.duration.listen((d) {
          if (mounted) setState(() => _rawDur = d);
        }),
        rawPl.stream.playing.listen((p) {
          if (!_useEnhAsMaster && mounted) {
            _lastPosSyncWall = DateTime.now();
            setState(() => _playing = p);
          }
        }),
        rawPl.stream.error.listen(_onMpvError),
        enhPl.stream.position.listen((d) {
          _enhPos = d;
          if (_useEnhAsMaster && mounted) {
            _lastPosSyncWall = DateTime.now();
            setState(() {});
            widget.controller.onPlaybackClockTick(d.inMilliseconds * 0.001);
            _guardDualSync();
          }
        }),
        enhPl.stream.duration.listen((d) {
          if (mounted) setState(() => _enhDur = d);
        }),
        enhPl.stream.playing.listen((p) {
          if (_useEnhAsMaster && mounted) {
            _lastPosSyncWall = DateTime.now();
            setState(() => _playing = p);
          }
        }),
        enhPl.stream.error.listen(_onMpvError),
      ]);

      // media_kit emits position updates only every ~200ms; interpolate at 20Hz so temporal tracking sees consecutive frames.
      _liveAiTicker = Timer.periodic(const Duration(milliseconds: 50), (_) {
        if (_disposed || !mounted || !_playing) return;
        final c = widget.controller;
        if (!c.showAiOverlay || c.busy) return;
        final baseMs = (_useEnhAsMaster ? _enhPos : _rawPos).inMilliseconds;
        final elapsedMs = _lastPosSyncWall.millisecondsSinceEpoch > 0
            ? DateTime.now().difference(_lastPosSyncWall).inMilliseconds.clamp(0, 260)
            : 0;
        final maxMs = _masterDurationMs;
        var estMs = baseMs + (elapsedMs * _speed).round();
        if (maxMs > 0 && estMs > maxMs) estMs = maxMs;
        if (estMs < 0) estMs = 0;
        c.onPlaybackClockTick(estMs * 0.001);
      });
    }
    _zoomCtrl.addListener(_onZoomChanged);
    HardwareKeyboard.instance.addHandler(_handleKeyEvent);
    widget.controller.addListener(_syncMediaSources);
    _syncMediaSources();
  }

  void _onZoomChanged() {
    final s = _zoomCtrl.value.getMaxScaleOnAxis();
    if ((s - _zoomScale).abs() > 0.01 && mounted) {
      setState(() => _zoomScale = s);
    }
  }

  void _setZoomScale(double nextScale) {
    final clamped = nextScale.clamp(1.0, 8.0);
    if (clamped <= 1.01) {
      _zoomCtrl.value = Matrix4.identity();
      if (_zoomScale != 1.0 && mounted) setState(() => _zoomScale = 1.0);
      return;
    }
    _zoomCtrl.value = Matrix4.diagonal3Values(clamped, clamped, 1.0);
    if (mounted) setState(() => _zoomScale = clamped);
  }

  void _resetZoom() => _setZoomScale(1.0);

  void _toggleDoubleTapZoom() {
    _setZoomScale(_zoomScale > 1.2 ? 1.0 : 2.5);
  }

  bool _handleKeyEvent(KeyEvent event) {
    if (_disposed || !mounted) return false;
    final isDown = event is KeyDownEvent;
    final isRepeat = event is KeyRepeatEvent;
    if (!isDown && !isRepeat) return false;

    final hw = HardwareKeyboard.instance;
    if (hw.isControlPressed || hw.isAltPressed || hw.isMetaPressed) return false;

    // Never hijack typing inside TextFields or when a modal dialog covers the stage.
    final focusWidget = FocusManager.instance.primaryFocus?.context?.widget;
    if (focusWidget is EditableText) return false;
    if (widget.controller.showStaticResultModal) return false;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return false;

    final c = widget.controller;
    final canPlayVideo =
        c.originalPlayableVideoPath.isNotEmpty || c.hasEnhancedVideoOutput;
    final key = event.logicalKey;

    if (key == LogicalKeyboardKey.digit0 && isDown) {
      _resetZoom();
      return true;
    }
    if (!canPlayVideo) return false;

    if (key == LogicalKeyboardKey.space && isDown) {
      unawaited(_togglePlayPause());
      return true;
    }
    if (key == LogicalKeyboardKey.keyF || key == LogicalKeyboardKey.arrowRight) {
      unawaited(_stepFrame(1));
      return true;
    }
    if (key == LogicalKeyboardKey.keyB || key == LogicalKeyboardKey.arrowLeft) {
      unawaited(_stepFrame(-1));
      return true;
    }
    if (key == LogicalKeyboardKey.keyI && isDown) {
      c.setTrimInAtCurrent();
      return true;
    }
    if (key == LogicalKeyboardKey.keyO && isDown) {
      c.setTrimOutAtCurrent();
      return true;
    }
    return false;
  }

  void _onMpvError(String err) {
    stderr.writeln('media_kit stream error: $err');
    if (mounted && err.trim().isNotEmpty) {
      setState(() => _playerError = err.trim());
    }
  }

  void _onMpvLog(PlayerLog log, {required bool isEnh}) {
    final lvl = log.level.toLowerCase();
    if (lvl != 'error' && lvl != 'fatal') return;
    final txt = log.text.toLowerCase();
    final isShaderErr = txt.contains('shader') ||
        txt.contains('glsl') ||
        txt.contains('compile') ||
        txt.contains('hook');
    if (!isShaderErr) return;
    stderr.writeln('media_kit GLSL error (${isEnh ? "enh" : "raw"}): [${log.prefix}] ${log.text}');
    if (!mounted) return;
    // Automatically fall back to Skia ColorFiltered if libmpv/ANGLE rejects a user shader.
    if (isEnh && _enhShaderApplied) {
      setState(() => _enhShaderApplied = false);
    } else if (!isEnh && _rawShaderApplied) {
      setState(() => _rawShaderApplied = false);
    }
  }

  bool get _isDualActive => widget.controller.hasVideoAbCompare;
  bool get _useEnhAsMaster => widget.controller.canDualCompareVideos;

  void _guardDualSync() {
    if (!_isDualActive || !_playing) return;
    final sameSource = !_useEnhAsMaster;
    final now = DateTime.now();
    if (now.difference(_lastSyncCheck).inMilliseconds < (sameSource ? 200 : 280)) return;
    _lastSyncCheck = now;

    if (sameSource) {
      // Live A/B grading: _rawPlayer (original video) is master; _enhPlayer follows _rawPos.
      final mDur = _rawDur.inMilliseconds;
      final sDur = _enhDur.inMilliseconds;
      if (mDur <= 100 || sDur <= 100) return;
      final targetMs = _rawPos.inMilliseconds.clamp(0, sDur);
      if ((_enhPos.inMilliseconds - targetMs).abs() > 45) {
        _enhPlayer?.seek(Duration(milliseconds: targetMs));
      }
      return;
    }

    final mDur = _enhDur.inMilliseconds;
    final sDur = _rawDur.inMilliseconds;
    if (mDur <= 100 || sDur <= 100) return;

    final sameSpan = (mDur - sDur).abs() <= 400;
    final targetSlaveMs = sameSpan
        ? _enhPos.inMilliseconds.clamp(0, sDur)
        : ((_enhPos.inMilliseconds / mDur).clamp(0.0, 1.0) * sDur).round();
    final driftMs = (_rawPos.inMilliseconds - targetSlaveMs).abs();
    final toleranceMs = sameSpan ? 55 : 180;
    if (driftMs > toleranceMs) {
      _rawPlayer?.seek(Duration(milliseconds: targetSlaveMs));
    }
  }

  void _syncMediaSources() {
    if (_disposed || _rawPlayer == null || _enhPlayer == null) return;

    final c = widget.controller;
    final rawTarget = c.originalPlayableVideoPath;
    final enhTarget = c.canDualCompareVideos
        ? c.enhancedPlayableVideoPath
        : (c.canLiveAbGradeVideo ? rawTarget : '');
    _scheduleLiveShaderSync();
    if (rawTarget == _loadedRawPath && enhTarget == _loadedEnhPath) return;

    if (_playerError.isNotEmpty && mounted) {
      setState(() => _playerError = '');
    }
    if (_exportNotice.isNotEmpty && mounted) {
      setState(() => _exportNotice = '');
    }
    if (rawTarget != _loadedRawPath) {
      _resetZoom();
    }

    _loadedRawPath = rawTarget;
    _loadedEnhPath = enhTarget;
    _reopenPending = true;
    if (!_reopenInFlight) {
      unawaited(_drainReopenQueue());
    }
  }

  Future<void> _drainReopenQueue() async {
    _reopenInFlight = true;
    try {
      while (_reopenPending && !_disposed) {
        _reopenPending = false;
        final rawPl = _rawPlayer;
        final enhPl = _enhPlayer;
        if (rawPl == null || enhPl == null) break;
        final rawTarget = _loadedRawPath;
        final enhTarget = _loadedEnhPath;
        final dual = rawTarget.isNotEmpty && enhTarget.isNotEmpty;
        await _reopenPlayers(rawPl, enhPl, rawTarget, enhTarget, dual);
      }
    } finally {
      _reopenInFlight = false;
      if (_disposed) {
        _disposePlayersNow();
      }
    }
  }

  Future<void> _reopenPlayers(
    Player rawPl,
    Player enhPl,
    String rawTarget,
    String enhTarget,
    bool dual,
  ) async {
    try {
      final mode = _loop ? PlaylistMode.single : PlaylistMode.none;
      final keepRawOpen = rawTarget.isNotEmpty && _openedRawPath == rawTarget;

      if (dual) {
        final enhIsMaster = widget.controller.canDualCompareVideos;
        final resumePos = keepRawOpen ? _rawPos : Duration.zero;
        final wasPlaying = !keepRawOpen || _playing;
        await rawPl.setVolume(enhIsMaster ? 0.0 : 100.0);
        await enhPl.setVolume(enhIsMaster ? 100.0 : 0.0);
        if (_disposed || _reopenPending) return;

        if (keepRawOpen) {
          await rawPl.pause();
        } else {
          await rawPl.open(Media(rawTarget), play: false);
          _openedRawPath = rawTarget;
        }
        if (_disposed || _reopenPending) return;

        if (_openedEnhPath != enhTarget) {
          await enhPl.open(Media(enhTarget), play: false);
          _openedEnhPath = enhTarget;
        } else {
          await enhPl.pause();
        }
        if (_disposed || _reopenPending) return;

        await Future.wait([
          rawPl.setPlaylistMode(mode),
          enhPl.setPlaylistMode(mode),
          rawPl.setRate(_speed),
          enhPl.setRate(_speed),
        ]);
        if (resumePos > Duration.zero) {
          await Future.wait([
            rawPl.seek(resumePos),
            enhPl.seek(resumePos),
          ]);
        }
        if (_disposed || _reopenPending) return;
        if (wasPlaying) {
          await Future.wait([rawPl.play(), enhPl.play()]);
        }
      } else if (rawTarget.isNotEmpty) {
        final resumePos = keepRawOpen && _openedEnhPath.isNotEmpty ? _enhPos : Duration.zero;
        final wasPlaying = !keepRawOpen || _playing;
        await enhPl.stop();
        _openedEnhPath = '';
        if (_disposed || _reopenPending) return;
        await rawPl.setVolume(100.0);
        if (!keepRawOpen) {
          await rawPl.open(Media(rawTarget), play: true);
          _openedRawPath = rawTarget;
        } else {
          if (resumePos > Duration.zero) {
            await rawPl.seek(resumePos);
          }
          if (wasPlaying) {
            await rawPl.play();
          }
        }
        if (_disposed || _reopenPending) return;
        await rawPl.setPlaylistMode(mode);
        await rawPl.setRate(_speed);
      } else {
        await Future.wait([rawPl.stop(), enhPl.stop()]);
        _openedRawPath = '';
        _openedEnhPath = '';
      }
      if (!_disposed && !_reopenPending) {
        _lastRawShaderSrc = null;
        _lastEnhShaderSrc = null;
        _committedRawIspParams = null;
        _committedEnhIspParams = null;
        _scheduleLiveShaderSync(immediate: true);
      }
    } catch (e) {
      stderr.writeln('media_kit reopen failed: $e');
      if (!_disposed && mounted) setState(() => _playerError = '$e');
    }
  }

  void _disposePlayersNow() {
    final rawPl = _rawPlayer;
    final enhPl = _enhPlayer;
    _rawPlayer = null;
    _enhPlayer = null;
    _rawVideoCtrl = null;
    _enhVideoCtrl = null;
    rawPl?.dispose();
    enhPl?.dispose();
  }

  void _scheduleLiveShaderSync({bool immediate = false}) {
    if (_disposed || _rawPlayer == null || _enhPlayer == null) return;
    _shaderDebounce?.cancel();
    // Coalesce GLSL compilation while actively dragging sliders (instant 0.01ms GPU ColorFiltered
    // delta handles live 60fps feedback mid-drag; GLSL commits once finger settles for 160ms).
    final hasActiveShader = _enhShaderApplied || _rawShaderApplied;
    final delayMs = (immediate || !hasActiveShader) ? 16 : 160;
    _shaderDebounce = Timer(Duration(milliseconds: delayMs), () {
      if (_disposed) return;
      _shaderSyncPending = true;
      if (!_shaderSyncInFlight) {
        unawaited(_drainLiveShaderQueue());
      }
    });
  }

  Future<void> _drainLiveShaderQueue() async {
    _shaderSyncInFlight = true;
    try {
      while (_shaderSyncPending && !_disposed) {
        _shaderSyncPending = false;
        final rawPl = _rawPlayer;
        final enhPl = _enhPlayer;
        if (rawPl == null || enhPl == null) break;
        final c = widget.controller;
        final dual = c.hasVideoAbCompare;
        final snapParams = c.ispParams;
        final snapEnable = c.stage3aEnableIsp;
        final wantRawSrc = dual ? null : c.liveRawMpvIspShader;
        final wantEnhSrc = dual ? c.activeEnhPlayerMpvShader : null;

        if (wantRawSrc != _lastRawShaderSrc) {
          final ok = await _applyMpvShader(rawPl, wantRawSrc, 'raw');
          _lastRawShaderSrc = wantRawSrc;
          final nextApplied = ok && wantRawSrc != null;
          _committedRawIspParams = nextApplied ? snapParams : null;
          _committedRawEnableIsp = nextApplied && snapEnable;
          _rawShaderApplied = nextApplied;
          if (mounted) setState(() {});
        }
        if (wantEnhSrc != _lastEnhShaderSrc) {
          final ok = await _applyMpvShader(enhPl, wantEnhSrc, 'enh');
          _lastEnhShaderSrc = wantEnhSrc;
          final nextApplied = ok && wantEnhSrc != null;
          _committedEnhIspParams = nextApplied ? snapParams : null;
          _committedEnhEnableIsp = nextApplied && snapEnable;
          _enhShaderApplied = nextApplied;
          if (mounted) setState(() {});
        }
      }
    } finally {
      _shaderSyncInFlight = false;
    }
  }

  void _deleteShaderFileBestEffort(String? path) {
    if (path == null || path.isEmpty) return;
    try {
      final f = File(path);
      if (f.existsSync()) f.deleteSync();
    } catch (_) {}
  }

  Future<bool> _applyMpvShader(Player player, String? glslSource, String tag) async {
    final platform = player.platform;
    if (platform is! NativePlayer) return false;
    final prevPath = tag == 'enh' ? _activeEnhShaderPath : _activeRawShaderPath;
    try {
      if (glslSource == null) {
        await platform.setProperty('glsl-shaders', '');
        if (tag == 'enh') {
          _activeEnhShaderPath = null;
        } else {
          _activeRawShaderPath = null;
        }
        _deleteShaderFileBestEffort(prevPath);
      } else {
        final dir = Directory(p.join(widget.controller.workRootDir, 'shaders'));
        dir.createSync(recursive: true);
        // libmpv caches user GLSL shaders in memory by file path; every update MUST use a unique filename.
        final seq = ++_shaderSeq;
        final file = File(p.join(dir.path, 'live_isp_${tag}_$seq.glsl'));
        file.writeAsStringSync(glslSource, flush: true);
        final mpvPath = file.path.replaceAll('\\', '/');
        await platform.command(['change-list', 'glsl-shaders', 'set', mpvPath]);
        if (tag == 'enh') {
          _activeEnhShaderPath = file.path;
        } else {
          _activeRawShaderPath = file.path;
        }
        if (prevPath != file.path) {
          _deleteShaderFileBestEffort(prevPath);
        }
      }
      return true;
    } catch (e) {
      stderr.writeln('media_kit live Micro-ISP shader failed ($tag): $e');
      return false;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _reopenPending = false;
    _shaderSyncPending = false;
    _liveAiTicker?.cancel();
    _shaderDebounce?.cancel();
    HardwareKeyboard.instance.removeHandler(_handleKeyEvent);
    _zoomCtrl.removeListener(_onZoomChanged);
    _zoomCtrl.dispose();
    widget.controller.removeListener(_syncMediaSources);
    for (final s in _subs) {
      s.cancel();
    }
    _subs.clear();
    if (!_reopenInFlight) {
      _disposePlayersNow();
    }
    _deleteShaderFileBestEffort(_activeRawShaderPath);
    _deleteShaderFileBestEffort(_activeEnhShaderPath);
    super.dispose();
  }

  Future<void> _pauseAll() async {
    if (_disposed) return;
    if (_rawPlayer == null) {
      if (_playing && mounted) setState(() => _playing = false);
      return;
    }
    await Future.wait([
      _rawPlayer!.pause(),
      if (_enhPlayer != null) _enhPlayer!.pause(),
    ]);
    // Snap B slave to A (original raw master) on pause so live A/B wipe frames align cleanly.
    if (widget.controller.canLiveAbGradeVideo && _rawPos > Duration.zero) {
      await _enhPlayer?.seek(_rawPos);
    }
  }

  Future<void> _playAll() async {
    if (_disposed) return;
    if (_rawPlayer == null) {
      if (!_playing && mounted) setState(() => _playing = true);
      return;
    }
    if (_isDualActive) {
      await Future.wait([
        _rawPlayer!.play(),
        if (_enhPlayer != null) _enhPlayer!.play(),
      ]);
    } else {
      await _rawPlayer?.play();
    }
  }

  Future<void> _togglePlayPause() async {
    if (_disposed) return;
    final c = widget.controller;
    if (c.displayMode != ViewportDisplayMode.videoPlayer) {
      c.setDisplayMode(ViewportDisplayMode.videoPlayer);
      await _playAll();
      return;
    }
    if (_playing) {
      await _pauseAll();
    } else {
      await _playAll();
    }
  }

  void _seekSharedProgress(double norm01) {
    if (_disposed) return;
    final clamped = norm01.clamp(0.0, 1.0);
    final masterTotal = _masterDurationMs;
    final masterMs = (clamped * masterTotal).round();
    if (_isDualActive) {
      final rawTotal = _rawDur.inMilliseconds > 0 ? _rawDur.inMilliseconds : masterTotal;
      final rawMs = (clamped * rawTotal).round();
      _enhPlayer?.seek(Duration(milliseconds: masterMs));
      _rawPlayer?.seek(Duration(milliseconds: rawMs));
    } else {
      _rawPlayer?.seek(Duration(milliseconds: masterMs));
    }
    _lastPosSyncWall = DateTime.now();
    widget.controller.updatePlaybackPositionSec(masterMs * 0.001);
    if (_rawPlayer == null && mounted) {
      setState(() {});
    }
  }

  void _seekMasterSeconds(double sec) {
    final totalMs = _masterDurationMs;
    if (totalMs <= 0) return;
    _seekSharedProgress((sec * 1000.0) / totalMs);
  }

  Future<void> _stepFrame(int deltaFrames) async {
    final c = widget.controller;
    if (c.displayMode != ViewportDisplayMode.videoPlayer &&
        (c.originalPlayableVideoPath.isNotEmpty || c.hasEnhancedVideoOutput)) {
      c.setDisplayMode(ViewportDisplayMode.videoPlayer);
    }

    // Reuse libmpv native frame-step commands for single-stream or same-source live A/B playback.
    if ((!_isDualActive || c.canLiveAbGradeVideo) && _rawPlayer?.platform is NativePlayer) {
      final rawNative = _rawPlayer!.platform! as NativePlayer;
      final enhNative = c.canLiveAbGradeVideo && _enhPlayer?.platform is NativePlayer
          ? _enhPlayer!.platform! as NativePlayer
          : null;
      final stepCmd = deltaFrames > 0 ? 'frame-step' : 'frame-back-step';
      try {
        await _pauseAll();
        await Future.wait([
          rawNative.command([stepCmd]),
          if (enhNative != null) enhNative.command([stepCmd]),
        ]);
        return;
      } catch (_) {
        // Fallback to timestamp seek below if mpv rejects frame stepping.
      }
    }

    final seq = c.activeSequencePreview;
    final fps = (!_isDualActive && seq != null && seq.fps > 0.1)
        ? seq.fps
        : ((c.triage?.fps ?? 30.0) > 1.0 ? c.triage!.fps : 30.0);
    final totalMs = _masterDurationMs;
    if (totalMs <= 0) return;
    final curMs = _masterPositionMs;
    final stepMs = (1000.0 / fps * deltaFrames).round();
    final nextMs = (curMs + stepMs).clamp(0, totalMs);
    await _pauseAll();
    _seekSharedProgress(nextMs / totalMs);
  }

  Future<Uint8List?> _grabCurrentFramePngBytes() async {
    final c = widget.controller;
    final activePlayer = _isDualActive && c.videoCompareLayout != VideoCompareLayout.singleOriginal
        ? _enhPlayer
        : _rawPlayer;
    if (c.displayMode == ViewportDisplayMode.videoPlayer && activePlayer != null) {
      try {
        final bytes = await activePlayer.screenshot(format: 'image/png');
        if (bytes != null && bytes.isNotEmpty) return bytes;
      } catch (_) {}
    }

    for (final candidate in [
      c.compareAfterPath,
      c.compareBeforePath,
      if (c.currentInputPath != null && File(c.currentInputPath!).existsSync())
        c.currentInputPath!,
    ]) {
      if (candidate.isEmpty || !File(candidate).existsSync()) continue;
      final ext = p.extension(candidate).toLowerCase();
      if (const {'.png', '.jpg', '.jpeg', '.bmp', '.webp'}.contains(ext)) {
        return File(candidate).readAsBytesSync();
      }
    }

    final vidPath = c.enhancedPlayableVideoPath.isNotEmpty
        ? c.enhancedPlayableVideoPath
        : c.originalPlayableVideoPath;
    if (vidPath.isNotEmpty) {
      final totalMs = _masterDurationMs;
      final norm = totalMs > 0 ? (_masterPositionMs / totalMs).clamp(0.0, 1.0) : 0.0;
      final tmpPng = p.join(
        c.workRootDir,
        'tmp_snapshot_${DateTime.now().millisecondsSinceEpoch}.png',
      );
      final saved = await c.engine.extractVideoFramePng(
        videoPath: vidPath,
        normalizedPos: norm,
        outPngPath: tmpPng,
      );
      if (saved != null && File(saved).existsSync()) {
        final bytes = await File(saved).readAsBytes();
        try {
          File(saved).deleteSync();
        } catch (_) {}
        return bytes;
      }
    }
    return null;
  }

  Future<void> _openFovCropDialog() async {
    final c = widget.controller;
    final zh = c.isZh;
    await _pauseAll();
    final bytes = await _grabCurrentFramePngBytes();
    if (!mounted) return;
    if (bytes == null || bytes.isEmpty) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text(zh ? '当前无可用画面帧进行 FOV 裁切' : 'No frame available for FOV crop'),
        ),
      );
      return;
    }

    final result = await showDialog<FovCropDialogResult>(
      context: context,
      builder: (_) => FovCropDialog(
        framePngBytes: bytes,
        zh: zh,
        initialCrop: c.manualCropNorm,
        sourceWidth: c.rawSensorWidth,
        sourceHeight: c.rawSensorHeight,
        umPerPixel: c.effectiveUmPerPixel,
      ),
    );
    if (result != null && mounted) {
      c.setManualCropNorm(result.cropNorm);
    }
  }

  Future<void> _captureCurrentFramePng() async {
    final c = widget.controller;
    final zh = c.isZh;
    await _pauseAll();
    final rawBytes = await _grabCurrentFramePngBytes();
    if (!mounted) return;
    if (rawBytes == null || rawBytes.isEmpty) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(zh ? '截取当前帧失败' : 'Failed to capture current frame')),
      );
      return;
    }

    final loc = await getSaveLocation(
      suggestedName: 'openscopy_frame_${DateTime.now().millisecondsSinceEpoch}.png',
      acceptedTypeGroups: [
        XTypeGroup(
          label: zh ? 'PNG 图像帧' : 'PNG Frame Snapshot',
          extensions: const ['png'],
        ),
      ],
    );
    if (loc == null || loc.path.isEmpty) return;

    final outBytes = await cropPngBytesNorm(rawBytes, c.manualCropNorm);
    if (outBytes == null || outBytes.isEmpty) return;
    final file = File(loc.path);
    file.parent.createSync(recursive: true);
    await file.writeAsBytes(outBytes, flush: true);
    if (!mounted) return;
    final msg = c.hasManualCrop
        ? (zh ? '已保存 FOV 局部帧：${loc.path}' : 'Saved cropped frame: ${loc.path}')
        : (zh ? '已保存当前帧：${loc.path}' : 'Saved frame: ${loc.path}');
    setState(() => _exportNotice = msg);
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _exportQuickClipMp4() async {
    final c = widget.controller;
    final zh = c.isZh;
    if (c.exportingClip || c.busy) return;
    await _pauseAll();
    final loc = await getSaveLocation(
      suggestedName: 'openscopy_clip_${DateTime.now().millisecondsSinceEpoch}.mp4',
      acceptedTypeGroups: [
        XTypeGroup(
          label: zh ? 'MP4 局部剪辑片段' : 'MP4 Video Clip',
          extensions: const ['mp4'],
        ),
      ],
    );
    if (loc == null || loc.path.isEmpty) return;
    final ok = await c.exportQuickClip(
      loc.path,
      applyIsp: c.stage3aEnableIsp && (c.isProMode || c.ispParams.useCustomParams),
      drawScaleBar: c.activeProfile.isCalibrated,
    );
    if (!mounted) return;
    final msg = ok
        ? (zh ? '已导出视频片段：${loc.path}' : 'Exported video clip: ${loc.path}')
        : (zh ? '视频片段导出失败' : 'Failed to export video clip');
    setState(() => _exportNotice = msg);
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(msg)));
  }

  void _seekToSequenceFrame(SequencePreviewBundle seq, int frameIndex) {
    final c = widget.controller;
    if (c.displayMode != ViewportDisplayMode.videoPlayer &&
        c.originalPlayableVideoPath.isNotEmpty) {
      c.setDisplayMode(ViewportDisplayMode.videoPlayer);
    }
    _seekMasterSeconds(seq.secForFrame(frameIndex));
  }

  int get _masterDurationMs {
    if (_useEnhAsMaster && _enhDur.inMilliseconds > 0) return _enhDur.inMilliseconds;
    if (_rawDur.inMilliseconds > 0) return _rawDur.inMilliseconds;
    final seq = widget.controller.activeSequencePreview;
    if (seq != null && seq.durationSec > 0.0) return (seq.durationSec * 1000).round();
    final d = widget.controller.triage?.durationSec ?? 0.0;
    return (d * 1000).round();
  }

  int get _masterPositionMs {
    if (_rawPlayer == null) return (widget.controller.playbackPositionSec * 1000).round();
    final raw = _useEnhAsMaster ? _enhPos.inMilliseconds : _rawPos.inMilliseconds;
    final maxMs = _masterDurationMs;
    return raw.clamp(0, maxMs > 0 ? maxMs : 3600000);
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final zh = c.isZh;
    final out = c.lastOutput;
    final tr = c.triage;

    final beforePath = c.compareBeforePath;
    final afterPath = c.compareAfterPath;
    final hasBefore = beforePath.isNotEmpty && File(beforePath).existsSync();
    final hasAfter = afterPath.isNotEmpty && File(afterPath).existsSync();

    final rawVideo = c.originalPlayableVideoPath;
    final canPlayVideo = rawVideo.isNotEmpty || c.hasEnhancedVideoOutput;
    final dualVideoReady = c.hasVideoAbCompare;
    final isRenderedDual = c.canDualCompareVideos;

    var mode = c.displayMode;
    if (mode == ViewportDisplayMode.videoPlayer && !canPlayVideo) {
      mode = ViewportDisplayMode.splitCompare;
    }

    final aiRes = out?.aiResults ?? const AiRecognitionResults();
    final curPosMs = _masterPositionMs.toDouble();
    final activeBoxes = c.showAiOverlay
        ? aiRes.boxesAtMs(curPosMs, isStaticImage: !(out?.isVideoOutput ?? canPlayVideo))
        : const <DetectionBox>[];
    final scale = MediaQuery.textScalerOf(context).scale(1.0);

    return Column(
      children: [
        Container(
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: const BoxDecoration(
            color: UiTokens.bgPanel,
            border: Border(bottom: BorderSide(color: UiTokens.borderSubtle)),
          ),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final compactSegments =
                  constraints.maxWidth < (zh ? 880 : 1080) || scale > 1.05;
              final compactBar = constraints.maxWidth < 1080 || scale > 1.05;
              final ultraCompactBar = constraints.maxWidth < 760 || scale > 1.12;
              return SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: ConstrainedBox(
                  constraints: BoxConstraints(minWidth: constraints.maxWidth),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (canPlayVideo && dualVideoReady) ...[
                            SegmentedButton<VideoCompareLayout>(
                              key: const Key('video_ab_compare_switcher'),
                              showSelectedIcon: false,
                              segments: [
                                ButtonSegment(
                                  value: VideoCompareLayout.splitWipe,
                                  label: Text(
                                    compactBar
                                        ? (zh ? 'A/B分割' : 'Wipe')
                                        : (zh ? 'A/B 滑动分割' : 'A/B Split-Wipe'),
                                    style: const TextStyle(fontSize: UiTokens.fsXs),
                                  ),
                                ),
                                ButtonSegment(
                                  value: VideoCompareLayout.sideBySide,
                                  label: Text(
                                    compactSegments
                                        ? (zh ? '并排' : '2-Up')
                                        : (zh ? '双屏并排' : 'Side-by-Side'),
                                    style: const TextStyle(fontSize: UiTokens.fsXs),
                                  ),
                                ),
                                ButtonSegment(
                                  value: VideoCompareLayout.singleEnhanced,
                                  label: Text(
                                    isRenderedDual
                                        ? (compactBar
                                            ? (zh ? '成片' : 'Result')
                                            : (zh ? '仅播成片' : 'Result Only'))
                                        : (compactBar
                                            ? (zh ? '调色' : 'Graded')
                                            : (zh ? '仅播调色' : 'Graded Only')),
                                    style: const TextStyle(fontSize: UiTokens.fsXs),
                                  ),
                                ),
                                ButtonSegment(
                                  value: VideoCompareLayout.singleOriginal,
                                  label: Text(
                                    compactBar
                                        ? (zh ? '原片' : 'Orig')
                                        : (zh ? '仅播原片' : 'Original Only'),
                                    style: const TextStyle(fontSize: UiTokens.fsXs),
                                  ),
                                ),
                              ],
                              selected: {c.videoCompareLayout},
                              onSelectionChanged: (s) => c.setVideoCompareLayout(s.first),
                            ),
                            const SizedBox(width: 8),
                          ] else if (canPlayVideo || c.isActiveImageSequence) ...[
                            Builder(builder: (context) {
                              final seq = c.activeSequencePreview;
                              final curSeqFrame = seq?.frameIndexForSec(curPosMs * 0.001) ?? 0;
                              final badgeText = seq != null
                                  ? (mode == ViewportDisplayMode.videoPlayer
                                      ? (compactBar
                                          ? (zh
                                              ? '图像序列（共 ${seq.frameCount} 帧 · #${curSeqFrame + 1}）'
                                              : 'Sequence (${seq.frameCount}f · #${curSeqFrame + 1})')
                                          : (zh
                                              ? '图像序列（共 ${seq.frameCount} 帧 · 第 ${curSeqFrame + 1} 帧 · ${seq.fileNameAt(curSeqFrame)}）'
                                              : 'Image Sequence (${seq.frameCount} frames · #${curSeqFrame + 1} · ${seq.fileNameAt(curSeqFrame)})'))
                                      : (zh
                                          ? '序列单帧对比 (#${curSeqFrame + 1}/${seq.frameCount})'
                                          : 'Seq A/B (#${curSeqFrame + 1}/${seq.frameCount})'))
                                  : (c.isActiveImageSequence
                                      ? (c.sequencePreviewLoading
                                          ? (zh ? '序列生成中...' : 'Building sequence...')
                                          : (zh ? '图像序列预览' : 'Sequence Preview'))
                                      : (mode == ViewportDisplayMode.videoPlayer
                                          ? (ultraCompactBar && !zh
                                              ? 'Live Video'
                                              : (zh ? '原视频实时预览' : 'Live Original Video Preview'))
                                          : (zh ? '单帧 Micro-ISP 对比' : 'Single-Frame A/B')));
                              final accent = seq != null;
                              return Container(
                                key: const Key('viewport_live_status_badge'),
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                decoration: BoxDecoration(
                                  color: accent ? UiTokens.bgAccentSubtle : UiTokens.bgElevated,
                                  borderRadius: BorderRadius.circular(UiTokens.rSm),
                                ),
                                child: Text(
                                  badgeText,
                                  style: TextStyle(
                                    fontSize: UiTokens.fsXs,
                                    color: accent
                                        ? UiTokens.accentBright
                                        : UiTokens.textSecondary,
                                  ),
                                ),
                              );
                            }),
                            const SizedBox(width: 8),
                          ],
                          if (canPlayVideo && mode == ViewportDisplayMode.splitCompare)
                            FilledButton.tonalIcon(
                              key: const Key('btn_return_video'),
                              onPressed: () {
                                c.setDisplayMode(ViewportDisplayMode.videoPlayer);
                                _playAll();
                              },
                              icon: const Icon(Icons.play_circle_outline, size: 15),
                              label: Text(
                                compactBar
                                    ? (zh ? '回视频' : 'Video')
                                    : (zh ? '返回视频播放' : 'Back to Video'),
                                style: const TextStyle(fontSize: UiTokens.fsXs),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(width: 8),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (c.hasStaticResultOutput) ...[
                            FilledButton.tonalIcon(
                              key: const Key('btn_reopen_static_modal'),
                              onPressed: c.openStaticResultModal,
                              style: FilledButton.styleFrom(
                                backgroundColor: UiTokens.bgAccentSubtle,
                                foregroundColor: UiTokens.accentBright,
                              ),
                              icon: const Icon(Icons.layers_outlined, size: 15),
                              label: Text(
                                compactBar
                                    ? (zh ? '全焦图 ↗' : 'Still ↗')
                                    : (zh ? '查看全焦面成片弹窗 ↗' : 'View Stacked Still ↗'),
                                style: const TextStyle(fontSize: UiTokens.fsXs),
                              ),
                            ),
                            const SizedBox(width: 6),
                          ],
                          FilterChip(
                            key: const Key('btn_open_fov_crop'),
                            selected: c.hasManualCrop,
                            label: Text(
                              c.hasManualCrop
                                  ? 'FOV ✓'
                                  : (compactBar ? 'FOV' : (zh ? 'FOV 裁切' : 'FOV Crop')),
                              style: const TextStyle(fontSize: UiTokens.fsXs),
                            ),
                            visualDensity: VisualDensity.compact,
                            onSelected: (_) => _openFovCropDialog(),
                          ),
                          const SizedBox(width: 4),
                          IconButton(
                            key: const Key('btn_capture_frame'),
                            tooltip: zh
                                ? '截取当前帧保存 PNG（若已设 FOV 则截局部）'
                                : 'Capture Frame PNG (cropped if FOV set)',
                            onPressed: _captureCurrentFramePng,
                            icon: const Icon(Icons.photo_camera_outlined, size: 16),
                            visualDensity: VisualDensity.compact,
                          ),
                          const SizedBox(width: 2),
                          Tooltip(
                            message: zh ? '点击缩放 / 重置 (快捷键 0)' : 'Zoom / Reset (Key 0)',
                            child: InkWell(
                              key: const Key('btn_zoom_reset'),
                              borderRadius: BorderRadius.circular(UiTokens.rMd),
                              onTap: _zoomScale > 1.05 ? _resetZoom : () => _setZoomScale(2.0),
                              child: Container(
                                constraints: const BoxConstraints(minWidth: 42, minHeight: 28),
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: _zoomScale > 1.05
                                      ? UiTokens.bgAccentSubtle
                                      : UiTokens.bgElevated,
                                  borderRadius: BorderRadius.circular(UiTokens.rMd),
                                  border: Border.all(
                                    color: _zoomScale > 1.05
                                        ? UiTokens.borderActive
                                        : UiTokens.borderSubtle,
                                  ),
                                ),
                                child: Text(
                                  '${_zoomScale.toStringAsFixed(1)}×',
                                  style: UiTokens.monoStyle(
                                    fontSize: UiTokens.fsXs,
                                    color: _zoomScale > 1.05
                                        ? UiTokens.accentBright
                                        : UiTokens.textSecondary,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          FilterChip(
                            key: const Key('btn_toggle_ruler'),
                            selected: c.rulerActive,
                            label: Text(
                              compactBar
                                  ? (zh ? '标尺' : 'Ruler')
                                  : (zh ? '画布标尺' : 'Canvas Ruler'),
                              style: const TextStyle(fontSize: UiTokens.fsXs),
                            ),
                            visualDensity: VisualDensity.compact,
                            onSelected: (_) => c.toggleRulerTool(),
                          ),
                          const SizedBox(width: 6),
                          ValueListenableBuilder<LiveRecognitionSnapshot>(
                            valueListenable: c.liveRoiNotifier,
                            builder: (context, snap, _) {
                              final cnt = activeBoxes.isNotEmpty
                                  ? activeBoxes.length
                                  : snap.boxes.length;
                              final badge = c.showAiOverlay && snap.provider.isNotEmpty
                                  ? (ultraCompactBar && !zh
                                      ? 'ROI (${snap.provider}${cnt > 0 ? "·$cnt" : ""})'
                                      : (zh
                                          ? '实时ROI (${snap.provider}${cnt > 0 ? " · $cnt" : ""})'
                                          : 'Live ROI (${snap.provider}${cnt > 0 ? " · $cnt" : ""})'))
                                  : (zh ? '实时AI框' : 'AI ROI');
                              return FilterChip(
                                key: const Key('btn_toggle_ai_overlay'),
                                selected: c.showAiOverlay,
                                label: Text(
                                  badge,
                                  style: const TextStyle(fontSize: UiTokens.fsXs),
                                ),
                                visualDensity: VisualDensity.compact,
                                onSelected: (_) => c.toggleAiOverlay(),
                              );
                            },
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
        Expanded(
          child: Container(
            color: UiTokens.bgCanvas,
            child: Stack(
              fit: StackFit.expand,
              children: [
                _buildPrimaryStage(
                  c: c,
                  mode: mode,
                  canPlayVideo: canPlayVideo,
                  dualVideoReady: dualVideoReady,
                  hasBefore: hasBefore,
                  hasAfter: hasAfter,
                  beforePath: beforePath,
                  afterPath: afterPath,
                  activeBoxes: activeBoxes,
                ),
                if (c.rulerActive)
                  MetrologyOverlayWidget(
                    controller: c,
                    isSplitSideBySide: _rawVideoCtrl != null &&
                        mode == ViewportDisplayMode.videoPlayer &&
                        dualVideoReady &&
                        c.videoCompareLayout == VideoCompareLayout.sideBySide,
                    staticImagePath:
                        mode == ViewportDisplayMode.splitCompare && hasAfter ? afterPath : null,
                    onCalibrate: () => widget.onCalibrateFromRuler(c.rulerDistancePx),
                  ),
              ],
            ),
          ),
        ),
        if (c.activeSequencePreview != null && c.activeSequencePreview!.thumbs.isNotEmpty)
          _buildSequenceFilmstrip(
            c.activeSequencePreview!,
            c.activeSequencePreview!.frameIndexForSec(curPosMs * 0.001),
            zh,
          ),
        if (canPlayVideo) _buildSharedVideoTransportDock(c, tr, dualVideoReady),
        if (out != null && out.ok && out.isVideoOutput) _buildOutputActionBar(c, out, aiRes),
      ],
    );
  }

  Widget _buildPrimaryStage({
    required WorkbenchController c,
    required ViewportDisplayMode mode,
    required bool canPlayVideo,
    required bool dualVideoReady,
    required bool hasBefore,
    required bool hasAfter,
    required String beforePath,
    required String afterPath,
    required List<DetectionBox> activeBoxes,
  }) {
    final zh = c.isZh;
    if (mode == ViewportDisplayMode.videoPlayer && canPlayVideo) {
      Widget wrapVideoZoom(Widget stageChild) {
        if (c.rulerActive) return stageChild;
        final isWipe = dualVideoReady && c.videoCompareLayout == VideoCompareLayout.splitWipe;
        return GestureDetector(
          behavior: HitTestBehavior.translucent,
          onDoubleTap: _toggleDoubleTapZoom,
          child: InteractiveViewer(
            key: const Key('video_zoom_viewer'),
            transformationController: _zoomCtrl,
            minScale: 1.0,
            maxScale: 8.0,
            panEnabled: !isWipe || _zoomScale > 1.05,
            child: stageChild,
          ),
        );
      }

      if (_rawVideoCtrl != null && _enhVideoCtrl != null) {
        return Stack(
          fit: StackFit.expand,
          children: [
            wrapVideoZoom(_buildVideoLayout(c, dualVideoReady, activeBoxes)),
            if (_playerError.isNotEmpty)
              Positioned(
                left: 12,
                right: 12,
                bottom: 12,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: UiTokens.bgDangerSubtle,
                    borderRadius: BorderRadius.circular(UiTokens.rSm),
                  ),
                  child: Text(
                    zh ? '播放器异常：$_playerError' : 'Player error: $_playerError',
                    style: const TextStyle(fontSize: UiTokens.fsXs, color: UiTokens.danger),
                  ),
                ),
              ),
          ],
        );
      }

      final label = dualVideoReady
          ? (c.canDualCompareVideos
              ? (zh
                  ? '双视频共享进度条同步对比就绪 (${c.videoCompareLayout.name})'
                  : 'Dual-video synchronized comparison ready (${c.videoCompareLayout.name})')
              : (zh
                  ? 'A/B 实时调色同步播放 (${c.videoCompareLayout.name})：${p.basename(c.originalPlayableVideoPath)}'
                  : 'Live A/B grading playback (${c.videoCompareLayout.name}): ${p.basename(c.originalPlayableVideoPath)}'))
          : (zh
              ? '视频源已就绪：${p.basename(c.originalPlayableVideoPath)}'
              : 'Video ready: ${p.basename(c.originalPlayableVideoPath)}');
      final testMatrix = (dualVideoReady
              ? (c.videoCompareLayout == VideoCompareLayout.singleOriginal
                  ? null
                  : c.activeEnhPlayerColorMatrix)
              : c.liveRawVideoColorMatrix) ??
          kIdentityColorMatrix;
      return wrapVideoZoom(Stack(
        fit: StackFit.expand,
        children: [
          ColorFiltered(
            key: const Key('live_video_color_filter'),
            colorFilter: ColorFilter.matrix(testMatrix),
            child: Center(
              child: Text(
                label,
                style: const TextStyle(fontSize: UiTokens.fsSm, color: UiTokens.textMuted),
              ),
            ),
          ),
          if (c.showAiOverlay)
            ValueListenableBuilder<LiveRecognitionSnapshot>(
              valueListenable: c.liveRoiNotifier,
              builder: (context, snap, _) {
                final boxes = activeBoxes.isNotEmpty ? activeBoxes : snap.boxes;
                if (boxes.isEmpty) return const SizedBox.shrink();
                return IgnorePointer(
                  child: CustomPaint(
                    key: const Key('live_roi_overlay_paint'),
                    painter: AiBoxesOverlayPainter(
                      boxes: boxes,
                      mediaWidth: snap.videoWidth > 0 ? snap.videoWidth : c.activeImageWidth,
                      mediaHeight:
                          snap.videoHeight > 0 ? snap.videoHeight : c.activeImageHeight,
                      umPerPixel: c.effectiveUmPerPixel,
                      showMorphCalipers: c.showAiMorphCalipers,
                      zh: zh,
                    ),
                  ),
                );
              },
            ),
        ],
      ));
    }

    if (!hasBefore && !hasAfter) {
      return Center(
        child: Text(
          zh ? '暂无可显示预览帧' : 'No preview frame available',
          style: const TextStyle(fontSize: UiTokens.fsSm, color: UiTokens.textMuted),
        ),
      );
    }

    final child = Stack(
      fit: StackFit.expand,
      children: [
        _buildFrameAbSplitCanvas(beforePath, afterPath, zh),
        if (c.showAiOverlay)
          ValueListenableBuilder<LiveRecognitionSnapshot>(
            valueListenable: c.liveRoiNotifier,
            builder: (context, snap, _) {
              final boxes = activeBoxes.isNotEmpty ? activeBoxes : snap.boxes;
              if (boxes.isEmpty) return const SizedBox.shrink();
              return IgnorePointer(
                child: CustomPaint(
                  painter: AiBoxesOverlayPainter(
                    boxes: boxes,
                    mediaWidth: c.activeImageWidth,
                    mediaHeight: c.activeImageHeight,
                    umPerPixel: c.effectiveUmPerPixel,
                    showMorphCalipers: c.showAiMorphCalipers,
                    zh: zh,
                  ),
                ),
              );
            },
          ),
      ],
    );
    if (c.rulerActive) return child;
    return InteractiveViewer(minScale: 1.0, maxScale: 6.0, child: child);
  }

  Widget _buildVideoLayout(
    WorkbenchController c,
    bool dualVideoReady,
    List<DetectionBox> activeBoxes,
  ) {
    final zh = c.isZh;
    Widget rawLiveOverlay() {
      if (!c.showAiOverlay) return const SizedBox.shrink();
      return ValueListenableBuilder<LiveRecognitionSnapshot>(
        valueListenable: c.liveRoiNotifier,
        builder: (context, snap, _) {
          if (snap.boxes.isEmpty) return const SizedBox.shrink();
          final mw = snap.videoWidth > 0 ? snap.videoWidth : (c.triage?.width ?? 0);
          final mh = snap.videoHeight > 0 ? snap.videoHeight : (c.triage?.height ?? 0);
          return IgnorePointer(
            child: CustomPaint(
              key: const Key('live_roi_overlay_paint'),
              painter: AiBoxesOverlayPainter(
                boxes: snap.boxes,
                mediaWidth: mw,
                mediaHeight: mh,
                umPerPixel: c.effectiveUmPerPixel,
                showMorphCalipers: c.showAiMorphCalipers,
                zh: zh,
              ),
            ),
          );
        },
      );
    }

    final rawMatrix = (!dualVideoReady
            ? (!_rawShaderApplied
                ? c.liveRawVideoColorMatrix
                : (_committedRawIspParams != null
                    ? buildLiveVideoColorMatrix(
                        enableIsp: c.stage3aEnableIsp,
                        params: c.ispParams,
                        diagnostics: c.triage?.diagnostics,
                        renderedEnableIsp: _committedRawEnableIsp,
                        renderedParams: _committedRawIspParams,
                      )
                    : null))
            : null) ??
        kIdentityColorMatrix;
    final enhMatrix = (!_enhShaderApplied
            ? c.activeEnhPlayerColorMatrix
            : (_committedEnhIspParams != null
                ? buildLiveVideoColorMatrix(
                    enableIsp: c.stage3aEnableIsp,
                    params: c.ispParams,
                    diagnostics: c.triage?.diagnostics,
                    renderedEnableIsp: _committedEnhEnableIsp,
                    renderedParams: _committedEnhIspParams,
                  )
                : null)) ??
        kIdentityColorMatrix;
    final isRenderedDual = c.canDualCompareVideos;
    final bSingleTag = isRenderedDual
        ? (zh ? '增强成片视频' : 'Enhanced Video')
        : (zh ? 'Micro-ISP 实时调色' : 'Live Micro-ISP Grading');
    final bSyncTag = isRenderedDual
        ? (zh ? 'B · 增强成片（同步播放）' : 'B · Enhanced Result (Synced)')
        : (zh ? 'B · Micro-ISP 实时调色（同步）' : 'B · Live Micro-ISP Grading (Synced)');
    final bSbsTag = isRenderedDual
        ? (zh ? 'B · 增强成片视频' : 'B · Enhanced Video')
        : (zh ? 'B · Micro-ISP 实时调色' : 'B · Live Micro-ISP');

    Widget rawView({bool showLiveRoi = true}) => Stack(
          fit: StackFit.expand,
          children: [
            ColorFiltered(
              key: const Key('live_video_color_filter'),
              colorFilter: ColorFilter.matrix(rawMatrix),
              child: Video(
                key: const ValueKey('raw_video_surface'),
                controller: _rawVideoCtrl!,
                controls: NoVideoControls,
                wakelock: false,
                pauseUponEnteringBackgroundMode: false,
              ),
            ),
            if (showLiveRoi) rawLiveOverlay(),
          ],
        );

    Widget enhViewWithBoxes({bool showBoxes = true}) => Stack(
          fit: StackFit.expand,
          children: [
            ColorFiltered(
              key: const Key('live_enh_video_color_filter'),
              colorFilter: ColorFilter.matrix(enhMatrix),
              child: Video(
                key: const ValueKey('enh_video_surface'),
                controller: _enhVideoCtrl!,
                controls: NoVideoControls,
                wakelock: false,
                pauseUponEnteringBackgroundMode: false,
              ),
            ),
            if (showBoxes && activeBoxes.isNotEmpty)
              IgnorePointer(
                child: CustomPaint(
                  painter: AiBoxesOverlayPainter(
                    boxes: activeBoxes,
                    mediaWidth: c.lastOutput?.outputWidth ?? c.activeImageWidth,
                    mediaHeight: c.lastOutput?.outputHeight ?? c.activeImageHeight,
                    umPerPixel: c.effectiveUmPerPixel,
                    showMorphCalipers: c.showAiMorphCalipers,
                    zh: zh,
                  ),
                ),
              )
            else if (showBoxes && !(c.lastOutput?.eyepieceCropped ?? false))
              rawLiveOverlay(),
          ],
        );

    if (!dualVideoReady) {
      return rawView(showLiveRoi: true);
    }

    switch (c.videoCompareLayout) {
      case VideoCompareLayout.singleEnhanced:
        return Stack(
          fit: StackFit.expand,
          children: [
            enhViewWithBoxes(),
            Positioned(
              right: 12,
              top: 12,
              child: StageCornerTag(bSingleTag, accent: true),
            ),
          ],
        );
      case VideoCompareLayout.singleOriginal:
        return Stack(
          fit: StackFit.expand,
          children: [
            rawView(),
            Positioned(
              left: 12,
              top: 12,
              child: StageCornerTag(
                c.isActiveImageSequence
                    ? (zh ? '原始图像序列' : 'Original Sequence')
                    : (zh ? '原始输入视频' : 'Original Video'),
              ),
            ),
          ],
        );
      case VideoCompareLayout.splitWipe:
        return LayoutBuilder(
          builder: (context, constraints) {
            final w = math.max(1.0, constraints.maxWidth);
            final dividerX =
                (w * _split).roundToDouble().clamp(24.0, math.max(24.0, w - 24.0));
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onHorizontalDragUpdate: (d) {
                setState(() => _split = (d.localPosition.dx / w).clamp(0.05, 0.95));
              },
              onTapDown: (d) {
                setState(() => _split = (d.localPosition.dx / w).clamp(0.05, 0.95));
              },
              child: Stack(
                fit: StackFit.expand,
                children: [
                  enhViewWithBoxes(showBoxes: isRenderedDual),
                  ClipRect(
                    clipper: LeftFractionClipper(_split),
                    child: rawView(showLiveRoi: isRenderedDual),
                  ),
                  if (!isRenderedDual) rawLiveOverlay(),
                  Positioned(
                    left: 12,
                    top: 12,
                    child: StageCornerTag(
                      c.isActiveImageSequence
                          ? (zh ? 'A · 原始图像序列（同步）' : 'A · Original Sequence (Synced)')
                          : (zh ? 'A · 原视频（同步播放）' : 'A · Original Video (Synced)'),
                    ),
                  ),
                  Positioned(
                    right: 12,
                    top: 12,
                    child: StageCornerTag(bSyncTag, accent: true),
                  ),
                  Positioned(
                    left: dividerX - 1,
                    top: 0,
                    bottom: 0,
                    child: Container(width: 2, color: UiTokens.accent),
                  ),
                  Positioned(
                    left: dividerX - 14,
                    top: (constraints.maxHeight * 0.5 - 14).roundToDouble(),
                    child: Container(
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(
                        color: UiTokens.bgPanel,
                        shape: BoxShape.circle,
                        border: Border.all(color: UiTokens.borderActive, width: 1.5),
                      ),
                      child:
                          const Icon(Icons.compare_arrows, size: 16, color: UiTokens.accent),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      case VideoCompareLayout.sideBySide:
        return Row(
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  rawView(),
                  Positioned(
                    left: 12,
                    top: 12,
                    child: StageCornerTag(
                      c.isActiveImageSequence
                          ? (zh ? 'A · 原始图像序列' : 'A · Original Sequence')
                          : (zh ? 'A · 原视频' : 'A · Original'),
                    ),
                  ),
                ],
              ),
            ),
            Container(width: 2, color: UiTokens.borderSubtle),
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  enhViewWithBoxes(),
                  Positioned(
                    left: 12,
                    top: 12,
                    child: StageCornerTag(bSbsTag, accent: true),
                  ),
                ],
              ),
            ),
          ],
        );
    }
  }

  Widget _buildFrameAbSplitCanvas(String beforePath, String afterPath, bool zh) {
    Widget img(String path) => Image.file(
          File(path),
          key: ValueKey(path),
          fit: BoxFit.contain,
          gaplessPlayback: true,
        );

    if (beforePath.isEmpty || !File(beforePath).existsSync()) return Center(child: img(afterPath));
    if (afterPath.isEmpty || !File(afterPath).existsSync()) return Center(child: img(beforePath));

    return LayoutBuilder(
      builder: (context, constraints) {
        final w = math.max(1.0, constraints.maxWidth);
        final dividerX = (w * _split).roundToDouble().clamp(24.0, math.max(24.0, w - 24.0));
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onHorizontalDragUpdate: (d) {
            setState(() => _split = (d.localPosition.dx / w).clamp(0.05, 0.95));
          },
          onTapDown: (d) {
            setState(() => _split = (d.localPosition.dx / w).clamp(0.05, 0.95));
          },
          child: Stack(
            fit: StackFit.expand,
            children: [
              Center(child: img(afterPath)),
              ClipRect(
                clipper: LeftFractionClipper(_split),
                child: Center(child: img(beforePath)),
              ),
              Positioned(
                left: 12,
                top: 12,
                child: StageCornerTag(
                  zh ? 'A · 调色前（同几何对齐）' : 'A · Before Grading (Geometry-Aligned)',
                ),
              ),
              Positioned(
                right: 12,
                top: 12,
                child: StageCornerTag(
                  zh ? 'B · Micro-ISP 实时显影预览' : 'B · Live Micro-ISP Grading Preview',
                  accent: true,
                ),
              ),
              Positioned(
                left: dividerX - 1,
                top: 0,
                bottom: 0,
                child: Container(width: 2, color: UiTokens.accent),
              ),
              Positioned(
                left: dividerX - 14,
                top: (constraints.maxHeight * 0.5 - 14).roundToDouble(),
                child: Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    color: UiTokens.bgPanel,
                    shape: BoxShape.circle,
                    border: Border.all(color: UiTokens.borderActive, width: 1.5),
                  ),
                  child: const Icon(Icons.compare_arrows, size: 16, color: UiTokens.accent),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildSequenceFilmstrip(SequencePreviewBundle seq, int curFrame, bool zh) {
    var activeThumbIdx = 0;
    var bestDist = 1 << 30;
    for (var i = 0; i < seq.thumbs.length; i++) {
      final d = (seq.thumbs[i].frameIndex - curFrame).abs();
      if (d < bestDist) {
        bestDist = d;
        activeThumbIdx = i;
      }
    }

    return Container(
      key: const Key('sequence_filmstrip'),
      height: 64,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: const BoxDecoration(
        color: UiTokens.bgPanel,
        border: Border(top: BorderSide(color: UiTokens.borderSubtle)),
      ),
      child: Row(
        children: [
          Container(
            width: 84,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: UiTokens.bgElevated,
              borderRadius: BorderRadius.circular(UiTokens.rMd),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.burst_mode_outlined, size: 14, color: UiTokens.accent),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        zh ? '胶片' : 'Frames',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: UiTokens.fsXs,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
                Text(
                  zh ? '${seq.frameCount} 帧' : '${seq.frameCount} f',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: UiTokens.fsXs, color: UiTokens.textMuted),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: seq.thumbs.length,
              separatorBuilder: (_, _) => const SizedBox(width: 6),
              itemBuilder: (context, i) {
                final th = seq.thumbs[i];
                final isSelected = i == activeThumbIdx;
                final hasFile = th.thumbPath.isNotEmpty && File(th.thumbPath).existsSync();
                return Tooltip(
                  message: '#${th.frameIndex + 1} ${th.fileName}',
                  child: InkWell(
                    key: Key('seq_thumb_${th.frameIndex}'),
                    borderRadius: BorderRadius.circular(UiTokens.rSm),
                    onTap: () => _seekToSequenceFrame(seq, th.frameIndex),
                    child: Container(
                      width: 76,
                      decoration: BoxDecoration(
                        color: UiTokens.bgElevated,
                        borderRadius: BorderRadius.circular(UiTokens.rSm),
                        border: isSelected
                            ? Border.all(color: UiTokens.borderActive, width: 1.5)
                            : null,
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          if (hasFile)
                            Image.file(
                              File(th.thumbPath),
                              fit: BoxFit.cover,
                              gaplessPlayback: true,
                            )
                          else
                            const Center(
                              child: Icon(
                                Icons.image_outlined,
                                size: 16,
                                color: UiTokens.textMuted,
                              ),
                            ),
                          Positioned(
                            left: 4,
                            bottom: 2,
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                              decoration: BoxDecoration(
                                color: isSelected
                                    ? UiTokens.bgAccentSubtle
                                    : UiTokens.bgScrim,
                                borderRadius: BorderRadius.circular(UiTokens.rSm),
                              ),
                              child: Text(
                                '#${th.frameIndex + 1}',
                                style: UiTokens.monoStyle(
                                  fontSize: UiTokens.fsXs,
                                  color: isSelected
                                      ? UiTokens.accentBright
                                      : UiTokens.textPrimary,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSharedVideoTransportDock(
    WorkbenchController c,
    MediaTriageReport? tr,
    bool dualVideoReady,
  ) {
    final zh = c.isZh;
    final totalMs = _masterDurationMs;
    final curMs = _masterPositionMs;
    final progress = totalMs > 0 ? (curMs / totalMs).clamp(0.0, 1.0) : 0.0;
    final scale = MediaQuery.textScalerOf(context).scale(1.0);

    return Container(
      padding: const EdgeInsets.fromLTRB(10, 4, 10, 4),
      decoration: const BoxDecoration(
        color: UiTokens.bgPanel,
        border: Border(top: BorderSide(color: UiTokens.borderSubtle)),
      ),
      child: Column(
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              final compactTransport = constraints.maxWidth < 800 || scale > 1.05;
              return SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: ConstrainedBox(
                  constraints: BoxConstraints(minWidth: constraints.maxWidth),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            key: const Key('btn_step_prev_frame'),
                            tooltip: zh ? '上一帧 (B / ←)' : 'Previous frame (B / Left)',
                            onPressed: () => _stepFrame(-1),
                            icon: const Icon(Icons.skip_previous_outlined, size: 18),
                            visualDensity: VisualDensity.compact,
                          ),
                          Tooltip(
                            message: zh ? '播放 / 暂停 (Space)' : 'Play / Pause (Space)',
                            child: FilledButton.tonalIcon(
                              key: const Key('btn_play_pause'),
                              onPressed: _togglePlayPause,
                              icon: Icon(_playing ? Icons.pause : Icons.play_arrow, size: 17),
                              label: Text(
                                dualVideoReady
                                    ? (_playing
                                        ? (zh ? '同步暂停' : 'Sync Pause')
                                        : (zh ? '同步播放' : 'Sync Play'))
                                    : (_playing ? (zh ? '暂停' : 'Pause') : (zh ? '播放' : 'Play')),
                                style: const TextStyle(fontSize: UiTokens.fsXs),
                              ),
                            ),
                          ),
                          IconButton(
                            key: const Key('btn_step_next_frame'),
                            tooltip: zh ? '下一帧 (F / →)' : 'Next frame (F / Right)',
                            onPressed: () => _stepFrame(1),
                            icon: const Icon(Icons.skip_next_outlined, size: 18),
                            visualDensity: VisualDensity.compact,
                          ),
                          const SizedBox(width: 8),
                          Builder(builder: (_) {
                            final seq = c.activeSequencePreview;
                            if (!dualVideoReady && seq != null) {
                              final fIdx = seq.frameIndexForSec(curMs * 0.001);
                              return ConstrainedBox(
                                constraints: BoxConstraints(
                                  maxWidth: compactTransport ? 220 : 340,
                                ),
                                child: Text(
                                  '#${fIdx + 1}/${seq.frameCount} · ${seq.fileNameAt(fIdx)}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: UiTokens.monoStyle(fontSize: UiTokens.fsXs),
                                ),
                              );
                            }
                            return Text(
                              '${_fmtMs(curMs)} / ${_fmtMs(totalMs)}',
                              style: UiTokens.monoStyle(fontSize: UiTokens.fsXs),
                            );
                          }),
                          if (dualVideoReady) ...[
                            const SizedBox(width: 8),
                            Text(
                              compactTransport
                                  ? (zh ? '● 双路同步' : '● Synced')
                                  : (zh ? '● 共享时间轴双路同步' : '● Shared Timeline Dual-Locked'),
                              style: const TextStyle(
                                fontSize: UiTokens.fsXs,
                                color: UiTokens.success,
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(width: 8),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            key: const Key('btn_set_trim_in'),
                            tooltip: zh
                                ? '设入点 In (I) · 当前 ${c.trimStartSec.toStringAsFixed(1)}s'
                                : 'Set In-point (I) · ${c.trimStartSec.toStringAsFixed(1)}s',
                            onPressed: c.setTrimInAtCurrent,
                            icon: const Icon(Icons.first_page_rounded, size: 17),
                            visualDensity: VisualDensity.compact,
                          ),
                          IconButton(
                            key: const Key('btn_set_trim_out'),
                            tooltip: zh
                                ? '设出点 Out (O) · 当前 ${(c.trimEndSec > 0 ? c.trimEndSec : totalMs / 1000.0).toStringAsFixed(1)}s'
                                : 'Set Out-point (O) · ${(c.trimEndSec > 0 ? c.trimEndSec : totalMs / 1000.0).toStringAsFixed(1)}s',
                            onPressed: c.setTrimOutAtCurrent,
                            icon: const Icon(Icons.last_page_rounded, size: 17),
                            visualDensity: VisualDensity.compact,
                          ),
                          Tooltip(
                            message: zh
                                ? '按当前入出点与 FOV 裁切导出局部视频 MP4'
                                : 'Export trimmed / FOV-cropped MP4 clip',
                            child: OutlinedButton.icon(
                              key: const Key('btn_export_clip_mp4'),
                              onPressed:
                                  (c.exportingClip || c.busy) ? null : _exportQuickClipMp4,
                              icon: c.exportingClip
                                  ? const SizedBox(
                                      width: 12,
                                      height: 12,
                                      child: CircularProgressIndicator(strokeWidth: 1.8),
                                    )
                                  : const Icon(Icons.content_cut, size: 14),
                              label: Text(
                                c.exportingClip
                                    ? (zh ? '导出中' : 'Saving')
                                    : (zh ? '导片段' : 'Clip'),
                                style: const TextStyle(fontSize: UiTokens.fsXs),
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          PopupMenuButton<double>(
                            key: const Key('btn_playback_speed'),
                            tooltip: zh ? '播放倍速' : 'Playback Speed',
                            initialValue: _speed,
                            onSelected: (spd) {
                              setState(() => _speed = spd);
                              _rawPlayer?.setRate(spd);
                              _enhPlayer?.setRate(spd);
                            },
                            itemBuilder: (_) => [
                              for (final spd in const [0.25, 0.5, 1.0, 2.0])
                                PopupMenuItem<double>(
                                  value: spd,
                                  height: 32,
                                  child: Text(
                                    '$spd×',
                                    style: UiTokens.monoStyle(fontSize: UiTokens.fsXs),
                                  ),
                                ),
                            ],
                            child: Container(
                              constraints: const BoxConstraints(minWidth: 56, minHeight: 28),
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                              decoration: BoxDecoration(
                                color: UiTokens.bgElevated,
                                borderRadius: BorderRadius.circular(UiTokens.rMd),
                                border: Border.all(color: UiTokens.borderSubtle),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    '$_speed×',
                                    style: UiTokens.monoStyle(fontSize: UiTokens.fsXs),
                                  ),
                                  const SizedBox(width: 2),
                                  const Icon(
                                    Icons.arrow_drop_down,
                                    size: 16,
                                    color: UiTokens.textSecondary,
                                  ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          FilterChip(
                            selected: _loop,
                            label: Text(
                              zh ? '循环' : 'Loop',
                              style: const TextStyle(fontSize: UiTokens.fsXs),
                            ),
                            visualDensity: VisualDensity.compact,
                            onSelected: (v) {
                              setState(() => _loop = v);
                              final mode = v ? PlaylistMode.single : PlaylistMode.none;
                              _rawPlayer?.setPlaylistMode(mode);
                              _enhPlayer?.setPlaylistMode(mode);
                            },
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
          SizedBox(
            height: 22,
            child: Stack(
              alignment: Alignment.center,
              children: [
                if (tr != null && tr.sharpnessCurve.length >= 2)
                  Positioned.fill(
                    child: CustomPaint(
                      painter: _SharpnessSparklinePainter(tr.sharpnessCurve),
                    ),
                  ),
                if (c.hasCustomTrimRange && totalMs > 0)
                  Positioned.fill(
                    child: IgnorePointer(
                      child: CustomPaint(
                        painter: _TrimSpanOverlayPainter(
                          startNorm: (c.trimStartSec * 1000.0 / totalMs).clamp(0.0, 1.0),
                          endNorm: ((c.trimEndSec > 0 ? c.trimEndSec : totalMs / 1000.0) *
                                  1000.0 /
                                  totalMs)
                              .clamp(0.0, 1.0),
                        ),
                      ),
                    ),
                  ),
                Slider(
                  key: const Key('shared_video_seek_slider'),
                  value: progress,
                  onChanged: (v) {
                    if (totalMs > 0) _seekSharedProgress(v);
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _exportSideBySideMp4(WorkbenchController c) async {
    final zh = c.isZh;
    final loc = await getSaveLocation(
      suggestedName: 'openscopy_compare_${DateTime.now().millisecondsSinceEpoch}.mp4',
      acceptedTypeGroups: [
        XTypeGroup(
          label: zh ? 'MP4 左右对比视频' : 'MP4 Side-by-Side Comparison Video',
          extensions: const ['mp4'],
        ),
      ],
    );
    if (loc == null || loc.path.isEmpty) return;
    final ok = await c.exportSideBySideComparison(loc.path);
    if (mounted) {
      setState(() {
        _exportNotice = ok
            ? (zh ? '对比视频已导出至 ${loc.path}' : 'Exported side-by-side MP4 to ${loc.path}')
            : (zh ? '对比视频导出失败' : 'Failed to export side-by-side MP4');
      });
    }
  }

  Widget _buildOutputActionBar(
    WorkbenchController c,
    PipelineRunResult out,
    AiRecognitionResults aiRes,
  ) {
    final zh = c.isZh;
    final clsCounts = aiRes.classCounts(zh);
    final speciesSeek = aiRes.firstAppearanceSecBySpecies(zh: zh);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: const BoxDecoration(
        color: UiTokens.bgPanel,
        border: Border(top: BorderSide(color: UiTokens.borderSubtle)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxWidth < 980;
          final showSpecies = constraints.maxWidth >= 1120;
          return Row(
            children: [
              Expanded(
                child: Text(
                  _exportNotice.isNotEmpty
                      ? _exportNotice
                      : (clsCounts.isNotEmpty
                          ? '${out.metricsSummary(zh)} · ${clsCounts.entries.map((e) => "${e.key}×${e.value}").join("/")}'
                          : out.metricsSummary(zh)),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: UiTokens.fsXs,
                    fontWeight: FontWeight.w600,
                    color: _exportNotice.isNotEmpty
                        ? UiTokens.success
                        : UiTokens.textSecondary,
                  ),
                ),
              ),
              if (showSpecies && speciesSeek.isNotEmpty) ...[
                for (final e in speciesSeek.entries.take(2))
                  Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: ActionChip(
                      visualDensity: VisualDensity.compact,
                      label: Text(
                        '${e.key} ${e.value.toStringAsFixed(1)}s',
                        style: const TextStyle(fontSize: UiTokens.fsXs),
                      ),
                      onPressed: () => _seekMasterSeconds(e.value),
                    ),
                  ),
              ],
              const SizedBox(width: 8),
              OutlinedButton.icon(
                key: const Key('btn_export_sbs_mp4'),
                onPressed: c.exportingComparison ? null : () => _exportSideBySideMp4(c),
                icon: const Icon(Icons.compare, size: 15),
                label: Text(
                  compact
                      ? (zh ? '导出对比...' : 'Compare MP4')
                      : (zh ? '导出左右对比 MP4...' : 'Export Compare MP4...'),
                  style: const TextStyle(fontSize: UiTokens.fsXs),
                ),
              ),
              const SizedBox(width: 6),
              OutlinedButton.icon(
                onPressed: () => _openExternally(out.primaryOutputPath),
                icon: const Icon(Icons.open_in_new, size: 15),
                label: Text(
                  compact ? (zh ? '打开' : 'Open') : (zh ? '打开成片' : 'Open Video'),
                  style: const TextStyle(fontSize: UiTokens.fsXs),
                ),
              ),
              const SizedBox(width: 6),
              FilledButton.tonalIcon(
                onPressed: () => _openExternally(File(out.primaryOutputPath).parent.path),
                icon: const Icon(Icons.folder_open, size: 15),
                label: Text(
                  compact ? (zh ? '目录' : 'Folder') : (zh ? '输出目录' : 'Open Folder'),
                  style: const TextStyle(fontSize: UiTokens.fsXs),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  static String _fmtMs(int ms) {
    final totalSec = ms / 1000.0;
    final m = (totalSec ~/ 60).toString().padLeft(2, '0');
    final s = (totalSec % 60).toStringAsFixed(2).padLeft(5, '0');
    return '$m:$s';
  }

  void _openExternally(String path) {
    if (Platform.isWindows) {
      Process.run('explorer', [path]);
    } else if (Platform.isMacOS) {
      Process.run('open', [path]);
    } else {
      Process.run('xdg-open', [path]);
    }
  }
}

class _SharpnessSparklinePainter extends CustomPainter {
  _SharpnessSparklinePainter(this.curve);
  final List<double> curve;

  @override
  void paint(Canvas canvas, Size size) {
    if (curve.length < 2) return;
    final path = Path();
    for (var i = 0; i < curve.length; i++) {
      final x = (i / (curve.length - 1)) * size.width;
      final y = size.height - (curve[i].clamp(0.0, 1.0) * (size.height - 6)) - 3;
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    final paint = Paint()
      ..color = const Color(0x6638BDF8)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4;
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _SharpnessSparklinePainter old) => old.curve != curve;
}

class _TrimSpanOverlayPainter extends CustomPainter {
  const _TrimSpanOverlayPainter({required this.startNorm, required this.endNorm});
  final double startNorm;
  final double endNorm;

  @override
  void paint(Canvas canvas, Size size) {
    if (endNorm <= startNorm) return;
    final x1 = startNorm * size.width;
    final x2 = endNorm * size.width;
    final fill = Paint()..color = const Color(0x3838BDF8);
    final edge = Paint()
      ..color = UiTokens.accentBright
      ..strokeWidth = 2.0;
    canvas.drawRect(Rect.fromLTRB(x1, 4, x2, size.height - 4), fill);
    canvas.drawLine(Offset(x1, 2), Offset(x1, size.height - 2), edge);
    canvas.drawLine(Offset(x2, 2), Offset(x2, size.height - 2), edge);
  }

  @override
  bool shouldRepaint(covariant _TrimSpanOverlayPainter old) =>
      old.startNorm != startNorm || old.endNorm != endNorm;
}

class LeftFractionClipper extends CustomClipper<Rect> {
  LeftFractionClipper(this.fraction);
  final double fraction;

  @override
  Rect getClip(Size size) => Rect.fromLTWH(0, 0, size.width * fraction, size.height);

  @override
  bool shouldReclip(covariant LeftFractionClipper oldClipper) =>
      oldClipper.fraction != fraction;
}

class StageCornerTag extends StatelessWidget {
  const StageCornerTag(this.label, {super.key, this.accent = false});
  final String label;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: accent ? UiTokens.bgAccentSubtle : UiTokens.bgScrim,
        borderRadius: BorderRadius.circular(UiTokens.rSm),
        border: accent ? Border.all(color: UiTokens.borderActive) : null,
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: UiTokens.fsXs,
          fontWeight: FontWeight.w600,
          color: accent ? UiTokens.accentBright : UiTokens.textPrimary,
        ),
      ),
    );
  }
}
