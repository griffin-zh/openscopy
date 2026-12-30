import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:openscopy_studio/ffi/openscopy_engine.dart';
import 'package:openscopy_studio/state/isp_color_tone_math.dart';

void main() {
  final engine = NativeOpenScopyEngine();
  final repoOpenscopy = p.normalize(p.join(Directory.current.path, '..'));
  final localDataDir = p.join(repoOpenscopy, 'data');
  final sharedDataDir = p.normalize(p.join(repoOpenscopy, '..', 'data', 'openscopy', 'data'));
  final dataDir = Directory(localDataDir).existsSync() ? localDataDir : sharedDataDir;
  final modelDir = p.join(repoOpenscopy, 'models', 'v5_acc_1024');

  test(
      'Native dart:ffi validates live stabilized ROI session, Camera-Raw preview, and Dual-Branch pipeline',
      () async {
    expect(engine.isAvailable, isTrue, reason: 'Expected DLL at ${engine.libraryPath}');

    expect(
        engine.computeScaleBar(umPerPixel: 0.0, zoomFactor: 1.0, imageWidth: 1280).valid, isFalse);
    expect(
        engine.computeScaleBar(umPerPixel: 0.4, zoomFactor: 1.0, imageWidth: 1280).valid, isTrue);

    final pollenVid = p.join(dataDir, '03_focus_stack', '01_1tph0vj_pretty_pollen_or_medieval_ma.mp4');
    final eyeVid = p.join(dataDir, '02_eyepiece_crop', '01_1vvde5q_my_first_tardigrade.mp4');
    if (!File(pollenVid).existsSync() || !File(eyeVid).existsSync()) {
      return;
    }

    final tmp = Directory.systemTemp.createTempSync('openscopy_ffi_v4_qa_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final useModel = Directory(modelDir).existsSync() ? modelDir : '';

    // 1. Live non-blocking stabilized video recognition session via background Isolate.
    final live = await engine.createLiveRecognizer(modelDir: useModel, devicePref: 0);
    try {
      expect(await live.openMedia(eyeVid, autoCropEyepiece: true), isTrue);
      final s0 = await live.stepAtMs(0.0, umPerPixel: 0.0);
      final s1 = await live.stepAtMs(300.0, umPerPixel: 0.0);
      final s1Cached = await live.stepAtMs(300.0, umPerPixel: 0.0);
      expect(s0, isNotNull);
      expect(s1, isNotNull);
      expect(s1Cached, isNotNull);
      expect(s0!.videoWidth, greaterThan(0));
      expect(s0.videoHeight, greaterThan(0));
      expect(s0.eyepieceCropped, isTrue);
      expect(s1Cached!.inferMs, 0.0);
      for (final b in [...s0.boxes, ...s1!.boxes]) {
        expect(b.x1Norm, inInclusiveRange(0.0, 1.0));
        expect(b.y1Norm, inInclusiveRange(0.0, 1.0));
        expect(b.x2Norm, inInclusiveRange(b.x1Norm, 1.0));
        expect(b.y2Norm, inInclusiveRange(b.y1Norm, 1.0));
        expect(b.sizeUm, 0.0);
      }
    } finally {
      await live.dispose();
    }

    // 2. Real MediaAdvisor ordered pipeline_plan & no 3D depth-map text.
    final repPollen = await engine.analyzeMedia(
      inputPath: pollenVid,
      modelDir: useModel,
      previewDir: p.join(tmp.path, 'prev_pollen'),
    );
    expect(repPollen.ok, isTrue);
    expect(repPollen.pipelinePlan.reconMode, 'focus_stack');
    expect(repPollen.sharpnessCurve.length, greaterThanOrEqualTo(6));
    expect(repPollen.summaryZh.contains('3D 高度图'), isFalse);
    expect(repPollen.summaryEn, isNotEmpty);
    expect(RegExp(r'[\u4e00-\u9fff]').hasMatch(repPollen.summaryEn), isFalse);
    expect(repPollen.pipelinePlan.stepsEn, isNotEmpty);
    for (final s in repPollen.pipelinePlan.stepsEn) {
      expect(RegExp(r'[\u4e00-\u9fff]').hasMatch(s), isFalse);
    }

    // 3. Camera-Raw fine-grained Micro-ISP live preview via os_preview_frame_isp_ex.
    final coolPrev = await engine.previewFrameIsp(
      inputPath: eyeVid,
      normalizedPos: 0.3,
      autoCropEyepiece: true,
      ispPreset: 1,
      ispParams: const MicroIspParams(
        useCustomParams: true,
        preset: 1,
        exposureEv: -0.6,
        wbTemperature: -0.5,
      ),
      umPerPixel: 0.0,
      outBeforePng: p.join(tmp.path, 'cr_before.png'),
      outAfterPng: p.join(tmp.path, 'cr_cool.png'),
    );
    final warmPrev = await engine.previewFrameIsp(
      inputPath: eyeVid,
      normalizedPos: 0.3,
      autoCropEyepiece: true,
      ispPreset: 1,
      ispParams: const MicroIspParams(
        useCustomParams: true,
        preset: 1,
        exposureEv: 0.6,
        wbTemperature: 0.5,
      ),
      umPerPixel: 0.0,
      outBeforePng: p.join(tmp.path, 'cr_before2.png'),
      outAfterPng: p.join(tmp.path, 'cr_warm.png'),
    );
    expect(coolPrev, isNotNull);
    expect(warmPrev, isNotNull);
    expect(
      File(coolPrev!.afterPngPath).readAsBytesSync(),
      isNot(equals(File(warmPrev!.afterPngPath).readAsBytesSync())),
    );

    // 4. Unified Dual-Branch os_run_pipeline (Focus Stack static output).
    final stackPipe = await engine.runPipeline(
      inputPath: pollenVid,
      outputDir: p.join(tmp.path, 'pipe_pollen'),
      options: const PipelineRunOptions(
        reconMode: 2,
        stackMaxFrames: 12,
        stackFusionMode: 0,
        enableVisualIsp: true,
        ispPreset: 1,
      ),
    );
    expect(stackPipe.ok, isTrue, reason: stackPipe.error);
    expect(stackPipe.isVideoOutput, isFalse);
    expect(File(stackPipe.primaryOutputPath).existsSync(), isTrue);
    expect(stackPipe.metricsSummaryEn, isNotEmpty);
    expect(RegExp(r'[\u4e00-\u9fff]').hasMatch(stackPipe.metricsSummaryEn), isFalse);

    final sbsPng = p.join(tmp.path, 'pollen_sbs_compare.png');
    final sbsOk = await engine.exportSideBySide(
      beforePath: stackPipe.beforePreviewPath,
      afterPath: stackPipe.primaryOutputPath,
      outputPath: sbsPng,
      leftLabel: 'Best Single Frame',
      rightLabel: 'OpenScopy Focus Stack',
    );
    expect(sbsOk, isTrue);
    expect(File(sbsPng).existsSync(), isTrue);
    expect(File(sbsPng).lengthSync(), greaterThan(500));

    // 5. ImageJ calibrated lossless Baseline TIFF export + subpixel edge snap with RGBA loupe patch.
    final calTif = p.join(tmp.path, 'pollen_imagej_cal.tif');
    final tifOk = await engine.exportCalibratedTiff(
      inputImagePath: stackPipe.primaryOutputPath,
      outputTiffPath: calTif,
      umPerPixel: 0.425,
      objectiveLabel: '40x',
      illuminationLabel: 'Brightfield',
    );
    expect(tifOk, isTrue);
    final tifBytes = File(calTif).readAsBytesSync();
    expect(tifBytes.length, greaterThan(1000));
    final tifAscii = String.fromCharCodes(tifBytes.take(512));
    expect(tifAscii, contains('ImageJ=1.54f'));
    expect(tifAscii, contains('unit=um'));

    final snapSample = await engine.snapImagePoint(
      imagePath: stackPipe.primaryOutputPath,
      normPoint: const Offset(0.50, 0.50),
      radiusPx: 10,
      patchSide: 21,
    );
    expect(snapSample, isNotNull);
    expect(snapSample!.rgbaPatch, isNotNull);
    expect(snapSample.rgbaPatch!.length, 21 * 21 * 4);

    // 6. Cross-language Dart live shader math vs C++ FFI (os_preview_frame_isp_ex) pixel parity.
    final patchPng = p.join(tmp.path, 'uniform_patch.png');
    const rIn = 152, gIn = 134, bIn = 112;
    File(patchPng).writeAsBytesSync(_encodeSolidRgbPng(64, 64, rIn, gIn, bIn));
    final patchDiag = await engine.analyzeMedia(
      inputPath: patchPng,
      previewDir: p.join(tmp.path, 'prev_patch'),
    );
    expect(patchDiag.ok, isTrue);

    const parityCases = <MicroIspParams>[
      MicroIspParams.neutral(),
      MicroIspParams.neutral(
        wbTemperature: 0.55,
        wbTint: -0.40,
        exposureEv: 0.35,
      ),
      MicroIspParams.neutral(
        contrast: 45.0,
        whites: 25.0,
        blacks: -22.0,
      ),
      MicroIspParams.neutral(
        highlights: -60.0,
        shadows: 50.0,
        vibrance: 40.0,
        saturation: -20.0,
      ),
    ];

    for (var idx = 0; idx < parityCases.length; idx++) {
      final cfg = parityCases[idx];
      final outBefore = p.join(tmp.path, 'parity_b_$idx.png');
      final outAfter = p.join(tmp.path, 'parity_a_$idx.png');
      final prev = await engine.previewFrameIsp(
        inputPath: patchPng,
        normalizedPos: 0.0,
        autoCropEyepiece: false,
        ispPreset: cfg.preset,
        ispParams: cfg,
        umPerPixel: 0.0,
        outBeforePng: outBefore,
        outAfterPng: outAfter,
      );
      expect(prev, isNotNull);
      final codec = await ui.instantiateImageCodec(File(outAfter).readAsBytesSync());
      final frame = await codec.getNextFrame();
      final rgba = await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
      expect(rgba, isNotNull);
      final centerOff = (32 * 64 + 32) * 4;
      final cppRgb = <int>[
        rgba!.getUint8(centerOff),
        rgba.getUint8(centerOff + 1),
        rgba.getUint8(centerOff + 2),
      ];
      final dartRgb = evaluateUniformPatchIspRgb(
        rIn,
        gIn,
        bIn,
        cfg,
        diagnostics: patchDiag.diagnostics,
      );
      for (var ch = 0; ch < 3; ch++) {
        expect(
          (cppRgb[ch] - dartRgb[ch]).abs(),
          lessThanOrEqualTo(2),
          reason: 'Case $idx ch $ch: C++=${cppRgb[ch]} vs Dart=${dartRgb[ch]}',
        );
      }
    }
  }, timeout: const Timeout(Duration(minutes: 4)));
}

Uint8List _encodeSolidRgbPng(int w, int h, int r, int g, int b) {
  final raw = BytesBuilder(copy: false);
  for (var y = 0; y < h; y++) {
    raw.addByte(0);
    for (var x = 0; x < w; x++) {
      raw.addByte(r);
      raw.addByte(g);
      raw.addByte(b);
    }
  }
  final ihdr = ByteData(13)
    ..setUint32(0, w)
    ..setUint32(4, h)
    ..setUint8(8, 8)
    ..setUint8(9, 2);
  Uint8List chunk(String tag, Uint8List body) {
    final typeBytes = Uint8List.fromList(tag.codeUnits);
    var crc = 0xFFFFFFFF;
    for (final byte in <int>[...typeBytes, ...body]) {
      crc ^= byte;
      for (var k = 0; k < 8; k++) {
        crc = (crc & 1) != 0 ? ((crc >>> 1) ^ 0xEDB88320) : (crc >>> 1);
      }
    }
    crc = (~crc) & 0xFFFFFFFF;
    final b = BytesBuilder(copy: false);
    final lenBd = ByteData(4)..setUint32(0, body.length);
    final crcBd = ByteData(4)..setUint32(0, crc);
    b.add(lenBd.buffer.asUint8List());
    b.add(typeBytes);
    b.add(body);
    b.add(crcBd.buffer.asUint8List());
    return b.toBytes();
  }

  final out = BytesBuilder(copy: false)
    ..add(const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    ..add(chunk('IHDR', ihdr.buffer.asUint8List()))
    ..add(chunk('IDAT', Uint8List.fromList(zlib.encode(raw.toBytes()))))
    ..add(chunk('IEND', Uint8List(0)));
  return out.toBytes();
}
