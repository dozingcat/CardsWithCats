import 'dart:math';

import 'package:flutter/material.dart';

import '../cards/card.dart';
import '../common_ui.dart';
import 'effects.dart';

// The back of a card: a blue pattern with a paw print in the middle.
class CardBack extends StatelessWidget {
  const CardBack({super.key});

  @override
  Widget build(BuildContext context) => const CustomPaint(painter: _CardBackPainter(), size: Size.infinite);
}

class _CardBackPainter extends CustomPainter {
  const _CardBackPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final radius = Radius.circular(size.width * 0.06);
    final outer = RRect.fromRectAndRadius(rect, radius);
    canvas.drawRRect(outer, Paint()..color = Colors.white);
    final inset = size.width * 0.07;
    final inner = RRect.fromRectAndRadius(rect.deflate(inset), Radius.circular(size.width * 0.03));
    canvas.drawRRect(inner, Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(0xFF1565C0), Color(0xFF283593)],
      ).createShader(rect));

    // Diagonal lattice.
    canvas.save();
    canvas.clipRRect(inner);
    final linePaint = Paint()
      ..color = const Color(0x33FFFFFF)
      ..strokeWidth = max(0.5, size.width * 0.015);
    final step = size.width / 6;
    for (double d = -size.height; d < size.width + size.height; d += step) {
      canvas.drawLine(Offset(d, 0), Offset(d + size.height, size.height), linePaint);
      canvas.drawLine(Offset(d, size.height), Offset(d + size.height, 0), linePaint);
    }
    canvas.restore();

    // Paw print.
    final pawPaint = Paint()..color = const Color(0xDDFFFFFF);
    final c = rect.center;
    final s = size.width * 0.13;
    canvas.drawOval(Rect.fromCenter(center: c.translate(0, s * 0.7), width: s * 2.1, height: s * 1.7), pawPaint);
    for (final (dx, dy) in const [(-1.15, -0.5), (-0.4, -1.25), (0.4, -1.25), (1.15, -0.5)]) {
      canvas.drawOval(Rect.fromCenter(center: c.translate(dx * s, dy * s), width: s * 0.75, height: s * 0.95), pawPaint);
    }
    canvas.drawRRect(outer, Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0
      ..color = const Color.fromRGBO(64, 64, 64, 1.0));
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

// A card being animated, positioned in a Stack. `flip` goes from 0 (back
// showing) to 1 (face showing), turning the card around its vertical axis;
// without a `face` the back is always shown.
Widget flyingCard({
  required Layout layout,
  required Rect rect,
  double rotation = 0,
  PlayingCard? face,
  double flip = 1,
  double opacity = 1,
  double dimming = 0,
  bool isTrump = false,
  Color? backgroundColor,
}) {
  final showFace = face != null && flip >= 0.5;
  final scaleX = (cos(flip * pi)).abs();
  final Widget content = showFace
      ? Stack(children: [PositionedCard(
          rect: Offset.zero & rect.size,
          card: face,
          cardImageSet: layout.cardImageSet,
          isTrump: isTrump,
          backgroundColor: backgroundColor,
          dimming: dimming,
        )])
      : DecoratedBox(
          decoration: BoxDecoration(boxShadow: [BoxShadow(color: const Color(0x55000000), blurRadius: rect.width * 0.03)]),
          child: const CardBack(),
        );
  return Positioned.fromRect(
    rect: rect,
    child: Opacity(
      opacity: opacity.clamp(0.0, 1.0),
      child: Transform(
        alignment: Alignment.center,
        transform: Matrix4.rotationZ(rotation)..scaleByDouble(max(0.02, scaleX), 1.0, 1.0, 1.0),
        child: content,
      ),
    ),
  );
}

// Shows the game's cards being dealt at the start of each round, then fades
// in `child` (the game display). While dealing the child is hidden and
// doesn't receive taps; tapping skips the deal. `roundId` is the round
// object; a different one starts a deal if `isNewRound` is true. Does
// nothing unless effects are enabled.
class DealingTransition extends StatefulWidget {
  final Layout layout;
  final Object roundId;
  final bool isNewRound;
  final int numPlayers;
  final int cardsPerPlayer;
  // Cards that stay in the middle, such as the kitty in Rook.
  final int extraCards;
  // The first player to receive a card.
  final int firstPlayer;
  final List<PlayingCard> humanCards;
  final HandOrdering handOrdering;
  final Map<PlayingCard, Color>? cardBackgroundColors;
  final IsTrumpFn? isTrump;
  final Widget child;

  const DealingTransition({
    super.key,
    required this.layout,
    required this.roundId,
    required this.isNewRound,
    required this.numPlayers,
    required this.cardsPerPlayer,
    this.extraCards = 0,
    this.firstPlayer = 1,
    required this.humanCards,
    required this.handOrdering,
    this.cardBackgroundColors,
    this.isTrump,
    required this.child,
  });

  @override
  State<DealingTransition> createState() => _DealingTransitionState();
}

enum _DealPhase { idle, dealing, revealing }

class _DealingTransitionState extends State<DealingTransition> {
  var phase = _DealPhase.idle;
  bool checkedInitialDeal = false;
  static const revealMillis = 300;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!checkedInitialDeal) {
      checkedInitialDeal = true;
      _startDealIfNeeded();
    }
  }

  @override
  void didUpdateWidget(DealingTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.roundId, oldWidget.roundId)) {
      _startDealIfNeeded();
    }
  }

  void _startDealIfNeeded() {
    if (widget.isNewRound && widget.cardsPerPlayer > 0 && Effects.enabledOf(context)) {
      phase = _DealPhase.dealing;
    }
  }

  void _finishDeal() {
    if (mounted && phase == _DealPhase.dealing) {
      setState(() {
        phase = _DealPhase.revealing;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final dealing = phase == _DealPhase.dealing;
    return Stack(children: [
      AnimatedOpacity(
        opacity: dealing ? 0 : 1,
        duration: dealing ? Duration.zero : const Duration(milliseconds: revealMillis),
        child: IgnorePointer(ignoring: dealing, child: widget.child),
      ),
      if (phase != _DealPhase.idle)
        Positioned.fill(child: AnimatedOpacity(
          opacity: dealing ? 1 : 0,
          duration: const Duration(milliseconds: revealMillis),
          onEnd: () {
            if (mounted && phase == _DealPhase.revealing) {
              setState(() {
                phase = _DealPhase.idle;
              });
            }
          },
          // Taps go to the game while the deal fades out.
          child: IgnorePointer(ignoring: !dealing, child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _finishDeal,
            child: DealAnimation(
              key: ValueKey(widget.roundId),
              layout: widget.layout,
              numPlayers: widget.numPlayers,
              cardsPerPlayer: widget.cardsPerPlayer,
              extraCards: widget.extraCards,
              firstPlayer: widget.firstPlayer,
              humanCards: widget.humanCards,
              handOrdering: widget.handOrdering,
              cardBackgroundColors: widget.cardBackgroundColors,
              isTrump: widget.isTrump,
              onFinished: _finishDeal,
            ),
          )),
        )),
    ]);
  }
}

class DealAnimation extends StatefulWidget {
  final Layout layout;
  final int numPlayers;
  final int cardsPerPlayer;
  final int extraCards;
  final int firstPlayer;
  final List<PlayingCard> humanCards;
  final HandOrdering handOrdering;
  final Map<PlayingCard, Color>? cardBackgroundColors;
  final IsTrumpFn? isTrump;
  final void Function() onFinished;

  const DealAnimation({
    super.key,
    required this.layout,
    required this.numPlayers,
    required this.cardsPerPlayer,
    required this.extraCards,
    required this.firstPlayer,
    required this.humanCards,
    required this.handOrdering,
    this.cardBackgroundColors,
    this.isTrump,
    required this.onFinished,
  });

  @override
  State<DealAnimation> createState() => _DealAnimationState();
}

class _DealAnimationState extends State<DealAnimation> with SingleTickerProviderStateMixin {
  late final AnimationController controller;
  final rng = Random();
  late final List<double> jitter;

  static const flightMillis = 260;
  static const flipMillis = 200;
  static const flipStaggerMillis = 25;

  int get numDealt => widget.numPlayers * widget.cardsPerPlayer;
  int get numCards => numDealt + widget.extraCards;
  // Deal faster when there are more cards, so it takes about the same time.
  double get intervalMillis => min(70.0, 1100.0 / max(1, numCards));
  double get dealEndMillis => intervalMillis * numCards + flightMillis;
  double get totalMillis => dealEndMillis + flipStaggerMillis * widget.humanCards.length + flipMillis;

  @override
  void initState() {
    super.initState();
    jitter = List.generate(numCards, (_) => rng.nextDouble() * 2 - 1);
    controller = AnimationController(vsync: this, duration: Duration(milliseconds: totalMillis.round()))
      ..addStatusListener((status) {
        if (status == AnimationStatus.completed) {
          widget.onFinished();
        }
      })
      ..forward();
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  Rect _deckRect(Layout layout, Size cardSize) {
    return Rect.fromCenter(center: layout.cardArea().center, width: cardSize.width, height: cardSize.height);
  }

  Widget _card(Rect rect, double rotation, {PlayingCard? face, double flip = 0, double opacity = 1}) {
    return flyingCard(
      layout: widget.layout,
      rect: rect,
      rotation: rotation,
      face: face,
      flip: flip,
      opacity: opacity,
      isTrump: face != null && (widget.isTrump?.call(face) ?? false),
      backgroundColor: widget.cardBackgroundColors?[face],
    );
  }

  @override
  Widget build(BuildContext context) {
    final layout = widget.layout;
    final handRects = playerHandCardRects(layout, widget.humanCards, widget.handOrdering, playerIndex: 0);
    final handEntries = handRects.entries.toList();
    final cardSize = handEntries.isNotEmpty
        ? handEntries.first.value.size
        : layout.trickCardAreaForPlayer(0).size;
    final deckRect = _deckRect(layout, cardSize * 0.85);

    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final millis = controller.value * totalMillis;
        final widgets = <Widget>[];
        // The deck shrinks as cards are dealt.
        final remaining = numCards - min(numCards, (millis / intervalMillis).floor());
        for (int i = 0; i < min(remaining, 6); i++) {
          widgets.add(_card(deckRect.translate(-i * 0.8, -i * 0.8), 0));
        }
        int humanCardsDealt = 0;
        // Cards in flight, or landed with other players or in the middle.
        for (int i = 0; i < numCards; i++) {
          final start = i * intervalMillis;
          final isExtra = i >= numDealt;
          final player = (widget.firstPlayer + i) % widget.numPlayers;
          final handIndex = (!isExtra && player == 0) ? humanCardsDealt++ : -1;
          if (millis < start) {
            continue;
          }
          final t = Curves.easeOutCubic.transform(((millis - start) / flightMillis).clamp(0.0, 1.0));
          if (isExtra) {
            // The kitty: a small fanned pile below the deck.
            final k = i - numDealt;
            final target = deckRect.translate((k - widget.extraCards / 2) * cardSize.width * 0.15, cardSize.height * 0.15);
            widgets.add(_card(Rect.lerp(deckRect, target, t)!, 0.15 * jitter[i] * t));
          } else if (player == 0) {
            if (handIndex >= handEntries.length) {
              continue;
            }
            final entry = handEntries[handIndex];
            final flipStart = dealEndMillis + handIndex * flipStaggerMillis;
            final flip = ((millis - flipStart) / flipMillis).clamp(0.0, 1.0);
            widgets.add(_card(Rect.lerp(deckRect, entry.value, t)!, (1 - t) * jitter[i] * 0.6, face: entry.key, flip: flip));
          } else {
            // Toward the cat, getting smaller and fading as it arrives.
            final catRect = AiPlayerImage.visibleImageRect(layout, player);
            final angle = cardRotationForPlayerIndex(player);
            final endRect = Rect.fromCenter(center: catRect.center, width: cardSize.width * 0.6, height: cardSize.height * 0.6);
            final rect = Rect.lerp(deckRect, endRect, t)!;
            widgets.add(_card(rect, angle * t + jitter[i] * 0.3, opacity: 1.6 - 1.6 * t));
          }
        }
        return Stack(children: widgets);
      },
    );
  }
}
