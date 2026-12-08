import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../theme/app_theme.dart';

/// Vector CustomPainter rendering the exact MyFi brand mark from the Stitch spec:
/// two rounded wireless arcs, an emerald `#10B981` live telemetry node, and a
/// minimalist geometric M base on a 64x64 coordinate grid.
class MyFiLogoMark extends StatelessWidget {
  const MyFiLogoMark({
    super.key,
    this.size = 56,
    this.strokeColor,
    this.nodeColor = AppTokens.batteryHealthy,
  });

  final double size;
  final Color? strokeColor;
  final Color nodeColor;

  @override
  Widget build(BuildContext context) {
    final effectiveStroke =
        strokeColor ?? ShadTheme.of(context).colorScheme.foreground;

    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _MyFiLogoMarkPainter(
          strokeColor: effectiveStroke,
          nodeColor: nodeColor,
        ),
      ),
    );
  }
}

class _MyFiLogoMarkPainter extends CustomPainter {
  const _MyFiLogoMarkPainter({
    required this.strokeColor,
    required this.nodeColor,
  });

  final Color strokeColor;
  final Color nodeColor;

  @override
  void paint(Canvas canvas, Size size) {
    final sx = size.width / 64.0;
    final sy = size.height / 64.0;
    canvas.save();
    canvas.scale(sx, sy);

    final arcPaint = Paint()
      ..color = strokeColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.75
      ..strokeCap = StrokeCap.round
      ..isAntiAlias = true;

    // Outer wireless arc: M16 22.5 C20.4 18.1 26 15.5 32 15.5 C38 15.5 43.6 18.1 48 22.5
    final outerArc = Path()
      ..moveTo(16, 22.5)
      ..cubicTo(20.4, 18.1, 26, 15.5, 32, 15.5)
      ..cubicTo(38, 15.5, 43.6, 18.1, 48, 22.5);
    canvas.drawPath(outerArc, arcPaint);

    // Inner wireless arc: M22.5 28.5 C25.1 25.9 28.4 24.5 32 24.5 C35.6 24.5 38.9 25.9 41.5 28.5
    final innerArc = Path()
      ..moveTo(22.5, 28.5)
      ..cubicTo(25.1, 25.9, 28.4, 24.5, 32, 24.5)
      ..cubicTo(35.6, 24.5, 38.9, 25.9, 41.5, 28.5);
    canvas.drawPath(innerArc, arcPaint);

    // Emerald live telemetry node: circle cx=32 cy=34 r=3.5
    final dotPaint = Paint()
      ..color = nodeColor
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;
    canvas.drawCircle(const Offset(32, 34), 3.5, dotPaint);

    // Minimalist geometric M base: M16 50 V33.5 L32 45.5 L48 33.5 V50
    final mPaint = Paint()
      ..color = strokeColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4.0
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;

    final mPath = Path()
      ..moveTo(16, 50)
      ..lineTo(16, 33.5)
      ..lineTo(32, 45.5)
      ..lineTo(48, 33.5)
      ..lineTo(48, 50);
    canvas.drawPath(mPath, mPaint);

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _MyFiLogoMarkPainter oldDelegate) =>
      oldDelegate.strokeColor != strokeColor ||
      oldDelegate.nodeColor != nodeColor;
}
