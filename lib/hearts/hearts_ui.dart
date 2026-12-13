import 'dart:async';
import 'dart:math';

import 'package:cards_with_cats/cards/trick.dart';
import 'package:cards_with_cats/soundeffects.dart';
import 'package:cards_with_cats/stats/stats_store.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../cards/round.dart';
import '../card_images.dart';
import '../common_ui.dart';
import '../effects/deal_animation.dart';
import '../effects/effects.dart';
import '../effects/pass_animation.dart';
import '../cards/card.dart';
import '../cards/rollout.dart';
import 'hearts.dart';
import 'hearts_ai.dart';
import 'hearts_stats.dart';

const debugOutput = false;

void printd(String msg) {
  if (debugOutput) print(msg);
}

SuitedCard computeCard(final CardToPlayRequest req) {
  final mcParams = MonteCarloParams(maxRounds: 20, rolloutsPerRound: 50, maxTimeMillis: 2500);
  final result = chooseCardMonteCarlo(req, mcParams, chooseCardAvoidingPoints, Random());
  printd("Computed play: ${result.toString()}");
  return result.bestCard;
}

class HeartsMatchDisplay extends StatefulWidget {
  final HeartsMatch Function() initialMatchFn;
  final HeartsMatch Function() createMatchFn;
  final void Function(HeartsMatch?) saveMatchFn;
  final void Function() mainMenuFn;
  final bool dialogVisible;
  final List<int> catImageIndices;
  final PlayerMoodController moodController;
  final Stream matchUpdateStream;
  final SoundEffectPlayer soundPlayer;
  final bool tintPointCards;
  final bool tintReceivedCards;
  final bool claimTricksEnabled;
  final bool endRoundWhenAllPointsTaken;
  final StatsStore statsStore;
  final CardImageSet cardImageSet;

  const HeartsMatchDisplay({
    Key? key,
    required this.initialMatchFn,
    required this.createMatchFn,
    required this.saveMatchFn,
    required this.mainMenuFn,
    required this.dialogVisible,
    required this.catImageIndices,
    required this.moodController,
    required this.matchUpdateStream,
    required this.soundPlayer,
    required this.tintPointCards,
    required this.tintReceivedCards,
    required this.claimTricksEnabled,
    required this.endRoundWhenAllPointsTaken,
    required this.statsStore,
    required this.cardImageSet,
  }) : super(key: key);

  @override
  _HeartsMatchState createState() => _HeartsMatchState();
}

class _HeartsMatchState extends State<HeartsMatchDisplay> {
  final rng = Random();
  var animationMode = AnimationMode.none;
  bool isClaimingRemainingTricks = false;
  bool isEndingRoundWithAllPointsTaken = false;
  var aiMode = AiMode.humanPlayer0;
  late HeartsMatch match;
  List<SuitedCard> selectedCardsToPass = [];
  // Set while showing the passed cards moving between players.
  PassedCardsInfo? passAnimationInfo;
  // Shared with the cat images, which can be petted.
  PlayerMoodController get playerMoods => widget.moodController;
  bool showScoreOverlay = false;
  late StreamSubscription matchUpdateSubscription;

  HeartsRound get round => match.currentRound;
  final handDisplayOrder = handOrderingDescendingInSuitOrder(
      [.hearts, .spades, .diamonds, .clubs]);

  @override
  void initState() {
    super.initState();
    match = widget.initialMatchFn();
    matchUpdateSubscription = widget.matchUpdateStream.listen((event) {
      if (event is HeartsMatch) {
        _updateMatch(event);
      }
    });
    _scheduleAiPlayIfNeeded();
  }

  @override
  void deactivate() {
    super.deactivate();
    matchUpdateSubscription.cancel();
  }

  void _updateMatch(HeartsMatch newMatch) {
    setState(() {
      match = newMatch;
      _startRound();
    });
  }

  void _startRound() {
    setState(() {
      _clearMoods();
      isClaimingRemainingTricks = false;
      isEndingRoundWithAllPointsTaken = false;
      if (round.isOver()) {
        match.finishRound();
      }
      if (match.isMatchOver()) {
        match = widget.createMatchFn();
      }
      selectedCardsToPass = [];
      passAnimationInfo = null;
    });
    widget.saveMatchFn(match);
  }

  void _scheduleAiPlayIfNeeded() {
    if (round.isOver()) {
      return;
    }
    if (round.currentPlayerIndex() != 0 && round.status == HeartsRoundStatus.playing) {
      _computeAiPlay(minDelayMillis: 750 + _cardEffectPauseMillis());
    }
  }

  void _computeAiPlay({required int minDelayMillis}) async {
    // Do this in a separate thread/isolate. Note: `compute` has an overhead of
    // several hundred milliseconds in debug mode, but not in release mode.
    final t1 = DateTime.now().millisecondsSinceEpoch;
    try {
      final card = await compute(computeCard, CardToPlayRequest.fromRound(round));
      final elapsed = DateTime.now().millisecondsSinceEpoch - t1;
      final delayMillis = max(0, minDelayMillis - elapsed);
      printd("Delaying for $delayMillis ms");
      Future.delayed(Duration(milliseconds: delayMillis), () => _playCard(card));
    } catch (ex) {
      print("*** Exception in isolate: $ex");
    }
  }

  void _playCard(final SuitedCard card) {
    // print(round.toJson());
    if (round.status == HeartsRoundStatus.playing) {
      setState(() {
        round.playCard(card);
        animationMode = AnimationMode.movingTrickCard;
      });
      widget.saveMatchFn(match);
      _updateStatsIfMatchOrRoundOver();
    }
  }

  void _updateStatsIfMatchOrRoundOver() async {
    if (round.isOver()) {
      final currentStats = (await widget.statsStore.readHeartsStats()) ?? HeartsStats.empty();
      var newStats = currentStats.updateFromRound(round);
      if (match.isMatchOver()) {
        newStats = newStats.updateFromMatch(match);
      }
      widget.statsStore.writeHeartsStats(newStats);
    }
  }

  void _clearMoods() {
    playerMoods.clear();
  }

  void _updateMoodsAfterTrick() {
    // print(round.toJson());
    playerMoods.clear();
    if (match.isMatchOver()) {
      final winners = match.winningPlayers();
      for (int i = 1; i < match.rules.numPlayers; i++) {
        playerMoods[i] = (winners.contains(i)) ? Mood.veryHappy : Mood.mad;
      }
    } else if (round.isOver()) {
      final points = round.pointsTaken();
      for (int i = 1; i < match.rules.numPlayers; i++) {
        if (points[i] <= 0) {
          playerMoods[i] = Mood.happy;
        } else if (points[i] >= 13) {
          playerMoods[i] = Mood.mad;
        }
      }
    } else {
      // Mad when taking QS, happy when taking JD.
      final trick = round.previousTricks.last;
      if (trick.winner != 0) {
        final hasQS = trick.cards.contains(queenOfSpades);
        final hasJD = round.rules.jdMinus10 &&
            trick.cards.contains(jackOfDiamonds);
        if (hasQS && !hasJD) {
          // Only mad if another player has taken a heart, otherwise might be trying to shoot.
          bool otherPlayerHasHeart = false;
          for (int i = 0; i < round.previousTricks.length - 1; i++) {
            final pt = round.previousTricks[i];
            if (pt.winner != trick.winner &&
                pt.cards.any((c) => c.suit == Suit.hearts)) {
              otherPlayerHasHeart = true;
              break;
            }
          }
          if (otherPlayerHasHeart) {
            playerMoods[trick.winner] = Mood.mad;
          }
        } else if (hasJD && !hasQS) {
          playerMoods[trick.winner] = Mood.happy;
        }
      }
    }
  }

  void _playSoundsForMoods() {
    bool hasHappy = playerMoods.containsValue(Mood.happy) || playerMoods.containsValue(Mood.veryHappy);
    bool hasMad = playerMoods.containsValue(Mood.mad);
    if (hasHappy) {
      widget.soundPlayer.playHappySound();
    }
    // Only happy sound if an AI player won the match.
    if (hasMad && (!match.isMatchOver() || !hasHappy)) {
      widget.soundPlayer.playMadSound();
    }
  }

  // Particles for notable cards: the Q♠, the J♦, and the first heart.
  // Extra time before an AI player plays, so a card effect isn't covered up
  // by the next card.
  int _cardEffectPauseMillis() => Effects.of(context)?.cardEffectPauseMillis ?? 0;

  void _showEffectsForLastTrickCard() {
    final effects = Effects.of(context);
    final last = lastTrickCard(round.currentTrick, round.previousTricks, round.rules.numPlayers);
    if (last != null && (effects?.burstForcedCardEffect(last.player) ?? false)) {
      return;
    }
    if (effects == null || last == null) {
      return;
    }
    final card = last.card;
    if (card == queenOfSpades) {
      effects.cardBurst(last.player, CardEffect.ominous);
    } else if (round.rules.jdMinus10 && card == jackOfDiamonds) {
      effects.cardBurst(last.player, CardEffect.gold);
    } else if (card.suit == Suit.hearts) {
      final heartsPlayed = [...round.previousTricks.expand((t) => t.cards), ...round.currentTrick.cards]
          .where((c) => c.suit == Suit.hearts).length;
      if (heartsPlayed == 1) {
        effects.cardBurst(last.player, CardEffect.hearts);
      }
    }
  }

  // When round end celebrations start, after the last trick is taken.
  static const _celebrationDelay = Duration(milliseconds: 1100);

  // Updates the cats' moods after a trick, and celebrates if the round is
  // over. The moods and their sounds wait until any celebration is done, so
  // they don't compete with it.
  void _updateMoodsAndCelebrate() {
    final celebration = _celebrateIfRoundOver();
    if (celebration <= Duration.zero) {
      _updateMoodsAfterTrick();
      _playSoundsForMoods();
      return;
    }
    playerMoods.clear();
    final roundAtEnd = round;
    Effects.of(context)?.runAfter(celebration, () {
      // Not if the next round has started, or a new match.
      if (mounted && identical(roundAtEnd, round)) {
        _updateMoodsAfterTrick();
        _playSoundsForMoods();
      }
    });
  }

  // Celebrations for shooting the moon and winning the match, shown as the
  // end of round dialog appears.
  // Returns how long until the celebration is over, or zero if there isn't one.
  Duration _celebrateIfRoundOver() {
    final effects = Effects.of(context);
    if (effects == null || !round.isOver()) {
      return Duration.zero;
    }
    if (effects.celebrateForcedRoundEnd(widget.catImageIndices, delay: _celebrationDelay) case final forced?) {
      return forced;
    }
    // At the end of the match, only celebrate winning it, and nothing if you lost.
    if (match.isMatchOver()) {
      if (match.winningPlayers().contains(0)) {
        return effects.celebrateRound(RoundCelebration.matchWon, delay: _celebrationDelay);
      }
      return Duration.zero;
    }
    final shooter = (round.rules.moonShooting == MoonShooting.disabled) ? null : moonShooter(round.previousTricks);
    if (shooter != null) {
      return effects.celebrateRound(RoundCelebration.moonShot,
          catImageIndex: shooter == 0 ? null : widget.catImageIndices[shooter], delay: _celebrationDelay);
    }
    return Duration.zero;
  }

  void _trickCardAnimationFinished() {
    _showEffectsForLastTrickCard();
    if (!round.isOver() && round.currentTrick.cards.isNotEmpty) {
      setState(() {
        animationMode = AnimationMode.none;
      });
      _scheduleAiPlayIfNeeded();
    } else {
      setState(() {
        animationMode = AnimationMode.movingTrickToWinner;
      });
      _updateMoodsAndCelebrate();
    }
  }

  void _trickToWinnerAnimationFinished() {
    setState(() {
      animationMode = AnimationMode.none;
    });
    if (_shouldEndRoundWithAllPointsTaken()) {
      setState(() {
        isEndingRoundWithAllPointsTaken = true;
      });
    }
    else if (_shouldLeaderClaimRemainingTricks()) {
      setState(() {
        isClaimingRemainingTricks = true;
      });
    }
    else {
      _scheduleAiPlayIfNeeded();
    }
  }

  void _passCards() {
    if (round.passDirection != 0) {
      final handBeforePass = List.of(round.players[0].hand);
      final passedCards = List.of(selectedCardsToPass);
      setState(() {
        for (int i = 0; i < round.rules.numPlayers; i++) {
          round.setPassedCardsForPlayer(0, selectedCardsToPass);
          final passReq = CardsToPassRequest(
            rules: round.rules,
            scoresBeforeRound: round.initialScores,
            hand: round.players[i].hand,
            direction: round.passDirection,
            numCards: round.rules.numPassedCards,
          );
          final cards = chooseCardsToPass(passReq);
          round.setPassedCardsForPlayer(i, cards);
        }
        round.passCards();
      });
      if (Effects.of(context) != null) {
        // The AI players wait until the animation is done.
        setState(() {
          passAnimationInfo = PassedCardsInfo(
            handBeforePass: handBeforePass,
            passedCards: passedCards,
            handAfterPass: List.of(round.players[0].hand),
            receivedCards: List.of(round.players[0].receivedCards),
            numPlayers: round.rules.numPlayers,
            passDirection: round.passDirection,
            numCardsPassed: round.rules.numPassedCards,
          );
        });
        return;
      }
    }
    _scheduleAiPlayIfNeeded();
  }

  void _passAnimationFinished() {
    if (passAnimationInfo == null) {
      return;
    }
    setState(() {
      passAnimationInfo = null;
    });
    _scheduleAiPlayIfNeeded();
  }

  bool _shouldLeaderClaimRemainingTricks() {
    return widget.claimTricksEnabled && shouldLeaderClaimRemainingTricks(round);
  }

  void _handleClaimTricksDialogOk() {
    claimRemainingTricks(round);
    _finishRoundAfterAutomaticEnd();
  }

  bool _shouldEndRoundWithAllPointsTaken() {
    return widget.endRoundWhenAllPointsTaken && round.allPointsTakenAndTricksRemaining();
  }

  void _handlePointsTakenDialogOk() {
    playOutRemainingTricks(round);
    _finishRoundAfterAutomaticEnd();
  }

  void _finishRoundAfterAutomaticEnd() {
    setState(() {
      isClaimingRemainingTricks = false;
      isEndingRoundWithAllPointsTaken = false;
    });
    widget.saveMatchFn(match);
    _updateStatsIfMatchOrRoundOver();
    _updateMoodsAndCelebrate();
  }

  bool _shouldIgnoreCardClick() {
    return (widget.dialogVisible || _shouldShowClaimTricksDialog() || _shouldShowPointsTakenDialog());
  }

  void handleHandCardClicked(final PlayingCard pc) {
    final card = pc as SuitedCard;
    printd(
        "Clicked ${card.toString()}, status: ${round.status}, index: ${round.currentPlayerIndex()}");
    if (_shouldIgnoreCardClick()) {
      return;
    }
    if (round.status == HeartsRoundStatus.playing && round.currentPlayerIndex() == 0) {
      if (round.legalPlaysForCurrentPlayer().contains(card)) {
        printd("Playing ${card.toString()}");
        _playCard(card);
      }
    } else if (round.status == HeartsRoundStatus.passing) {
      setState(() {
        if (selectedCardsToPass.contains(card)) {
          selectedCardsToPass.remove(card);
        } else if (selectedCardsToPass.length < round.rules.numPassedCards) {
          selectedCardsToPass.add(card);
        }
      });
    }
  }

  Map<SuitedCard, Color> cardBackgrounds() {
    Map<SuitedCard, Color> backgrounds = {};
    if (widget.tintPointCards) {
      for (final r in Rank.values) {
        backgrounds[SuitedCard(r, Suit.hearts)] = Colors.red.shade200;
      }
      backgrounds[queenOfSpades] = Colors.redAccent.shade200;
      if (round.rules.jdMinus10) {
        backgrounds[jackOfDiamonds] = Colors.amber;
      }
    }
    if (widget.tintReceivedCards) {
      if (round.players[0].hand.length == 13) {
        final receivedCards = round.players[0].receivedCards;
        for (final c in receivedCards) {
          backgrounds[c] = Colors.lightBlue.shade200;
        }
      }
    }
    return backgrounds;
  }

  Widget _playerCards(final Layout layout) {
    if (_shouldShowEndOfRoundDialog()) {
      // Could show points taken, but the UI gets crowded.
      /*
      bool useJD = round.rules.jdMinus10;
      Map<int, List<PlayingCard>> takenCards = {};
      for (final t in round.previousTricks) {
        List<PlayingCard> pointCards = t.cards.where(
            (c) => c == queenOfSpades || c.suit == Suit.hearts || (useJD && c == jackOfDiamonds)
        ).toList();
        if (pointCards.isNotEmpty) {
          if (!takenCards.containsKey(t.winner)) {
            takenCards[t.winner] = [];
          }
          takenCards[t.winner]!.addAll(pointCards);
        }
      }
      List<PlayerHandParams> handParams = takenCards.entries.map(
          (e) => PlayerHandParams(
            playerIndex: e.key,
            cards: e.value,
            highlightedCards: e.value,
          )).toList();
      return MultiplePlayerHandCards(
          layout: layout,
          playerHands: handParams,
          suitOrder: const [Suit.spades, Suit.diamonds, Suit.hearts, Suit.clubs],
      );
      */
      return const SizedBox();
    }
    final passInfo = passAnimationInfo;
    if (passInfo != null) {
      return PassCardsAnimation(
        layout: layout,
        info: passInfo,
        handOrdering: handDisplayOrder,
        cardBackgroundColors: cardBackgrounds(),
        dimmedCardsAfterPass: round.currentPlayerIndex() == 0
            ? round.players[0].hand.toSet().difference(round.legalPlaysForCurrentPlayer().toSet())
            : round.players[0].hand.toSet(),
        onFinished: _passAnimationFinished,
      );
    }
    List<PlayerHandParams> handParams = [];
    // Always show human player's hand.
    List<SuitedCard> humanCards = round.players[0].hand;
    bool isHumanTurn = round.status == HeartsRoundStatus.playing && round.currentPlayerIndex() == 0;
    List<SuitedCard> highlightedCards = [];
    if (isHumanTurn) {
      highlightedCards = round.legalPlaysForCurrentPlayer();
    } else if (round.status == HeartsRoundStatus.passing) {
      highlightedCards = humanCards.where((c) => !selectedCardsToPass.contains(c)).toList();
    }

    final playerTrickCard = lastCardPlayedByPlayer(
      playerIndex: 0,
      numberOfPlayers: round.numberOfPlayers,
      currentTrick: round.currentTrick,
      previousTricks: round.previousTricks,
    );
    final previousPlayerCards = (playerTrickCard != null) ? [...humanCards, playerTrickCard] : null;
    // Flutter needs a key property to determine whether the PlayerHandCards
    // component has changed between renders.
    var key = "H${humanCards.map((c) => c.toString()).join()}";
    if (playerTrickCard != null) {
      key += ":${playerTrickCard.toString()}";
    }

    handParams.add(PlayerHandParams(
      key: Key(key),
      playerIndex: 0,
      cards: humanCards,
      highlightedCards: highlightedCards,
      animateFromCards: previousPlayerCards,
      onCardClicked: handleHandCardClicked,
    ));

    if (_shouldShowClaimTricksDialog()) {
      handParams.addAll((const [1, 2, 3]).map((p) => PlayerHandParams(
        playerIndex: p,
        cards: round.players[p].hand,
        highlightedCards: p == round.currentTrick.leader ? round.players[p].hand : const [],
      )));
    }

    return MultiplePlayerHandCards(
        layout: layout,
        playerHands: handParams,
        handOrdering: handDisplayOrder,
        cardBackgroundColors: cardBackgrounds(),
    );
  }

  Widget _trickCards(final Layout layout) {
    return TrickCards(
      layout: layout,
      currentTrick: round.currentTrick,
      previousTricks: round.previousTricks,
      animationMode: animationMode,
      numPlayers: round.rules.numPlayers,
      displayedHands: [DisplayedHand(playerIndex: 0, cards: round.players[0].hand)],
      handOrdering: handDisplayOrder,
      onTrickCardAnimationFinished: _trickCardAnimationFinished,
      onTrickToWinnerAnimationFinished: _trickToWinnerAnimationFinished,
      cardBackgroundColors: cardBackgrounds(),
    );
  }

  List<String> _currentRoundScoreMessages() {
    if (round.status == HeartsRoundStatus.passing) {
      return List.generate(round.rules.numPlayers, (i) => "Score: ${round.initialScores[i]}");
    }
    final messages = <String>[];
    for (int i = 0; i < round.rules.numPlayers; i++) {
      bool hasQS = false;
      bool hasJD = false;
      int numHearts = 0;
      for (final t in round.previousTricks) {
        if (t.winner == i) {
          if (t.cards.contains(queenOfSpades)) {
            hasQS = true;
          }
          if (round.rules.jdMinus10 && t.cards.contains(jackOfDiamonds)) {
            hasJD = true;
          }
          numHearts += t.cards.where((c) => c.suit == Suit.hearts).length;
        }
      }
      String taken = [if (hasQS) "Q♠", if (hasJD) "J♦", "$numHearts♥"].join(", ");
      messages.add("Score: ${round.initialScores[i]}\nTaken: $taken");
    }
    return messages;
  }

  bool shouldShowScoreOverlay() {
    return showScoreOverlay && !widget.dialogVisible && !round.isOver();
  }

  bool shouldShowScoreOverlayToggle() {
    return !widget.dialogVisible && !round.isOver();
  }

  bool _shouldShowNoPassingMessage() {
    return round.passDirection == 0 &&
        round.previousTricks.isEmpty &&
        round.currentTrick.cards.isEmpty;
  }

  bool _shouldShowPassDialog() {
    return !widget.dialogVisible &&
        (round.status == HeartsRoundStatus.passing || _shouldShowNoPassingMessage());
  }

  bool _shouldShowClaimTricksDialog() {
    return !widget.dialogVisible && isClaimingRemainingTricks;
  }

  bool _shouldShowPointsTakenDialog() {
    return !widget.dialogVisible && isEndingRoundWithAllPointsTaken;
  }

  bool _shouldShowEndOfRoundDialog() {
    return !widget.dialogVisible && round.isOver();
  }

  void _showMainMenuAfterMatch() {
    widget.saveMatchFn(null);
    widget.mainMenuFn();
  }

  @override
  Widget build(BuildContext context) {
    final layout = computeLayout(context, cardImageSet: widget.cardImageSet);

    return DealingTransition(
      layout: layout,
      roundId: round,
      isNewRound: round.previousTricks.isEmpty && round.currentTrick.cards.isEmpty,
      numPlayers: round.rules.numPlayers,
      cardsPerPlayer: round.players[0].hand.length,
      humanCards: round.players[0].hand,
      handOrdering: handDisplayOrder,
      cardBackgroundColors: cardBackgrounds(),
      child: Stack(
      children: <Widget>[
        _playerCards(layout),
        _trickCards(layout),

        if (_shouldShowPassDialog())
          PassCardsDialog(
            layout: layout,
            round: round,
            selectedCards: selectedCardsToPass,
            onConfirm: _passCards,
          ),
        if (_shouldShowClaimTricksDialog())
          ClaimRemainingTricksDialog(onOk: _handleClaimTricksDialogOk),
        if (_shouldShowPointsTakenDialog())
          ClaimRemainingTricksDialog(onOk: _handlePointsTakenDialogOk, message: "All points have been taken"),
        if (_shouldShowEndOfRoundDialog())
          EndOfRoundDialog(
            layout: layout,
            match: match,
            onContinue: _startRound,
            onMainMenu: _showMainMenuAfterMatch,
            catImageIndices: widget.catImageIndices,
          ),
        if (shouldShowScoreOverlay())
          PlayerMessagesOverlay(layout: layout, messages: _currentRoundScoreMessages()),
        if (shouldShowScoreOverlayToggle()) scoreToggleIconButton(
          layout: layout,
          onPressed: () {
            setState(() {
              showScoreOverlay = !showScoreOverlay;
            });
          },
          showingScore: showScoreOverlay,
        ),
        // Text("${match.scores} ${round.status} ${_shouldShowPassDialog()}"),
      ],
    ));
  }
}

const dialogBackgroundColor = Color.fromARGB(0x80, 0xd8, 0xd8, 0xd8);

Widget _paddingAll(final double paddingPx, final Widget child) {
  return Padding(padding: EdgeInsets.all(paddingPx), child: child);
}

class PassCardsDialog extends StatelessWidget {
  final Layout layout;
  final HeartsRound round;
  final List<SuitedCard> selectedCards;
  final Function() onConfirm;

  const PassCardsDialog(
      {Key? key,
      required this.layout,
      required this.round,
      required this.selectedCards,
      required this.onConfirm})
      : super(key: key);

  String passMessage() {
    switch (round.passDirection) {
      case 0:
        return "No passing this round";
      case 1:
        return "Choose ${round.rules.numPassedCards} cards to pass left";
      case 2:
        return "Choose ${round.rules.numPassedCards} cards to pass across";
      case 3:
        return "Choose ${round.rules.numPassedCards} cards to pass right";
      default:
        throw AssertionError("Bad pass direction: ${round.passDirection}");
    }
  }

  bool isButtonEnabled() {
    return round.passDirection == 0 || selectedCards.length == round.rules.numPassedCards;
  }

  String buttonLabel() {
    if (round.passDirection == 0) {
      return "Start round";
    }
    final remaining = round.rules.numPassedCards - selectedCards.length;
    return remaining == 0 ? "Pass cards" : "Select $remaining more";
  }

  @override
  Widget build(BuildContext context) {
    const textStyle = TextStyle(fontSize: 14);
    final halfPadding = textStyle.fontSize! * 0.75;
    return Center(
      child: Transform.scale(scale: layout.dialogScale(), child: Dialog(
        backgroundColor: dialogBackgroundColor,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(height: halfPadding),
            _paddingAll(halfPadding, Text(passMessage(), style: textStyle)),
            _paddingAll(
                halfPadding,
                ElevatedButton(
                  onPressed: isButtonEnabled() ? onConfirm : null,
                  child: Text(buttonLabel()),
                )),
            SizedBox(height: halfPadding),
          ],
        ),
      ),
    ));
  }
}

class EndOfRoundDialog extends StatelessWidget {
  final Layout layout;
  final HeartsMatch match;
  final Function() onContinue;
  final Function() onMainMenu;
  final List<int> catImageIndices;

  const EndOfRoundDialog({
    Key? key,
    required this.layout,
    required this.match,
    required this.onContinue,
    required this.onMainMenu,
    required this.catImageIndices,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final scores = match.currentRound.pointsTaken();
    const headerFontSize = 14.0;
    const pointsFontSize = headerFontSize * 1.2;
    const cellPad = 4.0;

    Widget pointsCell(Object p) => _paddingAll(cellPad,
        Text(p.toString(), textAlign: TextAlign.right, style: const TextStyle(fontSize: pointsFontSize)));

    Widget headerCell(String msg) => _paddingAll(
        cellPad,
        Text(msg,
            textAlign: TextAlign.right,
            style: const TextStyle(fontSize: headerFontSize, fontWeight: FontWeight.bold)));

    Widget catImageCell(int imageIndex) {
      const imageHeight = headerFontSize * 1.3;
      const leftPadding = headerFontSize * 1.1;
      return Padding(
          padding: const EdgeInsets.only(left: leftPadding),
          child: Image.asset(catImageForIndex(imageIndex), height: imageHeight));
    }

    TableRow pointsRow(String title, List<Object> points) => TableRow(children: [
          _paddingAll(cellPad, headerCell(title)),
          ...points.map((p) => _paddingAll(cellPad, pointsCell(p.toString())))
        ]);

    // Points that count up from `from` when the dialog appears.
    TableRow countingRow(String title, List<int> points, List<int> from, Duration delay) => TableRow(children: [
          _paddingAll(cellPad, headerCell(title)),
          for (int i = 0; i < points.length; i++)
            _paddingAll(cellPad, _paddingAll(cellPad, CountingText(
                value: points[i], from: from[i], delay: delay,
                textAlign: TextAlign.right, style: const TextStyle(fontSize: pointsFontSize))))
        ]);

    String matchOverMessage() {
      final p = match.winningPlayers();
      if (p.contains(0)) {
        return (p.length == 1) ? "You win!" : "You tied for the win!";
      }
      return "You lose :(";
    }

    Widget matchOverRow() {
      return Row(
        mainAxisAlignment: MainAxisAlignment.center,
        mainAxisSize: MainAxisSize.min,
        children: [
          _paddingAll(
              10,
              Text(matchOverMessage(),
                  style: const TextStyle(fontSize: 26))),
        ],
      );
    }

    const countingDelay = Duration(milliseconds: 600);
    final round = match.currentRound;
    final shooter = (round.rules.moonShooting == MoonShooting.disabled) ? null : moonShooter(round.previousTricks);

    Widget moonShootRow() {
      const moonMessageStyle = TextStyle(fontSize: 18);
      return Padding(padding: const EdgeInsets.only(top: 10), child:
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (shooter == 0)
              const Text("You", style: moonMessageStyle)
            else
              Image.asset(catImageForIndex(catImageIndices[shooter!]), height: moonMessageStyle.fontSize! * 1.3),
            const Text(" shot the moon!", style: moonMessageStyle),
          ],
        ));
    }

    final dialog = Center(
        child: Transform.scale(scale: layout.dialogScale(), child: Dialog(
            insetPadding: EdgeInsets.zero,
            backgroundColor: dialogBackgroundColor,
            child: FittedBox(fit: .scaleDown, child: Column(mainAxisSize: MainAxisSize.min, children: [
              if (match.isMatchOver()) matchOverRow(),
              if (shooter != null) moonShootRow(),
              _paddingAll(
                  10,
                  Table(
                    defaultVerticalAlignment: TableCellVerticalAlignment.middle,
                    defaultColumnWidth: const IntrinsicColumnWidth(),
                    children: [
                      TableRow(children: [
                        _paddingAll(cellPad, headerCell("")),
                        _paddingAll(cellPad, headerCell("You")),
                        _paddingAll(cellPad, catImageCell(catImageIndices[1])),
                        _paddingAll(cellPad, catImageCell(catImageIndices[2])),
                        _paddingAll(cellPad, catImageCell(catImageIndices[3])),
                      ]),
                      pointsRow("Previous", match.currentRound.initialScores),
                      countingRow("Round score", scores, List.filled(scores.length, 0), countingDelay),
                      countingRow("Total score", match.scores, match.currentRound.initialScores, countingDelay * 2.5),
                    ],
                  )),
              if (match.isMatchOver())
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _paddingAll(
                        15,
                        ElevatedButton(
                          onPressed: onContinue,
                          child: const Text("Rematch"),
                        )),
                    _paddingAll(
                        15,
                        ElevatedButton(
                          onPressed: onMainMenu,
                          child: const Text("Main Menu"),
                        )),
                  ],
                ),
              if (!match.isMatchOver())
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _paddingAll(
                        15,
                        ElevatedButton(
                          onPressed: onContinue,
                          child: const Text("Continue"),
                        ))
                  ],
                ),
            ])))));

    return TweenAnimationBuilder<double>(
      tween: Tween(begin: -1.0, end: 1.0),
      duration: const Duration(milliseconds: 1000),
      child: dialog,
      builder: (context, val, child) => Opacity(opacity: val.clamp(0.0, 1.0), child: child),
    );
  }
}
