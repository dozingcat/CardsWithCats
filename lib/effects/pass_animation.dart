import 'dart:math';

import 'package:flutter/material.dart';

import '../cards/card.dart';
import '../common_ui.dart';
import 'deal_animation.dart';

// What happened when cards were passed, from the human player's point of
// view, for `PassCardsAnimation`.
class PassedCardsInfo {
  final List<PlayingCard> handBeforePass;
  final List<PlayingCard> passedCards;
  final List<PlayingCard> handAfterPass;
  final List<PlayingCard> receivedCards;
  final int numPlayers;
  // Each player passes to the player this many seats to their left.
  final int passDirection;
  final int numCardsPassed;

  const PassedCardsInfo({
    required this.handBeforePass,
    required this.passedCards,
    required this.handAfterPass,
    required this.receivedCards,
    required this.numPlayers,
    required this.passDirection,
    required this.numCardsPassed,
  });

  int get passTo => passDirection % numPlayers;
  int get receiveFrom => (numPlayers - passDirection) % numPlayers;
}

// Shows the human player's passed cards going to the cat they're passed to,
// the other cats passing face down cards to each other, and then the cards
// that were passed to the human arriving in their hand and turning over.
// Draws the human's hand while it runs, so the game shouldn't. Tapping
// skips it.
class PassCardsAnimation extends StatefulWidget {
  final Layout layout;
  final PassedCardsInfo info;
  final HandOrdering handOrdering;
  final Map<PlayingCard, Color>? cardBackgroundColors;
  // Cards that will be dimmed in the hand afterwards (e.g. because they
  // can't be played), which fade to that at the end.
  final Set<PlayingCard> dimmedCardsAfterPass;
  final void Function() onFinished;

  const PassCardsAnimation({
    super.key,
    required this.layout,
    required this.info,
    required this.handOrdering,
    this.cardBackgroundColors,
    this.dimmedCardsAfterPass = const {},
    required this.onFinished,
  });

  // Phases, in milliseconds.
  static const sendStart = 0.0;
  static const sendMillis = 650.0;
  static const staggerMillis = 70.0;
  static const receiveStart = 750.0;
  static const receiveMillis = 600.0;
  static const flipStart = receiveStart + receiveMillis - 100;
  static const flipMillis = 220.0;
  static const totalMillis = flipStart + flipMillis + 2 * staggerMillis + 150;

  @override
  State<PassCardsAnimation> createState() => _PassCardsAnimationState();
}

class _PassCardsAnimationState extends State<PassCardsAnimation> with SingleTickerProviderStateMixin {
  late final AnimationController controller;
  bool finished = false;

  @override
  void initState() {
    super.initState();
    controller = AnimationController(
        vsync: this, duration: const Duration(milliseconds: PassCardsAnimation.totalMillis ~/ 1))
      ..addStatusListener((status) {
        if (status == AnimationStatus.completed) {
          _finish();
        }
      })
      ..forward();
  }

  void _finish() {
    if (!finished) {
      finished = true;
      widget.onFinished();
    }
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  // Fraction of the way through a phase for the card at `index`.
  double _progress(double millis, double start, double duration, int index) {
    final t = (millis - start - index * PassCardsAnimation.staggerMillis) / duration;
    return t.clamp(0.0, 1.0);
  }

  // Dimmed cards fade to the 0.5 dimming of PlayerHandCards at the end.
  double _dimming() {
    const fadeMillis = 250.0;
    final millis = controller.value * PassCardsAnimation.totalMillis;
    return 0.5 * ((millis - (PassCardsAnimation.totalMillis - fadeMillis)) / fadeMillis).clamp(0.0, 1.0);
  }

  // Where cards go to and come from for a cat: shrunk, at the cat image.
  Rect _catCardRect(int player, Size cardSize) {
    final catRect = AiPlayerImage.visibleImageRect(widget.layout, player);
    return Rect.fromCenter(center: catRect.center, width: cardSize.width * 0.5, height: cardSize.height * 0.5);
  }

  @override
  Widget build(BuildContext context) {
    final layout = widget.layout;
    final info = widget.info;
    final beforeRects = playerHandCardRects(layout, info.handBeforePass, widget.handOrdering);
    final afterRects = playerHandCardRects(layout, info.handAfterPass, widget.handOrdering);
    final cardSize = beforeRects.values.first.size;
    final kept = info.handAfterPass.where((c) => !info.receivedCards.contains(c)).toSet();
    final receivedSorted = afterRects.keys.where(info.receivedCards.contains).toList();

    Widget card(PlayingCard? face, Rect rect, {double rotation = 0, double flip = 1, double opacity = 1}) => flyingCard(
          layout: layout,
          rect: rect,
          rotation: rotation,
          face: face,
          flip: flip,
          opacity: opacity,
          dimming: widget.dimmedCardsAfterPass.contains(face) ? _dimming() : 0,
          backgroundColor: (face != null) ? (widget.cardBackgroundColors?[face]) : null,
        );

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _finish,
      child: AnimatedBuilder(
        animation: controller,
        builder: (context, _) {
          final millis = controller.value * PassCardsAnimation.totalMillis;
          final widgets = <Widget>[];

          // The cards you keep slide over to make room for the received
          // cards. Cards in the hand are drawn in hand order so they overlap
          // as they will once the animation is done; received cards that are
          // still moving are drawn on top.
          final slide = Curves.easeInOut.transform(_progress(
              millis, PassCardsAnimation.receiveStart, PassCardsAnimation.receiveMillis, 0));
          final source = _catCardRect(info.receiveFrom, cardSize);
          final movingReceivedCards = <Widget>[];
          for (final entry in afterRects.entries) {
            final c = entry.key;
            if (kept.contains(c)) {
              widgets.add(card(c, Rect.lerp(beforeRects[c], entry.value, slide)!));
              continue;
            }
            // The received cards arrive face down and turn over.
            final i = receivedSorted.indexOf(c);
            final t = Curves.easeOutCubic.transform(_progress(
                millis, PassCardsAnimation.receiveStart, PassCardsAnimation.receiveMillis, i));
            if (t <= 0) {
              continue;
            }
            final flip = _progress(millis, PassCardsAnimation.flipStart, PassCardsAnimation.flipMillis, i);
            final rotation = cardRotationForPlayerIndex(info.receiveFrom) * (1 - t);
            final w = card(c, Rect.lerp(source, entry.value, t)!, rotation: rotation, flip: flip,
                opacity: min(1.0, t * 5));
            (t < 1 ? movingReceivedCards : widgets).add(w);
          }

          // Your passed cards lift out of your hand and fly to the cat.
          final passed = beforeRects.keys.where(info.passedCards.contains).toList();
          final passTarget = _catCardRect(info.passTo, cardSize);
          final passRotation = cardRotationForPlayerIndex(info.passTo);
          for (int i = 0; i < passed.length; i++) {
            final t = Curves.easeInOutCubic.transform(_progress(
                millis, PassCardsAnimation.sendStart, PassCardsAnimation.sendMillis, i));
            if (t >= 1) {
              continue;
            }
            // Raise the card a bit first, so it's clear which cards are going.
            final start = beforeRects[passed[i]]!.translate(0, -cardSize.height * 0.25 * min(1, t * 4));
            final rect = Rect.lerp(start, passTarget, t)!;
            widgets.add(card(passed[i], rect, rotation: passRotation * t, opacity: 1.6 - 1.6 * t));
          }

          // The cats pass face down cards to each other.
          for (int from = 1; from < info.numPlayers; from++) {
            final to = (from + info.passDirection) % info.numPlayers;
            if (to == 0) {
              continue;
            }
            for (int i = 0; i < info.numCardsPassed; i++) {
              final t = Curves.easeInOutCubic.transform(_progress(
                  millis, PassCardsAnimation.sendStart + 100, PassCardsAnimation.sendMillis, i));
              if (t <= 0 || t >= 1) {
                continue;
              }
              final rect = Rect.lerp(_catCardRect(from, cardSize), _catCardRect(to, cardSize), t)!;
              final rotation = cardRotationForPlayerIndex(from) * (1 - t) + cardRotationForPlayerIndex(to) * t;
              widgets.add(card(null, rect, rotation: rotation, opacity: min(1.0, min(t, 1 - t) * 6)));
            }
          }

          widgets.addAll(movingReceivedCards);
          return Stack(children: widgets);
        },
      ),
    );
  }
}
