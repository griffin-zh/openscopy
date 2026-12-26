import 'package:material_ui/material_ui.dart';

import '../state/workbench_controller.dart';
import '../theme/ui_tokens.dart';
import 'home_playbook_view.dart';
import 'render_progress_card.dart';

class AdvisorPanel extends StatelessWidget {
  const AdvisorPanel({
    super.key,
    required this.controller,
    required this.onOpenCalibration,
  });

  final WorkbenchController controller;
  final VoidCallback onOpenCalibration;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final zh = c.isZh;
    final rep = c.triage;
    if (rep == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            height: 36,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            color: UiTokens.bgPanel,
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                zh ? '智能引导' : 'Guided',
                style: const TextStyle(fontSize: UiTokens.fsSm, fontWeight: FontWeight.w700),
              ),
            ),
          ),
          if (c.triageRunning) const LinearProgressIndicator(minHeight: 2),
          if (c.busy) RenderProgressCard(controller: c),
          Padding(
            padding: const EdgeInsets.all(12),
            child: Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: UiTokens.bgElevated,
                borderRadius: BorderRadius.circular(UiTokens.rMd),
              ),
              child: Row(
                children: [
                  Icon(
                    c.triageRunning ? Icons.radar : Icons.touch_app_outlined,
                    size: 16,
                    color: UiTokens.accent,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      c.triageRunning
                          ? (zh ? '光学特征分析中…' : 'Analyzing optics...')
                          : (zh ? '点选左侧素材自动编排' : 'Select a clip to auto-plan'),
                      style: const TextStyle(
                        fontSize: UiTokens.fsXs,
                        color: UiTokens.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      );
    }

    final nonCalWarnings = rep.warnings.where((w) => w.code != 'uncalibrated').toList();
    final isStaticOut = c.currentPlanProducesStaticImage;
    final isVideo = rep.mediaType == 'video';
    final isSeq = rep.mediaType == 'image_sequence';
    final recMode = c.recommendedReconMode;
    final isManualOverride = c.stage2ReconMode != recMode;
    final topCls = rep.diagnostics.topClassesDisplay(zh);
    final flowChips = _buildActiveFlowChips(c, zh, isStaticOut);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          height: 34,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          color: UiTokens.bgPanel,
          child: Row(
            children: [
              Expanded(
                child: Text(
                  zh ? '智能引导' : 'Guided',
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: UiTokens.fsSm, fontWeight: FontWeight.w700),
                ),
              ),
              TextButton(
                key: const Key('btn_switch_to_pro'),
                onPressed: () => c.setWorkspaceTab(WorkspaceTab.proPipeline),
                child: Text(
                  zh ? '专业调色 →' : 'Pro ->',
                  style: const TextStyle(fontSize: UiTokens.fsXs),
                ),
              ),
            ],
          ),
        ),
        if (c.triageRunning) const LinearProgressIndicator(minHeight: 2),
        if (c.busy) RenderProgressCard(controller: c),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            children: [
              // 1. Visual Triage Card (icon badges + sharpness curve, zero prose paragraph)
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: UiTokens.bgElevated,
                  borderRadius: BorderRadius.circular(UiTokens.rMd),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.bolt, size: 15, color: UiTokens.accent),
                        const SizedBox(width: 4),
                        Text(
                          zh ? '自动诊断' : 'Triage',
                          style: const TextStyle(
                            fontSize: UiTokens.fsSm,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const Spacer(),
                        Text(
                          '${rep.elapsedMs.toStringAsFixed(0)} ms',
                          style: UiTokens.monoStyle(
                            fontSize: UiTokens.fsXs,
                            color: UiTokens.textMuted,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        _IconTag(
                          Icons.aspect_ratio,
                          rep.mediaType == 'video'
                              ? '${rep.width}×${rep.height} · ${rep.fps.toStringAsFixed(0)}fps'
                              : '${rep.width}×${rep.height}',
                        ),
                        if (rep.diagnostics.eyepieceDetected)
                          _IconTag(
                            Icons.vignette_outlined,
                            zh ? '目镜黑圈' : 'Eyepiece',
                            highlight: true,
                          ),
                        if (rep.diagnostics.isDarkfield)
                          _IconTag(
                            Icons.contrast,
                            zh ? '暗场' : 'Darkfield',
                            highlight: true,
                          ),
                        if (rep.diagnostics.isLowContrast)
                          _IconTag(
                            Icons.opacity,
                            zh ? '低对比' : 'Low Contrast',
                            highlight: true,
                          ),
                        if (rep.pipelinePlan.reconMode == 'focus_stack' ||
                            rep.diagnostics.zSweepGain >= 1.25)
                          _IconTag(
                            Icons.layers,
                            zh
                                ? '扫焦 ${rep.diagnostics.zSweepGain.toStringAsFixed(2)}×'
                                : 'Z ${rep.diagnostics.zSweepGain.toStringAsFixed(2)}x',
                            highlight: true,
                          ),
                        if (topCls.isNotEmpty)
                          _IconTag(
                            Icons.center_focus_strong,
                            topCls.take(2).join('/'),
                            highlight: true,
                          ),
                      ],
                    ),
                    if (rep.sharpnessCurve.length >= 2) ...[
                      const SizedBox(height: 6),
                      Tooltip(
                        message: zh ? '焦点清晰度随时间起伏曲线' : 'Focus sharpness profile over time',
                        child: Container(
                          height: 22,
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: UiTokens.bgPanel,
                            borderRadius: BorderRadius.circular(UiTokens.rSm),
                          ),
                          child: Row(
                            children: [
                              const Icon(Icons.timeline, size: 13, color: UiTokens.textMuted),
                              const SizedBox(width: 6),
                              Expanded(
                                child: CustomPaint(
                                  size: const Size(double.infinity, 16),
                                  painter: _MiniFocusCurvePainter(rep.sharpnessCurve),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                    if (nonCalWarnings.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      ...nonCalWarnings.map(
                        (w) => Tooltip(
                          message: w.tip(zh),
                          child: Container(
                            margin: const EdgeInsets.only(top: 2),
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                            decoration: BoxDecoration(
                              color: UiTokens.bgWarnSubtle,
                              borderRadius: BorderRadius.circular(UiTokens.rSm),
                            ),
                            child: Row(
                              children: [
                                const Icon(
                                  Icons.warning_amber_rounded,
                                  size: 14,
                                  color: UiTokens.warning,
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    w.title(zh),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: UiTokens.fsXs,
                                      color: UiTokens.warning,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 6),

              // 2. Visual Mode Selector + Inline Animated Before/After GIF Preview
              Container(
                key: const Key('guided_mode_selector_card'),
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: UiTokens.bgElevated,
                  borderRadius: BorderRadius.circular(UiTokens.rMd),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            zh ? '模式' : 'Mode',
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: UiTokens.fsSm,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        if (isManualOverride)
                          TextButton(
                            key: const Key('btn_guided_restore_rec'),
                            onPressed:
                                c.isActiveClipRendering ? null : c.resetToRecommendedPlan,
                            child: Text(
                              zh ? '恢复推荐' : 'Auto',
                              style: const TextStyle(fontSize: UiTokens.fsXs),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Expanded(
                          child: _ModeTile(
                            key: const Key('guided_mode_enhance'),
                            icon: Icons.auto_fix_high,
                            label: zh ? '画质增强' : 'Enhance',
                            recLabel: zh ? '荐' : 'Auto',
                            selected: c.stage2ReconMode == 0,
                            recommended: recMode == 0,
                            enabled: !c.isActiveClipRendering,
                            onTap: () => c.setStage2ReconMode(0),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: _ModeTile(
                            key: const Key('guided_mode_stabilize'),
                            icon: Icons.vibration,
                            label: zh ? '防抖稳像' : 'Stabilize',
                            recLabel: zh ? '荐' : 'Auto',
                            selected: c.stage2ReconMode == 1,
                            recommended: recMode == 1,
                            enabled: !c.isActiveClipRendering && isVideo,
                            onTap: () => c.setStage2ReconMode(1),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Expanded(
                          child: _ModeTile(
                            key: const Key('guided_mode_stack'),
                            icon: Icons.layers,
                            label: zh ? '焦点堆叠' : 'Focus Stack',
                            recLabel: zh ? '荐' : 'Auto',
                            selected: c.stage2ReconMode == 2,
                            recommended: recMode == 2,
                            enabled: !c.isActiveClipRendering && isVideo,
                            onTap: () => c.setStage2ReconMode(2),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: _ModeTile(
                            key: const Key('guided_mode_timelapse'),
                            icon: Icons.timelapse,
                            label: zh ? '延时浓缩' : 'Time-Lapse',
                            recLabel: zh ? '荐' : 'Auto',
                            selected: c.stage2ReconMode == 3,
                            recommended: recMode == 3,
                            enabled: !c.isActiveClipRendering && (isVideo || isSeq),
                            onTap: () => c.setStage2ReconMode(3),
                          ),
                        ),
                      ],
                    ),
                    if (c.stage2ReconMode == 2) ...[
                      const SizedBox(height: 6),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(UiTokens.rSm),
                        child: SizedBox(
                          height: 68,
                          width: double.infinity,
                          child: GuideAbGifBanner(
                            gifAsset: 'assets/guides/focus_stack_ab.gif',
                            leftBadge: zh ? '单焦面扫掠' : 'Z-Sweep',
                            rightBadge: zh ? '全焦面成片' : 'All-in-Focus',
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
                      const SizedBox(height: 6),
                      SizedBox(
                        width: double.infinity,
                        child: SegmentedButton<int>(
                          key: const Key('guided_stack_fusion_dropdown'),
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
                          onSelectionChanged: c.isActiveClipRendering
                              ? null
                              : (s) => c.setStackFusionMode(s.first),
                        ),
                      ),
                      const SizedBox(height: 8),
                      CompactParamSlider(
                        sliderKey: const Key('guided_stack_frames_slider'),
                        label: zh ? '融合帧数' : 'Keyframes',
                        valueText: zh ? '${c.stackMaxFrames} 帧' : '${c.stackMaxFrames} f',
                        min: 8,
                        max: 40,
                        divisions: 32,
                        value: c.stackMaxFrames.toDouble().clamp(8, 40),
                        onDoubleTapReset: () => c.setStackMaxFrames(20),
                        onChanged: c.isActiveClipRendering
                            ? null
                            : (v) => c.setStackMaxFrames(v.round()),
                      ),
                    ],
                    if (c.stage2ReconMode == 3) ...[
                      const SizedBox(height: 6),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(UiTokens.rSm),
                        child: SizedBox(
                          height: 68,
                          width: double.infinity,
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
                        sliderKey: const Key('guided_timelapse_sec_slider'),
                        label: zh ? '成片时长' : 'Duration',
                        valueText: zh
                            ? '${c.timelapseTargetSec.toStringAsFixed(0)} 秒'
                            : '${c.timelapseTargetSec.toStringAsFixed(0)} s',
                        min: 5,
                        max: 30,
                        divisions: 25,
                        value: c.timelapseTargetSec.clamp(5, 30),
                        onDoubleTapReset: () => c.setTimelapseTargetSec(10.0),
                        onChanged:
                            c.isActiveClipRendering ? null : c.setTimelapseTargetSec,
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 6),

              // 3. Visual Pipeline Icon Chain + Compact Calibration Pill
              Container(
                key: const Key('guided_pipeline_card'),
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: UiTokens.bgElevated,
                  borderRadius: BorderRadius.circular(UiTokens.rMd),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            zh ? '管线' : 'Pipeline',
                            style: const TextStyle(
                              fontSize: UiTokens.fsSm,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        Icon(
                          isStaticOut ? Icons.photo_outlined : Icons.compare_outlined,
                          size: 14,
                          color: UiTokens.accentBright,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          isStaticOut
                              ? (zh ? '静帧弹窗' : 'Still')
                              : (zh ? '双路视频' : 'Dual Video'),
                          style: const TextStyle(
                            fontSize: UiTokens.fsXs,
                            color: UiTokens.accentBright,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 3,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        for (var i = 0; i < flowChips.length; i++) ...[
                          if (i > 0)
                            const Icon(
                              Icons.arrow_forward_rounded,
                              size: 12,
                              color: UiTokens.textMuted,
                            ),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
                            decoration: BoxDecoration(
                              color: UiTokens.bgPanel,
                              borderRadius: BorderRadius.circular(UiTokens.rSm),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(flowChips[i].$1, size: 13, color: UiTokens.accent),
                                const SizedBox(width: 4),
                                Text(
                                  flowChips[i].$2,
                                  style: const TextStyle(
                                    fontSize: UiTokens.fsXs,
                                    color: UiTokens.textPrimary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (!c.activeProfile.isCalibrated) ...[
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          const Icon(Icons.straighten, size: 14, color: UiTokens.warning),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              zh ? '未标定 µm' : 'Uncalibrated',
                              style: const TextStyle(
                                fontSize: UiTokens.fsXs,
                                color: UiTokens.textMuted,
                              ),
                            ),
                          ),
                          OutlinedButton(
                            key: const Key('unlock_measure_scale'),
                            onPressed: onOpenCalibration,
                            child: Text(
                              zh ? '标定' : 'Calibrate',
                              style: const TextStyle(fontSize: UiTokens.fsXs),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          color: UiTokens.bgPanel,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: 38,
                child: FilledButton.icon(
                  key: const Key('btn_run_pipeline'),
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
                          isStaticOut ? Icons.layers : Icons.play_arrow_rounded,
                          size: 18,
                        ),
                  label: Text(
                    c.busy
                        ? (c.isActiveClipRendering
                            ? (zh ? '出片中…' : 'Rendering...')
                            : (zh ? '等待队列…' : 'Queued...'))
                        : (isStaticOut
                            ? (zh ? '一键合成全焦面大图' : 'Fuse All-in-Focus')
                            : (zh ? '一键出片' : '1-Click Render')),
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: UiTokens.fsSm, fontWeight: FontWeight.w700),
                  ),
                ),
              ),
              if (c.lastOutput?.ok == true) ...[
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        c.lastOutput!.metricsSummary(zh),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: UiTokens.fsXs, color: UiTokens.success),
                      ),
                    ),
                    if (c.hasStaticResultOutput)
                      TextButton(
                        onPressed: c.openStaticResultModal,
                        child: Text(
                          zh ? '成片 ↗' : 'View ↗',
                          style: const TextStyle(fontSize: UiTokens.fsXs),
                        ),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  List<(IconData, String)> _buildActiveFlowChips(
    WorkbenchController c,
    bool zh,
    bool isStaticOut,
  ) {
    final chips = <(IconData, String)>[];
    if (c.stage1AutoCrop) {
      chips.add((Icons.crop_free, zh ? '裁切' : 'Crop'));
    }
    switch (c.stage2ReconMode) {
      case 1:
        chips.add((Icons.vibration, zh ? '稳像' : 'Stab'));
      case 2:
        chips.add((Icons.layers, zh ? '堆叠' : 'Stack'));
      case 3:
        chips.add((Icons.timelapse, zh ? '延时' : 'TL'));
    }
    if (c.stage3aEnableIsp) {
      chips.add((Icons.auto_awesome, zh ? '显影' : 'ISP'));
    }
    if (c.stage3bEnableAi) {
      chips.add((Icons.center_focus_strong, 'AI'));
    }
    if (chips.isEmpty) {
      chips.add((
        isStaticOut ? Icons.photo_outlined : Icons.play_circle_outline,
        zh ? '直通' : 'Direct',
      ));
    }
    return chips;
  }
}

class _IconTag extends StatelessWidget {
  const _IconTag(this.icon, this.label, {this.highlight = false});

  final IconData icon;
  final String label;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      decoration: BoxDecoration(
        color: highlight ? UiTokens.bgAccentSubtle : UiTokens.bgPanel,
        borderRadius: BorderRadius.circular(UiTokens.rSm),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            icon,
            size: 13,
            color: highlight ? UiTokens.accentBright : UiTokens.textMuted,
          ),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(
              fontSize: UiTokens.fsXs,
              color: highlight ? UiTokens.accentBright : UiTokens.textSecondary,
            ),
          ),
        ],
      ),
    );
  }
}

class _MiniFocusCurvePainter extends CustomPainter {
  const _MiniFocusCurvePainter(this.curve);
  final List<double> curve;

  @override
  void paint(Canvas canvas, Size size) {
    if (curve.length < 2 || size.width <= 2 || size.height <= 2) return;
    final fillPath = Path()..moveTo(0, size.height);
    final linePath = Path();
    var peakX = 0.0;
    var peakY = size.height;
    var maxVal = -1.0;

    for (var i = 0; i < curve.length; i++) {
      final v = curve[i].clamp(0.0, 1.0);
      final x = (i / (curve.length - 1)) * size.width;
      final y = size.height - v * (size.height - 4) - 2;
      fillPath.lineTo(x, y);
      if (i == 0) {
        linePath.moveTo(x, y);
      } else {
        linePath.lineTo(x, y);
      }
      if (v > maxVal) {
        maxVal = v;
        peakX = x;
        peakY = y;
      }
    }
    fillPath
      ..lineTo(size.width, size.height)
      ..close();

    canvas.drawPath(fillPath, Paint()..color = UiTokens.bgAccentSubtle);
    canvas.drawPath(
      linePath,
      Paint()
        ..color = UiTokens.accent
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6,
    );
    canvas.drawCircle(Offset(peakX, peakY), 2.5, Paint()..color = UiTokens.accentBright);
  }

  @override
  bool shouldRepaint(covariant _MiniFocusCurvePainter old) => old.curve != curve;
}

class _ModeTile extends StatelessWidget {
  const _ModeTile({
    super.key,
    required this.icon,
    required this.label,
    required this.recLabel,
    required this.selected,
    required this.recommended,
    required this.enabled,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final String recLabel;
  final bool selected;
  final bool recommended;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final bgColor = !enabled
        ? UiTokens.bgWorkspace
        : selected
            ? UiTokens.bgAccentSubtle
            : UiTokens.bgPanel;
    final fgColor = !enabled
        ? UiTokens.textMuted
        : selected
            ? UiTokens.textPrimary
            : UiTokens.textSecondary;
    final scale = MediaQuery.textScalerOf(context).scale(1.0);

    return LayoutBuilder(
      builder: (context, constraints) {
        final minBadgeWidth = recLabel.length > 2 ? 158.0 : 136.0;
        final showTextRecBadge =
            recommended && constraints.maxWidth >= minBadgeWidth && scale <= 1.05;
        return InkWell(
          onTap: enabled ? onTap : null,
          borderRadius: BorderRadius.circular(UiTokens.rMd),
          child: Container(
            constraints: const BoxConstraints(minHeight: 30),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: bgColor,
              borderRadius: BorderRadius.circular(UiTokens.rMd),
              border: (selected && enabled) ? Border.all(color: UiTokens.borderActive) : null,
            ),
            child: Row(
              children: [
                Icon(icon, size: 15, color: selected && enabled ? UiTokens.accent : fgColor),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: UiTokens.fsXs,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                      color: fgColor,
                    ),
                  ),
                ),
                if (showTextRecBadge)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                    decoration: BoxDecoration(
                      color: UiTokens.bgElevated,
                      borderRadius: BorderRadius.circular(UiTokens.rSm),
                    ),
                    child: Text(
                      recLabel,
                      style: const TextStyle(
                        fontSize: UiTokens.fsXs,
                        color: UiTokens.accentBright,
                      ),
                    ),
                  )
                else if (recommended)
                  Container(
                    width: 6,
                    height: 6,
                    decoration: const BoxDecoration(
                      color: UiTokens.accentBright,
                      shape: BoxShape.circle,
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}
