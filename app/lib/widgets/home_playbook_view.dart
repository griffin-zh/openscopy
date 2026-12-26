import 'dart:io' show Platform;
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/services.dart' show AssetBundle, rootBundle;
import 'package:material_ui/material_ui.dart';

import '../models/playbooks.dart';
import '../state/workbench_controller.dart';
import '../theme/ui_tokens.dart';

IconData guideStepIconData(GuideStepIcon step) => switch (step) {
      GuideStepIcon.crop => Icons.crop_free,
      GuideStepIcon.stabilize => Icons.vibration,
      GuideStepIcon.stack => Icons.layers,
      GuideStepIcon.timelapse => Icons.timelapse,
      GuideStepIcon.isp => Icons.auto_awesome,
      GuideStepIcon.darkfield => Icons.contrast,
      GuideStepIcon.ai => Icons.center_focus_strong,
    };

String guideStepShortLabel(GuideStepIcon step, bool zh) => switch (step) {
      GuideStepIcon.crop => zh ? '裁黑圈' : 'Crop',
      GuideStepIcon.stabilize => zh ? '稳像' : 'Stab',
      GuideStepIcon.stack => zh ? '堆叠' : 'Stack',
      GuideStepIcon.timelapse => zh ? '延时' : 'TL',
      GuideStepIcon.isp => zh ? '显影' : 'ISP',
      GuideStepIcon.darkfield => zh ? '护黑' : 'Dark',
      GuideStepIcon.ai => zh ? 'AI框' : 'AI',
    };

void showGuideGifLightbox(
  BuildContext context, {
  required String gifAsset,
  required String title,
  required String leftBadge,
  required String rightBadge,
  required bool zh,
}) {
  showDialog<void>(
    context: context,
    builder: (ctx) => Dialog(
      backgroundColor: UiTokens.bgPanel,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 740),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      title,
                      style: const TextStyle(
                        fontSize: UiTokens.fsLg,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: zh ? '关闭' : 'Close',
                    onPressed: () => Navigator.pop(ctx),
                    icon: const Icon(Icons.close, size: 18),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(UiTokens.rMd),
                child: AspectRatio(
                  aspectRatio: 354 / 196,
                  child: GuideAbGifBanner(
                    gifAsset: gifAsset,
                    leftBadge: leftBadge,
                    rightBadge: rightBadge,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

// Decodes a single representative frame from an animated GIF when running under flutter_test
// so real GIF pixels render in Golden/layout snapshots without stalling tester.pumpAndSettle().
class _TestSingleFrameGifProvider extends ImageProvider<_TestSingleFrameGifProvider> {
  const _TestSingleFrameGifProvider(this.assetName, {this.bundle});

  final String assetName;
  final AssetBundle? bundle;

  @override
  Future<_TestSingleFrameGifProvider> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<_TestSingleFrameGifProvider>(this);

  @override
  ImageStreamCompleter loadImage(
    _TestSingleFrameGifProvider key,
    ImageDecoderCallback decode,
  ) =>
      OneFrameImageStreamCompleter(_loadMidFrame(key));

  Future<ImageInfo> _loadMidFrame(_TestSingleFrameGifProvider key) async {
    final data = await (key.bundle ?? rootBundle).load(key.assetName);
    final codec = await ui.instantiateImageCodec(data.buffer.asUint8List());
    final targetIdx = codec.frameCount > 2 ? codec.frameCount ~/ 2 : 0;
    ui.FrameInfo? frame;
    for (var i = 0; i <= targetIdx; i++) {
      frame?.image.dispose();
      frame = await codec.getNextFrame();
    }
    return ImageInfo(image: frame!.image);
  }

  @override
  bool operator ==(Object other) =>
      other is _TestSingleFrameGifProvider && other.assetName == assetName;

  @override
  int get hashCode => assetName.hashCode;
}

class GuideAbGifBanner extends StatelessWidget {
  const GuideAbGifBanner({
    super.key,
    required this.gifAsset,
    required this.leftBadge,
    required this.rightBadge,
    this.onTapZoom,
  });

  final String gifAsset;
  final String leftBadge;
  final String rightBadge;
  final VoidCallback? onTapZoom;

  @override
  Widget build(BuildContext context) {
    final inFlutterTest = Platform.environment['FLUTTER_TEST'] == 'true';
    final ImageProvider provider = inFlutterTest
        ? _TestSingleFrameGifProvider(gifAsset, bundle: DefaultAssetBundle.of(context))
        : AssetImage(gifAsset);
    final content = Stack(
      fit: StackFit.expand,
      children: [
        ColoredBox(
          color: UiTokens.bgCanvas,
          child: Image(
            image: provider,
            fit: BoxFit.cover,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => const Center(
              child: Icon(Icons.compare, size: 28, color: UiTokens.accent),
            ),
          ),
        ),
        Positioned(
          left: 6,
          bottom: 6,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: UiTokens.bgScrim,
              borderRadius: BorderRadius.circular(UiTokens.rSm),
            ),
            child: Text(
              leftBadge,
              style: const TextStyle(
                fontSize: UiTokens.fsXs,
                color: UiTokens.textSecondary,
              ),
            ),
          ),
        ),
        Positioned(
          right: 6,
          bottom: 6,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: UiTokens.bgAccentSubtle,
              borderRadius: BorderRadius.circular(UiTokens.rSm),
            ),
            child: Text(
              rightBadge,
              style: const TextStyle(
                fontSize: UiTokens.fsXs,
                fontWeight: FontWeight.w600,
                color: UiTokens.accentBright,
              ),
            ),
          ),
        ),
        if (onTapZoom != null)
          Positioned(
            right: 6,
            top: 6,
            child: Container(
              width: 24,
              height: 24,
              decoration: BoxDecoration(
                color: UiTokens.bgScrim,
                borderRadius: BorderRadius.circular(UiTokens.rSm),
              ),
              child: const Icon(
                Icons.zoom_out_map,
                size: 13,
                color: UiTokens.textSecondary,
              ),
            ),
          ),
      ],
    );

    if (onTapZoom == null) return content;
    return InkWell(onTap: onTapZoom, child: content);
  }
}

void showArtifactGuideDialog(BuildContext context, {bool zh = true}) {
  showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: UiTokens.bgPanel,
      title: Text(
        zh ? '常见伪影图鉴' : 'Common Artifacts',
        style: const TextStyle(fontSize: UiTokens.fsLg, fontWeight: FontWeight.w700),
      ),
      content: SizedBox(
        width: 500,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ...kArtifactGuides.map(
              (item) => Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: UiTokens.bgElevated,
                  borderRadius: BorderRadius.circular(UiTokens.rMd),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 52,
                      height: 52,
                      decoration: BoxDecoration(
                        color: UiTokens.bgCanvas,
                        borderRadius: BorderRadius.circular(UiTokens.rSm),
                      ),
                      child: CustomPaint(
                        painter: _ArtifactSchematicPainter(item.id),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            item.name(zh),
                            style: const TextStyle(
                              fontSize: UiTokens.fsMd,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            item.looksLike(zh),
                            style: const TextStyle(
                              fontSize: UiTokens.fsXs,
                              color: UiTokens.textSecondary,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '✓ ${item.howToAvoid(zh)}',
                            style: const TextStyle(
                              fontSize: UiTokens.fsXs,
                              color: UiTokens.accentBright,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              zh
                  ? '仅用于科普显微图像处理，严禁用于临床医疗诊断。'
                  : 'For educational microscopy only. Never use for clinical diagnosis.',
              style: const TextStyle(fontSize: UiTokens.fsXs, color: UiTokens.warning),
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

class _ArtifactSchematicPainter extends CustomPainter {
  const _ArtifactSchematicPainter(this.kind);
  final String kind;

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width * 0.5, size.height * 0.5);
    if (kind == 'bubble') {
      canvas.drawCircle(c, 16, Paint()..color = UiTokens.textPrimary);
      canvas.drawCircle(
        c,
        16,
        Paint()
          ..color = UiTokens.borderSubtle
          ..style = PaintingStyle.stroke
          ..strokeWidth = 5.5,
      );
      canvas.drawCircle(
        c.translate(-5, -5),
        3.5,
        Paint()..color = UiTokens.accentBright,
      );
    } else if (kind == 'fiber') {
      final path = Path()
        ..moveTo(8, 40)
        ..cubicTo(18, 34, 24, 14, 44, 12);
      canvas.drawPath(
        path,
        Paint()
          ..color = UiTokens.accentBright
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3.2
          ..strokeCap = StrokeCap.round,
      );
      canvas.drawLine(
        const Offset(14, 14),
        const Offset(38, 38),
        Paint()
          ..color = UiTokens.textMuted
          ..strokeWidth = 1.6,
      );
    } else {
      canvas.drawCircle(
        c,
        20,
        Paint()
          ..color = UiTokens.borderSubtle
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5,
      );
      for (final pt in const [Offset(19, 18), Offset(33, 24), Offset(25, 34)]) {
        canvas.drawCircle(pt, 2.8, Paint()..color = UiTokens.textMuted);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _ArtifactSchematicPainter old) => old.kind != kind;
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
    final flowNodes = <(IconData, String)>[
      (Icons.crop_free, zh ? '裁黑圈' : 'Crop'),
      (Icons.layers, zh ? '稳像 / 堆叠 / 延时' : 'Stack / Stab / TL'),
      (Icons.auto_awesome, zh ? '显影' : 'Micro-ISP'),
      (Icons.center_focus_strong, zh ? 'AI 识别' : 'AI ROI'),
    ];

    return Container(
      color: UiTokens.bgWorkspace,
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1020),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
                  decoration: BoxDecoration(
                    color: UiTokens.bgPanel,
                    borderRadius: BorderRadius.circular(UiTokens.rMd),
                    border: Border.all(color: UiTokens.borderSubtle),
                  ),
                  child: Column(
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.video_collection_outlined,
                            size: 24,
                            color: UiTokens.accent,
                          ),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              zh
                                  ? '拖入视频、照片或序列文件夹'
                                  : 'Drop Video, Photo, or Sequence Folder',
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                fontSize: UiTokens.fsXl,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        alignment: WrapAlignment.center,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          for (var i = 0; i < flowNodes.length; i++) ...[
                            if (i > 0)
                              const Icon(
                                Icons.arrow_forward_rounded,
                                size: 14,
                                color: UiTokens.textMuted,
                              ),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                              decoration: BoxDecoration(
                                color: UiTokens.bgElevated,
                                borderRadius: BorderRadius.circular(UiTokens.rSm),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(flowNodes[i].$1, size: 14, color: UiTokens.accent),
                                  const SizedBox(width: 4),
                                  Text(
                                    flowNodes[i].$2,
                                    style: const TextStyle(
                                      fontSize: UiTokens.fsXs,
                                      color: UiTokens.textSecondary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 14),
                      Wrap(
                        spacing: 10,
                        runSpacing: 8,
                        alignment: WrapAlignment.center,
                        children: [
                          FilledButton.icon(
                            key: const Key('btn_pick_file'),
                            onPressed: onPickMediaFile,
                            icon: const Icon(Icons.file_open_outlined, size: 16),
                            label: Text(zh ? '选择文件' : 'Open File'),
                          ),
                          OutlinedButton.icon(
                            key: const Key('btn_pick_seq_dir'),
                            onPressed: onPickSequenceDir,
                            icon: const Icon(Icons.account_tree_outlined, size: 16),
                            label: Text(zh ? '选择文件夹' : 'Open Folder'),
                          ),
                          TextButton.icon(
                            key: const Key('btn_artifact_guide'),
                            onPressed: () => showArtifactGuideDialog(context, zh: zh),
                            icon: const Icon(Icons.help_outline, size: 16),
                            label: Text(zh ? '伪影图鉴' : 'Artifacts'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                LayoutBuilder(
                  builder: (context, constraints) {
                    final cols = constraints.maxWidth > 760 ? 3 : 2;
                    final itemWidth = math
                        .max(200.0, (constraints.maxWidth - (cols - 1) * 12) / cols)
                        .floorToDouble();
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
      decoration: BoxDecoration(
        color: UiTokens.bgPanel,
        borderRadius: BorderRadius.circular(UiTokens.rMd),
        border: Border.all(color: UiTokens.borderSubtle),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            height: 148,
            width: double.infinity,
            child: GuideAbGifBanner(
              gifAsset: playbook.gifAsset,
              leftBadge: playbook.leftBadge(zh),
              rightBadge: playbook.rightBadge(zh),
              onTapZoom: () => showGuideGifLightbox(
                context,
                gifAsset: playbook.gifAsset,
                title: playbook.title(zh),
                leftBadge: playbook.leftBadge(zh),
                rightBadge: playbook.rightBadge(zh),
                zh: zh,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: UiTokens.bgAccentSubtle,
                        borderRadius: BorderRadius.circular(UiTokens.rSm),
                      ),
                      child: Text(
                        playbook.tag(zh),
                        style: const TextStyle(
                          fontSize: UiTokens.fsXs,
                          fontWeight: FontWeight.w600,
                          color: UiTokens.accentBright,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    for (var i = 0; i < playbook.steps.length; i++) ...[
                      if (i > 0)
                        const Padding(
                          padding: EdgeInsets.symmetric(horizontal: 2),
                          child: Icon(
                            Icons.chevron_right,
                            size: 13,
                            color: UiTokens.textMuted,
                          ),
                        ),
                      Tooltip(
                        message: guideStepShortLabel(playbook.steps[i], zh),
                        child: Icon(
                          guideStepIconData(playbook.steps[i]),
                          size: 14,
                          color: UiTokens.textSecondary,
                        ),
                      ),
                    ],
                    const Spacer(),
                    if (sampleAvailable)
                      TextButton(
                        key: Key('sample_${playbook.id}'),
                        onPressed: onTrySample,
                        child: Text(
                          zh ? '试玩 ▶' : 'Demo ->',
                          style: const TextStyle(fontSize: UiTokens.fsXs),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  playbook.title(zh),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: UiTokens.fsMd,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  playbook.captureTip(zh),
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
        ],
      ),
    );
  }
}
