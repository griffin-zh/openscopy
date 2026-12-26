import 'package:material_ui/material_ui.dart';

import '../models/playbooks.dart';
import '../state/workbench_controller.dart';

void showArtifactGuideDialog(BuildContext context, {bool zh = true}) {
  showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: const Color(0xFF161A22),
      title: Text(
        zh ? '常见伪影排雷图鉴（非生物干扰物）' : 'Common Non-Biological Microscopy Artifacts',
        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
      ),
      content: SizedBox(
        width: 540,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ...kArtifactGuides.map(
              (item) => Container(
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFF1D222C),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: const Color(0xFF2B3240)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.name(zh),
                      style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      zh ? '外观特征：${item.looksLike(true)}' : 'Appearance: ${item.looksLike(false)}',
                      style: const TextStyle(fontSize: 12.5),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      zh ? '规避建议：${item.howToAvoid(true)}' : 'Tip: ${item.howToAvoid(false)}',
                      style: const TextStyle(fontSize: 12.5, color: Color(0xFF7DD3FC)),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              zh
                  ? '合规声明：OpenScopy 仅用于科普显微观察与图像处理，严禁用于人体体液、寄生虫等临床医疗诊断。'
                  : 'Disclaimer: OpenScopy is intended solely for educational and hobbyist microscopy processing. Do NOT use for clinical or medical diagnosis.',
              style: const TextStyle(fontSize: 12, color: Color(0xFFFBBF24)),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: Text(zh ? '知道了' : 'Got It'),
        ),
      ],
    ),
  );
}

class HomePlaybookView extends StatelessWidget {
  const HomePlaybookView({
    super.key,
    required this.controller,
    required this.onPickMediaFile,
    required this.onPickSequenceDir,
  });

  final WorkbenchController controller;
  final VoidCallback onPickMediaFile;
  final VoidCallback onPickSequenceDir;

  @override
  Widget build(BuildContext context) {
    final zh = controller.isZh;
    return Container(
      color: const Color(0xFF090B0E),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 980),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 26),
                  decoration: BoxDecoration(
                    color: const Color(0xFF12161E),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: const Color(0xFF2B3545)),
                  ),
                  child: Column(
                    children: [
                      const Icon(
                        Icons.video_collection_outlined,
                        size: 36,
                        color: Color(0xFF38BDF8),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        zh
                            ? '把显微镜视频、照片或连拍文件夹拖到这里'
                            : 'Drop Microscopy Videos, Stills, or Image Sequence Folders Here',
                        textAlign: TextAlign.center,
                        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        zh
                            ? '导入即刻内嵌播放原片，并自动按序编排「去黑圈 → 焦点堆叠/稳像/延时 → 画质显影与物种识别」管线'
                            : 'Instant GPU-graded playback with automatic triage: Eyepiece Auto-Crop -> Focus Stack / Stabilize / Time-Lapse -> Micro-ISP & Honest Scale Bar',
                        textAlign: TextAlign.center,
                        style: const TextStyle(fontSize: 13, color: Color(0xFF9AA3B2)),
                      ),
                      const SizedBox(height: 18),
                      Wrap(
                        spacing: 10,
                        runSpacing: 10,
                        alignment: WrapAlignment.center,
                        children: [
                          FilledButton.icon(
                            key: const Key('btn_pick_file'),
                            onPressed: onPickMediaFile,
                            icon: const Icon(Icons.file_open_outlined, size: 17),
                            label: Text(zh ? '导入视频或图像' : 'Open Video or Image'),
                          ),
                          OutlinedButton.icon(
                            key: const Key('btn_pick_seq_dir'),
                            onPressed: onPickSequenceDir,
                            icon: const Icon(Icons.account_tree_outlined, size: 17),
                            label: Text(
                              zh ? '导入文件夹目录树（或连拍序列）' : 'Open Folder Tree / TIFF Sequence',
                            ),
                          ),
                          TextButton.icon(
                            key: const Key('btn_artifact_guide'),
                            onPressed: () => showArtifactGuideDialog(context, zh: zh),
                            icon: const Icon(Icons.help_outline, size: 17),
                            label: Text(zh ? '常见伪影排雷图鉴' : 'Artifact Reference Guide'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 22),
                Row(
                  children: [
                    Text(
                      zh ? '实拍示例与拍摄工作流模板' : 'Built-in Demos & Microscopy Workflow Playbooks',
                      style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        zh
                            ? '点击样片可直接载入播放器与自动诊断管线'
                            : 'Click Try Demo on any card to test the live pipeline immediately',
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12.5, color: Color(0xFF8B95A5)),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                LayoutBuilder(
                  builder: (context, constraints) {
                    final cols = constraints.maxWidth > 760 ? 3 : 2;
                    final itemWidth = (constraints.maxWidth - (cols - 1) * 12) / cols;
                    return Wrap(
                      spacing: 12,
                      runSpacing: 12,
                      children: kHomePlaybooks.map((pb) {
                        final samplePath = controller.resolvePlaybookSamplePath(pb);
                        return SizedBox(
                          width: itemWidth,
                          child: _TemplateCard(
                            playbook: pb,
                            zh: zh,
                            sampleAvailable: samplePath.isNotEmpty,
                            onTrySample: samplePath.isEmpty
                                ? null
                                : () => controller.loadMedia(samplePath),
                          ),
                        );
                      }).toList(),
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TemplateCard extends StatelessWidget {
  const _TemplateCard({
    required this.playbook,
    required this.zh,
    required this.sampleAvailable,
    required this.onTrySample,
  });

  final MicroPlaybook playbook;
  final bool zh;
  final bool sampleAvailable;
  final VoidCallback? onTrySample;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF131720),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: const Color(0xFF262C38)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: const Color(0xFF182635),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  playbook.tag(zh),
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF7DD3FC),
                  ),
                ),
              ),
              const Spacer(),
              if (sampleAvailable)
                TextButton(
                  key: Key('sample_${playbook.id}'),
                  onPressed: onTrySample,
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: Text(
                    zh ? '载入样片 →' : 'Try Demo ->',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            playbook.title(zh),
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 5),
          Text(
            zh ? '观察对象：${playbook.specimen(true)}' : 'Specimens: ${playbook.specimen(false)}',
            style: const TextStyle(fontSize: 12, color: Color(0xFFB0B8C5)),
          ),
          const SizedBox(height: 3),
          Text(
            zh ? '采集要点：${playbook.captureTip(true)}' : 'Capture: ${playbook.captureTip(false)}',
            style: const TextStyle(fontSize: 12, color: Color(0xFF8B95A5), height: 1.4),
          ),
          const SizedBox(height: 8),
          Text(
            zh
                ? '自动管线：${playbook.recommendedAction(true)}'
                : 'Pipeline: ${playbook.recommendedAction(false)}',
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: Color(0xFF38BDF8),
            ),
          ),
        ],
      ),
    );
  }
}
