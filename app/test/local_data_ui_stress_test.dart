import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'package:openscopy_studio/ffi/openscopy_engine.dart';
import 'package:openscopy_studio/main.dart';
import 'package:openscopy_studio/models/calibration_profile.dart';
import 'package:openscopy_studio/models/media_tree_node.dart';
import 'package:openscopy_studio/state/workbench_controller.dart';

// Full UI + Native FFI + Real-Time Stabilized ML ROI Stress Test over openscopy/data.
void main() {
  testWidgets(
      'UI stress suite: recursive tree scan, rapid preemptive video switching, and live ML ROI stability across openscopy/data',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1520, 940);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final env = Platform.environment;
    final repoOpenscopy = p.normalize(p.join(Directory.current.path, '..'));
    final localDataDir = p.join(repoOpenscopy, 'data');
    final sharedDataDir = p.normalize(p.join(repoOpenscopy, '..', 'data', 'openscopy', 'data'));
    final defaultDataDir = Directory(localDataDir).existsSync() ? localDataDir : sharedDataDir;
    final modelDir = env['OPENSCOPY_STRESS_MODEL_DIR'] ??
        p.join(repoOpenscopy, 'models', 'v5_acc_1024');

    final ownedTmp = (env['OPENSCOPY_STRESS_WORKDIR'] ?? '').isEmpty;
    final workDir = !ownedTmp
        ? (Directory(env['OPENSCOPY_STRESS_WORKDIR']!)..createSync(recursive: true))
        : Directory.systemTemp.createTempSync('openscopy_ui_stress_round_');
    if (ownedTmp) {
      addTearDown(() async {
        for (var i = 0; i < 10; i++) {
          try {
            if (workDir.existsSync()) workDir.deleteSync(recursive: true);
            break;
          } on FileSystemException {
            await Future<void>.delayed(const Duration(milliseconds: 250));
          }
        }
      });
    }

    // Use real openscopy/data when videos exist; otherwise synthesize valid multi-folder fixtures for clean CI.
    var targetDataDir = env['OPENSCOPY_STRESS_DATA_DIR'] ?? defaultDataDir;
    var usingRealDataset = false;
    final scannedReal = MediaTreeNode.scanDirectory(targetDataDir);
    if (scannedReal != null &&
        scannedReal.flattenSelectableNodes().any((n) => n.isVideoFile)) {
      usingRealDataset = true;
    } else {
      final synthRoot = Directory(p.join(workDir.path, 'synthetic_ci_data'))
        ..createSync(recursive: true);
      await tester.runAsync(() => _buildSyntheticStressDataset(synthRoot.path));
      targetDataDir = synthRoot.path;
    }

    final engine = NativeOpenScopyEngine();
    expect(engine.isAvailable, isTrue, reason: 'Missing native DLL at ${engine.libraryPath}');

    final controller = WorkbenchController(
      engine: engine,
      workRootDir: p.join(workDir.path, 'app_workspace'),
      defaultModelDir: Directory(modelDir).existsSync() ? modelDir : '',
      sampleDataDir: targetDataDir,
      calibrationStore: CalibrationStore(p.join(workDir.path, 'cal.json')),
    );

    await tester.pumpWidget(
      OpenScopyStudioApp(controller: controller, enableEmbeddedVideoPlayer: false),
    );

    // Phase 1: Recursive directory tree import & smart _seq folder aggregation check.
    final swTree = Stopwatch()..start();
    await controller.importFolderTree(targetDataDir, autoSelectFirst: false);
    swTree.stop();
    await tester.pump();

    expect(controller.folderTrees.length, 1);
    final rootTree = controller.folderTrees.first;
    final allLeaves = rootTree.flattenSelectableNodes();
    final videoLeaves = allLeaves.where((n) => n.isVideoFile).toList();
    final seqLeaves =
        allLeaves.where((n) => n.kind == MediaNodeKind.imageSequence).toList();

    expect(videoLeaves, isNotEmpty);
    if (usingRealDataset &&
        p.equals(targetDataDir, defaultDataDir) &&
        (env['CI'] ?? '').toLowerCase() != 'true') {
      expect(videoLeaves.length, greaterThanOrEqualTo(20));
      expect(seqLeaves.length, greaterThanOrEqualTo(3));
    }

    // Phase 2: Preemptive rapid-fire UI switching across ALL leaf items (never awaiting background triage!).
    final switchLatenciesMs = <double>[];
    for (final leaf in allLeaves) {
      final swClick = Stopwatch()..start();
      unawaited(controller.loadMedia(leaf.path));
      swClick.stop();
      switchLatenciesMs.add(swClick.elapsedMicroseconds / 1000.0);

      await tester.pump(const Duration(milliseconds: 16));
      // Strict non-blocking invariant: media selection must NEVER pop up the global busy modal!
      expect(controller.busy, isFalse, reason: 'Selection blocked UI on ${leaf.name}');
      expect(controller.currentInputPath, p.normalize(leaf.path));
      expect(tester.takeException(), isNull);
    }

    // Allow the final preempting clip's background triage to settle and confirm generation-token integrity.
    for (var k = 0; k < 40 && controller.triageRunning; k++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
      await tester.pump();
    }
    expect(controller.currentInputPath, p.normalize(allLeaves.last.path));

    // Phase 3: Real-time stabilized ML ROI sweep across ALL videos in the dataset.
    final live = (await tester.runAsync(
      () => engine.createLiveRecognizer(
        modelDir: Directory(modelDir).existsSync() ? modelDir : '',
        devicePref: 0,
      ),
    ))!;
    final perVideoStats = <Map<String, Object?>>[];
    var totalDetections = 0;
    var outOfBoundsCount = 0;

    try {
      for (final vid in videoLeaves) {
        unawaited(controller.loadMedia(vid.path));
        await tester.pump();
        expect(controller.busy, isFalse);

        final opened = await tester.runAsync(() => live.openMedia(vid.path, autoCropEyepiece: true));
        expect(opened, isTrue, reason: 'Failed to open ${vid.path} in live session');

        var vidDetections = 0;
        var maxInferMs = 0.0;
        var width = 0;
        var height = 0;
        var provider = '';
        var cropped = false;

        for (final tsMs in const [0.0, 350.0, 700.0]) {
          final snap = await tester.runAsync(() => live.stepAtMs(tsMs, umPerPixel: 0.0));
          expect(snap, isNotNull);
          width = snap!.videoWidth;
          height = snap.videoHeight;
          provider = snap.provider;
          cropped = snap.eyepieceCropped;
          if (snap.inferMs > maxInferMs) maxInferMs = snap.inferMs;

          // Push snapshot into live UI ValueNotifier so CustomPaint + BoxFit.contain executes in Widget tree.
          controller.liveRoiNotifier.value = snap;
          await tester.pump();
          expect(tester.takeException(), isNull);

          for (final b in snap.boxes) {
            vidDetections++;
            totalDetections++;
            if (b.x1Norm < 0.0 ||
                b.y1Norm < 0.0 ||
                b.x2Norm > 1.0 ||
                b.y2Norm > 1.0 ||
                b.x2Norm <= b.x1Norm ||
                b.y2Norm <= b.y1Norm) {
              outOfBoundsCount++;
            }
            expect(b.sizeUm, 0.0);
          }
        }

        // Verify paused duplicate timestamp hits 0.0 ms native cache.
        final cachedSnap = await tester.runAsync(() => live.stepAtMs(700.0, umPerPixel: 0.0));
        expect(cachedSnap, isNotNull);
        expect(cachedSnap!.inferMs, 0.0);

        perVideoStats.add({
          'file': vid.name,
          'resolution': '${width}x$height',
          'eyepiece_cropped': cropped,
          'provider': provider,
          'detections_across_3_steps': vidDetections,
          'max_step_infer_ms': double.parse(maxInferMs.toStringAsFixed(2)),
        });
      }

      // Phase 4: End-to-end Focus Stack pipeline execution & StaticResultModal popup verification.
      final stackVid = videoLeaves.firstWhere(
        (n) => n.path.contains('03_focus_stack'),
        orElse: () => videoLeaves.first,
      );
      unawaited(controller.loadMedia(stackVid.path));
      await tester.pump();
      controller.setStage2ReconMode(2);
      controller.setStackMaxFrames(8);
      await tester.runAsync(() => controller.runOrderedPipeline());
      await tester.pump();
      expect(controller.errorMessage, isEmpty, reason: 'Focus stack failed: ${controller.errorMessage}');
      expect(controller.hasStaticResultOutput, isTrue);
      expect(controller.showStaticResultModal, isTrue);
    } finally {
      // Let any active background triage/sequence isolate finish writing previews before teardown.
      for (var k = 0; k < 160 && (controller.triageRunning || controller.sequencePreviewLoading); k++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      }
      await tester.runAsync(() async {
        await live.dispose();
        controller.dispose();
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
    }

    expect(outOfBoundsCount, 0);
    final maxSwitchMs = switchLatenciesMs.reduce((a, b) => a > b ? a : b);
    expect(maxSwitchMs, lessThan(50.0));

    final reportPath = env['OPENSCOPY_STRESS_REPORT_JSON'] ??
        p.join(workDir.path, 'ui_stress_round_report.json');
    File(reportPath)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(
        const JsonEncoder.withIndent('  ').convert({
          'ok': true,
          'using_real_dataset': usingRealDataset,
          'data_dir': targetDataDir,
          'tree_scan_ms': swTree.elapsedMilliseconds,
          'total_selectable_nodes': allLeaves.length,
          'video_count': videoLeaves.length,
          'sequence_dir_count': seqLeaves.length,
          'max_ui_switch_dispatch_ms': double.parse(maxSwitchMs.toStringAsFixed(3)),
          'total_live_roi_detections': totalDetections,
          'roi_out_of_bounds_count': outOfBoundsCount,
          'videos': perVideoStats,
        }),
      );
  }, timeout: const Timeout(Duration(minutes: 6)));
}

// Generates valid synthetic MP4 & PNG sequence fixtures when running on clean cloud CI without data/*.mp4.
Future<void> _buildSyntheticStressDataset(String rootPath) async {
  const w = 160;
  const h = 120;
  final seqDir = Directory(p.join(rootPath, '01_seq_sample'))..createSync(recursive: true);
  for (var i = 0; i < 10; i++) {
    final png = _encodeSynthSpecimenPng(w, h, i);
    File(p.join(seqDir.path, 'frame_${i.toString().padLeft(2, '0')}.png')).writeAsBytesSync(png);
  }
  final engine = NativeOpenScopyEngine();
  final vidDir = Directory(p.join(rootPath, '02_video_samples'))..createSync(recursive: true);
  final r1 = await engine.buildTimelapse(
    inputPath: seqDir.path,
    outputVideoPath: p.join(vidDir.path, 'synth_clip_01.mp4'),
    samplingMode: 0,
    targetDurationSec: 1.0,
    outputFps: 10.0,
  );
  if (!r1.ok) throw StateError('Synthetic clip 1 failed: ${r1.error}');
  final r2 = await engine.buildTimelapse(
    inputPath: seqDir.path,
    outputVideoPath: p.join(vidDir.path, 'synth_clip_02.mp4'),
    samplingMode: 0,
    targetDurationSec: 1.0,
    outputFps: 10.0,
  );
  if (!r2.ok) throw StateError('Synthetic clip 2 failed: ${r2.error}');
}

Uint8List _encodeSynthSpecimenPng(int w, int h, int frameIdx) {
  final raw = BytesBuilder(copy: false);
  final cx = w ~/ 2;
  final cy = h ~/ 2;
  final sharp = 1.0 - (frameIdx - 4.5).abs() / 5.0;
  for (var y = 0; y < h; y++) {
    raw.addByte(0);
    for (var x = 0; x < w; x++) {
      final dx = x - cx;
      final dy = y - cy;
      final d2 = dx * dx + dy * dy;
      final ring = (d2 > 400 && d2 < 780) || ((x + y + frameIdx * 2) % 14 == 0 && d2 < 900);
      final v = ring ? (120 + (110 * sharp).round()).clamp(0, 255) : 32;
      raw.addByte(v);
      raw.addByte((v * 9 ~/ 10).clamp(0, 255));
      raw.addByte((v * 8 ~/ 10).clamp(0, 255));
    }
  }
  final ihdr = ByteData(13)
    ..setUint32(0, w)
    ..setUint32(4, h)
    ..setUint8(8, 8)
    ..setUint8(9, 2);
  final out = BytesBuilder(copy: false)
    ..add(const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    ..add(_pngChunk('IHDR', ihdr.buffer.asUint8List()))
    ..add(_pngChunk('IDAT', Uint8List.fromList(zlib.encode(raw.toBytes()))))
    ..add(_pngChunk('IEND', Uint8List(0)));
  return out.toBytes();
}

Uint8List _pngChunk(String type, Uint8List data) {
  final typeBytes = ascii.encode(type);
  final len = ByteData(4)..setUint32(0, data.length);
  final crcInput = Uint8List(4 + data.length)
    ..setRange(0, 4, typeBytes)
    ..setRange(4, 4 + data.length, data);
  var crc = 0xFFFFFFFF;
  for (final b in crcInput) {
    crc ^= b;
    for (var k = 0; k < 8; k++) {
      crc = (crc & 1) != 0 ? ((crc >>> 1) ^ 0xEDB88320) : (crc >>> 1);
    }
  }
  final crcBytes = ByteData(4)..setUint32(0, (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF);
  return (BytesBuilder(copy: false)
        ..add(len.buffer.asUint8List())
        ..add(crcInput)
        ..add(crcBytes.buffer.asUint8List()))
      .toBytes();
}
