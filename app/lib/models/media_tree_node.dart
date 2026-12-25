import 'dart:io';
import 'package:path/path.dart' as p;

enum MediaNodeKind { folder, mediaFile, imageSequence }

// Recursive media directory tree node with smart leaf image-sequence folder aggregation.
class MediaTreeNode {
  const MediaTreeNode({
    required this.path,
    required this.name,
    required this.kind,
    this.isVideoFile = false,
    this.sequenceFrameCount = 0,
    this.children = const [],
  });

  final String path;
  final String name;
  final MediaNodeKind kind;
  final bool isVideoFile;
  final int sequenceFrameCount;
  final List<MediaTreeNode> children;

  bool get isSelectableMedia =>
      kind == MediaNodeKind.mediaFile || kind == MediaNodeKind.imageSequence;

  int get totalSelectableCount {
    if (isSelectableMedia) return 1;
    var sum = 0;
    for (final ch in children) {
      sum += ch.totalSelectableCount;
    }
    return sum;
  }

  List<MediaTreeNode> flattenSelectableNodes() {
    final out = <MediaTreeNode>[];
    void walk(MediaTreeNode n) {
      if (n.isSelectableMedia) {
        out.add(n);
      } else {
        for (final c in n.children) {
          walk(c);
        }
      }
    }

    walk(this);
    return out;
  }

  static const Set<String> _videoExts = {'.mp4', '.mov', '.avi', '.mkv', '.webm'};
  static const Set<String> _imageExts = {
    '.png',
    '.jpg',
    '.jpeg',
    '.tif',
    '.tiff',
    '.bmp',
    '.webp',
  };

  static bool isVideoPath(String filePath) =>
      _videoExts.contains(p.extension(filePath).toLowerCase());

  static bool isImagePath(String filePath) =>
      _imageExts.contains(p.extension(filePath).toLowerCase());

  static bool isSupportedMediaFile(String filePath) =>
      isVideoPath(filePath) || isImagePath(filePath);

  // Recursively scans a directory into a sorted tree; folds leaf directories containing
  // >= minSequenceFrames images (and no videos/subfolders) into single imageSequence nodes.
  static MediaTreeNode? scanDirectory(
    String rootPath, {
    int maxDepth = 6,
    int minSequenceFrames = 8,
  }) {
    final rootDir = Directory(rootPath);
    if (!rootDir.existsSync()) return null;
    return _scanDirRecursive(rootDir, 0, maxDepth, minSequenceFrames);
  }

  static MediaTreeNode? _scanDirRecursive(
    Directory dir,
    int depth,
    int maxDepth,
    int minSequenceFrames,
  ) {
    final base = p.basename(dir.path);
    if (depth > 0 && base.startsWith('.')) return null;

    List<FileSystemEntity> entries;
    try {
      entries = dir.listSync(followLinks: false);
    } catch (_) {
      return null;
    }

    final subDirs = <Directory>[];
    final videoFiles = <File>[];
    final imageFiles = <File>[];

    for (final e in entries) {
      final name = p.basename(e.path);
      if (name.startsWith('.')) continue;
      if (e is Directory) {
        subDirs.add(e);
      } else if (e is File) {
        if (isVideoPath(e.path)) {
          videoFiles.add(e);
        } else if (isImagePath(e.path)) {
          imageFiles.add(e);
        }
      }
    }

    subDirs.sort((a, b) => p.basename(a.path).toLowerCase().compareTo(p.basename(b.path).toLowerCase()));
    videoFiles.sort((a, b) => p.basename(a.path).toLowerCase().compareTo(p.basename(b.path).toLowerCase()));
    imageFiles.sort((a, b) => p.basename(a.path).toLowerCase().compareTo(p.basename(b.path).toLowerCase()));

    // Fold only true numbered sequences (e.g. t000.tif..t114.tif), not folders of unrelated photos.
    if (subDirs.isEmpty &&
        videoFiles.isEmpty &&
        imageFiles.length >= minSequenceFrames &&
        _looksLikeNumberedSequence(imageFiles)) {
      return MediaTreeNode(
        path: p.normalize(dir.path),
        name: base.isEmpty ? dir.path : base,
        kind: MediaNodeKind.imageSequence,
        sequenceFrameCount: imageFiles.length,
      );
    }

    final children = <MediaTreeNode>[];
    if (depth < maxDepth) {
      for (final sd in subDirs) {
        final childNode = _scanDirRecursive(sd, depth + 1, maxDepth, minSequenceFrames);
        if (childNode != null) children.add(childNode);
      }
    }
    for (final vf in videoFiles) {
      children.add(MediaTreeNode(
        path: p.normalize(vf.path),
        name: p.basename(vf.path),
        kind: MediaNodeKind.mediaFile,
        isVideoFile: true,
      ));
    }
    for (final im in imageFiles) {
      children.add(MediaTreeNode(
        path: p.normalize(im.path),
        name: p.basename(im.path),
        kind: MediaNodeKind.mediaFile,
        isVideoFile: false,
      ));
    }

    if (children.isEmpty) return null;
    return MediaTreeNode(
      path: p.normalize(dir.path),
      name: base.isEmpty ? dir.path : base,
      kind: MediaNodeKind.folder,
      children: children,
    );
  }

  static final RegExp _digitRunRe = RegExp(r'\d+');

  // Checks that >= 80% of files share the same non-digit naming pattern and extension.
  static bool _looksLikeNumberedSequence(List<File> files) {
    if (files.isEmpty) return false;
    final counts = <String, int>{};
    var maxCount = 0;
    for (final f in files) {
      final base = p.basenameWithoutExtension(f.path).toLowerCase();
      final ext = p.extension(f.path).toLowerCase();
      if (!_digitRunRe.hasMatch(base)) continue;
      final pattern = '${base.replaceAll(_digitRunRe, '#')}$ext';
      final next = (counts[pattern] ?? 0) + 1;
      counts[pattern] = next;
      if (next > maxCount) maxCount = next;
    }
    return maxCount * 5 >= files.length * 4;
  }
}
