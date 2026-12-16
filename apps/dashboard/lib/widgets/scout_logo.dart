import 'package:flutter/material.dart';

import '../config/brand.dart';
import '../theme/app_theme.dart';
import '../theme/scout_typography.dart';

/// Classic Scout mark colors (matches [web/favicon.svg]).
const _markBlue = Color(0xFF2563EB);
const _markPurple = Color(0xFF7C3AED);

/// Scout brand mark — icon + wordmark for sidebar, auth, and footer.
class ScoutLogo extends StatelessWidget {
  const ScoutLogo({
    super.key,
    this.compact = false,
    this.showTagline = false,
    this.iconSize = 40,
    this.onTap,
    this.onSidebar = false,
  });

  final bool compact;
  final bool showTagline;
  final double iconSize;
  final VoidCallback? onTap;
  final bool onSidebar;

  @override
  Widget build(BuildContext context) {
    final mark = _LogoMark(size: iconSize);
    final titleColor = AppTheme.text;
    final mutedColor = AppTheme.muted;
    final wordmark = compact
        ? null
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                Brand.shortName,
                style: TextStyle(
                  fontFamily: ScoutFonts.body,
                  fontFamilyFallback: ScoutFonts.fallback,
                  fontWeight: FontWeight.w800,
                  fontSize: 17,
                  color: titleColor,
                  height: 1.1,
                  letterSpacing: -0.3,
                ),
              ),
              Text(
                Brand.productLine,
                style: TextStyle(
                  fontFamily: ScoutFonts.body,
                  fontFamilyFallback: ScoutFonts.fallback,
                  fontSize: 11,
                  fontWeight: showTagline ? FontWeight.w600 : FontWeight.w500,
                  color: mutedColor,
                  height: 1.2,
                  letterSpacing: showTagline ? 0.6 : 0,
                ),
              ),
              if (showTagline) ...[
                const SizedBox(height: 4),
                Text(
                  Brand.slogan,
                  maxLines: 2,
                  style: TextStyle(
                    fontFamily: ScoutFonts.body,
                    fontFamilyFallback: ScoutFonts.fallback,
                    fontSize: 10,
                    color: mutedColor.withValues(alpha: 0.9),
                    height: 1.3,
                  ),
                ),
              ],
            ],
          );

    final row = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        mark,
        if (wordmark != null) ...[SizedBox(width: iconSize * 0.28), wordmark],
      ],
    );

    if (onTap == null) return row;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: row,
        ),
      ),
    );
  }
}

class _LogoMark extends StatelessWidget {
  const _LogoMark({required this.size});

  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(size * 0.25),
        boxShadow: [
          BoxShadow(
            color: _markBlue.withValues(alpha: 0.28),
            blurRadius: size * 0.35,
            offset: Offset(0, size * 0.08),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(size * 0.25),
        child: CustomPaint(
          size: Size.square(size),
          painter: const _ScoutMarkPainter(),
        ),
      ),
    );
  }
}

/// Paints the classic Scout radar mark (same geometry as favicon.svg).
class _ScoutMarkPainter extends CustomPainter {
  const _ScoutMarkPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 64;
    final rect = Offset.zero & size;
    final fill = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [_markBlue, _markPurple],
      ).createShader(rect);
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, Radius.circular(size.width * 0.25)),
      fill,
    );

    final stroke = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 2.5 * s;

    canvas.drawCircle(Offset(32 * s, 32 * s), 6 * s, stroke);

    final ray = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 2 * s;

    void rayLine(double x1, double y1, double x2, double y2) {
      canvas.drawLine(Offset(x1 * s, y1 * s), Offset(x2 * s, y2 * s), ray);
    }

    rayLine(32, 14, 32, 20);
    rayLine(32, 44, 32, 50);
    rayLine(14, 32, 20, 32);
    rayLine(44, 32, 50, 32);
    rayLine(19.5, 19.5, 23.7, 23.7);
    rayLine(40.3, 40.3, 44.5, 44.5);
    rayLine(19.5, 44.5, 23.7, 40.3);
    rayLine(40.3, 23.7, 44.5, 19.5);

    canvas.drawLine(
      Offset(32 * s, 32 * s),
      Offset(48 * s, 24 * s),
      stroke,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
