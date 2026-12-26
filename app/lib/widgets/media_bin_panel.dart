import 'dart:io';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../models/media_tree_node.dart';
import '../models/playbooks.dart';
import '../state/workbench_controller.dart';
import 'home_playbook_view.dart';

class MediaBinPanel extends StatelessWidget {
  const MediaBinPanel({
    super.key,
    required this.controller,
    required this.onPickMediaFile,
    required this.onPickFolderTree,
  });

  final WorkbenchController controller;
  final VoidCallback onPickMediaFile;
  final VoidCallback onPickFolderTree;

  @override
  Widget build(BuildContext context) {
    final zh = controller.isZh;
    final standalone = controller.standaloneClipIndices;
    final trees = controller.folderTrees;
    final hasAny = standalone.isNotEmpty || trees.isNotEmpty;

    return Material(
      color: const Color(0xFF11141A),
      child: DecoratedBox(
        decoration: const BoxDecoration(
          border: Border(right: BorderSide(color: Color(0xFF262C38))),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              height: 38,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              decoration: const BoxDecoration(
                color: Color(0xFF161A22),
                border: Border(bottom: BorderSide(color: Color(0xFF262C38))),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      zh ? '素材目录树 (${controller.clips.length})' : 'Media Bin (${controller.clips.length})',
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                    ),
                  ),
                  IconButton(
                    key: const Key('bin_btn_import_folder'),
                    tooltip: zh ? '递归导入文件夹目录树' : 'Import Folder Tree',
                    onPressed: onPickFolderTree,
                    icon: const Icon(Icons.create_new_folder_outlined, size: 17),
                    visualDensity: VisualDensity.compact,
                  ),
                  IconButton(
                    key: const Key('bin_btn_import_file'),
                    tooltip: zh ? '导入单个视频或图像' : 'Import Video or Image',
                    onPressed: onPickMediaFile,
                    icon: const Icon(Icons.note_add_outlined, size: 17),
                    visualDensity: VisualDensity.compact,
                  ),
                ],
              ),
            ),

            Expanded(
              child: !hasAny
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              zh
                                  ? '支持递归导入多级文件夹或拖入单个显微视频'
                                  : 'Import a folder tree or drop microscopy videos & images',
                              textAlign: TextAlign.center,
                              style: const TextStyle(fontSize: 12, color: Color(0xFF8B95A5)),
                            ),
                            const SizedBox(height: 10),
                            OutlinedButton.icon(
                              onPressed: onPickFolderTree,
                              icon: const Icon(Icons.account_tree_outlined, size: 15),
                              label: Text(
                                zh ? '导入目录树' : 'Import Folder',
                                style: const TextStyle(fontSize: 12),
                              ),
                            ),
                          ],
                        ),
                      ),
                    )
                  : ListView(
                      padding: const EdgeInsets.all(8),
                      children: [
                        for (final root in trees) ...[
                          ..._buildTreeRows(root, 0, zh),
                          const SizedBox(height: 6),
                        ],
                        if (standalone.isNotEmpty) ...[
                          if (trees.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.fromLTRB(4, 4, 4, 6),
                              child: Text(
                                zh ? '单文件导入' : 'Standalone Clips',
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  color: Color(0xFF8B95A5),
                                ),
                              ),
                            ),
                          for (final clipIdx in standalone)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 6),
                              child: _buildStandaloneCard(clipIdx, zh),
                            ),
                        ],
                      ],
                    ),
            ),

            Material(
              color: const Color(0xFF161A22),
              child: DecoratedBox(
                decoration: const BoxDecoration(
                  border: Border(top: BorderSide(color: Color(0xFF262C38))),
                ),
                child: ExpansionTile(
                  tilePadding: const EdgeInsets.symmetric(horizontal: 12),
                  childrenPadding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
                  dense: true,
                  title: Text(
                    zh ? '内置样片与伪影图鉴' : 'Demos & Artifact Guide',
                    style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                  ),
                  children: [
                    if (controller.sampleDataDir.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: OutlinedButton.icon(
                          key: const Key('btn_load_full_sample_tree'),
                          onPressed: () => controller.importFolderTree(controller.sampleDataDir),
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size.fromHeight(30),
                          ),
                          icon: const Icon(Icons.account_tree_outlined, size: 14),
                          label: Text(
                            zh ? '一键载入全部样片目录树' : 'Load All Demo Clips',
                            style: const TextStyle(fontSize: 12),
                          ),
                        ),
                      ),
                    ...kHomePlaybooks.map((pb) {
                      final samplePath = controller.resolvePlaybookSamplePath(pb);
                      if (samplePath.isEmpty) return const SizedBox.shrink();
                      return InkWell(
                        onTap: () => controller.loadMedia(samplePath),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 5),
                          child: Row(
                            children: [
                              const Icon(
                                Icons.play_circle_outline,
                                size: 15,
                                color: Color(0xFF38BDF8),
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  pb.title(zh),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 12),
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    }),
                    const SizedBox(height: 4),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: () => showArtifactGuideDialog(context, zh: zh),
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                          minimumSize: Size.zero,
                        ),
                        icon: const Icon(Icons.help_outline, size: 14),
                        label: Text(
                          zh ? '常见伪影排雷图鉴' : 'Artifact Reference Guide',
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildTreeRows(MediaTreeNode node, int depth, bool zh) {
    final indent = depth * 12.0;
    if (node.kind == MediaNodeKind.folder) {
      final expanded = controller.isFolderExpanded(node.path);
      final widgets = <Widget>[
        InkWell(
          key: Key('tree_folder_${node.name}'),
          borderRadius: BorderRadius.circular(4),
          onTap: () => controller.toggleFolderExpanded(node.path),
          child: Padding(
            padding: EdgeInsets.fromLTRB(4 + indent, 5, 4, 5),
            child: Row(
              children: [
                Icon(
                  expanded ? Icons.keyboard_arrow_down : Icons.keyboard_arrow_right,
                  size: 16,
                  color: const Color(0xFF94A3B8),
                ),
                const SizedBox(width: 2),
                Icon(
                  expanded ? Icons.folder_open : Icons.folder_outlined,
                  size: 15,
                  color: const Color(0xFF38BDF8),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    node.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                  ),
                ),
                Text(
                  '${node.totalSelectableCount}',
                  style: const TextStyle(fontSize: 12, color: Color(0xFF64748B)),
                ),
              ],
            ),
          ),
        ),
      ];
      if (expanded) {
        for (final ch in node.children) {
          widgets.addAll(_buildTreeRows(ch, depth + 1, zh));
        }
      }
      return widgets;
    }

    final activePath = controller.currentInputPath ?? '';
    final isActive = activePath.isNotEmpty && p.equals(activePath, node.path);
    final isRendering = controller.isClipRendering(node.path);
    final cachedClip = controller.clipEntryForPath(node.path);
    final tr = cachedClip?.triage;
    final isSeq = node.kind == MediaNodeKind.imageSequence;
    final icon = isSeq
        ? Icons.burst_mode_outlined
        : (node.isVideoFile ? Icons.videocam_outlined : Icons.image_outlined);
    final topCls = tr?.diagnostics.topClassesDisplay(zh) ?? const <String>[];

    return [
      Padding(
        padding: EdgeInsets.only(left: indent, bottom: 3),
        child: InkWell(
          key: Key('tree_media_${node.name}'),
          borderRadius: BorderRadius.circular(5),
          onTap: () => controller.loadMedia(node.path),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 6),
            decoration: BoxDecoration(
              color: isActive ? const Color(0xFF17283A) : const Color(0xFF151922),
              borderRadius: BorderRadius.circular(5),
              border: Border.all(
                color: isActive ? const Color(0xFF38BDF8) : const Color(0xFF222834),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      icon,
                      size: 15,
                      color: isActive ? const Color(0xFF38BDF8) : const Color(0xFF8B95A5),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        isSeq
                            ? (zh
                                ? '${node.name} (${node.sequenceFrameCount}帧序列)'
                                : '${node.name} (${node.sequenceFrameCount}f seq)')
                            : node.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: isActive ? FontWeight.w700 : FontWeight.w500,
                          color: isActive ? const Color(0xFFE0F2FE) : const Color(0xFFCBD5E1),
                        ),
                      ),
                    ),
                    if (isRendering) ...[
                      const SizedBox(width: 4),
                      const SizedBox(
                        width: 11,
                        height: 11,
                        child: CircularProgressIndicator(strokeWidth: 1.8),
                      ),
                    ],
                  ],
                ),
                if (isRendering || tr != null || (isActive && controller.triageRunning)) ...[
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 4,
                    runSpacing: 3,
                    children: [
                      if (isRendering)
                        _MiniBadge(
                          controller.renderCancelling
                              ? (zh ? '取消中...' : 'Cancelling...')
                              : (controller.renderProgress > 0
                                  ? (zh
                                      ? '出片中 ${(controller.renderProgress * 100).round()}%'
                                      : 'Rendering ${(controller.renderProgress * 100).round()}%')
                                  : (zh ? '出片中...' : 'Rendering...')),
                          key: Key('tree_rendering_badge_${node.name}'),
                          accent: true,
                        ),
                      if (isActive && controller.triageRunning)
                        _MiniBadge(zh ? '后台诊断中...' : 'Analyzing...'),
                      if (tr != null && tr.diagnostics.eyepieceDetected)
                        _MiniBadge(zh ? '目镜黑圈' : 'Eyepiece'),
                      if (tr != null && tr.diagnostics.zSweepGain >= 1.30)
                        _MiniBadge(
                          zh
                              ? '扫焦 ${tr.diagnostics.zSweepGain.toStringAsFixed(2)}×'
                              : 'Z-Sweep ${tr.diagnostics.zSweepGain.toStringAsFixed(2)}x',
                        ),
                      if (topCls.isNotEmpty) _MiniBadge(topCls.first, accent: true),
                      if (cachedClip?.pipelineOutput?.ok == true)
                        _MiniBadge(
                          cachedClip!.pipelineOutput!.isVideoOutput
                              ? (zh ? '双路视频就绪' : 'Video Ready')
                              : (zh ? '静帧已生成' : 'Still Ready'),
                          accent: true,
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    ];
  }

  Widget _buildStandaloneCard(int index, bool zh) {
    final item = controller.clips[index];
    final active = index == controller.activeClipIndex;
    final isRendering = controller.isClipRendering(item.inputPath);
    final tr = item.triage;
    final thumb = (tr?.previewAnnotatedPath.isNotEmpty ?? false)
        ? tr!.previewAnnotatedPath
        : (tr?.previewRawPath ?? '');
    final topCls = tr?.diagnostics.topClassesDisplay(zh) ?? const <String>[];

    return InkWell(
      key: Key('clip_item_$index'),
      borderRadius: BorderRadius.circular(5),
      onTap: () => controller.selectClip(index),
      child: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: active ? const Color(0xFF1A2634) : const Color(0xFF161A22),
          borderRadius: BorderRadius.circular(5),
          border: Border.all(
            color: active ? const Color(0xFF38BDF8) : const Color(0xFF262C38),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 48,
                  height: 34,
                  decoration: BoxDecoration(
                    color: const Color(0xFF090B0E),
                    borderRadius: BorderRadius.circular(3),
                    border: Border.all(color: const Color(0xFF2B3240)),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: (thumb.isNotEmpty && File(thumb).existsSync())
                      ? Image.file(File(thumb), fit: BoxFit.cover)
                      : const Icon(Icons.movie_outlined, size: 16, color: Color(0xFF64748B)),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.fileName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        tr == null
                            ? (active && controller.triageRunning
                                ? (zh ? '正在后台分析...' : 'Analyzing...')
                                : (zh ? '已就绪' : 'Ready'))
                            : '${tr.width}x${tr.height}${tr.mediaType == "video" ? " · ${tr.durationSec.toStringAsFixed(1)}s" : ""}',
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12, color: Color(0xFF8B95A5)),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (isRendering || tr != null) ...[
              const SizedBox(height: 6),
              Wrap(
                spacing: 4,
                runSpacing: 4,
                children: [
                  if (isRendering)
                    _MiniBadge(
                      controller.renderCancelling
                          ? (zh ? '取消中...' : 'Cancelling...')
                          : (controller.renderProgress > 0
                              ? (zh
                                  ? '出片中 ${(controller.renderProgress * 100).round()}%'
                                  : 'Rendering ${(controller.renderProgress * 100).round()}%')
                              : (zh ? '出片中...' : 'Rendering...')),
                      key: Key('clip_rendering_badge_$index'),
                      accent: true,
                    ),
                  if (tr != null && tr.diagnostics.eyepieceDetected)
                    _MiniBadge(zh ? '目镜黑圈' : 'Eyepiece'),
                  if (tr != null && tr.diagnostics.zSweepGain >= 1.30)
                    _MiniBadge(
                      zh
                          ? '扫焦 ${tr.diagnostics.zSweepGain.toStringAsFixed(2)}×'
                          : 'Z-Sweep ${tr.diagnostics.zSweepGain.toStringAsFixed(2)}x',
                    ),
                  if (topCls.isNotEmpty) _MiniBadge(topCls.first, accent: true),
                  if (item.pipelineOutput?.ok == true)
                    _MiniBadge(
                      item.pipelineOutput!.isVideoOutput
                          ? (zh ? '双路视频就绪' : 'Video Ready')
                          : (zh ? '静帧已生成' : 'Still Ready'),
                      accent: true,
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _MiniBadge extends StatelessWidget {
  const _MiniBadge(this.text, {super.key, this.accent = false});
  final String text;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
      decoration: BoxDecoration(
        color: accent ? const Color(0xFF122C3D) : const Color(0xFF202632),
        borderRadius: BorderRadius.circular(3),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 12,
          color: accent ? const Color(0xFF7DD3FC) : const Color(0xFFB0B8C5),
        ),
      ),
    );
  }
}
