import 'package:cards_with_cats/cards/card.dart';
import 'package:cards_with_cats/cards/trick.dart';
import 'package:cards_with_cats/common_ui.dart';
import 'package:cards_with_cats/effects/effects.dart';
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
      expect(isTrumpingIn(c("2S"), c("AH"), spades), true);
      expect(isTrumpingIn(c("2S"), c("AS"), spades), false);
      expect(isTrumpingIn(c("2H"), c("AH"), spades), false);
      expect(isTrumpingIn(c("2S"), c("AH"), null), false);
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
}
