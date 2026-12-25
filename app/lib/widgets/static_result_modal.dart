import 'dart:io';
import 'dart:math' as math;
import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../models/triage_models.dart';
import '../state/workbench_controller.dart';
import 'comparison_viewer.dart';

enum _StillModalView { splitCompare, singleAfter, singleBefore }

// Dedicated popup lightbox inspector for static image outputs (e.g. Focus Stacking from video).
class StaticResultModal extends StatefulWidget {
  const StaticResultModal({
    super.key,
    required this.controller,
    required this.onCalibrateFromRuler,
  });

  final WorkbenchController controller;
  final ValueChanged<double> onCalibrateFromRuler;

  @override
  State<StaticResultModal> createState() => _StaticResultModalState();
}

class _StaticResultModalState extends State<StaticResultModal> {
  _StillModalView _view = _StillModalView.splitCompare;
  double _split = 0.52;
  String _savedNotice = '';

  Future<void> _saveImageAs(String srcPath) async {
    final defaultName =
        'openscopy_stacked_${DateTime.now().millisecondsSinceEpoch}${p.extension(srcPath).isEmpty ? ".png" : p.extension(srcPath)}';
    final loc = await getSaveLocation(
      suggestedName: defaultName,
      acceptedTypeGroups: const [
        XTypeGroup(label: 'PNG 无损图像', extensions: ['png']),
      ],
    );
    if (loc == null || loc.path.isEmpty) return;
    await File(srcPath).copy(loc.path);
    if (mounted) {
      setState(() => _savedNotice = '已保存至 ${loc.path}');
    }
  }

  void _openExternally(String targetPath) {
    if (Platform.isWindows) {
      Process.run('explorer', [targetPath]);
    } else if (Platform.isMacOS) {
      Process.run('open', [targetPath]);
    } else {
      Process.run('xdg-open', [targetPath]);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final out = c.lastOutput;
    if (out == null || !out.ok || out.isVideoOutput) return const SizedBox.shrink();

    final afterPath = out.primaryOutputPath;
    final beforePath = out.beforePreviewPath.isNotEmpty && File(out.beforePreviewPath).existsSync()
        ? out.beforePreviewPath
        : (c.triage?.previewRawPath ?? '');
    final hasBefore = beforePath.isNotEmpty && File(beforePath).existsSync();
    final aiRes = out.aiResults;
    final boxes = c.showAiOverlay ? aiRes.boxesAtMs(0, isStaticImage: true) : const <DetectionBox>[];
    final isFocusStack = c.stage2ReconMode == 2 || out.sharpnessGain > 1.05;

    return Material(
      key: const Key('static_result_modal'),
      color: const Color(0xDB06090E),
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1220, maxHeight: 840),
            child: Container(
              decoration: BoxDecoration(
                color: const Color(0xFF121720),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: const Color(0xFF38BDF8), width: 1.2),
                boxShadow: const [
                  BoxShadow(color: Color(0xAA000000), blurRadius: 32, offset: Offset(0, 12)),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // 1. Header bar
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
                    decoration: const BoxDecoration(
                      color: Color(0xFF161D28),
                      borderRadius: BorderRadius.vertical(top: Radius.circular(9)),
                      border: Border(bottom: BorderSide(color: Color(0xFF263142))),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.auto_awesome, size: 18, color: Color(0xFF38BDF8)),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                isFocusStack ? '全焦面焦点堆叠成片已生成' : '静态显微增强成片已生成',
                                style: const TextStyle(
                                  fontSize: 14.5,
                                  fontWeight: FontWeight.w700,
                                  color: Color(0xFFE0F2FE),
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '${out.metricsSummaryZh}'
                                '${aiRes.classCountsZh.isNotEmpty ? " · AI检出: ${aiRes.classCountsZh.entries.map((e) => "${e.key}×${e.value}").join(" / ")}" : ""}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 12, color: Color(0xFF94A3B8)),
                              ),
                            ],
                          ),
                        ),
                        SegmentedButton<_StillModalView>(
                          showSelectedIcon: false,
                          style: const ButtonStyle(visualDensity: VisualDensity.compact),
                          segments: [
                            if (hasBefore)
                              ButtonSegment(
                                value: _StillModalView.splitCompare,
                                label: Text(
                                  isFocusStack ? '滑动对比 (最佳单帧 vs 全焦面)' : '滑动对比 (原图 vs 成片)',
                                  style: const TextStyle(fontSize: 12),
                                ),
                              ),
                            const ButtonSegment(
                              value: _StillModalView.singleAfter,
                              label: Text('仅看成片', style: TextStyle(fontSize: 12)),
                            ),
                            if (hasBefore)
                              ButtonSegment(
                                value: _StillModalView.singleBefore,
                                label: Text(
                                  isFocusStack ? '最佳单帧' : '原图',
                                  style: const TextStyle(fontSize: 12),
                                ),
                              ),
                          ],
                          selected: {hasBefore ? _view : _StillModalView.singleAfter},
                          onSelectionChanged: (s) => setState(() => _view = s.first),
                        ),
                        const SizedBox(width: 10),
                        FilterChip(
                          selected: c.rulerActive,
                          label: const Text('画布标尺', style: TextStyle(fontSize: 12)),
                          visualDensity: VisualDensity.compact,
                          onSelected: (_) => c.toggleRulerTool(),
                        ),
                        if (aiRes.classCountsZh.isNotEmpty) ...[
                          const SizedBox(width: 6),
                          FilterChip(
                            selected: c.showAiOverlay,
                            label: const Text('AI标框', style: TextStyle(fontSize: 12)),
                            visualDensity: VisualDensity.compact,
                            onSelected: (_) => c.toggleAiOverlay(),
                          ),
                        ],
                        const SizedBox(width: 10),
                        IconButton(
                          key: const Key('btn_close_static_modal'),
                          tooltip: '关闭返回工作台',
                          onPressed: c.dismissStaticResultModal,
                          icon: const Icon(Icons.close, size: 20),
                        ),
                      ],
                    ),
                  ),

                  // 2. Main Still Inspection Canvas
                  Expanded(
                    child: Container(
                      color: const Color(0xFF07090D),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          _buildImageStage(
                            afterPath: afterPath,
                            beforePath: beforePath,
                            hasBefore: hasBefore,
                            isFocusStack: isFocusStack,
                            rulerActive: c.rulerActive,
                          ),
                          if (boxes.isNotEmpty)
                            IgnorePointer(
                              child: CustomPaint(
                                painter: AiBoxesOverlayPainter(
                                  boxes: boxes,
                                  mediaWidth: out.outputWidth,
                                  mediaHeight: out.outputHeight,
                                ),
                              ),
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

                  // 3. Footer actions
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                    decoration: const BoxDecoration(
                      color: Color(0xFF141922),
                      borderRadius: BorderRadius.vertical(bottom: Radius.circular(9)),
                      border: Border(top: BorderSide(color: Color(0xFF263142))),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            _savedNotice.isNotEmpty
                                ? _savedNotice
                                : '滚轮可 1×–8× 放大查看微观细节；拖动画面分隔线可对比单帧失焦区域与全焦面合成效果',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              color: _savedNotice.isNotEmpty
                                  ? const Color(0xFF4ADE80)
                                  : const Color(0xFF94A3B8),
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        OutlinedButton.icon(
                          onPressed: () => _openExternally(File(afterPath).parent.path),
                          icon: const Icon(Icons.folder_open, size: 15),
                          label: const Text('打开输出目录', style: TextStyle(fontSize: 12)),
                        ),
                        const SizedBox(width: 8),
                        OutlinedButton.icon(
                          onPressed: () => _openExternally(afterPath),
                          icon: const Icon(Icons.open_in_new, size: 15),
                          label: const Text('系统看图打开', style: TextStyle(fontSize: 12)),
                        ),
                        const SizedBox(width: 8),
                        FilledButton.icon(
                          key: const Key('btn_save_static_png'),
                          onPressed: () => _saveImageAs(afterPath),
                          style: FilledButton.styleFrom(
                            backgroundColor: const Color(0xFF0284C7),
                            foregroundColor: Colors.white,
                          ),
                          icon: const Icon(Icons.save_alt, size: 16),
                          label: const Text('另存为无损 PNG...', style: TextStyle(fontSize: 12.5)),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildImageStage({
    required String afterPath,
    required String beforePath,
    required bool hasBefore,
    required bool isFocusStack,
    required bool rulerActive,
  }) {
    Widget img(String path) => Image.file(
          File(path),
          key: ValueKey(path),
          fit: BoxFit.contain,
          gaplessPlayback: true,
        );

    final effView = hasBefore ? _view : _StillModalView.singleAfter;
    Widget content;
    if (effView == _StillModalView.singleAfter) {
      content = Center(child: img(afterPath));
    } else if (effView == _StillModalView.singleBefore) {
      content = Center(child: img(beforePath));
    } else {
      content = LayoutBuilder(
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
                  left: 14,
                  top: 14,
                  child: StageCornerTag(isFocusStack ? 'A · 最佳单帧（仅局部清晰）' : 'A · 处理前原图'),
                ),
                Positioned(
                  right: 14,
                  top: 14,
                  child: StageCornerTag(
                    isFocusStack ? 'B · 全焦面堆叠成片' : 'B · 显微增强成片',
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

    if (rulerActive) return content;
    return InteractiveViewer(minScale: 1.0, maxScale: 8.0, child: content);
  }
}
