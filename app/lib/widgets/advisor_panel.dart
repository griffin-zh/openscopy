import 'package:material_ui/material_ui.dart';

import '../state/workbench_controller.dart';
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
            height: 38,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: const BoxDecoration(
              color: Color(0xFF161A22),
              border: Border(bottom: BorderSide(color: Color(0xFF262C38))),
            ),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                zh ? '智能诊断与推荐方案' : 'Auto Diagnosis & Guided Plan',
                style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
              ),
            ),
          ),
          if (c.triageRunning) const LinearProgressIndicator(minHeight: 2),
          if (c.busy) RenderProgressCard(controller: c),
          Padding(
            padding: const EdgeInsets.all(14),
            child: Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFF151C26),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: const Color(0xFF29384B)),
              ),
              child: Text(
                c.triageRunning
                    ? (zh
                        ? '正在后台静默分析光学模式与扫焦特征（视频已即时开播并启用实时物种识别，可随时在左侧目录树继续切换视频）...'
                        : 'Analyzing optical modality and Z-sweep profile in background (playback stays live; feel free to switch clips anytime)...')
                    : (zh
                        ? '选择左侧素材即可自动生成推荐处理步骤。'
                        : 'Select a clip on the left to automatically generate a processing plan.'),
                style: const TextStyle(fontSize: 12.5, height: 1.45, color: Color(0xFFCBD5E1)),
              ),
            ),
          ),
        ],
      );
    }

    final nonCalWarnings = rep.warnings.where((w) => w.code != 'uncalibrated').toList();
    final orderedSteps = c.activeOrderedStepLabels;
    final isStaticOut = c.currentPlanProducesStaticImage;
    final isVideo = rep.mediaType == 'video';
    final isSeq = rep.mediaType == 'image_sequence';
    final recMode = c.recommendedReconMode;
    final isManualOverride = c.stage2ReconMode != recMode;
    final topCls = rep.diagnostics.topClassesDisplay(zh);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          height: 38,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: const BoxDecoration(
            color: Color(0xFF161A22),
            border: Border(bottom: BorderSide(color: Color(0xFF262C38))),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  zh ? '智能诊断与推荐方案' : 'Auto Diagnosis & Guided Plan',
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                ),
              ),
              TextButton(
                key: const Key('btn_switch_to_pro'),
                onPressed: () => c.setWorkspaceTab(WorkspaceTab.proPipeline),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  minimumSize: Size.zero,
                ),
                child: Text(
                  zh ? '专业调色台 →' : 'Pro Grading ->',
                  style: const TextStyle(fontSize: 12),
                ),
              ),
            ],
          ),
        ),
        if (c.triageRunning) const LinearProgressIndicator(minHeight: 2),
        if (c.busy) RenderProgressCard(controller: c),

        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(12),
            children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFF161D27),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: const Color(0xFF2A394A)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.bolt, size: 16, color: Color(0xFF38BDF8)),
                        const SizedBox(width: 4),
                        Text(
                          zh ? '素材自动诊断' : 'Media Triage',
                          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                        ),
                        const Spacer(),
                        Text(
                          '${rep.elapsedMs.toStringAsFixed(0)} ms',
                          style: const TextStyle(fontSize: 12, color: Color(0xFF8B95A5)),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      rep.summary(zh),
                      style: const TextStyle(fontSize: 13, height: 1.45, color: Color(0xFFE2E8F0)),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        _Tag('${rep.width}x${rep.height}'),
                        if (rep.mediaType == 'video')
                          _Tag('${rep.durationSec.toStringAsFixed(1)}s · ${rep.fps.toStringAsFixed(0)}fps'),
                        if (rep.diagnostics.eyepieceDetected)
                          _Tag(zh ? '检测到目镜黑圈' : 'Eyepiece Circle', highlight: true),
                        if (rep.diagnostics.isDarkfield)
                          _Tag(zh ? '暗场/偏振' : 'Darkfield/Polarized', highlight: true),
                        if (rep.diagnostics.isLowContrast)
                          _Tag(zh ? '透明低对比' : 'Low Contrast', highlight: true),
                        if (rep.pipelinePlan.reconMode == 'focus_stack' ||
                            rep.diagnostics.zSweepGain >= 1.25)
                          _Tag(
                            zh
                                ? '扫焦 ${rep.diagnostics.zSweepGain.toStringAsFixed(2)}×'
                                : 'Z-Sweep ${rep.diagnostics.zSweepGain.toStringAsFixed(2)}x',
                            highlight: true,
                          ),
                        if (topCls.isNotEmpty)
                          _Tag(
                            zh ? 'AI初筛: ${topCls.join("/")}' : 'AI: ${topCls.join("/")}',
                            highlight: true,
                          ),
                      ],
                    ),
                  ],
                ),
              ),

              if (nonCalWarnings.isNotEmpty) ...[
                const SizedBox(height: 10),
                ...nonCalWarnings.map(
                  (w) => Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: const Color(0xFF261E12),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: const Color(0xFF6B4F1D)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          w.title(zh),
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFFFCD34D),
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(w.tip(zh), style: const TextStyle(fontSize: 12, height: 1.4)),
                      ],
                    ),
                  ),
                ),
              ],

              const SizedBox(height: 12),

              Container(
                key: const Key('guided_mode_selector_card'),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFF151921),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: const Color(0xFF262C38)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            zh ? '处理模式（可随时手动切换）' : 'Processing Mode (Manual Override)',
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                          ),
                        ),
                        if (isManualOverride)
                          TextButton(
                            key: const Key('btn_guided_restore_rec'),
                            onPressed: c.isActiveClipRendering ? null : c.resetToRecommendedPlan,
                            style: TextButton.styleFrom(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              minimumSize: Size.zero,
                            ),
                            child: Text(
                              zh ? '恢复推荐' : 'Reset Auto',
                              style: const TextStyle(fontSize: 12),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: _ModeTile(
                            key: const Key('guided_mode_enhance'),
                            icon: Icons.auto_fix_high,
                            label: zh ? '画质增强' : 'Enhance',
                            recLabel: zh ? '推荐' : 'Auto',
                            selected: c.stage2ReconMode == 0,
                            recommended: recMode == 0,
                            enabled: !c.isActiveClipRendering,
                            onTap: () => c.setStage2ReconMode(0),
                          ),
                        ),
                        const SizedBox(width: 7),
                        Expanded(
                          child: _ModeTile(
                            key: const Key('guided_mode_stabilize'),
                            icon: Icons.vibration,
                            label: zh ? '防抖稳像' : 'Stabilize',
                            recLabel: zh ? '推荐' : 'Auto',
                            selected: c.stage2ReconMode == 1,
                            recommended: recMode == 1,
                            enabled: !c.isActiveClipRendering && isVideo,
                            onTap: () => c.setStage2ReconMode(1),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 7),
                    Row(
                      children: [
                        Expanded(
                          child: _ModeTile(
                            key: const Key('guided_mode_stack'),
                            icon: Icons.layers,
                            label: zh ? '焦点堆叠' : 'Focus Stack',
                            recLabel: zh ? '推荐' : 'Auto',
                            selected: c.stage2ReconMode == 2,
                            recommended: recMode == 2,
                            enabled: !c.isActiveClipRendering && isVideo,
                            onTap: () => c.setStage2ReconMode(2),
                          ),
                        ),
                        const SizedBox(width: 7),
                        Expanded(
                          child: _ModeTile(
                            key: const Key('guided_mode_timelapse'),
                            icon: Icons.timelapse,
                            label: zh ? '延时浓缩' : 'Time-Lapse',
                            recLabel: zh ? '推荐' : 'Auto',
                            selected: c.stage2ReconMode == 3,
                            recommended: recMode == 3,
                            enabled: !c.isActiveClipRendering && (isVideo || isSeq),
                            onTap: () => c.setStage2ReconMode(3),
                          ),
                        ),
                      ],
                    ),
                    if (c.stage2ReconMode == 2) ...[
                      const SizedBox(height: 10),
                      DropdownButtonFormField<int>(
                        key: const Key('guided_stack_fusion_dropdown'),
                        isExpanded: true,
                        initialValue: c.stackFusionMode,
                        decoration: InputDecoration(
                          labelText: zh ? '焦点堆叠融合方式' : 'Focus Stacking Fusion Method',
                          border: const OutlineInputBorder(),
                          isDense: true,
                        ),
                        items: [
                          DropdownMenuItem(
                            value: 0,
                            child: Text(
                              zh ? '多尺度极大值 (花粉刺 / 纤毛边缘更锐)' : 'Multi-Scale PMax (Pollen Spines & Fine Hairs)',
                              style: const TextStyle(fontSize: 12),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          DropdownMenuItem(
                            value: 1,
                            child: Text(
                              zh ? '连续焦面引导 (叶片组织 / 平整晶体)' : 'Depth-Map Guided DMap (Smooth Surfaces & Crystals)',
                              style: const TextStyle(fontSize: 12),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                        onChanged:
                            c.isActiveClipRendering ? null : (v) => c.setStackFusionMode(v ?? 0),
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              zh ? '最大融合帧数' : 'Max Keyframes',
                              style: const TextStyle(fontSize: 12, color: Color(0xFFCBD5E1)),
                            ),
                          ),
                          Text(
                            zh ? '${c.stackMaxFrames} 帧' : '${c.stackMaxFrames} frames',
                            style: const TextStyle(
                              fontSize: 12,
                              fontFamily: 'Consolas',
                              color: Color(0xFFE0F2FE),
                            ),
                          ),
                        ],
                      ),
                      Slider(
                        key: const Key('guided_stack_frames_slider'),
                        min: 8,
                        max: 40,
                        divisions: 32,
                        value: c.stackMaxFrames.toDouble().clamp(8, 40),
                        onChanged:
                            c.isActiveClipRendering ? null : (v) => c.setStackMaxFrames(v.round()),
                      ),
                    ],
                    if (c.stage2ReconMode == 3) ...[
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              zh ? '延时目标时长' : 'Target Duration',
                              style: const TextStyle(fontSize: 12, color: Color(0xFFCBD5E1)),
                            ),
                          ),
                          Text(
                            zh
                                ? '${c.timelapseTargetSec.toStringAsFixed(0)} 秒'
                                : '${c.timelapseTargetSec.toStringAsFixed(0)} s',
                            style: const TextStyle(
                              fontSize: 12,
                              fontFamily: 'Consolas',
                              color: Color(0xFFE0F2FE),
                            ),
                          ),
                        ],
                      ),
                      Slider(
                        key: const Key('guided_timelapse_sec_slider'),
                        min: 5,
                        max: 30,
                        divisions: 25,
                        value: c.timelapseTargetSec.clamp(5, 30),
                        onChanged: c.isActiveClipRendering ? null : c.setTimelapseTargetSec,
                      ),
                    ],
                  ],
                ),
              ),

              const SizedBox(height: 10),

              Container(
                key: const Key('guided_pipeline_card'),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFF151921),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: const Color(0xFF262C38)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            isManualOverride
                                ? (zh ? '当前执行顺序（已手动切换）' : 'Active Pipeline Order (Manual)')
                                : (zh ? '推荐执行顺序（自动串联）' : 'Recommended Pipeline Order'),
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                          ),
                        ),
                        TextButton(
                          onPressed: c.isActiveClipRendering ? null : c.resetToRecommendedPlan,
                          style: TextButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            minimumSize: Size.zero,
                          ),
                          child: Text(
                            zh ? '恢复推荐' : 'Reset Auto',
                            style: const TextStyle(fontSize: 12),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    ...List.generate(orderedSteps.length, (i) {
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 7),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Container(
                              width: 22,
                              height: 22,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: const Color(0xFF0284C7),
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Text(
                                '${i + 1}',
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                orderedSteps[i],
                                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
                              ),
                            ),
                          ],
                        ),
                      );
                    }),
                    const SizedBox(height: 4),
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: const Color(0xFF111C28),
                        borderRadius: BorderRadius.circular(5),
                        border: Border.all(color: const Color(0xFF1E3A54)),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            isStaticOut ? Icons.layers_outlined : Icons.compare_outlined,
                            size: 15,
                            color: const Color(0xFF7DD3FC),
                          ),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Text(
                              isStaticOut
                                  ? (zh
                                      ? '产出类型：全焦面静态大图（合成后直接弹出成片检视窗）'
                                      : 'Output: All-in-focus high-res PNG (opens directly in lightbox)')
                                  : (zh
                                      ? '产出类型：增强成片视频（完成后进入原片/成片共享进度条同步对比）'
                                      : 'Output: Enhanced H.264 MP4 (opens in synchronized dual-video comparison)'),
                              style: const TextStyle(fontSize: 12, color: Color(0xFFBAE6FD)),
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (!c.activeProfile.isCalibrated) ...[
                      const Divider(height: 16, color: Color(0xFF262C38)),
                      Row(
                        children: [
                          const Icon(Icons.lock_outline, size: 15, color: Color(0xFFFBBF24)),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              zh
                                  ? '未标定物镜，暂不输出虚构微米比例尺'
                                  : 'Uncalibrated objective: fake µm scale bar is suppressed',
                              style: const TextStyle(fontSize: 12, color: Color(0xFF9AA3B2)),
                            ),
                          ),
                          OutlinedButton(
                            key: const Key('unlock_measure_scale'),
                            onPressed: onOpenCalibration,
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                              minimumSize: Size.zero,
                            ),
                            child: Text(
                              zh ? '去标定解锁' : 'Calibrate',
                              style: const TextStyle(fontSize: 12),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),

              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: () => c.setWorkspaceTab(WorkspaceTab.proPipeline),
                icon: const Icon(Icons.tune, size: 15),
                label: Text(
                  zh
                      ? '切换到「专业管线」微调平场、曝光、色温与纹理 →'
                      : 'Switch to Pro Pipeline for fine flat-field, WB & texture controls ->',
                  style: const TextStyle(fontSize: 12),
                ),
              ),
            ],
          ),
        ),

        Container(
          padding: const EdgeInsets.all(12),
          decoration: const BoxDecoration(
            color: Color(0xFF161A22),
            border: Border(top: BorderSide(color: Color(0xFF262C38))),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: 38,
                child: FilledButton.icon(
                  key: const Key('btn_run_pipeline'),
                  onPressed: c.busy ? null : c.runOrderedPipeline,
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF0284C7),
                    foregroundColor: Colors.white,
                  ),
                  icon: c.busy
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.2,
                            color: Colors.white,
                          ),
                        )
                      : Icon(
                          isStaticOut ? Icons.layers : Icons.play_arrow_rounded,
                          size: 20,
                        ),
                  label: Text(
                    c.busy
                        ? (c.isActiveClipRendering
                            ? (zh ? '后台出片中（可继续播放与浏览）...' : 'Rendering in background...')
                            : (zh
                                ? '等待 ${c.renderingClipName ?? "后台任务"} 出片完成...'
                                : 'Waiting for ${c.renderingClipName ?? "background job"}...'))
                        : (isStaticOut
                            ? (zh ? '一键合成全焦面大图（直弹结果窗）' : '1-Click Fuse All-in-Focus Image')
                            : (zh
                                ? '按序一键出片（${orderedSteps.length} 步）'
                                : '1-Click Render (${orderedSteps.length} Steps)')),
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
                  ),
                ),
              ),
              if (c.lastOutput?.ok == true) ...[
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        zh
                            ? '已完成：${c.lastOutput!.metricsSummary(true)}'
                            : 'Done: ${c.lastOutput!.metricsSummary(false)}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12, color: Color(0xFF4ADE80)),
                      ),
                    ),
                    if (c.hasStaticResultOutput)
                      TextButton(
                        onPressed: c.openStaticResultModal,
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          minimumSize: Size.zero,
                        ),
                        child: Text(
                          zh ? '弹出成片 ↗' : 'View Still ↗',
                          style: const TextStyle(fontSize: 12),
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
}

class _Tag extends StatelessWidget {
  const _Tag(this.label, {this.highlight = false});
  final String label;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: highlight ? const Color(0xFF132A3A) : const Color(0xFF1B202B),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: highlight ? const Color(0xFF0284C7) : const Color(0xFF2C3444)),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          color: highlight ? const Color(0xFFBAE6FD) : const Color(0xFFCBD5E1),
        ),
      ),
    );
  }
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
    final borderColor = !enabled
        ? const Color(0xFF202530)
        : selected
            ? const Color(0xFF38BDF8)
            : const Color(0xFF2C3444);
    final bgColor = !enabled
        ? const Color(0xFF11141B)
        : selected
            ? const Color(0xFF132A3A)
            : const Color(0xFF181D27);
    final fgColor = !enabled
        ? const Color(0xFF525C6D)
        : selected
            ? const Color(0xFFE0F2FE)
            : const Color(0xFFCBD5E1);
    return InkWell(
      onTap: enabled ? onTap : null,
      borderRadius: BorderRadius.circular(5),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
        decoration: BoxDecoration(
          color: bgColor,
          borderRadius: BorderRadius.circular(5),
          border: Border.all(color: borderColor),
        ),
        child: Row(
          children: [
            Icon(icon, size: 15, color: selected && enabled ? const Color(0xFF38BDF8) : fgColor),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                label,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: fgColor,
                ),
              ),
            ),
            if (recommended)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                decoration: BoxDecoration(
                  color: const Color(0xFF0C4A6E),
                  borderRadius: BorderRadius.circular(3),
                ),
                child: Text(
                  recLabel,
                  style: const TextStyle(fontSize: 10, color: Color(0xFF7DD3FC)),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
