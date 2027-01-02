import "package:cards_with_cats/bridge/bridge.dart";
import "package:cards_with_cats/bridge/hand_estimate.dart";
import "package:cards_with_cats/bridge/sayc/sayc_bidding.dart";
import "package:cards_with_cats/bridge/sayc/selfplay.dart";
import "package:cards_with_cats/cards/card.dart";
import "package:flutter_test/flutter_test.dart";

const exampleHandString = "AS QS 3S 2S KH 6H AD 4D 3D 2D 4C 3C 2C";

List<SuitedCard> hand(String spades, String hearts, String diamonds, String clubs) {
  return parseHand("$spades $hearts $diamonds $clubs");
}

/// The opening bid for a hand given in suit-group parts ('-' for a void).
String openingBid(String spades, String hearts, String diamonds, String clubs,
    {List<String> history = const []}) {
  final result = selectSaycBid(
    hand(spades, hearts, diamonds, clubs),
    history.map(BidAction.fromString).toList(),
  );
  return result.action.toString();
}

void main() {
  group("hand parsing", () {
    test("card list and suit groups parse identically", () {
      final a = parseHand(exampleHandString);
      final b = parseHand("AQ32 K6 A432 432");
      expect(a.toSet(), b.toSet());
    });

    test("void parses as dash", () {
      final h = parseHand("AKQJT98765432 - - -");
      expect(h.length, 13);
      expect(h.every((c) => c.suit == Suit.spades), true);
    });

    test("group string round trip", () {
      expect(handGroupString(parseHand("AQ32 K6 A432 432")), "AQ32 K6 A432 432");
      expect(handGroupString(parseHand("AKQJT98765432 - - -")),
          "AKQJT98765432 - - -");
    });

    test("wrong card count rejected", () {
      expect(() => HandAnalysis(parseHand("AS KS QS")), throwsArgumentError);
    });

    test("duplicate cards rejected", () {
      expect(
          () => HandAnalysis(
              parseHand("AS AS QS JS TS 9S 8S 7S 6S 5S 4S 3S 2S")),
          throwsArgumentError);
    });
  });

  group("hand evaluation", () {
    test("high card points", () {
      expect(HandAnalysis(parseHand(exampleHandString)).hcp, 13);
    });

    test("total points add length", () {
      final h = HandAnalysis(hand("AQJ432", "A32", "32", "32"));
      expect(h.hcp, 11);
      expect(h.totalPoints, 13);
    });

    test("balanced shapes", () {
      expect(HandAnalysis(hand("AQ3", "KJ4", "QJ32", "K74")).isBalanced, true);
      expect(HandAnalysis(hand("AQ32", "KJ32", "A32", "32")).isBalanced, true);
      expect(HandAnalysis(hand("AQJ32", "KJ4", "QJ3", "K7")).isBalanced, true);
      expect(HandAnalysis(hand("AKJ43", "A432", "K32", "2")).isBalanced, false);
      expect(HandAnalysis(hand("32", "AKJ43", "K432", "A3")).isBalanced, false);
    });

    test("stoppers", () {
      final withStoppers = HandAnalysis(hand("A2", "K32", "Q432", "J432"));
      expect(withStoppers.hasStopper(Suit.spades), true); // A
      expect(withStoppers.hasStopper(Suit.hearts), true); // Kxx
      expect(withStoppers.hasStopper(Suit.diamonds), true); // Qxxx
      expect(withStoppers.hasStopper(Suit.clubs), true); // Jxxx
      final without = HandAnalysis(hand("432", "Q2", "J32", "87654"));
      expect(without.hasStopper(Suit.spades), false);
      expect(without.hasStopper(Suit.hearts), false); // Qx too short
      expect(without.hasStopper(Suit.diamonds), false); // Jxx too short
      expect(without.hasStopper(Suit.clubs), false);
    });

    test("aces", () {
      expect(HandAnalysis(hand("A2", "AKJT", "Q32", "9876")).aces, 2);
    });
  });

  group("notrump openings", () {
    test("1NT with 15-17 balanced", () {
      expect(openingBid("AQ3", "KJ4", "QJ32", "K74"), "1NT"); // 16
      expect(openingBid("AQ3", "KJ4", "QJ32", "Q74"), "1NT"); // 15
      expect(openingBid("AQ3", "KJ4", "QJ32", "A74"), "1NT"); // 17
    });

    test("1NT allowed with a 5-card major", () {
      expect(openingBid("AQJ32", "KJ4", "QJ3", "K7"), "1NT"); // 17, 5-3-3-2
    });

    test("14 balanced opens a suit", () {
      expect(openingBid("AQ3", "KJ4", "QJ32", "J74"), "1D");
    });

    test("18-19 balanced opens a suit", () {
      expect(openingBid("AQ3", "KJ4", "QJ32", "KQ4"), "1D"); // 18
    });

    test("2NT with 20-21", () {
      expect(openingBid("AQ3", "KJ4", "AQ32", "KJ4"), "2NT"); // 20
      expect(openingBid("AQ3", "KJ4", "AQ32", "KQ4"), "2NT"); // 21
    });
  });

  group("strong two clubs", () {
    test("22 balanced opens 2C, not 2NT", () {
      expect(openingBid("AKJ4", "AQ3", "KQ3", "K32"), "2C"); // 22
    });

    test("strong unbalanced opens 2C", () {
      expect(openingBid("AKQJ32", "AKQ", "A32", "2"), "2C"); // 23
    });
  });

  group("one-level suit openings", () {
    test("1S with five spades", () {
      expect(openingBid("AKJ43", "A432", "K32", "2"), "1S"); // 15
    });

    test("1H with five hearts", () {
      expect(openingBid("32", "AKJ43", "K432", "A3"), "1H"); // 15, 2-5-4-2
    });

    test("five-five majors opens spades", () {
      expect(openingBid("AKJ43", "KQ432", "32", "2"), "1S");
    });

    test("longer major wins", () {
      expect(openingBid("AKJ43", "KQJ432", "2", "2"), "1H");
    });

    test("light opening with length points", () {
      expect(openingBid("AQJ432", "A32", "32", "32"), "1S"); // 11 HCP + 2
    });

    test("longer minor", () {
      expect(openingBid("A2", "K32", "AQJ32", "432"), "1D");
      expect(openingBid("A32", "K3", "432", "AQJ32"), "1C");
    });

    test("four-four minors opens 1D, three-three opens 1C", () {
      expect(openingBid("A32", "K3", "QJ32", "QJ32"), "1D");
      expect(openingBid("AJ32", "KQ3", "432", "K32"), "1C");
    });

    test("4=4=3=2 opens 1D with three", () {
      expect(openingBid("AQ32", "KJ32", "A32", "32"), "1D"); // 14
    });

    test("example hand opens 1D", () {
      final result = selectSaycBid(parseHand(exampleHandString), []);
      expect(result.action.toString(), "1D");
    });
  });

  group("preempts", () {
    test("weak twos", () {
      expect(openingBid("KQJ432", "32", "432", "32"), "2S"); // 6
      expect(openingBid("32", "AKJ432", "432", "32"), "2H"); // 8
      expect(openingBid("32", "432", "AQJ432", "32"), "2D"); // 7
    });

    test("no weak two clubs", () {
      expect(openingBid("32", "432", "32", "KQJ432"), "Pass");
    });

    test("three level with a seven-card suit", () {
      expect(openingBid("2", "32", "KQJ6543", "432"), "3D"); // 6
    });

    test("preempt beats light opening", () {
      // 10 HCP + 3 length = 13 total, but 5-10 HCP preempts first.
      expect(openingBid("2", "32", "AKJ6543", "Q32"), "3D");
      expect(openingBid("2", "32", "AKQ6543", "Q32"), "1D"); // 11 HCP
    });

    test("four level with an eight-card suit", () {
      expect(openingBid("KQJ65432", "32", "32", "2"), "4S"); // 6
    });

    test("weak hand with a five-card suit passes", () {
      expect(openingBid("KQJ43", "432", "432", "32"), "Pass");
    });

    test("too weak to preempt", () {
      expect(openingBid("2", "32", "J865432", "432"), "Pass");
    });
  });

  group("pass as opener", () {
    test("weak flat hand passes", () {
      expect(openingBid("Q32", "J432", "Q32", "432"), "Pass"); // 5
    });

    test("twelve balanced passes", () {
      expect(openingBid("K32", "QJ32", "K32", "K32"), "Pass"); // 12
    });

    test("opens in later seats after passes", () {
      expect(
          openingBid("AKJ43", "A432", "K32", "2", history: ["pass"]), "1S");
      expect(
          openingBid("AKJ43", "A432", "K32", "2",
              history: ["pass", "pass", "pass"]),
          "1S");
    });
  });

  group("responses to major openings", () {
    test("single raise with three trumps", () {
      final result = selectSaycBid(hand("K32", "Q432", "K32", "432"),
          [BidAction.fromString("1S"), BidAction.pass()]);
      expect(result.action.toString(), "2S");
      expect(result.meaning.totalPoints, const Range(low: 6, high: 10));
      expect(result.meaning.suitLengths[Suit.spades], const Range(low: 3));
    });

    test("raise preferred over new suit", () {
      expect(openingBid("KQ32", "K32", "Q432", "32", history: ["1H", "pass"]),
          "2H");
    });

    test("limit raise", () {
      expect(openingBid("K32", "K432", "KJ32", "Q2", history: ["1S", "pass"]),
          "3S");
    });

    test("Jacoby 2NT", () {
      final result = selectSaycBid(hand("K432", "A432", "AK2", "32"),
          [BidAction.fromString("1S"), BidAction.pass()]);
      expect(result.action.toString(), "2NT");
      expect(result.meaning.artificial, true);
      expect(result.meaning.suitLengths[Suit.spades], const Range(low: 4));
    });

    test("splinter 3S over 1H", () {
      final result = selectSaycBid(hand("2", "AK32", "A432", "K432"),
          [BidAction.fromString("1H"), BidAction.pass()]);
      expect(result.action.toString(), "3S");
      expect(result.meaning.artificial, true);
      expect(result.meaning.suitLengths[Suit.hearts], const Range(low: 4));
      expect(result.meaning.suitLengths[Suit.spades], const Range(high: 1));
      expect(result.meaning.totalPoints, const Range(low: 12, high: 15));
    });

    test("splinter 4C over 1S", () {
      final result = selectSaycBid(hand("K432", "AK32", "A5432", "-"),
          [BidAction.fromString("1S"), BidAction.pass()]);
      expect(result.action.toString(), "4C");
      expect(result.meaning.artificial, true);
      expect(result.meaning.suitLengths[Suit.spades], const Range(low: 4));
      expect(result.meaning.suitLengths[Suit.clubs], const Range(high: 1));
      expect(result.meaning.totalPoints, const Range(low: 12, high: 15));
    });

    test("opener continues correctly after a splinter", () {
      final splintered = ["1H", "pass", "3S", "pass"];
      // Minimum: sign off in game (not a "raise" of the singleton!).
      expect(openingBid("Q432", "AKJ43", "K2", "32", history: splintered),
          "4H"); // 15
      // Slam interest opposite the shortness: Blackwood.
      expect(openingBid("32", "AKJ43", "AK32", "K2", history: splintered),
          "4NT"); // 19
    });

    test("splinter Blackwood sequence completes", () {
      // Responder answers aces...
      expect(
          openingBid("2", "AK32", "A432", "K432",
              history: ["1H", "pass", "3S", "pass", "4NT", "pass"]),
          "5H"); // 2 aces
      // ...and opener places the contract.
      expect(
          openingBid("32", "AKJ43", "AK32", "K2", history: [
            "1H", "pass", "3S", "pass", "4NT", "pass", "5H", "pass"
          ]),
          "6H"); // 2 + 2 aces
      expect(
          openingBid("32", "KQJ43", "AK32", "K2", history: [
            "1H", "pass", "3S", "pass", "4NT", "pass", "5D", "pass"
          ]),
          "5H"); // 1 + 1 aces: sign off
    });

    test("contested three-level free bid is not a splinter", () {
      // 1H (3C) 3S is a natural free bid; opener raises real spades.
      expect(
          openingBid("Q432", "AKJ43", "K2", "32",
              history: ["1H", "3C", "3S", "pass"]),
          "4S");
    });

    test("16+ with shortness prefers Jacoby 2NT to a splinter", () {
      expect(openingBid("2", "AK32", "AK32", "KQ32", history: ["1H", "pass"]),
          "2NT"); // 18: above the splinter cap
    });

    test("game-forcing hand with three trumps bids new suit", () {
      expect(openingBid("K32", "AQ32", "A432", "32", history: ["1S", "pass"]),
          "2D");
    });

    test("one spade over one heart", () {
      expect(openingBid("KQ32", "32", "Q432", "J32", history: ["1H", "pass"]),
          "1S");
    });

    test("1NT response with no fit", () {
      final result = selectSaycBid(hand("32", "K432", "Q432", "K32"),
          [BidAction.fromString("1S"), BidAction.pass()]);
      expect(result.action.toString(), "1NT");
      expect(result.meaning.suitLengths[Suit.spades], const Range(high: 2));
    });

    test("two hearts over one spade shows five", () {
      final result = selectSaycBid(hand("32", "AKJ32", "432", "Q32"),
          [BidAction.fromString("1S"), BidAction.pass()]);
      expect(result.action.toString(), "2H");
      expect(result.meaning.suitLengths[Suit.hearts], const Range(low: 5));
    });

    test("two clubs over one heart", () {
      expect(openingBid("K32", "32", "A32", "KQ432", history: ["1H", "pass"]),
          "2C");
    });

    test("pass with a weak hand", () {
      expect(openingBid("432", "5432", "432", "432", history: ["1S", "pass"]),
          "Pass");
    });
  });

  group("preemptive major raises", () {
    test("jump to game with 5+ trumps and less than Jacoby strength", () {
      // 6 total points: preempt.
      expect(openingBid("QT932", "32", "K432", "32", history: ["1S", "pass"]),
          "4S");
      // 11 total: still the preemptive raise, not a limit raise — with a
      // ten-card fit the partnership belongs in game.
      expect(openingBid("KT932", "32", "KQ42", "Q2", history: ["1S", "pass"]),
          "4S");
      // 12 with a singleton still splinters; 13+ still goes through
      // Jacoby 2NT.
      expect(openingBid("KT932", "2", "KQJ2", "Q32", history: ["1S", "pass"]),
          "4H");
      expect(openingBid("KT932", "A2", "KQ42", "Q2", history: ["1S", "pass"]),
          "2NT");
      // Only four trumps: the normal single raise.
      expect(openingBid("T932", "A32", "Q432", "32", history: ["1S", "pass"]),
          "2S");
      expect(openingBid("32", "QT932", "K432", "32", history: ["1H", "pass"]),
          "4H");
    });
  });

  group("responses to minor openings", () {
    test("four-four majors up the line", () {
      expect(openingBid("K432", "A432", "32", "Q32", history: ["1C", "pass"]),
          "1H");
    });

    test("longer major first", () {
      expect(openingBid("KQ432", "A432", "32", "32", history: ["1D", "pass"]),
          "1S");
    });

    test("five-five majors bids spades", () {
      expect(openingBid("KQ432", "A5432", "2", "32", history: ["1D", "pass"]),
          "1S");
    });

    test("one diamond over one club", () {
      expect(openingBid("432", "432", "AQ432", "K2", history: ["1C", "pass"]),
          "1D");
    });

    test("raises of a minor", () {
      expect(openingBid("432", "32", "KQ432", "Q32", history: ["1D", "pass"]),
          "2D");
      expect(openingBid("K32", "2", "KQ432", "Q432", history: ["1D", "pass"]),
          "3D");
    });

    test("notrump ladder", () {
      expect(openingBid("K32", "Q32", "J32", "Q432", history: ["1D", "pass"]),
          "1NT");
      expect(openingBid("K32", "QJ2", "J32", "AK32", history: ["1D", "pass"]),
          "2NT");
      expect(openingBid("AK2", "QJ2", "J32", "AK32", history: ["1D", "pass"]),
          "3NT");
    });

    test("two-over-one in the other minor", () {
      expect(openingBid("32", "K32", "432", "AQJ32", history: ["1D", "pass"]),
          "2C");
    });
  });

  group("responses to 1NT", () {
    List<String> nt1 = ["1NT", "pass"];

    test("Stayman with a four-card major", () {
      final result = selectSaycBid(hand("KQ32", "K432", "432", "32"),
          nt1.map(BidAction.fromString).toList());
      expect(result.action.toString(), "2C");
      expect(result.meaning.artificial, true);
    });

    test("transfers", () {
      expect(openingBid("32", "KQ432", "432", "432", history: nt1), "2D");
      expect(openingBid("KQ432", "32", "432", "432", history: nt1), "2H");
      // A 5-card major always transfers, even with Stayman values.
      expect(openingBid("KQ432", "K432", "32", "32", history: nt1), "2H");
    });

    test("no Stayman below eight points", () {
      expect(openingBid("K432", "Q32", "J432", "J2", history: nt1), "Pass");
    });

    test("notrump ladder", () {
      expect(openingBid("J32", "Q32", "J432", "432", history: nt1), "Pass");
      expect(openingBid("K32", "Q32", "K432", "J32", history: nt1), "2NT");
      expect(openingBid("K32", "Q32", "KQ32", "Q32", history: nt1), "3NT");
      expect(openingBid("AK2", "KQ2", "KJ32", "J32", history: nt1), "4NT");
      expect(openingBid("AK2", "KQ2", "KQ32", "Q32", history: nt1), "4C");
    });
  });

  group("responses to two-level and preempt openings", () {
    test("2D waiting over 2C", () {
      final result = selectSaycBid(hand("K32", "Q432", "432", "432"),
          [BidAction.fromString("2C"), BidAction.pass()]);
      expect(result.action.toString(), "2D");
      expect(result.meaning.artificial, true);
    });

    test("raises of a weak two", () {
      expect(openingBid("K32", "432", "Q432", "432", history: ["2S", "pass"]),
          "3S");
      expect(openingBid("K32", "AK2", "A432", "K32", history: ["2S", "pass"]),
          "4S");
    });

    test("pass a weak two without support", () {
      expect(openingBid("K432", "2", "Q432", "K432", history: ["2H", "pass"]),
          "Pass");
    });

    test("3NT over a weak two with 16+ and no fit", () {
      expect(openingBid("2", "AQ32", "AKQ32", "K32", history: ["2S", "pass"]),
          "3NT");
    });

    test("game raise of a weak two with a doubleton and 16+", () {
      expect(openingBid("K32", "A2", "AQ432", "K32", history: ["2H", "pass"]),
          "4H"); // 17 total: the 8-card fit beats 3NT
      expect(openingBid("K2", "AQ32", "AQ32", "K32", history: ["2S", "pass"]),
          "4S"); // 18 total
    });

    test("positive suit responses to 2C", () {
      final h = ["2C", "pass"];
      expect(openingBid("32", "AKJ32", "K32", "Q32", history: h), "2H");
      expect(openingBid("AQ743", "32", "K32", "432", history: h), "2S");
      expect(openingBid("432", "32", "K32", "AKJ32", history: h), "3C");
      expect(openingBid("432", "32", "AK432", "Q32", history: h), "3D");
    });

    test("2NT positive response to 2C", () {
      final result = selectSaycBid(hand("K32", "QJ32", "K32", "Q32"),
          [BidAction.fromString("2C"), BidAction.pass()]);
      expect(result.action.toString(), "2NT"); // 11 balanced
      // A bad five-card suit doesn't qualify as a suit positive.
      expect(openingBid("J8743", "A2", "K32", "Q32", history: ["2C", "pass"]),
          "2NT");
    });

    test("2D waiting with 8+ but no positive available", () {
      expect(openingBid("K432", "QJ32", "K432", "2", history: ["2C", "pass"]),
          "2D"); // unbalanced, no good suit
    });

    test("opener rebids after a suit positive to 2C", () {
      final h = ["2C", "pass", "2H", "pass"];
      expect(openingBid("AK32", "KQJ2", "AK2", "A2", history: h),
          "3H"); // support: raise sets trump
      expect(openingBid("AK2", "K2", "AKQ2", "KQ32", history: h),
          "2NT"); // 24 balanced, no fit
      expect(openingBid("AKQJ32", "2", "AK2", "AK2", history: h),
          "2S"); // own suit
    });

    test("opener rebids after a 2NT positive to 2C", () {
      final h = ["2C", "pass", "2NT", "pass"];
      expect(openingBid("AK2", "KQ2", "AKQ2", "K32", history: h), "3NT"); // 24
      expect(openingBid("AK2", "KQ2", "AKQ2", "KQ2", history: h), "6NT"); // 26
      expect(openingBid("AKQJ32", "AK2", "AK", "32", history: h),
          "3S"); // long suit
    });

    test("raised 2C positive leads to Blackwood and slam", () {
      final raised = ["2C", "pass", "2H", "pass", "3H", "pass"];
      expect(openingBid("32", "AKJ32", "K32", "Q32", history: raised),
          "4NT"); // 14 total: slam try
      expect(openingBid("32", "AKJ32", "432", "432", history: raised),
          "4H"); // 9 total: minimum positive signs off
      expect(
          openingBid("AK32", "KQ42", "AK2", "A2",
              history: ["2C", "pass", "2H", "pass", "3H", "pass", "4NT",
                "pass"]),
          "5S"); // 3 aces
      expect(
          openingBid("32", "AKJ32", "K32", "Q32",
              history: ["2C", "pass", "2H", "pass", "3H", "pass", "4NT",
                "pass", "5S", "pass"]),
          "6H"); // all four aces together
    });

    test("notrump ladders after 2C positives", () {
      expect(
          openingBid("32", "AKJ32", "Q32", "432",
              history: ["2C", "pass", "2H", "pass", "2NT", "pass"]),
          "3NT"); // 10 HCP
      expect(
          openingBid("32", "AKJ32", "K32", "J32",
              history: ["2C", "pass", "2H", "pass", "2NT", "pass"]),
          "6NT"); // 12 HCP: 34+ combined
      expect(
          openingBid("K32", "J432", "K32", "Q32",
              history: ["2C", "pass", "2NT", "pass", "3NT", "pass"]),
          "Pass"); // 9 HCP
      expect(
          openingBid("K32", "QJ32", "K32", "Q32",
              history: ["2C", "pass", "2NT", "pass", "3NT", "pass"]),
          "6NT"); // 11 HCP
    });

    test("raise partner's preempt to game", () {
      expect(openingBid("K32", "AK2", "A432", "K32", history: ["3S", "pass"]),
          "4S");
    });

    test("3NT over a minor preempt with 16+", () {
      expect(openingBid("K2", "AQ32", "AQ32", "K32", history: ["3C", "pass"]),
          "3NT");
    });

    test("Stayman and transfers over 2NT", () {
      final nt2 = ["2NT", "pass"];
      // Stayman with a 4-card major and 5+ HCP.
      expect(openingBid("K432", "Q32", "J432", "J2", history: nt2), "3C");
      // Transfers with any 5-card major, any strength.
      expect(openingBid("KQ432", "32", "432", "432", history: nt2), "3H");
      expect(openingBid("32", "KQ432", "432", "432", history: nt2), "3D");
      expect(openingBid("KQ432", "K432", "32", "32", history: nt2), "3H");
      // Too weak for Stayman: pass.
      expect(openingBid("J432", "Q32", "J432", "42", history: nt2), "Pass");
    });

    test("opener answers Stayman and transfers over 2NT", () {
      expect(
          openingBid("AQ32", "KQJ2", "AQ2", "K2",
              history: ["2NT", "pass", "3C", "pass"]),
          "3H"); // hearts first with both majors
      expect(
          openingBid("AQ3", "KQ2", "AQ32", "K32",
              history: ["2NT", "pass", "3C", "pass"]),
          "3D"); // no 4-card major
      expect(
          openingBid("AQ3", "KQ2", "AQ32", "K32",
              history: ["2NT", "pass", "3D", "pass"]),
          "3H");
      expect(
          openingBid("AQ3", "KQ2", "AQ32", "K32",
              history: ["2NT", "pass", "3H", "pass"]),
          "3S");
    });

    test("responder continues after Stayman over 2NT", () {
      expect(
          openingBid("K432", "Q432", "J32", "32",
              history: ["2NT", "pass", "3C", "pass", "3H", "pass"]),
          "4H"); // fit found
      expect(
          openingBid("32", "Q432", "K432", "J32",
              history: ["2NT", "pass", "3C", "pass", "3S", "pass"]),
          "3NT"); // wrong major
      expect(
          openingBid("K432", "Q32", "J432", "J2",
              history: ["2NT", "pass", "3C", "pass", "3D", "pass"]),
          "3NT"); // no major
    });

    test("responder continues after a transfer over 2NT", () {
      final completed = ["2NT", "pass", "3D", "pass", "3H", "pass"];
      expect(openingBid("32", "J65432", "432", "32", history: completed),
          "Pass"); // bust
      expect(openingBid("K2", "Q5432", "J432", "32", history: completed),
          "3NT"); // exactly five: choice of games
      expect(openingBid("32", "Q65432", "K32", "J2", history: completed),
          "4H"); // six trumps
    });

    test("opener's choice of games after 2NT structures", () {
      final choice = ["2NT", "pass", "3D", "pass", "3H", "pass", "3NT", "pass"];
      expect(openingBid("AQ3", "KQ2", "AQ32", "K32", history: choice),
          "4H"); // 3-card fit
      expect(openingBid("AQ32", "K2", "AQJ2", "KQ2", history: choice),
          "Pass"); // doubleton
      expect(
          openingBid("AQ32", "KQJ2", "AQ2", "K2", history: [
            "2NT", "pass", "3C", "pass", "3H", "pass", "3NT", "pass"
          ]),
          "4S"); // correcting to the 4-4 spade fit
    });

    test("ladders over 2NT opening", () {
      expect(openingBid("K32", "Q32", "KQ32", "J32", history: ["2NT", "pass"]),
          "4NT");
      expect(openingBid("AK2", "Q32", "KQ32", "J32", history: ["2NT", "pass"]),
          "4C");
      expect(openingBid("K32", "Q32", "Q432", "432", history: ["2NT", "pass"]),
          "3NT");
    });

    test("new suit over a weak two is natural and forcing (RONF)", () {
      expect(openingBid("T", "6", "AKQ8743", "AQ63", history: ["2S", "pass"]),
          "3D");
      // Opener raises with support, else rebids the preempt suit.
      expect(
          openingBid("KQT982", "65", "J43", "84",
              history: ["2S", "pass", "3D", "pass"]),
          "4D");
      expect(
          openingBid("KQT982", "65", "J4", "843",
              history: ["2S", "pass", "3D", "pass"]),
          "3S");
      // With no fit responder retreats to the self-sufficient suit.
      expect(
          openingBid("T", "6", "AKQ8743", "AQ63",
              history: ["2S", "pass", "3D", "pass", "3S", "pass"]),
          "4D");
    });

    test("minor preempt raises: 3NT with the side suits stopped, else 5C", () {
      expect(openingBid("A64", "K6", "JT965", "AKT", history: ["3C", "pass"]),
          "3NT"); // 15 HCP, a fit, and every side suit stopped
      expect(openingBid("A4", "KQJ42", "K2", "A932", history: ["3C", "pass"]),
          "3NT"); // 17 HCP, all stopped: nine tricks before eleven
      expect(openingBid("A4", "KQJ42", "32", "AK93", history: ["3C", "pass"]),
          "5C"); // same values, diamonds unstopped: 3NT is unsafe
    });
  });

  group("opener rebids", () {
    test("original example: raise responder's major with four", () {
      final result = selectSaycBid(parseHand(exampleHandString),
          ["1D", "pass", "1S", "pass"].map(BidAction.fromString).toList());
      expect(result.action.toString(), "2S");
      expect(result.meaning.totalPoints, const Range(low: 12, high: 15));
      expect(result.meaning.suitLengths[Suit.spades], const Range(low: 4));
    });

    test("jump raise and game raise", () {
      expect(
          openingBid("AQ32", "K6", "AKJ32", "32",
              history: ["1D", "pass", "1S", "pass"]),
          "3S"); // 18 total
      expect(
          openingBid("AQ32", "6", "AKQJ32", "Q2",
              history: ["1D", "pass", "1S", "pass"]),
          "4S"); // 20 total
    });

    test("notrump rebids", () {
      expect(
          openingBid("K32", "K32", "AQ32", "J32",
              history: ["1D", "pass", "1S", "pass"]),
          "1NT"); // 13
      expect(
          openingBid("K32", "KQ2", "AQ32", "A32",
              history: ["1D", "pass", "1S", "pass"]),
          "2NT"); // 18
    });

    test("six-card suit rebids", () {
      expect(
          openingBid("32", "K2", "AKJ432", "Q32",
              history: ["1D", "pass", "1S", "pass"]),
          "2D"); // 15 total
      expect(
          openingBid("32", "K2", "AKQJ32", "Q32",
              history: ["1D", "pass", "1S", "pass"]),
          "3D"); // 17 total
    });

    test("the game-forcing 4m rebid is not passed", () {
      // Weak responder raises to game.
      expect(
          openingBid("J87643", "T92", "T4", "53",
              history: ["1C", "pass", "1S", "pass", "4C", "pass"]),
          "5C");
      // With a self-sufficient major, game there instead.
      expect(
          openingBid("KQJ876", "T92", "T4", "53",
              history: ["1C", "pass", "1S", "pass", "4C", "pass"]),
          "4S");
      // Same after a 1NT response, where there is no suit to return to.
      expect(
          openingBid("Q32", "Q32", "32", "QJ432",
              history: ["1D", "pass", "1NT", "pass", "4D", "pass"]),
          "5D");
    });

    test("strong rebids with a long minor", () {
      // 19+ with the unbid suits stopped: gamble 3NT.
      expect(
          openingBid("A2", "K2", "AK2", "AQJ432",
              history: ["1C", "pass", "1H", "pass"]),
          "3NT");
      // 19+ without a spade stopper: force with a jump to four.
      expect(
          openingBid("32", "A2", "AK2", "KQJT65",
              history: ["1C", "pass", "1H", "pass"]),
          "4C");
      // Same after a 1NT response.
      expect(
          openingBid("A2", "K2", "AQJT42", "K32",
              history: ["1D", "pass", "1NT", "pass"]),
          "3NT");
      // 16-18 still makes the invitational jump.
      expect(
          openingBid("32", "K2", "A32", "AKJ432",
              history: ["1C", "pass", "1H", "pass"]),
          "3C");
    });

    test("game rebid after 1NT response with self-sufficient major", () {
      // 21 HCP + 2 length points: the invitational 3S could be passed.
      expect(
          openingBid("KQJT76", "AQT", "QT", "AK",
              history: ["1S", "pass", "1NT", "pass"]),
          "4S");
      // 17 total still invites.
      expect(
          openingBid("KQJT42", "K2", "Q54", "A2",
              history: ["1S", "pass", "1NT", "pass"]),
          "3S");
      // Responder respects the game rebid instead of "accepting" 4H
      // with an illegal second 4H.
      expect(
          openingBid("Q32", "K2", "Q432", "J432",
              history: ["1H", "pass", "1NT", "pass", "4H", "pass"]),
          "Pass");
    });

    test("game rebid with self-sufficient major and 19+", () {
      // 20 HCP + 3 length points: too strong for the invitational single
      // jump, which partner may pass.
      expect(
          openingBid("AJ", "AKQT742", "A", "Q54",
              history: ["1H", "pass", "1S", "pass"]),
          "4H");
      // 16-18 still makes the invitational jump rebid.
      expect(
          openingBid("32", "AKQT42", "K2", "Q54",
              history: ["1H", "pass", "1S", "pass"]),
          "3H"); // 16 total
    });

    test("reverses require 17+", () {
      expect(
          openingBid("K2", "AQ32", "AKQ32", "32",
              history: ["1D", "pass", "1S", "pass"]),
          "2H"); // 19 total
      expect(
          openingBid("K2", "KQ32", "AQJ32", "32",
              history: ["1D", "pass", "1S", "pass"]),
          "2D"); // 16 total: no reverse
    });

    test("jump shift with 18+", () {
      expect(
          openingBid("K2", "2", "AKQ32", "AQJ43",
              history: ["1D", "pass", "1S", "pass"]),
          "3C"); // 21 total
      expect(
          openingBid("AKJ32", "2", "K2", "AQJ43",
              history: ["1S", "pass", "1NT", "pass"]),
          "3C"); // 20 total
    });

    test("new major before raising a minor response", () {
      expect(
          openingBid("K32", "KQ32", "2", "AQ432",
              history: ["1C", "pass", "1D", "pass"]),
          "1H");
    });

    test("after a single raise", () {
      // A major invites with 15-17 and bids game with 18+ (a point lighter
      // than the textbook ranges; see the rule).
      expect(
          openingBid("AKJ32", "K32", "Q32", "32",
              history: ["1S", "pass", "2S", "pass"]),
          "Pass"); // 14
      expect(
          openingBid("AKJ32", "AQ2", "Q32", "32",
              history: ["1S", "pass", "2S", "pass"]),
          "3S"); // 17
      expect(
          openingBid("AKJ32", "AK2", "Q32", "32",
              history: ["1S", "pass", "2S", "pass"]),
          "4S"); // 18
    });

    test("accepts a major limit raise with 13", () {
      expect(
          openingBid("AKJ32", "K32", "Q32", "32",
              history: ["1S", "pass", "3S", "pass"]),
          "4S"); // 14
      expect(
          openingBid("AKJ32", "Q32", "Q32", "32",
              history: ["1S", "pass", "3S", "pass"]),
          "4S"); // 13
      // A Rule of 20 opening with 12 total points declines.
      expect(
          openingBid("K432", "A5432", "A5", "32",
              history: ["1H", "pass", "3H", "pass"]),
          "Pass");
    });

    test("Jacoby 2NT rebids", () {
      expect(
          openingBid("AKJ32", "K32", "Q32", "32",
              history: ["1S", "pass", "2NT", "pass"]),
          "4S"); // minimum
      expect(
          openingBid("AKJ32", "AK2", "Q32", "32",
              history: ["1S", "pass", "2NT", "pass"]),
          "3S"); // extras
    });

    test("Stayman answers and transfer completions", () {
      final stayman = ["1NT", "pass", "2C", "pass"];
      expect(openingBid("K432", "AQ32", "A32", "K2", history: stayman), "2H");
      expect(openingBid("AQ32", "K32", "A32", "KJ2", history: stayman), "2S");
      expect(openingBid("K32", "A32", "AQ32", "KJ2", history: stayman), "2D");
      expect(
          openingBid("K32", "A32", "AQ32", "KJ2",
              history: ["1NT", "pass", "2D", "pass"]),
          "2H");
    });

    test("1NT opener invitation decisions", () {
      final invite = ["1NT", "pass", "2NT", "pass"];
      expect(openingBid("K32", "A32", "AQ32", "Q32", history: invite), "Pass");
      expect(openingBid("K32", "A32", "AQ32", "KJ2", history: invite), "3NT");
    });

    test("2C rebids", () {
      final after2d = ["2C", "pass", "2D", "pass"];
      expect(openingBid("AKJ4", "AQ3", "KQ3", "K32", history: after2d), "2NT");
      expect(
          openingBid("AKQJ32", "AKQ", "A32", "2", history: after2d), "2S");
    });

    test("opener raises a five-card two-over-one heart response with three", () {
      expect(openingBid("AKQJ76", "432", "K", "AK5",
              history: ["1S", "pass", "2H", "pass"]),
          "4H"); // not a unilateral 4S opposite a possible void
      expect(openingBid("AKJ32", "432", "K2", "Q32",
              history: ["1S", "pass", "2H", "pass"]),
          "3H"); // minimum three-card raise
    });

    test("minor two-over-one with game values prefers 3NT to the jump raise", () {
      expect(openingBid("KQJ32", "A2", "K3", "QJ32",
              history: ["1S", "pass", "2C", "pass"]),
          "3NT"); // 16-18 with stoppers: nine tricks beat eleven
      expect(openingBid("AKJ32", "A2", "32", "AQ32",
              history: ["1S", "pass", "2C", "pass"]),
          "4C"); // diamonds unstopped: the raise stands
    });

    test("opener raises the 16+ 3NT response to slam with 17", () {
      expect(openingBid("Q65", "AK8", "AKJ", "A754",
              history: ["1C", "pass", "3NT", "pass"]),
          "6NT"); // 21 opposite 16+: 33+ combined is certain
      expect(openingBid("J65", "K98", "AKJ", "A754",
              history: ["1C", "pass", "3NT", "pass"]),
          "Pass"); // 16 HCP: below the proven-slam line
    });
  });

  group("responder rebids", () {
    test("Stayman continuations", () {
      final h2 = ["1NT", "pass", "2C", "pass", "2H", "pass"];
      expect(openingBid("K432", "Q432", "QJ2", "32", history: h2), "3H"); // 8
      expect(openingBid("A432", "QJ32", "QJ2", "32", history: h2), "4H"); // 10
      final s2 = ["1NT", "pass", "2C", "pass", "2S", "pass"];
      expect(openingBid("32", "QJ32", "A432", "Q32", history: s2), "2NT"); // 9
      expect(openingBid("32", "QJ32", "A432", "K32", history: s2), "3NT"); // 10
    });

    test("transfer continuations", () {
      final t = ["1NT", "pass", "2D", "pass", "2H", "pass"];
      expect(openingBid("32", "KQ432", "432", "432", history: t), "Pass");
      expect(openingBid("32", "KQ432", "K32", "J32", history: t), "2NT");
      // With six trumps the fit is known and length points count: 7 HCP
      // and a sixth heart invite, 8 HCP and a sixth heart bid game.
      expect(openingBid("32", "KQT432", "Q32", "32", history: t), "3H");
      expect(openingBid("32", "KQJ432", "Q32", "32", history: t), "4H");
      expect(openingBid("Q6", "Q987643", "65", "K5", history: t),
          "4H"); // 7 HCP but 10 total with seven trumps
      expect(openingBid("K2", "KQ432", "K32", "Q32", history: t), "3NT");
      expect(openingBid("32", "KQJ432", "K32", "K2", history: t), "4H");
    });

    test("after opener raises our suit", () {
      final raised = ["1D", "pass", "1S", "pass", "2S", "pass"];
      expect(openingBid("KQ32", "432", "Q32", "J32", history: raised), "Pass");
      expect(openingBid("KQ32", "432", "K32", "KJ2", history: raised), "3S");
      expect(openingBid("KQ32", "A32", "K32", "J32", history: raised), "4S");
    });

    test("after opener's 1NT rebid", () {
      final nt = ["1D", "pass", "1S", "pass", "1NT", "pass"];
      expect(openingBid("KQ32", "432", "Q32", "J32", history: nt), "Pass");
      expect(openingBid("KQ32", "432", "K32", "KJ2", history: nt), "2NT");
      expect(openingBid("KQ32", "A32", "K32", "J32", history: nt), "3NT");
      expect(openingBid("KQJ432", "32", "Q32", "32", history: nt), "2S");
      expect(openingBid("KQJ432", "A2", "K32", "32", history: nt), "4S");
    });

    test("after opener rebids its own suit", () {
      final own = ["1D", "pass", "1S", "pass", "2D", "pass"];
      expect(openingBid("KQ32", "432", "Q32", "J32", history: own), "Pass");
      expect(openingBid("KQ32", "K432", "32", "KJ2", history: own), "2NT");
      expect(openingBid("KQ32", "A432", "32", "KJ2", history: own), "3NT");
      expect(openingBid("KQJ432", "432", "32", "32", history: own), "2S");
    });

    test("preference after a second suit", () {
      final second = ["1D", "pass", "1S", "pass", "2C", "pass"];
      expect(openingBid("KQ32", "432", "Q32", "J32", history: second), "2D");
      expect(openingBid("KQ32", "432", "32", "J432", history: second), "Pass");
      expect(openingBid("KQ32", "A32", "K32", "J32", history: second), "3NT");
    });

    test("moves toward game over a reverse", () {
      expect(
          openingBid("432", "AQJ32", "Q32", "32",
              history: ["1D", "pass", "1H", "pass", "2S", "pass"]),
          "3NT"); // 9 opposite 17+
    });

    test("two-over-one continuations", () {
      final raised = ["1S", "pass", "2C", "pass", "2S", "pass"];
      expect(openingBid("K32", "A32", "K2", "KQ432", history: raised), "4S");
      expect(openingBid("K32", "432", "32", "KQJ43", history: raised), "Pass");
      final nt = ["1S", "pass", "2C", "pass", "2NT", "pass"];
      // Three spades opposite the five-card opening: the 5-3 fit.
      expect(openingBid("K32", "A32", "K2", "KQ432", history: nt), "4S");
      expect(openingBid("K2", "A32", "K32", "KQ432", history: nt), "3NT");
    });

    test("responder needs extras to convert the 4m raise to five", () {
      expect(openingBid("Q4", "K53", "Q54", "KQJ54",
              history: ["1S", "pass", "2C", "pass", "4C", "pass"]),
          "5C"); // 14 total
      expect(openingBid("43", "K53", "654", "KQJ54",
              history: ["1S", "pass", "2C", "pass", "4C", "pass"]),
          "Pass"); // bare minimum stops in 4C
    });

    test("2C auction continuations", () {
      final after2nt = ["2C", "pass", "2D", "pass", "2NT", "pass"];
      expect(openingBid("Q32", "J432", "Q32", "432", history: after2nt), "3NT");
      expect(openingBid("432", "5432", "J32", "432", history: after2nt), "Pass");
      final after2s = ["2C", "pass", "2D", "pass", "2S", "pass"];
      expect(openingBid("Q32", "5432", "J32", "432", history: after2s), "4S");
      expect(openingBid("32", "J5432", "J32", "432", history: after2s), "2NT");
    });
  });

  group("quantitative notrump raises", () {
    test("after Stayman finds no fit", () {
      final h = ["1NT", "pass", "2C", "pass", "2D", "pass"];
      expect(openingBid("765", "AJT5", "AQJ", "AQ8", history: h), "6NT"); // 18
      expect(openingBid("Q65", "AJT5", "AQJ", "Q84", history: h), "4NT"); // 16
      expect(openingBid("Q65", "AJT5", "AJ2", "Q84", history: h), "3NT"); // 14
    });

    test("after a transfer with slam values", () {
      expect(
          openingBid("QJ75", "KQJ72", "Q", "AK5",
              history: ["1NT", "pass", "2D", "pass", "2H", "pass"]),
          "6NT"); // 18 with 5 hearts
    });

    test("opener accepts the invite with a maximum", () {
      final h = ["1NT", "pass", "2C", "pass", "2D", "pass", "4NT", "pass"];
      expect(openingBid("AQ32", "KQ2", "A32", "Q32", history: h), "6NT"); // 17
      expect(openingBid("A432", "KQ2", "A32", "Q32", history: h), "Pass"); // 15
      expect(
          openingBid("AJ3", "KQ3", "AQ32", "KQ2",
              history: ["2NT", "pass", "3C", "pass", "3D", "pass", "4NT", "pass"]),
          "6NT"); // 21
    });

    test("over a 2NT opening", () {
      expect(
          openingBid("KQ875", "A", "Q73", "KJ92",
              history: ["2NT", "pass", "3H", "pass", "3S", "pass"]),
          "6NT"); // 15 opposite 20-21
    });
  });

  group("slam conventions", () {
    test("Jacoby sequences launch Blackwood", () {
      expect(
          openingBid("K432", "A432", "AK2", "K2",
              history: ["1S", "pass", "2NT", "pass", "3S", "pass"]),
          "4NT"); // 17
    });

    test("Blackwood answers", () {
      final ask = ["1S", "pass", "2NT", "pass", "3S", "pass", "4NT", "pass"];
      expect(openingBid("AKJ32", "A32", "K32", "32", history: ask), "5H");
      expect(openingBid("AKJ32", "432", "K32", "K2", history: ask), "5D");
    });

    test("responder answers Blackwood directly over the Jacoby raise", () {
      // Opener skipped the shape-showing rebid and asked immediately; this
      // used to fall into "returning to game" and bid an illegal 4H.
      final ask = ["1H", "pass", "2NT", "pass", "4NT", "pass"];
      expect(openingBid("AK43", "AK32", "T54", "32", history: ask), "5H");
      expect(openingBid("A543", "KQ32", "K54", "K2", history: ask), "5D");
      expect(
          openingBid("AK43", "AK32", "T54", "32",
              history: [...ask, "5H", "pass", "6H", "pass"]),
          "Pass");
    });

    test("rules whose action is no longer legal are skipped", () {
      // A human opener's 5D leaves no legal 4H or 4NT; the engine must not
      // choose an illegal call.
      expect(
          openingBid("AK43", "AK32", "T54", "32",
              history: ["1H", "pass", "2NT", "pass", "5D", "pass"]),
          "Pass");
    });

    test("Blackwood placement", () {
      expect(
          openingBid("K432", "A432", "AK2", "K2", history: [
            "1S", "pass", "2NT", "pass", "3S", "pass", "4NT", "pass",
            "5H", "pass"
          ]),
          "6S"); // two aces + two shown
      expect(
          openingBid("K432", "KQ32", "KQ2", "K2", history: [
            "1S", "pass", "2NT", "pass", "3S", "pass", "4NT", "pass",
            "5D", "pass"
          ]),
          "5S"); // zero aces + one shown
    });

    test("Blackwood signs off with a pass when the answer is the trump suit", () {
      // 5H shows two aces; the asker has none, so two are missing and the
      // five-level spot is the current contract.
      expect(
          openingBid("KQ", "KQJ5", "KQJ2", "KQJ", history: [
            "1H", "pass", "2NT", "pass", "3H", "pass", "4NT", "pass",
            "5H", "pass"
          ]),
          "Pass");
    });

    test("ambiguous Blackwood answer is read as four for an ace-less asker", () {
      // Both hands ace-less would need the partnership to hold essentially
      // all 24 non-ace HCP with freak shape while the opponents sat
      // silently on four aces and a huge fit; a partner answering 5C far
      // more plausibly shaded a strength cap while holding all four.
      expect(
          openingBid("KQ", "KQJ5", "KQJ2", "KQJ", history: [
            "1H", "pass", "2NT", "pass", "3H", "pass", "4NT", "pass",
            "5C", "pass"
          ]),
          "6H");
      expect(
          openingBid("KQ", "KQJ5", "KQJ2", "KQJ", history: [
            "1H", "pass", "2NT", "pass", "4H", "pass", "4NT", "pass",
            "5C", "pass"
          ]),
          "6H");
      expect(
          openingBid("KQ", "KQJ52", "KQJ2", "KJ", history: [
            "1H", "pass", "3S", "pass", "4NT", "pass", "5C", "pass"
          ]),
          "6H");
    });

    test("2C rebid with 28-30 balanced is 4NT, raised to slam with 5+", () {
      expect(
          openingBid("AKQ2", "AKQ", "AK2", "K32",
              history: ["2C", "pass", "2D", "pass"]),
          "4NT");
      expect(
          openingBid("5432", "T932", "Q54", "K2",
              history: ["2C", "pass", "2D", "pass", "4NT", "pass"]),
          "6NT");
      expect(
          openingBid("5432", "T932", "654", "32",
              history: ["2C", "pass", "2D", "pass", "4NT", "pass"]),
          "Pass");
    });

    test("opener bids game over the notrump preference with 19+", () {
      final h = ["1C", "pass", "1D", "pass", "1S", "pass", "1NT", "pass"];
      expect(openingBid("AJ32", "KQ4", "AQ54", "A2", history: h), "3NT"); // 20
      expect(openingBid("AJ32", "K54", "AQ54", "A2", history: h), "2NT"); // 18
    });

    test("Gerber answers and continuation", () {
      final ask = ["1NT", "pass", "4C", "pass"];
      expect(openingBid("K32", "A32", "AQ32", "KJ2", history: ask), "4S");
      expect(openingBid("K32", "KQ2", "KQ32", "KJ2", history: ask), "4D");
      expect(
          openingBid("AK2", "KQ2", "AQ32", "Q32",
              history: ["1NT", "pass", "4C", "pass", "4S", "pass"]),
          "6NT"); // 2 + 2 aces
      expect(
          openingBid("KQ2", "KQ2", "KQ32", "QJ2",
              history: ["1NT", "pass", "4C", "pass", "4H", "pass"]),
          "4NT"); // 0 + 1 aces
    });

    test("2C auctions reach slam on proven combined strength", () {
      // Responder's positive showed 8+; with 11+ opposite 22+ that's 33+.
      expect(
          openingBid("Q4", "J743", "AQT5", "Q84",
              history: ["2C", "pass", "2NT", "pass", "3S", "pass"]),
          "6NT");
      // Opener with 25+ raises the 3NT retreat opposite the positive.
      expect(
          openingBid("AKT65", "AKQ5", "K", "AKJ",
              history: ["2C", "pass", "2NT", "pass", "3S", "pass",
                        "3NT", "pass"]),
          "6NT");
    });
  });

  group("opener's third call", () {
    test("invitation decisions after a 1NT rebid", () {
      final h = ["1D", "pass", "1S", "pass", "1NT", "pass", "2NT", "pass"];
      expect(openingBid("K32", "KJ2", "AQ32", "J32", history: h), "3NT"); // 14
      expect(openingBid("K32", "QJ2", "AQ32", "432", history: h), "Pass"); // 12
    });

    test("invitation decisions after a raise", () {
      // The single raise accepts responder's invitation even with a
      // minimum (the known fit and 24+ combined make game a favorite).
      final h = ["1D", "pass", "1S", "pass", "2S", "pass", "3S", "pass"];
      expect(openingBid("AQ32", "K32", "A5432", "2", history: h), "4S"); // 14
      expect(
          selectSaycBid(parseHand(exampleHandString),
                  h.map(BidAction.fromString).toList())
              .action
              .toString(),
          "4S"); // 13
    });

    test("minor invite accepted with 3NT", () {
      expect(
          openingBid("32", "K2", "AKJ432", "Q32", history: [
            "1D", "pass", "1S", "pass", "2D", "pass", "3D", "pass"
          ]),
          "3NT"); // 15
    });

    test("corrects Stayman 3NT to the spade fit", () {
      final h = ["1NT", "pass", "2C", "pass", "2H", "pass", "3NT", "pass"];
      expect(openingBid("K432", "AQ32", "A32", "K2", history: h), "4S");
      expect(openingBid("K32", "AQ32", "A32", "K32", history: h), "Pass");
    });

    test("transfer choice of games", () {
      final h = ["1NT", "pass", "2D", "pass", "2H", "pass", "3NT", "pass"];
      expect(openingBid("K32", "A32", "AQ32", "KJ2", history: h), "4H");
      expect(openingBid("K32", "A3", "AQ32", "KJ32", history: h), "Pass");
    });

    test("2C game force is enforced", () {
      expect(
          openingBid("AKQJ32", "AKQ", "A32", "2", history: [
            "2C", "pass", "2D", "pass", "2S", "pass", "2NT", "pass"
          ]),
          "4S");
    });
  });

  group("auction dispatch", () {
    test("completed auction rejected", () {
      expect(
          () => selectSaycBid(
              parseHand(exampleHandString),
              ["pass", "pass", "pass", "pass"]
                  .map(BidAction.fromString)
                  .toList()),
          throwsStateError);
    });

    test("rules_for still returns null for uncovered positions", () {
      // select_bid falls back, but the explicit-rules API keeps signalling.
      expect(
          saycRulesForAuction(["1D", "1H", "1S", "2H", "X", "pass"]
              .map(BidAction.fromString)
              .toList()),
          null);
    });
  });

  group("direct actions over their opening", () {
    test("overcalls", () {
      expect(openingBid("AKJ32", "432", "32", "432", history: ["1D"]), "1S");
      expect(openingBid("K32", "432", "32", "AKJ43", history: ["1H"]), "2C");
      expect(openingBid("A32", "KJ4", "AQ32", "Q74", history: ["1H"]), "1NT");
      expect(openingBid("KQJ432", "32", "32", "432", history: ["1D"]), "2S");
      expect(openingBid("KJ4", "A32", "AQ32", "Q74", history: ["2S"]), "2NT");
      expect(openingBid("KQJ432", "A2", "432", "32", history: ["1NT"]), "2S");
    });

    test("takeout doubles", () {
      expect(openingBid("KQ32", "2", "AJ32", "K432", history: ["1H"]), "Double");
      expect(openingBid("AQ32", "432", "AKJ2", "A2", history: ["1H"]), "Double");
      expect(openingBid("KQ32", "2", "AJ32", "K432", history: ["2H"]), "Double");
    });

    test("standard treatment of trump stacks", () {
      const stack = "A2 AKJT Q32 9876";
      expect(selectSaycBid(parseHand(stack), [BidAction.fromString("1H")])
          .action.toString(), "Pass"); // trap pass
      expect(selectSaycBid(parseHand(stack), [BidAction.fromString("3H")])
          .action.toString(), "Pass");
      expect(selectSaycBid(parseHand(stack), [BidAction.fromString("4H")])
          .action.toString(), "Double"); // optional double at the 4 level
      expect(
          selectSaycBid(parseHand(stack),
                  ["1H", "pass", "pass", "X", "pass"]
                      .map(BidAction.fromString)
                      .toList())
              .action
              .toString(),
          "Pass"); // converting the reopening double
    });

    test("pass without a suitable action", () {
      expect(openingBid("Q432", "J32", "32", "Q432", history: ["1D"]), "Pass");
    });
  });

  group("responses over interference", () {
    test("responder doesn't sell out with an opener opposite", () {
      final h = ["1D", "pass", "1H", "1S", "pass", "pass"];
      // 13 points, no fit, no stopper: action double (and four of their
      // suit makes penalties attractive).
      expect(openingBid("8762", "K632", "AQ", "A86", history: h), "Double");
      // 13+ with a stopper: game in notrump.
      expect(openingBid("KJ62", "K632", "AQ", "986", history: h), "3NT");
      // 11-12 with a stopper: natural notrump.
      expect(openingBid("KJ62", "KQ32", "Q2", "986", history: h), "1NT");
      // A weak hand still passes.
      expect(openingBid("8762", "K632", "Q2", "986", history: h), "Pass");
    });

    test("opener advances the action double", () {
      final h = ["1D", "pass", "1H", "1S", "pass", "pass", "X", "pass"];
      // Trump length: convert to penalties.
      expect(openingBid("A54", "Q8", "KJ752", "KQ4", history: h), "Pass");
      // Singleton in their suit: pull to the cheapest fit.
      expect(openingBid("4", "Q87", "KJ7652", "KQ4", history: h), "2H");
    });

    test("opener's notrump answer to the double is level-aware", () {
      final h = ["1S", "3D", "X", "pass"];
      // 12-14 balanced can't offer 3NT over the jump overcall: rebid the
      // suit and let responder pass with the 8-card fit.
      expect(openingBid("AQJ42", "73", "K54", "Q86", history: h), "3S");
      // 15+ with a stopper commits to game.
      expect(openingBid("AQJ42", "73", "AK4", "K86", history: h), "3NT");
      // Responder's 3-card support passes the spade rebid.
      expect(
          openingBid("876", "AK962", "Q82", "T5",
              history: ["1S", "3D", "X", "pass", "3S", "pass"]),
          "Pass");
      // With four hearts, opener answers the double in the 9-card fit.
      expect(openingBid("AQJ42", "K873", "5", "Q86", history: h), "3H");
    });

    test("competitive raise with four trumps over a jump overcall", () {
      // 10 points with a guaranteed nine-card fit: raise, don't double.
      expect(openingBid("8765", "AK962", "Q8", "T5", history: ["1S", "3D"]),
          "3S");
      // With only three trumps the negative double still shows hearts.
      expect(openingBid("876", "AK962", "Q82", "T5", history: ["1S", "3D"]),
          "Double");
      // Limit-raise strength still shows 11-12.
      final limit = selectSaycBid(hand("8765", "AKJ62", "Q8", "T5"),
          ["1S", "3D"].map(BidAction.fromString).toList());
      expect(limit.action.toString(), "3S");
      expect(limit.meaning.totalPoints, const Range(low: 11, high: 12));
    });

    test("negative doubles", () {
      final result = selectSaycBid(hand("432", "KQ32", "Q32", "J32"),
          ["1D", "1S"].map(BidAction.fromString).toList());
      expect(result.action.toString(), "Double");
      expect(result.meaning.artificial, true);
      expect(result.meaning.suitLengths[Suit.hearts], const Range(low: 4));
      expect(openingBid("432", "KQ432", "Q32", "32", history: ["1D", "1S"]),
          "Double"); // five hearts, too weak to bid freely
      expect(openingBid("432", "AKQ32", "Q32", "32", history: ["1D", "1S"]),
          "2H"); // strong enough to bid the suit
      expect(openingBid("KQ32", "KJ32", "432", "32", history: ["1D", "2C"]),
          "Double"); // both majors
      expect(openingBid("KQ32", "432", "Q32", "J32", history: ["1C", "1H"]),
          "Double"); // exactly four spades
      expect(openingBid("KQ432", "432", "Q32", "32", history: ["1C", "1H"]),
          "1S"); // five spades
    });

    test("quantitative raises: balanced responses to a minor", () {
      // The 3NT response is now capped at 16-18; 4NT invites with 19-20 and
      // 6NT bids the slam with 21+ (self-play deal 159, seed 42: a 21-count
      // had nothing better than 3NT and a 14-count opener passed it).
      expect(openingBid("Q65", "AK8", "AQJ", "8654", history: ["1C", "pass"]),
          "3NT"); // 16
      expect(openingBid("J65", "AK8", "AQJ", "A954", history: ["1C", "pass"]),
          "4NT"); // 19
      expect(openingBid("Q65", "AK8", "AKJ", "A754", history: ["1C", "pass"]),
          "6NT"); // 21
      // Opener accepts the 19-20 invite with 14+.
      final invite = ["1C", "pass", "4NT", "pass"];
      expect(openingBid("A4", "K64", "752", "AK982", history: invite), "6NT");
      expect(openingBid("A4", "K64", "752", "AQ982", history: invite), "Pass");
    });

    test("quantitative raises: opener over the 13-15 balanced 2NT response",
        () {
      final h = ["1C", "pass", "2NT", "pass"];
      expect(openingBid("AQ", "K64", "K52", "A9752", history: h),
          "3NT"); // 16
      expect(openingBid("AQ", "K64", "K52", "AQ952", history: h),
          "4NT"); // 18
      expect(openingBid("AQ", "K64", "K52", "AKJ52", history: h),
          "6NT"); // 20
      // Responder accepts the invite with 14-15, declines with 13.
      final invite = ["1C", "pass", "2NT", "pass", "4NT", "pass"];
      expect(openingBid("A98", "K64", "KQ52", "Q98", history: invite), "6NT");
      expect(openingBid("A98", "K64", "KQ52", "J98", history: invite), "Pass");
    });

    test("quantitative raises over notrump rebids", () {
      // Opener's jump 2NT shows 18-19 (self-play deal 1709, seed 42: a
      // 15-count raised to only 3NT).
      final jump = ["1D", "pass", "1S", "pass", "2NT", "pass"];
      expect(openingBid("QJ652", "Q4", "AJ9", "J87", history: jump), "3NT");
      expect(openingBid("QJ652", "Q4", "AJ9", "KJ7", history: jump), "4NT");
      expect(openingBid("QJ652", "Q4", "AJ9", "AJ7", history: jump), "6NT");
      // Opener's accept of that invite (19 yes, 18 no) already existed.
      final jumpInv = [...jump, "4NT", "pass"];
      expect(openingBid("AQ4", "K64", "AQ52", "KJ9", history: jumpInv), "6NT");
      expect(openingBid("AQ4", "K64", "AQ52", "QJ9", history: jumpInv), "Pass");
      // The 12-14 2NT rebid after a two-over-one.
      final low = ["1S", "pass", "2D", "pass", "2NT", "pass"];
      expect(openingBid("A4", "K64", "AQ52", "KQ98", history: low), "3NT");
      expect(openingBid("A4", "K64", "AQ52", "AQ98", history: low), "4NT");
      expect(openingBid("A4", "AQ4", "AQ52", "KQ98", history: low), "6NT");
      final lowInv = [...low, "4NT", "pass"];
      expect(openingBid("AQ752", "K4", "K52", "Q98", history: lowInv), "6NT");
      expect(openingBid("AQ752", "K4", "K52", "J98", history: lowInv), "Pass");
    });

    test("quantitative raises after 2C: 4NT over notrump rebids is not Blackwood",
        () {
      // 2C-2D-3NT shows 25-27 (self-play deal 1752, seed 42: an 8-count
      // passed opposite 27).
      final h3 = ["2C", "pass", "2D", "pass", "3NT", "pass"];
      expect(openingBid("T9", "632", "7543", "QJ95", history: h3), "Pass");
      expect(openingBid("K9", "632", "7543", "QJ95", history: h3), "4NT");
      expect(openingBid("K9", "632", "7543", "KQ95", history: h3), "6NT");
      expect(openingBid("AQJ", "AQ94", "AKQJ", "KT",
              history: [...h3, "4NT", "pass"]),
          "Pass"); // 26 declines
      expect(openingBid("AQJ", "AQ94", "AKQJ", "AT",
              history: [...h3, "4NT", "pass"]),
          "6NT"); // 27 accepts
      // 2C-2D-2NT shows 22-24.
      final h2 = ["2C", "pass", "2D", "pass", "2NT", "pass"];
      expect(openingBid("T9", "632", "7543", "KJ95", history: h2), "3NT");
      expect(openingBid("K9", "Q32", "7543", "KJ95", history: h2), "4NT");
      expect(openingBid("KQ9", "Q32", "754", "KJ95", history: h2), "6NT");
      expect(openingBid("AQJ", "AQ94", "AKQJ", "42",
              history: [...h2, "4NT", "pass"]),
          "Pass"); // 23 declines
      expect(openingBid("AKJ", "AQ94", "AKQJ", "42",
              history: [...h2, "4NT", "pass"]),
          "6NT"); // 24 accepts
    });

    test("Blackwood over a raise of responder's suit", () {
      // Deal 702 (seed 42): 22 total opposite opener's 13-15 raise blasted
      // 4H; ask instead.
      final raised = ["1D", "pass", "1H", "pass", "2H", "pass"];
      expect(openingBid("K4", "AJT53", "A9", "AKQ5", history: raised), "4NT");
      expect(openingBid("K4", "QJT53", "A9", "KQ65", history: raised), "4H");
      // Opener answers, responder places.
      expect(openingBid("A52", "K876", "KQJ84", "3",
              history: [...raised, "4NT", "pass"]),
          "5D"); // one ace
      expect(openingBid("K4", "AJT53", "A9", "AKQ5",
              history: [...raised, "4NT", "pass", "5D", "pass"]),
          "6H"); // 3 + 1 aces
    });

    test("Blackwood opposite opener's jump to game", () {
      // Deal 62 (seed 42): void + 7 hearts opposite the 16+ jump raise.
      expect(openingBid("-", "AQT8765", "AJ", "7632",
              history: ["1S", "pass", "2H", "pass", "4H", "pass"]),
          "4NT");
      // Deal 2200 (seed 42): 20 total opposite the self-sufficient 4S.
      expect(openingBid("63", "KQJ85", "A2", "AKQ7",
              history: ["1S", "pass", "2H", "pass", "4S", "pass"]),
          "4NT");
      // Deal 917 (seed 42): the self-sufficient suit needs no support.
      final selfSuff = ["1H", "pass", "2C", "pass", "4H", "pass"];
      expect(openingBid("J72", "-", "92", "AKQJ8754", history: selfSuff),
          "4NT");
      expect(openingBid("J72", "-", "92", "AKQJ8754",
              history: [...selfSuff, "4NT", "pass", "5H", "pass"]),
          "6H"); // 1 + 2 aces
      // Over the 16-18 jump rebid a 20-count also asks; game hands raise.
      expect(openingBid("63", "KQJ85", "A2", "AKQ7",
              history: ["1S", "pass", "2H", "pass", "3S", "pass"]),
          "4NT");
      expect(openingBid("63", "KQJ85", "A2", "K973",
              history: ["1S", "pass", "2H", "pass", "3S", "pass"]),
          "4S");
    });

    test("Blackwood over limit and Jacoby raises", () {
      final limit = ["1S", "pass", "3S", "pass"];
      expect(openingBid("AKQJ84", "A5", "KQ4", "A2", history: limit), "4NT");
      expect(openingBid("AKQJ84", "A5", "Q54", "32", history: limit), "4S");
      expect(openingBid("T952", "K76", "A82", "KQ4",
              history: [...limit, "4NT", "pass"]),
          "5D"); // responder answers one ace
      final jacoby = ["1S", "pass", "2NT", "pass"];
      expect(openingBid("AKQJ84", "A5", "KQ4", "A2", history: jacoby), "4NT");
      expect(openingBid("AJT984", "A5", "Q54", "Q2", history: jacoby), "4S");
    });

    test("Blackwood over the jump raise of opener's second suit", () {
      // Deal 2342 (seed 42): 22 total with a singleton opposite the 10-12
      // jump raise stopped in 4S; the shortness credit lets it ask.
      final h = ["1D", "pass", "1H", "pass", "1S", "pass", "3S", "pass"];
      expect(openingBid("AKT9", "KQ9", "AKQT6", "7", history: h), "4NT");
      expect(openingBid("AKT9", "K93", "AQJT6", "7", history: h), "4S");
      expect(openingBid("Q874", "AJ82", "3", "KQ63",
              history: [...h, "4NT", "pass"]),
          "5D"); // responder answers one ace
      expect(openingBid("AKT9", "KQ9", "AKQT6", "7",
              history: [...h, "4NT", "pass", "5D", "pass"]),
          "6S"); // 2 + 1 aces
    });

    test("penalty double of a 1NT opening", () {
      // 15+ doubles for penalty; below that, pass or the natural overcall.
      expect(openingBid("AQ87", "KJ4", "AQ92", "K3", history: ["1NT"]), "Double");
      expect(openingBid("AQ8", "KJ4", "A952", "J32", history: ["1NT"]), "Double");
      expect(openingBid("AQ8", "KJ4", "A952", "T32", history: ["1NT"]),
          "Pass");
      // With 15+ the double takes priority over the 6-card overcall.
      expect(openingBid("AQ", "KJ4", "QT9752", "K3", history: ["1NT"]), "Double");
      // Balancing seat plays the same way.
      expect(openingBid("AQ87", "KJ4", "AQ92", "K3",
              history: ["1NT", "pass", "pass"]),
          "Double");
    });

    test("advancing the penalty double of 1NT", () {
      // Manual-play hand: the forced advance scrambled to 2C as if the
      // double were takeout; passing to defend is the default.
      final h = ["1NT", "X", "pass"];
      expect(openingBid("T62", "K93", "KT8", "9876", history: h), "Pass");
      expect(openingBid("K9765", "T3", "862", "A32", history: h), "Pass");
      // Only a bust with a 5+ suit pulls.
      expect(openingBid("97652", "T3", "862", "432", history: h), "2S");
      // If they run, double the runout for penalty with trumps and values.
      final run = ["1NT", "X", "2H"];
      expect(openingBid("T62", "KQ93", "KT8", "A87", history: run), "Double");
      expect(openingBid("T62", "9873", "KT8", "987", history: run), "Pass");
    });

    test("cue bid of their suit is a limit raise or better", () {
      // Manual-play hands: over a two-level overcall the invitational jump
      // raise would be game (or pass 3NT for a minor), so the cue bid
      // carries every 11+ raise, majors and minors alike.
      final h = ["1S", "2H", "pass"];
      expect(openingBid("AK63", "A73", "54", "5432", history: h), "2S");
      expect(openingBid("AK63", "A73", "K4", "5432", history: h), "2S");
      expect(openingBid("K963", "A73", "54", "5432", history: h), "3H");
      final m = ["1S", "2C", "pass"];
      expect(openingBid("AK76", "8732", "54", "A32", history: m), "2S");
      expect(openingBid("9876", "AK3", "542", "AK2", history: m), "2S");
      expect(openingBid("K976", "8732", "54", "A32", history: m), "3C");
      // Over a one-level overcall too: the cue shows 11+, and the jump
      // raise is preemptive (SAYC).
      final one = ["1C", "1H", "pass"];
      expect(openingBid("AK63", "A73", "542", "543", history: one), "2C");
      expect(openingBid("AK63", "A73", "K42", "543", history: one), "2C");
      expect(openingBid("AK76", "873", "A32", "543",
              history: ["1C", "1D", "pass"]),
          "2C");
    });

    test("single jump raise of an overcall is preemptive", () {
      final h = ["1H", "1S", "pass"];
      expect(openingBid("Q876", "J2", "K874", "432", history: h), "3S");
      expect(openingBid("Q87", "J62", "K874", "432", history: h), "2S");
      // Five trumps (or four with shortness) jump to game instead.
      expect(openingBid("Q8765", "J2", "K874", "32", history: h), "4S");
      expect(openingBid("Q876", "J2", "K8742", "32", history: h), "3S");
      expect(openingBid("Q876", "J32", "K8742", "3", history: h), "4S");
      // Minor: preemptive 3D over 1C 1D.
      expect(openingBid("Q76", "J2", "K874", "8432",
              history: ["1C", "1D", "pass"]),
          "3D");
      // With no cue available (their 1NT) and no jump below game, the
      // single raise covers invitational values too.
      expect(openingBid("A76", "K32", "Q874", "432",
              history: ["1NT", "2H", "pass"]),
          "3H");
    });

    test("advancing an overcall after a negative double: systems on", () {
      final h = ["1C", "1S", "X"];
      expect(openingBid("Q87", "J62", "K874", "432", history: h), "2S");
      expect(openingBid("Q876", "J2", "K874", "432", history: h), "3S");
      expect(openingBid("Q8765", "J2", "K874", "32", history: h), "4S");
      expect(openingBid("K63", "A73", "A54", "K543", history: h), "2C");
      // Redouble: 10+ without a fit; weak hands without a fit pass.
      expect(openingBid("Q2", "AQ73", "KJ54", "543", history: h), "Redouble");
      expect(openingBid("32", "Q873", "J954", "543", history: h), "Pass");
      // The overcaller then answers the cue bid as usual.
      expect(openingBid("KJ872", "K95", "Q43", "64",
              history: [...h, "2C", "pass"]),
          "2S");
    });

    test("negative doubler reads opener's rebid over the advancer's raise",
        () {
      // Self-play deal 280 (seed 1): opener's 2S over the 2H raise is the
      // cheapest bid, not a 16-18 jump; a 9-count competes no further.
      final h = ["1D", "1H", "X", "2H", "2S", "pass"];
      expect(openingBid("A765", "2", "976", "KJ865", history: h), "Pass");
      expect(openingBid("A765", "2", "976", "AQJ65", history: h),
          "3S"); // 12 total invites
    });

    test("opener answers the negative double over the advancer's redouble",
        () {
      // Self-play deal 202 (seed 1): the redoubled 1S was passed out.
      expect(openingBid("AT53", "96", "J6", "AQJ63",
              history: ["1C", "1S", "X", "XX"]),
          isNot("Pass"));
      expect(openingBid("Q94", "K87", "AQT985", "9",
              history: ["1D", "1H", "X", "XX"]),
          "2D");
    });

    test("advancer passes the minimum signoff with a limit raise", () {
      final h = ["1H", "1S", "pass", "2H", "pass", "2S", "pass"];
      expect(openingBid("KQ3", "J62", "A854", "832", history: h), "Pass");
      expect(openingBid("KQ3", "J62", "A854", "K32", history: h), "4S");
    });

    test("preemptive jump to game in partner's major", () {
      final h = ["1S", "2H", "pass"];
      // Weak with five trumps, or four and a singleton or void.
      expect(openingBid("5", "KJ873", "Q8742", "32", history: h), "4H");
      expect(openingBid("-", "Q8732", "KJ8742", "32", history: h), "4H");
      expect(openingBid("5", "KJ87", "Q87432", "32", history: h), "4H");
      // Four trumps without shortness, or only three, make the plain raise.
      expect(openingBid("T5", "KJ87", "Q874", "432", history: h), "3H");
      expect(openingBid("5", "KJ8", "Q87432", "432", history: h), "3H");
      // Strong hands still cue-bid.
      expect(openingBid("5", "KQ873", "AK742", "32", history: h), "2S");
      // Also over a one-level overcall.
      expect(openingBid("5", "KJ873", "Q8742", "32",
              history: ["1C", "1H", "pass"]),
          "4H");
      // Over a weak jump overcall 4H is the plain raise, not a new rung.
      expect(openingBid("T5", "KJ87", "Q874", "432",
              history: ["1S", "3H", "pass"]),
          "4H");
    });

    test("overcaller's rebid over the cue bid", () {
      final h = ["1S", "2H", "pass", "2S", "pass"];
      expect(openingBid("T5", "KQJ85", "K54", "Q32", history: h), "3H");
      expect(openingBid("T5", "KQJ85", "AK4", "Q32", history: h), "4H");
      // With a major the known fit beats 3NT even with their suit stopped.
      expect(openingBid("A5", "KQJ85", "K54", "Q32", history: h), "4H");
      expect(openingBid("KJ872", "A95", "KQ3", "64",
              history: ["1H", "1S", "pass", "2H", "pass"]),
          "4S");
      final m = ["1S", "2C", "pass", "2S", "pass"];
      expect(openingBid("A5", "K4", "Q54", "AKJ852", history: m), "3NT");
      expect(openingBid("T5", "Q4", "954", "AKJ852", history: m), "3C");
      // Self-play deal 149 (seed 1): the long-suit 17-count now reaches
      // the making 5D opposite the cue.
      expect(openingBid("KQJT6", "A6", "T983", "87",
              history: ["pass", "1H", "2D", "pass"]),
          "2H");
      expect(openingBid("97", "4", "AKQJ542", "AT6",
              history: ["pass", "1H", "2D", "pass", "2H", "pass"]),
          "5D");
    });

    test("advancer continues after the overcaller's minimum signoff", () {
      final h = ["1S", "2H", "pass", "2S", "pass", "3H", "pass"];
      expect(openingBid("AK63", "A73", "K4", "5432", history: h), "4H");
      expect(openingBid("AK63", "A73", "54", "5432", history: h), "Pass");
      final m = ["1S", "2C", "pass", "2S", "pass", "3C", "pass"];
      expect(openingBid("A876", "AK3", "542", "K32", history: m), "3NT");
      expect(openingBid("9876", "AK3", "A42", "AK2", history: m), "5C");
      expect(openingBid("9876", "AK3", "542", "AK2", history: m), "Pass");
      expect(openingBid("AK63", "A73", "54", "5432",
              history: ["1S", "2H", "pass", "2S", "pass", "4H", "pass"]),
          "Pass");
      // Self-play deal 1022 (seed 1): opener doubling the 13+ cue changes
      // nothing, and the advancer still bids game.
      expect(openingBid("AQT2", "KQ2", "54", "A964",
              history: ["1D", "1S", "pass", "2D", "X", "2S", "pass"]),
          "4S");
    });

    test("responder plays the known 5-3 major fit instead of 3NT", () {
      // Manual-play hand: 3-card heart support opposite the 1H opening
      // chose 3NT after opener's 2D (and 2NT) rebid.
      final h = ["1H", "pass", "2C", "pass"];
      expect(openingBid("63", "A32", "K2", "AK5432",
              history: [...h, "2D", "pass"]),
          "4H");
      expect(openingBid("63", "A32", "K2", "AK5432",
              history: [...h, "2NT", "pass"]),
          "4H");
      // Same after a one-level response and other rebids.
      final one = ["1H", "pass", "1S", "pass"];
      for (final rebid in ["1NT", "2C", "2D"]) {
        expect(openingBid("Q632", "A32", "K2", "AK54",
                history: [...one, rebid, "pass"]),
            "4H",
            reason: rebid);
      }
      // Opposite the 18+ jump shift a 16-count has slam values: still in
      // the major fit.
      expect(openingBid("Q632", "A32", "K2", "AK54",
              history: [...one, "3D", "pass"]),
          "6H");
      // With only a doubleton, 3NT stays.
      expect(openingBid("Q632", "A3", "K32", "AK54",
              history: [...one, "2C", "pass"]),
          "3NT");
      // Opening a minor promises no five-card suit: unchanged.
      expect(openingBid("A32", "63", "K2", "AK5432",
              history: ["1D", "pass", "2C", "pass", "2NT", "pass"]),
          "3NT");
    });

    test("fallback plays game in a long major rather than 3NT", () {
      // Manual-play hand: seven spades opposite partner's 1NT advance chose
      // 3NT because no support was promised.
      final h = ["1C", "1S", "pass", "1NT", "pass"];
      expect(openingBid("AQT9763", "KQ2", "7", "A2", history: h), "4S");
      // Six cards too, including the flattest 6-3-2-2 shape.
      expect(openingBid("AQ9763", "KQ2", "7", "A32", history: h), "4S");
      expect(openingBid("AQ9763", "KQ2", "72", "A3", history: h), "4S");
    });

    test("fallback plays game in a long major when they hold the contract",
        () {
      // Manual-play hands: after their 2S cue-bid raise and 3D, the
      // fallback bid 3NT with a diamond stopper and passed without one.
      // Their cue bid of our suit doesn't make spades their suit.
      final h = ["1S", "2D", "2H", "2S", "X", "3D", "pass", "pass"];
      expect(openingBid("AKJ6543", "T8", "A62", "9", history: h), "4S");
      expect(openingBid("AKJ6543", "T8", "762", "A", history: h), "4S");
    });

    test("opener prefers 3NT to five of a minor opposite a raise", () {
      // Manual-play hand: a balanced 14-count bid 5D opposite the 11-13
      // limit raise.
      final limit = ["1D", "pass", "3D", "pass"];
      expect(openingBid("Q876", "A2", "A543", "A32", history: limit), "3NT");
      expect(openingBid("A7", "K2", "AQ8543", "A32", history: limit), "3NT");
      // A singleton makes eleven tricks realistic with 15+.
      expect(openingBid("7", "AK2", "AQ8543", "K32", history: limit), "5D");
      expect(openingBid("7", "A32", "KQ854", "A432", history: limit),
          "Pass"); // 14 with shortness
      expect(openingBid("7", "A32", "KQ854", "9432", history: limit),
          "Pass"); // 13 total: minimum
      // Opposite the single raise game needs 19+.
      final single = ["1D", "pass", "2D", "pass"];
      expect(openingBid("AQ8", "KJ2", "AK543", "A3", history: single), "3NT");
      expect(openingBid("7", "AKJ2", "AKQ854", "A3", history: single), "5D");
      expect(openingBid("Q876", "A2", "AK543", "A3", history: single), "3D");
      // Majors are unchanged.
      expect(openingBid("Q87", "A2", "A5432", "A32",
              history: ["1D", "pass", "3D", "pass"]),
          "3NT");
      expect(openingBid("A2", "Q8765", "A54", "A32",
              history: ["1H", "pass", "3H", "pass"]),
          "4H");
    });

    test("minor advances of a takeout double keep 3NT in reach", () {
      // Self-play deal 1061 (seed 1): the invitational jump to 4C over the
      // double of 2H skipped 3NT, and the doubler's 5C failed where 3NT
      // made. The cheap advance now covers 0-11.
      final h = ["2H", "X", "pass"];
      expect(openingBid("53", "84", "Q6532", "Q862", history: h), "3D");
      expect(openingBid("K5", "84", "J653", "AQ862", history: h),
          "3C"); // 11 total
      // Majors and one-level minors are unchanged.
      expect(openingBid("KQ52", "84", "Q653", "A86",
              history: ["1H", "X", "pass"]),
          "2S");
      expect(openingBid("K5", "84", "Q653", "AQ862",
              history: ["1H", "X", "pass"]),
          "3C");
      // Self-play deal 2446 (seed 1): a 20-point doubler with the spade ace
      // and no shortness plays 3NT rather than 5C opposite the forced 3C.
      expect(openingBid("AT", "AKT6", "JT", "AQJ74",
              history: ["2S", "pass", "pass", "X", "pass", "3C", "pass"]),
          "3NT");
      // With a singleton, five of the minor.
      expect(openingBid("A", "AKT6", "JT5", "AQJ74",
              history: ["2S", "pass", "pass", "X", "pass", "3C", "pass"]),
          "5C");
    });

    test("strong negative double with one major and no natural bid", () {
      // Manual-play hand: 15 points, four hearts, no diamond stopper, and
      // no five-card suit passed 1C (2D).
      final h = ["1C", "2D"];
      expect(openingBid("AK8", "K964", "J65", "A76", history: h), "Double");
      // Too weak to promise another bid: still no double with one major.
      expect(openingBid("Q8", "K964", "J65", "Q762", history: h), "Pass");
      // Both majors: the ordinary negative double.
      expect(openingBid("Q874", "K964", "J6", "Q76", history: h), "Double");
      // A stopper allows a natural 3NT instead.
      expect(openingBid("AK8", "K964", "KJ5", "976", history: h), "3NT");
    });

    test("continuing after the strong one-major negative double", () {
      const r = "AK8 K964 J65 A76";
      String bid(String h) {
        final p = r.split(" ");
        return openingBid(p[0], p[1], p[2], p[3],
            history: h.split(" "));
      }

      expect(bid("1C 2D X pass 2H pass"), "4H");
      expect(bid("1C 2D X pass 2S pass"), "3H"); // no spade fit
      expect(bid("1C 2D X pass 3S pass"), "4S"); // 4-3 opposite the jump
      expect(bid("1C 2D X pass 2NT pass"), "3NT");
      expect(bid("1C 2D X pass 3C pass"), "5C"); // no diamond stopper
      // Opener after responder shows the hearts.
      final shown = ["1C", "2D", "X", "pass", "2S", "pass", "3H", "pass"];
      expect(openingBid("KQ32", "Q82", "4", "KQJ52", history: shown), "4H");
      expect(openingBid("KQ32", "82", "A4", "KQJ52", history: shown), "3NT");
      expect(openingBid("KQ32", "82", "4", "KQJ652", history: shown), "5C");
    });

    test("1NT overcaller completes a transfer the opener doubled", () {
      // Manual-play hand: after 1H 1NT pass 2H (transfer), the opener's
      // double of its own suit left the overcaller to the fallback, which
      // passed.
      expect(openingBid("KT92", "Q643", "AK2", "A7",
              history: ["1H", "1NT", "pass", "2H", "X"]),
          "2S");
      expect(openingBid("KT92", "Q643", "AK2", "A7",
              history: ["1S", "1NT", "pass", "2D", "X"]),
          "2H");
      // Stayman doubled: answers as usual.
      expect(openingBid("KT92", "Q643", "AK2", "A7",
              history: ["1D", "1NT", "pass", "2C", "X"]),
          "2H");
      // If partner passes the double anyway, the transfer bidder completes
      // it rather than leave the side in the transfer suit doubled.
      expect(openingBid("Q8753", "J2", "9854", "32",
              history: ["1H", "1NT", "pass", "2H", "X", "pass", "pass"]),
          "2S");
      expect(openingBid("Q8753", "J2", "9854", "32",
              history: ["1NT", "pass", "2H", "X", "pass", "pass"]),
          "2S");
      expect(openingBid("J2", "Q8753", "9854", "32",
              history: ["1NT", "pass", "2D", "X", "pass", "pass"]),
          "2H");
      // Not after a natural 2H: here 1NT was a response and 2H opener's
      // rebid (self-play deal 707, seed 42).
      expect(openingBid("A2", "KQJ863", "AK2", "73",
              history: ["1H", "pass", "1NT", "pass", "2H", "X", "pass",
                  "pass"]),
          isNot("2S"));
    });

    test("a four-level raise of an overcall needs values or shape", () {
      // Manual-play hand: 6 points raised partner's 3C overcall of a weak
      // two to 4C.
      expect(openingBid("43", "Q432", "5432", "A32",
              history: ["2S", "3C", "pass"]),
          "Pass");
      expect(openingBid("43", "Q32", "5432", "A432",
              history: ["2S", "3H", "pass"]),
          "Pass");
      // 9+ raises.
      expect(openingBid("43", "Q432", "K432", "A32",
              history: ["2S", "3C", "pass"]),
          "4C");
      expect(openingBid("43", "Q32", "K432", "A432",
              history: ["2S", "3H", "pass"]),
          "4H");
      // Weak with trump length and shortness competes.
      expect(openingBid("4", "Q432", "5432", "A432",
              history: ["2S", "3C", "pass"]),
          "4C");
      // Raises of a weak jump overcall stay preemptive.
      expect(openingBid("T5", "KJ8", "Q874", "6432",
              history: ["1S", "3H", "pass"]),
          "4H");
    });

    test("responding to 1NT after an overcall: systems off", () {
      final h = ["1NT", "2C"];
      // Cue bid = Stayman, game forcing, with a four-card major.
      expect(openingBid("KQ32", "AJ32", "32", "432", history: h), "3C");
      // Natural notrump with their suit stopped.
      expect(openingBid("KQ32", "J532", "32", "K32", history: h), "2NT");
      expect(openingBid("K32", "Q2", "A432", "KJ32", history: h), "3NT");
      // Two-level suits are to play; game-going suits jump or force.
      expect(openingBid("Q8762", "J2", "7432", "32", history: h), "2S");
      expect(openingBid("AQJ432", "K2", "32", "432", history: h), "4S");
      // Length counts toward game (self-play deals 433 and 3465, seed 1).
      expect(openingBid("AKQ9643", "T873", "T7", "-", history: h), "4S");
      expect(openingBid("AT9752", "T", "AT6", "T53",
              history: ["1NT", "2H"]),
          "4S");
      expect(openingBid("AQ432", "K32", "32", "K32",
              history: ["1NT", "2H"]),
          "3S");
      // Penalty double with their suit.
      expect(openingBid("32", "J2", "A32", "AKJT92", history: h), "Double");
    });

    test("over a preempt of our 1NT: cooperative double, four-level minors",
        () {
      final h = ["1NT", "3H"];
      // Game values with no stopper and no five-card spade suit double.
      expect(openingBid("KQ32", "J5", "A32", "K432", history: h), "Double");
      expect(openingBid("32", "J5", "AK5432", "K32", history: h), "4D");
      expect(openingBid("KQ3", "A52", "K32", "J432", history: h), "3NT");
      expect(openingBid("Q32", "52", "32", "KJ5432", history: h), "Pass");
      // Opener chooses over the cooperative double.
      final x = [...h, "X", "pass"];
      expect(openingBid("AK32", "Q2", "KJ4", "Q432", history: x), "4S");
      expect(openingBid("AK3", "K2", "Q432", "AJ32", history: x), "3NT");
      expect(openingBid("AK3", "Q2", "KJ43", "Q432", history: x), "Pass");
      // Opener raises the forcing four-level minor.
      expect(openingBid("AK32", "Q32", "J4", "AQ32",
              history: [...h, "4D", "pass"]),
          "5D");
      // Over a two-level overcall the double is still penalty.
      expect(openingBid("AK3", "Q2", "KJ43", "Q432",
              history: ["1NT", "2H", "X", "pass"]),
          "Pass");
    });

    test("preempting over their 1NT", () {
      // Seven cards, or a good six, with 5-9 HCP in the direct seat.
      expect(openingBid("32", "KQJ8765", "32", "32", history: ["1NT"]), "3H");
      expect(openingBid("32", "AQ8765", "432", "32", history: ["1NT"]), "3H");
      expect(openingBid("2", "32", "AK8765", "Q432", history: ["1NT"]), "3D");
      // A poor six or too few points pass; never in the balancing seat.
      expect(openingBid("32", "Q98765", "432", "K2", history: ["1NT"]),
          "Pass");
      expect(openingBid("32", "KQJ8765", "32", "32",
              history: ["1NT", "pass", "pass"]),
          "Pass");
      // The advancer raises a major to game on a doubleton with 15+.
      expect(openingBid("AKQ2", "32", "AKJ2", "432",
              history: ["1NT", "3H", "pass"]),
          "4H");
      // Self-play deal 4936 (seed 1): no redouble when the preempt is
      // doubled (that answers only a negative double).
      expect(openingBid("8", "32", "QJT8732", "A98",
              history: ["1NT", "3S", "X"]),
          "Pass");
      // Self-play deal 1519: over the cooperative double, 3NT with their
      // suit stopped before a four-card major the double didn't promise.
      expect(openingBid("A972", "A9", "AQ85", "J43",
              history: ["1NT", "3H", "X", "pass"]),
          "3NT");
    });

    test("1NT opener and responder after the cue bid", () {
      final cue = ["1NT", "2C", "3C", "pass"];
      expect(openingBid("AK3", "Q32", "KJ4", "Q432", history: cue), "3NT");
      expect(openingBid("AK32", "Q32", "KJ4", "Q43", history: cue), "3S");
      expect(openingBid("AK3", "KQ32", "J4", "Q432", history: cue), "3H");
      // Opener raises a forcing three-level major with three.
      expect(openingBid("AK3", "Q32", "KJ4", "Q432",
              history: ["1NT", "2C", "3S", "pass"]),
          "4S");
      // Responder places the contract after the answer.
      const r = ["KQ32", "AJ32", "32", "432"];
      expect(openingBid(r[0], r[1], r[2], r[3],
              history: [...cue, "3H", "pass"]),
          "4H");
      expect(openingBid(r[0], r[1], r[2], r[3],
              history: [...cue, "3NT", "pass"]),
          "Pass");
    });

    test("minor-suit Blackwood safeguard and its exception", () {
      // Self-play deal 916 (seed 1): with 33+ combined at most one ace is
      // missing, so one ace is enough to ask with clubs as trumps.
      expect(openingBid("KQJ", "QJ", "AQ84", "KQ82",
              history: ["pass", "1S", "pass", "2C", "pass", "4C", "pass"]),
          "4NT");
      // A six-card suit missing the queen isn't self-sufficient opposite a
      // void (self-play deal 880).
      expect(openingBid("J5", "AKJT83", "KT", "754",
              history: ["1D", "2S", "3H", "pass", "4D", "pass"]),
          isNot("4H"));
    });

    test("responder's self-sufficient major past 3NT; answering the 4NT invite",
        () {
      // Self-play deal 2948 (seed 42): after opener's 4D there is no 3NT
      // to stand in for, and AKJ8532 still plays game in spades.
      expect(openingBid("AKJ8532", "AQ", "KJ", "72",
              history: ["1D", "3C", "3S", "pass", "4D", "pass"]),
          "4S");
      // Deal 1346: opener's long-minor 3NT answers responder's 4NT
      // invitation by total points (19+ shown; accept with 21+).
      final h = ["1C", "pass", "1H", "pass", "3NT", "pass", "4NT", "pass"];
      expect(openingBid("A6", "64", "A42", "AKQ932", history: h), "Pass");
      expect(openingBid("A6", "K4", "A42", "AKQ932", history: h), "6NT");
    });

    test("opener's strong minor rebids leave room for slam", () {
      final h = ["1D", "pass", "1H", "pass"];
      // Four clubs: the jump shift, not the game-forcing 4D.
      expect(openingBid("AK", "J", "AK6543", "A874", history: h), "3C");
      // Spades biddable at the one level: a jump shift to 2S, from the
      // 4m rebid and from the non-forcing 1S alike (18+).
      expect(openingBid("AQ43", "K2", "A", "AKQ543", history: ["1C", "pass", "1H", "pass"]),
          "2S");
      expect(openingBid("AKQ5", "2", "AQJ654", "A2",
              history: ["1D", "pass", "1H", "pass"]),
          "2S");
      expect(openingBid("AQ43", "2", "K2", "AKQ543",
              history: ["1C", "pass", "1D", "pass"]),
          "2S");
      // Balanced 18-19 still rebids 2NT; a minimum still bids 1S.
      expect(openingBid("AQ43", "K2", "KJ2", "AQ32",
              history: ["1C", "pass", "1D", "pass"]),
          "2NT");
      expect(openingBid("KQ43", "K2", "J2", "AQ532",
              history: ["1C", "pass", "1D", "pass"]),
          "1S");
      // A higher four-card suit: the reverse.
      expect(openingBid("K2", "AQ43", "AQJ654", "A",
              history: ["1D", "pass", "1S", "pass"]),
          "2H");
      expect(openingBid("A2", "K", "KQ43", "AKQ543",
              history: ["1C", "pass", "1S", "pass"]),
          "2D");
      expect(openingBid("AK", "J", "AKQ6543", "A87", history: h), "4D");
      // Over 4D, a Blackwood ask with support and slam values.
      final four = [...h, "4D", "pass"];
      expect(openingBid("KJ", "AQ65", "Q32", "K652", history: four), "4NT");
      expect(openingBid("QJ", "Q865", "Q32", "J652", history: four), "5D");
      // Over the jump shift, 6NT with a balanced 15+.
      final js = [...h, "3C", "pass"];
      expect(openingBid("QJ", "AQ65", "QJ2", "KQJ5", history: js), "6NT");
      expect(openingBid("QJ", "Q865", "Q32", "J652", history: js), "3NT");
    });

    test("raises keep their meanings", () {
      expect(openingBid("432", "K32", "KQ32", "432", history: ["1H", "1S"]),
          "2H");
      expect(openingBid("K32", "K32", "KQ32", "432", history: ["1H", "2C"]),
          "3H");
      // A 13-count with four trumps cue-bids; the direct 4H is preemptive.
      expect(openingBid("32", "K432", "AK32", "K32", history: ["1H", "1S"]),
          "2S");
    });

    test("three-level free bids with 12+", () {
      expect(openingBid("Q", "QJ9874", "AT3", "AQ4", history: ["1D", "2S"]),
          "3H");
    });

    test("notrump with a stopper", () {
      expect(openingBid("K32", "KJ3", "J32", "Q432", history: ["1D", "1H"]),
          "1NT");
      expect(openingBid("K32", "432", "J32", "Q543", history: ["1D", "1H"]),
          "Pass");
      expect(
          selectSaycBid(parseHand(exampleHandString),
                  ["1H", "1S"].map(BidAction.fromString).toList())
              .action
              .toString(),
          "3NT"); // 13 with a spade stopper
    });

    test("opener rebids over RHO's double of partner's response", () {
      // A double takes away no bidding space, so systems are on.
      final h = ["1C", "pass", "1H", "X"];
      expect(openingBid("AQ8", "Q842", "8", "KQ643", history: h), "2H");
      expect(openingBid("AQ84", "K8", "84", "KQ843", history: h), "1S");
      expect(openingBid("AQ8", "K84", "QJ4", "K843", history: h), "1NT");
    });

    test("opener rebids over partner's response to a takeout double", () {
      // Playtest hand: 1H was forcing but opener passed via the fallback.
      expect(
          openingBid("QT75", "AQ", "AJ96", "T75",
              history: ["1D", "X", "1H", "pass"]),
          "1NT");
      // Responder then drives to game with 15 opposite 12-14.
      expect(
          openingBid("A", "AT863", "K542", "K63",
              history: ["1D", "X", "1H", "pass", "1NT", "pass"]),
          "3NT");
      // With four hearts, opener raises as without the double.
      expect(
          openingBid("QT7", "K975", "AJ96", "T7",
              history: ["1D", "X", "1H", "pass"]),
          "2H");
    });

    test("over RHO's takeout double", () {
      expect(openingBid("KQ32", "2", "KJ32", "Q432", history: ["1H", "X"]),
          "Redouble");
      expect(openingBid("432", "K32", "KQ32", "432", history: ["1H", "X"]),
          "2H"); // systems on
    });
  });

  group("advances", () {
    test("of a takeout double", () {
      expect(openingBid("Q432", "J432", "432", "32", history: ["1D", "X", "pass"]),
          "1H"); // forced, up the line
      expect(openingBid("K432", "KQ32", "Q32", "32", history: ["1D", "X", "pass"]),
          "2H"); // 9-11 jump
      expect(openingBid("K432", "KQ32", "A32", "32", history: ["1D", "X", "pass"]),
          "4H"); // 12+
    });

    test("never jumps past game", () {
      expect(openingBid("65", "Q76", "KJ", "QJT876", history: ["4S", "X", "pass"]),
          "5C");
    });

    test("of a takeout double over their redouble", () {
      // Even with nothing, the advancer runs to a suit rather than leaving
      // partner's takeout double in for a redoubled contract.
      expect(openingBid("9642", "J843", "T74", "92", history: ["1S", "X", "XX"]),
          "2H");
      expect(openingBid("962", "J84", "T74", "9852", history: ["1S", "X", "XX"]),
          "2C");
    });

    test("three-level second suits show 15+", () {
      // 21 total: show the second suit over the two-level response
      // instead of hiding in the unlimited catch-all rebid (deal 1307).
      expect(
          openingBid("AQJ74", "98", "AK", "AQ76",
              history: ["1S", "pass", "2D", "pass"]),
          "3C");
      // Responder treats it as strong and chooses game.
      expect(
          openingBid("9", "KJ76", "Q8543", "K52",
              history: ["1S", "pass", "2D", "pass", "3C", "pass"]),
          "3NT");
      // High reverse in competition (deal 2170).
      expect(
          openingBid("A6", "AQ32", "A3", "AKT83",
              history: ["1C", "2H", "2S", "pass"]),
          "3H");
      // A minimum still lacks the strength for the three level.
      expect(
          openingBid("AQJ74", "98", "A2", "Q876",
              history: ["1S", "pass", "2D", "pass"]),
          "2S");
    });

    test("negative doubler continues over opener's rebids", () {
      // Opener's jump shows 16+: drive to game with 10+ (deal 1093).
      expect(
          openingBid("98", "QT53", "AKJT", "KJT",
              history: ["1C", "1S", "X", "pass", "3C", "pass"]),
          "5C");
      // 13 with support but no stopper: invite (deal 2861).
      expect(
          openingBid("AKQ8", "KT873", "5", "T64",
              history: ["1C", "2D", "X", "pass", "3C", "pass"]),
          "4C");
    });

    test("doubler bids on over the advance with a big hand", () {
      // 24 total (22 HCP): 3NT with their suit stopped (deal 1021).
      expect(
          openingBid("QJ9", "AQ", "AJ", "AKJ932",
              history: ["1D", "pass", "pass", "X", "pass", "1H", "pass"]),
          "3NT");
      // 21 with a solid 8-card suit: game in it (deal 1615).
      expect(
          openingBid("AKQJT843", "4", "A", "K72",
              history: ["1D", "pass", "pass", "X", "pass", "1H", "pass"]),
          "4S");
      // 22 with support: raise the forced 4D advance to game (deal 1539).
      expect(
          openingBid("A8", "KQJ82", "KJ7", "AK7",
              history: ["3S", "pass", "pass", "X", "pass", "4D", "pass"]),
          "5D");
      // 20 with a self-sufficient suit after the opponents raised (deal 47).
      expect(
          openingBid("AKQJ42", "6", "AQ43", "QT",
              history: ["2H", "X", "3H", "4D", "pass"]),
          "4S");
      // 26: accept partner's invitational jump advance (deal 890).
      expect(
          openingBid("AQ962", "AQ2", "AK", "AQ6",
              history: ["pass", "pass", "2H", "X", "pass", "4C", "pass"]),
          "5C");
      // A minimum double passes the forced advance.
      expect(
          openingBid("A432", "2", "KQ32", "Q432",
              history: ["1H", "pass", "pass", "X", "pass", "1S", "pass"]),
          "Pass");
    });

    test("overcaller rebids over the advance in a new suit", () {
      // Maximum with a self-sufficient suit: game in it (deal 1134).
      expect(
          openingBid("AKQT982", "4", "6", "Q874",
              history: ["1C", "1S", "pass", "2H", "pass"]),
          "4S");
      // Forcing 3-level advance with only a doubleton: no game raise
      // without a real fit; with their suit stopped and a running suit,
      // 3NT is the descriptive game try.
      expect(
          openingBid("JT", "62", "Q93", "AKJ632",
              history: ["2D", "3C", "pass", "3S", "pass"]),
          "3NT");
      // Forcing minor advance: 3NT with their suit stopped (deal 120).
      expect(
          openingBid("9854", "KJ2", "AJT82", "A",
              history: ["1H", "2D", "pass", "3C", "pass"]),
          "3NT");
      // Two-level advance may be passed with a misfit minimum (deal 2451).
      expect(
          openingBid("J32", "7", "A654", "KQJ84",
              history: ["1S", "2C", "pass", "2H", "pass"]),
          "Pass");
    });

    test("doubler rescues when their redouble is passed back around", () {
      // Advancer's pass over the redouble asks the doubler to pick a suit;
      // passing again would let the opponents play 1S redoubled.
      expect(
          openingBid("A8", "Q973", "QJ5", "KJ85",
              history: ["1S", "X", "XX", "pass", "pass"]),
          "2H");
      expect(
          openingBid("A8", "Q97", "QJ5", "KJ852",
              history: ["1S", "X", "XX", "pass", "pass"]),
          "2C");
    });

    test("of an overcall", () {
      expect(openingBid("K32", "Q432", "432", "Q32", history: ["1D", "1S", "pass"]),
          "2S");
      expect(openingBid("Q2", "K432", "KJ32", "J32", history: ["1D", "1S", "pass"]),
          "1NT");
      expect(openingBid("KQ432", "32", "432", "432", history: ["1D", "1NT", "pass"]),
          "2H"); // systems on over partner's 1NT overcall
      expect(openingBid("K32", "Q432", "432", "Q32", history: ["1D", "1S", "2D"]),
          "2S"); // free advance over their raise
    });

    test("balancing 1NT is lighter than a direct overcall", () {
      final h = ["1H", "pass", "pass"];
      // 12 balanced with a stopper reopens...
      expect(openingBid("A43", "A43", "A43", "5432", history: h), "1NT");
      // ...10 doesn't, and neither does 12 without a stopper.
      expect(openingBid("K43", "A43", "K43", "T432", history: h), "Pass");
      expect(openingBid("A43", "432", "A43", "A432", history: h), "Pass");
      // 17+ balanced doubles first (too strong for the balancing 1NT).
      expect(openingBid("AQ3", "A43", "KQ3", "Q432", history: h), "Double");
      // Direct seat is unchanged: 12 with a stopper passes.
      expect(openingBid("A43", "A43", "A43", "5432", history: ["1H"]), "Pass");
    });

    test("advancer needs a king extra opposite a balancing 1NT", () {
      final h = ["1H", "pass", "pass", "1NT", "pass"];
      // 10 opposite 11-16 is not a game force (was 3NT on 21 combined).
      expect(openingBid("K43", "Q43", "KJ4", "J432", history: h), "Pass");
      // 11-12 invites, 13+ bids game.
      expect(openingBid("K43", "Q43", "KJ4", "Q432", history: h), "2NT");
      expect(openingBid("A43", "QJ3", "KJ4", "Q432", history: h), "3NT");
      // Stayman also needs the extra values.
      expect(openingBid("K43", "QJ32", "K43", "432", history: h), "Pass");
      // Opposite a direct 1NT overcall the usual thresholds apply.
      expect(
          openingBid("K43", "Q43", "KJ4", "J432",
              history: ["1D", "1NT", "pass"]),
          "3NT");
    });

    test("advancer continues after the systems-on answer", () {
      // Self-play deal 53 (seed 1): balancing 1NT, Stayman found the wrong
      // major; 12 HCP opposite 11-16 invites instead of passing 2H.
      expect(
          openingBid("J732", "KT", "AT4", "AT94",
              history: ["1H", "pass", "pass", "1NT", "pass", "2C", "pass",
                  "2H", "pass"]),
          "2NT");
      // With the 4-4 spade fit found, an invitational raise.
      expect(
          openingBid("J732", "KT", "AT4", "AT94",
              history: ["1H", "pass", "pass", "1NT", "pass", "2C", "pass",
                  "2S", "pass"]),
          "3S");
      // Opposite a direct overcall (15-18) the same hand drives to game.
      expect(
          openingBid("J732", "KT", "AT4", "AT94",
              history: ["1H", "1NT", "pass", "2C", "pass", "2H", "pass"]),
          "3NT");
    });

    test("1NT overcaller answers systems-on responses", () {
      // Direct overcall: complete the transfer.
      expect(
          openingBid("K64", "T92", "AQ3", "KQ52",
              history: ["1D", "1NT", "pass", "2H", "pass"]),
          "2S");
      // Balancing 1NT after 1H-pass-pass: partner's 2H is still a
      // transfer to spades, not a raise of their suit.
      expect(
          openingBid("K64", "T92", "AQ3", "KQ52",
              history: ["1H", "pass", "pass", "1NT", "pass", "2H", "pass"]),
          "2S");
      // Stayman gets answered too.
      expect(
          openingBid("K64", "QJT9", "AQ3", "KQ5",
              history: ["1D", "1NT", "pass", "2C", "pass"]),
          "2H");
      // Advancer with a weak hand passes the completed transfer.
      expect(
          openingBid("Q9872", "43", "862", "743",
              history: ["1H", "pass", "pass", "1NT", "pass", "2H", "pass",
                  "2S", "pass"]),
          "Pass");
    });

    test("strong advance of a minor overcall", () {
      final h = ["1H", "2C", "2H"];
      // 13+ with a big fit and no heart stopper: game in the minor.
      expect(openingBid("A2", "32", "432", "AQJ432", history: h), "5C");
      // Same shape with a stopper prefers notrump.
      expect(openingBid("A2", "A32", "32", "AQJ432", history: h), "3NT");
      expect(openingBid("2", "A32", "432", "AQJ432", history: h), "2NT");
      // 13+ with only three trumps and no stopper: cue bid their suit
      // (limit raise or better).
      expect(openingBid("AK32", "432", "A32", "Q32", history: h), "3H");
    });

    test("overcaller after partner's cue bid", () {
      final h = ["1H", "2C", "2H", "3H", "pass"];
      // With their suit stopped, choose 3NT.
      expect(openingBid("K2", "KJ2", "32", "KQT943", history: h), "3NT");
      // Minimum, no stopper: sign off (never pass the forcing cue).
      expect(openingBid("KQ2", "432", "2", "KQT943", history: h), "4C");
      // Extra values, no stopper: game in the minor.
      expect(openingBid("AQ2", "32", "A2", "KQJ943", history: h), "5C");
      // Opener bidding over the cue relieves the force but not the values.
      final contested = ["1H", "2C", "2H", "3H", "4H"];
      expect(openingBid("AQ2", "32", "A2", "KQJ943", history: contested), "5C");
      expect(openingBid("KQ2", "432", "2", "KQT943", history: contested), "Pass");
      // Opponent doubling the cuebid is treated the same as a pass.
      final doubled = ["1H", "2C", "2H", "3H", "X"];
      expect(openingBid("AQ2", "32", "A2", "KQJ943", history: doubled), "5C");
      expect(openingBid("KQ2", "432", "2", "KQT943", history: doubled), "4C");
    });

    test("free advances are not forced", () {
      expect(openingBid("KQ32", "432", "K432", "32", history: ["1H", "X", "2H"]),
          "2S");
      expect(openingBid("Q432", "432", "J432", "32", history: ["1H", "X", "2H"]),
          "Pass");
    });

    test("advances of a weak jump overcall need extra strength", () {
      // 10 points was a free 3-level advance opposite a sound overcall,
      // but partner's jump showed only 5-9.
      expect(
          openingBid("Q9762", "Q", "QT743", "Q5",
              history: ["1H", "3C", "3H"]),
          "Pass");
    });
  });

  group("competitive continuations", () {
    test("unusual 2NT minor invitations need 10+ points", () {
      // Manual play: 7 HCP with six spades (9 points) jumped to 4D, and the
      // 12-HCP overcaller accepted; 5D went down three.
      expect(
          openingBid("A98643", "T4", "K94", "32",
              history: ["1C", "2NT", "pass"]),
          "3D");
      // Five of a minor needs 14+ to accept.
      expect(
          openingBid("K", "Q9762", "AQ532", "J6",
              history: ["1C", "2NT", "pass", "4D", "pass"]),
          "Pass");
      expect(
          openingBid("K98", "T4", "KJ94", "K432",
              history: ["1C", "2NT", "pass"]),
          "4D"); // 10 HCP, four trumps
    });

    test("opener after partner's negative double", () {
      final h = ["1D", "1S", "X", "pass"];
      expect(openingBid("432", "KQ32", "AKJ32", "2", history: h), "2H");
      expect(openingBid("32", "KQ32", "AKQJ32", "2", history: h), "3H");
      expect(openingBid("K32", "K32", "AQJ32", "32", history: h), "1NT");
      expect(openingBid("32", "432", "AKJ432", "A2", history: h), "2D");
    });

    test("reopening seat", () {
      final h = ["1D", "1S", "pass", "pass"];
      expect(openingBid("2", "K432", "AQ432", "K32", history: h), "Double");
      expect(openingBid("432", "K4", "AKJ432", "Q2", history: h), "2D");
      expect(openingBid("A32", "K32", "AQJ32", "A2", history: h), "1NT");
      expect(openingBid("KQ32", "K32", "AQ432", "2", history: h), "Pass");
    });

    test("high reopening double needs support for the unbid majors", () {
      final h = ["1D", "3C", "pass", "pass"];
      // A double would force partner to the three level, and with 4-2 in
      // the majors there is no safe landing spot.
      expect(openingBid("AK32", "52", "QT987", "K2", history: h), "Pass");
      // With both majors, reopen.
      expect(openingBid("AK32", "K53", "QT987", "2", history: h), "Double");
    });

    test("sandwich seat", () {
      expect(openingBid("KQ32", "2", "AJ32", "K432", history: ["1H", "pass", "2H"]),
          "Double");
      expect(openingBid("AKJ32", "32", "K32", "K32", history: ["1H", "pass", "2H"]),
          "2S");
      final twoSuits = selectSaycBid(hand("2", "KQ32", "A32", "AQ432"),
          ["1D", "pass", "1S"].map(BidAction.fromString).toList());
      expect(twoSuits.action.toString(), "Double");
      expect(twoSuits.meaning.suitLengths[Suit.hearts], const Range(low: 4));
      expect(openingBid("K32", "K32", "Q432", "Q32", history: ["1D", "pass", "1S"]),
          "Pass");
    });

    test("sandwich seat takeout double depends on the strength of a raise", () {
      String bid(List<String> history) =>
          openingBid("4", "KQ43", "KJ32", "KJ32", history: history);
      // The raise can be weak.
      expect(bid(["1S", "pass", "2S"]), "Double");
      expect(bid(["2S", "pass", "3S"]), "Double");
      // Over a preemptive raise to game, a double needs 15+ HCP.
      final game = ["1S", "pass", "4S"];
      expect(bid(game), "Pass");
      expect(openingBid("4", "KQ43", "KQ32", "KJ32", history: game), "Pass");
      expect(openingBid("4", "KQ43", "KQ32", "KQ32", history: game), "Double");
      // The raise shows values.
      expect(bid(["1S", "pass", "3S"]), "Pass");
      expect(bid(["2S", "pass", "4S"]), "Pass");
      expect(bid(["3S", "pass", "4S"]), "Pass");
      // Even a very strong hand passes.
      expect(
          openingBid("42", "AKQ3", "KQ32", "AJ2", history: ["2S", "pass", "4S"]),
          "Pass");
    });

    test("advancing a double of a preemptive raise to 4S", () {
      final h = ["1S", "pass", "4S", "X", "pass"];
      // No five-card suit: leave the double in, whatever the strength.
      expect(openingBid("32", "J432", "9843", "852", history: h), "Pass");
      expect(openingBid("2", "QJ32", "K843", "Q852", history: h), "Pass");
      // With one, bid it.
      expect(openingBid("32", "QJ932", "843", "852", history: h), "5H");
      expect(openingBid("32", "J32", "843", "K9852", history: h), "5C");
      // Over 4H there's room to bid 4S.
      expect(
          openingBid("J432", "32", "9843", "852",
              history: ["1H", "pass", "4H", "X", "pass"]),
          "4S");
    });

    test("four-level overcall of a raised weak two", () {
      final h = ["2S", "pass", "3S"];
      // Six hearts with opening values, or five with extra strength.
      expect(openingBid("A4", "AK65432", "A4", "J3", history: h), "4H");
      expect(openingBid("A4", "AK65432", "A4", "Q3", history: h), "4H");
      expect(openingBid("4", "AQJ975", "KQ4", "J32", history: h), "4H");
      expect(openingBid("A4", "AKJ32", "KJ42", "32", history: h), "4H");
      expect(openingBid("K43", "AQJ32", "K42", "32", history: h), "Pass");
      expect(openingBid("43", "QJ9754", "K42", "K2", history: h), "Pass");
      // Minors need six cards, and a takeout double comes first.
      for (final open in ["2H", "2S"]) {
        final h = [open, "pass", "3${open[1]}"];
        expect(openingBid("43", "43", "AKJ975", "KQ2", history: h), "4D");
        expect(openingBid("43", "43", "KQ2", "AKJ975", history: h), "4C");
        expect(openingBid("43", "43", "AKJ97", "KQ32", history: h), "Pass");
      }
      expect(openingBid("4", "A32", "KQJ975", "K32", history: h), "Double");
      // Not over a limit raise.
      expect(
          openingBid("A4", "AK65432", "A4", "J3",
              history: ["1S", "pass", "3S"]),
          "Pass");
    });

    test("sandwich seat over a 1NT response", () {
      expect(
          openingBid("4", "AKJ432", "AJ5", "432",
              history: ["1C", "pass", "1NT"]),
          "2H");
      expect(
          openingBid("KQ32", "2", "KQ42", "KQ52",
              history: ["1H", "pass", "1NT"]),
          "Double");
      expect(
          openingBid("Q432", "Q32", "K32", "Q32",
              history: ["1C", "pass", "1NT"]),
          "Pass");
    });

    test("sandwich seat over a 2NT response", () {
      for (final open in ["1D", "2D"]) {
        final h = [open, "pass", "2NT"];
        // A weak five-card suit or takeout shape isn't enough.
        expect(openingBid("J7654", "AQ32", "2", "AJ4", history: h), "Pass");
        expect(openingBid("KQ32", "KQ42", "2", "KJ52", history: h), "Pass");
        // A good five-card suit or a six-card suit is.
        expect(openingBid("AKJ76", "AQ3", "32", "J54", history: h), "3S");
        expect(openingBid("J76543", "AQ3", "2", "AJ4", history: h), "3S");
        // Very strong hands still double.
        expect(openingBid("KJ2", "AQJ2", "A2", "KQ43", history: h), "Double");
      }
    });

    test("sandwich seat over a 3NT response", () {
      for (final open in ["1D", "2D", "3D"]) {
        final h = [open, "pass", "3NT"];
        // Takeout shape or a five-card suit isn't enough to compete.
        expect(openingBid("J7654", "AQ32", "2", "AJ4", history: h), "Pass");
        expect(openingBid("AKJ76", "AQ3", "32", "J54", history: h), "Pass");
        // A strong hand doubles for penalty, if their suit won't run.
        expect(openingBid("KJ2", "AQJ2", "A2", "KQ43", history: h), "Double");
        expect(openingBid("KJ2", "AQJ2", "32", "AKQ3", history: h), "Pass");
        // Partner leaves the double in.
        final doubled = [...h, "X", "pass"];
        expect(openingBid("Q9832", "854", "2", "9876", history: doubled), "Pass");
      }
      expect(
          openingBid("J7654", "AQ32", "2", "AJ4",
              history: ["2D", "pass", "4NT"]),
          "Pass");
    });

    test("responder's second call after a negative double", () {
      final h = ["1D", "1S", "X", "pass", "2H", "pass"];
      expect(openingBid("432", "KQ32", "Q32", "J32", history: h), "Pass");
      expect(openingBid("432", "KQ32", "QJ2", "QJ2", history: h), "3H");
      expect(openingBid("A32", "KQ32", "QJ2", "J32", history: h), "4H");
      expect(
          openingBid("432", "KQ32", "Q32", "J32",
              history: ["1D", "1S", "X", "pass", "3H", "pass"]),
          "4H"); // accepting the jump
    });

    test("competing when partner passes", () {
      final h = ["1S", "2C", "2S", "3C", "pass", "pass"];
      expect(openingBid("K432", "Q32", "K32", "432", history: h), "3S");
      expect(openingBid("K32", "Q432", "K32", "432", history: h), "Pass");
    });

    test("penalty pass of a reopening double", () {
      final h = ["1D", "1S", "pass", "pass", "X", "pass"];
      expect(openingBid("AKJ32", "432", "32", "432", history: h), "Pass");
      expect(openingBid("432", "K432", "Q32", "432", history: h), "2H");
    });

    test("no invitational jump into game when advancing a high double", () {
      final h = ["1D", "3C", "pass", "pass", "X", "pass"];
      final history = h.map(BidAction.fromString).toList();
      // With no jump available below game, the cheap advance covers all
      // hands below game-forcing strength, with a range that says so.
      final weak = selectSaycBid(hand("AJ4", "J5432", "432", "32"), history);
      expect(weak.action.toString(), "3H"); // 6 total
      expect(weak.meaning.totalPoints, const Range(high: 11));
      final invite = selectSaycBid(hand("AJ4", "AJ432", "432", "32"), history);
      expect(invite.action.toString(), "3H"); // 11 total
      expect(invite.meaning.totalPoints, const Range(high: 11));
      // With real game values, bid it.
      expect(openingBid("AJ4", "AKJ32", "432", "32", history: h), "4H");
    });

    test("an action double converts to penalties only with trump tricks", () {
      expect(
          openingBid("Q5", "AKJ85", "K42", "J53",
              history: ["1H", "pass", "2H", "2S", "pass", "pass", "X",
                        "pass"]),
          "3H"); // doubleton: pull to the known fit
      expect(
          openingBid("QT85", "AKJ85", "K42", "3",
              history: ["1H", "pass", "2H", "2S", "pass", "pass", "X",
                        "pass"]),
          "Pass"); // four trumps: defend
    });
  });

  group("response rule coverage", () {
    test("19-20 balanced over a minor invites slam with 4NT", () {
      final strong = selectSaycBid(hand("Q98", "K64", "AKQ", "KQT9"),
          ["1C", "pass"].map(BidAction.fromString).toList());
      expect(strong.action.toString(), "4NT");
      expect(strong.meaning.hcp, const Range(low: 19, high: 20));
    });

    test("12 HCP with a length point makes the limit raise", () {
      expect(openingBid("JT9", "A2", "JT6", "KQJ83", history: ["1C", "pass"]),
          "3C");
      expect(openingBid("K6", "A98", "AJT83", "763", history: ["1D", "pass"]),
          "3D");
      // 13 HCP balanced with support still prefers 2NT.
      expect(openingBid("J98", "K64", "A32", "KQT9", history: ["1C", "pass"]),
          "2NT");
    });

    test("flat game-force with 3-card support bids 2C on three", () {
      final short2c = selectSaycBid(hand("953", "QJ87", "KJ4", "AQ4"),
          ["1S", "pass"].map(BidAction.fromString).toList());
      expect(short2c.action.toString(), "2C");
      expect(short2c.meaning.suitLengths[Suit.clubs], const Range(low: 3));
      expect(openingBid("J92", "A542", "A84", "A87", history: ["1S", "pass"]),
          "2C");
    });
  });

  group("fallback bidder", () {

    test("2NT over an overcall is answered as a natural invite", () {
      // Self-play deal 44 (seed 42): opener read the natural 11-12 2NT as
      // Jacoby and signed off in 3H with 17 total.
      expect(openingBid("T6", "AKQ643", "J", "AJT2",
              history: ["1H", "2D", "2NT", "pass"]),
          "4H");
      expect(openingBid("T6", "KQJ643", "J2", "QT2",
              history: ["1H", "2D", "2NT", "pass"]),
          "3H");
      expect(openingBid("T63", "KQJ64", "J2", "QT2",
              history: ["1H", "2D", "2NT", "pass"]),
          "Pass");
    });

    test("opener bids on over a weak preference after a reverse", () {
      // Self-play deal 58 (seed 42): 22 total passed partner's 3D
      // preference to the reverse.
      expect(openingBid("KQ4", "AKT5", "AJ942", "A",
              history: ["1D", "pass", "1NT", "pass", "2H", "pass", "3D",
                  "pass"]),
          "3NT");
      expect(openingBid("K4", "AKT5", "AJ942", "84",
              history: ["1D", "pass", "1NT", "pass", "2H", "pass", "3D",
                  "pass"]),
          "Pass");
    });

    test("overcaller needs a real fit and maximum to raise the advance to game",
        () {
      // Manual-play hand: 13 total with a doubleton raised the unlimited
      // 3D advance (10+, 5+ diamonds) straight to 5D.
      final h = ["2H", "3C", "pass", "3D", "pass"];
      expect(openingBid("K9", "J5", "84", "AKT8754", history: h), "4C");
      expect(openingBid("K9", "J5", "QJ84", "AKT87", history: h), "5D");
    });

    test("reopening-double advance prefers opener's suit with support", () {
      // Manual-play hand: the forced advance bid 3C on four small instead
      // of returning to the known 5-3 heart fit.
      final h = ["1H", "2D", "pass", "pass", "X", "pass"];
      expect(openingBid("Q87", "972", "K54", "8532", history: h), "2H");
      // The penalty pass still comes first with a diamond stack.
      expect(openingBid("Q87", "972", "KQJT8", "85", history: h), "Pass");
      // Without support, the best-suit advance stands.
      expect(openingBid("Q87", "97", "K54", "85432", history: h), "3C");
    });

    test("reopening-double advance with support and invitational values", () {
      // Manual-play hand: 9 points with 3-card support jumped to 4D in a
      // 4-card suit instead of bidding the known heart fit.
      expect(openingBid("T62", "K95", "JT87", "AJ6",
              history: ["1H", "2S", "pass", "pass", "X", "pass"]),
          "3H");
      // With room below game, 9-11 jumps in opener's suit to invite and
      // 12+ bids the game; weaker hands take the cheap preference.
      final h = ["1H", "1S", "pass", "pass", "X", "pass"];
      expect(openingBid("T62", "K95", "JT87", "AJ6", history: h), "3H");
      expect(openingBid("T62", "K95", "JT87", "A96", history: h), "2H");
      expect(openingBid("T62", "K95", "KQ87", "AJ6", history: h), "4H");
      // Spade stack still passes for penalty ahead of the preference.
      expect(openingBid("KQJ9", "K95", "JT87", "A6", history: h), "Pass");
    });

    test("cue bid over the overcall shows a game-forcing raise", () {
      // Manual-play hand: 15 HCP with 3-card support passed 2S because the
      // game raise needs four trumps and 3NT needs a spade stopper.
      expect(openingBid("T62", "K95", "AT87", "AK6", history: ["1H", "2S"]),
          "3S");
      expect(openingBid("T62", "K95", "AT87", "AK6", history: ["1S", "2H"]),
          "3H");
      // Four trumps with game values also cue-bid; the direct 4H is the
      // preemptive raise.
      expect(openingBid("T6", "K952", "AT87", "AK6", history: ["1H", "2S"]),
          "3S");
      // Minor opening: cue with support and no stopper, 3NT with one.
      expect(openingBid("T62", "K9", "AT875", "AK6", history: ["1D", "2S"]),
          "3S");
      expect(openingBid("A62", "K9", "QT875", "AK6", history: ["1D", "2S"]),
          "3NT");
      // Opposite a minor a one-level major comes ahead of the cue (self-play
      // deal 429, seed 1).
      expect(openingBid("J8532", "Q2", "AKQ6", "63", history: ["1D", "1H"]),
          "1S");
    });

    test("preemptive raise to game over an overcall", () {
      // Five trumps, or four with a singleton or void, 6-12 points.
      expect(openingBid("T6", "K9532", "A873", "43", history: ["1H", "1S"]),
          "4H");
      expect(openingBid("T6", "K952", "AT8732", "4", history: ["1H", "1S"]),
          "4H");
      expect(openingBid("T6", "K952", "AT8732", "4", history: ["1H", "2S"]),
          "4H");
      // Four trumps without shortness make the ordinary raise.
      expect(openingBid("T62", "K952", "A873", "43", history: ["1H", "1S"]),
          "2H");
      // Strong hands cue-bid instead, whatever the shape.
      expect(openingBid("6", "K952", "AT873", "AK4", history: ["1H", "1S"]),
          "2S");
      // Too weak even for a preemptive raise.
      expect(openingBid("T6", "T9532", "9873", "43", history: ["1H", "1S"]),
          "Pass");
    });

    test("game raise with support when a lower-suit jump overcall takes the cue",
        () {
      // Over 1H 3C the cue would be 4C: bid the game directly.
      expect(openingBid("T62", "K95", "AT87", "AK6", history: ["1H", "3C"]),
          "4H");
      expect(openingBid("AK6", "K9", "AT875", "T62", history: ["1D", "3C"]),
          "4D");
      expect(openingBid("43", "K7", "AQJ73", "KQ72",
              history: ["1D", "3C", "4D", "pass"]),
          "5D");
    });

    test("game raise with 3-card support when the jump overcall takes the cue",
        () {
      // Manual-play hand: over 1H 3S the cue would be 4S, so a 3-card
      // game-forcing raise bids the game directly.
      expect(openingBid("T62", "K95", "AT87", "AK6", history: ["1H", "3S"]),
          "4H");
      // Minor: 4m with support and no stopper, 3NT with one; opener raises
      // the 4m game try only with extras.
      expect(openingBid("T62", "K9", "AT875", "AK6", history: ["1D", "3S"]),
          "4D");
      expect(openingBid("A62", "K9", "QT875", "AK6", history: ["1D", "3S"]),
          "3NT");
      final h = ["1D", "3S", "4D", "pass"];
      expect(openingBid("43", "K7", "AQJ73", "KQ72", history: h), "5D");
      expect(openingBid("43", "K7", "AQJ73", "Q872", history: h), "Pass");
      expect(openingBid("K4", "AQJ73", "Q65", "872",
              history: ["1H", "3S", "4H", "pass"]),
          "Pass");
    });

    test("opener still places the game when LHO raises over the cue", () {
      // Self-play deals 1814 and 429 (seed 1).
      expect(openingBid("A9", "AQ9", "KT64", "8754",
              history: ["1D", "1S", "2S", "3S"]),
          "3NT");
      expect(openingBid("AK", "6", "T9842", "KJT87",
              history: ["1D", "1H", "2H", "3H"]),
          "4D");
      expect(openingBid("K4", "AQJ73", "Q65", "872",
              history: ["1H", "2S", "3S", "4C"]),
          "4H");
    });

    test("opener and responder continue after the cue-bid raise", () {
      final major = ["1H", "2S", "3S", "pass"];
      expect(openingBid("K4", "AQJ73", "Q65", "872", history: major), "4H");
      expect(openingBid("T62", "K95", "AT87", "AK6",
              history: [...major, "4H", "pass"]),
          "Pass");
      final minor = ["1D", "2S", "3S", "pass"];
      expect(openingBid("A43", "K7", "AQJ73", "872", history: minor),
          "3NT"); // spade stopper
      expect(openingBid("43", "K7", "AQJ73", "KQ72", history: minor),
          "5D"); // 16 total, no stopper
      expect(openingBid("43", "K7", "AQJ73", "Q872", history: minor),
          "4D"); // minimum, no stopper
      expect(openingBid("T62", "K9", "AT875", "AKJ",
              history: [...minor, "4D", "pass"]),
          "5D"); // 16 total accepts
      expect(openingBid("T62", "K9", "AT875", "AK6",
              history: [...minor, "4D", "pass"]),
          "Pass"); // 15 total
      expect(openingBid("T62", "K9", "AT875", "AK6",
              history: [...minor, "3NT", "pass"]),
          "Pass");
    });

    test("reopening doubler continues over partner's preference", () {
      // Jump preference shows 9-11: accept with 16+, else pass.
      final jump = ["1H", "1S", "pass", "pass", "X", "pass", "3H", "pass"];
      expect(openingBid("K4", "AQJ73", "Q65", "872", history: jump),
          "Pass"); // 13 total
      expect(openingBid("K4", "AQJ73", "A65", "Q72", history: jump),
          "4H"); // 17 total
      // The cheap preference over a one-level overcall is 0-8: pass short
      // of a big hand.
      final cheap = ["1H", "1S", "pass", "pass", "X", "pass", "2H", "pass"];
      expect(openingBid("K4", "AQJ73", "A65", "Q72", history: cheap), "Pass");
      expect(openingBid("K4", "AQJ73", "A65", "KQ2", history: cheap),
          "4H"); // 20 total
      // Over a two-level overcall the 3H preference covers 0-11.
      final wide = ["1H", "2S", "pass", "pass", "X", "pass", "3H", "pass"];
      expect(openingBid("K4", "AQJ73", "A65", "Q72", history: wide), "Pass");
      expect(openingBid("K4", "AQJ73", "A65", "K72", history: wide),
          "4H"); // 18 total
      // Partner's game bid ends it.
      expect(openingBid("A4", "AQJ73", "A65", "KQ2",
              history: ["1H", "1S", "pass", "pass", "X", "pass", "4H", "pass"]),
          "Pass");
    });

    test("overcaller shows a second suit over the new-suit advance", () {
      // Self-play deal 3606 (seed 42): 5-5 with 17 total passed the 2C
      // advance with "no descriptive rebid".
      expect(openingBid("KT732", "KQ742", "K", "A2",
              history: ["pass", "1D", "1S", "pass", "2C", "pass"]),
          "2H");
    });

    test("game-values advance with support cue-bids instead of a new suit",
        () {
      // Self-play deal 55 (seed 42): 16 total made an unlimited 1H advance
      // the overcaller could (and did) pass.
      expect(openingBid("A652", "KQT32", "AJ7", "J",
              history: ["1C", "1D", "pass"]),
          "2C");
      // Without game values the new suit is still right.
      expect(openingBid("A652", "KQT32", "J7", "J8",
              history: ["1C", "1D", "pass"]),
          "1H");
    });

    test("balancing 1NT continuations use the lighter range", () {
      final stayman = ["1C", "pass", "pass", "1NT", "pass", "2C", "pass"];
      expect(openingBid("KJ3", "K643", "543", "AJT", history: stayman), "2H");
      final invite = ["1H", "pass", "pass", "1NT", "pass", "2NT", "pass"];
      expect(openingBid("K432", "KJ2", "QJ2", "Q32", history: invite),
          "Pass"); // 12 HCP: bottom of 11-16
      expect(openingBid("AQ32", "KJ2", "KJ2", "Q32", history: invite),
          "3NT"); // 16 HCP: top of the range accepts
    });

    test("passes when game is reached", () {
      final result = selectSaycBid(
          hand("A432", "QJ32", "QJ2", "32"),
          ["1NT", "pass", "2C", "pass", "2H", "pass", "3NT", "pass", "4S", "pass"]
              .map(BidAction.fromString)
              .toList());
      expect(result.action.toString(), "Pass");
      expect(result.meaning.description, contains("Fallback"));
    });

    test("competes to the level of combined trumps", () {
      expect(openingBid("AKJ432", "32", "32", "432",
              history: ["1D", "1S", "2D", "2S", "3D"]),
          "3S");
      expect(openingBid("AKQJ32", "A2", "K2", "432",
              history: ["1D", "1S", "2D", "2S", "3D"]),
          "4S");
    });

    test("respects partner's shown weakness", () {
      expect(openingBid("KQ32", "2", "AJ32", "K432",
              history: ["1H", "X", "2H", "pass", "pass"]),
          "Pass");
    });

    test("penalty doubles with a trump stack", () {
      expect(
          selectSaycBid(parseHand("A2 AKJT Q32 9876"),
                  ["2H", "X", "3H", "pass", "pass"]
                      .map(BidAction.fromString)
                      .toList())
              .action
              .toString(),
          "Double");
      // Never doubles an already-doubled contract.
      expect(
          selectSaycBid(parseHand("A2 AKJT Q32 9876"),
                  ["1D", "1H", "1S", "2H", "X", "pass"]
                      .map(BidAction.fromString)
                      .toList())
              .action
              .toString(),
          isNot("Double"));
    });

    test("doubles their preempt on combined strength", () {
      expect(openingBid("AKQ32", "32", "AK32", "32",
              history: ["1S", "pass", "2S", "4H"]),
          "Double");
      // Not after they've bid twice (a competitive raise, not a preempt)
      // without some defense in their suit.
      expect(openingBid("AKQ32", "32", "AK32", "32",
              history: ["1S", "2H", "2S", "4H"]),
          "Pass");
      expect(openingBid("AKQ3", "K32", "AK32", "32",
              history: ["1S", "2H", "2S", "4H"]),
          "Double");
    });

    test("penalty pass of a takeout double counts trump length and spots",
        () {
      // KJT97 over the overcaller converts at the two level; four cards
      // with three top-five honors convert at the four level.
      expect(openingBid("Q2", "KJT97", "864", "K52",
              history: ["1S", "2H", "pass", "pass", "X", "pass"]),
          "Pass");
      expect(openingBid("32", "KJT9", "J92", "Q532",
              history: ["4H", "X", "pass"]),
          "Pass");
      // Without the spots it still pulls.
      expect(openingBid("32", "K986", "J92", "Q532",
              history: ["4H", "X", "pass"]),
          isNot("Pass"));
    });
  });

  group("parity: parsing and summaries", () {
    test("ten parses as T or 10", () {
      final a = parseHand("AS KS QS JS 10S 9S 8S 7S 6S 5S 4S 3S 2S");
      final b = parseHand("AS KS QS JS TS 9S 8S 7S 6S 5S 4S 3S 2S");
      expect(a.toSet(), b.toSet());
    });

    test("invalid token rejected", () {
      expect(() => parseHand("AS KS QS JS TS 9S 8S 7S 6S 5S 4S 3S 1S"),
          throwsFormatException);
    });

    test("meaning summaries", () {
      final nt = describeSaycCall([], BidAction.noTrump(1))!.summary();
      expect(nt, contains("15-17 HCP"));
      expect(nt, contains("balanced"));
      final spade = describeSaycCall([], BidAction.fromString("1S"))!.summary();
      expect(spade, contains("5+ spades"));
      // 12+ total points (Rule of 20 openings) with the ceiling expressed in HCP (the 2C boundary).
      expect(spade, contains("12+ total points"));
      expect(spade, contains("<=21 HCP"));
      final weakTwo = describeSaycCall([], BidAction.fromString("2S"))!.summary();
      expect(weakTwo, contains("6 spades"));
      expect(weakTwo, contains("5-10 HCP"));
    });

    test("vulnerability parameter is accepted", () {
      final result = selectSaycBid(parseHand(exampleHandString), [],
          vulnerability: Vulnerability.both);
      expect(result.action.toString(), "1D");
    });
  });

  group("parity: opener rebids", () {
    test("raise responder's major after a minor opening", () {
      expect(
          openingBid("K32", "KQ32", "32", "AQ32",
              history: ["1C", "pass", "1H", "pass"]),
          "2H");
    });

    test("2NT rebid over a two-over-one", () {
      expect(
          openingBid("AKJ32", "K32", "32", "Q32",
              history: ["1S", "pass", "2C", "pass"]),
          "2NT");
    });

    test("game after a single raise with 19+", () {
      expect(
          openingBid("AKJ32", "AK2", "KJ2", "32",
              history: ["1S", "pass", "2S", "pass"]),
          "4S");
    });

    test("natural 2NT over a minor raised to game", () {
      expect(
          openingBid("K32", "K32", "AQ32", "J32",
              history: ["1D", "pass", "2NT", "pass"]),
          "3NT");
    });

    test("rebids after a 1NT response", () {
      final nt = ["1S", "pass", "1NT", "pass"];
      expect(openingBid("AKJ432", "32", "K32", "Q2", history: nt), "2S");
      expect(openingBid("AKJ32", "32", "32", "KQ32", history: nt), "2C");
      expect(openingBid("AKJ32", "K32", "Q32", "32", history: nt), "Pass");
    });

    test("weak two opener passes the raise", () {
      expect(
          openingBid("KQJ432", "32", "432", "32",
              history: ["2S", "pass", "3S", "pass"]),
          "Pass");
    });

    test("completes the transfer to spades", () {
      expect(
          openingBid("K32", "A32", "AQ32", "KJ2",
              history: ["1NT", "pass", "2H", "pass"]),
          "2S");
    });
  });

  group("parity: responder rebids", () {
    test("2NT after a Stayman denial", () {
      expect(
          openingBid("K432", "Q432", "QJ2", "32",
              history: ["1NT", "pass", "2C", "pass", "2D", "pass"]),
          "2NT");
    });

    test("4S after a spade transfer", () {
      expect(
          openingBid("KQJ432", "32", "K32", "K2",
              history: ["1NT", "pass", "2H", "pass", "2S", "pass"]),
          "4S");
    });

    test("game-try decisions", () {
      final tryH = ["1S", "pass", "2S", "pass", "3S", "pass"];
      expect(openingBid("K32", "Q432", "K32", "Q32", history: tryH), "4S");
      expect(openingBid("K32", "Q432", "Q32", "432", history: tryH), "Pass");
    });

    test("Jacoby continuations without slam values", () {
      expect(
          openingBid("K432", "A432", "AK2", "32",
              history: ["1S", "pass", "2NT", "pass", "4S", "pass"]),
          "Pass");
      expect(
          openingBid("K432", "A432", "AK2", "32",
              history: ["1S", "pass", "2NT", "pass", "3S", "pass"]),
          "4S");
    });

    test("after opener's jump raise", () {
      final jump = ["1D", "pass", "1S", "pass", "3S", "pass"];
      expect(openingBid("KQ32", "432", "Q32", "J32", history: jump), "4S");
      expect(openingBid("Q432", "K32", "432", "J32", history: jump), "Pass");
    });

    test("over opener's 2NT jump rebid", () {
      final jump = ["1D", "pass", "1S", "pass", "2NT", "pass"];
      expect(openingBid("KQ32", "432", "Q32", "J32", history: jump), "3NT");
      expect(openingBid("KQJ432", "32", "Q32", "32", history: jump), "4S");
    });

    test("2NT invite over a second suit", () {
      expect(
          openingBid("KQ32", "K32", "K32", "J32",
              history: ["1D", "pass", "1S", "pass", "2C", "pass"]),
          "2NT");
    });

    test("raising opener's second-suit major", () {
      final h = ["1C", "pass", "1D", "pass", "1H", "pass"];
      expect(openingBid("432", "K432", "AQ43", "32", history: h), "2H");
      expect(openingBid("432", "K432", "AQJ432", "-", history: h), "3H");
      expect(openingBid("432", "32", "AQ432", "J32", history: h), "1NT");
    });

    test("continuations after our 1NT response", () {
      expect(
          openingBid("32", "KQ432", "Q432", "32",
              history: ["1S", "pass", "1NT", "pass", "2C", "pass"]),
          "2S"); // preference
      expect(
          openingBid("32", "K432", "Q432", "K32",
              history: ["1S", "pass", "1NT", "pass", "2C", "pass"]),
          "Pass");
      expect(
          openingBid("32", "K432", "Q432", "K32",
              history: ["1S", "pass", "1NT", "pass", "2S", "pass"]),
          "Pass");
      expect(
          openingBid("32", "K432", "Q432", "K32",
              history: ["1S", "pass", "1NT", "pass", "3S", "pass"]),
          "4S");
      expect(
          openingBid("32", "K432", "Q432", "K32",
              history: ["1S", "pass", "1NT", "pass", "2NT", "pass"]),
          "3NT");
    });

    test("pass a 2NT rebid after a minimum two-over-one", () {
      expect(
          openingBid("K32", "432", "32", "KQJ43",
              history: ["1S", "pass", "2C", "pass", "2NT", "pass"]),
          "Pass");
    });
  });

  group("parity: competitive", () {
    test("balancing seat treated as direct", () {
      expect(
          openingBid("AKJ32", "432", "32", "432",
              history: ["1H", "pass", "pass"]),
          "1S");
    });

    test("raise beats negative double after a major opening", () {
      expect(openingBid("KQ32", "K32", "J432", "32", history: ["1H", "2C"]),
          "2H");
    });

    test("penalty double of their 1NT overcall", () {
      expect(openingBid("KQ32", "2", "KJ32", "Q432", history: ["1H", "1NT"]),
          "Double");
    });

    test("no optional double without trump quality", () {
      expect(
          selectSaycBid(parseHand("A2 5432 KQ32 A32"),
                  [BidAction.fromString("4H")])
              .action
              .toString(),
          "Pass");
    });

    test("negative-double continuations over notrump and suit rebids", () {
      expect(
          openingBid("KQ32", "432", "Q32", "J32",
              history: ["1C", "1H", "X", "pass", "1NT", "pass"]),
          "Pass");
      expect(
          openingBid("KQ32", "432", "QJ3", "KJ2",
              history: ["1C", "1H", "X", "pass", "1NT", "pass"]),
          "2NT");
      expect(
          openingBid("432", "KQ32", "Q32", "J32",
              history: ["1D", "1S", "X", "pass", "2D", "pass"]),
          "Pass");
      expect(
          openingBid("432", "KQ32", "QJ2", "QJ2",
              history: ["1D", "1S", "X", "pass", "2D", "pass"]),
          "3D");
      expect(
          openingBid("432", "KQ32", "QJ32", "32",
              history: ["1D", "1S", "X", "pass", "2C", "pass"]),
          "2D"); // preference
      expect(
          openingBid("432", "KQ32", "Q32", "J32",
              history: ["1D", "1S", "X", "pass", "2C", "pass"]),
          "Pass");
    });

    test("game after a raise with an LHO overcall", () {
      expect(
          openingBid("KQ32", "A32", "K32", "J32",
              history: ["1D", "pass", "1S", "2C", "2S", "pass"]),
          "4S");
    });

    test("pass 3NT after our natural 2NT in competition", () {
      expect(
          openingBid("K32", "KJ3", "QJ32", "Q32",
              history: ["1D", "1H", "2NT", "pass", "3NT", "pass"]),
          "Pass");
    });

    test("compete with a six-card suit when partner passes", () {
      expect(
          openingBid("KQJ432", "32", "432", "32",
              history: ["1D", "1H", "1S", "2H", "pass", "pass"]),
          "2S");
    });
  });

  group("parity: slam and third calls", () {
    test("2NT opener accepts quantitative with 21", () {
      expect(
          openingBid("AK2", "KQ2", "KQ32", "KJ2",
              history: ["2NT", "pass", "4NT", "pass"]),
          "6NT");
    });

    test("opener passes responder's signoff", () {
      expect(
          openingBid("K32", "KJ2", "AQ32", "J32",
              history: ["1D", "pass", "1S", "pass", "1NT", "pass", "2S", "pass"]),
          "Pass");
    });

    test("transfer invitation decisions", () {
      final invite = ["1NT", "pass", "2D", "pass", "2H", "pass", "2NT", "pass"];
      expect(openingBid("K32", "A32", "AQ32", "KJ2", history: invite), "4H");
      // Four trumps accept even at a minimum: 9-card fit, ruffing values.
      expect(openingBid("K32", "A432", "AQ32", "Q2", history: invite), "4H");
      // A minimum with three trumps declines into 3H, not 2NT.
      expect(openingBid("K32", "A32", "AQ32", "Q32", history: invite), "3H");
      expect(openingBid("K32", "A3", "AQ32", "Q432", history: invite), "Pass");
      expect(openingBid("KQ2", "A3", "AQ32", "Q432", history: invite), "3NT");
      expect(
          openingBid("AQ87", "A8", "QT63", "K64",
              history: ["1NT", "pass", "2H", "pass", "2S", "pass", "2NT",
                  "pass"]),
          "4S");
    });
  });

  group("parity: missed-game fixes", () {
    test("game over a jump rebid after a two-over-one", () {
      expect(
          openingBid("-", "QJ876", "AKT74", "842",
              history: ["1S", "pass", "2H", "pass", "3S", "pass"]),
          "3NT");
    });

    test("responder bids game over a jump shift after 1NT", () {
      expect(
          openingBid("32", "Q432", "KJ32", "Q32",
              history: ["1S", "pass", "1NT", "pass", "3H", "pass"]),
          "4H");
    });

    test("minimum responder still raises a jump shift with four trumps", () {
      // 6 total points, but the 9-card fit outranks a singleton "preference".
      expect(
          openingBid("5", "A987", "765", "J9753",
              history: ["1S", "pass", "1NT", "pass", "3H", "pass"]),
          "4H");
    });

    test("false preference over a jump shift needs a doubleton", () {
      expect(
          openingBid("Q2", "987", "K652", "J975",
              history: ["1S", "pass", "1NT", "pass", "3H", "pass"]),
          "3S"); // 6 points, two spades, no heart fit
      expect(
          openingBid("5", "98", "K6532", "J9753",
              history: ["1S", "pass", "1NT", "pass", "3H", "pass"]),
          "3NT"); // no tolerance for either suit: never 3S on a singleton
    });

    test("opener drives the jump-shift force to game over a preference", () {
      expect(
          openingBid("AKQ96", "KQJT5", "A4", "2", history: [
            "1S", "pass", "1NT", "pass", "3H", "pass", "3S", "pass"
          ]),
          "4S");
    });

    test("jump shift after a suit response: no singleton preference", () {
      // 7 points, singleton diamond: 3NT beats a 3D "preference".
      expect(
          openingBid("A987", "9876", "5", "QJ75",
              history: ["1D", "pass", "1S", "pass", "3C", "pass"]),
          "3NT");
    });

    test("opener continues the force over responder's suit rebid", () {
      final rebids = ["1D", "pass", "1S", "pass", "3C", "pass", "3S", "pass"];
      expect(openingBid("5", "K2", "AKJ87", "AKQ32", history: rebids),
          "3NT"); // no spade fit
      expect(openingBid("Q65", "2", "AKJ87", "AKQ3", history: rebids),
          "4S"); // three-card support
    });

    test("advancer bids 3NT over a strong overcall", () {
      expect(openingBid("KQ32", "32", "A432", "K32", history: ["2S", "3H", "pass"]),
          "3NT");
    });

    test("opener invites over 1NT with 17+", () {
      expect(
          openingBid("AQ32", "AKJ2", "2", "KJ32",
              history: ["1C", "pass", "1D", "pass", "1H", "pass", "1NT", "pass"]),
          "2NT");
    });
  });

  group("parity: fallback", () {
    test("raises partner to game in a deep auction", () {
      expect(
          openingBid("KQ32", "A32", "K32", "J32", history: [
            "1D", "pass", "1S", "pass", "2C", "pass", "2D", "pass",
            "2S", "pass"
          ]),
          "4S");
    });

    test("3NT with a stopper and combined strength", () {
      expect(
          selectSaycBid(parseHand(exampleHandString),
                  ["1D", "1H", "1S", "2H", "X", "pass"]
                      .map(BidAction.fromString)
                      .toList())
              .action
              .toString(),
          "3NT");
    });

    test("passes without values in an unknown position", () {
      expect(
          selectSaycBid(parseHand(exampleHandString),
                  ["1C", "pass", "1H", "pass", "1S"]
                      .map(BidAction.fromString)
                      .toList())
              .action
              .toString(),
          "Pass");
    });
  });

  group("parity: dispatch", () {
    test("completed auction rejected even where the fallback would apply", () {
      expect(
          () => selectSaycBid(
              parseHand(exampleHandString),
              ["1S", "pass", "2S", "pass", "pass", "pass"]
                  .map(BidAction.fromString)
                  .toList()),
          throwsStateError);
    });

    test("passed hand still responds", () {
      expect(
          openingBid("K32", "Q432", "K32", "432",
              history: ["pass", "pass", "1S", "pass"]),
          "2S");
    });
  });

  group("parity: describe and explain", () {
    test("describe 2C opening", () {
      expect(describeSaycCall([], BidAction.fromString("2C"))!.hcp,
          const Range(low: 22));
    });

    test("describe a single raise", () {
      final meaning = describeSaycCall(
          ["1S", "pass"].map(BidAction.fromString).toList(),
          BidAction.fromString("2S"))!;
      expect(meaning.totalPoints, const Range(low: 6, high: 10));
      expect(meaning.suitLengths[Suit.spades], const Range(low: 3));
    });

    test("describe Jacoby 2NT", () {
      final meaning = describeSaycCall(
          ["1H", "pass"].map(BidAction.fromString).toList(),
          BidAction.noTrump(2))!;
      expect(meaning.artificial, true);
      expect(meaning.suitLengths[Suit.hearts], const Range(low: 4));
      expect(meaning.totalPoints, const Range(low: 13));
    });

    test("describe Stayman and transfers", () {
      final nt1 = ["1NT", "pass"].map(BidAction.fromString).toList();
      final stayman = describeSaycCall(nt1, BidAction.fromString("2C"))!;
      expect(stayman.artificial, true);
      expect(stayman.hcp, const Range(low: 8));
      final transfer = describeSaycCall(nt1, BidAction.fromString("2D"))!;
      expect(transfer.artificial, true);
      expect(transfer.suitLengths[Suit.hearts], const Range(low: 5));
    });

    test("describe a negative double", () {
      final meaning = describeSaycCall(
          ["1D", "1S"].map(BidAction.fromString).toList(),
          BidAction.double())!;
      expect(meaning.artificial, true);
      expect(meaning.suitLengths[Suit.hearts], const Range(low: 4));
    });

    test("describe an overcall", () {
      final meaning = describeSaycCall(
          [BidAction.fromString("1H")], BidAction.fromString("1S"))!;
      expect(meaning.hcp, const Range(low: 8, high: 16));
      expect(meaning.suitLengths[Suit.spades], const Range(low: 5));
    });

    test("describe opener's raise of the response", () {
      final meaning = describeSaycCall(
          ["1D", "pass", "1S", "pass"].map(BidAction.fromString).toList(),
          BidAction.fromString("2S"))!;
      expect(meaning.totalPoints, const Range(low: 12, high: 15));
      expect(meaning.suitLengths[Suit.spades], const Range(low: 4));
    });

    test("describe merges weak and strong meanings", () {
      final meaning = describeSaycCall(
          ["1H", "pass"].map(BidAction.fromString).toList(),
          BidAction.fromString("1S"))!;
      expect(meaning.suitLengths[Suit.spades], const Range(low: 4));
      expect(meaning.totalPoints, const Range(low: 6));
    });

    test("describe returns null for uncovered positions", () {
      expect(
          describeSaycCall(
              ["1D", "1H", "1S", "2H", "X", "pass"]
                  .map(BidAction.fromString)
                  .toList(),
              BidAction.fromString("3S")),
          null);
    });

    test("explain intersects a player's calls", () {
      final ex = explainSaycAuction(["1S", "pass", "2S", "pass", "3S", "pass"]
          .map(BidAction.fromString)
          .toList());
      expect(ex.players[0]!.totalPoints, const Range(low: 15, high: 17));
      expect(ex.players[0]!.suitLengths[Suit.spades], const Range(low: 5));
      expect(ex.players[2]!.totalPoints, const Range(low: 6, high: 10));
    });

    test("explain marks meaningless calls as null", () {
      final ex = explainSaycAuction(
          ["1NT", "pass", "5C", "pass"].map(BidAction.fromString).toList());
      expect(ex.calls[2].meaning, null);
      expect(ex.calls[1].meaning, isNotNull);
    });
  });

  group("self-play invariants", () {
    test("no hard failures over random deals", () {
      for (int index = 0; index < 150; index++) {
        final hands = dealHands(1, index);
        final result = runDeal(hands);
        final failures = result.findings
            .where((f) => hardFailureCategories.contains(f.category))
            .toList();
        expect(failures, isEmpty,
            reason: "deal $index (seed 1): $failures; "
                "auction: ${result.history.map((c) => '$c').join(' ')}");
      }
    });
  });

  group("describe and explain", () {
    test("describe 1NT opening", () {
      final meaning = describeSaycCall([], BidAction.noTrump(1));
      expect(meaning!.hcp, const Range(low: 15, high: 17));
      expect(meaning.balanced, true);
    });

    test("describe weak two", () {
      final meaning = describeSaycCall([], BidAction.fromString("2H"));
      expect(meaning!.hcp, const Range(low: 5, high: 10));
      expect(meaning.suitLengths[Suit.hearts], const Range(low: 6, high: 6));
    });

    test("describe pass as dealer", () {
      final meaning = describeSaycCall([], BidAction.pass());
      expect(meaning!.totalPoints, const Range(high: 12));
    });

    test("describe call with no meaning returns null", () {
      expect(describeSaycCall([], BidAction.fromString("5C")), null);
    });

    test("explain covers openings and accumulates seats", () {
      final ex = explainSaycAuction(
          ["pass", "1S"].map(BidAction.fromString).toList());
      expect(ex.calls[0].meaning!.totalPoints, const Range(high: 12));
      expect(ex.calls[1].meaning!.suitLengths[Suit.spades],
          const Range(low: 5));
      expect(ex.players[1]!.totalPoints, const Range(low: 12));
      expect(ex.players[1]!.hcp, const Range(high: 21));
    });
  });
}
