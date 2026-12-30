import 'package:material_ui/material_ui.dart';

import '../ffi/openscopy_engine.dart';
import '../state/workbench_controller.dart';
import '../theme/ui_tokens.dart';
import 'home_playbook_view.dart';
import 'metrology_overlay.dart';
import 'render_progress_card.dart';

const List<Color> _kWbTempGradient = [
  Color(0xFF38BDF8),
  Color(0xFFCBD5E1),
  Color(0xFFF59E0B),
];

const List<Color> _kWbTintGradient = [
  Color(0xFF34D399),
  Color(0xFFCBD5E1),
  Color(0xFFE879F9),
];

String _fmtSignedInt(double v) {
  final r = v.round();
  return r > 0 ? '+$r' : '$r';
}

class ProPipelineNodeStrip extends StatelessWidget {
  const ProPipelineNodeStrip({super.key, required this.controller});

  final WorkbenchController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final zh = c.isZh;
    final reconShort = switch (c.stage2ReconMode) {
      1 => zh ? '稳像' : 'Stab',
      2 => zh ? '堆叠' : 'Stack',
      3 => zh ? '延时' : 'TL',
      _ => null,
    };
    final scale = MediaQuery.textScalerOf(context).scale(1.0);

    return Container(
      key: const Key('pro_pipeline_node_strip'),
      height: 38,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: const BoxDecoration(
        color: UiTokens.bgPanel,
        border: Border(bottom: BorderSide(color: UiTokens.borderSubtle)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final showSubtitles = constraints.maxWidth >= 1160 && scale <= 1.05;
          return Row(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      _NodeChip(
                        key: const Key('pro_node_01'),
                        numLabel: '01',
                        icon: Icons.crop_free,
                        title: zh ? '裁切' : 'Crop',
                        subtitle: showSubtitles
                            ? (c.hasManualCrop
                                ? 'FOV'
                                : (c.stage1AutoCrop ? (zh ? '去黑圈' : 'Auto') : null))
                            : null,
                        selected: c.activeProNode == ProPipelineNode.cropTrim,
                        enabled: c.hasManualCrop ||
                            c.stage1AutoCrop ||
                            c.trimStartSec > 0 ||
                            c.trimEndSec > 0,
                        zh: zh,
                        onTap: () => c.setActiveProNode(ProPipelineNode.cropTrim),
                      ),
                      const _NodeArrow(),
                      _NodeChip(
                        key: const Key('pro_node_02'),
                        numLabel: '02',
                        icon: Icons.layers,
                        title: zh ? '时空' : 'Recon',
                        subtitle: showSubtitles ? reconShort : null,
                        selected: c.activeProNode == ProPipelineNode.spatioTemporal,
                        enabled: c.stage2ReconMode != 0,
                        zh: zh,
                        onTap: () => c.setActiveProNode(ProPipelineNode.spatioTemporal),
                      ),
                      const _NodeArrow(),
                      _NodeChip(
                        key: const Key('pro_node_03'),
                        numLabel: '03',
                        icon: Icons.auto_awesome,
                        title: zh ? '调色' : 'Micro-ISP',
                        subtitle: showSubtitles && c.stage3aEnableIsp
                            ? _shortPresetName(c.enhancePreset, zh)
                            : null,
                        selected: c.activeProNode == ProPipelineNode.microIsp,
                        enabled: c.stage3aEnableIsp,
                        zh: zh,
                        onTap: () => c.setActiveProNode(ProPipelineNode.microIsp),
                        onToggleBypass: () => c.updateInstantIspConfig(
                          enableIsp: !c.stage3aEnableIsp,
                          switchToFrameCompare: c.displayMode != ViewportDisplayMode.videoPlayer,
                        ),
                      ),
                      const _NodeArrow(),
                      _NodeChip(
                        key: const Key('pro_node_04'),
                        numLabel: '04',
                        icon: Icons.center_focus_strong,
                        title: zh ? 'AI·标尺' : 'AI & Scale',
                        subtitle: showSubtitles && c.activeProfile.isCalibrated
                            ? c.activeProfile.objectiveLabel
                            : null,
                        selected: c.activeProNode == ProPipelineNode.aiMetrology,
                        enabled: c.stage3bEnableAi || c.activeProfile.isCalibrated,
                        zh: zh,
                        onTap: () => c.setActiveProNode(ProPipelineNode.aiMetrology),
                      ),
                    ],
                  ),
                ),
              ),
              if (c.busy) ...[
                const SizedBox(width: 8),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 200),
                  child: Container(
                    key: const Key('pro_strip_rendering_badge'),
                    height: 30,
                    padding: const EdgeInsets.only(left: 8, right: 2),
                    decoration: BoxDecoration(
                      color: c.renderCancelling
                          ? UiTokens.bgDangerSubtle
                          : UiTokens.bgAccentSubtle,
                      borderRadius: BorderRadius.circular(UiTokens.rMd),
                      border: Border.all(
                        color: c.renderCancelling
                            ? UiTokens.borderDanger
                            : UiTokens.borderActive,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: 12,
                          height: 12,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: c.renderCancelling ? UiTokens.danger : UiTokens.accent,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: InkWell(
                            onTap: c.isActiveClipRendering ? null : c.focusRenderingClip,
                            child: Text(
                              c.renderCancelling
                                  ? (zh ? '取消中…' : 'Aborting...')
                                  : '${(c.renderProgress * 100).round()}%',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: UiTokens.monoStyle(fontSize: UiTokens.fsXs),
                            ),
                          ),
                        ),
                        Semantics(
                          button: true,
                          label: zh ? '强制取消后台出片' : 'Cancel background pipeline',
                          child: Tooltip(
                            message: zh ? '强制取消后台出片' : 'Cancel background pipeline',
                            child: InkWell(
                              key: const Key('btn_pro_strip_cancel_pipeline'),
                              borderRadius: BorderRadius.circular(UiTokens.rSm),
                              onTap: c.renderCancelling
                                  ? null
                                  : () => showConfirmCancelPipelineDialog(context, c),
                              child: const SizedBox(
                                width: 28,
                                height: 28,
                                child: Center(
                                  child: Icon(
                                    Icons.close_rounded,
                                    size: 16,
                                    color: UiTokens.danger,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}

String _shortPresetName(int preset, bool zh) => switch (preset) {
      0 => zh ? '原片' : 'Neutral',
      2 => zh ? '浮雕' : 'Relief',
      3 => zh ? '暗场' : 'Dark',
      4 => zh ? '莱因' : 'Rhein',
      5 => zh ? '荧光' : 'GFP',
      _ => zh ? '明场' : 'Bright',
    };

class _NodeArrow extends StatelessWidget {
  const _NodeArrow();

  @override
  Widget build(BuildContext context) {
    return const Padding(
      padding: EdgeInsets.symmetric(horizontal: 4),
      child: Icon(Icons.arrow_forward_rounded, size: 13, color: UiTokens.textMuted),
    );
  }
}

class _NodeChip extends StatelessWidget {
  const _NodeChip({
    super.key,
    required this.numLabel,
    required this.icon,
    required this.title,
    this.subtitle,
    required this.selected,
    required this.enabled,
    required this.zh,
    required this.onTap,
    this.onToggleBypass,
  });

  final String numLabel;
  final IconData icon;
  final String title;
  final String? subtitle;
  final bool selected;
  final bool enabled;
  final bool zh;
  final VoidCallback onTap;
  final VoidCallback? onToggleBypass;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(UiTokens.rMd),
      child: Container(
        constraints: const BoxConstraints(minHeight: 28),
        padding: EdgeInsets.only(left: 8, right: onToggleBypass != null ? 2 : 8),
        decoration: BoxDecoration(
          color: selected ? UiTokens.bgAccentSubtle : UiTokens.bgElevated,
          borderRadius: BorderRadius.circular(UiTokens.rMd),
          border: selected ? Border.all(color: UiTokens.borderActive) : null,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              numLabel,
              style: UiTokens.monoStyle(
                fontSize: UiTokens.fsXs,
                fontWeight: FontWeight.w700,
                color: enabled ? UiTokens.accentBright : UiTokens.textMuted,
              ),
            ),
            const SizedBox(width: 5),
            Icon(
              icon,
              size: 14,
              color: enabled ? UiTokens.accent : UiTokens.textMuted,
            ),
            const SizedBox(width: 4),
            Text(
              title,
              style: const TextStyle(fontSize: UiTokens.fsXs, fontWeight: FontWeight.w600),
            ),
            if (subtitle != null && subtitle!.isNotEmpty) ...[
              const SizedBox(width: 4),
              Text(
                '· $subtitle',
                style: const TextStyle(fontSize: UiTokens.fsXs, color: UiTokens.textMuted),
              ),
            ],
            if (onToggleBypass != null) ...[
              const SizedBox(width: 2),
              Semantics(
                button: true,
                label: zh ? '切换调色旁路开关' : 'Toggle Micro-ISP bypass',
                child: Tooltip(
                  message: zh ? '切换调色旁路开关' : 'Toggle Micro-ISP bypass',
                  child: InkWell(
                    key: const Key('btn_bypass_isp_node'),
                    borderRadius: BorderRadius.circular(UiTokens.rSm),
                    onTap: onToggleBypass,
                    child: SizedBox(
                      width: 28,
                      height: 28,
                      child: Center(
                        child: Icon(
                          enabled ? Icons.visibility : Icons.visibility_off_outlined,
                          size: 15,
                          color: enabled ? UiTokens.accent : UiTokens.textMuted,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class ProCameraRawPanel extends StatefulWidget {
  const ProCameraRawPanel({
    super.key,
    required this.controller,
    required this.onOpenCalibration,
  });

  final WorkbenchController controller;
  final VoidCallback onOpenCalibration;

  @override
  State<ProCameraRawPanel> createState() => _ProCameraRawPanelState();
}

class _ProCameraRawPanelState extends State<ProCameraRawPanel> {
  final ScrollController _scrollController = ScrollController();
  final GlobalKey _keyCropTrim = GlobalKey();
  final GlobalKey _keySpatioTemporal = GlobalKey();
  final GlobalKey _keyMicroIsp = GlobalKey();
  final GlobalKey _keyAiMetrology = GlobalKey();
  int _lastScrollSeq = -1;
  bool _opticsExpanded = false;

  @override
  void initState() {
    super.initState();
    _lastScrollSeq = widget.controller.proNodeScrollSeq;
    widget.controller.addListener(_onControllerChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.controller.activeProNode == ProPipelineNode.microIsp) {
        _scrollToNode(ProPipelineNode.microIsp, animate: false);
      }
    });
  }

  @override
  void didUpdateWidget(covariant ProCameraRawPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      _lastScrollSeq = widget.controller.proNodeScrollSeq;
      widget.controller.addListener(_onControllerChanged);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    _scrollController.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    final seq = widget.controller.proNodeScrollSeq;
    if (seq == _lastScrollSeq) return;
    _lastScrollSeq = seq;
    final targetNode = widget.controller.activeProNode;
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToNode(targetNode));
  }

  void _scrollToNode(ProPipelineNode node, {bool animate = true}) {
    if (!mounted) return;
    final key = switch (node) {
      ProPipelineNode.cropTrim => _keyCropTrim,
      ProPipelineNode.spatioTemporal => _keySpatioTemporal,
      ProPipelineNode.microIsp => _keyMicroIsp,
      ProPipelineNode.aiMetrology => _keyAiMetrology,
    };
    final ctx = key.currentContext;
    if (ctx == null) return;
    Scrollable.ensureVisible(
      ctx,
      duration: animate ? const Duration(milliseconds: 220) : Duration.zero,
      curve: Curves.easeOutCubic,
      alignment: node == ProPipelineNode.aiMetrology ? 1.0 : 0.0,
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final zh = c.isZh;
    final rep = c.triage;
    final p = c.ispParams;
    final defaults =
        MicroIspParams.fromPreset(c.enhancePreset, global3aLock: c.enhanceGlobal3a);
    final maxDur = rep?.durationSec ?? c.liveRoiNotifier.value.videoDurationSec;
    final isVidMedia = rep != null
        ? rep.mediaType == 'video'
        : c.originalPlayableVideoPath.isNotEmpty;
    final liveColorSwitchToFrame = c.displayMode != ViewportDisplayMode.videoPlayer;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (c.triageRunning) const LinearProgressIndicator(minHeight: 2),
        Container(
          height: 34,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          color: UiTokens.bgPanel,
          child: Row(
            children: [
              const Icon(Icons.tune, size: 15, color: UiTokens.accent),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Micro-ISP',
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: UiTokens.fsSm, fontWeight: FontWeight.w700),
                ),
              ),
              TextButton(
                key: const Key('btn_reset_camera_raw'),
                onPressed: c.isActiveClipRendering ? null : c.resetCameraRawToPresetDefaults,
                child: Text(
                  zh ? '复位' : 'Reset',
                  style: const TextStyle(fontSize: UiTokens.fsXs),
                ),
              ),
            ],
          ),
        ),
        if (c.busy)
          RenderProgressCard(
            controller: c,
            margin: const EdgeInsets.fromLTRB(10, 8, 10, 0),
          ),
        Expanded(
          child: SingleChildScrollView(
            key: const Key('pro_inspector_scroll'),
            controller: _scrollController,
            padding: const EdgeInsets.fromLTRB(10, 10, 10, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // 01: Eyepiece Auto-Crop & Clip Trim (switch integrated directly into header)
                KeyedSubtree(
                  key: _keyCropTrim,
                  child: _ProSectionCard(
                    key: const Key('pro_section_01'),
                    highlighted: c.activeProNode == ProPipelineNode.cropTrim,
                    icon: Icons.crop_free,
                    title: zh ? '01 · 目镜裁切' : '01 · Crop & Trim',
                    headerTrailing: _HeaderSwitch(
                      label: zh ? '自动裁去目镜黑边' : 'Auto-crop eyepiece border',
                      value: c.stage1AutoCrop,
                      onChanged: (v) => c.updateInstantIspConfig(autoCrop: v),
                    ),
                    child: (c.hasManualCrop || (isVidMedia && maxDur > 1.0))
                        ? Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (c.hasManualCrop) ...[
                                Row(
                                  children: [
                                    const Icon(Icons.crop, size: 13, color: UiTokens.accent),
                                    const SizedBox(width: 4),
                                    Expanded(
                                      child: Text(
                                        zh
                                            ? '已设自定义 FOV (${(c.manualCropNorm!.width * 100).round()}%×${(c.manualCropNorm!.height * 100).round()}%)'
                                            : 'Custom FOV (${(c.manualCropNorm!.width * 100).round()}%x${(c.manualCropNorm!.height * 100).round()}%)',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: UiTokens.monoStyle(
                                          fontSize: UiTokens.fsXs,
                                          color: UiTokens.accentBright,
                                        ),
                                      ),
                                    ),
                                    TextButton(
                                      key: const Key('btn_pro_clear_fov'),
                                      onPressed: c.clearManualCrop,
                                      child: Text(
                                        zh ? '清除' : 'Clear',
                                        style: const TextStyle(fontSize: UiTokens.fsXs),
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                              if (isVidMedia && maxDur > 1.0) ...[
                                Row(
                                  children: [
                                    const Icon(
                                      Icons.content_cut,
                                      size: 13,
                                      color: UiTokens.textMuted,
                                    ),
                                    const SizedBox(width: 4),
                                    Text(
                                      '${c.trimStartSec.toStringAsFixed(1)}s – ${(c.trimEndSec > 0 ? c.trimEndSec : maxDur).toStringAsFixed(1)}s',
                                      style: UiTokens.monoStyle(
                                        fontSize: UiTokens.fsXs,
                                        color: UiTokens.textSecondary,
                                      ),
                                    ),
                                  ],
                                ),
                                SizedBox(
                                  height: 26,
                                  child: RangeSlider(
                                    min: 0.0,
                                    max: maxDur,
                                    values: RangeValues(
                                      c.trimStartSec.clamp(0.0, maxDur),
                                      (c.trimEndSec > c.trimStartSec ? c.trimEndSec : maxDur)
                                          .clamp(0.0, maxDur),
                                    ),
                                    onChanged: (rv) => c.setTrimRange(rv.start, rv.end),
                                  ),
                                ),
                              ],
                            ],
                          )
                        : null,
                  ),
                ),
                const SizedBox(height: 8),

                // 02: 4-Icon Spatio-Temporal Mode Selector (no nested duplicate dropdown!)
                KeyedSubtree(
                  key: _keySpatioTemporal,
                  child: _ProSectionCard(
                    key: const Key('pro_section_02'),
                    highlighted: c.activeProNode == ProPipelineNode.spatioTemporal,
                    icon: Icons.layers,
                    title: zh ? '02 · 时空重建' : '02 · Spatio-Temporal',
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SegmentedButton<int>(
                          key: const Key('pro_recon_dropdown'),
                          showSelectedIcon: false,
                          segments: [
                            ButtonSegment(
                              value: 0,
                              label: Text(
                                zh ? '直通' : 'Off',
                                style: const TextStyle(fontSize: UiTokens.fsXs),
                              ),
                            ),
                            ButtonSegment(
                              value: 1,
                              label: Text(
                                zh ? '稳像' : 'Stab',
                                style: const TextStyle(fontSize: UiTokens.fsXs),
                              ),
                            ),
                            ButtonSegment(
                              value: 2,
                              label: Text(
                                zh ? '堆叠' : 'Stack',
                                style: const TextStyle(fontSize: UiTokens.fsXs),
                              ),
                            ),
                            ButtonSegment(
                              value: 3,
                              label: Text(
                                zh ? '延时' : 'TL',
                                style: const TextStyle(fontSize: UiTokens.fsXs),
                              ),
                            ),
                          ],
                          selected: {c.stage2ReconMode},
                          onSelectionChanged: (s) => c.setStage2ReconMode(s.first),
                        ),
                        if (c.stage2ReconMode == 2) ...[
                          const SizedBox(height: 8),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(UiTokens.rSm),
                            child: SizedBox(
                              height: 64,
                              child: GuideAbGifBanner(
                                gifAsset: 'assets/guides/focus_stack_ab.gif',
                                leftBadge: zh ? '单焦面' : 'Z-Sweep',
                                rightBadge: zh ? '全焦面' : 'Stacked',
                                onTapZoom: () => showGuideGifLightbox(
                                  context,
                                  gifAsset: 'assets/guides/focus_stack_ab.gif',
                                  title: zh ? '焦点堆叠效果示意' : 'Focus Stacking Preview',
                                  leftBadge: zh ? '单焦面扫掠' : 'Raw Z-Sweep',
                                  rightBadge: zh ? '全焦面成片' : 'All-in-Focus',
                                  zh: zh,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),
                          SegmentedButton<int>(
                            showSelectedIcon: false,
                            segments: [
                              ButtonSegment(
                                value: 0,
                                icon: const Icon(Icons.flare, size: 14),
                                label: Text(
                                  zh ? '纤毛锐化' : 'Spines',
                                  style: const TextStyle(fontSize: UiTokens.fsXs),
                                ),
                              ),
                              ButtonSegment(
                                value: 1,
                                icon: const Icon(Icons.gradient, size: 14),
                                label: Text(
                                  zh ? '平滑表面' : 'Smooth',
                                  style: const TextStyle(fontSize: UiTokens.fsXs),
                                ),
                              ),
                            ],
                            selected: {c.stackFusionMode},
                            onSelectionChanged: (s) => c.setStackFusionMode(s.first),
                          ),
                          const SizedBox(height: 6),
                          CompactParamSlider(
                            label: zh ? '关键帧' : 'Keyframes',
                            valueText:
                                zh ? '${c.stackMaxFrames} 帧' : '${c.stackMaxFrames} f',
                            value: c.stackMaxFrames.toDouble(),
                            min: 8,
                            max: 40,
                            divisions: 32,
                            onDoubleTapReset: () => c.setStackMaxFrames(20),
                            onChanged: (v) => c.setStackMaxFrames(v.round()),
                          ),
                        ],
                        if (c.stage2ReconMode == 3) ...[
                          const SizedBox(height: 8),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(UiTokens.rSm),
                            child: SizedBox(
                              height: 64,
                              child: GuideAbGifBanner(
                                gifAsset: 'assets/guides/timelapse_ab.gif',
                                leftBadge: zh ? '1× 原片' : '1x Raw',
                                rightBadge: zh ? '稳像浓缩' : 'Time-Lapse',
                                onTapZoom: () => showGuideGifLightbox(
                                  context,
                                  gifAsset: 'assets/guides/timelapse_ab.gif',
                                  title: zh ? '延时浓缩效果示意' : 'Time-Lapse Preview',
                                  leftBadge: zh ? '1× 原片' : '1x Raw',
                                  rightBadge: zh ? '稳像浓缩' : 'Stabilized TL',
                                  zh: zh,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 6),
                          CompactParamSlider(
                            label: zh ? '时长' : 'Duration',
                            valueText: zh
                                ? '${c.timelapseTargetSec.toStringAsFixed(0)} 秒'
                                : '${c.timelapseTargetSec.toStringAsFixed(0)} s',
                            value: c.timelapseTargetSec,
                            min: 5,
                            max: 30,
                            divisions: 25,
                            onDoubleTapReset: () => c.setTimelapseTargetSec(10.0),
                            onChanged: c.setTimelapseTargetSec,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 8),

                // 03: Camera-Raw Visual Swatch Presets + Color-Gradient Sliders
                KeyedSubtree(
                  key: _keyMicroIsp,
                  child: _ProSectionCard(
                    key: const Key('pro_section_03'),
                    highlighted: c.activeProNode == ProPipelineNode.microIsp,
                    icon: Icons.auto_awesome,
                    title: zh ? '03 · 调色' : '03 · Micro-ISP',
                    headerTrailing: _HeaderSwitch(
                      label: zh ? '启用 Micro-ISP 调色' : 'Enable Micro-ISP grading',
                      value: c.stage3aEnableIsp,
                      onChanged: (v) => c.updateInstantIspConfig(
                        enableIsp: v,
                        switchToFrameCompare: liveColorSwitchToFrame,
                      ),
                    ),
                    child: !c.stage3aEnableIsp
                        ? null
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              // Visual Optical Preset Swatch Strip (includes 0=Neutral raw baseline)
                              Wrap(
                                key: const Key('pro_preset_dropdown'),
                                spacing: 6,
                                runSpacing: 6,
                                children: [
                                  for (final item in const [
                                    (0, Color(0xFF94A3B8)),
                                    (1, Color(0xFFE2E8F0)),
                                    (2, Color(0xFF7DD3FC)),
                                    (3, Color(0xFF38BDF8)),
                                    (4, Color(0xFFF59E0B)),
                                    (5, Color(0xFF4ADE80)),
                                  ])
                                    _PresetSwatchChip(
                                      label: _shortPresetName(item.$1, zh),
                                      swatchColor: item.$2,
                                      selected: c.enhancePreset == item.$1,
                                      onTap: () => c.updateInstantIspConfig(
                                        preset: item.$1,
                                        switchToFrameCompare: liveColorSwitchToFrame,
                                      ),
                                    ),
                                ],
                              ),
                              const SizedBox(height: 10),

                              // 1. Brightness & Tone (亮色 · 光影) — primary grading controls first
                              _GroupHeader(
                                Icons.wb_twilight,
                                zh ? '亮色 · 光影' : 'Light & Tone',
                                trailing: _InlineTogglePill(
                                  key: const Key('chip_isp_ae'),
                                  label: zh ? '自动曝光' : 'Auto AE',
                                  selected: p.enableAe,
                                  onTap: () => c.updateCameraRawParams(
                                    p.copyWith(enableAe: !p.enableAe, global3aLock: true),
                                    switchToFrameCompare: liveColorSwitchToFrame,
                                  ),
                                ),
                              ),
                              CompactParamSlider(
                                sliderKey: const Key('slider_exposure_ev'),
                                label: zh ? '曝光' : 'Exposure',
                                valueText:
                                    '${p.exposureEv >= 0 ? "+" : ""}${p.exposureEv.toStringAsFixed(2)} EV',
                                value: p.exposureEv,
                                min: -2.0,
                                max: 2.0,
                                onDoubleTapReset: () => c.updateCameraRawParams(
                                  p.copyWith(exposureEv: 0.0),
                                  switchToFrameCompare: liveColorSwitchToFrame,
                                ),
                                onChanged: (v) => c.updateCameraRawParams(
                                  p.copyWith(exposureEv: v),
                                  switchToFrameCompare: liveColorSwitchToFrame,
                                ),
                              ),
                              CompactParamSlider(
                                sliderKey: const Key('slider_contrast'),
                                label: zh ? '对比度' : 'Contrast',
                                valueText: _fmtSignedInt(p.contrast),
                                value: p.contrast,
                                min: -100.0,
                                max: 100.0,
                                onDoubleTapReset: () => c.updateCameraRawParams(
                                  p.copyWith(contrast: defaults.contrast),
                                  switchToFrameCompare: liveColorSwitchToFrame,
                                ),
                                onChanged: (v) => c.updateCameraRawParams(
                                  p.copyWith(contrast: v),
                                  switchToFrameCompare: liveColorSwitchToFrame,
                                ),
                              ),
                              CompactParamSlider(
                                sliderKey: const Key('slider_highlights'),
                                label: zh ? '高光' : 'Highlights',
                                valueText: _fmtSignedInt(p.highlights),
                                value: p.highlights,
                                min: -100.0,
                                max: 100.0,
                                onDoubleTapReset: () => c.updateCameraRawParams(
                                  p.copyWith(highlights: defaults.highlights),
                                  switchToFrameCompare: liveColorSwitchToFrame,
                                ),
                                onChanged: (v) => c.updateCameraRawParams(
                                  p.copyWith(highlights: v),
                                  switchToFrameCompare: liveColorSwitchToFrame,
                                ),
                              ),
                              CompactParamSlider(
                                sliderKey: const Key('slider_shadows'),
                                label: zh ? '阴影' : 'Shadows',
                                valueText: _fmtSignedInt(p.shadows),
                                value: p.shadows,
                                min: -100.0,
                                max: 100.0,
                                onDoubleTapReset: () => c.updateCameraRawParams(
                                  p.copyWith(shadows: defaults.shadows),
                                  switchToFrameCompare: liveColorSwitchToFrame,
                                ),
                                onChanged: (v) => c.updateCameraRawParams(
                                  p.copyWith(shadows: v),
                                  switchToFrameCompare: liveColorSwitchToFrame,
                                ),
                              ),
                              CompactParamSlider(
                                sliderKey: const Key('slider_whites'),
                                label: zh ? '白阶' : 'Whites',
                                valueText: _fmtSignedInt(p.whites),
                                value: p.whites,
                                min: -100.0,
                                max: 100.0,
                                onDoubleTapReset: () => c.updateCameraRawParams(
                                  p.copyWith(whites: defaults.whites),
                                  switchToFrameCompare: liveColorSwitchToFrame,
                                ),
                                onChanged: (v) => c.updateCameraRawParams(
                                  p.copyWith(whites: v),
                                  switchToFrameCompare: liveColorSwitchToFrame,
                                ),
                              ),
                              CompactParamSlider(
                                sliderKey: const Key('slider_blacks'),
                                label: zh ? '黑阶' : 'Blacks',
                                valueText: _fmtSignedInt(p.blacks),
                                value: p.blacks,
                                min: -100.0,
                                max: 100.0,
                                onDoubleTapReset: () => c.updateCameraRawParams(
                                  p.copyWith(blacks: defaults.blacks),
                                  switchToFrameCompare: liveColorSwitchToFrame,
                                ),
                                onChanged: (v) => c.updateCameraRawParams(
                                  p.copyWith(blacks: v),
                                  switchToFrameCompare: liveColorSwitchToFrame,
                                ),
                              ),
                              const SizedBox(height: 8),

                              // 2. Color & White Balance (亮色 · 色彩)
                              _GroupHeader(
                                Icons.palette_outlined,
                                zh ? '亮色 · 色彩' : 'Color & WB',
                                trailing: _InlineTogglePill(
                                  key: const Key('chip_isp_awb'),
                                  label: zh ? '自动白平衡' : 'AWB',
                                  selected: p.enableAwb,
                                  onTap: () => c.updateCameraRawParams(
                                    p.copyWith(enableAwb: !p.enableAwb, global3aLock: true),
                                    switchToFrameCompare: liveColorSwitchToFrame,
                                  ),
                                ),
                              ),
                              CompactParamSlider(
                                sliderKey: const Key('slider_wb_temp'),
                                label: zh ? '色温' : 'Temp',
                                valueText: _fmtSignedInt(p.wbTemperature * 100),
                                value: p.wbTemperature,
                                min: -1.0,
                                max: 1.0,
                                trackGradientColors: _kWbTempGradient,
                                onDoubleTapReset: () => c.updateCameraRawParams(
                                  p.copyWith(wbTemperature: 0.0),
                                  switchToFrameCompare: liveColorSwitchToFrame,
                                ),
                                onChanged: (v) => c.updateCameraRawParams(
                                  p.copyWith(wbTemperature: v),
                                  switchToFrameCompare: liveColorSwitchToFrame,
                                ),
                              ),
                              CompactParamSlider(
                                sliderKey: const Key('slider_wb_tint'),
                                label: zh ? '色调' : 'Tint',
                                valueText: _fmtSignedInt(p.wbTint * 100),
                                value: p.wbTint,
                                min: -1.0,
                                max: 1.0,
                                trackGradientColors: _kWbTintGradient,
                                onDoubleTapReset: () => c.updateCameraRawParams(
                                  p.copyWith(wbTint: 0.0),
                                  switchToFrameCompare: liveColorSwitchToFrame,
                                ),
                                onChanged: (v) => c.updateCameraRawParams(
                                  p.copyWith(wbTint: v),
                                  switchToFrameCompare: liveColorSwitchToFrame,
                                ),
                              ),
                              CompactParamSlider(
                                sliderKey: const Key('slider_vibrance'),
                                label: zh ? '自然饱和' : 'Vibrance',
                                valueText: _fmtSignedInt(p.vibrance),
                                value: p.vibrance,
                                min: -100.0,
                                max: 100.0,
                                onDoubleTapReset: () => c.updateCameraRawParams(
                                  p.copyWith(vibrance: defaults.vibrance),
                                  switchToFrameCompare: liveColorSwitchToFrame,
                                ),
                                onChanged: (v) => c.updateCameraRawParams(
                                  p.copyWith(vibrance: v),
                                  switchToFrameCompare: liveColorSwitchToFrame,
                                ),
                              ),
                              CompactParamSlider(
                                sliderKey: const Key('slider_saturation'),
                                label: zh ? '饱和度' : 'Saturation',
                                valueText: _fmtSignedInt(p.saturation),
                                value: p.saturation,
                                min: -100.0,
                                max: 100.0,
                                onDoubleTapReset: () => c.updateCameraRawParams(
                                  p.copyWith(saturation: defaults.saturation),
                                  switchToFrameCompare: liveColorSwitchToFrame,
                                ),
                                onChanged: (v) => c.updateCameraRawParams(
                                  p.copyWith(saturation: v),
                                  switchToFrameCompare: liveColorSwitchToFrame,
                                ),
                              ),
                              const SizedBox(height: 8),

                              // 3. Detail & Texture (细节纹理) — cleanly decoupled after Light & Color
                              _GroupHeader(
                                Icons.grain,
                                zh ? '细节纹理' : 'Detail & Texture',
                                trailing: _InlineTogglePill(
                                  key: const Key('chip_isp_relief'),
                                  label: zh ? '浮雕' : 'Relief',
                                  selected: p.enablePseudoPhase,
                                  onTap: () => c.updateCameraRawParams(
                                    p.copyWith(enablePseudoPhase: !p.enablePseudoPhase),
                                    switchToFrameCompare: liveColorSwitchToFrame,
                                  ),
                                ),
                              ),
                              CompactParamSlider(
                                sliderKey: const Key('slider_clarity'),
                                label: zh ? '清晰度' : 'Clarity',
                                valueText: _fmtSignedInt(p.clarity),
                                value: p.clarity,
                                min: -100.0,
                                max: 100.0,
                                onDoubleTapReset: () => c.updateCameraRawParams(
                                  p.copyWith(clarity: defaults.clarity),
                                  switchToFrameCompare: liveColorSwitchToFrame,
                                ),
                                onChanged: (v) => c.updateCameraRawParams(
                                  p.copyWith(clarity: v),
                                  switchToFrameCompare: liveColorSwitchToFrame,
                                ),
                              ),
                              CompactParamSlider(
                                sliderKey: const Key('slider_luma_nr'),
                                label: zh ? '明度降噪' : 'Luma NR',
                                valueText: '${(p.lumaDenoiseStrength * 100).round()}%',
                                value: p.lumaDenoiseStrength,
                                min: 0.0,
                                max: 1.0,
                                onDoubleTapReset: () => c.updateCameraRawParams(
                                  p.copyWith(lumaDenoiseStrength: defaults.lumaDenoiseStrength),
                                  switchToFrameCompare: liveColorSwitchToFrame,
                                ),
                                onChanged: (v) => c.updateCameraRawParams(
                                  p.copyWith(lumaDenoiseStrength: v),
                                  switchToFrameCompare: liveColorSwitchToFrame,
                                ),
                              ),
                              CompactParamSlider(
                                sliderKey: const Key('slider_chroma_nr'),
                                label: zh ? '彩噪' : 'Chroma NR',
                                valueText: '${(p.chromaDenoiseStrength * 100).round()}%',
                                value: p.chromaDenoiseStrength,
                                min: 0.0,
                                max: 1.0,
                                onDoubleTapReset: () => c.updateCameraRawParams(
                                  p.copyWith(
                                    chromaDenoiseStrength: defaults.chromaDenoiseStrength,
                                  ),
                                  switchToFrameCompare: liveColorSwitchToFrame,
                                ),
                                onChanged: (v) => c.updateCameraRawParams(
                                  p.copyWith(chromaDenoiseStrength: v),
                                  switchToFrameCompare: liveColorSwitchToFrame,
                                ),
                              ),
                              const SizedBox(height: 8),

                              // 4. Optics & Darkfield Preprocessing (collapsible, decoupled from grading)
                              InkWell(
                                key: const Key('btn_toggle_optics_group'),
                                borderRadius: BorderRadius.circular(UiTokens.rSm),
                                onTap: () => setState(() => _opticsExpanded = !_opticsExpanded),
                                child: Container(
                                  constraints: const BoxConstraints(minHeight: 28),
                                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                                  decoration: BoxDecoration(
                                    color: UiTokens.bgPanel,
                                    borderRadius: BorderRadius.circular(UiTokens.rSm),
                                  ),
                                  child: Row(
                                    children: [
                                      const Icon(
                                        Icons.blur_on,
                                        size: 13,
                                        color: UiTokens.textSecondary,
                                      ),
                                      const SizedBox(width: 5),
                                      Expanded(
                                        child: Text(
                                          zh ? '光学预处理（平场 · 色差 · 暗场）' : 'Optics & Darkfield',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: UiTokens.fsXs,
                                            fontWeight: FontWeight.w600,
                                            color: UiTokens.textSecondary,
                                          ),
                                        ),
                                      ),
                                      Icon(
                                        _opticsExpanded
                                            ? Icons.expand_less_rounded
                                            : Icons.expand_more_rounded,
                                        size: 16,
                                        color: UiTokens.textMuted,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              if (_opticsExpanded) ...[
                                const SizedBox(height: 6),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  children: [
                                    FilterChip(
                                      key: const Key('chip_isp_dpc'),
                                      selected: p.enableDpc,
                                      label: Text(
                                        zh ? '去坏点' : 'DPC',
                                        style: const TextStyle(fontSize: UiTokens.fsXs),
                                      ),
                                      visualDensity: VisualDensity.compact,
                                      onSelected: (v) => c.updateCameraRawParams(
                                        p.copyWith(enableDpc: v),
                                        switchToFrameCompare: liveColorSwitchToFrame,
                                      ),
                                    ),
                                    FilterChip(
                                      key: const Key('chip_isp_dark_floor'),
                                      selected: p.enableDarkfieldBlackFloor,
                                      label: Text(
                                        zh ? '暗场护黑' : 'Dark Gate',
                                        style: const TextStyle(fontSize: UiTokens.fsXs),
                                      ),
                                      visualDensity: VisualDensity.compact,
                                      onSelected: (v) => c.updateCameraRawParams(
                                        p.copyWith(enableDarkfieldBlackFloor: v),
                                        switchToFrameCompare: liveColorSwitchToFrame,
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 6),
                                CompactParamSlider(
                                  sliderKey: const Key('slider_lsc'),
                                  label: zh ? '平场' : 'Vignette',
                                  valueText: '${(p.lscStrength * 100).round()}%',
                                  value: p.lscStrength,
                                  min: 0.0,
                                  max: 1.0,
                                  onDoubleTapReset: () => c.updateCameraRawParams(
                                    p.copyWith(lscStrength: defaults.lscStrength),
                                    switchToFrameCompare: liveColorSwitchToFrame,
                                  ),
                                  onChanged: (v) => c.updateCameraRawParams(
                                    p.copyWith(lscStrength: v),
                                    switchToFrameCompare: liveColorSwitchToFrame,
                                  ),
                                ),
                                CompactParamSlider(
                                  sliderKey: const Key('slider_cac'),
                                  label: zh ? '去色差' : 'Defringe',
                                  valueText: '${(p.cacFringeStrength * 100).round()}%',
                                  value: p.cacFringeStrength,
                                  min: 0.0,
                                  max: 1.0,
                                  onDoubleTapReset: () => c.updateCameraRawParams(
                                    p.copyWith(cacFringeStrength: defaults.cacFringeStrength),
                                    switchToFrameCompare: liveColorSwitchToFrame,
                                  ),
                                  onChanged: (v) => c.updateCameraRawParams(
                                    p.copyWith(cacFringeStrength: v),
                                    switchToFrameCompare: liveColorSwitchToFrame,
                                  ),
                                ),
                              ],
                            ],
                          ),
                  ),
                ),
                const SizedBox(height: 8),

                // 04: AI Backend Segmented Pill + 2x2 Visual Telemetry Mini-Gauges
                KeyedSubtree(
                  key: _keyAiMetrology,
                  child: _ProSectionCard(
                    key: const Key('pro_section_04'),
                    highlighted: c.activeProNode == ProPipelineNode.aiMetrology,
                    icon: Icons.center_focus_strong,
                    title: zh ? '04 · AI · 标尺' : '04 · AI & Scale',
                    headerTrailing: _HeaderSwitch(
                      label: zh ? '启用 AI 物种识别' : 'Enable ONNX specimen tracking',
                      value: c.stage3bEnableAi,
                      onChanged: c.setStage3bEnableAi,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (c.stage3bEnableAi) ...[
                          Row(
                            children: [
                              Expanded(
                                child: SegmentedButton<int>(
                                  showSelectedIcon: false,
                                  segments: [
                                    ButtonSegment(
                                      value: 0,
                                      label: Text(
                                        zh ? '自动' : 'Auto',
                                        style: const TextStyle(fontSize: UiTokens.fsXs),
                                      ),
                                    ),
                                    const ButtonSegment(
                                      value: 1,
                                      label: Text(
                                        'GPU',
                                        style: TextStyle(fontSize: UiTokens.fsXs),
                                      ),
                                    ),
                                    const ButtonSegment(
                                      value: 2,
                                      label: Text(
                                        'CPU',
                                        style: TextStyle(fontSize: UiTokens.fsXs),
                                      ),
                                    ),
                                  ],
                                  selected: {c.recognizeDevicePref},
                                  onSelectionChanged: (s) =>
                                      c.setRecognizeDevicePref(s.first),
                                ),
                              ),
                              const SizedBox(width: 6),
                              FilterChip(
                                selected: c.burnAnnotationsOnExport,
                                label: Text(
                                  zh ? '烧录框' : 'Burn',
                                  style: const TextStyle(fontSize: UiTokens.fsXs),
                                ),
                                visualDensity: VisualDensity.compact,
                                onSelected: c.setBurnAnnotationsOnExport,
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                        ],
                        if (rep != null) ...[
                          Row(
                            children: [
                              Expanded(
                                child: _TelemetryGaugeTile(
                                  label: zh ? '暗角' : 'Vignette',
                                  valueText:
                                      '${(rep.diagnostics.vignetteDrop * 100).toStringAsFixed(0)}%',
                                  ratio: (rep.diagnostics.vignetteDrop / 0.45).clamp(0.0, 1.0),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: _TelemetryGaugeTile(
                                  label: zh ? '色偏' : 'Cast',
                                  valueText: rep.diagnostics.colorCastStrength
                                      .toStringAsFixed(2),
                                  ratio:
                                      (rep.diagnostics.colorCastStrength / 0.6).clamp(0.0, 1.0),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Row(
                            children: [
                              Expanded(
                                child: _TelemetryGaugeTile(
                                  label: zh ? '扫焦' : 'Z-Gain',
                                  valueText:
                                      '${rep.diagnostics.zSweepGain.toStringAsFixed(2)}×',
                                  ratio: ((rep.diagnostics.zSweepGain - 1.0) / 1.5)
                                      .clamp(0.0, 1.0),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: _TelemetryGaugeTile(
                                  label: zh ? '抖动' : 'Jitter',
                                  valueText:
                                      '${rep.diagnostics.jitterPx.toStringAsFixed(1)} px',
                                  ratio: (rep.diagnostics.jitterPx / 6.0).clamp(0.0, 1.0),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                        ],
                        Row(
                          children: [
                            const Icon(Icons.straighten, size: 14, color: UiTokens.warning),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                c.activeProfile.isCalibrated
                                    ? c.activeProfile.displayName(zh)
                                    : (zh ? '未标定 µm' : 'Uncalibrated'),
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: UiTokens.fsXs,
                                  color: UiTokens.textSecondary,
                                ),
                              ),
                            ),
                            OutlinedButton(
                              onPressed: widget.onOpenCalibration,
                              child: Text(
                                zh ? '标定' : 'Calibrate',
                                style: const TextStyle(fontSize: UiTokens.fsXs),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            FilterChip(
                              key: const Key('chip_ai_morph_calipers'),
                              selected: c.showAiMorphCalipers,
                              label: Text(
                                zh ? '主轴卡尺' : 'Calipers',
                                style: const TextStyle(fontSize: UiTokens.fsXs),
                              ),
                              visualDensity: VisualDensity.compact,
                              onSelected: (_) => c.toggleAiMorphCalipers(),
                            ),
                            FilterChip(
                              key: const Key('chip_hemocytometer_01mm'),
                              selected: c.useHemocytometerChamber,
                              label: Text(
                                zh ? '0.1mm计数板' : '0.1mm Chamber',
                                style: const TextStyle(fontSize: UiTokens.fsXs),
                              ),
                              visualDensity: VisualDensity.compact,
                              onSelected: c.setUseHemocytometerChamber,
                            ),
                          ],
                        ),
                        ValueListenableBuilder<LiveRecognitionSnapshot>(
                          valueListenable: c.liveRoiNotifier,
                          builder: (context, _, _) {
                            final pop = c.activePopulationSummary;
                            if (pop.count <= 0 && c.measurements.isEmpty) {
                              return const SizedBox.shrink();
                            }
                            final lUnit = pop.calibrated ? 'µm' : 'px';
                            final sUnit = pop.calibrated ? 'µm/s' : 'px/s';
                            final densStr = !pop.calibrated
                                ? '${pop.count}'
                                : (c.useHemocytometerChamber && pop.cellsPerMl > 0
                                    ? '${_fmtCompactSci(pop.cellsPerMl)} /mL'
                                    : '${pop.densityPerMm2.toStringAsFixed(1)} /mm²');
                            return Padding(
                              padding: const EdgeInsets.only(top: 8),
                              child: Container(
                                key: const Key('pro_population_stats_card'),
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                                decoration: BoxDecoration(
                                  color: UiTokens.bgPanel,
                                  borderRadius: BorderRadius.circular(UiTokens.rSm),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.stretch,
                                  children: [
                                    if (pop.count > 0) ...[
                                      Row(
                                        children: [
                                          Expanded(
                                            child: _StatKvRow(
                                              label: c.useHemocytometerChamber && pop.calibrated
                                                  ? (zh ? '浓度' : 'Conc.')
                                                  : (pop.calibrated
                                                      ? (zh ? '密度' : 'Density')
                                                      : (zh ? '检出' : 'Count')),
                                              value: densStr,
                                            ),
                                          ),
                                          const SizedBox(width: 8),
                                          Expanded(
                                            child: _StatKvRow(
                                              label: 'D50',
                                              value: '${pop.d50Length.toStringAsFixed(0)} $lUnit',
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 4),
                                      Row(
                                        children: [
                                          Expanded(
                                            child: _StatKvRow(
                                              label: zh ? '均值' : 'Mean',
                                              value:
                                                  '${pop.meanLength.toStringAsFixed(0)}±${pop.stdLength.toStringAsFixed(0)}',
                                            ),
                                          ),
                                          const SizedBox(width: 8),
                                          Expanded(
                                            child: _StatKvRow(
                                              label: zh ? '均速' : 'Speed',
                                              value: '${pop.meanSpeed.toStringAsFixed(0)} $sUnit',
                                            ),
                                          ),
                                        ],
                                      ),
                                    ],
                                    if (c.measurements.isNotEmpty) ...[
                                      if (pop.count > 0) const SizedBox(height: 4),
                                      _StatKvRow(
                                        label: zh ? '几何标注' : 'Vectors',
                                        value: '${c.measurements.length}',
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: OutlinedButton.icon(
                                key: const Key('btn_pro_export_csv'),
                                onPressed: () => promptAndExportMetrologyCsv(context, c),
                                icon: const Icon(Icons.table_view_outlined, size: 14),
                                label: const Text(
                                  'CSV',
                                  style: TextStyle(fontSize: UiTokens.fsXs),
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: OutlinedButton.icon(
                                key: const Key('btn_pro_export_tiff'),
                                onPressed: () => promptAndExportImageJTiff(context, c),
                                icon: const Icon(Icons.science_outlined, size: 14),
                                label: const Text(
                                  'ImageJ TIFF',
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: UiTokens.fsXs),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          color: UiTokens.bgPanel,
          child: SizedBox(
            height: 38,
            child: FilledButton.icon(
              key: const Key('btn_pro_render_pipeline'),
              onPressed: c.busy ? null : c.runOrderedPipeline,
              icon: c.busy
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.2,
                        color: UiTokens.textPrimary,
                      ),
                    )
                  : Icon(
                      c.currentPlanProducesStaticImage
                          ? Icons.layers
                          : Icons.play_arrow_rounded,
                      size: 18,
                    ),
              label: Text(
                c.busy
                    ? (c.isActiveClipRendering
                        ? (zh ? '渲染中…' : 'Rendering...')
                        : (zh ? '队列等待…' : 'Queued...'))
                    : (c.currentPlanProducesStaticImage
                        ? (zh ? '合成全焦图' : 'Render Still')
                        : (zh ? '渲染成片' : 'Render Video')),
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: UiTokens.fsSm, fontWeight: FontWeight.w700),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _HeaderSwitch extends StatelessWidget {
  const _HeaderSwitch({
    required this.label,
    required this.value,
    required this.onChanged,
  });

  final String label;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: label,
      toggled: value,
      child: Tooltip(
        message: label,
        child: SizedBox(
          height: 28,
          child: Switch(
            value: value,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            onChanged: onChanged,
          ),
        ),
      ),
    );
  }
}

class _PresetSwatchChip extends StatelessWidget {
  const _PresetSwatchChip({
    required this.label,
    required this.swatchColor,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final Color swatchColor;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(UiTokens.rMd),
      child: Container(
        constraints: const BoxConstraints(minHeight: 28, minWidth: 44),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: selected ? UiTokens.bgAccentSubtle : UiTokens.bgPanel,
          borderRadius: BorderRadius.circular(UiTokens.rMd),
          border: selected ? Border.all(color: UiTokens.borderActive) : null,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ExcludeSemantics(
              child: CustomPaint(
                size: const Size(8, 8),
                painter: _DotSwatchPainter(swatchColor),
              ),
            ),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                fontSize: UiTokens.fsXs,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                color: selected ? UiTokens.accentBright : UiTokens.textPrimary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DotSwatchPainter extends CustomPainter {
  const _DotSwatchPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawCircle(
      Offset(size.width * 0.5, size.height * 0.5),
      size.width * 0.5,
      Paint()..color = color,
    );
  }

  @override
  bool shouldRepaint(covariant _DotSwatchPainter old) => old.color != color;
}

class _TelemetryGaugeTile extends StatelessWidget {
  const _TelemetryGaugeTile({
    required this.label,
    required this.valueText,
    required this.ratio,
  });

  final String label;
  final String valueText;
  final double ratio;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: UiTokens.bgPanel,
        borderRadius: BorderRadius.circular(UiTokens.rSm),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: UiTokens.fsXs,
                    color: UiTokens.textMuted,
                  ),
                ),
              ),
              Text(
                valueText,
                style: const TextStyle(
                  fontSize: UiTokens.fsXs,
                  fontWeight: FontWeight.w600,
                  color: UiTokens.textPrimary,
                  fontFeatures: UiTokens.tabularFigures,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          CustomPaint(
            size: const Size(double.infinity, 3),
            painter: _MiniBarPainter(ratio),
          ),
        ],
      ),
    );
  }
}

class _MiniBarPainter extends CustomPainter {
  const _MiniBarPainter(this.ratio);
  final double ratio;

  @override
  void paint(Canvas canvas, Size size) {
    final full = RRect.fromRectAndRadius(
      Offset.zero & size,
      const Radius.circular(2),
    );
    canvas.drawRRect(full, Paint()..color = UiTokens.bgElevated);
    final fillW = (size.width * ratio.clamp(0.0, 1.0)).clamp(2.0, size.width);
    final active = RRect.fromRectAndRadius(
      Rect.fromLTWH(0, 0, fillW, size.height),
      const Radius.circular(2),
    );
    canvas.drawRRect(active, Paint()..color = UiTokens.accent);
  }

  @override
  bool shouldRepaint(covariant _MiniBarPainter old) => old.ratio != ratio;
}

class _ProSectionCard extends StatelessWidget {
  const _ProSectionCard({
    super.key,
    required this.highlighted,
    required this.icon,
    required this.title,
    this.headerTrailing,
    this.child,
  });

  final bool highlighted;
  final IconData icon;
  final String title;
  final Widget? headerTrailing;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: UiTokens.bgElevated,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(UiTokens.rMd),
        side: highlighted
            ? const BorderSide(color: UiTokens.borderActive)
            : BorderSide.none,
      ),
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 15, color: UiTokens.accent),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    title,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: UiTokens.fsSm,
                      fontWeight: FontWeight.w700,
                      color: UiTokens.textPrimary,
                    ),
                  ),
                ),
                if (headerTrailing != null) ...[
                  const SizedBox(width: 6),
                  headerTrailing!,
                ],
              ],
            ),
            if (child != null) ...[
              const SizedBox(height: 8),
              child!,
            ],
          ],
        ),
      ),
    );
  }
}

class _GroupHeader extends StatelessWidget {
  const _GroupHeader(this.icon, this.title, {this.trailing});

  final IconData icon;
  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        children: [
          Icon(icon, size: 13, color: UiTokens.accentBright),
          const SizedBox(width: 4),
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: UiTokens.fsXs,
                fontWeight: FontWeight.w700,
                color: UiTokens.accentBright,
              ),
            ),
          ),
          if (trailing != null) ...[
            const SizedBox(width: 6),
            trailing!,
          ],
        ],
      ),
    );
  }
}

class _InlineTogglePill extends StatelessWidget {
  const _InlineTogglePill({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      toggled: selected,
      label: label,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(UiTokens.rSm),
        child: Container(
          constraints: const BoxConstraints(minHeight: 28, minWidth: 48),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: selected ? UiTokens.bgAccentSubtle : UiTokens.bgPanel,
            borderRadius: BorderRadius.circular(UiTokens.rSm),
            border: Border.all(
              color: selected ? UiTokens.borderActive : UiTokens.borderSubtle,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                selected ? Icons.check_circle_rounded : Icons.circle_outlined,
                size: 12,
                color: selected ? UiTokens.accentBright : UiTokens.textMuted,
              ),
              const SizedBox(width: 4),
              Text(
                label,
                style: TextStyle(
                  fontSize: UiTokens.fsXs,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? UiTokens.accentBright : UiTokens.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

String _fmtCompactSci(double val) {
  if (val >= 1e6) return '${(val / 1e6).toStringAsFixed(2)}e6';
  if (val >= 1e4) return '${(val / 1e4).toStringAsFixed(1)}e4';
  return val.toStringAsFixed(0);
}

class _StatKvRow extends StatelessWidget {
  const _StatKvRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Flexible(
          flex: 0,
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: UiTokens.fsXs, color: UiTokens.textMuted),
          ),
        ),
        const SizedBox(width: 4),
        Expanded(
          child: Text(
            value,
            maxLines: 1,
            textAlign: TextAlign.right,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: UiTokens.fsXs,
              fontWeight: FontWeight.w600,
              color: UiTokens.textPrimary,
              fontFeatures: UiTokens.tabularFigures,
            ),
          ),
        ),
      ],
    );
  }
}
