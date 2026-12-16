import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Monotone cubic sparkline with optional normal band.
class Sparkline extends StatelessWidget {
  const Sparkline({
    super.key,
    required this.values,
    required this.stroke,
    this.usualLow,
    this.usualHigh,
    this.width = 72,
    this.height = 36,
    this.empty = false,
    this.semanticsLabel = '24 hour trend against the normal range',
  });

  final List<double> values;
  final Color stroke;
  final double? usualLow;
  final double? usualHigh;
  final double width;
  final double height;
  final bool empty;
  final String semanticsLabel;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: semanticsLabel,
      child: CustomPaint(
        size: Size(width, height),
        painter: _SparklinePainter(
          values: values,
          stroke: stroke,
          usualLow: usualLow,
          usualHigh: usualHigh,
          empty: empty,
        ),
      ),
    );
  }
}

class _SparklinePainter extends CustomPainter {
  _SparklinePainter({
    required this.values,
    required this.stroke,
    required this.usualLow,
    required this.usualHigh,
    required this.empty,
  });

  final List<double> values;
  final Color stroke;
  final double? usualLow;
  final double? usualHigh;
  final bool empty;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;

    final bandLow = usualLow;
    final bandHigh = usualHigh;
    final data = values.where((v) => v.isFinite).toList();
    var minV = data.isEmpty ? 0.0 : data.reduce(math.min);
    var maxV = data.isEmpty ? 1.0 : data.reduce(math.max);
    if (bandLow != null && bandHigh != null) {
      minV = math.min(minV, bandLow);
      maxV = math.max(maxV, bandHigh);
    }
    if (maxV <= minV) maxV = minV + 1;

    double yFor(double v) {
      final t = (v - minV) / (maxV - minV);
      return size.height - t * size.height;
    }

    if (bandLow != null && bandHigh != null) {
      final top = yFor(bandHigh);
      final bottom = yFor(bandLow);
      final rect = RRect.fromRectAndRadius(
        Rect.fromLTRB(0, math.min(top, bottom), size.width, math.max(top, bottom)),
        const Radius.circular(4),
      );
      canvas.drawRRect(
        rect,
        Paint()..color = const Color(0xFF5B6178).withValues(alpha: empty ? 0.08 : 0.14),
      );
    }

    if (empty || data.length < 2) {
      final y = size.height * 0.55;
      final paint = Paint()
        ..color = const Color(0xFF9AA0B5)
        ..strokeWidth = 2
        ..style = PaintingStyle.stroke;
      const dash = 4.0;
      var x = 0.0;
      while (x < size.width) {
        canvas.drawLine(Offset(x, y), Offset(math.min(x + dash, size.width), y), paint);
        x += dash * 2;
      }
      return;
    }

    final dx = size.width / (data.length - 1);
    final pts = <Offset>[
      for (var i = 0; i < data.length; i++) Offset(i * dx, yFor(data[i])),
    ];

    final path = _monotoneCubic(pts);
    canvas.drawPath(
      path,
      Paint()
        ..color = stroke
        ..strokeWidth = 2.25
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );

    final last = pts.last;
    canvas.drawCircle(last, 3.5, Paint()..color = Colors.white);
    canvas.drawCircle(
      last,
      3.5,
      Paint()
        ..color = stroke
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
  }

  Path _monotoneCubic(List<Offset> pts) {
    final path = Path()..moveTo(pts.first.dx, pts.first.dy);
    if (pts.length == 2) {
      path.lineTo(pts.last.dx, pts.last.dy);
      return path;
    }
    for (var i = 0; i < pts.length - 1; i++) {
      final p0 = pts[i == 0 ? i : i - 1];
      final p1 = pts[i];
      final p2 = pts[i + 1];
      final p3 = pts[i + 2 < pts.length ? i + 2 : i + 1];
      final cp1 = Offset(p1.dx + (p2.dx - p0.dx) / 6, p1.dy + (p2.dy - p0.dy) / 6);
      final cp2 = Offset(p2.dx - (p3.dx - p1.dx) / 6, p2.dy - (p3.dy - p1.dy) / 6);
      path.cubicTo(cp1.dx, cp1.dy, cp2.dx, cp2.dy, p2.dx, p2.dy);
    }
    return path;
  }

  @override
  bool shouldRepaint(covariant _SparklinePainter oldDelegate) =>
      oldDelegate.values != values ||
      oldDelegate.stroke != stroke ||
      oldDelegate.usualLow != usualLow ||
      oldDelegate.usualHigh != usualHigh ||
      oldDelegate.empty != empty;
}
