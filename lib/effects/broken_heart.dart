import 'dart:math';

import 'package:flutter/material.dart';

import 'particles.dart';

// A big heart that appears over a card, cracks, and shatters: the two halves
// tumble away, shards fly out, and little hearts rise out of the break. For
// hearts being broken.
class BrokenHeart extends StatefulWidget {
  final Offset center;
  // Width of the heart in pixels.
  final double size;

  const BrokenHeart({super.key, required this.center, required this.size});

  // Timeline, in seconds.
  static const popSeconds = 0.18;
  static const crackStart = 0.2;
  static const crackSeconds = 0.16;
  static const breakSeconds = 0.42;
  static const totalSeconds = 1.6;

  @override
  State<BrokenHeart> createState() => _BrokenHeartState();
}

class _BrokenHeartState extends State<BrokenHeart> with SingleTickerProviderStateMixin {
  late final AnimationController controller = AnimationController(
    vsync: this,
    duration: Duration(milliseconds: (BrokenHeart.totalSeconds * 1000).round()),
  )..forward();
  late final crack = _makeCrack(Random(), widget.size);

  // A jagged line from the notch at the top of the heart to its bottom point,
  // in the same coordinates as `heartPath`.
  static List<Offset> _makeCrack(Random rng, double size) {
    final s = size / 2;
    const segments = 6;
    final top = -s * 0.45;
    final bottom = s * 0.95;
    return [
      for (int i = 0; i <= segments; i++)
        Offset(
          (i == 0 || i == segments) ? 0 : (i.isEven ? -1 : 1) * s * (0.08 + rng.nextDouble() * 0.12),
          top + (bottom - top) * i / segments,
        ),
    ];
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(children: [
      Positioned.fill(
        child: CustomPaint(
          painter: _BrokenHeartPainter(
            animation: controller,
            center: widget.center,
            size: widget.size,
            crack: crack,
          ),
        ),
      ),
      Positioned.fill(
        child: ParticleField(
          spawn: (rng) => ParticleRecipes.heartShards(rng, widget.center, widget.size, crack,
              delay: BrokenHeart.breakSeconds),
        ),
      ),
    ]);
  }
}

class _BrokenHeartPainter extends CustomPainter {
  final Animation<double> animation;
  final Offset center;
  final double size;
  final List<Offset> crack;
  late final Path heart = heartPath(size);

  _BrokenHeartPainter({required this.animation, required this.center, required this.size, required this.crack})
      : super(repaint: animation);

  static const heartColor = Color(0xFFE53935);
  static const darkColor = Color(0xFF8E0000);

  void _drawHeart(Canvas canvas, double opacity) {
    final s = size / 2;
    final fill = Paint()
      ..shader = RadialGradient(
        center: const Alignment(-0.35, -0.45),
        radius: 0.9,
        colors: [
          const Color(0xFFFF8A80).withValues(alpha: opacity),
          heartColor.withValues(alpha: opacity),
          const Color(0xFFB71C1C).withValues(alpha: opacity),
        ],
        stops: const [0, 0.45, 1],
      ).createShader(Rect.fromCenter(center: Offset.zero, width: size, height: size));
    canvas.drawPath(heart, fill);
    canvas.drawPath(
      heart,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = max(1.5, s * 0.06)
        ..color = darkColor.withValues(alpha: opacity),
    );
  }

  Path _crackPath(int numPoints, double partial) {
    final path = Path()..moveTo(crack[0].dx, crack[0].dy);
    for (int i = 1; i < numPoints; i++) {
      path.lineTo(crack[i].dx, crack[i].dy);
    }
    if (numPoints < crack.length && partial > 0) {
      final end = Offset.lerp(crack[numPoints - 1], crack[numPoints], partial)!;
      path.lineTo(end.dx, end.dy);
    }
    return path;
  }

  // The area on one side of the crack, for clipping a half of the heart.
  Path _halfClip(int side) {
    final far = size * side.toDouble();
    final path = Path()..moveTo(crack[0].dx, crack[0].dy - size);
    for (final p in crack) {
      path.lineTo(p.dx, p.dy);
    }
    return path
      ..lineTo(crack.last.dx, crack.last.dy + size)
      ..lineTo(far, crack.last.dy + size)
      ..lineTo(far, crack[0].dy - size)
      ..close();
  }

  @override
  void paint(Canvas canvas, Size canvasSize) {
    final t = animation.value * BrokenHeart.totalSeconds;
    final s = size / 2;
    canvas.save();
    canvas.translate(center.dx, center.dy);

    if (t < BrokenHeart.breakSeconds) {
      // Pops in, then trembles as it cracks.
      final pop = Curves.easeOutBack.transform((t / BrokenHeart.popSeconds).clamp(0.0, 1.0));
      final tremble = ((t - BrokenHeart.crackStart) / (BrokenHeart.breakSeconds - BrokenHeart.crackStart))
          .clamp(0.0, 1.0);
      canvas.rotate(0.06 * tremble * sin(t * 70));
      canvas.scale(0.3 + 0.7 * pop);
      _drawHeart(canvas, min(1.0, t / 0.08));

      final crackFraction = ((t - BrokenHeart.crackStart) / BrokenHeart.crackSeconds).clamp(0.0, 1.0);
      if (crackFraction > 0) {
        final along = crackFraction * (crack.length - 1);
        final path = _crackPath(along.floor() + 1, along - along.floor());
        canvas.drawPath(
          path,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeJoin = StrokeJoin.miter
            ..strokeWidth = max(2.0, s * 0.09)
            ..color = Colors.white.withValues(alpha: 0.9),
        );
        canvas.drawPath(
          path,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeJoin = StrokeJoin.miter
            ..strokeWidth = max(1.0, s * 0.035)
            ..color = const Color(0xFF3E0000),
        );
      }
    } else {
      // The halves fly apart, spin and fall.
      final dt = t - BrokenHeart.breakSeconds;
      // Fading quickly while shrinking, since a translucent red over the
      // green table looks brown.
      final fade = ((dt - 0.45) / 0.25).clamp(0.0, 1.0);
      final opacity = 1 - fade * fade;
      if (opacity > 0) {
        for (final side in const [-1, 1]) {
          canvas.save();
          final offset = Offset(side * s * 2.2 * dt, -s * 1.6 * dt + 0.5 * s * 9 * dt * dt);
          final pivot = Offset(side * s * 0.4, s * 0.1);
          canvas.translate(offset.dx + pivot.dx, offset.dy + pivot.dy);
          canvas.rotate(side * 1.3 * dt);
          canvas.scale(1 - 0.5 * fade);
          canvas.translate(-pivot.dx, -pivot.dy);
          canvas.clipPath(_halfClip(side));
          _drawHeart(canvas, opacity);
          canvas.restore();
        }
      }
      // A ring bursting out from where it broke.
      final flash = (1 - dt / 0.3).clamp(0.0, 1.0);
      if (flash > 0) {
        canvas.drawCircle(
          Offset(0, s * 0.2),
          s * (0.3 + 1.2 * (1 - flash * flash)),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = max(1.5, s * 0.12 * flash)
            ..color = Colors.white.withValues(alpha: 0.8 * flash),
        );
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _BrokenHeartPainter oldDelegate) =>
      oldDelegate.center != center || oldDelegate.size != size || oldDelegate.crack != crack;
}
