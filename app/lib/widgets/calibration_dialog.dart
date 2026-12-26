import 'package:material_ui/material_ui.dart';

import '../models/calibration_profile.dart';
import '../state/workbench_controller.dart';
import '../theme/ui_tokens.dart';

class CalibrationDialog extends StatefulWidget {
  const CalibrationDialog({
    super.key,
    required this.controller,
    this.initialMeasuredPx,
  });

  final WorkbenchController controller;
  final double? initialMeasuredPx;

  @override
  State<CalibrationDialog> createState() => _CalibrationDialogState();
}

class _CalibrationDialogState extends State<CalibrationDialog> {
  late final TextEditingController _nameCtrl;
  final _objCtrl = TextEditingController(text: '40x');
  final _illumCtrl = TextEditingController(text: 'Brightfield');
  final _knownUmCtrl = TextEditingController(text: '100');
  late final TextEditingController _measuredPxCtrl;

  @override
  void initState() {
    super.initState();
    _nameCtrl = TextEditingController(
      text: widget.controller.isZh ? '40x 物镜' : '40x Objective',
    );
    final initPx = widget.initialMeasuredPx ?? widget.controller.rulerDistancePx;
    _measuredPxCtrl = TextEditingController(
      text: initPx > 1.0 ? initPx.toStringAsFixed(1) : '250',
    );
  }

  double get _computedUmPerPx {
    final um = double.tryParse(_knownUmCtrl.text) ?? 0.0;
    final px = double.tryParse(_measuredPxCtrl.text) ?? 0.0;
    return (um > 0 && px > 0) ? (um / px) : 0.0;
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _objCtrl.dispose();
    _illumCtrl.dispose();
    _knownUmCtrl.dispose();
    _measuredPxCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final zh = c.isZh;
    final width = c.activeImageWidth > 0 ? c.activeImageWidth : 1280;
    final previewCalc = c.engine.computeScaleBar(
      umPerPixel: _computedUmPerPx,
      zoomFactor: 1.0,
      imageWidth: width,
    );
    final fromRuler = (widget.initialMeasuredPx ?? c.rulerDistancePx) > 1.0;

    return AlertDialog(
      backgroundColor: UiTokens.bgPanel,
      title: Text(
        zh ? '物镜物理标定与诚实比例尺' : 'Physical Objective Calibration & Honest Scale Bar',
        style: const TextStyle(fontSize: UiTokens.fsLg, fontWeight: FontWeight.w700),
      ),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: UiTokens.bgElevated,
                  borderRadius: BorderRadius.circular(UiTokens.rMd),
                ),
                child: Text(
                  fromRuler
                      ? (zh
                          ? '已自动带入画布标尺两点实测像素距离。只需输入测微台尺对应微米长度即可完成标定。'
                          : 'Measured pixel span imported from the canvas ruler. Enter the known stage-micrometer distance in um to save calibration.')
                      : (zh
                          ? '提示：可在主视口开启顶栏「画布标尺」直接在测微台尺画面上拉线，自动获取像素距离，无需人工估算。未标定时系统绝不虚构微米数。'
                          : 'Tip: enable Canvas Ruler in the viewport toolbar to drag across a stage micrometer image directly. OpenScopy never fabricates micrometer bars when uncalibrated.'),
                  style: const TextStyle(
                    fontSize: UiTokens.fsSm,
                    color: UiTokens.textSecondary,
                    height: 1.45,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Text(
                zh ? '已保存标定档案' : 'Saved Calibration Profiles',
                style: const TextStyle(fontSize: UiTokens.fsSm, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 4),
              ...c.profiles.map((p) {
                final selected = p.id == c.activeProfile.id;
                return ListTile(
                  dense: true,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                  selected: selected,
                  leading: Icon(
                    selected ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                    size: 18,
                  ),
                  title: Text(p.displayName(zh), style: const TextStyle(fontSize: UiTokens.fsSm)),
                  subtitle: Text(
                    p.isCalibrated
                        ? (zh
                            ? '${p.umPerPixel.toStringAsFixed(4)} µm/px (基准宽 ${p.refWidth} px) · ${p.objectiveLabel}'
                            : '${p.umPerPixel.toStringAsFixed(4)} µm/px (ref width ${p.refWidth} px) · ${p.objectiveLabel}')
                        : (zh ? '安全隐藏微米比例尺' : 'Suppresses uncalibrated micrometer scale bar'),
                    style: const TextStyle(fontSize: UiTokens.fsXs),
                  ),
                  trailing: p.id == CalibrationProfile.uncalibrated.id
                      ? null
                      : IconButton(
                          tooltip: zh ? '删除标定档案' : 'Delete calibration profile',
                          icon: const Icon(Icons.delete_outline, size: 18),
                          onPressed: () {
                            c.deleteCalibrationProfile(p.id);
                            setState(() {});
                          },
                        ),
                  onTap: () {
                    c.selectCalibration(p);
                    setState(() {});
                  },
                );
              }),
              const Divider(height: 24, color: UiTokens.borderSubtle),
              Text(
                zh ? '新建两点标定档案' : 'Create 2-Point Calibration Profile',
                style: const TextStyle(fontSize: UiTokens.fsSm, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const Key('cal_name_input'),
                      controller: _nameCtrl,
                      style: const TextStyle(fontSize: UiTokens.fsSm),
                      decoration: InputDecoration(
                        labelText: zh ? '档案名称' : 'Profile Name',
                        border: const OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _objCtrl,
                      style: const TextStyle(fontSize: UiTokens.fsSm),
                      decoration: InputDecoration(
                        labelText: zh ? '物镜倍率' : 'Objective',
                        border: const OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _illumCtrl,
                      style: const TextStyle(fontSize: UiTokens.fsSm),
                      decoration: InputDecoration(
                        labelText: zh ? '照明光路' : 'Illumination',
                        border: const OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const Key('cal_um_input'),
                      controller: _knownUmCtrl,
                      onChanged: (_) => setState(() {}),
                      style: const TextStyle(fontSize: UiTokens.fsSm),
                      decoration: InputDecoration(
                        labelText: zh ? '已知物理长度 (µm)' : 'Known Physical Length (µm)',
                        border: const OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      key: const Key('cal_px_input'),
                      controller: _measuredPxCtrl,
                      onChanged: (_) => setState(() {}),
                      style: const TextStyle(fontSize: UiTokens.fsSm),
                      decoration: InputDecoration(
                        labelText: zh ? '画布实测像素距离 (px)' : 'Measured Pixel Distance (px)',
                        border: const OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                _computedUmPerPx > 0
                    ? (zh
                        ? '换算系数：${_computedUmPerPx.toStringAsFixed(4)} µm/px'
                            '${previewCalc.valid ? " · 比例尺预览：${previewCalc.barUm.toStringAsFixed(0)} µm = ${previewCalc.barPixels} px" : ""}'
                        : 'Scale factor: ${_computedUmPerPx.toStringAsFixed(4)} µm/px'
                            '${previewCalc.valid ? " · Bar preview: ${previewCalc.barUm.toStringAsFixed(0)} µm = ${previewCalc.barPixels} px" : ""}')
                    : (zh ? '请输入正数以计算物理换算系数' : 'Enter positive numbers to compute µm/px'),
                style: const TextStyle(fontSize: UiTokens.fsXs, color: UiTokens.accentBright),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(zh ? '关闭' : 'Close'),
        ),
        FilledButton(
          key: const Key('cal_save_btn'),
          onPressed: _computedUmPerPx <= 0
              ? null
              : () {
                  final profile = CalibrationProfile(
                    id: 'cal_${DateTime.now().millisecondsSinceEpoch}',
                    name: _nameCtrl.text.trim().isEmpty
                        ? (zh ? '自定义物镜' : 'Custom Objective')
                        : _nameCtrl.text.trim(),
                    objectiveLabel: _objCtrl.text.trim(),
                    illuminationLabel: _illumCtrl.text.trim(),
                    umPerPixel: _computedUmPerPx,
                    refWidth: width,
                  );
                  c.saveCalibrationProfile(profile);
                  Navigator.pop(context);
                },
          child: Text(zh ? '保存并启用标定' : 'Save & Activate'),
        ),
      ],
    );
  }
}
