import 'dart:io';
import 'dart:math' as math;
import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../models/triage_models.dart';
import '../state/workbench_controller.dart';
import '../theme/ui_tokens.dart';
import 'comparison_viewer.dart';

enum _StillModalView { splitCompare, singleAfter, singleBefore }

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
    final zh = widget.controller.isZh;
    final defaultName =
        'openscopy_stacked_${DateTime.now().millisecondsSinceEpoch}${p.extension(srcPath).isEmpty ? ".png" : p.extension(srcPath)}';
    final loc = await getSaveLocation(
      suggestedName: defaultName,
      acceptedTypeGroups: [
        XTypeGroup(
          label: zh ? 'PNG 无损图像' : 'PNG Lossless Image',
          extensions: const ['png'],
        ),
      ],
    );
    if (loc == null || loc.path.isEmpty) return;
    await File(srcPath).copy(loc.path);
    if (mounted) {
      setState(() => _savedNotice = zh ? '已保存至 ${loc.path}' : 'Saved to ${loc.path}');
    }
  }

  Future<void> _exportSideBySidePng() async {
    final c = widget.controller;
    final zh = c.isZh;
    final loc = await getSaveLocation(
      suggestedName: 'openscopy_compare_${DateTime.now().millisecondsSinceEpoch}.png',
      acceptedTypeGroups: [
        XTypeGroup(
          label: zh ? 'PNG 左右对比图' : 'PNG Side-by-Side Comparison',
          extensions: const ['png'],
        ),
      ],
    );
    if (loc == null || loc.path.isEmpty) return;
    final ok = await c.exportSideBySideComparison(loc.path);
    if (mounted) {
      setState(() {
        _savedNotice = ok
            ? (zh ? '对比图已导出至 ${loc.path}' : 'Exported side-by-side PNG to ${loc.path}')
            : (zh ? '对比图导出失败' : 'Failed to export side-by-side PNG');
      });
    }
  }

  Future<void> _exportImageJTiff(String afterPath) async {
    final path = await promptAndExportImageJTiff(
      context,
      widget.controller,
      sourceImagePath: afterPath,
    );
    if (path != null && mounted) {
      final zh = widget.controller.isZh;
      setState(() {
        _savedNotice = zh
            ? '已导出带 ImageJ 物理标定头的 TIFF：$path'
            : 'Exported ImageJ calibrated TIFF: $path';
      });
    }
  }

  Future<void> _exportCsv() async {
    final path = await promptAndExportMetrologyCsv(context, widget.controller);
    if (path != null && mounted) {
      final zh = widget.controller.isZh;
      setState(() {
        _savedNotice = zh ? '测量报表已导出至 $path' : 'Exported CSV report to $path';
      });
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
    final zh = c.isZh;
    final out = c.lastOutput;
    if (out == null || !out.ok || out.isVideoOutput) return const SizedBox.shrink();

    final afterPath = out.primaryOutputPath;
    final beforePath =
        out.beforePreviewPath.isNotEmpty && File(out.beforePreviewPath).existsSync()
            ? out.beforePreviewPath
            : (c.triage?.previewRawPath ?? '');
    final hasBefore = beforePath.isNotEmpty && File(beforePath).existsSync();
    final aiRes = out.aiResults;
    final clsCounts = aiRes.classCounts(zh);
    final boxes =
        c.showAiOverlay ? aiRes.boxesAtMs(0, isStaticImage: true) : const <DetectionBox>[];
    final isFocusStack = c.stage2ReconMode == 2 || out.sharpnessGain > 1.05;
    final compactModal = MediaQuery.sizeOf(context).width < 1360;

    return Material(
      key: const Key('static_result_modal'),
      color: UiTokens.bgScrim,
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1220, maxHeight: 840),
            child: Container(
              decoration: BoxDecoration(
                color: UiTokens.bgPanel,
                borderRadius: BorderRadius.circular(UiTokens.rLg),
                border: Border.all(color: UiTokens.borderActive),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0xAA000000),
                    blurRadius: 32,
                    offset: Offset(0, 12),
                  ),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                    decoration: const BoxDecoration(
                      color: UiTokens.bgPanel,
                      borderRadius: BorderRadius.vertical(top: Radius.circular(UiTokens.rLg)),
                      border: Border(bottom: BorderSide(color: UiTokens.borderSubtle)),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.auto_awesome, size: 18, color: UiTokens.accent),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                isFocusStack
                                    ? (zh ? '全焦面焦点堆叠成片已生成' : 'All-in-Focus Stacked Still Ready')
                                    : (zh ? '静态显微增强成片已生成' : 'Enhanced Microscopy Still Ready'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: UiTokens.fsMd,
                                  fontWeight: FontWeight.w700,
                                  color: UiTokens.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '${out.metricsSummary(zh)}'
                                '${clsCounts.isNotEmpty ? (zh ? " · AI检出: " : " · AI: ") + clsCounts.entries.map((e) => "${e.key}x${e.value}").join(" / ") : ""}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: UiTokens.fsXs,
                                  color: UiTokens.textMuted,
                                ),
                              ),
                            ],
                          ),
                        ),
                        SegmentedButton<_StillModalView>(
                          showSelectedIcon: false,
                          segments: [
                            if (hasBefore)
                              ButtonSegment(
                                value: _StillModalView.splitCompare,
                                label: Text(
                                  compactModal
                                      ? (zh ? '滑动对比' : 'Split Wipe')
                                      : (isFocusStack
                                          ? (zh ? '滑动对比 (单帧 vs 全焦)' : 'Split Wipe')
                                          : (zh ? '滑动对比 (原图 vs 成片)' : 'Split Wipe')),
                                  style: const TextStyle(fontSize: UiTokens.fsXs),
                                ),
                              ),
                            ButtonSegment(
                              value: _StillModalView.singleAfter,
                              label: Text(
                                zh ? '成片' : 'Result',
                                style: const TextStyle(fontSize: UiTokens.fsXs),
                              ),
                            ),
                            if (hasBefore)
                              ButtonSegment(
                                value: _StillModalView.singleBefore,
                                label: Text(
                                  isFocusStack
                                      ? (zh ? '最佳单帧' : 'Best Frame')
                                      : (zh ? '原图' : 'Original'),
                                  style: const TextStyle(fontSize: UiTokens.fsXs),
                                ),
                              ),
                          ],
                          selected: {hasBefore ? _view : _StillModalView.singleAfter},
                          onSelectionChanged: (s) => setState(() => _view = s.first),
                        ),
                        const SizedBox(width: 8),
                        FilterChip(
                          selected: c.rulerActive,
                          label: Text(
                            zh ? '标尺' : 'Ruler',
                            style: const TextStyle(fontSize: UiTokens.fsXs),
                          ),
                          visualDensity: VisualDensity.compact,
                          onSelected: (_) => c.toggleRulerTool(),
                        ),
                        if (clsCounts.isNotEmpty) ...[
                          const SizedBox(width: 8),
                          FilterChip(
                            selected: c.showAiOverlay,
                            label: Text(
                              zh ? 'AI框' : 'AI',
                              style: const TextStyle(fontSize: UiTokens.fsXs),
                            ),
                            visualDensity: VisualDensity.compact,
                            onSelected: (_) => c.toggleAiOverlay(),
                          ),
                        ],
                        const SizedBox(width: 8),
                        IconButton(
                          key: const Key('btn_close_static_modal'),
                          tooltip: zh ? '关闭返回工作台' : 'Close back to workbench',
                          onPressed: c.dismissStaticResultModal,
                          icon: const Icon(Icons.close, size: 20),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: Container(
                      color: UiTokens.bgCanvas,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          InteractiveViewer(
                            minScale: 1.0,
                            maxScale: 8.0,
                            panEnabled: !c.rulerActive,
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                _buildImageStage(
                                  afterPath: afterPath,
                                  beforePath: beforePath,
                                  hasBefore: hasBefore,
                                  isFocusStack: isFocusStack,
                                  zh: zh,
                                ),
                                if (boxes.isNotEmpty)
                                  IgnorePointer(
                                    child: CustomPaint(
                                      painter: AiBoxesOverlayPainter(
                                        boxes: boxes,
                                        mediaWidth: out.outputWidth,
                                        mediaHeight: out.outputHeight,
                                        umPerPixel: c.effectiveUmPerPixel,
                                        showMorphCalipers: c.showAiMorphCalipers,
                                        zh: zh,
                                      ),
                                    ),
                                  ),
                                if (c.rulerActive)
                                  MetrologyCanvasLayer(
                                    controller: c,
                                    staticImagePath: afterPath,
                                    topSafeInset: 52.0,
                                    onCalibrate: () =>
                                        widget.onCalibrateFromRuler(c.rulerDistancePx),
                                  ),
                              ],
                            ),
                          ),
                          if (c.rulerActive) ...[
                            Positioned(
                              top: 8,
                              left: 8,
                              right: 8,
                              child: Center(
                                child: MetrologyToolbarDock(controller: c),
                              ),
                            ),
                            MetrologyLoupeLayer(controller: c),
                          ],
                        ],
                      ),
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                    decoration: const BoxDecoration(
                      color: UiTokens.bgPanel,
                      borderRadius: BorderRadius.vertical(bottom: Radius.circular(UiTokens.rLg)),
                      border: Border(top: BorderSide(color: UiTokens.borderSubtle)),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            _savedNotice.isNotEmpty
                                ? _savedNotice
                                : (zh
                                    ? '滚轮 1×–8× 放大细节（标尺与磁吸寻边同步联动）'
                                    : 'Scroll 1x-8x to zoom (synced with vector ruler & edge snap).'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: UiTokens.fsXs,
                              color: _savedNotice.isNotEmpty
                                  ? UiTokens.success
                                  : UiTokens.textMuted,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        OutlinedButton.icon(
                          onPressed: () => _openExternally(File(afterPath).parent.path),
                          icon: const Icon(Icons.folder_open, size: 15),
                          label: Text(
                            compactModal
                                ? (zh ? '目录' : 'Folder')
                                : (zh ? '输出目录' : 'Open Folder'),
                            style: const TextStyle(fontSize: UiTokens.fsXs),
                          ),
                        ),
                        const SizedBox(width: 6),
                        OutlinedButton.icon(
                          key: const Key('btn_static_export_csv'),
                          onPressed: _exportCsv,
                          icon: const Icon(Icons.table_view_outlined, size: 15),
                          label: const Text(
                            'CSV',
                            style: TextStyle(fontSize: UiTokens.fsXs),
                          ),
                        ),
                        const SizedBox(width: 6),
                        OutlinedButton.icon(
                          key: const Key('btn_export_imagej_tiff'),
                          onPressed: () => _exportImageJTiff(afterPath),
                          icon: const Icon(Icons.science_outlined, size: 15),
                          label: Text(
                            compactModal ? 'ImageJ TIFF' : (zh ? '导出 ImageJ TIFF...' : 'ImageJ TIFF...'),
                            style: const TextStyle(fontSize: UiTokens.fsXs),
                          ),
                        ),
                        const SizedBox(width: 6),
                        if (hasBefore) ...[
                          OutlinedButton.icon(
                            key: const Key('btn_export_sbs_png'),
                            onPressed: c.exportingComparison ? null : _exportSideBySidePng,
                            icon: const Icon(Icons.compare, size: 15),
                            label: Text(
                              compactModal
                                  ? (zh ? '对比图' : 'Compare')
                                  : (zh ? '导出左右对比图...' : 'Export Side-by-Side...'),
                              style: const TextStyle(fontSize: UiTokens.fsXs),
                            ),
                          ),
                          const SizedBox(width: 6),
                        ],
                        FilledButton.icon(
                          key: const Key('btn_save_static_png'),
                          onPressed: () => _saveImageAs(afterPath),
                          icon: const Icon(Icons.save_alt, size: 16),
                          label: Text(
                            compactModal
                                ? (zh ? '另存 PNG' : 'Save PNG')
                                : (zh ? '另存为无损 PNG...' : 'Save Lossless PNG...'),
                            style: const TextStyle(fontSize: UiTokens.fsSm),
                          ),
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
    required bool zh,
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
                    isFocusStack
                        ? (zh ? 'A · 最佳单帧（仅局部清晰）' : 'A · Best Single Frame (Shallow DOF)')
                        : (zh ? 'A · 处理前原图' : 'A · Original'),
                  ),
                ),
                Positioned(
                  right: 12,
                  top: 12,
                  child: StageCornerTag(
                    isFocusStack
                        ? (zh ? 'B · 全焦面堆叠成片' : 'B · All-in-Focus Stacked Result')
                        : (zh ? 'B · 显微增强成片' : 'B · OpenScopy Enhanced'),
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

    return content;
  }
}
