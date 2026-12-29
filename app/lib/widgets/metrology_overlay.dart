import 'dart:async';
import 'dart:math' as math;
import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart' show HardwareKeyboard;
import 'package:material_ui/material_ui.dart';

import '../models/metrology_models.dart';
import '../models/triage_models.dart';
import '../state/workbench_controller.dart';
import '../theme/ui_tokens.dart';

Future<String?> promptAndExportMetrologyCsv(
  BuildContext context,
  WorkbenchController c,
) async {
  final zh = c.isZh;
  final loc = await getSaveLocation(
    suggestedName: 'openscopy_metrology_${DateTime.now().millisecondsSinceEpoch}.csv',
    acceptedTypeGroups: [
      XTypeGroup(
        label: zh ? 'CSV 测量统计报表' : 'CSV Metrology Report',
        extensions: const ['csv'],
      ),
    ],
  );
  if (loc == null || loc.path.isEmpty) return null;
  final ok = await c.exportMetrologyCsv(loc.path);
  if (context.mounted) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? (zh ? '已导出测量 CSV：${loc.path}' : 'Exported CSV: ${loc.path}')
              : (zh ? 'CSV 导出失败' : 'Failed to export CSV'),
        ),
      ),
    );
  }
  return ok ? loc.path : null;
}

Future<String?> promptAndExportImageJTiff(
  BuildContext context,
  WorkbenchController c, {
  String? sourceImagePath,
}) async {
  final zh = c.isZh;
  final loc = await getSaveLocation(
    suggestedName: 'openscopy_calibrated_${DateTime.now().millisecondsSinceEpoch}.tif',
    acceptedTypeGroups: [
      XTypeGroup(
        label: zh ? 'ImageJ 物理标定无损 TIFF' : 'ImageJ Calibrated Lossless TIFF',
        extensions: const ['tif', 'tiff'],
      ),
    ],
  );
  if (loc == null || loc.path.isEmpty) return null;
  final ok = await c.exportCalibratedImageJTiff(
    loc.path,
    sourceImagePath: sourceImagePath,
  );
  if (context.mounted) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? (zh
                  ? '已导出带 ImageJ 标定头的无损 TIFF：${loc.path}'
                  : 'Exported ImageJ calibrated TIFF: ${loc.path}')
              : (zh ? '当前无可用静态帧导出 TIFF' : 'No static frame available for TIFF export'),
        ),
      ),
    );
  }
  return ok ? loc.path : null;
}

class MetrologyOverlayWidget extends StatelessWidget {
  const MetrologyOverlayWidget({
    super.key,
    required this.controller,
    required this.onCalibrate,
    this.isSplitSideBySide = false,
    this.staticImagePath,
    this.showFloatingToolbar = true,
  });

  final WorkbenchController controller;
  final VoidCallback onCalibrate;
  final bool isSplitSideBySide;
  final String? staticImagePath;
  final bool showFloatingToolbar;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        MetrologyCanvasLayer(
          controller: controller,
          onCalibrate: onCalibrate,
          isSplitSideBySide: isSplitSideBySide,
          staticImagePath: staticImagePath,
          topSafeInset: showFloatingToolbar ? 52.0 : 8.0,
        ),
        if (showFloatingToolbar)
          Positioned(
            top: 8,
            left: 8,
            right: 8,
            child: Center(
              child: MetrologyToolbarDock(controller: controller),
            ),
          ),
        MetrologyLoupeLayer(controller: controller),
      ],
    );
  }
}

class MetrologyToolbarDock extends StatelessWidget {
  const MetrologyToolbarDock({super.key, required this.controller});

  final WorkbenchController controller;

  static IconData _toolIcon(MetrologyTool tool) {
    switch (tool) {
      case MetrologyTool.line:
        return Icons.straighten;
      case MetrologyTool.parallel:
        return Icons.view_stream_outlined;
      case MetrologyTool.circle3Pt:
        return Icons.panorama_fish_eye;
      case MetrologyTool.angle3Pt:
        return Icons.architecture;
      case MetrologyTool.polygonArea:
        return Icons.pentagon_outlined;
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final zh = c.isZh;
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 700;
        return Container(
          key: const Key('metrology_floating_dock'),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
          decoration: BoxDecoration(
            color: UiTokens.bgElevated,
            borderRadius: BorderRadius.circular(UiTokens.rMd),
            border: Border.all(color: UiTokens.borderSubtle),
          ),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final tool in MetrologyTool.values) ...[
                  _DockToolPill(
                    buttonKey: Key('metrology_tool_${tool.name}'),
                    icon: _toolIcon(tool),
                    label: tool.shortLabel(zh),
                    selected: c.activeMetrologyTool == tool,
                    showText: !compact || c.activeMetrologyTool == tool,
                    onTap: () => c.setMetrologyTool(tool),
                  ),
                  const SizedBox(width: 4),
                ],
                Container(
                  width: 1,
                  height: 20,
                  margin: const EdgeInsets.symmetric(horizontal: 2),
                  color: UiTokens.borderSubtle,
                ),
                const SizedBox(width: 2),
                _DockToolPill(
                  buttonKey: const Key('btn_metrology_edge_snap'),
                  icon: Icons.my_location,
                  label: zh ? '磁吸' : 'Snap',
                  selected: c.edgeSnapEnabled,
                  showText: !compact,
                  onTap: c.toggleEdgeSnap,
                ),
                if (c.activeMetrologyTool == MetrologyTool.polygonArea &&
                    c.draftPointsNorm.length >= 3) ...[
                  const SizedBox(width: 4),
                  _DockToolPill(
                    buttonKey: const Key('btn_metrology_finish_poly'),
                    icon: Icons.check_circle_outline,
                    label: zh ? '闭合' : 'Close',
                    selected: true,
                    showText: true,
                    onTap: c.finishPolygonDraft,
                  ),
                ],
                const SizedBox(width: 4),
                _DockToolPill(
                  buttonKey: const Key('btn_metrology_export_csv'),
                  icon: Icons.table_view_outlined,
                  label: 'CSV',
                  selected: false,
                  showText: true,
                  onTap: () => promptAndExportMetrologyCsv(context, c),
                ),
                if (c.measurements.isNotEmpty || c.draftPointsNorm.isNotEmpty) ...[
                  const SizedBox(width: 4),
                  _DockToolPill(
                    buttonKey: const Key('btn_metrology_clear_all'),
                    icon: Icons.delete_sweep_outlined,
                    label: zh ? '清空' : 'Clear',
                    selected: false,
                    showText: false,
                    onTap: c.clearAllMeasurements,
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

class _DockToolPill extends StatelessWidget {
  const _DockToolPill({
    required this.buttonKey,
    required this.icon,
    required this.label,
    required this.selected,
    required this.showText,
    required this.onTap,
  });

  final Key buttonKey;
  final IconData icon;
  final String label;
  final bool selected;
  final bool showText;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final fg = selected ? UiTokens.accentBright : UiTokens.textSecondary;
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: Tooltip(
        message: label,
        child: InkWell(
          key: buttonKey,
          borderRadius: BorderRadius.circular(UiTokens.rSm),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 30, minHeight: 29),
            child: Container(
              padding: EdgeInsets.symmetric(horizontal: showText ? 8 : 6, vertical: 4),
              decoration: BoxDecoration(
                color: selected ? UiTokens.bgAccentSubtle : UiTokens.bgPanel,
                borderRadius: BorderRadius.circular(UiTokens.rSm),
                border: selected ? Border.all(color: UiTokens.borderActive) : null,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 14, color: fg),
                  if (showText) ...[
                    const SizedBox(width: 4),
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: UiTokens.fsXs,
                        fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                        color: fg,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class MetrologyCanvasLayer extends StatefulWidget {
  const MetrologyCanvasLayer({
    super.key,
    required this.controller,
    required this.onCalibrate,
    this.isSplitSideBySide = false,
    this.staticImagePath,
    this.topSafeInset = 52.0,
  });

  final WorkbenchController controller;
  final VoidCallback onCalibrate;
  final bool isSplitSideBySide;
  final String? staticImagePath;
  final double topSafeInset;

  @override
  State<MetrologyCanvasLayer> createState() => _MetrologyCanvasLayerState();
}

class _MetrologyCanvasLayerState extends State<MetrologyCanvasLayer> {
  String? _draggingId;
  int _draggingVertex = -1;
  bool _draggingNewLine = false;
  String? _newLineId;
  bool _snapInFlight = false;
  Offset? _pendingSnapRawNorm;

  BoxFitImageTransform _buildTransform(Size stageSize) {
    final c = widget.controller;
    final cw = c.activeImageWidth > 0 ? c.activeImageWidth : 1280;
    final ch = c.activeImageHeight > 0 ? c.activeImageHeight : 720;
    Rect? sub;
    if (widget.isSplitSideBySide && stageSize.width > 20) {
      sub = Rect.fromLTWH(
        (stageSize.width + 2.0) * 0.5,
        0.0,
        (stageSize.width - 2.0) * 0.5,
        stageSize.height,
      );
    }
    return BoxFitImageTransform.fromViewport(
      viewportSize: stageSize,
      canvasWidth: cw,
      canvasHeight: ch,
      subViewport: sub,
    );
  }

  ({String id, int vertexIdx})? _hitTestVertex(
    Offset localPos,
    BoxFitImageTransform xf,
  ) {
    const hitRadius = 14.0;
    var bestDist = hitRadius;
    ({String id, int vertexIdx})? best;
    for (final m in widget.controller.measurements.reversed) {
      for (var i = 0; i < m.pointsNorm.length; i++) {
        final scr = xf.imageNormToScreen(m.pointsNorm[i]);
        final d = (scr - localPos).distance;
        if (d <= bestDist) {
          bestDist = d;
          best = (id: m.id, vertexIdx: i);
        }
      }
    }
    return best;
  }

  String? _hitTestShapeAnchor(Offset localPos, BoxFitImageTransform xf) {
    for (final m in widget.controller.measurements.reversed) {
      final scr = xf.imageNormToScreen(m.anchorNorm());
      if ((scr - localPos).distance <= 24.0) return m.id;
    }
    return null;
  }

  Offset _applyShiftConstraintIfNeeded(
    Offset rawNorm, {
    required MetrologyTool tool,
    Offset? anchorNorm,
  }) {
    if (tool != MetrologyTool.line || anchorNorm == null) return rawNorm;
    final shift = HardwareKeyboard.instance.isShiftPressed;
    if (!shift) return rawNorm;
    final c = widget.controller;
    return MetrologyGeometry.constrainShiftOrtho(
      anchorNorm,
      rawNorm,
      c.activeImageWidth > 0 ? c.activeImageWidth : 1280,
      c.activeImageHeight > 0 ? c.activeImageHeight : 720,
    );
  }

  Future<void> _scheduleSnapForActiveVertex(Offset rawNorm) async {
    _pendingSnapRawNorm = rawNorm;
    if (_snapInFlight) return;
    _snapInFlight = true;
    try {
      while (_pendingSnapRawNorm != null && mounted) {
        final target = _pendingSnapRawNorm!;
        _pendingSnapRawNorm = null;
        final sample = await widget.controller.snapAndSamplePoint(
          target,
          staticImagePath: widget.staticImagePath,
        );
        if (!mounted) return;
        final id = _draggingNewLine ? _newLineId : _draggingId;
        final vIdx = _draggingNewLine ? 1 : _draggingVertex;
        if (id != null && vIdx >= 0 && widget.controller.edgeSnapEnabled && sample.snapped) {
          final m = widget.controller.measurements.where((e) => e.id == id).firstOrNull;
          Offset pt = sample.pointNorm;
          if (m != null && m.tool == MetrologyTool.line && m.pointsNorm.length >= 2) {
            pt = _applyShiftConstraintIfNeeded(
              pt,
              tool: m.tool,
              anchorNorm: m.pointsNorm[1 - vIdx],
            );
          }
          widget.controller.updateMeasurementVertex(id, vIdx, pt);
        }
      }
    } finally {
      _snapInFlight = false;
    }
  }

  Future<void> _handleTapUp(Offset localPos, BoxFitImageTransform xf) async {
    final c = widget.controller;
    final hitV = _hitTestVertex(localPos, xf);
    if (hitV != null) {
      c.selectMeasurement(hitV.id);
      return;
    }
    final hitShape = _hitTestShapeAnchor(localPos, xf);
    if (hitShape != null && c.draftPointsNorm.isEmpty) {
      c.selectMeasurement(hitShape);
      return;
    }

    var norm = xf.screenToImageNorm(localPos);
    if (c.edgeSnapEnabled) {
      final sample = await c.snapAndSamplePoint(
        norm,
        staticImagePath: widget.staticImagePath,
      );
      if (sample.snapped) norm = sample.pointNorm;
      Future<void>.delayed(const Duration(milliseconds: 450), () {
        if (mounted && _draggingId == null && !_draggingNewLine) {
          c.hideLoupe();
        }
      });
    }

    if (c.activeMetrologyTool == MetrologyTool.polygonArea &&
        c.draftPointsNorm.length >= 3) {
      final firstScr = xf.imageNormToScreen(c.draftPointsNorm.first);
      if ((firstScr - localPos).distance <= 16.0) {
        c.finishPolygonDraft();
        return;
      }
    }

    if (c.activeMetrologyTool == MetrologyTool.line && c.draftPointsNorm.length == 1) {
      norm = _applyShiftConstraintIfNeeded(
        norm,
        tool: MetrologyTool.line,
        anchorNorm: c.draftPointsNorm.first,
      );
    }
    c.addDraftPoint(norm);
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final zh = c.isZh;
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = math.max(1.0, constraints.maxWidth);
        final h = math.max(1.0, constraints.maxHeight);
        final stageSize = Size(w, h);
        final xf = _buildTransform(stageSize);
        final sel = c.selectedMeasurement;
        final cw = c.activeImageWidth > 0 ? c.activeImageWidth : 1280;
        final ch = c.activeImageHeight > 0 ? c.activeImageHeight : 720;
        final ump = c.effectiveUmPerPixel;
        final isCal = c.activeProfile.isCalibrated;

        Widget? callout;
        if (sel != null && sel.pointsNorm.isNotEmpty) {
          final anchorScr = xf.imageNormToScreen(sel.anchorNorm());
          final ev = sel.evaluate(
            canvasWidth: cw,
            canvasHeight: ch,
            umPerPixel: ump,
            zh: zh,
          );
          final isLine = sel.tool == MetrologyTool.line;
          final linePx = isLine && sel.pointsNorm.length >= 2
              ? MetrologyGeometry.lineDistancePx(
                  sel.pointsNorm[0], sel.pointsNorm[1], cw, ch)
              : 0.0;
          final readout = isLine
              ? (isCal
                  ? '#${sel.id} ${ev.primaryVal.toStringAsFixed(1)} µm (${linePx.toStringAsFixed(1)} px)'
                  : (zh
                      ? '#${sel.id} 线段：${linePx.toStringAsFixed(1)} px'
                      : '#${sel.id} Line: ${linePx.toStringAsFixed(1)} px'))
              : ev.badge;

          final leftPos = (anchorScr.dx - 118)
              .roundToDouble()
              .clamp(8.0, math.max(8.0, w - 292.0))
              .toDouble();
          final topPos = (anchorScr.dy + 14)
              .roundToDouble()
              .clamp(widget.topSafeInset, math.max(widget.topSafeInset, h - 46.0))
              .toDouble();

          callout = Positioned(
            left: leftPos,
            top: topPos,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: UiTokens.bgScrim,
                borderRadius: BorderRadius.circular(UiTokens.rMd),
                border: Border.all(color: UiTokens.borderActive),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    readout,
                    style: const TextStyle(
                      fontSize: UiTokens.fsXs,
                      color: UiTokens.textPrimary,
                      fontFeatures: UiTokens.tabularFigures,
                    ),
                  ),
                  if (isLine) ...[
                    const SizedBox(width: 6),
                    InkWell(
                      key: const Key('btn_calibrate_from_ruler'),
                      borderRadius: BorderRadius.circular(UiTokens.rSm),
                      onTap: linePx > 1.0 ? widget.onCalibrate : null,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 28, minWidth: 48),
                        child: Center(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            child: Text(
                              isCal
                                  ? (zh ? '重标定' : 'Recalibrate')
                                  : (zh ? '输入已知 µm 标定 →' : 'Calibrate µm →'),
                              style: const TextStyle(
                                fontSize: UiTokens.fsXs,
                                fontWeight: FontWeight.w700,
                                color: UiTokens.accentBright,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(width: 2),
                  Semantics(
                    button: true,
                    label: zh ? '删除当前测量' : 'Delete measurement',
                    child: Tooltip(
                      message: zh ? '删除 #${sel.id}' : 'Delete #${sel.id}',
                      child: InkWell(
                        key: const Key('btn_delete_selected_measurement'),
                        borderRadius: BorderRadius.circular(UiTokens.rSm),
                        onTap: () => c.deleteMeasurement(sel.id),
                        child: const SizedBox(
                          width: 28,
                          height: 28,
                          child: Icon(Icons.close, size: 14, color: UiTokens.textMuted),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        }

        return Stack(
          fit: StackFit.expand,
          children: [
            Positioned.fill(
              child: MouseRegion(
                cursor: SystemMouseCursors.precise,
                onHover: (e) {
                  if (c.draftPointsNorm.isNotEmpty) {
                    var hoverNorm = xf.screenToImageNorm(e.localPosition);
                    if (c.activeMetrologyTool == MetrologyTool.line) {
                      hoverNorm = _applyShiftConstraintIfNeeded(
                        hoverNorm,
                        tool: MetrologyTool.line,
                        anchorNorm: c.draftPointsNorm.first,
                      );
                    }
                    c.updateDraftHover(hoverNorm);
                  }
                },
                child: Semantics(
                  label: zh ? '显微矢量测量画布' : 'Microscopy vector measurement canvas',
                  child: GestureDetector(
                    behavior: HitTestBehavior.translucent,
                  onTapUp: (d) => unawaited(_handleTapUp(d.localPosition, xf)),
                  onDoubleTap: () {
                    if (c.activeMetrologyTool == MetrologyTool.polygonArea &&
                        c.draftPointsNorm.length >= 3) {
                      c.finishPolygonDraft();
                    }
                  },
                  onPanStart: (d) {
                    final hit = _hitTestVertex(d.localPosition, xf);
                    if (hit != null) {
                      _draggingId = hit.id;
                      _draggingVertex = hit.vertexIdx;
                      _draggingNewLine = false;
                      c.selectMeasurement(hit.id);
                      final rawNorm = xf.screenToImageNorm(d.localPosition);
                      unawaited(_scheduleSnapForActiveVertex(rawNorm));
                      return;
                    }
                    if (c.activeMetrologyTool == MetrologyTool.line &&
                        c.draftPointsNorm.isEmpty) {
                      final startNorm = xf.screenToImageNorm(d.localPosition);
                      final created = c.addCompletedMeasurement(
                        MetrologyTool.line,
                        [startNorm, startNorm],
                      );
                      _draggingNewLine = true;
                      _newLineId = created.id;
                      _draggingId = null;
                      _draggingVertex = -1;
                      unawaited(_scheduleSnapForActiveVertex(startNorm));
                    }
                  },
                  onPanUpdate: (d) {
                    final rawNorm = xf.screenToImageNorm(d.localPosition);
                    if (_draggingNewLine && _newLineId != null) {
                      final m = c.measurements.where((e) => e.id == _newLineId).firstOrNull;
                      final constrained = _applyShiftConstraintIfNeeded(
                        rawNorm,
                        tool: MetrologyTool.line,
                        anchorNorm: m?.pointsNorm.firstOrNull,
                      );
                      c.updateMeasurementVertex(_newLineId!, 1, constrained);
                      unawaited(_scheduleSnapForActiveVertex(constrained));
                    } else if (_draggingId != null && _draggingVertex >= 0) {
                      final m = c.measurements.where((e) => e.id == _draggingId).firstOrNull;
                      var constrained = rawNorm;
                      if (m != null &&
                          m.tool == MetrologyTool.line &&
                          m.pointsNorm.length >= 2) {
                        constrained = _applyShiftConstraintIfNeeded(
                          rawNorm,
                          tool: m.tool,
                          anchorNorm: m.pointsNorm[1 - _draggingVertex],
                        );
                      }
                      c.updateMeasurementVertex(_draggingId!, _draggingVertex, constrained);
                      unawaited(_scheduleSnapForActiveVertex(constrained));
                    }
                  },
                  onPanEnd: (_) {
                    _draggingId = null;
                    _draggingVertex = -1;
                    _draggingNewLine = false;
                    _newLineId = null;
                    c.hideLoupe();
                  },
                  child: CustomPaint(
                    painter: _MetrologyVectorPainter(
                      transform: xf,
                      measurements: c.measurements,
                      selectedId: c.selectedMeasurementId,
                      activeTool: c.activeMetrologyTool,
                      draftPointsNorm: List<Offset>.from(c.draftPointsNorm),
                      draftHoverNorm: c.draftHoverNorm,
                      umPerPixel: ump,
                      zh: zh,
                    ),
                  ),
                  ),
                ),
              ),
            ),
            ?callout,
          ],
        );
      },
    );
  }
}

class MetrologyLoupeLayer extends StatelessWidget {
  const MetrologyLoupeLayer({super.key, required this.controller});

  final WorkbenchController controller;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<EdgeSnapSample?>(
      valueListenable: controller.loupeSampleNotifier,
      builder: (context, sample, _) {
        if (sample == null ||
            sample.rgbaPatch == null ||
            sample.patchSide < 3) {
          return const SizedBox.shrink();
        }
        return LayoutBuilder(
          builder: (context, constraints) {
            final cw = controller.activeImageWidth > 0 ? controller.activeImageWidth : 1280;
            final ch = controller.activeImageHeight > 0 ? controller.activeImageHeight : 720;
            final xf = BoxFitImageTransform.fromViewport(
              viewportSize: Size(constraints.maxWidth, constraints.maxHeight),
              canvasWidth: cw,
              canvasHeight: ch,
            );
            final scr = xf.imageNormToScreen(sample.pointNorm);
            const loupeSide = 88.0;
            var lx = scr.dx + 22.0;
            var ly = scr.dy - loupeSide - 18.0;
            if (lx + loupeSide > constraints.maxWidth - 8) {
              lx = scr.dx - loupeSide - 22.0;
            }
            if (ly < 52.0) {
              ly = scr.dy + 22.0;
            }
            lx = lx.clamp(8.0, math.max(8.0, constraints.maxWidth - loupeSide - 8.0)).toDouble();
            ly = ly.clamp(8.0, math.max(8.0, constraints.maxHeight - loupeSide - 8.0)).toDouble();

            return Positioned(
              left: lx,
              top: ly,
              child: IgnorePointer(
                child: Container(
                  key: const Key('metrology_pixel_loupe'),
                  width: loupeSide,
                  height: loupeSide,
                  decoration: BoxDecoration(
                    color: UiTokens.bgCanvas,
                    borderRadius: BorderRadius.circular(UiTokens.rMd),
                    border: Border.all(
                      color: sample.snapped ? UiTokens.success : UiTokens.borderActive,
                      width: 1.6,
                    ),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(UiTokens.rMd - 1),
                    child: CustomPaint(
                      painter: _PixelLoupePainter(sample),
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}

class _PixelLoupePainter extends CustomPainter {
  const _PixelLoupePainter(this.sample);

  final EdgeSnapSample sample;

  @override
  void paint(Canvas canvas, Size size) {
    final rgba = sample.rgbaPatch;
    final side = sample.patchSide;
    if (rgba == null || side <= 0 || rgba.length < side * side * 4) return;

    final cellW = size.width / side;
    final cellH = size.height / side;
    final pxPaint = Paint()..style = PaintingStyle.fill;

    var idx = 0;
    for (var y = 0; y < side; y++) {
      for (var x = 0; x < side; x++) {
        final r = rgba[idx];
        final g = rgba[idx + 1];
        final b = rgba[idx + 2];
        idx += 4;
        pxPaint.color = Color.fromARGB(255, r, g, b);
        canvas.drawRect(
          Rect.fromLTWH(x * cellW, y * cellH, cellW + 0.35, cellH + 0.35),
          pxPaint,
        );
      }
    }

    final gridPaint = Paint()
      ..color = const Color(0x28FFFFFF)
      ..strokeWidth = 0.6;
    for (var i = 1; i < side; i++) {
      canvas.drawLine(Offset(i * cellW, 0), Offset(i * cellW, size.height), gridPaint);
      canvas.drawLine(Offset(0, i * cellH), Offset(size.width, i * cellH), gridPaint);
    }

    final cx = size.width * 0.5;
    final cy = size.height * 0.5;
    final crossPaint = Paint()
      ..color = sample.snapped ? UiTokens.success : UiTokens.accentBright
      ..strokeWidth = 1.4;
    canvas.drawLine(Offset(cx, 0), Offset(cx, cy - 4), crossPaint);
    canvas.drawLine(Offset(cx, cy + 4), Offset(cx, size.height), crossPaint);
    canvas.drawLine(Offset(0, cy), Offset(cx - 4, cy), crossPaint);
    canvas.drawLine(Offset(cx + 4, cy), Offset(size.width, cy), crossPaint);
    canvas.drawCircle(
      Offset(cx, cy),
      3.5,
      Paint()
        ..color = crossPaint.color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.3,
    );
  }

  @override
  bool shouldRepaint(covariant _PixelLoupePainter old) => old.sample != sample;
}

class _MetrologyVectorPainter extends CustomPainter {
  _MetrologyVectorPainter({
    required this.transform,
    required this.measurements,
    required this.selectedId,
    required this.activeTool,
    required this.draftPointsNorm,
    required this.draftHoverNorm,
    required this.umPerPixel,
    required this.zh,
  });

  final BoxFitImageTransform transform;
  final List<MetrologyMeasurement> measurements;
  final String? selectedId;
  final MetrologyTool activeTool;
  final List<Offset> draftPointsNorm;
  final Offset? draftHoverNorm;
  final double umPerPixel;
  final bool zh;

  @override
  void paint(Canvas canvas, Size size) {
    for (final m in measurements) {
      final isSel = m.id == selectedId;
      _paintMeasurement(canvas, m, isSel: isSel);
    }
    if (draftPointsNorm.isNotEmpty) {
      final pts = <Offset>[
        ...draftPointsNorm,
        ?draftHoverNorm,
      ];
      _paintRawToolGeometry(
        canvas,
        tool: activeTool,
        pointsNorm: pts,
        strokeColor: UiTokens.accentBright,
        isDraft: true,
      );
    }
  }

  void _paintMeasurement(Canvas canvas, MetrologyMeasurement m, {required bool isSel}) {
    final color = isSel ? UiTokens.accentBright : UiTokens.accent;
    _paintRawToolGeometry(
      canvas,
      tool: m.tool,
      pointsNorm: m.pointsNorm,
      strokeColor: color,
      isDraft: false,
    );
    if (!isSel) {
      final ev = m.evaluate(
        canvasWidth: transform.canvasWidth,
        canvasHeight: transform.canvasHeight,
        umPerPixel: umPerPixel,
        zh: zh,
      );
      final anchor = transform.imageNormToScreen(m.anchorNorm());
      _drawCompactTag(canvas, anchor + const Offset(8, -20), ev.badge, color);
    }
  }

  void _paintRawToolGeometry(
    Canvas canvas, {
    required MetrologyTool tool,
    required List<Offset> pointsNorm,
    required Color strokeColor,
    required bool isDraft,
  }) {
    if (pointsNorm.isEmpty) return;
    final cw = transform.canvasWidth;
    final ch = transform.canvasHeight;
    final linePaint = Paint()
      ..color = strokeColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = isDraft ? 1.6 : 2.1;
    final fillPaint = Paint()
      ..color = strokeColor.withValues(alpha: 0.14)
      ..style = PaintingStyle.fill;
    final handleFill = Paint()..color = UiTokens.bgCanvas;

    final scrPts = [for (final p in pointsNorm) transform.imageNormToScreen(p)];

    switch (tool) {
      case MetrologyTool.line:
        if (scrPts.length >= 2) {
          canvas.drawLine(scrPts[0], scrPts[1], linePaint);
          _drawEndTick(canvas, scrPts[0], scrPts[1], linePaint);
          _drawEndTick(canvas, scrPts[1], scrPts[0], linePaint);
        }
      case MetrologyTool.parallel:
        if (scrPts.length >= 2) {
          canvas.drawLine(scrPts[0], scrPts[1], linePaint);
        }
        if (pointsNorm.length >= 3) {
          final fit = MetrologyGeometry.fitParallel(
            pointsNorm[0],
            pointsNorm[1],
            pointsNorm[2],
            cw,
            ch,
          );
          if (fit.valid) {
            final q0 = transform.imagePxToScreen(fit.q0Px);
            final q1 = transform.imagePxToScreen(fit.q1Px);
            final foot = transform.imagePxToScreen(fit.footPx);
            final target = transform.imagePxToScreen(fit.targetPx);
            canvas.drawLine(q0, q1, linePaint);
            _drawDashedLine(canvas, foot, target, linePaint);
          }
        }
      case MetrologyTool.circle3Pt:
        if (pointsNorm.length >= 3) {
          final fit = MetrologyGeometry.fitCircle3Pt(
            pointsNorm[0],
            pointsNorm[1],
            pointsNorm[2],
            cw,
            ch,
          );
          if (fit.valid) {
            final centerScr = transform.imagePxToScreen(fit.centerPx);
            final edgeScr =
                transform.imagePxToScreen(fit.centerPx + Offset(fit.radiusPx, 0));
            final rScr = (edgeScr.dx - centerScr.dx).abs();
            canvas.drawCircle(centerScr, rScr, fillPaint);
            canvas.drawCircle(centerScr, rScr, linePaint);
            canvas.drawLine(
              centerScr - const Offset(4, 0),
              centerScr + const Offset(4, 0),
              linePaint,
            );
            canvas.drawLine(
              centerScr - const Offset(0, 4),
              centerScr + const Offset(0, 4),
              linePaint,
            );
          } else {
            canvas.drawLine(scrPts[0], scrPts[1], linePaint);
            canvas.drawLine(scrPts[1], scrPts[2], linePaint);
          }
        } else if (scrPts.length == 2) {
          _drawDashedLine(canvas, scrPts[0], scrPts[1], linePaint);
        }
      case MetrologyTool.angle3Pt:
        if (scrPts.length >= 2) {
          canvas.drawLine(scrPts[1], scrPts[0], linePaint);
        }
        if (scrPts.length >= 3) {
          canvas.drawLine(scrPts[1], scrPts[2], linePaint);
          final a1 = math.atan2(scrPts[0].dy - scrPts[1].dy, scrPts[0].dx - scrPts[1].dx);
          final a2 = math.atan2(scrPts[2].dy - scrPts[1].dy, scrPts[2].dx - scrPts[1].dx);
          var sweep = a2 - a1;
          while (sweep <= -math.pi) {
            sweep += 2 * math.pi;
          }
          while (sweep > math.pi) {
            sweep -= 2 * math.pi;
          }
          final arcR = math.min(
            24.0,
            math.min((scrPts[0] - scrPts[1]).distance, (scrPts[2] - scrPts[1]).distance) * 0.45,
          );
          if (arcR > 4.0) {
            canvas.drawArc(
              Rect.fromCircle(center: scrPts[1], radius: arcR),
              a1,
              sweep,
              false,
              linePaint,
            );
          }
        }
      case MetrologyTool.polygonArea:
        if (scrPts.length >= 2) {
          final path = Path()..moveTo(scrPts.first.dx, scrPts.first.dy);
          for (var i = 1; i < scrPts.length; i++) {
            path.lineTo(scrPts[i].dx, scrPts[i].dy);
          }
          if (!isDraft && scrPts.length >= 3) {
            path.close();
            canvas.drawPath(path, fillPaint);
          }
          canvas.drawPath(path, linePaint);
          if (isDraft && scrPts.length >= 3) {
            _drawDashedLine(canvas, scrPts.last, scrPts.first, linePaint);
          }
        }
    }

    for (final pt in scrPts) {
      canvas.drawCircle(pt, 4.8, handleFill);
      canvas.drawCircle(pt, 4.8, linePaint);
    }
  }

  static void _drawEndTick(Canvas canvas, Offset p, Offset other, Paint paint) {
    final d = other - p;
    final len = d.distance;
    if (len < 2.0) return;
    final nx = -d.dy / len;
    final ny = d.dx / len;
    const half = 5.0;
    canvas.drawLine(
      Offset(p.dx - nx * half, p.dy - ny * half),
      Offset(p.dx + nx * half, p.dy + ny * half),
      paint,
    );
  }

  static void _drawDashedLine(Canvas canvas, Offset a, Offset b, Paint paint) {
    final d = b - a;
    final total = d.distance;
    if (total < 1.0) return;
    final ux = d.dx / total;
    final uy = d.dy / total;
    const dash = 5.0;
    const gap = 3.5;
    var cur = 0.0;
    while (cur < total) {
      final end = math.min(cur + dash, total);
      canvas.drawLine(
        Offset(a.dx + ux * cur, a.dy + uy * cur),
        Offset(a.dx + ux * end, a.dy + uy * end),
        paint,
      );
      cur += dash + gap;
    }
  }

  static void _drawCompactTag(Canvas canvas, Offset pos, String text, Color accent) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          fontSize: UiTokens.fsXs,
          fontFamily: 'Segoe UI',
          fontFamilyFallback: UiTokens.fontFallback,
          fontFeatures: UiTokens.tabularFigures,
          fontWeight: FontWeight.w600,
          color: accent,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();

    final rect = RRect.fromRectAndRadius(
      Rect.fromLTWH(pos.dx, pos.dy, tp.width + 10, tp.height + 4),
      const Radius.circular(UiTokens.rSm),
    );
    canvas.drawRRect(rect, Paint()..color = UiTokens.bgScrim);
    tp.paint(canvas, Offset(pos.dx + 5, pos.dy + 2));
  }

  @override
  bool shouldRepaint(covariant _MetrologyVectorPainter old) =>
      old.measurements != measurements ||
      old.selectedId != selectedId ||
      old.activeTool != activeTool ||
      old.draftPointsNorm != draftPointsNorm ||
      old.draftHoverNorm != draftHoverNorm ||
      old.umPerPixel != umPerPixel ||
      old.zh != zh ||
      old.transform.imageRect != transform.imageRect;
}

class AiBoxesOverlayPainter extends CustomPainter {
  AiBoxesOverlayPainter({
    required this.boxes,
    this.mediaWidth = 0,
    this.mediaHeight = 0,
    this.umPerPixel = 0.0,
    this.showMorphCalipers = true,
    this.zh = true,
  });

  final List<DetectionBox> boxes;
  final int mediaWidth;
  final int mediaHeight;
  final double umPerPixel;
  final bool showMorphCalipers;
  final bool zh;

  @override
  void paint(Canvas canvas, Size size) {
    if (boxes.isEmpty || size.width <= 1 || size.height <= 1) return;

    final mw = mediaWidth > 0 ? mediaWidth : 1280;
    final mh = mediaHeight > 0 ? mediaHeight : 720;
    final xf = BoxFitImageTransform.fromViewport(
      viewportSize: size,
      canvasWidth: mw,
      canvasHeight: mh,
    );
    final dstRect = xf.imageRect;

    final boxPaint = Paint()
      ..color = UiTokens.success
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8;
    final coastingBoxPaint = Paint()
      ..color = UiTokens.success.withValues(alpha: 0.72)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6;
    final caliperMajorPaint = Paint()
      ..color = UiTokens.accentBright.withValues(alpha: 0.88)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6;
    final caliperMinorPaint = Paint()
      ..color = UiTokens.accent.withValues(alpha: 0.72)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.3;
    final tagBg = Paint()..color = UiTokens.bgScrim;
    final scalePxToScr = dstRect.width / math.max(1, mw);

    for (final b in boxes) {
      // 1. Fading 2-second swimming trajectory trail.
      if (b.trailNorm.length >= 2) {
        for (var i = 1; i < b.trailNorm.length; i++) {
          final frac = i / b.trailNorm.length;
          final p0 = xf.imageNormToScreen(b.trailNorm[i - 1]);
          final p1 = xf.imageNormToScreen(b.trailNorm[i]);
          canvas.drawLine(
            p0,
            p1,
            Paint()
              ..color = UiTokens.accentBright.withValues(alpha: 0.16 + 0.68 * frac)
              ..strokeWidth = 1.2 + 1.0 * frac
              ..strokeCap = StrokeCap.round,
          );
        }
      }

      final rect = Rect.fromLTRB(
        dstRect.left + b.x1Norm * dstRect.width,
        dstRect.top + b.y1Norm * dstRect.height,
        dstRect.left + b.x2Norm * dstRect.width,
        dstRect.top + b.y2Norm * dstRect.height,
      );
      canvas.drawRect(rect, b.coasting ? coastingBoxPaint : boxPaint);

      // Suppress internal Feret crosshair on full-field texture ROIs (e.g. birefringent crystals) to avoid spinning viewport clutter.
      final boxAreaNorm = (b.x2Norm - b.x1Norm).abs() * (b.y2Norm - b.y1Norm).abs();
      if (showMorphCalipers && boxAreaNorm <= 0.48 && (b.majorPx > 2.0 || b.sizeUm > 0.0)) {
        final majPx = b.majorPx > 2.0
            ? b.majorPx
            : (umPerPixel > 0.0 ? (b.sizeUm / umPerPixel) : 0.0);
        final minPx = b.minorPx > 1.5
            ? b.minorPx
            : (umPerPixel > 0.0 && b.minorUm > 0.0
                ? (b.minorUm / umPerPixel)
                : majPx * 0.42);
        if (majPx > 2.0) {
          final rad = b.angleDeg * (math.pi / 180.0);
          final halfMaj = (majPx * 0.5) * scalePxToScr;
          final halfMin = (minPx * 0.5) * scalePxToScr;
          final center = rect.center;
          final ux = math.cos(rad);
          final uy = math.sin(rad);
          final mA = center - Offset(ux * halfMaj, uy * halfMaj);
          final mB = center + Offset(ux * halfMaj, uy * halfMaj);
          final nA = center - Offset(-uy * halfMin, ux * halfMin);
          final nB = center + Offset(-uy * halfMin, ux * halfMin);
          canvas.drawLine(mA, mB, caliperMajorPaint);
          canvas.drawLine(nA, nB, caliperMinorPaint);
        }
      }

      // 3. Scientific morphometry & kinematics tag (strictly honest units when uncalibrated).
      final cal = umPerPixel > 0.0 || b.sizeUm > 0.0;
      String sizePart = '';
      if (cal) {
        final majUm = b.sizeUm > 0 ? b.sizeUm : (b.majorPx * umPerPixel);
        final minUm = b.minorUm > 0 ? b.minorUm : (b.minorPx * umPerPixel);
        if (majUm > 0.1) {
          sizePart = minUm > 0.5
              ? ' · ${majUm.toStringAsFixed(0)}×${minUm.toStringAsFixed(0)}µm'
              : ' · ${majUm.toStringAsFixed(0)}µm';
        }
        final spdUm = b.speedUmS > 0 ? b.speedUmS : (b.speedPxS * umPerPixel);
        if (spdUm >= 2.0) {
          sizePart += ' · ${spdUm.toStringAsFixed(0)}µm/s';
        }
      } else if (b.majorPx > 1.5) {
        sizePart = b.minorPx > 1.5
            ? ' · ${b.majorPx.toStringAsFixed(0)}×${b.minorPx.toStringAsFixed(0)}px'
            : ' · ${b.majorPx.toStringAsFixed(0)}px';
      }

      final label =
          '${b.trackId > 0 ? "#${b.trackId} " : ""}${b.displayLabel(zh)} ${(b.conf * 100).toStringAsFixed(0)}%$sizePart';
      final tp = TextPainter(
        text: TextSpan(
          text: label,
          style: const TextStyle(
            fontSize: UiTokens.fsXs,
            fontFamily: 'Segoe UI',
            fontFamilyFallback: UiTokens.fontFallback,
            fontFeatures: UiTokens.tabularFigures,
            color: UiTokens.textPrimary,
            fontWeight: FontWeight.w600,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final bgRect = Rect.fromLTWH(
        rect.left.clamp(dstRect.left, math.max(dstRect.left, dstRect.right - tp.width - 8)),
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
      old.umPerPixel != umPerPixel ||
      old.showMorphCalipers != showMorphCalipers ||
      old.zh != zh;
}
