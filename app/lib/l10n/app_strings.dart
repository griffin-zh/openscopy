import 'dart:convert';
import 'dart:io';
import 'dart:ui' show PlatformDispatcher;
import 'package:path/path.dart' as p;

enum AppLocale { en, zh }

AppLocale resolveInitialAppLocale(
  String workRootDir, {
  String? systemLocaleOverride,
}) {
  final envLoc = (Platform.environment['OPENSCOPY_LOCALE'] ?? '').trim().toLowerCase();
  if (envLoc.startsWith('en')) return AppLocale.en;
  if (envLoc.startsWith('zh')) return AppLocale.zh;

  if (workRootDir.isNotEmpty) {
    try {
      final f = File(p.join(workRootDir, 'ui_settings.json'));
      if (f.existsSync()) {
        final j = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
        final saved = (j['locale'] as String? ?? '').toLowerCase();
        if (saved == 'en') return AppLocale.en;
        if (saved == 'zh') return AppLocale.zh;
      }
    } catch (_) {}
  }

  final sys = (systemLocaleOverride ??
          PlatformDispatcher.instance.locale.toLanguageTag())
      .toLowerCase();
  if (sys.startsWith('zh')) return AppLocale.zh;
  return AppLocale.en;
}

void saveAppLocalePreference(String workRootDir, AppLocale locale) {
  if (workRootDir.isEmpty) return;
  try {
    final f = File(p.join(workRootDir, 'ui_settings.json'));
    f.parent.createSync(recursive: true);
    Map<String, dynamic> doc = {};
    if (f.existsSync()) {
      try {
        doc = (jsonDecode(f.readAsStringSync()) as Map<String, dynamic>?) ?? {};
      } catch (_) {}
    }
    doc['locale'] = locale == AppLocale.zh ? 'zh' : 'en';
    f.writeAsStringSync(jsonEncode(doc));
  } catch (_) {}
}

String formatClassNameEn(String raw) {
  const map = <String, String>{
    'algae_green': 'Green Algae',
    'cyanobacteria': 'Cyanobacteria',
    'diatom': 'Diatom',
    'rotifer': 'Rotifer',
    'ciliate': 'Ciliate',
    'flagellate': 'Flagellate',
    'amoeba': 'Amoeba',
    'nematode': 'Nematode',
    'tardigrade': 'Tardigrade',
    'daphnia_copepod': 'Daphnia / Copepod',
    'pollen': 'Pollen',
    'plant_cell_tissue': 'Plant Tissue',
    'mold_fungi_spore': 'Mold / Spore',
    'crystal_mineral': 'Crystal',
    'artifact_fiber_bubble': 'Artifact',
  };
  final hit = map[raw];
  if (hit != null) return hit;
  if (raw.isEmpty) return 'Specimen';
  return raw
      .split('_')
      .where((s) => s.isNotEmpty)
      .map((s) => '${s[0].toUpperCase()}${s.substring(1)}')
      .join(' ');
}

String translateBackendStageLabel(String raw, bool zh) {
  if (zh || raw.isEmpty) return raw;
  const map = <String, String>{
    '几何视野检测与对齐': 'Detecting eyepiece geometry & alignment',
    '多焦面配准与焦点堆叠': 'Aligning focal planes & focus stacking',
    '延时去闪烁与防漂移合成': 'Deflickering & stabilizing time-lapse',
    '显微画质显影': 'Applying Micro-ISP grading',
    '显微画质显影封装': 'Encoding Micro-ISP video',
    'GPU 异步流式渲染视频': 'GPU async streaming video render',
    '按序流式渲染视频': 'Streaming video pipeline render',
    'V5 物种识别与计数': 'Running AI specimen detection',
    'V5 物种跟踪与统计': 'Running AI specimen tracking',
    'V5 物种识别': 'Running AI specimen recognition',
    '处理完成': 'Completed',
    '正在启动管线...': 'Starting pipeline...',
    '正在强制取消并清理临时文件...': 'Cancelling and cleaning temporary files...',
  };
  return map[raw] ?? raw;
}

String translateBackendError(String raw, bool zh) {
  if (zh || raw.isEmpty) return raw;
  const map = <String, String>{
    '参数无效': 'Invalid argument',
    '无法读取或写入文件': 'Failed to read or write media file',
    '平场参考图包含样本纹理，已被安全拒绝':
        'Flat-field reference contains specimen texture and was rejected',
    '内核处理失败': 'Core processing failed',
    '模型包校验失败（清单或哈希异常）': 'Model package manifest or SHA-256 verification failed',
    '模型授权被商业构建拦截': 'Model package blocked by commercial license gate',
    '当前构建未启用 ONNX Runtime': 'ONNX Runtime is not enabled in this build',
    '已取消出片': 'Cancelled',
  };
  if (map.containsKey(raw)) return map[raw]!;
  if (raw.startsWith('内核错误')) {
    return raw.replaceFirst('内核错误', 'Core error');
  }
  return raw;
}
