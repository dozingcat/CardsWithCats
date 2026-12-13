import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../cards/card.dart';
import '../cards/trick.dart';
import '../common_ui.dart';
import '../soundeffects.dart';
import 'broken_heart.dart';
import 'particles.dart';

export 'broken_heart.dart';
export 'particles.dart';

// Draws an effect. `layout` is the current game layout, so effects can find
// where cards and players are even if the display size changes.
typedef EffectBuilder = Widget Function(BuildContext context, Layout layout);

class _ActiveEffect {
  final int id;
  final EffectBuilder builder;
  _ActiveEffect(this.id, this.builder);
}

// Visual effects that are drawn above the game, such as particle bursts on
// cards and celebrations for big events. Owned by the top level of the app
// and provided to the games through `Effects`. Games request effects with
// methods like `cardBurst` and `celebrate`; `EffectsOverlay` draws them.
class EffectsController extends ChangeNotifier {
  bool _enabled;
  final List<_ActiveEffect> _active = [];
  final Set<Timer> _timers = {};
  int _nextId = 0;

  EffectsController({bool enabled = true}) : _enabled = enabled;

  bool get enabled => _enabled;
  set enabled(bool value) {
    if (value != _enabled) {
      _enabled = value;
      if (!value) {
        clear();
      }
      notifyListeners();
    }
  }

  List<EffectBuilder> get activeEffects => [for (final e in _active) e.builder];

  void _after(Duration delay, void Function() fn) {
    if (delay <= Duration.zero) {
      fn();
      return;
    }
    late final Timer timer;
    // Effects are drawn with tickers, which slow down along with
    // `timeDilation` (as with the debug panel's speed control), so their
    // timers should too.
    timer = Timer(delay * timeDilation, () {
      _timers.remove(timer);
      fn();
    });
    _timers.add(timer);
  }

  // Plays sounds for effects. Set by the app to its sound player; null in
  // most tests.
  void Function(EffectSound sound)? onSound;

  // Plays a sound after `delay`, if effects are enabled. Pending sounds are
  // cancelled by `clear`, like effects.
  void playSound(EffectSound sound, {Duration delay = Duration.zero}) {
    if (!enabled) {
      return;
    }
    _after(delay, () => onSound?.call(sound));
  }

  // Runs `fn` after `delay`, scaled by `timeDilation` like the effects, unless
  // cancelled by `clear`. For things that should wait for an effect to end.
  void runAfter(Duration delay, void Function() fn) => _after(delay, fn);

  // Shows the effect after `delay`, for `duration`.
  void add(EffectBuilder builder, {required Duration duration, Duration delay = Duration.zero}) {
    if (!enabled) {
      return;
    }
    _after(delay, () {
      final effect = _ActiveEffect(_nextId++, builder);
      _active.add(effect);
      notifyListeners();
      _after(duration, () {
        _active.remove(effect);
        notifyListeners();
      });
    });
  }

  // Removes all effects, including ones that haven't started yet.
  void clear() {
    for (final t in _timers) {
      t.cancel();
    }
    _timers.clear();
    if (_active.isNotEmpty) {
      _active.clear();
      notifyListeners();
    }
  }

  void particles(List<Particle> Function(Random rng, Layout layout) spawn,
      {Duration duration = const Duration(seconds: 3), Duration delay = Duration.zero}) {
    add((context, layout) => ParticleField(spawn: (rng) => spawn(rng, layout)),
        duration: duration, delay: delay);
  }

  // For testing effects with the debug panel: the effect to show on the next
  // trick card, regardless of what it is.
  CardEffect? _forcedCardEffect;
  CardEffect? get forcedCardEffect => _forcedCardEffect;
  set forcedCardEffect(CardEffect? effect) {
    _forcedCardEffect = effect;
    notifyListeners();
  }

  ({int displayIndex, CardEffect effect})? _lastCardBurst;
  bool get canReplayCardBurst => _lastCardBurst != null;

  // Games call this before choosing the effect for a trick card. If an effect
  // was forced from the debug panel, shows it and returns true, and the game
  // should skip its own effect.
  bool burstForcedCardEffect(int displayIndex) {
    final forced = _forcedCardEffect;
    if (forced == null || !enabled) {
      return false;
    }
    _forcedCardEffect = null;
    cardBurst(displayIndex, forced);
    return true;
  }

  // Shows the most recent card effect again, in the same place.
  void replayLastCardBurst() {
    final last = _lastCardBurst;
    if (last != null) {
      cardBurst(last.displayIndex, last.effect);
    }
  }

  // How long after a card effect starts the next AI player waits, on top of
  // their usual delay, so the next card doesn't land while the effect is still
  // going.
  static const pauseAfterCardEffect = Duration(milliseconds: 500);
  final _sinceCardBurst = Stopwatch();
  Duration _cardBurstPause = Duration.zero;

  // Games add this to the delay before an AI player plays a card: what's left
  // of `pauseAfterCardEffect` since the last card effect started, or 0 if
  // there hasn't been one recently.
  int get cardEffectPauseMillis {
    if (!_sinceCardBurst.isRunning) {
      return 0;
    }
    return max(0, _cardBurstPause.inMilliseconds - _sinceCardBurst.elapsedMilliseconds);
  }

  // A burst of particles on the trick card played by the player who is drawn
  // at `displayIndex`.
  void cardBurst(int displayIndex, CardEffect effect, {Duration delay = Duration.zero}) {
    if (enabled) {
      _lastCardBurst = (displayIndex: displayIndex, effect: effect);
      // Scaled like the effects themselves when they're slowed down.
      _cardBurstPause = (delay + pauseAfterCardEffect) * timeDilation;
      _sinceCardBurst
        ..reset()
        ..start();
    }
    final sound = switch (effect) {
      CardEffect.trumped => EffectSound.trump,
      CardEffect.ominous => EffectSound.queenOfSpades,
      CardEffect.hearts => EffectSound.heartsBroken,
      CardEffect.gold || CardEffect.rainbow => EffectSound.celebration,
      // Not currently used by any game; may be for a special Rook card.
      CardEffect.feathers => null,
    };
    if (sound != null) {
      // The breaking sound is timed to when the heart shatters.
      final soundDelay = effect == CardEffect.hearts
          ? delay + Duration(milliseconds: (BrokenHeart.breakSeconds * 1000).round())
          : delay;
      playSound(sound, delay: soundDelay);
    }
    if (effect == CardEffect.hearts) {
      add((context, layout) {
        final rect = layout.trickCardAreaForPlayer(displayIndex);
        return BrokenHeart(center: rect.center, size: rect.width * 1.1);
      }, duration: const Duration(milliseconds: 2400), delay: delay);
      return;
    }
    particles((rng, layout) {
      final rect = layout.trickCardAreaForPlayer(displayIndex);
      final scale = rect.width;
      return switch (effect) {
        CardEffect.trumped => ParticleRecipes.trumpSparks(rng, rect.center, scale),
        CardEffect.ominous => ParticleRecipes.ominousSmoke(rng, rect.center, scale),
        CardEffect.hearts => const [], // Drawn by BrokenHeart above.
        CardEffect.gold => ParticleRecipes.goldSparkle(rng, rect.center, scale),
        CardEffect.rainbow => ParticleRecipes.goldSparkle(rng, rect.center, scale, rainbow: true),
        CardEffect.feathers => ParticleRecipes.feathers(rng, rect.center, scale),
      };
    }, delay: delay);
  }

  // Hearts floating up from a cat that was petted.
  void petHearts(int displayIndex) {
    particles((rng, layout) {
      final rect = AiPlayerImage.visibleImageRect(layout, displayIndex);
      return ParticleRecipes.floatingHearts(rng, rect.center, layout.playerHeight * 1.2, count: 6);
    }, duration: const Duration(seconds: 2));
  }

  // A banner with a title, optionally with a cat image, and particles behind
  // it, for big events like shooting the moon or making a slam.
  static const celebrationDuration = Duration(milliseconds: 3800);

  void celebrate({
    String? title,
    int? catImageIndex,
    Celebration style = Celebration.confetti,
    Color color = const Color(0xFFFFC107),
    Duration delay = Duration.zero,
  }) {
    const duration = celebrationDuration;
    add((context, layout) => Stack(children: [
          if (style == Celebration.stars) const Positioned.fill(child: _NightSky(duration: duration)),
          Positioned.fill(child: ParticleField(spawn: (rng) => switch (style) {
                Celebration.confetti => ParticleRecipes.confetti(rng, layout.displaySize),
                Celebration.stars => ParticleRecipes.starryNight(rng, layout.displaySize),
                Celebration.fireworks => ParticleRecipes.fireworks(rng, layout.displaySize),
              })),
          if (title != null)
            CelebrationBanner(
              layout: layout,
              title: title,
              catImageIndex: catImageIndex,
              color: color,
              icon: style == Celebration.stars ? const CrescentMoon() : null,
              duration: duration,
            ),
        ]), duration: duration, delay: delay);
  }

  // The end of round celebrations, shared by the games and the debug panel.
  // `catImageIndex` is the cat who did it, or null if it was the human
  // player (or a team). Returns how long until it's over, counting `delay`, or
  // zero if effects are off.
  Duration celebrateRound(RoundCelebration kind, {int? catImageIndex, Duration delay = Duration.zero}) {
    if (!enabled) {
      return Duration.zero;
    }
    if (kind.sound case final sound?) {
      playSound(sound, delay: delay);
    }
    switch (kind) {
      case RoundCelebration.moonShot:
        celebrate(
          title: catImageIndex == null ? "You shot the moon!" : "Shot the moon!",
          catImageIndex: catImageIndex,
          style: Celebration.stars,
          color: const Color(0xFFFFE082),
          delay: delay,
        );
      case RoundCelebration.nilMade:
        celebrate(
          title: "Nil made!",
          catImageIndex: catImageIndex,
          style: Celebration.fireworks,
          color: const Color(0xFF4FC3F7),
          delay: delay,
        );
      case RoundCelebration.bidMade:
        // Sparkles above the human player's hand.
        particles(duration: bidMadeDuration, (rng, layout) {
          final handArea = AiPlayerImage.playerRect(layout, 0);
          final scale = layout.playerHeight * 2.5;
          return [
            for (final x in const [0.3, 0.5, 0.7])
              ...ParticleRecipes.goldSparkle(rng, Offset(handArea.width * x, handArea.top - scale * 0.3), scale),
          ];
        }, delay: delay);
      case RoundCelebration.slam:
      case RoundCelebration.grandSlam:
        celebrate(
          title: kind == RoundCelebration.grandSlam ? "Grand slam!" : "Slam!",
          style: Celebration.fireworks,
          color: const Color(0xFFBA68C8),
          delay: delay,
        );
      case RoundCelebration.cleanSweep:
        celebrate(title: "Clean sweep!", style: Celebration.fireworks, color: const Color(0xFFFF8A65), delay: delay);
      case RoundCelebration.matchWon:
        celebrate(style: Celebration.confetti, delay: delay);
    }
    return delay + (kind == RoundCelebration.bidMade ? bidMadeDuration : celebrationDuration);
  }

  static const bidMadeDuration = Duration(seconds: 3);

  // For testing with the debug panel: the celebration to show at the end of
  // the next round, regardless of what happened. `forcedCelebrationPlayer` is
  // who did it, for celebrations that show a cat.
  RoundCelebration? _forcedRoundCelebration;
  int _forcedCelebrationPlayer = 0;
  RoundCelebration? get forcedRoundCelebration => _forcedRoundCelebration;
  int get forcedCelebrationPlayer => _forcedCelebrationPlayer;

  void forceRoundCelebration(RoundCelebration? kind, {int player = 0}) {
    _forcedRoundCelebration = kind;
    _forcedCelebrationPlayer = player;
    notifyListeners();
  }

  // Games call this when a round ends, before their own celebrations. If one
  // was forced from the debug panel, shows it and returns true, and the game
  // should skip its own. Returns how long until it's over, or null if there
  // wasn't one.
  Duration? celebrateForcedRoundEnd(List<int> catImageIndices, {required Duration delay}) {
    final forced = _forcedRoundCelebration;
    if (forced == null || !enabled) {
      return null;
    }
    _forcedRoundCelebration = null;
    notifyListeners();
    final player = _forcedCelebrationPlayer;
    return celebrateRound(forced,
        catImageIndex: (player == 0 || player >= catImageIndices.length) ? null : catImageIndices[player], delay: delay);
  }

  @override
  void dispose() {
    clear();
    super.dispose();
  }
}

enum CardEffect { trumped, ominous, hearts, gold, rainbow, feathers }

enum Celebration { confetti, stars, fireworks }

enum RoundCelebration {
  moonShot("Shot the moon", "Hearts", showsCat: true),
  nilMade("Nil made", "Spades", showsCat: true),
  // Common enough that it doesn't get a sound.
  bidMade("Made bid", "Oh Hell", sound: null),
  // A small slam in Bridge, or taking all ten tricks in 500.
  slam("Slam", "Bridge, 500"),
  grandSlam("Grand slam", "Bridge"),
  cleanSweep("Clean sweep", "Rook"),
  matchWon("Match won", "All games", sound: EffectSound.victory);

  final String label;
  final String game;
  // Whether it shows the cat who did it, when it wasn't the human player.
  final bool showsCat;
  final EffectSound? sound;

  const RoundCelebration(this.label, this.game, {this.showsCat = false, this.sound = EffectSound.celebration});
}

// Provides the effects controller to the games and dialogs. When effects are
// disabled, or there's no `Effects` above a widget (as in most tests), `of`
// returns null and the games skip their effects.
class Effects extends InheritedWidget {
  final EffectsController controller;
  final bool enabled;

  const Effects({super.key, required this.controller, required this.enabled, required super.child});

  // For use outside of `build`, e.g. in event handlers. Doesn't register a
  // dependency, so it's safe to call from anywhere with a mounted context.
  static EffectsController? of(BuildContext context) {
    final effects = context.getInheritedWidgetOfExactType<Effects>();
    return (effects != null && effects.enabled) ? effects.controller : null;
  }

  // For use in `build`, rebuilding when effects are turned on or off.
  static bool enabledOf(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<Effects>()?.enabled ?? false;
  }

  @override
  bool updateShouldNotify(Effects oldWidget) =>
      enabled != oldWidget.enabled || controller != oldWidget.controller;
}

class EffectsOverlay extends StatelessWidget {
  final Layout layout;
  final EffectsController controller;

  const EffectsOverlay({super.key, required this.layout, required this.controller});

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(child: ListenableBuilder(
      listenable: controller,
      builder: (context, _) => Stack(children: [
        for (final effect in controller._active)
          Positioned.fill(key: ValueKey(effect.id), child: effect.builder(context, layout)),
      ]),
    ));
  }
}

// Returns the most recently played trick card, the player who played it, the
// card that was led to the trick, and the trick's cards up to and including
// it, or null if no cards have been played.
({C card, int player, C lead, List<C> cards})? lastTrickCard<C extends PlayingCard>(
    TrickInProgress<C> currentTrick, List<Trick<C>> previousTricks, int numPlayers) {
  if (currentTrick.cards.isNotEmpty) {
    final cards = currentTrick.cards;
    return (
      card: cards.last,
      player: (currentTrick.leader + cards.length - 1) % numPlayers,
      lead: cards.first,
      cards: cards,
    );
  }
  if (previousTricks.isNotEmpty) {
    final trick = previousTricks.last;
    final cards = trick.cards;
    return (
      card: cards.last,
      player: (trick.leader + cards.length - 1) % numPlayers,
      lead: cards.first,
      cards: cards,
    );
  }
  return null;
}

// Whether the last of `trickCards` trumped a trick whose lead wasn't a trump,
// and is winning it so far: a trump lower than one already played doesn't
// count. `winnerIndex` is the game's trick winner function.
bool isTrumpingIn(
  List<PlayingCard> trickCards,
  bool Function(PlayingCard)? isTrump,
  int Function(List<PlayingCard> cards, {Suit? trump}) winnerIndex,
  Suit? trump,
) {
  return isTrump != null &&
      trickCards.length > 1 &&
      isTrump(trickCards.last) &&
      !isTrump(trickCards.first) &&
      winnerIndex(trickCards, trump: trump) == trickCards.length - 1;
}

// A big title that pops in, wobbles a bit, and fades out.
class CelebrationBanner extends StatelessWidget {
  final Layout layout;
  final String title;
  final int? catImageIndex;
  final Color color;
  final Widget? icon;
  final Duration duration;

  const CelebrationBanner({
    super.key,
    required this.layout,
    required this.title,
    this.catImageIndex,
    this.color = const Color(0xFFFFC107),
    this.icon,
    this.duration = const Duration(milliseconds: 3500),
  });

  @override
  Widget build(BuildContext context) {
    final fontSize = (layout.displaySize.shortestSide * 0.09).clamp(28.0, 72.0);
    final textStyle = TextStyle(
      fontSize: fontSize,
      fontWeight: FontWeight.w900,
      letterSpacing: 1,
      height: 1.1,
    );
    final outlined = Stack(children: [
      Text(title, style: textStyle.copyWith(
          foreground: Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = fontSize * 0.14
            ..strokeJoin = StrokeJoin.round
            ..color = const Color(0xFF3E2723))),
      Text(title, style: textStyle.copyWith(
        foreground: Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color.lerp(color, Colors.white, 0.55)!, color],
          ).createShader(Rect.fromLTWH(0, 0, fontSize, fontSize * 1.1)),
        shadows: [Shadow(color: color.withValues(alpha: 0.8), blurRadius: fontSize * 0.4)],
      )),
    ]);
    final content = Row(mainAxisSize: MainAxisSize.min, children: [
      if (icon != null) ...[SizedBox(height: fontSize * 1.4, width: fontSize * 1.4, child: icon), SizedBox(width: fontSize * 0.25)],
      if (catImageIndex != null) ...[
        Image.asset(catImageForIndex(catImageIndex!), height: fontSize * 1.3),
        SizedBox(width: fontSize * 0.25),
      ],
      Flexible(child: FittedBox(fit: BoxFit.scaleDown, child: outlined)),
    ]);
    final totalMillis = duration.inMilliseconds;

    return Align(
      alignment: const Alignment(0, -0.45),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: layout.playerHeight),
        child: TweenAnimationBuilder<double>(
          tween: Tween(begin: 0, end: totalMillis.toDouble()),
          duration: duration,
          child: content,
          builder: (context, millis, child) {
            // Pop in with an overshoot, hold with a gentle wobble, then
            // shrink and fade.
            const popMillis = 600.0;
            const fadeMillis = 500.0;
            double scale;
            double opacity = 1;
            if (millis < popMillis) {
              scale = Curves.elasticOut.transform(millis / popMillis);
              opacity = (millis / 150).clamp(0.0, 1.0);
            } else if (millis > totalMillis - fadeMillis) {
              final f = (millis - (totalMillis - fadeMillis)) / fadeMillis;
              scale = 1 - 0.3 * Curves.easeIn.transform(f);
              opacity = 1 - f;
            } else {
              scale = 1 + 0.03 * sin((millis - popMillis) / 1000 * 2 * pi * 1.5);
            }
            final wobble = 0.04 * sin(millis / 1000 * 2 * pi * 0.8) * (millis < popMillis ? millis / popMillis : 1);
            return Opacity(
              opacity: opacity.clamp(0.0, 1.0),
              child: Transform.rotate(angle: wobble, child: Transform.scale(scale: scale, child: child)),
            );
          },
        ),
      ),
    );
  }
}

// A glowing crescent moon.
class CrescentMoon extends StatelessWidget {
  const CrescentMoon({super.key});

  @override
  Widget build(BuildContext context) => CustomPaint(painter: _CrescentMoonPainter());
}

class _CrescentMoonPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final r = size.shortestSide / 2 * 0.9;
    final center = size.center(Offset.zero);
    final moon = Path.combine(
      PathOperation.difference,
      Path()..addOval(Rect.fromCircle(center: center, radius: r)),
      Path()..addOval(Rect.fromCircle(center: center + Offset(r * 0.45, -r * 0.3), radius: r * 0.85)),
    );
    canvas.drawPath(moon, Paint()
      ..color = const Color(0xAAFFF59D)
      ..maskFilter = MaskFilter.blur(BlurStyle.normal, r * 0.25));
    canvas.drawPath(moon, Paint()
      ..shader = const RadialGradient(colors: [Color(0xFFFFFDE7), Color(0xFFFFD54F)])
          .createShader(Rect.fromCircle(center: center, radius: r)));
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

// Darkens the table briefly, so stars show up.
class _NightSky extends StatelessWidget {
  final Duration duration;

  const _NightSky({required this.duration});

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: duration,
      builder: (context, t, _) {
        // Fade in over the first 15%, out over the last 25%.
        final opacity = (t < 0.15) ? t / 0.15 : (t > 0.75 ? (1 - t) / 0.25 : 1.0);
        return DecoratedBox(decoration: BoxDecoration(
          gradient: RadialGradient(
            radius: 1.2,
            colors: [
              const Color(0xFF1A237E).withValues(alpha: 0.35 * opacity),
              const Color(0xFF0D0D2B).withValues(alpha: 0.6 * opacity),
            ],
          ),
        ));
      },
    );
  }
}

// A number in a results dialog that counts up (or down) from `from` to
// `value` after `delay`, with a little pop at the end. If effects are
// disabled it just shows the value.
class CountingText extends StatelessWidget {
  final int value;
  final int from;
  final TextStyle? style;
  final TextAlign? textAlign;
  final Duration delay;
  final Duration duration;

  const CountingText({
    super.key,
    required this.value,
    this.from = 0,
    this.style,
    this.textAlign,
    this.delay = const Duration(milliseconds: 600),
    this.duration = const Duration(milliseconds: 900),
  });

  @override
  Widget build(BuildContext context) {
    if (!Effects.enabledOf(context) || value == from) {
      return Text(value.toString(), style: style, textAlign: textAlign);
    }
    final total = delay + duration + const Duration(milliseconds: 250);
    final countStart = delay.inMilliseconds / total.inMilliseconds;
    final countEnd = (delay + duration).inMilliseconds / total.inMilliseconds;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: total,
      builder: (context, t, _) {
        final f = Curves.easeOutCubic.transform(((t - countStart) / (countEnd - countStart)).clamp(0.0, 1.0));
        final shown = (from + (value - from) * f).round();
        // Pop after the count finishes.
        final popT = ((t - countEnd) / (1 - countEnd)).clamp(0.0, 1.0);
        final scale = 1 + 0.25 * sin(popT * pi);
        // Highlighted while counting and popping.
        final highlight = (t > countStart && f < 1) ? 0.6 : 0.6 * sin(popT * pi);
        final baseStyle = style ?? DefaultTextStyle.of(context).style;
        return Transform.scale(
          scale: scale,
          alignment: textAlign == TextAlign.right ? Alignment.centerRight : Alignment.center,
          child: Text(
            shown.toString(),
            textAlign: textAlign,
            style: baseStyle.copyWith(
              color: Color.lerp(baseStyle.color ?? Colors.black, const Color(0xFF1565C0), highlight),
            ),
          ),
        );
      },
    );
  }
}
