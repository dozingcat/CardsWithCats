import 'package:cards_with_cats/cards/card.dart';
import 'package:cards_with_cats/cards/trick.dart';
import 'package:cards_with_cats/common_ui.dart';
import 'package:cards_with_cats/effects/debug_panel.dart';
import 'package:cards_with_cats/effects/effects.dart';
import 'package:cards_with_cats/soundeffects.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

SuitedCard c(String s) => SuitedCard.cardFromString(s);

Future<void> pumpWithEffects(WidgetTester tester, EffectsController effects, Widget Function(Layout) child) async {
  tester.view.physicalSize = const Size(1000, 750);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(home: Scaffold(body: Effects(
    controller: effects,
    enabled: effects.enabled,
    child: Builder(builder: (context) {
      final layout = computeLayout(context);
      return Stack(children: [
        child(layout),
        EffectsOverlay(layout: layout, controller: effects),
      ]);
    }),
  ))));
}

void main() {
  group("EffectsController", () {
    testWidgets("Effects start after their delay and end after their duration", (tester) async {
      final effects = EffectsController();
      effects.add((context, layout) => const SizedBox(), duration: const Duration(seconds: 2), delay: const Duration(seconds: 1));
      expect(effects.activeEffects, isEmpty);
      await tester.pump(const Duration(milliseconds: 1100));
      expect(effects.activeEffects.length, 1);
      await tester.pump(const Duration(seconds: 2));
      expect(effects.activeEffects, isEmpty);
    });

    testWidgets("Clearing removes current and pending effects", (tester) async {
      final effects = EffectsController();
      effects.add((context, layout) => const SizedBox(), duration: const Duration(seconds: 2));
      effects.add((context, layout) => const SizedBox(), duration: const Duration(seconds: 2), delay: const Duration(seconds: 1));
      expect(effects.activeEffects.length, 1);
      effects.clear();
      await tester.pump(const Duration(seconds: 1));
      expect(effects.activeEffects, isEmpty);
    });

    testWidgets("Disabled effects do nothing", (tester) async {
      final effects = EffectsController();
      effects.add((context, layout) => const SizedBox(), duration: const Duration(seconds: 2));
      effects.enabled = false;
      expect(effects.activeEffects, isEmpty);
      effects.add((context, layout) => const SizedBox(), duration: const Duration(seconds: 2));
      expect(effects.activeEffects, isEmpty);
    });

    testWidgets("Effects.of is null when disabled or missing", (tester) async {
      EffectsController? found;
      Widget probe() => Builder(builder: (context) {
        found = Effects.of(context);
        return const SizedBox();
      });
      final effects = EffectsController();
      await tester.pumpWidget(Effects(controller: effects, enabled: true, child: probe()));
      expect(found, effects);
      await tester.pumpWidget(Effects(controller: effects, enabled: false, child: probe()));
      expect(found, isNull);
      await tester.pumpWidget(probe());
      expect(found, isNull);
    });

    testWidgets("AI players pause after a card effect", (tester) async {
      final effects = EffectsController();
      expect(effects.cardEffectPauseMillis, 0);
      effects.cardBurst(1, CardEffect.trumped);
      final pause = EffectsController.pauseAfterCardEffect.inMilliseconds;
      // The pause is in real time, so it may have started to run down.
      expect(effects.cardEffectPauseMillis, inInclusiveRange(pause - 100, pause));
      // Slowed down along with the effects.
      timeDilation = 4;
      effects.cardBurst(1, CardEffect.trumped);
      expect(effects.cardEffectPauseMillis, inInclusiveRange(4 * pause - 100, 4 * pause));
      timeDilation = 1;
      effects.clear();
      await tester.pump(const Duration(seconds: 3));

      final disabled = EffectsController(enabled: false);
      disabled.cardBurst(1, CardEffect.trumped);
      expect(disabled.cardEffectPauseMillis, 0);
    });
  });

  group("Trick helpers", () {
    test("lastTrickCard finds the card in the current or previous trick", () {
      expect(lastTrickCard<SuitedCard>(TrickInProgress(0), [], 4), isNull);
      final current = TrickInProgress<SuitedCard>(3)..cards.addAll([c("AH"), c("2S")]);
      final inProgress = lastTrickCard(current, <Trick<SuitedCard>>[], 4)!;
      expect((inProgress.card, inProgress.player, inProgress.lead), (c("2S"), 0, c("AH")));
      final previous = [Trick(1, [c("KD"), c("3D"), c("4C"), c("5D")], 1)];
      final finished = lastTrickCard(TrickInProgress<SuitedCard>(1), previous, 4)!;
      expect((finished.card, finished.player, finished.lead), (c("5D"), 0, c("KD")));
    });

    test("isTrumpingIn", () {
      final spades = trumpSuitPredicate(Suit.spades);
      bool trumpingIn(String cards, {bool noTrump = false}) => isTrumpingIn([for (final s in cards.split(" ")) c(s)],
          noTrump ? null : spades, defaultTrickWinnerIndex, noTrump ? null : Suit.spades);
      expect(trumpingIn("AH 2S"), true);
      expect(trumpingIn("AS 2S"), false);
      expect(trumpingIn("AH 2H"), false);
      expect(trumpingIn("AH 2S", noTrump: true), false);
      expect(trumpingIn("AH"), false);
      // Only trumps that beat the trumps already played.
      expect(trumpingIn("AH 5S"), true);
      expect(trumpingIn("AH 5S 3S"), false);
      expect(trumpingIn("AH 5S 3S 7S"), true);
    });
  });

  group("CountingText", () {
    testWidgets("Counts up from the starting value", (tester) async {
      await pumpWithEffects(tester, EffectsController(), (layout) => const Center(child: CountingText(
          value: 100, from: 20, delay: Duration(milliseconds: 500), duration: Duration(milliseconds: 1000))));
      expect(find.text("20"), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 1000));
      final shown = int.parse(tester.widget<Text>(find.byType(Text)).data!);
      expect(shown, greaterThan(20));
      expect(shown, lessThan(100));
      await tester.pumpAndSettle();
      expect(find.text("100"), findsOneWidget);
    });

    testWidgets("Shows the value right away without effects", (tester) async {
      await tester.pumpWidget(const MaterialApp(home: CountingText(value: 100, from: 20)));
      expect(find.text("100"), findsOneWidget);
    });
  });

  group("Moods and petting", () {
    testWidgets("Mood bubbles are animated when effects are enabled", (tester) async {
      final moods = PlayerMoodController();
      moods[1] = Mood.veryHappy;
      moods[3] = Mood.mad;
      await pumpWithEffects(tester, EffectsController(), (layout) => PlayerMoods(layout: layout, moods: moods));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(AnimatedMoodBubble), findsNWidgets(2));
      expect(find.byType(ParticleField), findsNWidgets(2));
      moods.clear();
      await tester.pump();
      expect(find.byType(AnimatedMoodBubble), findsNothing);
    });

    testWidgets("Mood bubbles are plain without effects", (tester) async {
      final moods = PlayerMoodController();
      moods[1] = Mood.happy;
      await pumpWithEffects(tester, EffectsController(enabled: false), (layout) => PlayerMoods(layout: layout, moods: moods));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(MoodBubble), findsOneWidget);
      expect(find.byType(AnimatedMoodBubble), findsNothing);
    });

    testWidgets("Petting a cat makes hearts", (tester) async {
      final effects = EffectsController();
      var pets = 0;
      await pumpWithEffects(tester, effects, (layout) => Stack(children: [
        AiPlayerImage(layout: layout, playerIndex: 2, onTap: () => pets++),
      ]));
      await tester.tap(find.byType(AiPlayerImage));
      await tester.pump(const Duration(milliseconds: 100));
      expect(pets, 1);
      expect(effects.activeEffects.length, 1);
      expect(find.byType(ParticleField), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      expect(effects.activeEffects, isEmpty);
    });
  });

  testWidgets("Petting squishes the cat in place", (tester) async {
    for (final player in [1, 2, 3]) {
      await pumpWithEffects(tester, EffectsController(), (layout) => Stack(children: [
        AiPlayerImage(layout: layout, playerIndex: player, onTap: () {}),
      ]));
      final imageFinder = find.descendant(of: find.byType(AiPlayerImage), matching: find.byType(Image));
      final before = tester.getRect(imageFinder);
      await tester.tap(find.byType(AiPlayerImage));
      for (int i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        final rect = tester.getRect(imageFinder);
        // The image stretches a little, but its center barely moves.
        expect((rect.center - before.center).distance, lessThan(before.shortestSide * 0.12), reason: "player $player");
      }
      await tester.pump(const Duration(seconds: 2));
    }
  });

  testWidgets("Celebrations show a banner and particles, then go away", (tester) async {
    final effects = EffectsController();
    await pumpWithEffects(tester, effects, (layout) => const SizedBox());
    for (final style in Celebration.values) {
      effects.celebrate(title: "Shot the moon!", style: style, catImageIndex: 1);
      await tester.pump(const Duration(milliseconds: 800));
      expect(find.text("Shot the moon!"), findsNWidgets(2), reason: "$style");
      expect(find.byType(ParticleField), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
      expect(find.text("Shot the moon!"), findsNothing);
    }
    // Card bursts too.
    for (final effect in CardEffect.values) {
      effects.cardBurst(1, effect);
    }
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(ParticleField), findsNWidgets(CardEffect.values.length));
    await tester.pump(const Duration(seconds: 3));
    expect(find.byType(ParticleField), findsNothing);
  });

  group("Debug panel", () {
    testWidgets("A forced card effect is shown once, and can be replayed", (tester) async {
      final effects = EffectsController();
      await pumpWithEffects(tester, effects, (layout) => const SizedBox());
      expect(effects.burstForcedCardEffect(1), false);
      expect(effects.canReplayCardBurst, false);
      effects.forcedCardEffect = CardEffect.feathers;
      expect(effects.burstForcedCardEffect(2), true);
      expect(effects.forcedCardEffect, isNull);
      expect(effects.burstForcedCardEffect(2), false);
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(ParticleField), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      expect(find.byType(ParticleField), findsNothing);
      effects.replayLastCardBurst();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(ParticleField), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
    });

    testWidgets("Effects last longer in slow motion", (tester) async {
      final effects = EffectsController();
      await pumpWithEffects(tester, effects, (layout) => const SizedBox());
      timeDilation = 4;
      effects.cardBurst(1, CardEffect.gold);
      await tester.pump(const Duration(seconds: 4));
      expect(effects.activeEffects.length, 1);
      await tester.pump(const Duration(seconds: 9));
      expect(effects.activeEffects, isEmpty);
      timeDilation = 1;
    });

    testWidgets("The panel forces effects and sets the speed", (tester) async {
      final effects = EffectsController();
      await pumpWithEffects(tester, effects, (layout) => Align(
          alignment: Alignment.topRight, child: EffectsDebugPanel(controller: effects)));
      await tester.tap(find.byIcon(Icons.bug_report));
      await tester.pump();
      await tester.tap(find.text("ominous"));
      await tester.pump();
      expect(effects.forcedCardEffect, CardEffect.ominous);
      await tester.tap(find.text("ominous"));
      await tester.pump();
      expect(effects.forcedCardEffect, isNull);
      await tester.ensureVisible(find.widgetWithText(ChoiceChip, "¼x"));
      await tester.pump();
      await tester.tap(find.widgetWithText(ChoiceChip, "¼x"));
      await tester.pump();
      expect(timeDilation, 4);
      await tester.ensureVisible(find.widgetWithText(ChoiceChip, "1x"));
      await tester.pump();
      await tester.tap(find.widgetWithText(ChoiceChip, "1x"));
      await tester.pump();
      expect(timeDilation, 1);
    });
  });
  group("Round celebrations", () {
    testWidgets("Each celebration can be shown", (tester) async {
      final effects = EffectsController();
      await pumpWithEffects(tester, effects, (layout) => const SizedBox());
      for (final kind in RoundCelebration.values) {
        effects.celebrateRound(kind, catImageIndex: kind.showsCat ? 2 : null);
        await tester.pump(const Duration(milliseconds: 800));
        expect(find.byType(ParticleField), findsOneWidget, reason: "$kind");
        await tester.pump(const Duration(seconds: 4));
        expect(effects.activeEffects, isEmpty, reason: "$kind");
      }
    });

    testWidgets("A forced celebration is shown once, for the chosen cat", (tester) async {
      final effects = EffectsController();
      await pumpWithEffects(tester, effects, (layout) => const SizedBox());
      expect(effects.celebrateForcedRoundEnd([0, 1, 2, 3], delay: Duration.zero), isNull);
      effects.forceRoundCelebration(RoundCelebration.nilMade, player: 2);
      expect(effects.celebrateForcedRoundEnd([0, 3, 1, 2], delay: Duration.zero), EffectsController.celebrationDuration);
      expect(effects.forcedRoundCelebration, isNull);
      await tester.pump(const Duration(milliseconds: 800));
      expect(find.text("Nil made!"), findsWidgets);
      final catImage = find.byWidgetPredicate((w) => w is Image && w.image is AssetImage &&
          (w.image as AssetImage).assetName == catImageForIndex(1));
      expect(catImage, findsOneWidget);
      expect(effects.celebrateForcedRoundEnd([0, 1, 2, 3], delay: Duration.zero), isNull);
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets("Celebrations say how long until they're over", (tester) async {
      final effects = EffectsController();
      const delay = Duration(seconds: 1);
      expect(effects.celebrateRound(RoundCelebration.slam, delay: delay), delay + EffectsController.celebrationDuration);
      expect(effects.celebrateRound(RoundCelebration.bidMade, delay: delay), delay + EffectsController.bidMadeDuration);
      var ran = false;
      effects.runAfter(const Duration(seconds: 2), () => ran = true);
      await tester.pump(const Duration(milliseconds: 1900));
      expect(ran, false);
      await tester.pump(const Duration(milliseconds: 200));
      expect(ran, true);
      // Cancelled by clearing.
      ran = false;
      effects.runAfter(const Duration(seconds: 1), () => ran = true);
      effects.clear();
      await tester.pump(const Duration(seconds: 2));
      expect(ran, false);
      expect(EffectsController(enabled: false).celebrateRound(RoundCelebration.slam), Duration.zero);
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets("The panel plays celebrations and forces them at round end", (tester) async {
      final effects = EffectsController();
      await pumpWithEffects(tester, effects, (layout) => Align(
          alignment: Alignment.topRight, child: EffectsDebugPanel(controller: effects, catImageIndices: const [0, 1, 2, 3])));
      tester.view.physicalSize = const Size(1000, 1400);
      await tester.pump();
      await tester.tap(find.byIcon(Icons.bug_report));
      await tester.pump();
      await tester.ensureVisible(find.widgetWithText(ChoiceChip, "Grand slam"));
      await tester.pump();
      await tester.tap(find.widgetWithText(ChoiceChip, "Grand slam"));
      await tester.pump();
      await tester.ensureVisible(find.text("Play now"));
      await tester.pump();
      await tester.tap(find.text("Play now"));
      await tester.pump(const Duration(milliseconds: 800));
      expect(find.text("Grand slam!"), findsWidgets);
      await tester.pump(const Duration(seconds: 4));

      await tester.ensureVisible(find.widgetWithText(ChoiceChip, "Shot the moon"));
      await tester.pump();
      await tester.tap(find.widgetWithText(ChoiceChip, "Shot the moon"));
      await tester.pump();
      await tester.ensureVisible(find.widgetWithText(ChoiceChip, "Left cat"));
      await tester.pump();
      await tester.tap(find.widgetWithText(ChoiceChip, "Left cat"));
      await tester.pump();
      await tester.ensureVisible(find.text("At round end"));
      await tester.pump();
      await tester.tap(find.text("At round end"));
      await tester.pump();
      expect(effects.forcedRoundCelebration, RoundCelebration.moonShot);
      expect(effects.forcedCelebrationPlayer, 1);
      expect(find.text("Next round end: Shot the moon (cat)"), findsOneWidget);
    });
  });

  group("Sounds", () {
    testWidgets("Card effects and celebrations play sounds", (tester) async {
      final effects = EffectsController();
      final sounds = <EffectSound>[];
      effects.onSound = sounds.add;
      await pumpWithEffects(tester, effects, (layout) => const SizedBox());
      for (final effect in CardEffect.values) {
        effects.cardBurst(1, effect);
      }
      expect(sounds, [
        EffectSound.trump,
        EffectSound.queenOfSpades,
        EffectSound.celebration,
        EffectSound.celebration,
      ]);
      // Hearts breaking sounds when the heart shatters.
      await tester.pump(const Duration(milliseconds: 500));
      expect(sounds.last, EffectSound.heartsBroken);
      await tester.pump(const Duration(seconds: 3));
      sounds.clear();
      effects.celebrateRound(RoundCelebration.moonShot, delay: const Duration(seconds: 1));
      expect(sounds, isEmpty);
      await tester.pump(const Duration(milliseconds: 1100));
      expect(sounds, [EffectSound.celebration]);
      effects.celebrateRound(RoundCelebration.matchWon);
      effects.celebrateRound(RoundCelebration.bidMade);
      // Making your bid in Oh Hell is too common for a sound.
      expect(sounds, [EffectSound.celebration, EffectSound.victory]);
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets("No sounds when disabled or cleared", (tester) async {
      final effects = EffectsController();
      final sounds = <EffectSound>[];
      effects.onSound = sounds.add;
      effects.playSound(EffectSound.victory, delay: const Duration(seconds: 1));
      effects.clear();
      await tester.pump(const Duration(seconds: 2));
      effects.enabled = false;
      effects.cardBurst(1, CardEffect.trumped);
      effects.playSound(EffectSound.victory);
      expect(sounds, isEmpty);
    });
  });

  testWidgets("The broken heart cracks and shatters", (tester) async {
    final effects = EffectsController();
    await pumpWithEffects(tester, effects, (layout) => const SizedBox());
    effects.cardBurst(2, CardEffect.hearts);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(BrokenHeart), findsOneWidget);
    // Shards and little hearts appear after it breaks.
    for (int i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(BrokenHeart), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(BrokenHeart), findsNothing);
  });
}
