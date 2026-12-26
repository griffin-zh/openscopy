import 'package:material_ui/material_ui.dart';

import '../state/workbench_controller.dart';

Future<void> showConfirmCancelPipelineDialog(
  BuildContext context,
  WorkbenchController controller,
) async {
  if (!controller.busy || controller.renderCancelling) return;
  final zh = controller.isZh;
  final pct = (controller.renderProgress * 100).round();
  final clipName = controller.renderingClipName ?? (zh ? '当前素材' : 'current clip');
  final stage = controller.renderStageLabel.isNotEmpty ? ' · ${controller.renderStageLabel}' : '';

  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      key: const Key('dialog_confirm_cancel_pipeline'),
      backgroundColor: const Color(0xFF161B24),
      title: Row(
        children: [
          const Icon(Icons.warning_amber_rounded, color: Color(0xFFF87171), size: 20),
          const SizedBox(width: 8),
          Text(
            zh ? '确认强制取消出片？' : 'Cancel Running Pipeline?',
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
          ),
        ],
      ),
      content: Text(
        zh
            ? '后台正在处理「$clipName」（进度 $pct%$stage）。\n强制取消后将立即中止当前管线并清理未完成的临时文件，是否确认取消？'
            : 'Processing "$clipName" ($pct%$stage).\nAborting will immediately stop the pipeline and discard unfinished temporary files. Cancel now?',
        style: const TextStyle(fontSize: 13, height: 1.45, color: Color(0xFFCBD5E1)),
      ),
      actions: [
        TextButton(
          key: const Key('btn_cancel_dialog_keep'),
          onPressed: () => Navigator.of(ctx).pop(false),
          child: Text(zh ? '继续出片' : 'Keep Rendering'),
        ),
        FilledButton(
          key: const Key('btn_cancel_dialog_confirm'),
          onPressed: () => Navigator.of(ctx).pop(true),
          style: FilledButton.styleFrom(
            backgroundColor: const Color(0xFFDC2626),
            foregroundColor: Colors.white,
          ),
          child: Text(zh ? '确认强制取消' : 'Abort Now'),
        ),
      ],
    ),
  );

  if (confirmed == true) {
    controller.cancelRunningPipeline();
  }
}

class RenderProgressCard extends StatelessWidget {
  const RenderProgressCard({
    super.key,
    required this.controller,
    this.margin = const EdgeInsets.fromLTRB(12, 10, 12, 0),
  });

  final WorkbenchController controller;
  final EdgeInsetsGeometry margin;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final zh = c.isZh;
    final activeRender = c.isActiveClipRendering;
    final cancelling = c.renderCancelling;
    final pct = (c.renderProgress * 100).round();
    final hasDeterminate = !cancelling && c.renderProgress > 0.0;
    final stepPrefix = (c.renderStepIndex > 0 && c.renderTotalSteps > 0)
        ? (zh
            ? '步骤 ${c.renderStepIndex}/${c.renderTotalSteps} · '
            : 'Step ${c.renderStepIndex}/${c.renderTotalSteps} · ')
        : '';
    final stageText = c.renderStageLabel.isNotEmpty
        ? '$stepPrefix${c.renderStageLabel}'
        : (c.busyMessage.isNotEmpty ? c.busyMessage : (zh ? '正在处理...' : 'Processing...'));

    return Container(
      key: const Key('right_panel_render_spinner'),
      margin: margin,
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 9),
      decoration: BoxDecoration(
        color: cancelling ? const Color(0xFF28171A) : const Color(0xFF102436),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: cancelling ? const Color(0xFFB91C1C) : const Color(0xFF0284C7),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: cancelling ? const Color(0xFFF87171) : const Color(0xFF38BDF8),
                ),
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  cancelling
                      ? (zh ? '正在强制取消...' : 'Cancelling...')
                      : (activeRender
                          ? (zh ? '后台出片中（可继续播放与切换）' : 'Rendering in background (playback stays live)')
                          : (zh
                              ? '后台出片：${c.renderingClipName ?? ""}'
                              : 'Rendering: ${c.renderingClipName ?? ""}')),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: cancelling ? const Color(0xFFFECACA) : const Color(0xFFBAE6FD),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Text(
                cancelling ? '--' : '$pct%',
                key: const Key('right_panel_render_pct'),
                style: const TextStyle(
                  fontSize: 12,
                  fontFamily: 'Consolas',
                  fontWeight: FontWeight.w700,
                  color: Color(0xFFE0F2FE),
                ),
              ),
            ],
          ),
          const SizedBox(height: 7),
          ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: LinearProgressIndicator(
              key: const Key('right_panel_render_progress'),
              value: hasDeterminate ? c.renderProgress : null,
              minHeight: 5,
              backgroundColor: const Color(0xFF1E293B),
              color: cancelling ? const Color(0xFFEF4444) : const Color(0xFF38BDF8),
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: Text(
                  stageText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11.5, color: Color(0xFF94A3B8)),
                ),
              ),
              if (!activeRender)
                TextButton(
                  key: const Key('btn_focus_rendering_clip'),
                  onPressed: c.focusRenderingClip,
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    minimumSize: Size.zero,
                  ),
                  child: Text(zh ? '查看 →' : 'View ->', style: const TextStyle(fontSize: 11.5)),
                ),
              const SizedBox(width: 4),
              OutlinedButton(
                key: const Key('btn_force_cancel_pipeline'),
                onPressed: cancelling ? null : () => showConfirmCancelPipelineDialog(context, c),
                style: OutlinedButton.styleFrom(
                  foregroundColor: const Color(0xFFFCA5A5),
                  side: const BorderSide(color: Color(0xFF991B1B)),
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: Text(
                  cancelling ? (zh ? '取消中' : 'Aborting') : (zh ? '强制取消' : 'Cancel'),
                  style: const TextStyle(fontSize: 11.5),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
