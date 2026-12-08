import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

// A small particle system for visual effects: confetti, sparks, smoke, etc.
// Particles are simulated with simple physics and drawn by a CustomPainter.

enum ParticleShape {
  circle,
  // A rectangle that flips as it rotates, like a piece of paper.
  confetti,
  star,
  heart,
  // A streak along the direction of travel.
  spark,
  // A soft circle that grows as it ages.
  smoke,
  feather,
  // A text character such as ♠, drawn with `glyph`.
  glyph,
  // A ring that expands from its position.
  ring,
  // A sharp triangular fragment that tumbles, like broken glass.
  shard,
}

class Particle {
  Offset position;
  Offset velocity;
  // Added to the velocity every second, e.g. gravity.
  final Offset acceleration;
  // Fraction of the velocity lost every second.
  final double drag;
  final double size;
  final Color color;
  final ParticleShape shape;
  double rotation;
  // Radians per second.
  final double spin;
  // Seconds.
  final double lifetime;
  // Seconds before the particle appears.
  double delay;
  // Size multiplier change per second, e.g. for expanding smoke.
  final double growth;
  // Sideways oscillation in pixels and in cycles per second, for falling
  // confetti and feathers.
  final double sway;
  final double swayFrequency;
  final double phase;
  // Whether the size pulses, for twinkling stars.
  final bool twinkle;
  final String? glyph;
  // Fraction of the lifetime at which the particle starts fading out.
  final double fadeStart;
  double age = 0;

  Particle({
    required this.position,
    this.velocity = Offset.zero,
    this.acceleration = Offset.zero,
    this.drag = 0,
    required this.size,
    required this.color,
    required this.shape,
    this.rotation = 0,
    this.spin = 0,
    required this.lifetime,
    this.delay = 0,
    this.growth = 0,
    this.sway = 0,
    this.swayFrequency = 0,
    this.phase = 0,
    this.twinkle = false,
    this.glyph,
    this.fadeStart = 0.6,
  });

  bool get isVisible => delay <= 0 && age < lifetime;
  bool get isDead => age >= lifetime;
  double get lifeFraction => (age / lifetime).clamp(0.0, 1.0);

  void advance(double dt) {
    if (delay > 0) {
      delay -= dt;
      if (delay > 0) {
        return;
      }
      dt = -delay;
      delay = 0;
    }
    age += dt;
    velocity += acceleration * dt;
    if (drag > 0) {
      velocity *= max(0.0, 1 - drag * dt);
    }
    position += velocity * dt;
    rotation += spin * dt;
  }

  double get opacity {
    final f = lifeFraction;
    // Quick fade in so particles don't pop.
    final fadeIn = min(1.0, age / 0.08);
    if (f < fadeStart) {
      return fadeIn;
    }
    return fadeIn * (1 - (f - fadeStart) / (1 - fadeStart)).clamp(0.0, 1.0);
  }

  double get currentSize {
    var s = size * (1 + growth * age);
    if (twinkle) {
      s *= 0.6 + 0.4 * sin(age * 9 + phase).abs();
    }
    return max(0, s);
  }

  Offset get drawPosition {
    if (sway == 0) {
      return position;
    }
    return position.translate(sway * sin(2 * pi * swayFrequency * age + phase), 0);
  }
}

// Called every frame to add particles, for effects that keep going such as
// sparkles around a mood bubble. `dt` is the time since the last frame.
typedef ParticleEmitter = Iterable<Particle> Function(double dt, Random rng);

// Draws and animates particles. Particles that are passed in are animated
// until they die, after which `onComplete` is called. If `emitter` is set,
// the field keeps running and adding its particles until it's removed.
class ParticleField extends StatefulWidget {
  final List<Particle> Function(Random rng)? spawn;
  final ParticleEmitter? emitter;
  final void Function()? onComplete;

  const ParticleField({super.key, this.spawn, this.emitter, this.onComplete});

  @override
  State<ParticleField> createState() => _ParticleFieldState();
}

class _ParticleFieldState extends State<ParticleField> with SingleTickerProviderStateMixin {
  final rng = Random();
  final List<Particle> particles = [];
  final repaint = ValueNotifier<int>(0);
  late final Ticker ticker;
  Duration lastElapsed = Duration.zero;
  bool completed = false;

  @override
  void initState() {
    super.initState();
    particles.addAll(widget.spawn?.call(rng) ?? const []);
    ticker = createTicker(_tick)..start();
  }

  void _tick(Duration elapsed) {
    // Clamp so a dropped frame doesn't make particles jump.
    final dt = min(0.05, (elapsed - lastElapsed).inMicroseconds / 1e6);
    lastElapsed = elapsed;
    final emitter = widget.emitter;
    if (emitter != null) {
      particles.addAll(emitter(dt, rng));
    }
    for (final p in particles) {
      p.advance(dt);
    }
    particles.removeWhere((p) => p.isDead);
    repaint.value++;
    if (particles.isEmpty && emitter == null && !completed) {
      completed = true;
      ticker.stop();
      widget.onComplete?.call();
    }
  }

  @override
  void dispose() {
    ticker.dispose();
    repaint.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(child: RepaintBoundary(child: CustomPaint(
      size: Size.infinite,
      painter: _ParticlePainter(particles, repaint),
    )));
  }
}

class _ParticlePainter extends CustomPainter {
  final List<Particle> particles;
  final _paint = Paint();
  static final _glyphCache = <(String, int, int), TextPainter>{};

  _ParticlePainter(this.particles, Listenable repaint) : super(repaint: repaint);

  @override
  void paint(Canvas canvas, Size size) {
    for (final p in particles) {
      if (!p.isVisible) {
        continue;
      }
      final opacity = p.opacity;
      if (opacity <= 0) {
        continue;
      }
      final color = p.color.withValues(alpha: p.color.a * opacity);
      _paint
        ..color = color
        ..style = PaintingStyle.fill
        ..strokeWidth = 0
        ..shader = null
        ..maskFilter = null;
      final s = p.currentSize;
      final pos = p.drawPosition;
      switch (p.shape) {
        case ParticleShape.circle:
          canvas.drawCircle(pos, s / 2, _paint);
        case ParticleShape.smoke:
          _paint.shader = ui.Gradient.radial(pos, s / 2, [color, color.withValues(alpha: 0)]);
          canvas.drawCircle(pos, s / 2, _paint);
        case ParticleShape.ring:
          _paint
            ..style = PaintingStyle.stroke
            ..strokeWidth = max(1.0, p.size * 0.08 * (1 - p.lifeFraction));
          canvas.drawCircle(pos, s / 2, _paint);
        case ParticleShape.spark:
          _drawSpark(canvas, p, pos, s, color);
        case ParticleShape.confetti:
          canvas.save();
          canvas.translate(pos.dx, pos.dy);
          canvas.rotate(p.rotation);
          // Flipping makes the piece look like it's tumbling in 3D.
          canvas.scale(1, cos(p.rotation * 2.3 + p.phase));
          canvas.drawRect(Rect.fromCenter(center: Offset.zero, width: s, height: s * 0.55), _paint);
          canvas.restore();
        case ParticleShape.shard:
          canvas.save();
          canvas.translate(pos.dx, pos.dy);
          canvas.rotate(p.rotation);
          canvas.scale(1, cos(p.rotation * 1.7 + p.phase));
          canvas.drawPath(
            Path()
              ..moveTo(-s / 2, -s * 0.2)
              ..lineTo(s / 2, -s * 0.05)
              ..lineTo(-s * 0.1, s * 0.3)
              ..close(),
            _paint,
          );
          canvas.restore();
        case ParticleShape.star:
          canvas.save();
          canvas.translate(pos.dx, pos.dy);
          canvas.rotate(p.rotation);
          canvas.drawPath(starPath(s / 2), _paint);
          canvas.restore();
        case ParticleShape.heart:
          canvas.save();
          canvas.translate(pos.dx, pos.dy);
          canvas.rotate(p.rotation);
          canvas.drawPath(heartPath(s), _paint);
          canvas.restore();
        case ParticleShape.feather:
          _drawFeather(canvas, p, pos, s, color);
        case ParticleShape.glyph:
          final tp = _glyphPainter(p.glyph ?? "*", p.color, s);
          canvas.saveLayer(null, Paint()..color = Color.fromRGBO(0, 0, 0, opacity));
          canvas.translate(pos.dx, pos.dy);
          canvas.rotate(p.rotation);
          tp.paint(canvas, Offset(-tp.width / 2, -tp.height / 2));
          canvas.restore();
      }
    }
  }

  void _drawSpark(Canvas canvas, Particle p, Offset pos, double s, Color color) {
    final speed = p.velocity.distance;
    final dir = speed > 0 ? p.velocity / speed : const Offset(1, 0);
    final length = s * (0.6 + min(2.5, speed / 250));
    final tail = pos - dir * length;
    _paint
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = s * 0.45
      ..color = color.withValues(alpha: color.a * 0.35);
    canvas.drawLine(tail, pos, _paint);
    _paint
      ..strokeWidth = s * 0.18
      ..color = Color.lerp(color, Colors.white, 0.6)!.withValues(alpha: color.a);
    canvas.drawLine(tail, pos, _paint);
  }

  void _drawFeather(Canvas canvas, Particle p, Offset pos, double s, Color color) {
    canvas.save();
    canvas.translate(pos.dx, pos.dy);
    // Rocking back and forth as it drifts down.
    canvas.rotate(p.rotation + 0.5 * sin(2 * pi * p.swayFrequency * p.age + p.phase));
    final vane = Path()
      ..moveTo(0, -s / 2)
      ..quadraticBezierTo(s * 0.22, -s * 0.1, s * 0.05, s * 0.35)
      ..lineTo(-s * 0.05, s * 0.35)
      ..quadraticBezierTo(-s * 0.22, -s * 0.1, 0, -s / 2)
      ..close();
    canvas.drawPath(vane, _paint);
    _paint
      ..style = PaintingStyle.stroke
      ..strokeWidth = max(0.8, s * 0.03)
      ..color = Color.lerp(color, Colors.white, 0.45)!.withValues(alpha: color.a);
    canvas.drawLine(Offset(0, -s * 0.45), Offset(0, s / 2), _paint);
    canvas.restore();
  }

  TextPainter _glyphPainter(String glyph, Color color, double size) {
    // Bucket the size so that growing glyphs don't create a painter per frame.
    final key = (glyph, color.toARGB32(), size.round());
    return _glyphCache.putIfAbsent(key, () {
      if (_glyphCache.length > 200) {
        _glyphCache.clear();
      }
      return TextPainter(
        text: TextSpan(text: glyph, style: TextStyle(fontSize: size.roundToDouble(), color: color, height: 1)),
        textDirection: TextDirection.ltr,
      )..layout();
    });
  }

  @override
  bool shouldRepaint(covariant _ParticlePainter oldDelegate) => oldDelegate.particles != particles;
}

Path starPath(double radius, {int points = 5, double innerFraction = 0.45}) {
  final path = Path();
  for (int i = 0; i < points * 2; i++) {
    final r = i.isEven ? radius : radius * innerFraction;
    final angle = -pi / 2 + i * pi / points;
    final pt = Offset(r * cos(angle), r * sin(angle));
    if (i == 0) {
      path.moveTo(pt.dx, pt.dy);
    } else {
      path.lineTo(pt.dx, pt.dy);
    }
  }
  return path..close();
}

// A heart about `size` wide, centered on the origin.
Path heartPath(double size) {
  final s = size / 2;
  return Path()
    ..moveTo(0, s * 0.95)
    ..cubicTo(-s * 1.25, s * 0.1, -s * 0.95, -s * 1.05, 0, -s * 0.45)
    ..cubicTo(s * 0.95, -s * 1.05, s * 1.25, s * 0.1, 0, s * 0.95)
    ..close();
}

// Bright colors for confetti and fireworks.
const festiveColors = [
  Color(0xFFE53935),
  Color(0xFFFFB300),
  Color(0xFFFDD835),
  Color(0xFF43A047),
  Color(0xFF1E88E5),
  Color(0xFF8E24AA),
  Color(0xFFEC407A),
  Color(0xFF00ACC1),
];

T _pick<T>(Random rng, List<T> xs) => xs[rng.nextInt(xs.length)];

double _between(Random rng, double lo, double hi) => lo + rng.nextDouble() * (hi - lo);

Offset _polar(double speed, double angle) => Offset(cos(angle) * speed, sin(angle) * speed);

// Particle recipes. `scale` is a typical card or element size in pixels, so
// that effects look similar on phones and tablets.
class ParticleRecipes {
  // Sparks flying out from a card that trumped the trick.
  static List<Particle> trumpSparks(Random rng, Offset center, double scale) {
    final colors = [const Color(0xFFFFD54F), const Color(0xFFFFF59D), const Color(0xFFFFA726), Colors.white];
    return [
      Particle(
        position: center,
        size: scale,
        growth: 1.6,
        color: const Color(0xCCFFE082),
        shape: ParticleShape.ring,
        lifetime: 0.45,
        fadeStart: 0.2,
      ),
      for (int i = 0; i < 28; i++)
        Particle(
          position: center,
          velocity: _polar(_between(rng, 2.5, 7) * scale, rng.nextDouble() * 2 * pi),
          acceleration: Offset(0, scale * 3),
          drag: 2.5,
          size: _between(rng, 0.06, 0.11) * scale,
          color: _pick(rng, colors),
          shape: ParticleShape.spark,
          lifetime: _between(rng, 0.35, 0.7),
        ),
      for (int i = 0; i < 6; i++)
        Particle(
          position: center + _polar(_between(rng, 0, 0.5) * scale, rng.nextDouble() * 2 * pi),
          size: _between(rng, 0.15, 0.25) * scale,
          color: Colors.white,
          shape: ParticleShape.star,
          twinkle: true,
          phase: rng.nextDouble() * pi,
          lifetime: _between(rng, 0.4, 0.7),
          delay: _between(rng, 0, 0.15),
        ),
    ];
  }

  // Dark smoke and spades rising from the queen of spades.
  static List<Particle> ominousSmoke(Random rng, Offset center, double scale) {
    return [
      Particle(
        position: center,
        size: scale,
        growth: 1.2,
        color: const Color(0xAA4A148C),
        shape: ParticleShape.ring,
        lifetime: 0.6,
        fadeStart: 0.1,
      ),
      for (int i = 0; i < 16; i++)
        Particle(
          position: center + Offset(_between(rng, -0.4, 0.4) * scale, _between(rng, -0.3, 0.5) * scale),
          velocity: Offset(_between(rng, -0.3, 0.3) * scale, _between(rng, -1.2, -0.5) * scale),
          size: _between(rng, 0.35, 0.6) * scale,
          growth: 1.4,
          color: _pick(rng, const [Color(0xDD311B92), Color(0xCC212121), Color(0xDD6A1B9A)]),
          shape: ParticleShape.smoke,
          lifetime: _between(rng, 0.9, 1.5),
          delay: _between(rng, 0, 0.25),
          fadeStart: 0.3,
        ),
      for (int i = 0; i < 5; i++)
        Particle(
          position: center + Offset(_between(rng, -0.4, 0.4) * scale, 0),
          velocity: Offset(_between(rng, -0.2, 0.2) * scale, _between(rng, -1.4, -0.8) * scale),
          size: _between(rng, 0.25, 0.4) * scale,
          color: const Color(0xFF1A0033),
          shape: ParticleShape.glyph,
          glyph: "♠",
          spin: _between(rng, -1, 1),
          sway: scale * 0.08,
          swayFrequency: 1.2,
          phase: rng.nextDouble() * 2 * pi,
          lifetime: _between(rng, 1.0, 1.4),
          delay: _between(rng, 0.05, 0.35),
          fadeStart: 0.4,
        ),
    ];
  }

  // Little hearts floating up, for hearts being broken or petting a cat.
  static List<Particle> floatingHearts(Random rng, Offset center, double scale, {int count = 8}) {
    final colors = [const Color(0xFFE91E63), const Color(0xFFF06292), const Color(0xFFFF5252), const Color(0xFFF48FB1)];
    return [
      for (int i = 0; i < count; i++)
        Particle(
          position: center + Offset(_between(rng, -0.4, 0.4) * scale, _between(rng, -0.1, 0.2) * scale),
          velocity: Offset(_between(rng, -0.25, 0.25) * scale, _between(rng, -1.6, -0.9) * scale),
          size: _between(rng, 0.18, 0.32) * scale,
          color: _pick(rng, colors),
          shape: ParticleShape.heart,
          rotation: _between(rng, -0.3, 0.3),
          sway: scale * 0.1,
          swayFrequency: _between(rng, 0.8, 1.4),
          phase: rng.nextDouble() * 2 * pi,
          lifetime: _between(rng, 0.9, 1.4),
          delay: _between(rng, 0, 0.3),
          fadeStart: 0.5,
        ),
    ];
  }

  // Shards flying out of a heart that broke along `crack` (relative to
  // `center`), and little hearts rising out of the break, after `delay`
  // seconds. `size` is the width of the heart.
  static List<Particle> heartShards(Random rng, Offset center, double size, List<Offset> crack, {double delay = 0}) {
    final colors = [const Color(0xFFE53935), const Color(0xFFB71C1C), const Color(0xFFFF8A80), Colors.white];
    final hearts = floatingHearts(rng, center + crack[crack.length ~/ 2], size * 0.9, count: 10);
    for (final h in hearts) {
      h.delay += delay + 0.05;
    }
    return [
      for (int i = 0; i < 22; i++)
        Particle(
          position: center + _pick(rng, crack),
          velocity: _polar(_between(rng, 1.2, 3.2) * size, _between(rng, -pi * 0.95, -pi * 0.05)),
          acceleration: Offset(0, size * 6),
          drag: 1.2,
          size: _between(rng, 0.06, 0.14) * size,
          color: _pick(rng, colors),
          shape: ParticleShape.shard,
          rotation: rng.nextDouble() * 2 * pi,
          spin: _between(rng, -14, 14),
          phase: rng.nextDouble() * 2 * pi,
          lifetime: _between(rng, 0.6, 1.0),
          delay: delay,
          fadeStart: 0.5,
        ),
      ...hearts,
    ];
  }

  // Gold twinkles, for valuable cards like the J♦ or a joker.
  static List<Particle> goldSparkle(Random rng, Offset center, double scale, {bool rainbow = false}) {
    final gold = [const Color(0xFFFFD700), const Color(0xFFFFF176), const Color(0xFFFFECB3), Colors.white];
    return [
      for (int i = 0; i < 18; i++)
        Particle(
          position: center + _polar(_between(rng, 0, 0.6) * scale, rng.nextDouble() * 2 * pi),
          velocity: _polar(_between(rng, 0.3, 1.2) * scale, rng.nextDouble() * 2 * pi),
          drag: 1.5,
          size: _between(rng, 0.12, 0.26) * scale,
          color: rainbow ? _pick(rng, festiveColors) : _pick(rng, gold),
          shape: ParticleShape.star,
          spin: _between(rng, -2, 2),
          twinkle: true,
          phase: rng.nextDouble() * pi,
          lifetime: _between(rng, 0.6, 1.1),
          delay: _between(rng, 0, 0.3),
        ),
    ];
  }

  // Black feathers drifting down, for the Rook card.
  static List<Particle> feathers(Random rng, Offset center, double scale) {
    return [
      for (int i = 0; i < 9; i++)
        Particle(
          position: center + Offset(_between(rng, -0.3, 0.3) * scale, _between(rng, -0.3, 0.1) * scale),
          velocity: Offset(_between(rng, -1.2, 1.2) * scale, _between(rng, -1.4, -0.6) * scale),
          acceleration: Offset(0, scale * 1.6),
          drag: 2.2,
          size: _between(rng, 0.35, 0.55) * scale,
          color: _pick(rng, const [Color(0xFF212121), Color(0xFF37474F), Color(0xFF263238)]),
          shape: ParticleShape.feather,
          rotation: _between(rng, -1, 1),
          sway: scale * 0.18,
          swayFrequency: _between(rng, 0.7, 1.1),
          phase: rng.nextDouble() * 2 * pi,
          lifetime: _between(rng, 1.4, 2.0),
          fadeStart: 0.55,
        ),
    ];
  }

  // Confetti falling from the top of the screen and shot from cannons in the
  // bottom corners.
  static List<Particle> confetti(Random rng, Size area, {int count = 300}) {
    final scale = area.shortestSide;
    final gravity = scale * 0.9;
    const cannonDrag = 1.6;
    final particles = <Particle>[];
    for (int i = 0; i < count; i++) {
      final fromCannon = i % 3 != 0;
      final left = i.isEven;
      final Offset position;
      final Offset velocity;
      if (fromCannon) {
        position = Offset(left ? 0 : area.width, area.height);
        // Aim for heights that average halfway up the screen, whatever its
        // aspect ratio, and spread sideways in proportion to the width.
        final height = _between(rng, 0.3, 0.7) * area.height;
        final vy = -_launchSpeedForHeight(height, gravity, cannonDrag);
        final vx = _between(rng, 0.15, 0.6) * area.width * cannonDrag;
        velocity = Offset(left ? vx : -vx, vy);
      } else {
        position = Offset(rng.nextDouble() * area.width, -scale * 0.05);
        velocity = Offset(_between(rng, -0.05, 0.05) * scale, _between(rng, 0.1, 0.3) * scale);
      }
      particles.add(Particle(
        position: position,
        velocity: velocity,
        acceleration: Offset(0, gravity),
        drag: fromCannon ? cannonDrag : 0.6,
        size: _between(rng, 0.018, 0.03) * scale,
        color: _pick(rng, festiveColors),
        shape: (i % 7 == 0) ? ParticleShape.star : ParticleShape.confetti,
        rotation: rng.nextDouble() * 2 * pi,
        spin: _between(rng, -6, 6),
        sway: scale * 0.015,
        swayFrequency: _between(rng, 0.5, 1.2),
        phase: rng.nextDouble() * 2 * pi,
        lifetime: _between(rng, 2.6, 3.6),
        delay: fromCannon ? _between(rng, 0, 0.5) : _between(rng, 0, 1.2),
        fadeStart: 0.75,
      ));
    }
    return particles;
  }

  // The upward speed that makes a particle with this gravity and drag rise to
  // `height`. With drag k the peak is v/k - (g/k²)·ln(1 + kv/g), which has no
  // closed form inverse, so this does a binary search.
  static double _launchSpeedForHeight(double height, double gravity, double drag) {
    double peak(double v) => v / drag - gravity / (drag * drag) * log(1 + drag * v / gravity);
    double lo = 0;
    double hi = sqrt(2 * gravity * height) + drag * height;
    while (peak(hi) < height) {
      hi *= 2;
    }
    for (int i = 0; i < 40; i++) {
      final mid = (lo + hi) / 2;
      if (peak(mid) < height) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    return (lo + hi) / 2;
  }

  // Twinkling stars across the screen and a few shooting stars.
  static List<Particle> starryNight(Random rng, Size area) {
    final scale = area.shortestSide;
    final starColors = [Colors.white, const Color(0xFFFFF9C4), const Color(0xFFB3E5FC), const Color(0xFFFFE082)];
    return [
      for (int i = 0; i < 45; i++)
        Particle(
          position: Offset(rng.nextDouble() * area.width, rng.nextDouble() * area.height * 0.85),
          size: _between(rng, 0.015, 0.04) * scale,
          color: _pick(rng, starColors),
          shape: ParticleShape.star,
          twinkle: true,
          phase: rng.nextDouble() * pi,
          spin: _between(rng, -0.5, 0.5),
          lifetime: _between(rng, 1.8, 3.0),
          delay: _between(rng, 0, 0.8),
          fadeStart: 0.6,
        ),
      for (int i = 0; i < 4; i++)
        Particle(
          position: Offset(_between(rng, 0.1, 0.7) * area.width, _between(rng, 0, 0.3) * area.height),
          velocity: _polar(_between(rng, 0.9, 1.3) * scale, _between(rng, 0.35, 0.6)),
          size: 0.03 * scale,
          color: Colors.white,
          shape: ParticleShape.spark,
          lifetime: 0.7,
          delay: 0.3 + i * 0.55 + rng.nextDouble() * 0.2,
          fadeStart: 0.5,
        ),
    ];
  }

  // A sequence of fireworks bursting at random places.
  static List<Particle> fireworks(Random rng, Size area, {int bursts = 6}) {
    final scale = area.shortestSide;
    final particles = <Particle>[];
    for (int b = 0; b < bursts; b++) {
      final center = Offset(_between(rng, 0.15, 0.85) * area.width, _between(rng, 0.12, 0.5) * area.height);
      final burstDelay = b * 0.35 + rng.nextDouble() * 0.15;
      final color = _pick(rng, festiveColors);
      const launchTime = 0.35;
      // The rocket going up.
      final launchStart = Offset(center.dx + _between(rng, -0.05, 0.05) * scale, area.height);
      particles.add(Particle(
        position: launchStart,
        velocity: (center - launchStart) / launchTime,
        size: 0.012 * scale,
        color: const Color(0xFFFFE0B2),
        shape: ParticleShape.spark,
        lifetime: launchTime,
        delay: burstDelay,
        fadeStart: 0.9,
      ));
      particles.add(Particle(
        position: center,
        size: 0.12 * scale,
        growth: 3,
        color: color.withValues(alpha: 0.6),
        shape: ParticleShape.ring,
        lifetime: 0.5,
        delay: burstDelay + launchTime,
        fadeStart: 0.1,
      ));
      const n = 36;
      for (int i = 0; i < n; i++) {
        final angle = 2 * pi * i / n + rng.nextDouble() * 0.1;
        particles.add(Particle(
          position: center,
          velocity: _polar(_between(rng, 0.45, 0.6) * scale, angle),
          acceleration: Offset(0, scale * 0.35),
          drag: 1.4,
          size: 0.02 * scale,
          color: (i % 4 == 0) ? Colors.white : color,
          shape: ParticleShape.spark,
          lifetime: _between(rng, 1.0, 1.4),
          delay: burstDelay + launchTime,
          fadeStart: 0.5,
        ));
      }
    }
    return particles;
  }
}
