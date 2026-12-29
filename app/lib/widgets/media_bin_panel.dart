import 'dart:io';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../models/media_tree_node.dart';
import '../models/playbooks.dart';
import '../state/workbench_controller.dart';
import '../theme/ui_tokens.dart';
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
      color: UiTokens.bgPanel,
      child: DecoratedBox(
        decoration: const BoxDecoration(
          border: Border(right: BorderSide(color: UiTokens.borderSubtle)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              height: 36,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              decoration: const BoxDecoration(
                color: UiTokens.bgPanel,
                border: Border(bottom: BorderSide(color: UiTokens.borderSubtle)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      zh
                          ? '素材目录树 (${controller.clips.length})'
                          : 'Media Bin (${controller.clips.length})',
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: UiTokens.fsSm,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  IconButton(
                    key: const Key('bin_btn_import_folder'),
                    tooltip: zh ? '递归导入文件夹目录树' : 'Import Folder Tree',
                    onPressed: onPickFolderTree,
                    icon: const Icon(Icons.create_new_folder_outlined, size: 16),
                    visualDensity: VisualDensity.compact,
                  ),
                  IconButton(
                    key: const Key('bin_btn_import_file'),
                    tooltip: zh ? '导入单个视频或图像' : 'Import Video or Image',
                    onPressed: onPickMediaFile,
                    icon: const Icon(Icons.note_add_outlined, size: 16),
                    visualDensity: VisualDensity.compact,
                  ),
                ],
              ),
            ),
            Expanded(
              child: !hasAny
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              zh
                                  ? '支持递归导入多级文件夹或拖入单个显微视频'
                                  : 'Import a folder tree or drop microscopy videos & images',
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                fontSize: UiTokens.fsXs,
                                color: UiTokens.textMuted,
                              ),
                            ),
                            const SizedBox(height: 12),
                            OutlinedButton.icon(
                              onPressed: onPickFolderTree,
                              icon: const Icon(Icons.account_tree_outlined, size: 15),
                              label: Text(
                                zh ? '导入目录树' : 'Import Folder',
                                style: const TextStyle(fontSize: UiTokens.fsXs),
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
                          const SizedBox(height: 4),
                        ],
                        if (standalone.isNotEmpty) ...[
                          if (trees.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.fromLTRB(4, 4, 4, 4),
                              child: Text(
                                zh ? '单文件导入' : 'Standalone Clips',
                                style: const TextStyle(
                                  fontSize: UiTokens.fsXs,
                                  fontWeight: FontWeight.w700,
                                  color: UiTokens.textMuted,
                                ),
                              ),
                            ),
                          for (final clipIdx in standalone)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 4),
                              child: _buildStandaloneCard(clipIdx, zh),
                            ),
                        ],
                      ],
                    ),
            ),
            Material(
              color: UiTokens.bgPanel,
              child: DecoratedBox(
                decoration: const BoxDecoration(
                  border: Border(top: BorderSide(color: UiTokens.borderSubtle)),
                ),
                child: ExpansionTile(
                  tilePadding: const EdgeInsets.symmetric(horizontal: 12),
                  childrenPadding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                  dense: true,
                  title: Text(
                    zh ? '内置样片与伪影图鉴' : 'Demos & Artifact Guide',
                    style: const TextStyle(
                      fontSize: UiTokens.fsXs,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  children: [
                    if (controller.sampleDataDir.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: OutlinedButton.icon(
                          key: const Key('btn_load_full_sample_tree'),
                          onPressed: () =>
                              controller.importFolderTree(controller.sampleDataDir),
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size.fromHeight(30),
                          ),
                          icon: const Icon(Icons.account_tree_outlined, size: 14),
                          label: Text(
                            zh ? '一键载入全部样片目录树' : 'Load All Demo Clips',
                            style: const TextStyle(fontSize: UiTokens.fsXs),
                          ),
                        ),
                      ),
                    ...kHomePlaybooks.map((pb) {
                      final samplePath = controller.resolvePlaybookSamplePath(pb);
                      if (samplePath.isEmpty) return const SizedBox.shrink();
                      return InkWell(
                        onTap: () => controller.loadMedia(samplePath),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 28),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Row(
                              children: [
                                const Icon(
                                  Icons.play_circle_outline,
                                  size: 15,
                                  color: UiTokens.accent,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    pb.title(zh),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: UiTokens.fsXs),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    }),
                    const SizedBox(height: 4),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: () => showArtifactGuideDialog(context, zh: zh),
                        icon: const Icon(Icons.help_outline, size: 14),
                        label: Text(
                          zh ? '常见伪影排雷图鉴' : 'Artifact Reference Guide',
                          style: const TextStyle(fontSize: UiTokens.fsXs),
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
          borderRadius: BorderRadius.circular(UiTokens.rSm),
          onTap: () => controller.toggleFolderExpanded(node.path),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 28),
            child: Padding(
              padding: EdgeInsets.fromLTRB(4 + indent, 6, 4, 6),
              child: Row(
                children: [
                  Icon(
                    expanded ? Icons.keyboard_arrow_down : Icons.keyboard_arrow_right,
                    size: 16,
                    color: UiTokens.textMuted,
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    expanded ? Icons.folder_open : Icons.folder_outlined,
                    size: 15,
                    color: UiTokens.accent,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Tooltip(
                      message: node.name,
                      child: Text(
                        node.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: UiTokens.fsXs,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                  Text(
                    '${node.totalSelectableCount}',
                    style: const TextStyle(
                      fontSize: UiTokens.fsXs,
                      color: UiTokens.textMuted,
                    ),
                  ),
                  if (depth == 0) ...[
                    const SizedBox(width: 2),
                    Semantics(
                      button: true,
                      label: zh ? '从工作台移除文件夹' : 'Remove folder from workspace',
                      child: Tooltip(
                        message: zh
                            ? '从工作台移除文件夹（不删除本地文件）'
                            : 'Remove folder from workspace (keeps disk files)',
                        child: InkWell(
                          key: Key('btn_remove_folder_${node.name}'),
                          borderRadius: BorderRadius.circular(UiTokens.rSm),
                          onTap: () => controller.removeFolderTree(node.path),
                          child: const SizedBox(
                            width: 28,
                            height: 28,
                            child: Icon(
                              Icons.close_rounded,
                              size: 14,
                              color: UiTokens.textMuted,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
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
    final displayTitle = isSeq
        ? (zh
            ? '${node.name} (${node.sequenceFrameCount}帧)'
            : '${node.name} (${node.sequenceFrameCount}f)')
        : node.name;

    return [
      Padding(
        padding: EdgeInsets.only(left: indent, bottom: 4),
        child: InkWell(
          key: Key('tree_media_${node.name}'),
          borderRadius: BorderRadius.circular(UiTokens.rMd),
          onTap: () => controller.loadMedia(node.path),
          child: Container(
            constraints: const BoxConstraints(minHeight: 32),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            decoration: BoxDecoration(
              color: isActive ? UiTokens.bgAccentSubtle : UiTokens.bgElevated,
              borderRadius: BorderRadius.circular(UiTokens.rMd),
              border: isActive ? Border.all(color: UiTokens.borderActive) : null,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      icon,
                      size: 15,
                      color: isActive ? UiTokens.accent : UiTokens.textMuted,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Tooltip(
                        message: displayTitle,
                        child: Text(
                          displayTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: UiTokens.fsXs,
                            fontWeight: isActive ? FontWeight.w700 : FontWeight.w500,
                            color: isActive ? UiTokens.textPrimary : UiTokens.textSecondary,
                          ),
                        ),
                      ),
                    ),
                    if (isRendering) ...[
                      const SizedBox(width: 4),
                      const SizedBox(
                        width: 12,
                        height: 12,
                        child: CircularProgressIndicator(strokeWidth: 1.8),
                      ),
                    ],
                  ],
                ),
                if (isRendering || tr != null || (isActive && controller.triageRunning)) ...[
                  const SizedBox(height: 4),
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
      borderRadius: BorderRadius.circular(UiTokens.rMd),
      onTap: () => controller.selectClip(index),
      child: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: active ? UiTokens.bgAccentSubtle : UiTokens.bgElevated,
          borderRadius: BorderRadius.circular(UiTokens.rMd),
          border: active ? Border.all(color: UiTokens.borderActive) : null,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 48,
                  height: 32,
                  decoration: BoxDecoration(
                    color: UiTokens.bgCanvas,
                    borderRadius: BorderRadius.circular(UiTokens.rSm),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: (thumb.isNotEmpty && File(thumb).existsSync())
                      ? Image.file(File(thumb), fit: BoxFit.cover)
                      : const Icon(Icons.movie_outlined, size: 16, color: UiTokens.textMuted),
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
                        style: const TextStyle(
                          fontSize: UiTokens.fsXs,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        tr == null
                            ? (active && controller.triageRunning
                                ? (zh ? '正在后台分析...' : 'Analyzing...')
                                : (zh ? '已就绪' : 'Ready'))
                            : '${tr.width}x${tr.height}${tr.mediaType == "video" ? " · ${tr.durationSec.toStringAsFixed(1)}s" : ""}',
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: UiTokens.fsXs,
                          color: UiTokens.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
                Semantics(
                  button: true,
                  label: zh ? '从工作台移除素材' : 'Remove clip from workspace',
                  child: Tooltip(
                    message: zh
                        ? '从工作台移除素材（不删除本地文件）'
                        : 'Remove clip from workspace (keeps disk file)',
                    child: InkWell(
                      key: Key('btn_remove_clip_$index'),
                      borderRadius: BorderRadius.circular(UiTokens.rSm),
                      onTap: () => controller.removeClip(item.inputPath),
                      child: const SizedBox(
                        width: 28,
                        height: 28,
                        child: Icon(
                          Icons.close_rounded,
                          size: 14,
                          color: UiTokens.textMuted,
                        ),
                      ),
                    ),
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
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: accent ? UiTokens.bgAccentSubtle : UiTokens.bgPanel,
        borderRadius: BorderRadius.circular(UiTokens.rSm),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: UiTokens.fsXs,
          color: accent ? UiTokens.accentBright : UiTokens.textSecondary,
        ),
      ),
    );
  }
}
