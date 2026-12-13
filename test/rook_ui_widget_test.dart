import 'dart:async';
import 'dart:math';

import 'package:cards_with_cats/cards/card.dart';
import 'package:cards_with_cats/common.dart';
import 'package:cards_with_cats/common_ui.dart';
import 'package:cards_with_cats/effects/deal_animation.dart';
import 'package:cards_with_cats/effects/effects.dart';
import 'package:cards_with_cats/rook/rook.dart';
import 'package:cards_with_cats/rook/rook_ai.dart';
import 'package:cards_with_cats/rook/rook_stats.dart';
import 'package:cards_with_cats/rook/rook_ui.dart';
import 'package:cards_with_cats/soundeffects.dart';
import 'package:cards_with_cats/stats/stats_store.dart';
import 'package:cards_with_cats/stats_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> pumpFor(WidgetTester tester, int millis) async {
  for (int t = 0; t < millis; t += 50) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

// Taps the visible top left corner of a card in the human player's hand.
Future<void> tapHandCard(WidgetTester tester, PlayingCard card) async {
  final finder = find.byWidgetPredicate((w) => w is PositionedCard && w.card == card && w.onCardClicked != null);
  expect(finder, findsOneWidget, reason: "card $card");
  final rect = tester.getRect(finder);
  await tester.tapAt(rect.topLeft + const Offset(6, 10));
  await tester.pump();
}

// Shows a RookMatchDisplay where the human player bids first. Returns a
// function that gets the current match, which is replaced when a new match
// starts.
Future<RookMatch Function()> pumpRookMatch(WidgetTester tester, Random rng, RookAiFunctions aiFunctions, {StatsStore? statsStore, bool tintPointCards = false, PlayerMoodController? moods, EffectsController? effects}) async {
  tester.view.physicalSize = const Size(1000, 750);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final moodController = moods ?? PlayerMoodController();

  late RookMatch match;
  RookMatch createMatch() {
    match = RookMatch(RookRuleSet(), rng);
    // Human bids first.
    match.dealer = 3;
    match.currentRound = RookRound.deal(rules: match.rules, scores: [0, 0], dealer: 3, rng: rng);
    return match;
  }

  // As in main.dart, effects are provided to the game and drawn above it.
  final effectsController = effects ?? EffectsController(enabled: false);
  await tester.pumpWidget(MaterialApp(home: Scaffold(body: Effects(
      controller: effectsController, enabled: effectsController.enabled, child: Stack(children: [
    Container(color: const Color.fromRGBO(0, 128, 0, 1.0)),
    ...[1, 2, 3].map((i) => Builder(builder: (context) => AiPlayerImage(
        layout: computeLayout(context), playerIndex: i, catImageIndex: i, onTap: () => moodController.pet(i)))),
    RookMatchDisplay(
      initialMatchFn: createMatch,
      createMatchFn: createMatch,
      saveMatchFn: (m) {},
      mainMenuFn: () {},
      dialogVisible: false,
      catImageIndices: const [0, 1, 2, 3],
      moodController: moodController,
      tintTrumpCards: true,
      claimTricksEnabled: true,
      endRoundWhenAllPointsTaken: true,
      tintPointCards: tintPointCards,
      matchUpdateStream: StreamController.broadcast().stream,
      soundPlayer: SoundEffectPlayer(),
      statsStore: statsStore ?? InMemoryStatsStore(),
      cardImageSet: defaultCardImageSet,
      aiFunctions: aiFunctions,
    ),
    // As in main.dart, the mood bubbles are drawn above the game.
    Builder(builder: (context) => PlayerMoods(layout: computeLayout(context), moods: moodController)),
    Builder(builder: (context) => EffectsOverlay(layout: computeLayout(context), controller: effectsController)),
  ])))));
  return () => match;
}

// Plays a round with seed 6, where the human bids 70 and the human's team
// takes every point because the opponents play their weakest cards. Returns
// the celebration sounds played at the end of the round, and the cats' moods
// while the celebration is going and after it's done.
Future<({List<EffectSound> sounds, Map<int, Mood> moodsDuring, Map<int, Mood> moodsAfter})> playCleanSweepRound(
    WidgetTester tester, List<int> initialScores) async {
  final rng = Random(6);
  int strength(PlayingCard c, RookRound round) =>
      pointsForCard(c, round.rules) * 100 + (c is SuitedCard ? c.rank.index : 50);
  List<PlayingCard> weakestFirst(RookRound round) =>
      [...round.legalPlaysForCurrentPlayer()]..sort((a, b) => strength(a, round) - strength(b, round));
  final effects = EffectsController();
  final moods = PlayerMoodController();
  final getMatch = await pumpRookMatch(tester, rng, moods: moods, RookAiFunctions(
    chooseBid: (args) => null,
    chooseDiscardsAndTrump: (round) => chooseDiscardsAndTrump(round, rng),
    // The partner plays their strongest card and the opponents their weakest.
    chooseCard: (round) => round.currentPlayerIndex() == 2 ? weakestFirst(round).last : weakestFirst(round).first,
    runInIsolate: false,
  ), effects: effects);
  await tester.pump();
  getMatch().currentRound.initialScores = initialScores;
  await pumpFor(tester, 3000);
  final round = getMatch().currentRound;
  await tester.tap(find.text("Bid 70"));
  await pumpFor(tester, 3500);
  final choice = chooseDiscardsAndTrump(round, rng);
  for (final c in choice.discards) {
    await tapHandCard(tester, c);
  }
  await tester.tap(find.text(choice.trump.symbolChar));
  await tester.pump();
  await tester.tap(find.text("Start round"));
  await tester.pump();
  final sounds = <EffectSound>[];
  effects.onSound = sounds.add;
  for (int steps = 0; steps < 3000 && !round.isOver(); steps++) {
    if (find.text("OK").hitTestable().evaluate().isNotEmpty) {
      await tester.tap(find.text("OK"));
    }
    if (round.currentPlayerIndex() == 0 && round.currentTrick.cards.length < 4) {
      await tapHandCard(tester, weakestFirst(round).last);
    }
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(round.isOver(), true);
  expect(round.teamPointsTaken()[1], 0);
  sounds.clear();
  await pumpFor(tester, 1500);
  final celebrationSounds = sounds.where((s) => s == EffectSound.celebration || s == EffectSound.victory).toList();
  final moodsDuring = Map.of(moods.moods);
  // The celebration ends 4.9 seconds after the last card's animation.
  await pumpFor(tester, 4000);
  final moodsAfter = Map.of(moods.moods);
  await pumpFor(tester, 1500);
  return (sounds: celebrationSounds, moodsDuring: moodsDuring, moodsAfter: moodsAfter);
}

void main() {
  testWidgets("Effects: dealing, card effects, and counting scores", (tester) async {
    final rng = Random(7);
    final effects = EffectsController();
    final getMatch = await pumpRookMatch(tester, rng, RookAiFunctions(
      chooseBid: (args) => null,
      chooseDiscardsAndTrump: (round) => chooseDiscardsAndTrump(round, rng),
      chooseCard: (round) => chooseCardRandom(round, rng),
      runInIsolate: false,
    ), effects: effects);
    await tester.pump();

    // The cards are dealt before the bid dialog can be used.
    expect(find.byType(DealAnimation), findsOneWidget);
    expect(find.text("Bid 70").hitTestable(), findsNothing);
    await pumpFor(tester, 3000);
    expect(find.byType(DealAnimation), findsNothing);
    expect(find.text("Bid 70").hitTestable(), findsOneWidget);

    final round = getMatch().currentRound;
    await tester.tap(find.text("Bid 70"));
    await pumpFor(tester, 3500);
    final choice = chooseDiscardsAndTrump(round, rng);
    for (final c in choice.discards) {
      await tapHandCard(tester, c);
    }
    await tester.tap(find.text(choice.trump.symbolChar));
    await tester.pump();
    await tester.tap(find.text("Start round"));
    await tester.pump();
    // No new deal after the round starts.
    expect(find.byType(DealAnimation), findsNothing);

    // A celebration forced from the debug panel replaces the round's own.
    effects.forceRoundCelebration(RoundCelebration.moonShot, player: 1);
    final sounds = <EffectSound>[];
    effects.onSound = sounds.add;

    // Play the round, watching for effects on the Rook card and trumps.
    final isTrump = rookTrumpPredicate(choice.trump)!;
    var expectedCardEffects = 0;
    var sawCardEffect = false;
    for (int steps = 0; steps < 3000 && !round.isOver(); steps++) {
      if (find.text("OK").hitTestable().evaluate().isNotEmpty) {
        await tester.tap(find.text("OK"));
      }
      final numPlayed = round.previousTricks.length * 4 + round.currentTrick.cards.length;
      if (round.currentPlayerIndex() == 0 && round.currentTrick.cards.length < 4) {
        await tapHandCard(tester, round.legalPlaysForCurrentPlayer().first);
      }
      await tester.pump(const Duration(milliseconds: 50));
      final last = lastTrickCard(round.currentTrick, round.previousTricks, numPlayers);
      final nowPlayed = round.previousTricks.length * 4 + round.currentTrick.cards.length;
      if (nowPlayed != numPlayed && last != null && (last.card == joker || isTrumpingIn(last.cards, isTrump, rookTrickWinnerIndex, choice.trump))) {
        expectedCardEffects++;
      }
      sawCardEffect = sawCardEffect || find.byType(ParticleField).evaluate().isNotEmpty;
    }
    expect(round.isOver(), true);
    expect(expectedCardEffects, greaterThan(0));
    expect(sawCardEffect, true);

    // Scores count up in the end of round dialog.
    await pumpFor(tester, 1300);
    expect(find.text("Round score"), findsOneWidget);
    expect(find.byType(CountingText), findsNWidgets(4));
    await pumpFor(tester, 800);
    expect(find.text("Shot the moon!"), findsWidgets);
    expect(find.text("Clean sweep!"), findsNothing);
    expect(effects.forcedRoundCelebration, isNull);
    expect(sounds, contains(EffectSound.celebration));
    await pumpFor(tester, 4200);
    final scores = round.contractScoresForTeams();
    expect(find.text(scores[0].toString()), findsWidgets);
    expect(find.text(scores[1].toString()), findsWidgets);

    // A new deal starts with the next round, and tapping skips it.
    await tester.tap(find.text("Continue"));
    await tester.pump();
    expect(find.byType(DealAnimation), findsOneWidget);
    await tester.tapAt(const Offset(500, 375));
    await pumpFor(tester, 400);
    expect(find.byType(DealAnimation), findsNothing);
    // Let the AI players bid, so no timers are pending when the test ends.
    await pumpFor(tester, 3500);
    effects.clear();
  });

  testWidgets("Petting the cats", (tester) async {
    final rng = Random(42);
    final moods = PlayerMoodController();
    final getMatch = await pumpRookMatch(tester, rng, RookAiFunctions(
      chooseBid: (args) => null,
      chooseDiscardsAndTrump: (round) => chooseDiscardsAndTrump(round, rng),
      chooseCard: (round) => chooseCardRandom(round, rng),
      runInIsolate: false,
    ), moods: moods);
    await tester.pump();
    Finder mood(int player, Mood m) =>
        find.byWidgetPredicate((w) => w is MoodBubble && w.playerIndex == player && w.mood == m);
    Future<void> pet(int player) async {
      await tester.tap(find.byWidgetPredicate((w) => w is AiPlayerImage && w.playerIndex == player));
      await tester.pump(const Duration(milliseconds: 300));
    }

    // The bid dialog is showing, but the cats are still reachable.
    expect(find.text("Pass"), findsWidgets);
    moods[3] = Mood.mad;
    await tester.pump();
    for (final p in [1, 2, 3]) {
      await pet(p);
      expect(mood(p, Mood.happy), findsOneWidget, reason: "player $p");
    }
    expect(mood(3, Mood.mad), findsNothing);
    await pumpFor(tester, 3000);
    expect(find.byType(MoodBubble), findsNothing);

    // Pet moods aren't cleared when cards are played.
    final round = getMatch().currentRound;
    await tester.tap(find.text("Bid 70"));
    await pumpFor(tester, 3500);
    final choice = chooseDiscardsAndTrump(round, rng);
    for (final c in choice.discards) {
      await tapHandCard(tester, c);
    }
    await tester.tap(find.text(choice.trump.symbolChar));
    await tester.pump();
    await tester.tap(find.text("Start round"));
    await tester.pump();
    await pet(2);
    await tapHandCard(tester, round.legalPlaysForCurrentPlayer().first);
    await pumpFor(tester, 1500);
    expect(round.currentTrick.cards.length + round.previousTricks.length * 4, greaterThan(1));
    expect(mood(2, Mood.happy), findsOneWidget);
    await pumpFor(tester, 1500);
    expect(mood(2, Mood.happy), findsNothing);

    // Taps next to the cat don't count.
    final rect = tester.getRect(find.byWidgetPredicate((w) => w is AiPlayerImage && w.playerIndex == 1));
    await tester.tapAt(Offset(rect.center.dx, rect.top + 5));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(MoodBubble), findsNothing);
  });

  testWidgets("Pass out, bid, discard, play a round", (tester) async {
    final rng = Random(42);
    // AI players always pass and play randomly, to keep the test predictable.
    final getMatch = await pumpRookMatch(tester, rng, RookAiFunctions(
      chooseBid: (_) => null,
      chooseCard: (round) => chooseCardRandom(round, rng),
      runInIsolate: false,
    ));
    await tester.pump();

    // Passed out round: human passes, AIs pass, redeal.
    expect(find.text("Bid 70"), findsOneWidget);
    expect(find.text("70"), findsOneWidget);
    // The bid table shows "?" for the current bidder.
    expect(find.text("?"), findsOneWidget);
    await tester.tap(find.text("Pass"));
    await pumpFor(tester, 1100);
    // The human's pass is in the table, and the bid controls are gone.
    expect(find.text("Pass"), findsNWidgets(2));
    expect(find.text("Bid 70"), findsNothing);
    await pumpFor(tester, 2500);
    expect(getMatch().currentRound.isPassedOut(), true);
    expect(find.text("Pass"), findsNWidgets(4));
    expect(find.text("?"), findsNothing);
    expect(find.text("Everyone passed. The cards will be redealt."), findsOneWidget);
    await tester.tap(find.text("Redeal"));
    await tester.pump();
    expect(getMatch().currentRound.bidHistory, isEmpty);
    expect(find.text("Bid 70"), findsOneWidget);
    expect(find.text("Pass"), findsOneWidget);

    // Bid 80, AIs pass.
    await tester.tap(find.text("+"));
    await tester.pump();
    await tester.tap(find.text("+"));
    await tester.pump();
    expect(find.text("Bid 80"), findsOneWidget);
    await tester.tap(find.text("–"));
    await tester.tap(find.text("+"));
    await tester.pump();
    await tester.tap(find.text("Bid 80"));
    await pumpFor(tester, 1100);
    // Controls are disabled while others bid, and the next minimum is 85.
    expect(find.text("80"), findsOneWidget);
    expect(find.text("Bid 85"), findsOneWidget);
    expect(tester.widget<ElevatedButton>(find.widgetWithText(ElevatedButton, "Bid 85")).onPressed, isNull);
    await pumpFor(tester, 2400);
    final round = getMatch().currentRound;
    expect(round.status, RookRoundStatus.declarerChoosingCardsAndTrump);
    expect(find.textContaining("You won the bid at 80"), findsOneWidget);

    // Choose 5 non-point cards (works with either discard rule).
    final discards = round.declarerAvailableCards()
        .where((c) => pointsForCard(c, round.rules) == 0).take(5).toList();
    for (final c in discards.take(3)) {
      await tapHandCard(tester, c);
    }
    expect(find.text("Select 2 more"), findsOneWidget);
    for (final c in discards.skip(3)) {
      await tapHandCard(tester, c);
    }
    expect(find.text("Choose trump"), findsOneWidget);
    await tester.tap(find.text("♥"));
    await tester.pump();
    await tester.tap(find.text("Start round"));
    await tester.pump();
    expect(round.status, RookRoundStatus.playing);
    expect(round.contract!.trump, Suit.hearts);
    expect(round.finalNest.toSet(), discards.toSet());
    expect(round.players[0].hand.length, 9);

    // Play the round, always choosing the first legal card.
    for (int steps = 0; steps < 2000 && !round.isOver(); steps++) {
      if (round.currentPlayerIndex() == 0 && round.currentTrick.cards.length < 4) {
        await tapHandCard(tester, round.legalPlaysForCurrentPlayer().first);
      }
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(round.isOver(), true);
    await pumpFor(tester, 2500);
    expect(find.text("Round score"), findsOneWidget);
    await tester.tap(find.text("Continue"));
    await tester.pump();
    expect(getMatch().previousRounds.length, 1);
    expect(getMatch().currentRound.dealer, 0);
    // Let the AI players bid, so no timers are pending when the test ends.
    await pumpFor(tester, 3500);
    expect(find.text("Bid 70"), findsOneWidget);
    expect(find.text("Pass"), findsNWidgets(4));
  });

  testWidgets("Bid table skips players who passed", (tester) async {
    // P0 and P1 keep bidding after P2 and P3 pass.
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Center(child: BidTable(
      headerCells: const [Text("P0"), Text("P1"), Text("P2"), Text("P3")],
      entries: const [
        BidTableEntry(1, "70"),
        BidTableEntry(2, "Pass"),
        BidTableEntry(3, "75"),
        BidTableEntry(0, "Pass"),
        BidTableEntry(1, "80"),
        BidTableEntry(3, "85"),
      ],
      firstBidder: 1,
      nextBidder: 1,
    )))));

    Offset at(String text, {int index = 0}) => tester.getCenter(find.text(text).at(index));
    // Columns match headers.
    expect(at("70").dx, at("P1").dx);
    expect(at("75").dx, at("P3").dx);
    expect(at("Pass", index: 1).dx, at("P0").dx);
    expect(at("80").dx, at("P1").dx);
    expect(at("85").dx, at("P3").dx);
    expect(at("?").dx, at("P1").dx);
    // Rows: P0's pass wraps to the second row, 80 and 85 are on that row, and
    // the next bid for P1 wraps to a third row.
    expect(at("70").dy, at("75").dy);
    expect(at("Pass", index: 1).dy, greaterThan(at("70").dy));
    expect(at("80").dy, at("Pass", index: 1).dy);
    expect(at("85").dy, at("80").dy);
    expect(at("?").dy, greaterThan(at("85").dy));
  });

  testWidgets("AI player wins the bid and chooses trump", (tester) async {
    final rng = Random(5);
    // AI players bid the minimum if nobody has bid, and otherwise pass.
    final getMatch = await pumpRookMatch(tester, rng, RookAiFunctions(
      chooseBid: (args) => args.$1.bidHistory.every((b) => b.isPass) ? 70 : null,
      chooseDiscardsAndTrump: (round) => chooseDiscardsAndTrump(round, rng),
      chooseCard: (round) => chooseCardMonteCarlo(round, RookMonteCarloParams(numDeals: 5), rng),
      runInIsolate: false,
    ));
    await tester.pump();
    await tester.tap(find.text("Pass"));
    // P1 bids 70, P2 and P3 pass, then P1 chooses discards and trump.
    await pumpFor(tester, 4500);
    final round = getMatch().currentRound;
    expect(round.status, RookRoundStatus.playing);
    expect(round.contract!.declarer, 1);
    expect(find.textContaining("won the bid at 70. Trump is ${round.contract!.trump.symbolChar}"), findsOneWidget);
    // The bid table is shown in the dialog.
    expect(find.text("70"), findsOneWidget);
    // Nobody plays until the dialog is dismissed.
    await pumpFor(tester, 2000);
    expect(round.currentTrick.cards, isEmpty);
    await tester.tap(find.text("Start round"));
    await tester.pump();

    for (int steps = 0; steps < 2000 && !round.isOver(); steps++) {
      if (round.currentPlayerIndex() == 0 && round.currentTrick.cards.length < 4) {
        await tapHandCard(tester, round.legalPlaysForCurrentPlayer().first);
      }
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(round.isOver(), true);
    await pumpFor(tester, 2500);
    expect(find.text("Round score"), findsOneWidget);
    await tester.tap(find.text("Continue"));
    await tester.pump();
    // Let the AI players bid, so no timers are pending when the test ends.
    await pumpFor(tester, 4000);
  });

  testWidgets("Defenders are happy on the trick that sets the contract", (tester) async {
    final rng = Random(8);
    final getMatch = await pumpRookMatch(tester, rng, RookAiFunctions(
      chooseBid: (args) => null,
      chooseDiscardsAndTrump: (round) => chooseDiscardsAndTrump(round, rng),
      chooseCard: (round) => chooseCardRandom(round, rng),
      runInIsolate: false,
    ));
    await tester.pump();
    // Bid 120, so the first points the defenders take set the contract.
    for (int i = 0; i < 10; i++) {
      await tester.tap(find.text("+"));
      await tester.pump();
    }
    await tester.tap(find.text("Bid 120"));
    await pumpFor(tester, 1000);
    final round = getMatch().currentRound;
    final choice = chooseDiscardsAndTrump(round, rng);
    for (final c in choice.discards) {
      await tapHandCard(tester, c);
    }
    await tester.tap(find.text(choice.trump.symbolChar));
    await tester.pump();
    await tester.tap(find.text("Start round"));
    await tester.pump();

    bool sawSet = false;
    for (int steps = 0; steps < 2000 && !round.isOver() && !sawSet; steps++) {
      if (round.currentPlayerIndex() == 0 && round.currentTrick.cards.length < 4) {
        await tapHandCard(tester, round.legalPlaysForCurrentPlayer().first);
      }
      await tester.pump(const Duration(milliseconds: 50));
      if (teamPointsForTricks(round.previousTricks, const [], round.rules)[1] > 0) {
        sawSet = true;
        // Moods are shown after the last card of the trick is animated.
        await pumpFor(tester, 300);
        Finder mood(int player, Mood m) =>
            find.byWidgetPredicate((w) => w is MoodBubble && w.playerIndex == player && w.mood == m);
        expect(mood(1, Mood.happy), findsOneWidget);
        expect(mood(3, Mood.happy), findsOneWidget);
        expect(mood(2, Mood.mad), findsOneWidget);
      }
    }
    expect(sawSet, true);
    for (int steps = 0; steps < 2000 && !round.isOver(); steps++) {
      if (round.currentPlayerIndex() == 0 && round.currentTrick.cards.length < 4) {
        await tapHandCard(tester, round.legalPlaysForCurrentPlayer().first);
      }
      await tester.pump(const Duration(milliseconds: 50));
    }
    await pumpFor(tester, 2500);
    await tester.tap(find.text("Continue"));
    await tester.pump();
    await pumpFor(tester, 3500);
  });

  group("Point card tinting", () {
    // Starts the human's discard selection after they win the bid at 70.
    Future<RookRound> startDiscards(WidgetTester tester, Random rng, {required bool tintPointCards}) async {
      final getMatch = await pumpRookMatch(tester, rng, RookAiFunctions(
        chooseBid: (args) => null,
        chooseDiscardsAndTrump: (round) => chooseDiscardsAndTrump(round, rng),
        chooseCard: (round) => chooseCardRandom(round, rng),
        runInIsolate: false,
      ), tintPointCards: tintPointCards);
      await tester.pump();
      await tester.tap(find.text("Bid 70"));
      // The AI players pass in turn.
      await pumpFor(tester, 3500);
      return getMatch().currentRound;
    }

    Iterable<PositionedCard> shownCards(WidgetTester tester) =>
        tester.widgetList<PositionedCard>(find.byType(PositionedCard));

    Future<void> startRound(WidgetTester tester, RookRound round, Random rng) async {
      final choice = chooseDiscardsAndTrump(round, rng);
      for (final c in choice.discards) {
        await tapHandCard(tester, c);
      }
      await tester.tap(find.text(choice.trump.symbolChar));
      await tester.pump();
      await tester.tap(find.text("Start round"));
      await tester.pump();
    }

    testWidgets("Point cards are green in preference to the trump tint, and in tricks", (tester) async {
      final rng = Random(8);
      final round = await startDiscards(tester, rng, tintPointCards: true);
      await startRound(tester, round, rng);
      final trump = round.contract!.trump;
      expect(round.players[0].hand.any((c) => pointsForCard(c, round.rules) > 0), true);
      expect(round.players[0].hand.any((c) => pointsForCard(c, round.rules) == 0), true);
      // The hand needs a card with both tints for this to test the precedence.
      expect(round.players[0].hand.any((c) => pointsForCard(c, round.rules) > 0 && rookTrumpPredicate(trump)!(c)), true);
      for (final w in shownCards(tester)) {
        final isPoints = pointsForCard(w.card, round.rules) > 0;
        final isTrump = rookTrumpPredicate(trump)!(w.card);
        expect(w.cardBackgroundColor(),
            isPoints ? Colors.tealAccent.shade200 : (isTrump ? defaultTrumpBackgroundColor : null),
            reason: "card ${w.card}");
      }

      // Every point card gets the tint, including while in a trick.
      for (int steps = 0; steps < 2000 && !round.isOver(); steps++) {
        if (round.currentPlayerIndex() == 0 && round.currentTrick.cards.length < 4) {
          await tapHandCard(tester, round.legalPlaysForCurrentPlayer().first);
        }
        await tester.pump(const Duration(milliseconds: 50));
        for (final w in shownCards(tester)) {
          if (pointsForCard(w.card, round.rules) > 0) {
            expect(w.cardBackgroundColor(), Colors.tealAccent.shade200, reason: "card ${w.card}");
          }
        }
      }
      expect(round.isOver(), true);
    });

    testWidgets("Nest cards stay blue while choosing discards", (tester) async {
      final rng = Random(8);
      final round = await startDiscards(tester, rng, tintPointCards: true);
      for (final w in shownCards(tester)) {
        final Color? expected;
        if (round.initialNest.contains(w.card)) {
          expected = Colors.lightBlue.shade200;
        } else if (pointsForCard(w.card, round.rules) > 0) {
          expected = Colors.tealAccent.shade200;
        } else {
          expected = null;
        }
        expect(w.backgroundColor, expected, reason: "card ${w.card}");
      }
    });

    testWidgets("No point card tint if the preference is off", (tester) async {
      final rng = Random(8);
      final round = await startDiscards(tester, rng, tintPointCards: false);
      await startRound(tester, round, rng);
      expect(round.players[0].hand.any((c) => pointsForCard(c, round.rules) > 0), true);
      for (final w in shownCards(tester)) {
        expect(w.backgroundColor, null, reason: "card ${w.card}");
      }
    });
  });

  testWidgets("A clean sweep is celebrated during the match", (tester) async {
    final result = await playCleanSweepRound(tester, [0, 0]);
    expect(result.sounds, [EffectSound.celebration]);
    // The cats' moods wait until the celebration is over.
    expect(result.moodsDuring, isEmpty);
    expect(result.moodsAfter, {2: Mood.happy});
  });

  testWidgets("Winning the match is celebrated instead of the round", (tester) async {
    final result = await playCleanSweepRound(tester, [250, 0]);
    expect(result.sounds, [EffectSound.victory]);
    expect(result.moodsDuring, isEmpty);
    expect(result.moodsAfter, {1: Mood.mad, 2: Mood.veryHappy, 3: Mood.mad});
  });

  testWidgets("Stats are recorded once when the round and match end", (tester) async {
    final rng = Random(8);
    final statsStore = InMemoryStatsStore();
    final getMatch = await pumpRookMatch(tester, rng, RookAiFunctions(
      chooseBid: (args) => null,
      chooseDiscardsAndTrump: (round) => chooseDiscardsAndTrump(round, rng),
      chooseCard: (round) => chooseCardRandom(round, rng),
      runInIsolate: false,
    ), statsStore: statsStore);
    await tester.pump();
    // Bid 120, which fails, and the defenders' points end the match.
    getMatch().currentRound.initialScores = [0, 295];
    for (int i = 0; i < 10; i++) {
      await tester.tap(find.text("+"));
      await tester.pump();
    }
    await tester.tap(find.text("Bid 120"));
    await pumpFor(tester, 1000);
    final round = getMatch().currentRound;
    final choice = chooseDiscardsAndTrump(round, rng);
    for (final c in choice.discards) {
      await tapHandCard(tester, c);
    }
    await tester.tap(find.text(choice.trump.symbolChar));
    await tester.pump();
    await tester.tap(find.text("Start round"));
    await tester.pump();
    for (int steps = 0; steps < 2000 && !round.isOver(); steps++) {
      if (round.currentPlayerIndex() == 0 && round.currentTrick.cards.length < 4) {
        await tapHandCard(tester, round.legalPlaysForCurrentPlayer().first);
      }
      await tester.pump(const Duration(milliseconds: 50));
    }
    await pumpFor(tester, 2500);

    final stats = statsStore.rookStats;
    final points = round.teamPointsTaken();
    expect(points[0], lessThan(120));
    expect(stats.numContractsMade, 0);
    expect(stats.numContracts, 1);
    expect(stats.numMatches, 1);
    expect(stats.matchesWon, 0);
    expect(stats.totalMatchPoints, -120);
    expect(stats.totalOpponentMatchPoints, 295 + points[1]);
  });

  testWidgets("Stats dialog shows Rook stats", (tester) async {
    final statsStore = InMemoryStatsStore()..rookStats = RookStats(
      numMatches: 4,
      matchesWon: 3,
      totalMatchPoints: 1000,
      numContracts: 13,
      numContractsMade: 11,
      totalOpponentMatchPoints: 600,
      numOpponentContracts: 12,
      numOpponentContractsMade: 7,
    );
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) => StatsDialog(
      layout: computeLayout(context),
      statsStore: statsStore,
      onClose: () {},
      initialGameType: GameType.rook,
    )))));
    await tester.pump();
    String valueFor(String name) {
      final row = find.ancestor(of: find.text(name), matching: find.byType(Table));
      final texts = tester.widgetList<Text>(find.descendant(of: row, matching: find.byType(Text))).map((t) => t.data).toList();
      return texts[texts.indexOf(name) + 1]!;
    }
    expect(valueFor("Matches played"), "4");
    expect(valueFor("Matches won"), "3");
    expect(valueFor("Average points/match"), "250.0");
    expect(valueFor("Opp. average points/match"), "150.0");
    expect(valueFor("Contracts made/attempted"), "11/13");
    expect(valueFor("Opp. contracts made/attempted"), "7/12");
  });
}
