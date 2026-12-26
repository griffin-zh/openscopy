import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path/path.dart' as p;

import '../ffi/openscopy_engine.dart';
import '../models/triage_models.dart';
import '../state/live_color_matrix.dart';
import '../state/workbench_controller.dart';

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

  Player? _rawPlayer;
  VideoController? _rawVideoCtrl;
  Player? _enhPlayer;
  VideoController? _enhVideoCtrl;

  String _loadedRawPath = '';
  String _loadedEnhPath = '';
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
  int _shaderSlot = 0;

  bool _playing = false;
  Duration _rawPos = Duration.zero;
  Duration _rawDur = Duration.zero;
  Duration _enhPos = Duration.zero;
  Duration _enhDur = Duration.zero;
  DateTime _lastSyncCheck = DateTime.fromMillisecondsSinceEpoch(0);

  final List<StreamSubscription<dynamic>> _subs = [];

  @override
  void initState() {
    super.initState();
    if (widget.enableEmbeddedVideoPlayer) {
      final rawPl = Player();
      final enhPl = Player();
      _rawPlayer = rawPl;
      _enhPlayer = enhPl;
      _rawVideoCtrl = VideoController(rawPl);
      _enhVideoCtrl = VideoController(enhPl);

      _subs.addAll([
        rawPl.stream.position.listen((d) {
          _rawPos = d;
          if (!widget.controller.canDualCompareVideos && mounted) {
            setState(() {});
            widget.controller.onPlaybackClockTick(d.inMilliseconds * 0.001);
          }
        }),
        rawPl.stream.duration.listen((d) {
          if (mounted) setState(() => _rawDur = d);
        }),
        rawPl.stream.playing.listen((p) {
          if (!widget.controller.canDualCompareVideos && mounted) {
            setState(() => _playing = p);
          }
        }),
        rawPl.stream.error.listen(_onMpvError),
        enhPl.stream.position.listen((d) {
          _enhPos = d;
          if (widget.controller.canDualCompareVideos && mounted) {
            setState(() {});
            widget.controller.onPlaybackClockTick(d.inMilliseconds * 0.001);
            _guardDualSync();
          }
        }),
        enhPl.stream.duration.listen((d) {
          if (mounted) setState(() => _enhDur = d);
        }),
        enhPl.stream.playing.listen((p) {
          if (widget.controller.canDualCompareVideos && mounted) {
            setState(() => _playing = p);
          }
        }),
        enhPl.stream.error.listen(_onMpvError),
      ]);
    }
    widget.controller.addListener(_syncMediaSources);
    _syncMediaSources();
  }

  void _onMpvError(String err) {
    stderr.writeln('media_kit stream error: $err');
    if (mounted && err.trim().isNotEmpty) {
      setState(() => _playerError = err.trim());
    }
  }

  bool get _isDualActive => widget.controller.canDualCompareVideos;

  // Keeps slave (_rawPlayer) locked to master (_enhPlayer) along normalized timeline progress.
  void _guardDualSync() {
    if (!_isDualActive || !_playing) return;
    final now = DateTime.now();
    if (now.difference(_lastSyncCheck).inMilliseconds < 280) return;
    _lastSyncCheck = now;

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

    final rawTarget = widget.controller.originalPlayableVideoPath;
    final enhTarget = widget.controller.enhancedPlayableVideoPath;
    _scheduleLiveShaderSync();
    if (rawTarget == _loadedRawPath && enhTarget == _loadedEnhPath) return;

    if (_playerError.isNotEmpty && mounted) {
      setState(() => _playerError = '');
    }
    if (_exportNotice.isNotEmpty && mounted) {
      setState(() => _exportNotice = '');
    }

    _loadedRawPath = rawTarget;
    _loadedEnhPath = enhTarget;
    // Serialize libmpv open/stop/play calls so rapid clip switching never races on native players.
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
      if (dual) {
        // Mute reference raw stream so dual playback never produces audio echo.
        await rawPl.setVolume(0.0);
        await enhPl.setVolume(100.0);
        if (_disposed || _reopenPending) return;
        // Open players sequentially so both VideoOutputs never race on D3D texture resize.
        await rawPl.open(Media(rawTarget), play: false);
        if (_disposed || _reopenPending) return;
        await enhPl.open(Media(enhTarget), play: false);
        if (_disposed || _reopenPending) return;
        final mode = _loop ? PlaylistMode.single : PlaylistMode.none;
        await Future.wait([
          rawPl.setPlaylistMode(mode),
          enhPl.setPlaylistMode(mode),
          rawPl.setRate(_speed),
          enhPl.setRate(_speed),
        ]);
        if (_disposed || _reopenPending) return;
        await Future.wait([rawPl.play(), enhPl.play()]);
      } else if (rawTarget.isNotEmpty) {
        await enhPl.stop();
        if (_disposed || _reopenPending) return;
        await rawPl.setVolume(100.0);
        await rawPl.open(Media(rawTarget), play: true);
        if (_disposed || _reopenPending) return;
        await rawPl.setPlaylistMode(_loop ? PlaylistMode.single : PlaylistMode.none);
        await rawPl.setRate(_speed);
      } else {
        await Future.wait([rawPl.stop(), enhPl.stop()]);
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

  void _scheduleLiveShaderSync() {
    if (_disposed || _rawPlayer == null || _enhPlayer == null) return;
    _shaderDebounce?.cancel();
    _shaderDebounce = Timer(const Duration(milliseconds: 40), () {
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
        final dual = c.canDualCompareVideos;
        final wantRawSrc = dual ? null : c.liveRawMpvIspShader;
        final wantEnhSrc = dual ? c.liveEnhancedMpvIspDeltaShader : null;

        if (wantRawSrc != _lastRawShaderSrc) {
          final ok = await _applyMpvShader(rawPl, wantRawSrc, 'raw');
          _lastRawShaderSrc = wantRawSrc;
          final nextApplied = ok && wantRawSrc != null;
          if (nextApplied != _rawShaderApplied && mounted) {
            setState(() => _rawShaderApplied = nextApplied);
          } else {
            _rawShaderApplied = nextApplied;
          }
        }
        if (wantEnhSrc != _lastEnhShaderSrc) {
          final ok = await _applyMpvShader(enhPl, wantEnhSrc, 'enh');
          _lastEnhShaderSrc = wantEnhSrc;
          final nextApplied = ok && wantEnhSrc != null;
          if (nextApplied != _enhShaderApplied && mounted) {
            setState(() => _enhShaderApplied = nextApplied);
          } else {
            _enhShaderApplied = nextApplied;
          }
        }
      }
    } finally {
      _shaderSyncInFlight = false;
    }
  }

  Future<bool> _applyMpvShader(Player player, String? glslSource, String tag) async {
    final platform = player.platform;
    if (platform is! NativePlayer) return false;
    try {
      if (glslSource == null) {
        await platform.setProperty('glsl-shaders', '');
        return true;
      }
      final dir = Directory(p.join(widget.controller.workRootDir, 'shaders'));
      dir.createSync(recursive: true);
      // Alternate two filenames so mpv always detects a changed shader path and reloads cleanly.
      final slot = _shaderSlot++ & 1;
      final file = File(p.join(dir.path, 'live_isp_${tag}_$slot.glsl'));
      file.writeAsStringSync(glslSource, flush: true);
      final mpvPath = file.path.replaceAll('\\', '/');
      await platform.command(['change-list', 'glsl-shaders', 'set', mpvPath]);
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
    _shaderDebounce?.cancel();
    widget.controller.removeListener(_syncMediaSources);
    for (final s in _subs) {
      s.cancel();
    }
    _subs.clear();
    // Defer disposal until any in-flight native libmpv call returns.
    if (!_reopenInFlight) {
      _disposePlayersNow();
    }
    super.dispose();
  }

  Future<void> _pauseAll() async {
    if (_disposed) return;
    await Future.wait([
      if (_rawPlayer != null) _rawPlayer!.pause(),
      if (_enhPlayer != null) _enhPlayer!.pause(),
    ]);
  }

  Future<void> _playAll() async {
    if (_disposed) return;
    if (_isDualActive) {
      await Future.wait([
        if (_rawPlayer != null) _rawPlayer!.play(),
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

  Future<void> _enterFrameTuningPreview() async {
    await _pauseAll();
    await widget.controller.refreshPausedFramePreview(switchToFrameCompare: true);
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
    widget.controller.updatePlaybackPositionSec(masterMs * 0.001);
  }

  void _seekMasterSeconds(double sec) {
    final totalMs = _masterDurationMs;
    if (totalMs <= 0) return;
    _seekSharedProgress((sec * 1000.0) / totalMs);
  }

  Future<void> _stepFrame(int deltaFrames) async {
    final seq = widget.controller.activeSequencePreview;
    final fps = (!_isDualActive && seq != null && seq.fps > 0.1)
        ? seq.fps
        : ((widget.controller.triage?.fps ?? 30.0) > 1.0
            ? widget.controller.triage!.fps
            : 30.0);
    final totalMs = _masterDurationMs;
    if (totalMs <= 0) return;
    final curMs = _masterPositionMs;
    final stepMs = (1000.0 / fps * deltaFrames).round();
    final nextMs = (curMs + stepMs).clamp(0, totalMs);
    await _pauseAll();
    _seekSharedProgress(nextMs / totalMs);
  }

  void _seekToSequenceFrame(SequencePreviewBundle seq, int frameIndex) {
    final c = widget.controller;
    if (c.displayMode != ViewportDisplayMode.videoPlayer && c.originalPlayableVideoPath.isNotEmpty) {
      c.setDisplayMode(ViewportDisplayMode.videoPlayer);
    }
    final norm = seq.frameCount > 1 ? frameIndex / (seq.frameCount - 1) : 0.0;
    _seekSharedProgress(norm);
  }

  int get _masterDurationMs {
    if (_isDualActive && _enhDur.inMilliseconds > 0) return _enhDur.inMilliseconds;
    if (_rawDur.inMilliseconds > 0) return _rawDur.inMilliseconds;
    final seq = widget.controller.activeSequencePreview;
    if (seq != null && seq.durationSec > 0.0) return (seq.durationSec * 1000).round();
    final d = widget.controller.triage?.durationSec ?? 0.0;
    return (d * 1000).round();
  }

  int get _masterPositionMs {
    if (_rawPlayer == null) return (widget.controller.playbackPositionSec * 1000).round();
    final raw = _isDualActive ? _enhPos.inMilliseconds : _rawPos.inMilliseconds;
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
    final dualVideoReady = c.canDualCompareVideos;

    var mode = c.displayMode;
    if (mode == ViewportDisplayMode.videoPlayer && !canPlayVideo) {
      mode = ViewportDisplayMode.splitCompare;
    }

    final aiRes = out?.aiResults ?? const AiRecognitionResults();
    final curPosMs = _masterPositionMs.toDouble();
    final activeBoxes = c.showAiOverlay
        ? aiRes.boxesAtMs(curPosMs, isStaticImage: !(out?.isVideoOutput ?? canPlayVideo))
        : const <DetectionBox>[];

    return Column(
      children: [
        // 1. Clean Modality-Aware Viewport Sub-Toolbar (NO 3D Depth Map, NO hidden Still Tabs)
        Container(
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: const BoxDecoration(
            color: Color(0xFF141820),
            border: Border(bottom: BorderSide(color: Color(0xFF262C38))),
          ),
          child: LayoutBuilder(
            builder: (context, constraints) => SingleChildScrollView(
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
                            showSelectedIcon: false,
                            style: const ButtonStyle(visualDensity: VisualDensity.compact),
                            segments: [
                              ButtonSegment(
                                value: VideoCompareLayout.sideBySide,
                                label: Text(
                                  zh ? '双视频并排同步' : 'Side-by-Side Sync',
                                  style: const TextStyle(fontSize: 12),
                                ),
                              ),
                              ButtonSegment(
                                value: VideoCompareLayout.splitWipe,
                                label: Text(
                                  zh ? '滑动分割同步' : 'Split-Wipe Sync',
                                  style: const TextStyle(fontSize: 12),
                                ),
                              ),
                              ButtonSegment(
                                value: VideoCompareLayout.singleEnhanced,
                                label: Text(
                                  zh ? '仅播成片' : 'Result Only',
                                  style: const TextStyle(fontSize: 12),
                                ),
                              ),
                              ButtonSegment(
                                value: VideoCompareLayout.singleOriginal,
                                label: Text(
                                  zh ? '仅播原片' : 'Original Only',
                                  style: const TextStyle(fontSize: 12),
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
                                    ? (zh
                                        ? '图像序列（共 ${seq.frameCount} 帧 · 第 ${curSeqFrame + 1} 帧 · ${seq.fileNameAt(curSeqFrame)}）'
                                        : 'Image Sequence (${seq.frameCount} frames · #${curSeqFrame + 1} · ${seq.fileNameAt(curSeqFrame)})')
                                    : (zh
                                        ? '图像序列单帧 Micro-ISP 对比（第 ${curSeqFrame + 1} / ${seq.frameCount} 帧）'
                                        : 'Sequence Frame Micro-ISP Compare (#${curSeqFrame + 1} / ${seq.frameCount})'))
                                : (c.isActiveImageSequence
                                    ? (c.sequencePreviewLoading
                                        ? (zh
                                            ? '图像序列（正在生成逐帧播放流与缩略图条...）'
                                            : 'Image Sequence (building playback stream & filmstrip...)')
                                        : (zh ? '图像序列预览' : 'Image Sequence Preview'))
                                    : (mode == ViewportDisplayMode.videoPlayer
                                        ? (zh ? '原视频实时预览' : 'Live Original Video Preview')
                                        : (zh
                                            ? '单帧 Micro-ISP 调色对比预览'
                                            : 'Single-Frame Micro-ISP A/B Preview')));
                            final accent = seq != null;
                            return Container(
                              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                              decoration: BoxDecoration(
                                color: accent
                                    ? const Color(0xFF102A3D)
                                    : const Color(0xFF19212E),
                                borderRadius: BorderRadius.circular(4),
                                border: Border.all(
                                  color: accent
                                      ? const Color(0xFF0284C7)
                                      : const Color(0xFF2A3648),
                                ),
                              ),
                              child: Text(
                                badgeText,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: accent
                                      ? const Color(0xFFBAE6FD)
                                      : const Color(0xFFCBD5E1),
                                ),
                              ),
                            );
                          }),
                          const SizedBox(width: 8),
                        ],
                        if (canPlayVideo)
                          mode == ViewportDisplayMode.splitCompare
                              ? FilledButton.tonalIcon(
                                  key: const Key('btn_return_video'),
                                  onPressed: () {
                                    c.setDisplayMode(ViewportDisplayMode.videoPlayer);
                                    _playAll();
                                  },
                                  style: FilledButton.styleFrom(
                                    padding:
                                        const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                    minimumSize: Size.zero,
                                  ),
                                  icon: const Icon(Icons.play_circle_outline, size: 15),
                                  label: Text(
                                    zh ? '返回视频播放' : 'Back to Video',
                                    style: const TextStyle(fontSize: 12),
                                  ),
                                )
                              : OutlinedButton.icon(
                                  key: const Key('btn_frame_ab_preview'),
                                  onPressed: _enterFrameTuningPreview,
                                  style: OutlinedButton.styleFrom(
                                    padding:
                                        const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                    minimumSize: Size.zero,
                                  ),
                                  icon: const Icon(Icons.tune, size: 14),
                                  label: Text(
                                    zh ? '当前帧调色 A/B 预览' : 'Frame Grading A/B',
                                    style: const TextStyle(fontSize: 12),
                                  ),
                                ),
                      ],
                    ),
                    const SizedBox(width: 10),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (c.hasStaticResultOutput) ...[
                          FilledButton.tonalIcon(
                            key: const Key('btn_reopen_static_modal'),
                            onPressed: c.openStaticResultModal,
                            style: FilledButton.styleFrom(
                              backgroundColor: const Color(0xFF123047),
                              foregroundColor: const Color(0xFF7DD3FC),
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                              minimumSize: Size.zero,
                            ),
                            icon: const Icon(Icons.layers_outlined, size: 15),
                            label: Text(
                              zh ? '查看全焦面成片弹窗 ↗' : 'View Stacked Still ↗',
                              style: const TextStyle(fontSize: 12),
                            ),
                          ),
                          const SizedBox(width: 8),
                        ],
                        FilterChip(
                          key: const Key('btn_toggle_ruler'),
                          selected: c.rulerActive,
                          label: Text(
                            zh ? '画布标尺' : 'Canvas Ruler',
                            style: const TextStyle(fontSize: 12),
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
                                ? (zh
                                    ? '实时ROI (${snap.provider}${cnt > 0 ? " · $cnt" : ""})'
                                    : 'Live ROI (${snap.provider}${cnt > 0 ? " · $cnt" : ""})')
                                : (zh ? '实时AI画框' : 'Live AI Boxes');
                            return FilterChip(
                              key: const Key('btn_toggle_ai_overlay'),
                              selected: c.showAiOverlay,
                              label: Text(badge, style: const TextStyle(fontSize: 12)),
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
            ),
          ),
        ),

        // 2. Main Media Canvas
        Expanded(
          child: Container(
            color: const Color(0xFF080A0D),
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
                  RulerOverlayWidget(
                    controller: c,
                    onCalibrate: () => widget.onCalibrateFromRuler(c.rulerDistancePx),
                  ),
              ],
            ),
          ),
        ),

        // 2.5 Clickable thumbnail filmstrip for multi-frame image sequences
        if (c.activeSequencePreview != null && c.activeSequencePreview!.thumbs.isNotEmpty)
          _buildSequenceFilmstrip(
            c.activeSequencePreview!,
            c.activeSequencePreview!.frameIndexForSec(curPosMs * 0.001),
            zh,
          ),

        // 3. Shared Video Transport Dock (controls single or synchronized dual video players)
        if (canPlayVideo) _buildSharedVideoTransportDock(c, tr, aiRes, dualVideoReady),

        // 4. Video Output Summary & Export Action Bar (for video outputs; static outputs use popup modal)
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
      if (_rawVideoCtrl != null && _enhVideoCtrl != null) {
        return Stack(
          fit: StackFit.expand,
          children: [
            _buildVideoLayout(c, dualVideoReady, activeBoxes),
            if (_playerError.isNotEmpty)
              Positioned(
                left: 12,
                right: 12,
                bottom: 12,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: const Color(0xD9451A1A),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    zh ? '播放器异常：$_playerError' : 'Player error: $_playerError',
                    style: const TextStyle(fontSize: 12, color: Color(0xFFFECACA)),
                  ),
                ),
              ),
          ],
        );
      }

      // Headless widget-test fallback when embedded native Direct3D mpv texture is disabled.
      final label = dualVideoReady
          ? (zh
              ? '双视频共享进度条同步对比就绪 (${c.videoCompareLayout.name})'
              : 'Dual-video synchronized comparison ready (${c.videoCompareLayout.name})')
          : (zh
              ? '视频源已就绪：${p.basename(c.originalPlayableVideoPath)}'
              : 'Video ready: ${p.basename(c.originalPlayableVideoPath)}');
      final testMatrix =
          (dualVideoReady ? c.liveEnhancedVideoDeltaMatrix : c.liveRawVideoColorMatrix) ??
              kIdentityColorMatrix;
      return Stack(
        fit: StackFit.expand,
        children: [
          ColorFiltered(
            key: const Key('live_video_color_filter'),
            colorFilter: ColorFilter.matrix(testMatrix),
            child: Center(
              child: Text(label, style: const TextStyle(fontSize: 13, color: Color(0xFF9AA3B2))),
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
                      mediaHeight: snap.videoHeight > 0 ? snap.videoHeight : c.activeImageHeight,
                      zh: zh,
                    ),
                  ),
                );
              },
            ),
        ],
      );
    }

    if (!hasBefore && !hasAfter) {
      return Center(
        child: Text(
          zh ? '暂无可显示预览帧' : 'No preview frame available',
          style: const TextStyle(fontSize: 13, color: Color(0xFF8B95A5)),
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
                zh: zh,
              ),
            ),
          );
        },
      );
    }

    // Avoid double-grading when mpv GPU GLSL shader already executes full 6-stage Micro-ISP.
    final rawMatrix = (!dualVideoReady && !_rawShaderApplied ? c.liveRawVideoColorMatrix : null) ??
        kIdentityColorMatrix;
    final enhMatrix =
        (!_enhShaderApplied ? c.liveEnhancedVideoDeltaMatrix : null) ?? kIdentityColorMatrix;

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

    Widget enhViewWithBoxes() => Stack(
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
            if (activeBoxes.isNotEmpty)
              IgnorePointer(
                child: CustomPaint(
                  painter: AiBoxesOverlayPainter(
                    boxes: activeBoxes,
                    mediaWidth: c.lastOutput?.outputWidth ?? c.activeImageWidth,
                    mediaHeight: c.lastOutput?.outputHeight ?? c.activeImageHeight,
                    zh: zh,
                  ),
                ),
              )
            else if (!(c.lastOutput?.eyepieceCropped ?? false))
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
              child: StageCornerTag(zh ? '增强成片视频' : 'Enhanced Video', accent: true),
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
            final dividerX = (w * _split).clamp(24.0, math.max(24.0, w - 24.0));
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
                  enhViewWithBoxes(),
                  ClipRect(
                    clipper: LeftFractionClipper(_split),
                    child: rawView(),
                  ),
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
                    child: StageCornerTag(
                      zh ? 'B · 增强成片（同步播放）' : 'B · Enhanced Result (Synced)',
                      accent: true,
                    ),
                  ),
                  Positioned(
                    left: dividerX - 1,
                    top: 0,
                    bottom: 0,
                    child: Container(width: 2, color: const Color(0xFF38BDF8)),
                  ),
                  Positioned(
                    left: dividerX - 15,
                    top: constraints.maxHeight / 2 - 15,
                    child: Container(
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(
                        color: const Color(0xFF0E141C),
                        shape: BoxShape.circle,
                        border: Border.all(color: const Color(0xFF38BDF8), width: 1.8),
                      ),
                      child: const Icon(Icons.compare_arrows, size: 16, color: Color(0xFF38BDF8)),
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
                    left: 10,
                    top: 10,
                    child: StageCornerTag(
                      c.isActiveImageSequence
                          ? (zh ? 'A · 原始图像序列' : 'A · Original Sequence')
                          : (zh ? 'A · 原视频' : 'A · Original'),
                    ),
                  ),
                ],
              ),
            ),
            Container(width: 2, color: const Color(0xFF263244)),
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  enhViewWithBoxes(),
                  Positioned(
                    left: 10,
                    top: 10,
                    child: StageCornerTag(
                      zh ? 'B · 增强成片视频' : 'B · Enhanced Video',
                      accent: true,
                    ),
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
        final dividerX = (w * _split).clamp(24.0, math.max(24.0, w - 24.0));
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
                child: Container(width: 2, color: const Color(0xFF38BDF8)),
              ),
              Positioned(
                left: dividerX - 15,
                top: constraints.maxHeight / 2 - 15,
                child: Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    color: const Color(0xFF0E141C),
                    shape: BoxShape.circle,
                    border: Border.all(color: const Color(0xFF38BDF8), width: 1.8),
                  ),
                  child: const Icon(Icons.compare_arrows, size: 16, color: Color(0xFF38BDF8)),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildSequenceFilmstrip(SequencePreviewBundle seq, int curFrame, bool zh) {
    // Highlight the sampled thumbnail nearest to the active playback frame.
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
      height: 78,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: const BoxDecoration(
        color: Color(0xFF10141B),
        border: Border(top: BorderSide(color: Color(0xFF262C38))),
      ),
      child: Row(
        children: [
          Container(
            width: 96,
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
            decoration: BoxDecoration(
              color: const Color(0xFF161D28),
              borderRadius: BorderRadius.circular(5),
              border: Border.all(color: const Color(0xFF283446)),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.burst_mode_outlined, size: 13, color: Color(0xFF38BDF8)),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        zh ? '序列胶片' : 'Filmstrip',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  zh ? '${seq.frameCount}帧 · 点选跳帧' : '${seq.frameCount}f · tap to seek',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 10.5, color: Color(0xFF94A3B8)),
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
                return InkWell(
                  key: Key('seq_thumb_${th.frameIndex}'),
                  borderRadius: BorderRadius.circular(4),
                  onTap: () => _seekToSequenceFrame(seq, th.frameIndex),
                  child: Container(
                    width: 86,
                    decoration: BoxDecoration(
                      color: const Color(0xFF181E29),
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(
                        color: isSelected ? const Color(0xFF38BDF8) : const Color(0xFF2A3242),
                        width: isSelected ? 1.8 : 1.0,
                      ),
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
                            child: Icon(Icons.image_outlined, size: 18, color: Color(0xFF64748B)),
                          ),
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1.5),
                            color: isSelected
                                ? const Color(0xD90284C7)
                                : const Color(0xBF0B0E14),
                            child: Text(
                              '#${th.frameIndex + 1} ${th.fileName}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 10,
                                fontFamily: 'Consolas',
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ),
                      ],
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
    AiRecognitionResults aiRes,
    bool dualVideoReady,
  ) {
    final zh = c.isZh;
    final totalMs = _masterDurationMs;
    final curMs = _masterPositionMs;
    final progress = totalMs > 0 ? (curMs / totalMs).clamp(0.0, 1.0) : 0.0;
    final speciesSeek = aiRes.firstAppearanceSecBySpecies(zh: zh);

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      decoration: const BoxDecoration(
        color: Color(0xFF141820),
        border: Border(top: BorderSide(color: Color(0xFF262C38))),
      ),
      child: Column(
        children: [
          LayoutBuilder(
            builder: (context, constraints) => SingleChildScrollView(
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
                          tooltip: zh ? '上一帧（同步步进）' : 'Previous frame (synced step)',
                          onPressed: () => _stepFrame(-1),
                          icon: const Icon(Icons.skip_previous_outlined, size: 19),
                          visualDensity: VisualDensity.compact,
                        ),
                        FilledButton.tonalIcon(
                          key: const Key('btn_play_pause'),
                          onPressed: _togglePlayPause,
                          icon: Icon(_playing ? Icons.pause : Icons.play_arrow, size: 18),
                          label: Text(
                            dualVideoReady
                                ? (_playing
                                    ? (zh ? '同步暂停' : 'Sync Pause')
                                    : (zh ? '同步播放' : 'Sync Play'))
                                : (_playing ? (zh ? '暂停' : 'Pause') : (zh ? '播放' : 'Play')),
                            style: const TextStyle(fontSize: 12.5),
                          ),
                        ),
                        IconButton(
                          tooltip: zh ? '下一帧（同步步进）' : 'Next frame (synced step)',
                          onPressed: () => _stepFrame(1),
                          icon: const Icon(Icons.skip_next_outlined, size: 19),
                          visualDensity: VisualDensity.compact,
                        ),
                        const SizedBox(width: 8),
                        Builder(builder: (_) {
                          final seq = c.activeSequencePreview;
                          final label = (!dualVideoReady && seq != null)
                              ? (zh
                                  ? '第 ${seq.frameIndexForSec(curMs * 0.001) + 1} / ${seq.frameCount} 帧 · ${seq.fileNameAt(seq.frameIndexForSec(curMs * 0.001))}'
                                  : 'Frame ${seq.frameIndexForSec(curMs * 0.001) + 1} / ${seq.frameCount} · ${seq.fileNameAt(seq.frameIndexForSec(curMs * 0.001))}')
                              : '${_fmtMs(curMs)} / ${_fmtMs(totalMs)}';
                          return Text(
                            label,
                            style: const TextStyle(fontSize: 12.5, fontFamily: 'Consolas'),
                          );
                        }),
                        if (dualVideoReady) ...[
                          const SizedBox(width: 10),
                          Text(
                            zh ? '● 共享时间轴双路同步' : '● Shared Timeline Dual-Locked',
                            style: const TextStyle(fontSize: 12, color: Color(0xFF4ADE80)),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(width: 10),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final spd in const [0.25, 0.5, 1.0, 2.0])
                          Padding(
                            padding: const EdgeInsets.only(left: 4),
                            child: ChoiceChip(
                              label: Text('$spd×', style: const TextStyle(fontSize: 12)),
                              selected: _speed == spd,
                              visualDensity: VisualDensity.compact,
                              onSelected: (_) {
                                setState(() => _speed = spd);
                                _rawPlayer?.setRate(spd);
                                _enhPlayer?.setRate(spd);
                              },
                            ),
                          ),
                        const SizedBox(width: 6),
                        FilterChip(
                          selected: _loop,
                          label: Text(
                            zh ? '循环' : 'Loop',
                            style: const TextStyle(fontSize: 12),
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
            ),
          ),
          const SizedBox(height: 4),
          SizedBox(
            height: 28,
            child: Stack(
              alignment: Alignment.center,
              children: [
                if (tr != null && tr.sharpnessCurve.length >= 2)
                  Positioned.fill(
                    child: CustomPaint(
                      painter: _SharpnessSparklinePainter(tr.sharpnessCurve),
                    ),
                  ),
                SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 3,
                    overlayShape: const RoundSliderOverlayShape(overlayRadius: 10),
                    thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                  ),
                  child: Slider(
                    key: const Key('shared_video_seek_slider'),
                    value: progress,
                    onChanged: (v) {
                      if (totalMs > 0) _seekSharedProgress(v);
                    },
                  ),
                ),
              ],
            ),
          ),
          if (speciesSeek.isNotEmpty)
            Align(
              alignment: Alignment.centerLeft,
              child: Wrap(
                spacing: 6,
                runSpacing: 4,
                children: speciesSeek.entries
                    .map(
                      (e) => ActionChip(
                        visualDensity: VisualDensity.compact,
                        label: Text(
                          '${e.key} (${e.value.toStringAsFixed(1)}s)',
                          style: const TextStyle(fontSize: 12),
                        ),
                        onPressed: () => _seekMasterSeconds(e.value),
                      ),
                    )
                    .toList(),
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
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: const BoxDecoration(
        color: Color(0xFF11151C),
        border: Border(top: BorderSide(color: Color(0xFF262C38))),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  out.metricsSummary(zh),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                ),
                if (_exportNotice.isNotEmpty)
                  Text(
                    _exportNotice,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, color: Color(0xFF4ADE80)),
                  )
                else if (clsCounts.isNotEmpty)
                  Text(
                    zh
                        ? '检出物种统计：${clsCounts.entries.map((e) => "${e.key}×${e.value}").join(" · ")}'
                        : 'Detected specimens: ${clsCounts.entries.map((e) => "${e.key}x${e.value}").join(" · ")}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, color: Color(0xFF7DD3FC)),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          OutlinedButton.icon(
            key: const Key('btn_export_sbs_mp4'),
            onPressed: c.exportingComparison ? null : () => _exportSideBySideMp4(c),
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              minimumSize: Size.zero,
            ),
            icon: const Icon(Icons.compare, size: 15),
            label: Text(
              zh ? '导出左右对比 MP4...' : 'Export Compare MP4...',
              style: const TextStyle(fontSize: 12),
            ),
          ),
          const SizedBox(width: 6),
          OutlinedButton.icon(
            onPressed: () => _openExternally(out.primaryOutputPath),
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              minimumSize: Size.zero,
            ),
            icon: const Icon(Icons.open_in_new, size: 15),
            label: Text(
              zh ? '打开成片视频' : 'Open Video',
              style: const TextStyle(fontSize: 12),
            ),
          ),
          const SizedBox(width: 6),
          FilledButton.tonalIcon(
            onPressed: () => _openExternally(File(out.primaryOutputPath).parent.path),
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              minimumSize: Size.zero,
            ),
            icon: const Icon(Icons.folder_open, size: 15),
            label: Text(
              zh ? '输出目录' : 'Open Folder',
              style: const TextStyle(fontSize: 12),
            ),
          ),
        ],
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

class RulerOverlayWidget extends StatelessWidget {
  const RulerOverlayWidget({super.key, required this.controller, required this.onCalibrate});

  final WorkbenchController controller;
  final VoidCallback onCalibrate;

  @override
  Widget build(BuildContext context) {
    final zh = controller.isZh;
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = math.max(1.0, constraints.maxWidth);
        final h = math.max(1.0, constraints.maxHeight);
        final aNorm = controller.rulerStartNorm ?? const Offset(0.3, 0.5);
        final bNorm = controller.rulerEndNorm ?? const Offset(0.7, 0.5);
        final aPx = Offset(aNorm.dx * w, aNorm.dy * h);
        final bPx = Offset(bNorm.dx * w, bNorm.dy * h);
        final mid = Offset((aPx.dx + bPx.dx) * 0.5, (aPx.dy + bPx.dy) * 0.5);
        final distPx = controller.rulerDistancePx;
        final distUm = controller.rulerDistanceUm;
        final isCal = controller.activeProfile.isCalibrated;

        return GestureDetector(
          behavior: HitTestBehavior.translucent,
          onPanStart: (d) {
            final pNorm = Offset((d.localPosition.dx / w).clamp(0.0, 1.0),
                (d.localPosition.dy / h).clamp(0.0, 1.0));
            controller.setRulerPoints(pNorm, pNorm);
          },
          onPanUpdate: (d) {
            final start = controller.rulerStartNorm ?? const Offset(0.3, 0.5);
            final endNorm = Offset((d.localPosition.dx / w).clamp(0.0, 1.0),
                (d.localPosition.dy / h).clamp(0.0, 1.0));
            controller.setRulerPoints(start, endNorm);
          },
          child: Stack(
            children: [
              Positioned.fill(
                child: CustomPaint(painter: _RulerLinePainter(aPx, bPx)),
              ),
              Positioned(
                left: (mid.dx - 110).clamp(8.0, math.max(8.0, w - 240)),
                top: (mid.dy + 12).clamp(8.0, math.max(8.0, h - 46)),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: const Color(0xEB0E151F),
                    borderRadius: BorderRadius.circular(5),
                    border: Border.all(color: const Color(0xFF38BDF8)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        isCal
                            ? (zh
                                ? '实测：${distUm.toStringAsFixed(1)} µm (${distPx.toStringAsFixed(1)} px)'
                                : 'Measured: ${distUm.toStringAsFixed(1)} µm (${distPx.toStringAsFixed(1)} px)')
                            : (zh
                                ? '线段：${distPx.toStringAsFixed(1)} px'
                                : 'Segment: ${distPx.toStringAsFixed(1)} px'),
                        style: const TextStyle(
                          fontSize: 12,
                          fontFamily: 'Consolas',
                          color: Color(0xFFE0F2FE),
                        ),
                      ),
                      const SizedBox(width: 8),
                      InkWell(
                        key: const Key('btn_calibrate_from_ruler'),
                        onTap: distPx > 1.0 ? onCalibrate : null,
                        child: Text(
                          isCal
                              ? (zh ? '重标定' : 'Recalibrate')
                              : (zh ? '输入已知 µm 标定 →' : 'Calibrate known µm →'),
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF38BDF8),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _RulerLinePainter extends CustomPainter {
  _RulerLinePainter(this.a, this.b);
  final Offset a;
  final Offset b;

  @override
  void paint(Canvas canvas, Size size) {
    final linePaint = Paint()
      ..color = const Color(0xFF38BDF8)
      ..strokeWidth = 2.0;
    final fillPaint = Paint()..color = const Color(0xFF090D14);
    canvas.drawLine(a, b, linePaint);
    for (final pt in [a, b]) {
      canvas.drawCircle(pt, 5.5, fillPaint);
      canvas.drawCircle(pt, 5.5, linePaint);
    }
  }

  @override
  bool shouldRepaint(covariant _RulerLinePainter old) => old.a != a || old.b != b;
}

class AiBoxesOverlayPainter extends CustomPainter {
  AiBoxesOverlayPainter({
    required this.boxes,
    this.mediaWidth = 0,
    this.mediaHeight = 0,
    this.zh = true,
  });

  final List<DetectionBox> boxes;
  final int mediaWidth;
  final int mediaHeight;
  final bool zh;

  @override
  void paint(Canvas canvas, Size size) {
    if (boxes.isEmpty || size.width <= 1 || size.height <= 1) return;

    // Project [0,1] normalized coordinates onto the exact BoxFit.contain destination rectangle.
    Rect dstRect = Offset.zero & size;
    if (mediaWidth > 0 && mediaHeight > 0) {
      final fitted = applyBoxFit(
        BoxFit.contain,
        Size(mediaWidth.toDouble(), mediaHeight.toDouble()),
        size,
      );
      dstRect = Alignment.center.inscribe(fitted.destination, Offset.zero & size);
    }

    final boxPaint = Paint()
      ..color = const Color(0xFF34D399)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0;
    final tagBg = Paint()..color = const Color(0xDD064E3B);

    for (final b in boxes) {
      final rect = Rect.fromLTRB(
        dstRect.left + b.x1Norm * dstRect.width,
        dstRect.top + b.y1Norm * dstRect.height,
        dstRect.left + b.x2Norm * dstRect.width,
        dstRect.top + b.y2Norm * dstRect.height,
      );
      canvas.drawRect(rect, boxPaint);
      final label =
          '${b.trackId > 0 ? "#${b.trackId} " : ""}${b.displayLabel(zh)} ${(b.conf * 100).toStringAsFixed(0)}%'
          '${b.sizeUm > 0 ? " · ${b.sizeUm.toStringAsFixed(0)}µm" : ""}';
      final tp = TextPainter(
        text: TextSpan(
          text: label,
          style:
              const TextStyle(fontSize: 12, color: Color(0xFFD1FAE5), fontWeight: FontWeight.w600),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final bgRect = Rect.fromLTWH(
        rect.left,
        math.max(dstRect.top, rect.top - tp.height - 4),
        tp.width + 8,
        tp.height + 4,
      );
      canvas.drawRect(bgRect, tagBg);
      tp.paint(canvas, Offset(bgRect.left + 4, bgRect.top + 2));
    }
  }

  @override
  bool shouldRepaint(covariant AiBoxesOverlayPainter old) =>
      old.boxes != boxes ||
      old.mediaWidth != mediaWidth ||
      old.mediaHeight != mediaHeight ||
      old.zh != zh;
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

class LeftFractionClipper extends CustomClipper<Rect> {
  LeftFractionClipper(this.fraction);
  final double fraction;

  @override
  Rect getClip(Size size) => Rect.fromLTWH(0, 0, size.width * fraction, size.height);

  @override
  bool shouldReclip(covariant LeftFractionClipper oldClipper) => oldClipper.fraction != fraction;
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
        color: accent ? const Color(0xD90E293B) : const Color(0xD910151C),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: accent ? const Color(0xFF0284C7) : const Color(0xFF334155)),
      ),
      child: Text(label, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
    );
  }
}
