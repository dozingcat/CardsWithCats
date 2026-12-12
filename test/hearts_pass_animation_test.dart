import 'dart:async';
import 'dart:math';

import 'package:cards_with_cats/cards/card.dart';
import 'package:cards_with_cats/common_ui.dart';
import 'package:cards_with_cats/effects/effects.dart';
import 'package:cards_with_cats/effects/pass_animation.dart';
import 'package:cards_with_cats/hearts/hearts.dart';
import 'package:cards_with_cats/hearts/hearts_ui.dart';
import 'package:cards_with_cats/soundeffects.dart';
import 'package:cards_with_cats/stats/stats_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const framesDir = String.fromEnvironment("FRAMES_DIR");

Future<HeartsMatch> pumpHeartsMatch(WidgetTester tester, EffectsController effects) async {
  tester.view.physicalSize = const Size(1000, 750);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final match = HeartsMatch(HeartsRuleSet(), Random(5));
  await tester.pumpWidget(MaterialApp(home: Scaffold(body: RepaintBoundary(
    key: const ValueKey("game"),
    child: Effects(controller: effects, enabled: effects.enabled, child: Stack(children: [
      Container(color: const Color.fromRGBO(0, 128, 0, 1.0)),
      ...[1, 2, 3].map((i) => Builder(builder: (context) => AiPlayerImage(
          layout: computeLayout(context), playerIndex: i, catImageIndex: i))),
      HeartsMatchDisplay(
        initialMatchFn: () => match,
        createMatchFn: () => match,
        saveMatchFn: (m) {},
        mainMenuFn: () {},
        dialogVisible: false,
        catImageIndices: const [0, 1, 2, 3],
        moodController: PlayerMoodController(),
        matchUpdateStream: StreamController.broadcast().stream,
        soundPlayer: SoundEffectPlayer(),
        tintPointCards: false,
        tintReceivedCards: true,
        claimTricksEnabled: false,
        endRoundWhenAllPointsTaken: false,
        statsStore: InMemoryStatsStore(),
        cardImageSet: defaultCardImageSet,
      ),
      Builder(builder: (context) => EffectsOverlay(layout: computeLayout(context), controller: effects)),
    ])),
  ))));
  return match;
}

Future<void> selectCardsToPass(WidgetTester tester, List<SuitedCard> cards) async {
  for (final c in cards) {
    final finder = find.byWidgetPredicate((w) => w is PositionedCard && w.card == c && w.onCardClicked != null);
    await tester.tapAt(tester.getRect(finder).topLeft + const Offset(6, 10));
    await tester.pump();
  }
}

Iterable<PlayingCard> clickableHandCards() => find
    .byWidgetPredicate((w) => w is PositionedCard && w.onCardClicked != null)
    .evaluate()
    .map((e) => (e.widget as PositionedCard).card);

void main() {
  testWidgets("Passed and received cards are animated", (tester) async {
    final match = await pumpHeartsMatch(tester, EffectsController());
    final round = match.currentRound;
    if (framesDir.isNotEmpty) {
      // Images need to be loaded for the frames to show them.
      await tester.runAsync(() async {
        final context = tester.element(find.byType(HeartsMatchDisplay));
        for (final p in round.players) {
          for (final c in p.hand) {
            await precacheImage(defaultCardImageSet.imageProvider(c.toString()), context);
          }
        }
        for (final i in [1, 2, 3]) {
          await precacheImage(AssetImage(catImageForIndex(i)), context);
        }
      });
    }
    // Let the deal finish.
    await tester.pump(const Duration(milliseconds: 3000));
    expect(round.passDirection, 1);
    final toPass = round.players[0].hand.take(3).toList();
    await selectCardsToPass(tester, toPass);
    await tester.tap(find.text("Pass cards"));
    await tester.pump();
    expect(round.status, HeartsRoundStatus.playing);
    expect(find.byType(PassCardsAnimation), findsOneWidget);
    // The hand can't be played from while the cards are moving.
    expect(clickableHandCards(), isEmpty);

    Future<void> frame(String name) async {
      if (framesDir.isNotEmpty) {
        await expectLater(find.byKey(const ValueKey("game")), matchesGoldenFile("$framesDir/$name.png"));
      }
    }
    await tester.pump(const Duration(milliseconds: 350));
    await frame("pass_1_sending");
    await tester.pump(const Duration(milliseconds: 700));
    await frame("pass_2_receiving");
    await tester.pump(const Duration(milliseconds: 400));
    await frame("pass_3_flipping");
    await tester.pump(const Duration(milliseconds: 1000));
    expect(find.byType(PassCardsAnimation), findsNothing);
    await frame("pass_4_done");
    final hand = clickableHandCards().toSet();
    expect(hand, round.players[0].hand.toSet());
    expect(hand.containsAll(round.players[0].receivedCards), true);
    expect(hand.intersection(toPass.toSet()), isEmpty);
  });

  testWidgets("Tapping skips the pass animation", (tester) async {
    final match = await pumpHeartsMatch(tester, EffectsController());
    await tester.pump(const Duration(milliseconds: 3000));
    await selectCardsToPass(tester, match.currentRound.players[0].hand.take(3).toList());
    await tester.tap(find.text("Pass cards"));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tapAt(const Offset(500, 300));
    await tester.pump();
    expect(find.byType(PassCardsAnimation), findsNothing);
    expect(clickableHandCards().length, 13);
  });

  testWidgets("No pass animation without effects", (tester) async {
    final match = await pumpHeartsMatch(tester, EffectsController(enabled: false));
    await tester.pump();
    await selectCardsToPass(tester, match.currentRound.players[0].hand.take(3).toList());
    await tester.tap(find.text("Pass cards"));
    await tester.pump();
    expect(find.byType(PassCardsAnimation), findsNothing);
    expect(clickableHandCards().toSet(), match.currentRound.players[0].hand.toSet());
  });
}
