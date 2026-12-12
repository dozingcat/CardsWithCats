import 'dart:async';
import 'dart:math';

import 'package:cards_with_cats/common_ui.dart';
import 'package:cards_with_cats/soundeffects.dart';
import 'package:cards_with_cats/spades/spades.dart';
import 'package:cards_with_cats/spades/spades_ui.dart';
import 'package:cards_with_cats/stats/stats_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// Timers only run in tests when time is advanced with `tester.pump`, so the
// controller tests use testWidgets even though they don't show any widgets.
void main() {
  group("PlayerMoodController", () {
    testWidgets("Petting a cat with no mood makes it happy temporarily", (tester) async {
      final moods = PlayerMoodController();
      int notifications = 0;
      moods.addListener(() => notifications++);
      moods.pet(1);
      expect(moods[1], Mood.happy);
      expect(moods.isPetted(1), true);
      expect(notifications, 1);
      await tester.pump(const Duration(milliseconds: 2900));
      expect(moods[1], Mood.happy);
      await tester.pump(const Duration(milliseconds: 200));
      expect(moods[1], null);
      expect(moods.isPetted(1), false);
      expect(notifications, 2);
    });

    testWidgets("Petting a mad cat makes it happy and then removes the mood", (tester) async {
      final moods = PlayerMoodController();
      moods[2] = Mood.mad;
      moods.pet(2);
      expect(moods[2], Mood.happy);
      await tester.pump(PlayerMoodController.petDuration);
      expect(moods.containsKey(2), false);
    });

    testWidgets("Happy cats stay happy", (tester) async {
      final moods = PlayerMoodController();
      moods[1] = Mood.happy;
      moods[3] = Mood.veryHappy;
      moods.pet(1);
      moods.pet(3);
      expect(moods.isPetted(1), false);
      expect(moods.isPetted(3), false);
      await tester.pump(const Duration(seconds: 10));
      expect(moods.moods, {1: Mood.happy, 3: Mood.veryHappy});
    });

    testWidgets("Petting again restarts the timer", (tester) async {
      final moods = PlayerMoodController();
      moods.pet(1);
      await tester.pump(const Duration(seconds: 2));
      moods.pet(1);
      await tester.pump(const Duration(seconds: 2));
      expect(moods[1], Mood.happy);
      await tester.pump(const Duration(milliseconds: 1100));
      expect(moods[1], null);
    });

    testWidgets("Game moods replace pet moods", (tester) async {
      final moods = PlayerMoodController();
      moods.pet(1);
      moods.pet(2);
      moods[1] = Mood.mad;
      await tester.pump(PlayerMoodController.petDuration);
      expect(moods.moods, {1: Mood.mad});

      moods.pet(3);
      moods[3] = Mood.happy;
      await tester.pump(PlayerMoodController.petDuration);
      expect(moods.moods, {1: Mood.mad, 3: Mood.happy});
    });

    testWidgets("Clearing keeps pet moods", (tester) async {
      final moods = PlayerMoodController();
      moods[1] = Mood.mad;
      moods[2] = Mood.mad;
      moods.pet(1);
      moods.clear();
      expect(moods.moods, {1: Mood.happy});
      // Games check for moods to decide which sounds to play.
      expect(moods.containsValue(Mood.happy), false);
      await tester.pump(PlayerMoodController.petDuration);
      expect(moods.isEmpty, true);
    });

    testWidgets("Clear after delay", (tester) async {
      final moods = PlayerMoodController();
      moods[1] = Mood.mad;
      moods[2] = Mood.happy;
      moods.clearAfter(const Duration(seconds: 5));
      // Petting doesn't affect the delayed clear, and the pet mood lasts.
      await tester.pump(const Duration(seconds: 4));
      moods.pet(3);
      await tester.pump(const Duration(milliseconds: 1100));
      expect(moods.moods, {3: Mood.happy});
      await tester.pump(const Duration(seconds: 2));
      expect(moods.isEmpty, true);

      // Clearing cancels it.
      moods[1] = Mood.mad;
      moods.clearAfter(const Duration(seconds: 1));
      moods.clear();
      moods[2] = Mood.happy;
      await tester.pump(const Duration(seconds: 2));
      expect(moods.moods, {2: Mood.happy});
    });
  });

  testWidgets("Petting a cat in Spades temporarily replaces its bid", (tester) async {
    tester.view.physicalSize = const Size(1000, 750);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final moods = PlayerMoodController();
    SpadesMatch createMatch() {
      final rng = Random(7);
      // The human deals, so the AI players bid first.
      return SpadesMatch(SpadesRuleSet(), rng)
        ..dealer = 0
        ..currentRound = SpadesRound.deal(SpadesRuleSet(), [0, 0], 0, rng);
    }

    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Stack(children: [
      ...[1, 2, 3].map((i) => Builder(builder: (context) => AiPlayerImage(
          layout: computeLayout(context), playerIndex: i, catImageIndex: i, onTap: () => moods.pet(i)))),
      SpadesMatchDisplay(
        initialMatchFn: createMatch,
        createMatchFn: createMatch,
        saveMatchFn: (m) {},
        mainMenuFn: () {},
        dialogVisible: false,
        catImageIndices: const [0, 1, 2, 3],
        moodController: moods,
        tintTrumpCards: true,
        claimTricksEnabled: true,
        matchUpdateStream: StreamController.broadcast().stream,
        soundPlayer: SoundEffectPlayer(),
        statsStore: InMemoryStatsStore(),
        cardImageSet: defaultCardImageSet,
      ),
      Builder(builder: (context) => PlayerMoods(layout: computeLayout(context), moods: moods)),
    ]))));

    Finder speech(int player) => find.byWidgetPredicate((w) => w is SpeechBubble && w.playerIndex == player);
    Finder happy(int player) =>
        find.byWidgetPredicate((w) => w is MoodBubble && w.playerIndex == player && w.mood == Mood.happy);
    // Each AI bid takes a second.
    for (int i = 0; i < 35; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    for (final p in [1, 2, 3]) {
      expect(speech(p), findsOneWidget, reason: "player $p");
    }

    await tester.tap(find.byWidgetPredicate((w) => w is AiPlayerImage && w.playerIndex == 2));
    await tester.pump(const Duration(milliseconds: 100));
    expect(speech(2), findsNothing);
    expect(happy(2), findsOneWidget);
    expect(speech(1), findsOneWidget);

    await tester.pump(PlayerMoodController.petDuration);
    await tester.pump();
    expect(speech(2), findsOneWidget);
    expect(happy(2), findsNothing);
  });
}
