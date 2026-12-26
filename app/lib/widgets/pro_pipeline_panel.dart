import 'package:material_ui/material_ui.dart';

import '../ffi/openscopy_engine.dart';
import '../state/workbench_controller.dart';
import 'render_progress_card.dart';

class ProPipelineNodeStrip extends StatelessWidget {
  const ProPipelineNodeStrip({super.key, required this.controller});

  final WorkbenchController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final zh = c.isZh;
    final reconLabel = switch (c.stage2ReconMode) {
      1 => zh ? '相位防抖稳像' : 'Phase Stabilize',
      2 => zh ? '扫焦焦点堆叠 (静帧输出)' : 'Focus Stack (Still)',
      3 => zh ? '去闪烁延时浓缩' : 'Time-Lapse',
      _ => zh ? '保持原帧率直通' : 'Pass-Through',
    };
    return Container(
      key: const Key('pro_pipeline_node_strip'),
      height: 46,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: const BoxDecoration(
        color: Color(0xFF12161E),
        border: Border(bottom: BorderSide(color: Color(0xFF262C38))),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            _NodeChip(
              key: const Key('pro_node_01'),
              numLabel: '01',
              title: zh ? '视野去黑圈与片段截取' : 'Eyepiece Crop & Trim',
              subtitle: c.stage1AutoCrop
                  ? (zh ? '去黑圈已开' : 'Auto-Crop On')
                  : (zh ? '原画幅' : 'Full Frame'),
              selected: c.activeProNode == ProPipelineNode.cropTrim,
              enabled: true,
              onTap: () => c.setActiveProNode(ProPipelineNode.cropTrim),
            ),
            const _NodeArrow(),
            _NodeChip(
              key: const Key('pro_node_02'),
              numLabel: '02',
              title: zh ? '时空处理' : 'Spatio-Temporal',
              subtitle: reconLabel,
              selected: c.activeProNode == ProPipelineNode.spatioTemporal,
              enabled: c.stage2ReconMode != 0,
              onTap: () => c.setActiveProNode(ProPipelineNode.spatioTemporal),
            ),
            const _NodeArrow(),
            _NodeChip(
              key: const Key('pro_node_03'),
              numLabel: '03',
              title: zh ? 'Micro-ISP 显微调色管线' : 'Micro-ISP Grading',
              subtitle: c.stage3aEnableIsp
                  ? '${WorkbenchController.ispPresetLabel(c.enhancePreset, zh: zh)}${c.ispParams.useCustomParams ? (zh ? " · 已微调" : " · Custom") : ""}'
                  : (zh ? '已旁路关闭' : 'Bypassed'),
              selected: c.activeProNode == ProPipelineNode.microIsp,
              enabled: c.stage3aEnableIsp,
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
              title: zh ? '原始色度 AI 识别 & 比例尺' : 'AI Tracking & Scale Bar',
              subtitle:
                  '${c.stage3bEnableAi ? (zh ? "V5识别开" : "AI On") : (zh ? "AI关" : "AI Off")} · ${c.activeProfile.isCalibrated ? c.activeProfile.displayName(zh) : (zh ? "未标定" : "Uncalibrated")}',
              selected: c.activeProNode == ProPipelineNode.aiMetrology,
              enabled: c.stage3bEnableAi || c.activeProfile.isCalibrated,
              onTap: () => c.setActiveProNode(ProPipelineNode.aiMetrology),
            ),
            if (c.busy) ...[
              const SizedBox(width: 10),
              Container(
                key: const Key('pro_strip_rendering_badge'),
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: c.renderCancelling ? const Color(0xFF28171A) : const Color(0xFF102A3D),
                  borderRadius: BorderRadius.circular(5),
                  border: Border.all(
                    color: c.renderCancelling ? const Color(0xFFB91C1C) : const Color(0xFF0284C7),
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
                        color: c.renderCancelling
                            ? const Color(0xFFF87171)
                            : const Color(0xFF38BDF8),
                      ),
                    ),
                    const SizedBox(width: 7),
                    InkWell(
                      onTap: c.isActiveClipRendering ? null : c.focusRenderingClip,
                      child: Text(
                        c.renderCancelling
                            ? (zh ? '正在取消...' : 'Cancelling...')
                            : (c.isActiveClipRendering
                                ? (zh
                                    ? '管线出片中 ${(c.renderProgress * 100).round()}%'
                                    : 'Rendering ${(c.renderProgress * 100).round()}%')
                                : (zh
                                    ? '后台出片: ${c.renderingClipName ?? ""} ${(c.renderProgress * 100).round()}%'
                                    : 'Rendering: ${c.renderingClipName ?? ""} ${(c.renderProgress * 100).round()}%')),
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFFBAE6FD),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    InkWell(
                      key: const Key('btn_pro_strip_cancel_pipeline'),
                      onTap: c.renderCancelling
                          ? null
                          : () => showConfirmCancelPipelineDialog(context, c),
                      child: Tooltip(
                        message: zh ? '强制取消后台出片' : 'Cancel background pipeline',
                        child: const Icon(Icons.close_rounded, size: 15, color: Color(0xFFFCA5A5)),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _NodeArrow extends StatelessWidget {
  const _NodeArrow();

  @override
  Widget build(BuildContext context) {
    return const Padding(
      padding: EdgeInsets.symmetric(horizontal: 6),
      child: Icon(Icons.arrow_forward_rounded, size: 15, color: Color(0xFF64748B)),
    );
  }
}

class _NodeChip extends StatelessWidget {
  const _NodeChip({
    super.key,
    required this.numLabel,
    required this.title,
    required this.subtitle,
    required this.selected,
    required this.enabled,
    required this.onTap,
    this.onToggleBypass,
  });

  final String numLabel;
  final String title;
  final String subtitle;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;
  final VoidCallback? onToggleBypass;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(5),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        decoration: BoxDecoration(
          color: selected ? const Color(0xFF14283B) : const Color(0xFF171C26),
          borderRadius: BorderRadius.circular(5),
          border: Border.all(
            color: selected ? const Color(0xFF38BDF8) : const Color(0xFF2B3444),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              decoration: BoxDecoration(
                color: enabled ? const Color(0xFF0284C7) : const Color(0xFF28303E),
                borderRadius: BorderRadius.circular(3),
              ),
              child: Text(
                numLabel,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  fontFamily: 'Consolas',
                  color: Colors.white,
                ),
              ),
            ),
            const SizedBox(width: 7),
            Text(title, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
            const SizedBox(width: 6),
            Text('($subtitle)', style: const TextStyle(fontSize: 12, color: Color(0xFF94A3B8))),
            if (onToggleBypass != null) ...[
              const SizedBox(width: 6),
              InkWell(
                key: const Key('btn_bypass_isp_node'),
                onTap: onToggleBypass,
                child: Icon(
                  enabled ? Icons.visibility : Icons.visibility_off_outlined,
                  size: 15,
                  color: enabled ? const Color(0xFF38BDF8) : const Color(0xFF64748B),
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

  @override
  void initState() {
    super.initState();
    _lastScrollSeq = widget.controller.proNodeScrollSeq;
    widget.controller.addListener(_onControllerChanged);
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

  void _scrollToNode(ProPipelineNode node) {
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
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      alignment: 0.02,
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final zh = c.isZh;
    final rep = c.triage;
    final p = c.ispParams;
    final defaults = MicroIspParams.fromPreset(c.enhancePreset, global3aLock: c.enhanceGlobal3a);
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
                  zh ? '专业管线与 Micro-ISP 调色台' : 'Pro Pipeline & Micro-ISP Grading',
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                ),
              ),
              TextButton(
                key: const Key('btn_reset_camera_raw'),
                onPressed: c.isActiveClipRendering ? null : c.resetCameraRawToPresetDefaults,
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  minimumSize: Size.zero,
                ),
                child: Text(
                  zh ? '复位调色' : 'Reset Grading',
                  style: const TextStyle(fontSize: 12),
                ),
              ),
            ],
          ),
        ),
        if (c.busy)
          RenderProgressCard(
            controller: c,
            margin: const EdgeInsets.fromLTRB(11, 9, 11, 0),
          ),

        Expanded(
          child: SingleChildScrollView(
            key: const Key('pro_inspector_scroll'),
            controller: _scrollController,
            padding: const EdgeInsets.all(11),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                KeyedSubtree(
                  key: _keyCropTrim,
                  child: _ProSectionCard(
                    key: const Key('pro_section_01'),
                    highlighted: c.activeProNode == ProPipelineNode.cropTrim,
                    title: zh ? '01 · 视野去黑圈与片段截取' : '01 · Eyepiece Crop & Clip Trim',
                    trailing: zh ? '实时裁切 / 截取' : 'Live Crop / Trim',
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SwitchListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            zh
                                ? '自动裁去手机目镜圆黑边 [实时预览]'
                                : 'Auto-crop circular eyepiece black border [Live]',
                            style: const TextStyle(fontSize: 12),
                          ),
                          value: c.stage1AutoCrop,
                          onChanged: (v) => c.updateInstantIspConfig(autoCrop: v),
                        ),
                        if (isVidMedia && maxDur > 1.0) ...[
                          Text(
                            zh
                                ? '片段入出点截取：${c.trimStartSec.toStringAsFixed(1)}s — ${(c.trimEndSec > 0 ? c.trimEndSec : maxDur).toStringAsFixed(1)}s'
                                : 'Trim range: ${c.trimStartSec.toStringAsFixed(1)}s - ${(c.trimEndSec > 0 ? c.trimEndSec : maxDur).toStringAsFixed(1)}s',
                            style: const TextStyle(fontSize: 12, color: Color(0xFF94A3B8)),
                          ),
                          RangeSlider(
                            min: 0.0,
                            max: maxDur,
                            values: RangeValues(
                              c.trimStartSec.clamp(0.0, maxDur),
                              (c.trimEndSec > c.trimStartSec ? c.trimEndSec : maxDur)
                                  .clamp(0.0, maxDur),
                            ),
                            onChanged: (rv) => c.setTrimRange(rv.start, rv.end),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 9),

                KeyedSubtree(
                  key: _keySpatioTemporal,
                  child: _ProSectionCard(
                    key: const Key('pro_section_02'),
                    highlighted: c.activeProNode == ProPipelineNode.spatioTemporal,
                    title: zh ? '02 · 时空重建管线' : '02 · Spatio-Temporal Reconstruction',
                    trailing: zh ? '需渲染成片' : 'Rendered Output',
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        DropdownButtonFormField<int>(
                          key: const Key('pro_recon_dropdown'),
                          isExpanded: true,
                          initialValue: c.stage2ReconMode,
                          decoration: InputDecoration(
                            labelText: zh ? '02 时空处理节点' : '02 Spatio-Temporal Mode',
                            border: const OutlineInputBorder(),
                            isDense: true,
                          ),
                          items: [
                            DropdownMenuItem(
                              value: 0,
                              child: Text(
                                zh ? '无时空重建（保持原帧率 / 单图直通）' : 'None (Keep Native Frame Rate / Still)',
                                style: const TextStyle(fontSize: 12),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            DropdownMenuItem(
                              value: 1,
                              child: Text(
                                zh ? '相位相关防抖稳像（手持活体视频）' : 'Phase-Correlation Stabilization (Handheld Video)',
                                style: const TextStyle(fontSize: 12),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            DropdownMenuItem(
                              value: 2,
                              child: Text(
                                zh ? '扫焦焦点堆叠（视频 → 直弹全焦面静帧）' : 'Video Focus Stacking (Z-Sweep -> All-in-Focus PNG)',
                                style: const TextStyle(fontSize: 12),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            DropdownMenuItem(
                              value: 3,
                              child: Text(
                                zh ? '去闪烁防漂移延时浓缩（长视频 / 序列）' : 'Deflickered & Drift-Locked Time-Lapse',
                                style: const TextStyle(fontSize: 12),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                          onChanged: (v) => c.setStage2ReconMode(v ?? 0),
                        ),
                        if (c.stage2ReconMode == 2) ...[
                          const SizedBox(height: 8),
                          DropdownButtonFormField<int>(
                            isExpanded: true,
                            initialValue: c.stackFusionMode,
                            decoration: InputDecoration(
                              labelText: zh ? '焦点堆叠融合算法' : 'Stacking Fusion Method',
                              border: const OutlineInputBorder(),
                              isDense: true,
                            ),
                            items: [
                              DropdownMenuItem(
                                value: 0,
                                child: Text(
                                  zh ? '多尺度极大值融合 (花粉刺 / 纤毛边缘更干净)' : 'Multi-Scale PMax (Pollen Spines & Fine Structures)',
                                  style: const TextStyle(fontSize: 12),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              DropdownMenuItem(
                                value: 1,
                                child: Text(
                                  zh ? '连续焦面引导融合 (叶片组织 / 平整晶体)' : 'Depth-Map Guided DMap (Smooth Surfaces & Crystals)',
                                  style: const TextStyle(fontSize: 12),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                            onChanged: (v) => c.setStackFusionMode(v ?? 0),
                          ),
                          const SizedBox(height: 6),
                          _CameraRawSlider(
                            label: zh ? '最大融合关键焦面帧数' : 'Max Focal Keyframes',
                            valueText: zh ? '${c.stackMaxFrames} 帧' : '${c.stackMaxFrames} frames',
                            value: c.stackMaxFrames.toDouble(),
                            min: 8,
                            max: 40,
                            divisions: 32,
                            onDoubleTapReset: () => c.setStackMaxFrames(20),
                            onChanged: (v) => c.setStackMaxFrames(v.round()),
                          ),
                        ],
                        if (c.stage2ReconMode == 3) ...[
                          const SizedBox(height: 6),
                          _CameraRawSlider(
                            label: zh ? '延时浓缩目标时长' : 'Time-Lapse Target Duration',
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
                const SizedBox(height: 9),

                KeyedSubtree(
                  key: _keyMicroIsp,
                  child: _ProSectionCard(
                    key: const Key('pro_section_03'),
                    highlighted: c.activeProNode == ProPipelineNode.microIsp,
                    title: zh
                        ? '03 · Micro-ISP 显微调色（类 Camera Raw）'
                        : '03 · Micro-ISP Grading (Camera-Raw Style)',
                    trailing: zh ? '6 阶显影' : '6-Stage GPU',
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SwitchListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            zh ? '启用 Micro-ISP 6 阶显影管线' : 'Enable 6-Stage Micro-ISP Grading',
                            style: const TextStyle(fontSize: 12),
                          ),
                          value: c.stage3aEnableIsp,
                          onChanged: (v) => c.updateInstantIspConfig(
                            enableIsp: v,
                            switchToFrameCompare: liveColorSwitchToFrame,
                          ),
                        ),
                        if (c.stage3aEnableIsp) ...[
                          DropdownButtonFormField<int>(
                            key: const Key('pro_preset_dropdown'),
                            isExpanded: true,
                            initialValue: c.enhancePreset,
                            decoration: InputDecoration(
                              labelText: zh ? '光学起步预设（切换将同步下方滑块）' : 'Optical Preset (Syncs Sliders Below)',
                              border: const OutlineInputBorder(),
                              isDense: true,
                            ),
                            items: [
                              DropdownMenuItem(
                                value: 1,
                                child: Text(
                                  zh ? '明场通透还原 (平场 + 白平衡)' : 'Brightfield Clean (Flat-Field + AWB)',
                                  style: const TextStyle(fontSize: 12),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              DropdownMenuItem(
                                value: 2,
                                child: Text(
                                  zh ? '伪相衬浮雕 (透明无染色活体)' : 'Pseudo-Phase Relief (Unstained Translucent)',
                                  style: const TextStyle(fontSize: 12),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              DropdownMenuItem(
                                value: 3,
                                child: Text(
                                  zh ? '暗场护黑降噪 (黑底发光标本)' : 'Darkfield Crisp (Black-Floor Denoise)',
                                  style: const TextStyle(fontSize: 12),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              DropdownMenuItem(
                                value: 4,
                                child: Text(
                                  zh ? '莱因伯格虚拟暗场滤色' : 'Virtual Rheinberg Optical Tint',
                                  style: const TextStyle(fontSize: 12),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              DropdownMenuItem(
                                value: 5,
                                child: Text(
                                  zh ? '荧光绿增强滤色' : 'Virtual GFP Fluorescence Tint',
                                  style: const TextStyle(fontSize: 12),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                            onChanged: (v) => c.updateInstantIspConfig(
                              preset: v ?? 1,
                              switchToFrameCompare: liveColorSwitchToFrame,
                            ),
                          ),
                          const SizedBox(height: 10),

                          _GroupHeader(zh ? '光学修复 (平场暗角与边缘色差)' : 'Optics (Flat-Field & Chromatic Aberration)'),
                          _CameraRawSlider(
                            sliderKey: const Key('slider_lsc'),
                            label: zh ? '平场暗角消除' : 'Flat-Field Vignette Removal',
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
                          _CameraRawSlider(
                            sliderKey: const Key('slider_cac'),
                            label: zh ? '边缘色差消除' : 'Chromatic Fringe Suppression',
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
                          SwitchListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: Text(
                              zh ? '传感器坏点与热噪抑制' : 'Hot / Dead Pixel Suppression (DPC)',
                              style: const TextStyle(fontSize: 12),
                            ),
                            value: p.enableDpc,
                            onChanged: (v) => c.updateCameraRawParams(
                              p.copyWith(enableDpc: v),
                              switchToFrameCompare: liveColorSwitchToFrame,
                            ),
                          ),
                          const Divider(height: 14, color: Color(0xFF232B38)),

                          _GroupHeader(zh ? '光影与白平衡 (曝光与冷暖)' : 'Exposure & White Balance'),
                          SwitchListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: Text(
                              zh ? '自动白平衡与全片防闪烁锁定' : 'Auto White Balance & Global 3A Lock',
                              style: const TextStyle(fontSize: 12),
                            ),
                            value: p.enableAwb,
                            onChanged: (v) => c.updateCameraRawParams(
                              p.copyWith(enableAwb: v, global3aLock: true),
                              switchToFrameCompare: liveColorSwitchToFrame,
                            ),
                          ),
                          _CameraRawSlider(
                            sliderKey: const Key('slider_exposure_ev'),
                            label: zh ? '曝光亮度偏移' : 'Exposure Offset',
                            valueText:
                                '${p.exposureEv >= 0 ? "+" : ""}${p.exposureEv.toStringAsFixed(2)} EV',
                            value: p.exposureEv,
                            min: -1.5,
                            max: 1.5,
                            onDoubleTapReset: () => c.updateCameraRawParams(
                              p.copyWith(exposureEv: 0.0),
                              switchToFrameCompare: liveColorSwitchToFrame,
                            ),
                            onChanged: (v) => c.updateCameraRawParams(
                              p.copyWith(exposureEv: v),
                              switchToFrameCompare: liveColorSwitchToFrame,
                            ),
                          ),
                          _CameraRawSlider(
                            sliderKey: const Key('slider_wb_temp'),
                            label: zh ? '色温微调 (冷 ↔ 暖)' : 'Temperature (Cool <-> Warm)',
                            valueText:
                                '${p.wbTemperature > 0 ? "+" : ""}${(p.wbTemperature * 50).round()}',
                            value: p.wbTemperature,
                            min: -1.0,
                            max: 1.0,
                            onDoubleTapReset: () => c.updateCameraRawParams(
                              p.copyWith(wbTemperature: 0.0),
                              switchToFrameCompare: liveColorSwitchToFrame,
                            ),
                            onChanged: (v) => c.updateCameraRawParams(
                              p.copyWith(wbTemperature: v),
                              switchToFrameCompare: liveColorSwitchToFrame,
                            ),
                          ),
                          _CameraRawSlider(
                            sliderKey: const Key('slider_wb_tint'),
                            label: zh ? '色调微调 (绿 ↔ 洋红)' : 'Tint (Green <-> Magenta)',
                            valueText: '${p.wbTint > 0 ? "+" : ""}${(p.wbTint * 50).round()}',
                            value: p.wbTint,
                            min: -1.0,
                            max: 1.0,
                            onDoubleTapReset: () => c.updateCameraRawParams(
                              p.copyWith(wbTint: 0.0),
                              switchToFrameCompare: liveColorSwitchToFrame,
                            ),
                            onChanged: (v) => c.updateCameraRawParams(
                              p.copyWith(wbTint: v),
                              switchToFrameCompare: liveColorSwitchToFrame,
                            ),
                          ),
                          const Divider(height: 14, color: Color(0xFF232B38)),

                          _GroupHeader(zh ? '细节与对比度 (细胞壁与纤毛纹理)' : 'Detail & Local Contrast'),
                          _CameraRawSlider(
                            sliderKey: const Key('slider_contrast'),
                            label: zh ? '局部动态对比度' : 'Local Dynamic Contrast (CLAHE)',
                            valueText: '${(p.ldciStrength * 100).round()}%',
                            value: p.ldciStrength,
                            min: 0.0,
                            max: 0.85,
                            onDoubleTapReset: () => c.updateCameraRawParams(
                              p.copyWith(ldciStrength: defaults.ldciStrength),
                              switchToFrameCompare: liveColorSwitchToFrame,
                            ),
                            onChanged: (v) => c.updateCameraRawParams(
                              p.copyWith(ldciStrength: v),
                              switchToFrameCompare: liveColorSwitchToFrame,
                            ),
                          ),
                          _CameraRawSlider(
                            sliderKey: const Key('slider_texture'),
                            label: zh ? '微观纹理清晰度' : 'Fine Micro-Texture Clarity',
                            valueText: '${(p.textureStrength * 100).round()}%',
                            value: p.textureStrength,
                            min: 0.0,
                            max: 1.0,
                            onDoubleTapReset: () => c.updateCameraRawParams(
                              p.copyWith(textureStrength: defaults.textureStrength),
                              switchToFrameCompare: liveColorSwitchToFrame,
                            ),
                            onChanged: (v) => c.updateCameraRawParams(
                              p.copyWith(textureStrength: v),
                              switchToFrameCompare: liveColorSwitchToFrame,
                            ),
                          ),
                          SwitchListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: Text(
                              zh ? '伪相衬浮雕立体感' : 'Pseudo-Phase Relief Depth',
                              style: const TextStyle(fontSize: 12),
                            ),
                            value: p.enablePseudoPhase,
                            onChanged: (v) => c.updateCameraRawParams(
                              p.copyWith(enablePseudoPhase: v),
                              switchToFrameCompare: liveColorSwitchToFrame,
                            ),
                          ),
                          _CameraRawSlider(
                            sliderKey: const Key('slider_luma_nr'),
                            label: zh ? '画面亮度降噪' : 'Luminance Denoise',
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
                          const Divider(height: 14, color: Color(0xFF232B38)),

                          _GroupHeader(zh ? '色彩与暗场黑位' : 'Color & Darkfield Black Floor'),
                          _CameraRawSlider(
                            sliderKey: const Key('slider_saturation'),
                            label: zh ? '色彩饱和度' : 'Saturation',
                            valueText:
                                '${p.saturationGain >= 1.0 ? "+" : ""}${((p.saturationGain - 1.0) * 100).round()}%',
                            value: p.saturationGain,
                            min: 0.50,
                            max: 1.80,
                            onDoubleTapReset: () => c.updateCameraRawParams(
                              p.copyWith(saturationGain: defaults.saturationGain),
                              switchToFrameCompare: liveColorSwitchToFrame,
                            ),
                            onChanged: (v) => c.updateCameraRawParams(
                              p.copyWith(saturationGain: v),
                              switchToFrameCompare: liveColorSwitchToFrame,
                            ),
                          ),
                          _CameraRawSlider(
                            sliderKey: const Key('slider_chroma_nr'),
                            label: zh ? '彩噪抑制' : 'Chroma Noise Suppression',
                            valueText: '${(p.chromaDenoiseStrength * 100).round()}%',
                            value: p.chromaDenoiseStrength,
                            min: 0.0,
                            max: 1.0,
                            onDoubleTapReset: () => c.updateCameraRawParams(
                              p.copyWith(chromaDenoiseStrength: defaults.chromaDenoiseStrength),
                              switchToFrameCompare: liveColorSwitchToFrame,
                            ),
                            onChanged: (v) => c.updateCameraRawParams(
                              p.copyWith(chromaDenoiseStrength: v),
                              switchToFrameCompare: liveColorSwitchToFrame,
                            ),
                          ),
                          _CameraRawSlider(
                            label: zh ? '暗场黑位压制 (去背景灰雾)' : 'Darkfield Black-Floor Clamp',
                            valueText: p.enableDarkfieldBlackFloor
                                ? '${(p.darkfieldBlackFloor * 100).toStringAsFixed(1)}%'
                                : (zh ? '关' : 'Off'),
                            value: p.enableDarkfieldBlackFloor ? p.darkfieldBlackFloor : 0.0,
                            min: 0.0,
                            max: 0.20,
                            onDoubleTapReset: () => c.updateCameraRawParams(
                              p.copyWith(
                                enableDarkfieldBlackFloor: defaults.enableDarkfieldBlackFloor,
                                darkfieldBlackFloor: defaults.darkfieldBlackFloor,
                              ),
                              switchToFrameCompare: liveColorSwitchToFrame,
                            ),
                            onChanged: (v) => c.updateCameraRawParams(
                              p.copyWith(
                                enableDarkfieldBlackFloor: v >= 0.005,
                                darkfieldBlackFloor: v,
                              ),
                              switchToFrameCompare: liveColorSwitchToFrame,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 9),

                KeyedSubtree(
                  key: _keyAiMetrology,
                  child: _ProSectionCard(
                    key: const Key('pro_section_04'),
                    highlighted: c.activeProNode == ProPipelineNode.aiMetrology,
                    title: zh
                        ? '04 · 原始色度 V5 识别、标定与遥测'
                        : '04 · Natural-Color AI, Calibration & Telemetry',
                    trailing: zh ? '不受调色偏移影响' : 'Zero Color-Shift',
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SwitchListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            zh ? '启用 V5 物种识别与时间戳矢量框' : 'Enable Optional ONNX Specimen Tracking',
                            style: const TextStyle(fontSize: 12),
                          ),
                          subtitle: Text(
                            zh
                                ? '绑定去黑圈/稳像后的原始自然色度画面，防止白平衡干扰分类'
                                : 'Runs on pre-ISP natural-color frames so grading never shifts AI accuracy',
                            style: const TextStyle(fontSize: 12, color: Color(0xFF8B95A5)),
                          ),
                          value: c.stage3bEnableAi,
                          onChanged: c.setStage3bEnableAi,
                        ),
                        if (c.stage3bEnableAi) ...[
                          DropdownButtonFormField<int>(
                            isExpanded: true,
                            initialValue: c.recognizeDevicePref,
                            decoration: InputDecoration(
                              labelText: zh ? '推理硬件后端' : 'Inference Backend',
                              border: const OutlineInputBorder(),
                              isDense: true,
                            ),
                            items: [
                              DropdownMenuItem(
                                value: 0,
                                child: Text(
                                  zh ? '自动 (优先 DirectML GPU，失败回退 CPU)' : 'Auto (DirectML GPU -> CPU Fallback)',
                                  style: const TextStyle(fontSize: 12),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              DropdownMenuItem(
                                value: 1,
                                child: Text(
                                  zh ? '优先 GPU' : 'Prefer GPU',
                                  style: const TextStyle(fontSize: 12),
                                ),
                              ),
                              DropdownMenuItem(
                                value: 2,
                                child: Text(
                                  zh ? '仅使用 CPU' : 'CPU Only',
                                  style: const TextStyle(fontSize: 12),
                                ),
                              ),
                            ],
                            onChanged: (v) => c.setRecognizeDevicePref(v ?? 0),
                          ),
                          SwitchListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: Text(
                              zh ? '同时导出烧录标框副本' : 'Also export burned-in annotation copy',
                              style: const TextStyle(fontSize: 12),
                            ),
                            value: c.burnAnnotationsOnExport,
                            onChanged: c.setBurnAnnotationsOnExport,
                          ),
                        ],
                        const Divider(height: 12, color: Color(0xFF232B38)),
                        _kvRow(
                          zh ? '物理物镜标定' : 'Objective Calibration',
                          c.activeProfile.isCalibrated
                              ? c.activeProfile.displayName(zh)
                              : (zh ? '未标定 (不虚标微米)' : 'Uncalibrated (No Fake µm)'),
                        ),
                        if (rep != null) ...[
                          _kvRow(
                            zh ? '色偏 / 暗角衰减' : 'Color Cast / Vignette',
                            '${rep.diagnostics.colorCastStrength.toStringAsFixed(2)} / ${(rep.diagnostics.vignetteDrop * 100).toStringAsFixed(1)}%',
                          ),
                          _kvRow(
                            zh ? 'Z 轴扫焦增益 / 漂移' : 'Z-Sweep Gain / Drift',
                            '${rep.diagnostics.zSweepGain.toStringAsFixed(2)}x / ${rep.diagnostics.lpDrift.toStringAsFixed(3)}',
                          ),
                          _kvRow(
                            zh ? '帧间抖动 / 闪烁' : 'Frame Jitter / Flicker',
                            '${rep.diagnostics.jitterPx.toStringAsFixed(2)} px / ${rep.diagnostics.flickerDl.toStringAsFixed(2)}',
                          ),
                        ] else
                          _kvRow(
                            zh ? '光学遥测' : 'Optical Telemetry',
                            zh ? '正在后台抽样分析...' : 'Sampling in background...',
                          ),
                        if (!c.activeProfile.isCalibrated) ...[
                          const SizedBox(height: 6),
                          Align(
                            alignment: Alignment.centerRight,
                            child: OutlinedButton(
                              onPressed: widget.onOpenCalibration,
                              style: OutlinedButton.styleFrom(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                minimumSize: Size.zero,
                              ),
                              child: Text(
                                zh ? '配置物镜微米标定...' : 'Configure µm Calibration...',
                                style: const TextStyle(fontSize: 12),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),

        Container(
          padding: const EdgeInsets.all(11),
          decoration: const BoxDecoration(
            color: Color(0xFF161A22),
            border: Border(top: BorderSide(color: Color(0xFF262C38))),
          ),
          child: SizedBox(
            height: 38,
            child: FilledButton.icon(
              key: const Key('btn_pro_render_pipeline'),
              onPressed: c.busy ? null : c.runOrderedPipeline,
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFF0284C7),
                foregroundColor: Colors.white,
              ),
              icon: c.busy
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2.2, color: Colors.white),
                    )
                  : Icon(
                      c.currentPlanProducesStaticImage ? Icons.layers : Icons.play_arrow_rounded,
                      size: 19,
                    ),
              label: Text(
                c.busy
                    ? (c.isActiveClipRendering
                        ? (zh ? '后台渲染中（可继续播放与浏览）...' : 'Rendering in background...')
                        : (zh
                            ? '等待 ${c.renderingClipName ?? "后台任务"} 完成...'
                            : 'Waiting for ${c.renderingClipName ?? "background job"}...'))
                    : (c.currentPlanProducesStaticImage
                        ? (zh ? '合成全焦面静帧成片（直弹结果窗）' : 'Render All-in-Focus Still')
                        : (zh ? '按当前管线渲染对比视频' : 'Render Enhanced Comparison Video')),
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _kvRow(String k, String v) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Expanded(
            child: Text(
              k,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12, color: Color(0xFF8B95A5)),
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              v,
              textAlign: TextAlign.right,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12, fontFamily: 'Consolas'),
            ),
          ),
        ],
      ),
    );
  }
}

class _ProSectionCard extends StatelessWidget {
  const _ProSectionCard({
    super.key,
    required this.highlighted,
    required this.title,
    required this.trailing,
    required this.child,
  });

  final bool highlighted;
  final String title;
  final String trailing;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0xFF141820),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(6),
        side: BorderSide(
          color: highlighted ? const Color(0xFF0284C7) : const Color(0xFF262C38),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFFE2E8F0),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Text(trailing, style: const TextStyle(fontSize: 12, color: Color(0xFF7DD3FC))),
              ],
            ),
            const SizedBox(height: 8),
            child,
          ],
        ),
      ),
    );
  }
}

class _GroupHeader extends StatelessWidget {
  const _GroupHeader(this.title);
  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Text(
        title,
        style: const TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          color: Color(0xFF7DD3FC),
        ),
      ),
    );
  }
}

class _CameraRawSlider extends StatelessWidget {
  const _CameraRawSlider({
    this.sliderKey,
    required this.label,
    required this.valueText,
    required this.value,
    required this.min,
    required this.max,
    this.divisions,
    required this.onDoubleTapReset,
    required this.onChanged,
  });

  final Key? sliderKey;
  final String label;
  final String valueText;
  final double value;
  final double min;
  final double max;
  final int? divisions;
  final VoidCallback onDoubleTapReset;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Column(
        children: [
          GestureDetector(
            onDoubleTap: onDoubleTapReset,
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    label,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, color: Color(0xFFCBD5E1)),
                  ),
                ),
                Text(
                  valueText,
                  style: const TextStyle(
                    fontSize: 12,
                    fontFamily: 'Consolas',
                    fontWeight: FontWeight.w600,
                    color: Color(0xFFE0F2FE),
                  ),
                ),
              ],
            ),
          ),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 2.5,
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 10),
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5.5),
            ),
            child: Slider(
              key: sliderKey,
              min: min,
              max: max,
              divisions: divisions,
              value: value.clamp(min, max),
              onChanged: onChanged,
            ),
          ),
        ],
      ),
    );
  }
}
