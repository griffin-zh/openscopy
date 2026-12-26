import 'dart:io';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';

import 'ffi/openscopy_engine.dart';
import 'l10n/app_strings.dart';
import 'state/workbench_controller.dart';
import 'theme/ui_tokens.dart';
import 'widgets/advisor_panel.dart';
import 'widgets/calibration_dialog.dart';
import 'widgets/comparison_viewer.dart';
import 'widgets/home_playbook_view.dart';
import 'widgets/media_bin_panel.dart';
import 'widgets/pro_pipeline_panel.dart';
import 'widgets/static_result_modal.dart';

export 'state/workbench_controller.dart' show resolveWritableWorkRoot;

void main(List<String> args) {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  final workRoot = resolveWritableWorkRoot();
  final engine = NativeOpenScopyEngine();
  final controller = WorkbenchController(
    engine: engine,
    workRootDir: workRoot,
    locale: resolveInitialAppLocale(workRoot),
  );
  for (var i = 0; i < args.length; i++) {
    if (args[i] == '--load' && i + 1 < args.length) {
      final target = args[i + 1];
      if (File(target).existsSync() || Directory(target).existsSync()) {
        controller.loadMedia(target);
      }
      break;
    }
  }
  runApp(OpenScopyStudioApp(controller: controller));
}

class OpenScopyStudioApp extends StatelessWidget {
  const OpenScopyStudioApp({
    super.key,
    required this.controller,
    this.enableEmbeddedVideoPlayer = true,
  });

  final WorkbenchController controller;
  final bool enableEmbeddedVideoPlayer;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'OpenScopy Studio',
      debugShowCheckedModeBanner: false,
      theme: UiTokens.buildDarkTheme(),
      home: WorkbenchScreen(
        controller: controller,
        enableEmbeddedVideoPlayer: enableEmbeddedVideoPlayer,
      ),
    );
  }
}

class WorkbenchScreen extends StatefulWidget {
  const WorkbenchScreen({
    super.key,
    required this.controller,
    this.enableEmbeddedVideoPlayer = true,
  });

  final WorkbenchController controller;
  final bool enableEmbeddedVideoPlayer;

  @override
  State<WorkbenchScreen> createState() => _WorkbenchScreenState();
}

class _WorkbenchScreenState extends State<WorkbenchScreen> {
  bool _dragging = false;

  Future<void> _pickMediaFile() async {
    final zh = widget.controller.isZh;
    final typeGroup = XTypeGroup(
      label: zh ? '显微视频或图像' : 'Microscopy Video or Image',
      extensions: const ['mp4', 'mov', 'avi', 'mkv', 'png', 'jpg', 'jpeg', 'tif', 'tiff'],
    );
    final file = await openFile(acceptedTypeGroups: [typeGroup]);
    if (file != null && file.path.isNotEmpty) {
      await widget.controller.loadMedia(file.path);
    }
  }

  Future<void> _pickFolderTree() async {
    final zh = widget.controller.isZh;
    final dir = await getDirectoryPath(
      confirmButtonText: zh ? '递归导入此文件夹（目录树或连拍序列）' : 'Import Folder Tree or Sequence',
    );
    if (dir != null && dir.isNotEmpty) {
      await widget.controller.importFolderTree(dir);
    }
  }

  Future<void> _pickModelDir() async {
    final zh = widget.controller.isZh;
    final dir = await getDirectoryPath(
      confirmButtonText: zh ? '选择 V5 模型包目录' : 'Select ONNX Model Package Folder',
    );
    if (dir != null && dir.isNotEmpty) {
      widget.controller.setModelDir(dir);
    }
  }

  void _openCalibration({double? measuredPx}) {
    showDialog<void>(
      context: context,
      builder: (_) => CalibrationDialog(
        controller: widget.controller,
        initialMeasuredPx: measuredPx,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final zh = c.isZh;
        final hasMedia = c.hasActiveSelection;
        final showSidebar =
            c.showMediaBin && (c.clips.isNotEmpty || c.folderTrees.isNotEmpty || hasMedia);
        final winWidth = MediaQuery.sizeOf(context).width;
        final compactDesktop = winWidth < 1360;
        final leftBinWidth = compactDesktop ? 200.0 : 228.0;
        final rightPanelWidth = compactDesktop
            ? (c.isProMode ? 316.0 : 304.0)
            : (c.isProMode ? 344.0 : 332.0);

        return DropTarget(
          onDragEntered: (_) => setState(() => _dragging = true),
          onDragExited: (_) => setState(() => _dragging = false),
          onDragDone: (details) {
            setState(() => _dragging = false);
            for (final f in details.files) {
              c.loadMedia(f.path);
            }
          },
          child: Scaffold(
            appBar: PreferredSize(
              preferredSize: const Size.fromHeight(40),
              child: Container(
                height: 40,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration: const BoxDecoration(
                  color: UiTokens.bgPanel,
                  border: Border(bottom: BorderSide(color: UiTokens.borderSubtle)),
                ),
                child: LayoutBuilder(
                  builder: (context, barConstraints) {
                    final scale = MediaQuery.textScalerOf(context).scale(1.0);
                    final tightBar = barConstraints.maxWidth < 1180 || scale > 1.05;
                    return SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: ConstrainedBox(
                        constraints: BoxConstraints(minWidth: barConstraints.maxWidth),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  key: const Key('btn_toggle_bin'),
                                  tooltip: zh
                                      ? (c.showMediaBin ? '收起素材列表' : '展开素材列表')
                                      : (c.showMediaBin ? 'Hide Media Bin' : 'Show Media Bin'),
                                  onPressed: c.toggleMediaBin,
                                  icon: Icon(
                                    c.showMediaBin
                                        ? Icons.view_sidebar
                                        : Icons.view_sidebar_outlined,
                                    size: 18,
                                  ),
                                  visualDensity: VisualDensity.compact,
                                ),
                                const SizedBox(width: 4),
                                Container(
                                  width: 8,
                                  height: 8,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: c.engine.isAvailable
                                        ? UiTokens.success
                                        : UiTokens.dangerStrong,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                const Text(
                                  'OpenScopy Studio',
                                  style: TextStyle(
                                    fontSize: UiTokens.fsMd,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(width: 12),
                                SegmentedButton<WorkspaceTab>(
                                  key: const Key('top_workspace_switcher'),
                                  showSelectedIcon: false,
                                  segments: [
                                    ButtonSegment(
                                      value: WorkspaceTab.guided,
                                      icon: const Icon(Icons.auto_fix_high, size: 15),
                                      label: Text(
                                        zh ? '智能引导' : 'Guided',
                                        style: const TextStyle(fontSize: UiTokens.fsXs),
                                      ),
                                    ),
                                    ButtonSegment(
                                      value: WorkspaceTab.proPipeline,
                                      icon: const Icon(Icons.tune, size: 15),
                                      label: Text(
                                        zh ? '专业管线 (Micro-ISP)' : 'Pro (Micro-ISP)',
                                        style: const TextStyle(fontSize: UiTokens.fsXs),
                                      ),
                                    ),
                                  ],
                                  selected: {c.workspaceTab},
                                  onSelectionChanged: (s) => c.setWorkspaceTab(s.first),
                                ),
                                const SizedBox(width: 8),
                                OutlinedButton.icon(
                                  onPressed: _pickMediaFile,
                                  icon: const Icon(Icons.add, size: 15),
                                  label: Text(
                                    zh ? '导入素材' : (tightBar ? 'File' : 'Open File'),
                                    style: const TextStyle(fontSize: UiTokens.fsXs),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                OutlinedButton.icon(
                                  key: const Key('btn_pick_folder_tree'),
                                  onPressed: _pickFolderTree,
                                  icon: const Icon(Icons.account_tree_outlined, size: 15),
                                  label: Text(
                                    zh ? '导入目录树' : (tightBar ? 'Folder' : 'Open Folder'),
                                    style: const TextStyle(fontSize: UiTokens.fsXs),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(width: 12),
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                OutlinedButton.icon(
                                  key: const Key('btn_calibration'),
                                  onPressed: () => _openCalibration(),
                                  icon: Icon(
                                    Icons.straighten,
                                    size: 15,
                                    color: c.activeProfile.isCalibrated
                                        ? UiTokens.accent
                                        : UiTokens.warning,
                                  ),
                                  label: Text(
                                    c.activeProfile.isCalibrated
                                        ? (zh
                                            ? '已标定: ${c.activeProfile.displayName(true)}'
                                            : 'Calibrated: ${c.activeProfile.displayName(false)}')
                                        : (tightBar
                                            ? (zh ? '未标定 (µm)' : 'Calibrate')
                                            : (zh ? '未标定（点此标定）' : 'Calibrate (µm)')),
                                    style: const TextStyle(fontSize: UiTokens.fsXs),
                                  ),
                                ),
                                const SizedBox(width: 4),
                                IconButton(
                                  tooltip: zh
                                      ? '配置本地 V5 ONNX 模型包目录'
                                      : 'Configure optional local ONNX model package folder',
                                  onPressed: _pickModelDir,
                                  icon: Icon(
                                    Icons.memory,
                                    size: 18,
                                    color: c.modelDir.isNotEmpty
                                        ? UiTokens.accent
                                        : UiTokens.textMuted,
                                  ),
                                  visualDensity: VisualDensity.compact,
                                ),
                                const SizedBox(width: 4),
                                OutlinedButton(
                                  key: const Key('btn_toggle_locale'),
                                  onPressed: c.toggleLocale,
                                  child: Text(
                                    zh ? 'EN' : '中文',
                                    style: const TextStyle(
                                      fontSize: UiTokens.fsXs,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
            body: Stack(
              children: [
                Column(
                  children: [
                    if (c.errorMessage.isNotEmpty)
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                        color: UiTokens.bgDangerSubtle,
                        child: Text(
                          c.errorMessage,
                          style: const TextStyle(
                            color: UiTokens.danger,
                            fontSize: UiTokens.fsSm,
                          ),
                        ),
                      ),
                    if (hasMedia && c.isProMode) ProPipelineNodeStrip(controller: c),
                    Expanded(
                      child: Row(
                        children: [
                          if (showSidebar)
                            SizedBox(
                              width: leftBinWidth,
                              child: MediaBinPanel(
                                controller: c,
                                onPickMediaFile: _pickMediaFile,
                                onPickFolderTree: _pickFolderTree,
                              ),
                            ),
                          Expanded(
                            child: !hasMedia
                                ? HomePlaybookView(
                                    controller: c,
                                    onPickMediaFile: _pickMediaFile,
                                    onPickSequenceDir: _pickFolderTree,
                                  )
                                : ComparisonViewer(
                                    controller: c,
                                    enableEmbeddedVideoPlayer: widget.enableEmbeddedVideoPlayer,
                                    onCalibrateFromRuler: (px) =>
                                        _openCalibration(measuredPx: px),
                                  ),
                          ),
                          if (hasMedia)
                            SizedBox(
                              width: rightPanelWidth,
                              child: Material(
                                color: UiTokens.bgPanel,
                                child: DecoratedBox(
                                  decoration: const BoxDecoration(
                                    border: Border(
                                      left: BorderSide(color: UiTokens.borderSubtle),
                                    ),
                                  ),
                                  child: c.isProMode
                                      ? ProCameraRawPanel(
                                          controller: c,
                                          onOpenCalibration: () => _openCalibration(),
                                        )
                                      : AdvisorPanel(
                                          controller: c,
                                          onOpenCalibration: () => _openCalibration(),
                                        ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
                if (c.showStaticResultModal && c.hasStaticResultOutput)
                  Positioned.fill(
                    child: StaticResultModal(
                      controller: c,
                      onCalibrateFromRuler: (px) => _openCalibration(measuredPx: px),
                    ),
                  ),
                if (_dragging)
                  Container(
                    color: UiTokens.bgScrim,
                    child: Center(
                      child: Text(
                        zh
                            ? '松开鼠标即可导入工作台并自动编排处理管线'
                            : 'Drop media here to import and auto-plan processing pipeline',
                        style: const TextStyle(
                          fontSize: UiTokens.fsXl,
                          fontWeight: FontWeight.w700,
                          color: UiTokens.accentBright,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}
