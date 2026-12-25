import 'package:material_ui/material_ui.dart';

import '../state/workbench_controller.dart';

// Beginner-focused Guided Workspace right panel: plain-language diagnosis + 1-click ordered output.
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
            child: const Align(
              alignment: Alignment.centerLeft,
              child: Text(
                '智能诊断与推荐方案',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
              ),
            ),
          ),
          if (c.triageRunning) const LinearProgressIndicator(minHeight: 2),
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
                    ? '正在后台静默分析光学模式与扫焦特征（视频已即时开播并启用实时物种识别，可随时在左侧目录树继续切换视频）...'
                    : '选择左侧素材即可自动生成推荐处理步骤。',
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
              const Expanded(
                child: Text(
                  '智能诊断与推荐方案',
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                ),
              ),
              TextButton(
                key: const Key('btn_switch_to_pro'),
                onPressed: () => c.setWorkspaceTab(WorkspaceTab.proPipeline),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  minimumSize: Size.zero,
                ),
                child: const Text('专业调色台 →', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
        ),

        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(12),
            children: [
              // 1. Plain-language diagnosis box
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
                        const Text(
                          '素材自动诊断',
                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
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
                      rep.summaryZh,
                      style: const TextStyle(fontSize: 13, height: 1.45, color: Color(0xFFE2E8F0)),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        _Tag('${rep.width}×${rep.height}'),
                        if (rep.mediaType == 'video')
                          _Tag('${rep.durationSec.toStringAsFixed(1)}s · ${rep.fps.toStringAsFixed(0)}fps'),
                        if (rep.diagnostics.eyepieceDetected)
                          const _Tag('检测到目镜黑圈', highlight: true),
                        if (rep.diagnostics.isDarkfield) const _Tag('暗场/偏振', highlight: true),
                        if (rep.diagnostics.isLowContrast) const _Tag('透明低对比', highlight: true),
                        if (rep.diagnostics.zSweepGain >= 1.30)
                          _Tag('扫焦 ${rep.diagnostics.zSweepGain.toStringAsFixed(2)}×', highlight: true),
                        if (rep.diagnostics.topClassesZh.isNotEmpty)
                          _Tag('AI初筛: ${rep.diagnostics.topClassesZh.join("/")}', highlight: true),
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
                          w.titleZh,
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFFFCD34D),
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(w.tipZh, style: const TextStyle(fontSize: 12, height: 1.4)),
                      ],
                    ),
                  ),
                ),
              ],

              const SizedBox(height: 12),

              // 2. Ordered Pipeline Steps Card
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
                        const Expanded(
                          child: Text(
                            '推荐执行顺序（自动串联）',
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                          ),
                        ),
                        TextButton(
                          onPressed: c.busy ? null : c.resetToRecommendedPlan,
                          style: TextButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            minimumSize: Size.zero,
                          ),
                          child: const Text('恢复推荐', style: TextStyle(fontSize: 12)),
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
                                  ? '产出类型：全焦面静态大图（合成后直接弹出成片检视窗）'
                                  : '产出类型：增强成片视频（完成后进入原片/成片共享进度条同步对比）',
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
                          const Expanded(
                            child: Text(
                              '未标定物镜，暂不输出虚构微米比例尺',
                              style: TextStyle(fontSize: 12, color: Color(0xFF9AA3B2)),
                            ),
                          ),
                          OutlinedButton(
                            key: const Key('unlock_measure_scale'),
                            onPressed: onOpenCalibration,
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                              minimumSize: Size.zero,
                            ),
                            child: const Text('去标定解锁', style: TextStyle(fontSize: 12)),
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
                label: const Text('切换到「专业管线」微调平场、曝光、色温与纹理 →',
                    style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
        ),

        // Sticky Bottom Execution Footer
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
                  icon: Icon(
                    isStaticOut ? Icons.layers : Icons.play_arrow_rounded,
                    size: 20,
                  ),
                  label: Text(
                    isStaticOut
                        ? '一键合成全焦面大图（直弹结果窗）'
                        : '按序一键出片（${orderedSteps.length} 步）',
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
                        '已完成：${c.lastOutput!.metricsSummaryZh}',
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
                        child: const Text('弹出成片 ↗', style: TextStyle(fontSize: 12)),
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
