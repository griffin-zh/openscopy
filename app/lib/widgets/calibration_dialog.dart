import 'package:material_ui/material_ui.dart';

import '../models/calibration_profile.dart';
import '../state/workbench_controller.dart';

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
  final _nameCtrl = TextEditingController(text: '40x 物镜');
  final _objCtrl = TextEditingController(text: '40x');
  final _illumCtrl = TextEditingController(text: 'Brightfield');
  final _knownUmCtrl = TextEditingController(text: '100');
  late final TextEditingController _measuredPxCtrl;

  @override
  void initState() {
    super.initState();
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
    final width = c.activeImageWidth > 0 ? c.activeImageWidth : 1280;
    final previewCalc = c.engine.computeScaleBar(
      umPerPixel: _computedUmPerPx,
      zoomFactor: 1.0,
      imageWidth: width,
    );
    final fromRuler = (widget.initialMeasuredPx ?? c.rulerDistancePx) > 1.0;

    return AlertDialog(
      backgroundColor: const Color(0xFF161A22),
      title: const Text('物镜物理标定与诚实比例尺', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: const Color(0xFF1D2430),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: const Color(0xFF2C3647)),
                ),
                child: Text(
                  fromRuler
                      ? '已自动带入画布标尺两点实测像素距离。只需输入测微台尺对应微米长度即可完成标定。'
                      : '提示：可在主视口开启顶栏「画布标尺」直接在测微台尺画面上拉线，自动获取像素距离，无需人工估算。未标定时系统绝不虚构微米数。',
                  style: const TextStyle(fontSize: 12.5, color: Color(0xFFCBD5E1), height: 1.45),
                ),
              ),
              const SizedBox(height: 14),
              const Text('已保存标定档案', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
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
                  title: Text(p.name, style: const TextStyle(fontSize: 13)),
                  subtitle: Text(
                    p.isCalibrated
                        ? '${p.umPerPixel.toStringAsFixed(4)} µm/px (基准宽 ${p.refWidth} px) · ${p.objectiveLabel}'
                        : '安全隐藏微米比例尺',
                    style: const TextStyle(fontSize: 12),
                  ),
                  trailing: p.id == CalibrationProfile.uncalibrated.id
                      ? null
                      : IconButton(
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
              const Divider(height: 24, color: Color(0xFF262C38)),
              const Text('新建两点标定档案', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const Key('cal_name_input'),
                      controller: _nameCtrl,
                      style: const TextStyle(fontSize: 13),
                      decoration: const InputDecoration(
                        labelText: '档案名称',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextField(
                      controller: _objCtrl,
                      style: const TextStyle(fontSize: 13),
                      decoration: const InputDecoration(
                        labelText: '物镜倍率',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextField(
                      controller: _illumCtrl,
                      style: const TextStyle(fontSize: 13),
                      decoration: const InputDecoration(
                        labelText: '照明光路',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const Key('cal_um_input'),
                      controller: _knownUmCtrl,
                      onChanged: (_) => setState(() {}),
                      style: const TextStyle(fontSize: 13),
                      decoration: const InputDecoration(
                        labelText: '已知物理长度 (µm)',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextField(
                      key: const Key('cal_px_input'),
                      controller: _measuredPxCtrl,
                      onChanged: (_) => setState(() {}),
                      style: const TextStyle(fontSize: 13),
                      decoration: const InputDecoration(
                        labelText: '画布实测像素距离 (px)',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                _computedUmPerPx > 0
                    ? '换算系数：${_computedUmPerPx.toStringAsFixed(4)} µm/px'
                        '${previewCalc.valid ? " · 比例尺预览：${previewCalc.barUm.toStringAsFixed(0)} µm = ${previewCalc.barPixels} px" : ""}'
                    : '请输入正数以计算物理换算系数',
                style: const TextStyle(fontSize: 12.5, color: Color(0xFF38BDF8)),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('关闭')),
        FilledButton(
          key: const Key('cal_save_btn'),
          onPressed: _computedUmPerPx <= 0
              ? null
              : () {
                  final profile = CalibrationProfile(
                    id: 'cal_${DateTime.now().millisecondsSinceEpoch}',
                    name: _nameCtrl.text.trim().isEmpty ? '自定义物镜' : _nameCtrl.text.trim(),
                    objectiveLabel: _objCtrl.text.trim(),
                    illuminationLabel: _illumCtrl.text.trim(),
                    umPerPixel: _computedUmPerPx,
                    refWidth: width,
                  );
                  c.saveCalibrationProfile(profile);
                  Navigator.pop(context);
                },
          child: const Text('保存并启用标定'),
        ),
      ],
    );
  }
}
