import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crop_image/crop_image.dart';
import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/ui_tokens.dart';

// Crops PNG bytes using crop_image's CropController.getCroppedBitmap without re-implementing image math.
Future<Uint8List?> cropPngBytesNorm(Uint8List pngBytes, Rect? cropNorm) async {
  if (cropNorm == null) return pngBytes;
  final codec = await ui.instantiateImageCodec(pngBytes);
  final frame = await codec.getNextFrame();
  final src = frame.image;
  try {
    final cropped = await CropController.getCroppedBitmap(
      crop: cropNorm,
      rotation: CropRotation.up,
      image: src,
    );
    try {
      final bd = await cropped.toByteData(format: ui.ImageByteFormat.png);
      return bd?.buffer.asUint8List();
    } finally {
      cropped.dispose();
    }
  } finally {
    src.dispose();
  }
}

class FovCropDialogResult {
  const FovCropDialogResult({
    required this.cropNorm,
    this.savedFramePath,
  });

  final Rect? cropNorm;
  final String? savedFramePath;
}

class FovCropDialog extends StatefulWidget {
  const FovCropDialog({
    super.key,
    required this.framePngBytes,
    required this.zh,
    this.initialCrop,
    this.sourceWidth = 0,
    this.sourceHeight = 0,
    this.umPerPixel = 0.0,
  });

  final Uint8List framePngBytes;
  final bool zh;
  final Rect? initialCrop;
  final int sourceWidth;
  final int sourceHeight;
  final double umPerPixel;

  @override
  State<FovCropDialog> createState() => _FovCropDialogState();
}

class _FovCropDialogState extends State<FovCropDialog> {
  late final CropController _cropCtrl;
  double? _aspect;
  String _notice = '';
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _cropCtrl = CropController(
      defaultCrop: widget.initialCrop ?? const Rect.fromLTWH(0.1, 0.1, 0.8, 0.8),
    );
    _cropCtrl.addListener(_onCropChanged);
  }

  void _onCropChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _cropCtrl.removeListener(_onCropChanged);
    _cropCtrl.dispose();
    super.dispose();
  }

  Future<void> _saveCroppedFrame() async {
    if (_saving) return;
    final zh = widget.zh;
    final loc = await getSaveLocation(
      suggestedName: 'openscopy_fov_${DateTime.now().millisecondsSinceEpoch}.png',
      acceptedTypeGroups: [
        XTypeGroup(
          label: zh ? 'PNG 局部截帧' : 'PNG Cropped Frame',
          extensions: const ['png'],
        ),
      ],
    );
    if (loc == null || loc.path.isEmpty) return;

    setState(() {
      _saving = true;
      _notice = '';
    });
    try {
      final ui.Image bmp = await _cropCtrl.croppedBitmap();
      try {
        final bd = await bmp.toByteData(format: ui.ImageByteFormat.png);
        if (bd == null) return;
        final file = File(loc.path);
        file.parent.createSync(recursive: true);
        await file.writeAsBytes(bd.buffer.asUint8List(), flush: true);
        if (mounted) {
          setState(() {
            _notice = zh ? '已保存局部截帧：${loc.path}' : 'Saved cropped frame: ${loc.path}';
          });
        }
      } finally {
        bmp.dispose();
      }
    } catch (e) {
      if (mounted) {
        setState(() => _notice = zh ? '保存失败：$e' : 'Save failed: $e');
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  String _dimensionsLabel() {
    final c = _cropCtrl.crop;
    final img = _cropCtrl.getImage();
    final w = widget.sourceWidth > 0 ? widget.sourceWidth : (img?.width ?? 0);
    final h = widget.sourceHeight > 0 ? widget.sourceHeight : (img?.height ?? 0);
    if (w <= 0 || h <= 0) return '';
    final cw = (c.width * w).round();
    final ch = (c.height * h).round();
    if (widget.umPerPixel > 0) {
      final uw = (cw * widget.umPerPixel).toStringAsFixed(1);
      final uh = (ch * widget.umPerPixel).toStringAsFixed(1);
      return '$cw×$ch px · $uw×$uh µm';
    }
    return '$cw×$ch px';
  }

  @override
  Widget build(BuildContext context) {
    final zh = widget.zh;
    final dimText = _dimensionsLabel();

    return Dialog(
      backgroundColor: UiTokens.bgPanel,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 880, maxHeight: 680),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Icon(Icons.crop, size: 18, color: UiTokens.accent),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      zh ? '视场 (FOV) 裁切与局部截帧' : 'FOV Crop & Region Snapshot',
                      style: const TextStyle(
                        fontSize: UiTokens.fsMd,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  if (dimText.isNotEmpty)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: UiTokens.bgElevated,
                        borderRadius: BorderRadius.circular(UiTokens.rSm),
                      ),
                      child: Text(
                        dimText,
                        style: UiTokens.monoStyle(
                          fontSize: UiTokens.fsXs,
                          color: UiTokens.accentBright,
                        ),
                      ),
                    ),
                  const SizedBox(width: 8),
                  IconButton(
                    tooltip: zh ? '关闭' : 'Close',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close, size: 18),
                    visualDensity: VisualDensity.compact,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    zh ? '比例：' : 'Aspect:',
                    style: const TextStyle(fontSize: UiTokens.fsXs, color: UiTokens.textMuted),
                  ),
                  for (final item in <(String, double?)>[
                    (zh ? '自由' : 'Free', null),
                    ('1:1', 1.0),
                    ('4:3', 4.0 / 3.0),
                    ('16:9', 16.0 / 9.0),
                  ])
                    ChoiceChip(
                      label: Text(item.$1, style: const TextStyle(fontSize: UiTokens.fsXs)),
                      selected: _aspect == item.$2,
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) {
                        setState(() => _aspect = item.$2);
                        _cropCtrl.aspectRatio = item.$2;
                      },
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Expanded(
                child: Container(
                  decoration: BoxDecoration(
                    color: UiTokens.bgCanvas,
                    borderRadius: BorderRadius.circular(UiTokens.rMd),
                    border: Border.all(color: UiTokens.borderSubtle),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: CropImage(
                    key: const Key('fov_crop_image_widget'),
                    controller: _cropCtrl,
                    image: Image.memory(widget.framePngBytes),
                    gridColor: UiTokens.accentBright,
                    gridCornerColor: UiTokens.accent,
                    scrimColor: Colors.black54,
                    alwaysShowThirdLines: true,
                    minimumImageSize: 24,
                    paddingSize: 12,
                  ),
                ),
              ),
              if (_notice.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  _notice,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: UiTokens.fsXs, color: UiTokens.success),
                ),
              ],
              const SizedBox(height: 10),
              Row(
                children: [
                  TextButton.icon(
                    key: const Key('btn_fov_dialog_clear'),
                    onPressed: () => Navigator.of(context).pop(
                      const FovCropDialogResult(cropNorm: null),
                    ),
                    icon: const Icon(Icons.restart_alt, size: 16),
                    label: Text(
                      zh ? '清除 FOV（恢复全视野）' : 'Clear FOV (Full Frame)',
                      style: const TextStyle(fontSize: UiTokens.fsXs),
                    ),
                  ),
                  const Spacer(),
                  OutlinedButton.icon(
                    key: const Key('btn_fov_dialog_save_png'),
                    onPressed: _saving ? null : _saveCroppedFrame,
                    icon: const Icon(Icons.photo_camera_outlined, size: 16),
                    label: Text(
                      zh ? '保存裁切帧 PNG...' : 'Save Cropped PNG...',
                      style: const TextStyle(fontSize: UiTokens.fsXs),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    key: const Key('btn_fov_dialog_apply'),
                    onPressed: () => Navigator.of(context).pop(
                      FovCropDialogResult(cropNorm: _cropCtrl.crop),
                    ),
                    icon: const Icon(Icons.check, size: 16),
                    label: Text(
                      zh ? '应用 FOV 到视频导出/管线' : 'Apply FOV to Clip / Pipeline',
                      style: const TextStyle(fontSize: UiTokens.fsXs),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
