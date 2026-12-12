import 'dart:math';

import 'package:cards_with_cats/cards/card.dart';
import 'package:cards_with_cats/cards/trick.dart';
import 'package:cards_with_cats/common_ui.dart';
import 'package:cards_with_cats/hearts/hearts.dart';
import 'package:cards_with_cats/hearts/hearts_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// A finished match round where each trick has one rank in every suit. Hearts
// and Q♠ go to `pointsWinner` if given, otherwise to the player matching the
// trick index.
HeartsMatch matchWithFinishedRound({int? pointsWinner, MoonShooting moonShooting = MoonShooting.opponentsPlus26}) {
  final rules = HeartsRuleSet()..moonShooting = moonShooting;
  final match = HeartsMatch(rules, Random(1));
  final round = match.currentRound;
  round.status = HeartsRoundStatus.playing;
  for (final p in round.players) {
    p.hand = [];
  }
  final ranks = Rank.values.where((r) => r.index >= Rank.two.index).toList();
  round.previousTricks = [
    for (int i = 0; i < ranks.length; i++)
      Trick(0, [for (final s in [Suit.clubs, Suit.diamonds, Suit.hearts, Suit.spades]) SuitedCard(ranks[i], s)],
          pointsWinner ?? i % 4),
  ];
  return match;
}

Future<void> pumpDialog(WidgetTester tester, HeartsMatch match) async {
  tester.view.physicalSize = const Size(1000, 750);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) => EndOfRoundDialog(
    layout: computeLayout(context),
    match: match,
    onContinue: () {},
    onMainMenu: () {},
    catImageIndices: const [0, 1, 2, 3],
  )))));
  await tester.pump(const Duration(milliseconds: 1000));
}

Finder moonMessageImages() => find.descendant(
    of: find.ancestor(of: find.text(" shot the moon!"), matching: find.byType(Row)).first,
    matching: find.byType(Image));

void main() {
  testWidgets("Human shoots the moon", (tester) async {
    final match = matchWithFinishedRound(pointsWinner: 0);
    expect(match.currentRound.isOver(), true);
    await pumpDialog(tester, match);
    expect(find.text(" shot the moon!"), findsOneWidget);
    // Also in the table header.
    expect(find.text("You"), findsNWidgets(2));
    expect(moonMessageImages(), findsNothing);
  });

  testWidgets("AI player shoots the moon", (tester) async {
    await pumpDialog(tester, matchWithFinishedRound(pointsWinner: 2));
    expect(find.text(" shot the moon!"), findsOneWidget);
    expect(find.text("You"), findsOneWidget);
    final images = moonMessageImages();
    expect(images, findsOneWidget);
    expect((tester.widget<Image>(images).image as AssetImage).assetName, catImageForIndex(2));
  });

  testWidgets("No message without shooting the moon", (tester) async {
    await pumpDialog(tester, matchWithFinishedRound());
    expect(find.text(" shot the moon!"), findsNothing);
  });

  testWidgets("No message if shooting the moon is disabled", (tester) async {
    await pumpDialog(tester, matchWithFinishedRound(pointsWinner: 1, moonShooting: MoonShooting.disabled));
    expect(find.text(" shot the moon!"), findsNothing);
  });
}
