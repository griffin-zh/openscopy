import 'dart:convert';
import 'dart:io';

// Calibration profile with automatic cross-resolution um/px rescaling.
// Honors OpenScopy's strict rule: umPerPixel <= 0 means uncalibrated (never fabricate).
class CalibrationProfile {
  const CalibrationProfile({
    required this.id,
    required this.name,
    required this.objectiveLabel,
    required this.illuminationLabel,
    required this.umPerPixel,
    required this.refWidth,
  });

  final String id;
  final String name;
  final String objectiveLabel;
  final String illuminationLabel;
  final double umPerPixel;
  final int refWidth;

  bool get isCalibrated => umPerPixel > 0.0;

  String displayName(bool zh) {
    if (id == uncalibrated.id) {
      return zh ? '未标定（隐藏比例尺）' : 'Uncalibrated (Scale Bar Hidden)';
    }
    if (!zh && name == '40x 物镜') return '40x Objective';
    if (!zh && name == '未命名物镜') return 'Custom Objective';
    if (!zh && name == '画布拉线标定') return 'Ruler Calibration';
    return name;
  }

  // Rescales um/px proportionally when the current video width differs from calibration width.
  double effectiveUmPerPixel(int currentWidth) {
    if (umPerPixel <= 0.0) return 0.0;
    if (refWidth <= 0 || currentWidth <= 0) return umPerPixel;
    return umPerPixel * (refWidth / currentWidth);
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'objective_label': objectiveLabel,
        'illumination_label': illuminationLabel,
        'um_per_pixel': umPerPixel,
        'ref_width': refWidth,
      };

  factory CalibrationProfile.fromJson(Map<String, dynamic> j) => CalibrationProfile(
        id: j['id'] as String? ?? '',
        name: j['name'] as String? ?? '未命名物镜',
        objectiveLabel: j['objective_label'] as String? ?? '',
        illuminationLabel: j['illumination_label'] as String? ?? '',
        umPerPixel: (j['um_per_pixel'] as num?)?.toDouble() ?? 0.0,
        refWidth: (j['ref_width'] as num?)?.toInt() ?? 0,
      );

  static const uncalibrated = CalibrationProfile(
    id: 'uncalibrated',
    name: '未标定（隐藏比例尺）',
    objectiveLabel: '',
    illuminationLabel: '',
    umPerPixel: 0.0,
    refWidth: 0,
  );
}

class CalibrationStore {
  CalibrationStore(this.filePath);

  final String filePath;

  List<CalibrationProfile> load() {
    final f = File(filePath);
    if (!f.existsSync()) return [CalibrationProfile.uncalibrated];
    try {
      final list = jsonDecode(f.readAsStringSync()) as List<dynamic>;
      final items =
          list.map((e) => CalibrationProfile.fromJson(e as Map<String, dynamic>)).toList();
      if (!items.any((p) => p.id == CalibrationProfile.uncalibrated.id)) {
        items.insert(0, CalibrationProfile.uncalibrated);
      }
      return items;
    } catch (_) {
      return [CalibrationProfile.uncalibrated];
    }
  }

  void save(List<CalibrationProfile> profiles) {
    try {
      final f = File(filePath);
      f.parent.createSync(recursive: true);
      f.writeAsStringSync(jsonEncode(profiles.map((e) => e.toJson()).toList()));
    } on FileSystemException {
      // Keep profile active in memory when disk path is restricted.
    }
  }
}
