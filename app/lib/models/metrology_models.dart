import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Offset, Rect, Size;
import 'package:flutter/painting.dart' show Alignment, BoxFit, applyBoxFit;

import 'triage_models.dart';

enum MetrologyTool {
  line,
  parallel,
  circle3Pt,
  angle3Pt,
  polygonArea,
}

extension MetrologyToolInfo on MetrologyTool {
  int get fixedPointCount {
    switch (this) {
      case MetrologyTool.line:
        return 2;
      case MetrologyTool.parallel:
      case MetrologyTool.circle3Pt:
      case MetrologyTool.angle3Pt:
        return 3;
      case MetrologyTool.polygonArea:
        return 0; // Variable vertex count (>= 3)
    }
  }

  String shortLabel(bool zh) {
    switch (this) {
      case MetrologyTool.line:
        return zh ? '直线' : 'Line';
      case MetrologyTool.parallel:
        return zh ? '平行距' : 'Parallel';
      case MetrologyTool.circle3Pt:
        return zh ? '三点圆' : '3Pt Circle';
      case MetrologyTool.angle3Pt:
        return zh ? '夹角' : 'Angle';
      case MetrologyTool.polygonArea:
        return zh ? '多边形' : 'Polygon';
    }
  }

  String csvTypeName(bool zh) {
    switch (this) {
      case MetrologyTool.line:
        return zh ? '两点直线' : 'Line';
      case MetrologyTool.parallel:
        return zh ? '平行线垂距' : 'ParallelDistance';
      case MetrologyTool.circle3Pt:
        return zh ? '三点外接圆' : 'Circle3Pt';
      case MetrologyTool.angle3Pt:
        return zh ? '三点夹角' : 'Angle3Pt';
      case MetrologyTool.polygonArea:
        return zh ? '多边形面积' : 'PolygonArea';
    }
  }
}

class EdgeSnapSample {
  const EdgeSnapSample({
    required this.pointNorm,
    this.snapped = false,
    this.edgeStrength = 0.0,
    this.rgbaPatch,
    this.patchSide = 0,
  });

  final Offset pointNorm;
  final bool snapped;
  final double edgeStrength;
  final Uint8List? rgbaPatch;
  final int patchSide;
}

// Maps between letterboxed/pillarboxed screen space and true 1:1 image pixel normalized space.
class BoxFitImageTransform {
  const BoxFitImageTransform({
    required this.imageRect,
    required this.canvasWidth,
    required this.canvasHeight,
  });

  factory BoxFitImageTransform.fromViewport({
    required Size viewportSize,
    required int canvasWidth,
    required int canvasHeight,
    Rect? subViewport,
  }) {
    final bounds = subViewport ?? (Offset.zero & viewportSize);
    if (canvasWidth <= 0 || canvasHeight <= 0 || bounds.width <= 1 || bounds.height <= 1) {
      return BoxFitImageTransform(
        imageRect: bounds,
        canvasWidth: math.max(1, canvasWidth),
        canvasHeight: math.max(1, canvasHeight),
      );
    }
    final fitted = applyBoxFit(
      BoxFit.contain,
      Size(canvasWidth.toDouble(), canvasHeight.toDouble()),
      bounds.size,
    );
    final rect = Alignment.center.inscribe(fitted.destination, bounds);
    return BoxFitImageTransform(
      imageRect: rect,
      canvasWidth: canvasWidth,
      canvasHeight: canvasHeight,
    );
  }

  final Rect imageRect;
  final int canvasWidth;
  final int canvasHeight;

  bool containsScreenPoint(Offset localPos, {double slop = 6.0}) {
    return imageRect.inflate(slop).contains(localPos);
  }

  Offset screenToImageNorm(Offset localPos) {
    final w = math.max(1.0, imageRect.width);
    final h = math.max(1.0, imageRect.height);
    return Offset(
      ((localPos.dx - imageRect.left) / w).clamp(0.0, 1.0),
      ((localPos.dy - imageRect.top) / h).clamp(0.0, 1.0),
    );
  }

  Offset imageNormToScreen(Offset norm) {
    return Offset(
      imageRect.left + norm.dx * imageRect.width,
      imageRect.top + norm.dy * imageRect.height,
    );
  }

  Offset imagePxToScreen(Offset px) {
    final cw = math.max(1, canvasWidth).toDouble();
    final ch = math.max(1, canvasHeight).toDouble();
    return imageNormToScreen(Offset(px.dx / cw, px.dy / ch));
  }
}

class CircleFitResult {
  const CircleFitResult({
    required this.valid,
    this.centerPx = Offset.zero,
    this.radiusPx = 0.0,
  });

  final bool valid;
  final Offset centerPx;
  final double radiusPx;

  double get diameterPx => radiusPx * 2.0;
  double get areaPx2 => math.pi * radiusPx * radiusPx;
}

class ParallelFitResult {
  const ParallelFitResult({
    required this.valid,
    this.p0Px = Offset.zero,
    this.p1Px = Offset.zero,
    this.q0Px = Offset.zero,
    this.q1Px = Offset.zero,
    this.footPx = Offset.zero,
    this.targetPx = Offset.zero,
    this.distancePx = 0.0,
  });

  final bool valid;
  final Offset p0Px;
  final Offset p1Px;
  final Offset q0Px;
  final Offset q1Px;
  final Offset footPx;
  final Offset targetPx;
  final double distancePx;
}

class MetrologyGeometry {
  static Offset toPx(Offset norm, int w, int h) =>
      Offset(norm.dx * math.max(1, w), norm.dy * math.max(1, h));

  static double lineDistancePx(Offset aNorm, Offset bNorm, int w, int h) {
    final a = toPx(aNorm, w, h);
    final b = toPx(bNorm, w, h);
    return (b - a).distance;
  }

  static Offset constrainShiftOrtho(Offset anchorNorm, Offset rawNorm, int w, int h) {
    final a = toPx(anchorNorm, w, h);
    final b = toPx(rawNorm, w, h);
    if ((b.dx - a.dx).abs() >= (b.dy - a.dy).abs()) {
      return Offset(rawNorm.dx, anchorNorm.dy);
    }
    return Offset(anchorNorm.dx, rawNorm.dy);
  }

  static ParallelFitResult fitParallel(
    Offset p0Norm,
    Offset p1Norm,
    Offset p2Norm,
    int w,
    int h,
  ) {
    final p0 = toPx(p0Norm, w, h);
    final p1 = toPx(p1Norm, w, h);
    final p2 = toPx(p2Norm, w, h);
    final bx = p1.dx - p0.dx;
    final by = p1.dy - p0.dy;
    final bLen2 = bx * bx + by * by;
    if (bLen2 < 1e-4) {
      return const ParallelFitResult(valid: false);
    }
    final t = ((p2.dx - p0.dx) * bx + (p2.dy - p0.dy) * by) / bLen2;
    final foot = Offset(p0.dx + t * bx, p0.dy + t * by);
    final delta = p2 - foot;
    return ParallelFitResult(
      valid: true,
      p0Px: p0,
      p1Px: p1,
      q0Px: p0 + delta,
      q1Px: p1 + delta,
      footPx: foot,
      targetPx: p2,
      distancePx: delta.distance,
    );
  }

  static CircleFitResult fitCircle3Pt(
    Offset aNorm,
    Offset bNorm,
    Offset cNorm,
    int w,
    int h,
  ) {
    final a = toPx(aNorm, w, h);
    final b = toPx(bNorm, w, h);
    final c = toPx(cNorm, w, h);
    final d = 2.0 * (a.dx * (b.dy - c.dy) + b.dx * (c.dy - a.dy) + c.dx * (a.dy - b.dy));
    if (d.abs() < 1e-2) {
      return const CircleFitResult(valid: false);
    }
    final a2 = a.dx * a.dx + a.dy * a.dy;
    final b2 = b.dx * b.dx + b.dy * b.dy;
    final c2 = c.dx * c.dx + c.dy * c.dy;
    final ux = (a2 * (b.dy - c.dy) + b2 * (c.dy - a.dy) + c2 * (a.dy - b.dy)) / d;
    final uy = (a2 * (c.dx - b.dx) + b2 * (a.dx - c.dx) + c2 * (b.dx - a.dx)) / d;
    final center = Offset(ux, uy);
    final r = (a - center).distance;
    if (!r.isFinite || r <= 0.5 || r > math.max(w, h) * 25.0) {
      return const CircleFitResult(valid: false);
    }
    return CircleFitResult(valid: true, centerPx: center, radiusPx: r);
  }

  static double angle3PtDeg(
    Offset arm1Norm,
    Offset vertexNorm,
    Offset arm2Norm,
    int w,
    int h,
  ) {
    final p0 = toPx(arm1Norm, w, h);
    final v = toPx(vertexNorm, w, h);
    final p2 = toPx(arm2Norm, w, h);
    final u1 = p0 - v;
    final u2 = p2 - v;
    if (u1.distance < 1e-4 || u2.distance < 1e-4) return 0.0;
    final cross = (u1.dx * u2.dy - u1.dy * u2.dx).abs();
    final dot = u1.dx * u2.dx + u1.dy * u2.dy;
    return math.atan2(cross, dot) * (180.0 / math.pi);
  }

  static ({double areaPx2, double perimeterPx}) polygonMetrics(
    List<Offset> ptsNorm,
    int w,
    int h,
  ) {
    if (ptsNorm.length < 3) return (areaPx2: 0.0, perimeterPx: 0.0);
    final pts = [for (final p in ptsNorm) toPx(p, w, h)];
    var sum = 0.0;
    var perim = 0.0;
    for (var i = 0; i < pts.length; i++) {
      final cur = pts[i];
      final nxt = pts[(i + 1) % pts.length];
      sum += cur.dx * nxt.dy - nxt.dx * cur.dy;
      perim += (nxt - cur).distance;
    }
    return (areaPx2: 0.5 * sum.abs(), perimeterPx: perim);
  }
}

class MetrologyMeasurement {
  const MetrologyMeasurement({
    required this.id,
    required this.tool,
    required this.pointsNorm,
    this.timestampSec = 0.0,
  });

  final String id;
  final MetrologyTool tool;
  final List<Offset> pointsNorm;
  final double timestampSec;

  MetrologyMeasurement copyWith({
    List<Offset>? pointsNorm,
    double? timestampSec,
  }) {
    return MetrologyMeasurement(
      id: id,
      tool: tool,
      pointsNorm: pointsNorm ?? this.pointsNorm,
      timestampSec: timestampSec ?? this.timestampSec,
    );
  }

  Offset anchorNorm() {
    if (pointsNorm.isEmpty) return const Offset(0.5, 0.5);
    if (tool == MetrologyTool.angle3Pt && pointsNorm.length >= 2) {
      return pointsNorm[1];
    }
    var sx = 0.0;
    var sy = 0.0;
    for (final p in pointsNorm) {
      sx += p.dx;
      sy += p.dy;
    }
    return Offset(sx / pointsNorm.length, sy / pointsNorm.length);
  }

  ({
    double primaryVal,
    String primaryUnit,
    double secondaryVal,
    String secondaryUnit,
    String badge,
  }) evaluate({
    required int canvasWidth,
    required int canvasHeight,
    required double umPerPixel,
    required bool zh,
  }) {
    final cal = umPerPixel > 0.0;
    final lUnit = cal ? 'µm' : 'px';
    final aUnit = cal ? 'µm²' : 'px²';
    final s = cal ? umPerPixel : 1.0;

    switch (tool) {
      case MetrologyTool.line:
        final px = pointsNorm.length >= 2
            ? MetrologyGeometry.lineDistancePx(
                pointsNorm[0], pointsNorm[1], canvasWidth, canvasHeight)
            : 0.0;
        final val = px * s;
        return (
          primaryVal: val,
          primaryUnit: lUnit,
          secondaryVal: px,
          secondaryUnit: 'px',
          badge: '#$id ${val.toStringAsFixed(1)} $lUnit',
        );
      case MetrologyTool.parallel:
        final fit = pointsNorm.length >= 3
            ? MetrologyGeometry.fitParallel(
                pointsNorm[0], pointsNorm[1], pointsNorm[2], canvasWidth, canvasHeight)
            : const ParallelFitResult(valid: false);
        final val = fit.distancePx * s;
        return (
          primaryVal: val,
          primaryUnit: lUnit,
          secondaryVal: fit.distancePx,
          secondaryUnit: 'px',
          badge: fit.valid
              ? '#$id ⊥ ${val.toStringAsFixed(1)} $lUnit'
              : (zh ? '#$id 基线重合' : '#$id Degenerate'),
        );
      case MetrologyTool.circle3Pt:
        final fit = pointsNorm.length >= 3
            ? MetrologyGeometry.fitCircle3Pt(
                pointsNorm[0], pointsNorm[1], pointsNorm[2], canvasWidth, canvasHeight)
            : const CircleFitResult(valid: false);
        final diam = fit.diameterPx * s;
        final area = fit.areaPx2 * s * s;
        return (
          primaryVal: diam,
          primaryUnit: lUnit,
          secondaryVal: area,
          secondaryUnit: aUnit,
          badge: fit.valid
              ? '#$id ⌀${diam.toStringAsFixed(1)} $lUnit'
              : (zh ? '#$id 三点共线' : '#$id Collinear'),
        );
      case MetrologyTool.angle3Pt:
        final deg = pointsNorm.length >= 3
            ? MetrologyGeometry.angle3PtDeg(
                pointsNorm[0], pointsNorm[1], pointsNorm[2], canvasWidth, canvasHeight)
            : 0.0;
        return (
          primaryVal: deg,
          primaryUnit: 'deg',
          secondaryVal: deg,
          secondaryUnit: 'deg',
          badge: '#$id ${deg.toStringAsFixed(1)}°',
        );
      case MetrologyTool.polygonArea:
        final m = MetrologyGeometry.polygonMetrics(pointsNorm, canvasWidth, canvasHeight);
        final area = m.areaPx2 * s * s;
        final perim = m.perimeterPx * s;
        return (
          primaryVal: area,
          primaryUnit: aUnit,
          secondaryVal: perim,
          secondaryUnit: lUnit,
          badge: '#$id ${_compactArea(area, cal)} · P ${perim.toStringAsFixed(0)}$lUnit',
        );
    }
  }

  static String _compactArea(double areaVal, bool cal) {
    if (cal && areaVal >= 1e5) {
      return '${(areaVal * 1e-6).toStringAsFixed(3)} mm²';
    }
    return '${areaVal.toStringAsFixed(0)} ${cal ? "µm²" : "px²"}';
  }
}

class PopulationMetrologySummary {
  const PopulationMetrologySummary({
    this.count = 0,
    this.calibrated = false,
    this.fovAreaMm2 = 0.0,
    this.densityPerMm2 = 0.0,
    this.cellsPerMl = 0.0,
    this.d10Length = 0.0,
    this.d50Length = 0.0,
    this.d90Length = 0.0,
    this.meanLength = 0.0,
    this.stdLength = 0.0,
    this.meanWidth = 0.0,
    this.meanSpeed = 0.0,
    this.meanLinearity = 0.0,
    this.classCounts = const {},
  });

  factory PopulationMetrologySummary.compute({
    required List<DetectionBox> boxes,
    required int canvasWidth,
    required int canvasHeight,
    required double umPerPixel,
    required bool zh,
    double chamberDepthMm = 0.0,
  }) {
    final cal = umPerPixel > 0.0;
    final fovMm2 = (cal && canvasWidth > 0 && canvasHeight > 0)
        ? ((canvasWidth * umPerPixel) * (canvasHeight * umPerPixel) * 1e-6)
        : 0.0;
    if (boxes.isEmpty) {
      return PopulationMetrologySummary(calibrated: cal, fovAreaMm2: fovMm2);
    }

    final lengths = <double>[];
    var sumW = 0.0;
    var sumSpd = 0.0;
    var sumLin = 0.0;
    final cls = <String, int>{};

    for (final b in boxes) {
      final maj = cal
          ? (b.sizeUm > 0 ? b.sizeUm : b.majorPx * umPerPixel)
          : (b.majorPx > 0
              ? b.majorPx
              : math.max(
                  (b.x2Norm - b.x1Norm) * canvasWidth,
                  (b.y2Norm - b.y1Norm) * canvasHeight,
                ));
      final minW = cal
          ? (b.minorUm > 0 ? b.minorUm : b.minorPx * umPerPixel)
          : (b.minorPx > 0 ? b.minorPx : maj * 0.5);
      final spd = cal ? b.speedUmS : b.speedPxS;
      if (maj > 0) lengths.add(maj);
      sumW += minW;
      sumSpd += spd;
      sumLin += b.linearity;
      final name = b.displayLabel(zh);
      cls[name] = (cls[name] ?? 0) + 1;
    }

    lengths.sort();
    double pct(double q) {
      if (lengths.isEmpty) return 0.0;
      final pos = (q.clamp(0.0, 1.0) * (lengths.length - 1));
      final i0 = pos.floor();
      final i1 = pos.ceil();
      final f = pos - i0;
      return lengths[i0] * (1.0 - f) + lengths[i1] * f;
    }

    var meanL = 0.0;
    if (lengths.isNotEmpty) {
      for (final v in lengths) {
        meanL += v;
      }
      meanL /= lengths.length;
    }
    var varL = 0.0;
    if (lengths.length >= 2) {
      for (final v in lengths) {
        final d = v - meanL;
        varL += d * d;
      }
      varL /= lengths.length;
    }

    final n = boxes.length;
    final dens = fovMm2 > 1e-9 ? (n / fovMm2) : 0.0;
    // 1 mL = 1000 mm^3; chamber volume = fovAreaMm2 * chamberDepthMm (mm^3).
    final perMl = (cal && chamberDepthMm > 1e-5 && dens > 0.0)
        ? ((dens / chamberDepthMm) * 1000.0)
        : 0.0;

    return PopulationMetrologySummary(
      count: n,
      calibrated: cal,
      fovAreaMm2: fovMm2,
      densityPerMm2: dens,
      cellsPerMl: perMl,
      d10Length: pct(0.10),
      d50Length: pct(0.50),
      d90Length: pct(0.90),
      meanLength: meanL,
      stdLength: math.sqrt(varL),
      meanWidth: sumW / n,
      meanSpeed: sumSpd / n,
      meanLinearity: sumLin / n,
      classCounts: cls,
    );
  }

  final int count;
  final bool calibrated;
  final double fovAreaMm2;
  final double densityPerMm2;
  final double cellsPerMl;
  final double d10Length;
  final double d50Length;
  final double d90Length;
  final double meanLength;
  final double stdLength;
  final double meanWidth;
  final double meanSpeed;
  final double meanLinearity;
  final Map<String, int> classCounts;
}

class MetrologyCsvExporter {
  static String _esc(String raw) {
    if (raw.contains(',') || raw.contains('"') || raw.contains('\n') || raw.contains('\r')) {
      return '"${raw.replaceAll('"', '""')}"';
    }
    return raw;
  }

  // Builds a UTF-8 with BOM CSV so Windows Excel opens bilingual headers without mojibake.
  static Uint8List buildUtf8BomCsv({
    required String mediaName,
    required int rawSensorWidth,
    required int canvasWidth,
    required int canvasHeight,
    required String calibrationName,
    required double umPerPixel,
    required double chamberDepthMm,
    required List<MetrologyMeasurement> measurements,
    required List<DetectionBox> detections,
    required bool zh,
  }) {
    final cal = umPerPixel > 0.0;
    final lUnit = cal ? 'um' : 'px';
    final aUnit = cal ? 'um2' : 'px2';
    final spdUnit = cal ? 'um/s' : 'px/s';
    final pop = PopulationMetrologySummary.compute(
      boxes: detections,
      canvasWidth: canvasWidth,
      canvasHeight: canvasHeight,
      umPerPixel: umPerPixel,
      zh: zh,
      chamberDepthMm: chamberDepthMm,
    );

    final sb = StringBuffer();
    sb.writeln('Section,Key,Value,Unit');
    sb.writeln('Summary,Media,${_esc(mediaName)},-');
    sb.writeln('Summary,CanvasResolution,${canvasWidth}x$canvasHeight,px');
    sb.writeln('Summary,RawSensorWidth,$rawSensorWidth,px');
    sb.writeln('Summary,CalibrationProfile,${_esc(calibrationName)},-');
    sb.writeln('Summary,ScaleFactor,${cal ? umPerPixel.toStringAsFixed(6) : "uncalibrated"},um/px');
    sb.writeln('Summary,FOV_Area,${cal ? pop.fovAreaMm2.toStringAsFixed(6) : "0"},mm2');
    sb.writeln('Summary,SpecimenCount,${pop.count},count');
    sb.writeln('Summary,AreaDensity,${cal ? pop.densityPerMm2.toStringAsFixed(2) : "0"},count/mm2');
    if (chamberDepthMm > 0) {
      sb.writeln('Summary,ChamberDepth,${chamberDepthMm.toStringAsFixed(3)},mm');
      sb.writeln(
          'Summary,VolumeConcentration,${cal ? pop.cellsPerMl.toStringAsFixed(0) : "0"},cells/mL');
    }
    sb.writeln('Summary,BodyLength_D50,${pop.d50Length.toStringAsFixed(2)},$lUnit');
    sb.writeln('Summary,BodyLength_Mean,${pop.meanLength.toStringAsFixed(2)},$lUnit');
    sb.writeln('Summary,BodyLength_SD,${pop.stdLength.toStringAsFixed(2)},$lUnit');
    sb.writeln();

    sb.writeln('ID,Tool,PrimaryValue,PrimaryUnit,SecondaryValue,SecondaryUnit,TimestampSec,VerticesPx');
    for (final m in measurements) {
      final ev = m.evaluate(
        canvasWidth: canvasWidth,
        canvasHeight: canvasHeight,
        umPerPixel: umPerPixel,
        zh: zh,
      );
      final ptsStr = m.pointsNorm
          .map((pt) =>
              '(${(pt.dx * canvasWidth).toStringAsFixed(1)};${(pt.dy * canvasHeight).toStringAsFixed(1)})')
          .join(' ');
      sb.writeln([
        _esc(m.id),
        _esc(m.tool.csvTypeName(zh)),
        ev.primaryVal.toStringAsFixed(3),
        ev.primaryUnit.replaceAll('µ', 'u').replaceAll('²', '2'),
        ev.secondaryVal.toStringAsFixed(3),
        ev.secondaryUnit.replaceAll('µ', 'u').replaceAll('²', '2'),
        m.timestampSec.toStringAsFixed(2),
        _esc(ptsStr),
      ].join(','));
    }
    sb.writeln();

    sb.writeln(
      'TrackID,Species,Confidence,FeretMajor,FeretMinor,LengthUnit,AspectRatio,'
      'ProjectedArea,AreaUnit,Circularity,AngleDeg,Speed,MeanSpeed,SpeedUnit,'
      'PathLength,NetDisplacement,Linearity',
    );
    for (final b in detections) {
      final maj = cal
          ? (b.sizeUm > 0 ? b.sizeUm : b.majorPx * umPerPixel)
          : (b.majorPx > 0
              ? b.majorPx
              : math.max(
                  (b.x2Norm - b.x1Norm) * canvasWidth,
                  (b.y2Norm - b.y1Norm) * canvasHeight,
                ));
      final minW = cal
          ? (b.minorUm > 0 ? b.minorUm : b.minorPx * umPerPixel)
          : (b.minorPx > 0 ? b.minorPx : maj * 0.5);
      final area = cal
          ? (b.areaUm2 > 0 ? b.areaUm2 : b.areaPx2 * umPerPixel * umPerPixel)
          : b.areaPx2;
      final ar = minW > 1e-3 ? (maj / minW) : 1.0;
      final spd = cal ? b.speedUmS : b.speedPxS;
      final mSpd = cal ? b.meanSpeedUmS : b.meanSpeedPxS;
      final pLen = cal ? b.pathLenUm : b.pathLenPx;
      final nDisp = cal ? b.netDispUm : b.netDispPx;
      sb.writeln([
        '${b.trackId}',
        _esc(b.displayLabel(zh)),
        b.conf.toStringAsFixed(3),
        maj.toStringAsFixed(2),
        minW.toStringAsFixed(2),
        lUnit,
        ar.toStringAsFixed(2),
        area.toStringAsFixed(2),
        aUnit,
        b.circularity.toStringAsFixed(3),
        b.angleDeg.toStringAsFixed(1),
        spd.toStringAsFixed(2),
        mSpd.toStringAsFixed(2),
        spdUnit,
        pLen.toStringAsFixed(2),
        nDisp.toStringAsFixed(2),
        b.linearity.toStringAsFixed(3),
      ].join(','));
    }

    final bodyBytes = utf8.encode(sb.toString());
    final out = Uint8List(3 + bodyBytes.length);
    out[0] = 0xEF;
    out[1] = 0xBB;
    out[2] = 0xBF;
    out.setRange(3, out.length, bodyBytes);
    return out;
  }
}
