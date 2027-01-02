/// SAYC bidding engine, ported from the Python reference implementation
/// (rules-based Standard American with a hand-free interpretation layer).
///
/// Architecture: every auction context is an ordered list of [SaycRule]s,
/// each pairing a candidate [BidAction] with the [BidMeaning] it shows and
/// (when the public meaning isn't the whole selection condition) a predicate.
/// The same tables drive both directions:
///
///   - [selectSaycBid] returns the first rule the hand satisfies.
///   - [describeSaycCall] interprets a call with no hand at all.
///   - [explainSaycAuction] interprets every call and accumulates per-seat
///     constraints.
///
/// Port status (phase 1): opening bids only. [saycRulesForAuction] returns
/// null for auction positions not yet ported, so callers can fall back to
/// the legacy engine.
///
/// The auction history is a flat list of [BidAction]s starting with the
/// dealer's first call; seats are derived from list positions relative to
/// the caller (the next call belongs to the caller).
library;

import '../../cards/card.dart';
import '../bridge.dart';
import '../hand_estimate.dart';
import '../utils.dart';

// ---------------------------------------------------------------------------
// Hand analysis
// ---------------------------------------------------------------------------

/// Precomputed bidding-relevant properties of a 13-card hand.
class HandAnalysis {
  final List<SuitedCard> cards;
  final Map<Suit, int> counts;
  final int hcp;
  final int totalPoints;

  HandAnalysis._(this.cards, this.counts, this.hcp, this.totalPoints);

  factory HandAnalysis(List<SuitedCard> cards) {
    if (cards.length != 13) {
      throw ArgumentError("A hand must have 13 cards, got ${cards.length}");
    }
    if (cards.toSet().length != 13) {
      throw ArgumentError("Hand contains duplicate cards");
    }
    final counts = suitCounts(cards);
    final hcp = highCardPoints(cards);
    return HandAnalysis._(
        cards, counts, hcp, hcp + lengthPointsForSuitCounts(counts));
  }

  int count(Suit suit) => counts[suit]!;

  int suitHcp(Suit suit) =>
      cards.where((c) => c.suit == suit).map(pointsForCard).fold(0, (a, b) => a + b);

  int get aces => cards.where((c) => c.rank == Rank.ace).length;

  /// Whether the hand has a singleton or void in a suit other than [suit].
  bool hasShortnessOutside(Suit suit) =>
      Suit.values.any((s) => s != suit && count(s) <= 1);

  /// Whether the hand stops every suit not in [excluded].
  bool stopsAllBut(Set<Suit> excluded) =>
      Suit.values.where((s) => !excluded.contains(s)).every(hasStopper);

  /// Trump length and shape to raise to the level of the fit on few points:
  /// five trumps, or four with a singleton or void.
  bool hasRaiseShape(Suit trump) =>
      count(trump) >= 5 || (count(trump) == 4 && hasShortnessOutside(trump));

  /// How many of A/K/Q the hand holds in the given suit.
  int topHonorCount(Suit suit) => cards
      .where((c) =>
          c.suit == suit &&
          (c.rank == Rank.ace || c.rank == Rank.king || c.rank == Rank.queen))
      .length;

  /// True for shapes 4-3-3-3, 4-4-3-2, and 5-3-3-2.
  bool get isBalanced {
    final lengths = counts.values.toList()..sort();
    return lengths[0] >= 2 && lengths.where((n) => n == 2).length <= 1;
  }

  /// A, Kx, Qxx, or Jxxx in the given suit.
  bool hasStopper(Suit suit) {
    final ranks = cards.where((c) => c.suit == suit).map((c) => c.rank).toSet();
    final length = ranks.length;
    return ranks.contains(Rank.ace) ||
        (ranks.contains(Rank.king) && length >= 2) ||
        (ranks.contains(Rank.queen) && length >= 3) ||
        (ranks.contains(Rank.jack) && length >= 4);
  }

  /// Longest suit; ties broken toward the higher-ranking suit.
  Suit get longestSuit {
    Suit best = Suit.clubs;
    for (final suit in [Suit.diamonds, Suit.hearts, Suit.spades]) {
      if (count(suit) >= count(best)) best = suit;
    }
    return best;
  }
}

/// Parse a hand from either format:
///  - 13 cards: "AS QS 3S 2S KH 6H AD 4D 3D 2D 4C 3C 2C"
///  - four suit groups (spades hearts diamonds clubs, '-' for a void):
///    "A2 AKJT Q32 9876"
List<SuitedCard> parseHand(String s) {
  final tokens = s.trim().split(RegExp(r"[,\s]+"));
  final groupPattern = RegExp(r"^[AKQJT98765432]+$");
  if (tokens.length == 4 &&
      tokens.every((t) => t == "-" || groupPattern.hasMatch(t.toUpperCase()))) {
    final suits = [Suit.spades, Suit.hearts, Suit.diamonds, Suit.clubs];
    final cards = <SuitedCard>[];
    for (int i = 0; i < 4; i++) {
      if (tokens[i] == "-") continue;
      for (final ch in tokens[i].toUpperCase().split("")) {
        cards.add(SuitedCard(Rank.fromChar(ch), suits[i]));
      }
    }
    return cards;
  }
  return tokens.map(SuitedCard.cardFromString).toList();
}

/// Format a hand as four suit groups: "A2 AKJT Q32 9876" ('-' for voids).
String handGroupString(List<SuitedCard> hand) {
  return [Suit.spades, Suit.hearts, Suit.diamonds, Suit.clubs].map((suit) {
    final ranks = sortedRanksInSuit(hand, suit);
    return ranks.isEmpty ? "-" : ranks.map((r) => r.asciiChar).join();
  }).join(" ");
}

// ---------------------------------------------------------------------------
// Bid meanings and rules
// ---------------------------------------------------------------------------

Map<Suit, Range> _allSuitRanges(Map<Suit, Range>? partial) {
  return {
    for (final suit in Suit.values) suit: partial?[suit] ?? const Range(),
  };
}

String _formatRange(Range r) {
  if (r.low != null && r.low == r.high) return "${r.low}";
  if (r.high == null) return "${r.low}+";
  if (r.low == null) return "<=${r.high}";
  return "${r.low}-${r.high}";
}

const _suitNames = {
  Suit.spades: "spades",
  Suit.hearts: "hearts",
  Suit.diamonds: "diamonds",
  Suit.clubs: "clubs",
};

/// What a call shows about the bidder's hand. Fields left null (or
/// full-range) are unspecified by the call. `hcp` and `totalPoints` are both
/// available because notrump ranges are defined in HCP while suit openings
/// use total points (HCP + length points).
class BidMeaning {
  final String description;
  final Range? hcp;
  final Range? totalPoints;
  final bool? balanced;
  final bool artificial;
  final Map<Suit, Range> suitLengths; // always contains all four suits

  BidMeaning({
    required this.description,
    this.hcp,
    this.totalPoints,
    this.balanced,
    this.artificial = false,
    Map<Suit, Range>? suitLengths,
  }) : suitLengths = _allSuitRanges(suitLengths);

  /// True if the hand is consistent with every constraint in this meaning.
  bool satisfiedBy(HandAnalysis hand) {
    if (hcp != null && !hcp!.contains(hand.hcp)) return false;
    if (totalPoints != null && !totalPoints!.contains(hand.totalPoints)) {
      return false;
    }
    if (balanced != null && hand.isBalanced != balanced) return false;
    for (final suit in Suit.values) {
      if (!suitLengths[suit]!.contains(hand.count(suit))) return false;
    }
    return true;
  }

  String summary() {
    final parts = <String>[];
    if (hcp != null) parts.add("${_formatRange(hcp!)} HCP");
    if (totalPoints != null) {
      parts.add("${_formatRange(totalPoints!)} total points");
    }
    if (balanced == true) parts.add("balanced");
    if (balanced == false) parts.add("unbalanced");
    for (final suit in [Suit.spades, Suit.hearts, Suit.diamonds, Suit.clubs]) {
      final r = suitLengths[suit]!;
      if (r.low != null || r.high != null) {
        parts.add("${_formatRange(r)} ${_suitNames[suit]}");
      }
    }
    if (artificial) parts.add("artificial");
    return parts.isEmpty ? "no additional information" : parts.join(", ");
  }

  /// Union of two meanings for the same call (hull of each constraint).
  BidMeaning mergedWith(BidMeaning other) {
    Range? hull(Range? a, Range? b) {
      if (a == null || b == null) return null;
      final low = (a.low == null || b.low == null)
          ? null
          : (a.low! < b.low! ? a.low : b.low);
      final high = (a.high == null || b.high == null)
          ? null
          : (a.high! > b.high! ? a.high : b.high);
      return (low == null && high == null) ? null : Range(low: low, high: high);
    }

    return BidMeaning(
      description: description == other.description
          ? description
          : "$description / ${other.description}",
      hcp: hull(hcp, other.hcp),
      totalPoints: hull(totalPoints, other.totalPoints),
      balanced: balanced == other.balanced ? balanced : null,
      artificial: artificial && other.artificial,
      suitLengths: {
        for (final suit in Suit.values)
          suit: hull(suitLengths[suit], other.suitLengths[suit]) ?? const Range(),
      },
    );
  }

  /// Intersection: everything a player has shown across several calls.
  BidMeaning intersectedWith(BidMeaning other) {
    Range? both(Range? a, Range? b) {
      if (a == null) return b;
      if (b == null) return a;
      return a.combine(b);
    }

    return BidMeaning(
      description: "$description; ${other.description}",
      hcp: both(hcp, other.hcp),
      totalPoints: both(totalPoints, other.totalPoints),
      balanced: other.balanced ?? balanced,
      artificial: false,
      suitLengths: {
        for (final suit in Suit.values)
          suit: suitLengths[suit]!.combine(other.suitLengths[suit]),
      },
    );
  }
}

/// One candidate call in a specific auction context.
///
/// By default the meaning also serves as the selection condition; [require]
/// adds an extra predicate (stoppers, relative suit lengths, ...), and
/// [ignoreInfo] makes [require] the sole selection condition — used when the
/// advertised range is narrower than the hands that actually make the call.
class SaycRule {
  final BidAction action;
  final BidMeaning meaning;
  final bool Function(HandAnalysis)? require;
  final bool ignoreInfo;

  SaycRule(this.action, this.meaning, {this.require, this.ignoreInfo = false});

  bool matches(HandAnalysis hand) {
    if (!ignoreInfo && !meaning.satisfiedBy(hand)) return false;
    return require == null || require!(hand);
  }
}

// ---------------------------------------------------------------------------
// Shared helpers
// ---------------------------------------------------------------------------

int _strainOrder(Suit? strain) => switch (strain) {
      Suit.clubs => 0,
      Suit.diamonds => 1,
      Suit.hearts => 2,
      Suit.spades => 3,
      null => 4, // notrump
    };

/// The lowest legal level at which `strain` can be bid over the bid `over`.
int cheapestLevel(Suit? strain, ContractBid over) {
  return _strainOrder(strain) > _strainOrder(over.trump)
      ? over.count
      : over.count + 1;
}

// ---------------------------------------------------------------------------
// Opening bids
// ---------------------------------------------------------------------------

// One-level suit openings are 13+ total points; the ceiling is the 2C
// opening's 22 HCP, so total points with length can exceed 21.
const Range _openingSuitPoints = Range(low: 12);
const Range _openingSuitHcp = Range(high: 21);

/// Whether the hand opens one of a suit: 13+ total points, or the Rule of
/// 20 (HCP plus the lengths of the two longest suits) with 11+ HCP, which
/// adds 12-HCP balanced hands and 11-HCP 5-4s. Over 20000 self-play deals
/// the Rule of 20 gained 0.026 IMPs/deal against par (0.011 on the
/// held-out set), in every seat; a 10-HCP floor or fewer seats did worse.
bool _opensOneOfASuit(HandAnalysis h) {
  if (h.totalPoints >= 13) return true;
  if (h.hcp < 11) return false;
  final lengths = [for (final s in Suit.values) h.count(s)]
    ..sort((a, b) => b.compareTo(a));
  return h.hcp + lengths[0] + lengths[1] >= 20;
}

List<SaycRule> openingRules() {
  final rules = <SaycRule>[
    SaycRule(
      BidAction.contract(2, Suit.clubs),
      BidMeaning(
        description: "Strong, artificial, and forcing",
        hcp: const Range(low: 22),
      ),
    ),
    SaycRule(
      BidAction.noTrump(1),
      BidMeaning(
        description: "Balanced, may contain a 5-card major",
        hcp: const Range(low: 15, high: 17),
        balanced: true,
        suitLengths: {
          for (final suit in Suit.values) suit: const Range(low: 2, high: 5),
        },
      ),
    ),
    SaycRule(
      BidAction.noTrump(2),
      BidMeaning(
        description: "Balanced, may contain a 5-card major",
        hcp: const Range(low: 20, high: 21),
        balanced: true,
        suitLengths: {
          for (final suit in Suit.values) suit: const Range(low: 2, high: 5),
        },
      ),
    ),
  ];
  // Preempts (5-10 HCP) take priority over shape-based light openings.
  // (Scored against par, 6+ looked better; scored for the preempting side,
  // which is what the decision should optimize, 5 beats 6 and 4 beats 5.)
  const preemptOrder = [Suit.spades, Suit.hearts, Suit.diamonds, Suit.clubs];
  for (final suit in preemptOrder) {
    rules.add(SaycRule(
      BidAction.contract(4, suit),
      BidMeaning(
        description: "Preempt: 8+ ${_suitNames[suit]}, weak hand",
        hcp: const Range(low: 5, high: 10),
        suitLengths: {suit: const Range(low: 8)},
      ),
    ));
  }
  for (final suit in preemptOrder) {
    rules.add(SaycRule(
      BidAction.contract(3, suit),
      BidMeaning(
        description: "Preempt: 7-card ${_suitNames[suit]} suit, weak hand",
        hcp: const Range(low: 5, high: 10),
        suitLengths: {suit: const Range(low: 7, high: 7)},
      ),
    ));
  }
  for (final suit in [Suit.spades, Suit.hearts, Suit.diamonds]) {
    // No weak 2C: that is the strong opening.
    rules.add(SaycRule(
      BidAction.contract(2, suit),
      BidMeaning(
        description: "Weak two: 6-card ${_suitNames[suit]} suit, 5-10 HCP",
        hcp: const Range(low: 5, high: 10),
        suitLengths: {suit: const Range(low: 6, high: 6)},
      ),
    ));
  }
  rules.addAll([
    SaycRule(
      BidAction.contract(1, Suit.spades),
      BidMeaning(
        description: "Opening hand with 5+ spades",
        totalPoints: _openingSuitPoints,
        hcp: _openingSuitHcp,
        suitLengths: {Suit.spades: const Range(low: 5)},
      ),
      ignoreInfo: true,
      require: (h) =>
          _opensOneOfASuit(h) &&
          h.count(Suit.spades) >= 5 &&
          h.count(Suit.spades) >= h.count(Suit.hearts),
    ),
    SaycRule(
      BidAction.contract(1, Suit.hearts),
      BidMeaning(
        description: "Opening hand with 5+ hearts",
        totalPoints: _openingSuitPoints,
        hcp: _openingSuitHcp,
        suitLengths: {Suit.hearts: const Range(low: 5)},
      ),
      ignoreInfo: true,
      require: (h) => _opensOneOfASuit(h) && h.count(Suit.hearts) >= 5,
    ),
    SaycRule(
      BidAction.contract(1, Suit.diamonds),
      BidMeaning(
        description: "Opening hand, 3+ diamonds "
            "(typically 4+; 3 only with exactly 4=4=3=2 shape), no 5-card major",
        totalPoints: _openingSuitPoints,
        hcp: _openingSuitHcp,
        suitLengths: {
          Suit.spades: const Range(high: 4),
          Suit.hearts: const Range(high: 4),
          Suit.diamonds: const Range(low: 3),
        },
      ),
      ignoreInfo: true,
      require: (h) =>
          _opensOneOfASuit(h) &&
          (h.count(Suit.diamonds) > h.count(Suit.clubs) ||
              (h.count(Suit.diamonds) == h.count(Suit.clubs) &&
                  h.count(Suit.diamonds) >= 4)),
    ),
    SaycRule(
      BidAction.contract(1, Suit.clubs),
      BidMeaning(
        description: "Opening hand, 3+ clubs, no 5-card major",
        totalPoints: _openingSuitPoints,
        hcp: _openingSuitHcp,
        suitLengths: {
          Suit.spades: const Range(high: 4),
          Suit.hearts: const Range(high: 4),
          Suit.clubs: const Range(low: 3),
        },
      ),
      ignoreInfo: true,
      require: (h) => _opensOneOfASuit(h),
    ),
    SaycRule(
      BidAction.pass(),
      BidMeaning(
        description: "No suitable opening bid: short of the Rule of 20 "
            "and no hand fitting a preemptive opening",
        totalPoints: const Range(high: 12),
      ),
      ignoreInfo: true,
    ),
  ]);
  return rules;
}

// ---------------------------------------------------------------------------
// Suit-choice helpers
// ---------------------------------------------------------------------------

bool _isMajor(Suit s) => s == Suit.hearts || s == Suit.spades;

/// The level of game in [strain]: 3NT, four of a major, five of a minor.
int _gameLevel(Suit? strain) =>
    strain == null ? 3 : (_isMajor(strain) ? 4 : 5);

/// A rule list that can only pass.
List<SaycRule> _passOnly(String description) =>
    [SaycRule(BidAction.pass(), BidMeaning(description: description))];

/// Index of the last contract bid before [end] (default: all of [calls]),
/// or null if there is none.
int? _lastBidIndex(List<BidAction> calls, [int? end]) {
  for (int i = (end ?? calls.length) - 1; i >= 0; i--) {
    if (calls[i].isBid) return i;
  }
  return null;
}

extension _CallKind on BidAction {
  bool get isPass => bidType == BidType.pass;
  bool get isDouble => bidType == BidType.double;
  bool get isRedouble => bidType == BidType.redouble;
  bool get isBid => bidType == BidType.contract;

  /// A bid in a suit (not notrump).
  bool get isSuitBid => isBid && contractBid!.trump != null;
  bool get isOneLevelSuitBid => isSuitBid && contractBid!.count == 1;

  /// The contract bid of an [isBid] call.
  ContractBid get bid => contractBid!;

  /// The contract bid, or null for pass, double, and redouble.
  ContractBid? get bidOrNull => isBid ? contractBid : null;
}


/// Choose a suit to bid: longest first, ties prefer a major, equal-length
/// minors take the higher-ranking with 5+ cards and the cheaper with 4.
Suit? bestSuit(HandAnalysis hand, Iterable<Suit> candidates) {
  List<int> key(Suit s) {
    final length = hand.count(s);
    return [
      length,
      _isMajor(s) ? 1 : 0,
      length >= 5 ? _strainOrder(s) : -_strainOrder(s),
    ];
  }

  Suit? best;
  List<int>? bestKey;
  for (final s in candidates) {
    final k = key(s);
    if (bestKey == null ||
        k[0] > bestKey[0] ||
        (k[0] == bestKey[0] &&
            (k[1] > bestKey[1] ||
                (k[1] == bestKey[1] && k[2] > bestKey[2])))) {
      best = s;
      bestKey = k;
    }
  }
  return best;
}

/// Responder's suit choice with 10+ points over partner's major opening.
Suit? _newSuitChoiceOverMajor(HandAnalysis hand, ContractBid opening) {
  if (hand.totalPoints < 10) return null;
  final candidates = <Suit>[];
  if (opening.trump == Suit.hearts && hand.count(Suit.spades) >= 4) {
    candidates.add(Suit.spades);
  }
  if (opening.trump == Suit.spades && hand.count(Suit.hearts) >= 5) {
    candidates.add(Suit.hearts);
  }
  for (final minor in [Suit.diamonds, Suit.clubs]) {
    if (hand.count(minor) >= 4) candidates.add(minor);
  }
  return candidates.isEmpty ? null : bestSuit(hand, candidates);
}

Suit? _majorChoiceOverMinor(HandAnalysis hand) {
  final spades = hand.count(Suit.spades);
  final hearts = hand.count(Suit.hearts);
  if (spades < 4 && hearts < 4) return null;
  if (spades > hearts) return Suit.spades;
  if (hearts > spades) return Suit.hearts;
  return spades >= 5 ? Suit.spades : Suit.hearts;
}

// ---------------------------------------------------------------------------
// Responses to partner's opening bid
// ---------------------------------------------------------------------------

List<SaycRule>? responseRules(BidAction opening) {
  if (!opening.isBid) return null;
  final bid = opening.bid;
  if (bid.trump == null) {
    if (bid.count == 1) return oneNtResponseRules();
    if (bid.count == 2) return twoNtResponseRules();
    return null;
  }
  if (bid.count == 2 && bid.trump == Suit.clubs) return twoClubResponseRules();
  if (bid.count == 1) {
    return _isMajor(bid.trump!)
        ? _majorResponseRules(bid)
        : _minorResponseRules(bid);
  }
  if (bid.count == 2) return weakTwoResponseRules(bid);
  if (bid.count == 3 || bid.count == 4) return preemptResponseRules(bid);
  return null;
}

List<SaycRule> _majorResponseRules(ContractBid opening) {
  final suit = opening.trump!;
  final name = _suitNames[suit]!;
  final rules = <SaycRule>[
    SaycRule(
      BidAction.pass(),
      BidMeaning(
          description: "Too weak to respond",
          totalPoints: const Range(high: 5)),
    ),
    // Splinters before Jacoby 2NT so they'll be preferred. A splinter is a
    // double jump in a new suit (one more than a jump shift); capped at 15
    // so stronger hands go through Jacoby 2NT, which keeps the auction
    // lower for slam exploration.
    for (Suit shortSuit in Suit.values) if (shortSuit != suit) SaycRule(
      BidAction.contract(cheapestLevel(shortSuit, opening) + 2, shortSuit),
      BidMeaning(
        description: "Splinter: game-forcing raise with 4+ $name, singleton or void in ${_suitNames[shortSuit]}",
        totalPoints: const Range(low: 12, high: 15),
        artificial: true,
        suitLengths: {suit: const Range(low: 4), shortSuit: const Range(high: 1)},
      ),
    ),
    SaycRule(
      BidAction.noTrump(2),
      BidMeaning(
        description: "Jacoby 2NT: game-forcing raise with 4+ $name",
        totalPoints: const Range(low: 13),
        artificial: true,
        suitLengths: {suit: const Range(low: 4)},
      ),
    ),
    // With a ten-card fit the partnership belongs in game on trumps alone,
    // so this covers everything below Jacoby/splinter strength, including
    // hands that would otherwise make a limit raise.
    SaycRule(
      BidAction.contract(4, suit),
      BidMeaning(
        description: "Preemptive raise to game: 5+ $name, 6-12 points",
        totalPoints: const Range(low: 6, high: 12),
        suitLengths: {suit: const Range(low: 5)},
      ),
    ),
    SaycRule(
      BidAction.contract(2, suit),
      BidMeaning(
        description: "Single raise: 3+ $name, 6-10 points",
        totalPoints: const Range(low: 6, high: 10),
        suitLengths: {suit: const Range(low: 3)},
      ),
    ),
    SaycRule(
      BidAction.contract(3, suit),
      BidMeaning(
        description: "Limit raise: 3+ $name, 11-12 points, invitational",
        totalPoints: const Range(low: 11, high: 12),
        suitLengths: {suit: const Range(low: 3)},
      ),
    ),
  ];
  // New suits with 10+ points: longest suit first.
  final targets = <(Suit, int, int, int)>[
    if (suit == Suit.hearts) (Suit.spades, 1, 4, 6),
    if (suit == Suit.spades) (Suit.hearts, 2, 5, 10),
    (Suit.diamonds, 2, 4, 10),
    (Suit.clubs, 2, 4, 10),
  ];
  for (final (target, level, minLen, minPts) in targets) {
    final label = level == 1
        ? "New suit (forcing): 4+ ${_suitNames[target]}, 6+ points"
        : "Two-over-one: $minLen+ ${_suitNames[target]}, 10+ points, forcing";
    rules.add(SaycRule(
      BidAction.contract(level, target),
      BidMeaning(
        description: label,
        totalPoints: Range(low: minPts),
        suitLengths: {target: Range(low: minLen)},
      ),
      ignoreInfo: true,
      require: (h) => _newSuitChoiceOverMajor(h, opening) == target,
    ));
  }
  if (suit == Suit.hearts) {
    // Weak hands still show a spade suit at the one level.
    rules.add(SaycRule(
      BidAction.contract(1, Suit.spades),
      BidMeaning(
        description: "New suit (forcing): 4+ spades, 6+ points",
        totalPoints: const Range(low: 6),
        suitLengths: {Suit.spades: const Range(low: 4)},
      ),
      ignoreInfo: true,
      require: (h) => h.totalPoints <= 9 && h.count(Suit.spades) >= 4,
    ));
  }
  rules.add(SaycRule(
    BidAction.noTrump(1),
    BidMeaning(
      description:
          "6-9 points, fewer than three $name, no suit to bid at the one level",
      totalPoints: const Range(low: 6, high: 9),
      suitLengths: {
        suit: const Range(high: 2),
        if (suit == Suit.hearts) Suit.spades: const Range(high: 3),
      },
    ),
  ));
  // Game-forcing values with nothing above matching (no fit for the major,
  // no 5-card heart suit, no 4-card minor): the classic SAYC answer is two
  // clubs on a 3-card suit, keeping 4M available as a preemptive raise.
  rules.add(SaycRule(
    BidAction.contract(2, Suit.clubs),
    BidMeaning(
      description: "Two-over-one: 4+ clubs (occasionally 3 with no other "
          "forcing response), 10+ points, forcing",
      totalPoints: const Range(low: 10),
      suitLengths: {Suit.clubs: const Range(low: 3)},
    ),
    ignoreInfo: true,
    require: (h) => h.totalPoints >= 13 && h.count(Suit.clubs) >= 3,
  ));
  return rules;
}

List<SaycRule> _minorResponseRules(ContractBid opening) {
  final suit = opening.trump!;
  final name = _suitNames[suit]!;
  const noMajor = {
    Suit.spades: Range(high: 3),
    Suit.hearts: Range(high: 3),
  };
  final rules = <SaycRule>[
    SaycRule(
      BidAction.pass(),
      BidMeaning(
          description: "Too weak to respond",
          totalPoints: const Range(high: 5)),
    ),
  ];
  for (final major in [Suit.hearts, Suit.spades]) {
    rules.add(SaycRule(
      BidAction.contract(1, major),
      BidMeaning(
        description: "New suit (forcing): 4+ ${_suitNames[major]}, 6+ points",
        totalPoints: const Range(low: 6),
        suitLengths: {major: const Range(low: 4)},
      ),
      ignoreInfo: true,
      require: (h) => h.totalPoints >= 6 && _majorChoiceOverMinor(h) == major,
    ));
  }
  if (suit == Suit.clubs) {
    rules.add(SaycRule(
      BidAction.contract(1, Suit.diamonds),
      BidMeaning(
        description: "New suit (forcing): 4+ diamonds, 6+ points, no 4-card major",
        totalPoints: const Range(low: 6),
        suitLengths: {Suit.diamonds: const Range(low: 4), ...noMajor},
      ),
      require: (h) => h.count(Suit.diamonds) >= h.count(Suit.clubs),
    ));
  }
  rules.addAll([
    SaycRule(
      BidAction.contract(2, suit),
      BidMeaning(
        description: "Single raise: 4+ $name, 6-10 points, no 4-card major",
        totalPoints: const Range(low: 6, high: 10),
        suitLengths: {suit: const Range(low: 4), ...noMajor},
      ),
    ),
    SaycRule(
      BidAction.contract(3, suit),
      BidMeaning(
        description: "Limit raise: 4+ $name, 11-13 points, no 4-card major",
        totalPoints: const Range(low: 11, high: 13),
        suitLengths: {suit: const Range(low: 4), ...noMajor},
      ),
      require: (h) => h.hcp <= 12,
    ),
    SaycRule(
      BidAction.noTrump(2),
      BidMeaning(
        description: "13-15 HCP, balanced, no 4-card major",
        hcp: const Range(low: 13, high: 15),
        balanced: true,
        suitLengths: noMajor,
      ),
    ),
    SaycRule(
      BidAction.noTrump(3),
      BidMeaning(
        description: "16-18 HCP, balanced, no 4-card major",
        hcp: const Range(low: 16, high: 18),
        balanced: true,
        suitLengths: noMajor,
      ),
    ),
    SaycRule(
      BidAction.noTrump(4),
      BidMeaning(
        description: "Quantitative: 19-20 HCP, balanced, invites 6NT",
        hcp: const Range(low: 19, high: 20),
        balanced: true,
        suitLengths: noMajor,
      ),
    ),
    SaycRule(
      BidAction.noTrump(6),
      BidMeaning(
        description: "Slam: 21+ HCP balanced, 33+ combined",
        hcp: const Range(low: 21),
        balanced: true,
        suitLengths: noMajor,
      ),
    ),
  ]);
  final other = suit == Suit.clubs ? Suit.diamonds : Suit.clubs;
  rules.addAll([
    SaycRule(
      BidAction.contract(2, other),
      BidMeaning(
        description: "Two-over-one: 4+ ${_suitNames[other]}, 10+ points, forcing",
        totalPoints: const Range(low: 10),
        suitLengths: {other: const Range(low: 4), ...noMajor},
      ),
    ),
    SaycRule(
      BidAction.noTrump(1),
      BidMeaning(
        description: "6-9 points, no 4-card major, no fit",
        totalPoints: const Range(low: 6, high: 9),
        suitLengths: noMajor,
      ),
    ),
  ]);
  return rules;
}

/// [hcpShift] raises the strength thresholds; used opposite a balancing
/// 1NT, whose 11-16 range averages about a king below an opening 15-17
/// (transfers are unaffected: they promise shape, not strength).
List<SaycRule> oneNtResponseRules({int hcpShift = 0}) {
  const noMajor = {
    Suit.spades: Range(high: 3),
    Suit.hearts: Range(high: 3),
  };
  return [
    SaycRule(
      BidAction.contract(2, Suit.hearts),
      BidMeaning(
        description: "Jacoby transfer: 5+ spades, any strength",
        artificial: true,
        suitLengths: {Suit.spades: const Range(low: 5)},
      ),
      require: (h) => h.count(Suit.spades) >= h.count(Suit.hearts),
    ),
    SaycRule(
      BidAction.contract(2, Suit.diamonds),
      BidMeaning(
        description: "Jacoby transfer: 5+ hearts, any strength",
        artificial: true,
        suitLengths: {Suit.hearts: const Range(low: 5)},
      ),
      require: (h) => h.count(Suit.hearts) > h.count(Suit.spades),
    ),
    SaycRule(
      BidAction.contract(2, Suit.clubs),
      BidMeaning(
        description: "Stayman: at least one 4-card major, invitational or better",
        hcp: Range(low: 8 + hcpShift),
        artificial: true,
      ),
      ignoreInfo: true,
      require: (h) =>
          h.hcp >= 8 + hcpShift &&
          (h.count(Suit.spades) == 4 || h.count(Suit.hearts) == 4),
    ),
    SaycRule(
      BidAction.pass(),
      BidMeaning(
          description: "Too weak to invite game",
          hcp: Range(high: 7 + hcpShift)),
    ),
    SaycRule(
      BidAction.noTrump(2),
      BidMeaning(
        description: "Invites 3NT; no 4-card major",
        hcp: Range(low: 8 + hcpShift, high: 9 + hcpShift),
        suitLengths: noMajor,
      ),
    ),
    SaycRule(
      BidAction.noTrump(3),
      BidMeaning(
        description: "To play; no 4-card major",
        hcp: Range(low: 10 + hcpShift, high: 15 + hcpShift),
        suitLengths: noMajor,
      ),
    ),
    SaycRule(
      BidAction.noTrump(4),
      BidMeaning(
        description: "Quantitative: invites 6NT",
        hcp: Range(low: 16 + hcpShift, high: 17 + hcpShift),
        suitLengths: noMajor,
      ),
    ),
    SaycRule(
      BidAction.contract(4, Suit.clubs),
      BidMeaning(
        description: "Gerber: asking for aces, slam-going",
        hcp: Range(low: 18 + hcpShift),
        artificial: true,
        suitLengths: noMajor,
      ),
    ),
  ];
}

List<SaycRule> twoNtResponseRules() {
  const noMajor = {
    Suit.spades: Range(high: 3),
    Suit.hearts: Range(high: 3),
  };
  return [
    SaycRule(
      BidAction.contract(3, Suit.hearts),
      BidMeaning(
        description: "Jacoby transfer: 5+ spades, any strength",
        artificial: true,
        suitLengths: {Suit.spades: const Range(low: 5)},
      ),
      require: (h) => h.count(Suit.spades) >= h.count(Suit.hearts),
    ),
    SaycRule(
      BidAction.contract(3, Suit.diamonds),
      BidMeaning(
        description: "Jacoby transfer: 5+ hearts, any strength",
        artificial: true,
        suitLengths: {Suit.hearts: const Range(low: 5)},
      ),
      require: (h) => h.count(Suit.hearts) > h.count(Suit.spades),
    ),
    SaycRule(
      BidAction.contract(3, Suit.clubs),
      BidMeaning(
        description: "Stayman: at least one 4-card major, game values",
        hcp: const Range(low: 5),
        artificial: true,
      ),
      ignoreInfo: true,
      require: (h) =>
          h.hcp >= 5 &&
          (h.count(Suit.spades) == 4 || h.count(Suit.hearts) == 4),
    ),
    SaycRule(
      BidAction.contract(4, Suit.clubs),
      BidMeaning(
        description: "Gerber: asking for aces, slam-going",
        hcp: const Range(low: 13),
        artificial: true,
        suitLengths: noMajor,
      ),
    ),
    SaycRule(
      BidAction.noTrump(4),
      BidMeaning(
        description: "Quantitative: invites 6NT",
        hcp: const Range(low: 11, high: 12),
        suitLengths: noMajor,
      ),
    ),
    SaycRule(
      BidAction.noTrump(3),
      BidMeaning(
          description: "To play; no 4-card major",
          hcp: const Range(low: 5, high: 10),
          suitLengths: noMajor),
    ),
    SaycRule(
      BidAction.pass(),
      BidMeaning(
          description: "Too weak to try for game", hcp: const Range(high: 4)),
    ),
  ];
}

/// A positive suit response to 2C needs a good 5+ card suit (two of the top
/// three honors) and 8+ HCP; with several, prefer the best per [bestSuit].
Suit? _positiveSuitChoice(HandAnalysis hand) {
  if (hand.hcp < 8) return null;
  final candidates = Suit.values
      .where((s) => hand.count(s) >= 5 && hand.topHonorCount(s) >= 2);
  return bestSuit(hand, candidates);
}

List<SaycRule> twoClubResponseRules() {
  return [
    for (final suit in Suit.values)
      SaycRule(
        // 2D is the conventional waiting bid, so diamonds go to the 3 level.
        BidAction.contract(suit == Suit.hearts || suit == Suit.spades ? 2 : 3,
            suit),
        BidMeaning(
          description: "Positive response: good 5+ card "
              "${_suitNames[suit]} suit, 8+ HCP",
          hcp: const Range(low: 8),
          suitLengths: {suit: const Range(low: 5)},
        ),
        ignoreInfo: true,
        require: (h) => _positiveSuitChoice(h) == suit,
      ),
    SaycRule(
      BidAction.noTrump(2),
      BidMeaning(
        description: "Positive response: 8+ HCP balanced, no good 5-card suit",
        hcp: const Range(low: 8),
        balanced: true,
      ),
    ),
    SaycRule(
      BidAction.contract(2, Suit.diamonds),
      BidMeaning(
        description: "Waiting: no positive response available; "
            "says nothing about diamonds",
        artificial: true,
      ),
    ),
  ];
}

/// Responder to partner's weak two after an overcall, mirroring the
/// uncontested raises: game with 15+ and three-card support (16+ with a
/// doubleton) or with four-card support at any strength (the Law), a
/// competitive raise with three, 3NT with 16+ and their suit stopped, and
/// a penalty double with their suit stacked.
List<SaycRule> weakTwoInterferenceRules(
    ContractBid opening, ContractBid overcall) {
  final suit = opening.trump!;
  final name = _suitNames[suit]!;
  final theirSuit = overcall.trump!;
  final major = _isMajor(suit);
  final gameLevel = _gameLevel(suit);
  final raiseLevel = cheapestLevel(suit, overcall);
  return [
    SaycRule(
      BidAction.double(),
      BidMeaning(
        description:
            "Penalty double: ${_suitNames[theirSuit]} tricks, 10+ HCP",
        hcp: const Range(low: 10),
        suitLengths: {theirSuit: const Range(low: 4)},
      ),
      ignoreInfo: true,
      require: (h) => h.hcp >= 10 && strongTrumpHolding(h, theirSuit),
    ),
    if (raiseLevel <= gameLevel)
      SaycRule(
        BidAction.contract(gameLevel, suit),
        BidMeaning(
          description: "Raise to game: 15+ with 3+ $name, 16+ with two, "
              "or 4+ $name to compete",
          suitLengths: {suit: const Range(low: 2)},
        ),
        ignoreInfo: true,
        require: (h) =>
            (h.totalPoints >= 15 && h.count(suit) >= 3) ||
            (h.totalPoints >= 16 && h.count(suit) == 2) ||
            (major && h.count(suit) >= 4),
      ),
    if (cheapestLevel(null, overcall) <= 3)
      SaycRule(
        BidAction.noTrump(3),
        BidMeaning(
            description:
                "Game in notrump: 16+, ${_suitNames[theirSuit]} stopped",
            hcp: const Range(low: 16)),
        ignoreInfo: true,
        require: (h) => h.hcp >= 16 && h.hasStopper(theirSuit),
      ),
    if (raiseLevel < gameLevel)
      SaycRule(
        BidAction.contract(raiseLevel, suit),
        BidMeaning(
          description: "Competitive raise: 3+ $name",
          totalPoints: const Range(high: 14),
          suitLengths: {suit: const Range(low: 3)},
        ),
        ignoreInfo: true,
        require: (h) => h.count(suit) >= 3,
      ),
    SaycRule(
      BidAction.pass(),
      BidMeaning(description: "Nothing to add over their overcall"),
    ),
  ];
}

List<SaycRule> weakTwoResponseRules(ContractBid opening) {
  final suit = opening.trump!;
  final name = _suitNames[suit]!;
  final rules = <SaycRule>[];
  if (_isMajor(suit)) {
    // The eight-card fit usually beats 3NT: partner's suit is nearly
    // worthless in notrump without entries, so a doubleton raises too,
    // needing a bit extra since dummy brings less shape.
    rules.add(SaycRule(
      BidAction.contract(4, suit),
      BidMeaning(
        description: "Raise to game: 15+ with 3+ $name, or 16+ with a "
            "doubleton",
        totalPoints: const Range(low: 15),
        suitLengths: {suit: const Range(low: 2)},
      ),
      ignoreInfo: true,
      require: (h) =>
          (h.count(suit) >= 3 && h.totalPoints >= 15) ||
          (h.count(suit) >= 2 && h.totalPoints >= 16),
    ));
  } else {
    rules.add(SaycRule(
      BidAction.noTrump(3),
      BidMeaning(
        description: "To play over partner's weak two",
        totalPoints: const Range(low: 15),
      ),
      require: (h) => h.count(suit) >= 3,
    ));
  }
  rules.add(SaycRule(
    BidAction.noTrump(3),
    BidMeaning(
      description: "To play: strong hand, no trump fit required",
      hcp: const Range(low: 16),
    ),
  ));
  // RONF: a new suit below game is natural (a good 5+ card suit) and
  // forcing for one round; opener raises with support, else rebids the
  // preempt suit.
  for (final s in Suit.values) {
    if (s == suit) continue;
    final level = cheapestLevel(s, opening);
    if (level > 3) continue;
    rules.add(SaycRule(
      BidAction.contract(level, s),
      BidMeaning(
        description:
            "New suit (forcing): good 5+ ${_suitNames[s]}, 15+ points",
        totalPoints: const Range(low: 15),
        suitLengths: {s: const Range(low: 5)},
      ),
      require: (h) =>
          h.topHonorCount(s) >= 2 &&
          bestSuit(
                  h,
                  Suit.values.where((x) =>
                      x != suit &&
                      h.count(x) >= 5 &&
                      h.topHonorCount(x) >= 2)) ==
              s,
    ));
  }
  rules.addAll([
    SaycRule(
      BidAction.contract(3, suit),
      BidMeaning(
        description: "Preemptive raise: 3+ $name, extends the barrage",
        totalPoints: const Range(high: 14),
        suitLengths: {suit: const Range(low: 3)},
      ),
    ),
    SaycRule(
      BidAction.pass(),
      BidMeaning(
          description: "No fit and no reason to act over partner's weak two"),
    ),
  ]);
  return rules;
}

List<SaycRule> preemptResponseRules(ContractBid opening) {
  final suit = opening.trump!;
  final rules = <SaycRule>[];
  if (opening.count == 3 && _isMajor(suit)) {
    rules.add(SaycRule(
      BidAction.contract(4, suit),
      BidMeaning(
        description: "Raise to game: 2+ ${_suitNames[suit]}, 15+ points",
        totalPoints: const Range(low: 15),
        suitLengths: {suit: const Range(low: 2)},
      ),
    ));
  }
  if (opening.count == 3 && !_isMajor(suit)) {
    // Over a minor preempt, 3NT needs the side suits stopped (partner's
    // seven-card suit supplies the tricks; a fit lowers the bar to 15).
    // Game values with a fit but an unstopped suit raise to five instead:
    // that is the classic hand that can't risk notrump.
    rules.add(SaycRule(
      BidAction.noTrump(3),
      BidMeaning(
        description:
            "To play: game values, a fit, and the side suits stopped",
        hcp: const Range(low: 15),
        suitLengths: {suit: const Range(low: 3)},
      ),
      require: (h) => h.stopsAllBut({suit}),
    ));
    rules.add(SaycRule(
      BidAction.noTrump(3),
      BidMeaning(
        description: "To play: strong hand with the side suits stopped",
        hcp: const Range(low: 16),
      ),
      require: (h) => h.stopsAllBut({suit}),
    ));
    rules.add(SaycRule(
      BidAction.contract(5, suit),
      BidMeaning(
        description: "Raise to game: 3+ ${_suitNames[suit]}, 16+ points, "
            "not suited to notrump",
        totalPoints: const Range(low: 16),
        suitLengths: {suit: const Range(low: 3)},
      ),
    ));
  } else if (opening.count == 3) {
    rules.add(SaycRule(
      BidAction.noTrump(3),
      BidMeaning(
        description: "To play: strong hand over partner's preempt",
        hcp: const Range(low: 16),
      ),
    ));
  }
  rules.add(SaycRule(
    BidAction.pass(),
    BidMeaning(description: "No reason to act over partner's preempt"),
  ));
  return rules;
}

// ---------------------------------------------------------------------------
/// Honors among the top five (A K Q J T) the hand holds in [suit].
int topFiveHonors(HandAnalysis h, Suit suit) => h.cards
    .where((c) =>
        c.suit == suit &&
        (c.rank == Rank.ace ||
            c.rank == Rank.king ||
            c.rank == Rank.queen ||
            c.rank == Rank.jack ||
            c.rank == Rank.ten))
    .length;

/// Trump tricks worth defending for: 5+ HCP in the suit, or length with
/// three of the top five honors (KJT97 sitting over declarer), counted from
/// four cards when [highLevel] (their contract is at the four level or
/// higher) and from five below that.
bool strongTrumpHolding(HandAnalysis h, Suit suit, {bool highLevel = false}) {
  final len = h.count(suit);
  if (len < 4) return false;
  return h.suitHcp(suit) >= 5 ||
      (topFiveHonors(h, suit) >= 3 && (highLevel || len >= 5));
}

/// Slam evaluation once a trump fit is agreed: total points plus a credit
/// for side-suit shortness (a void or singleton is worth about an extra
/// ruffing trick that plain point count misses). Used only to gate slam
/// tries; game decisions keep plain totalPoints.
int fitSlamValue(HandAnalysis h, Suit trump) {
  int bonus = 0;
  for (final s in Suit.values) {
    if (s == trump) continue;
    final c = h.count(s);
    if (c == 0) {
      bonus += 3;
    } else if (c == 1) {
      bonus += 2;
    }
  }
  return h.totalPoints + bonus;
}

/// A Blackwood 4NT rung for a fit auction where partner's call showed at
/// least [partnerMin] points: fires when this hand brings the rest of the
/// ~33 a small slam needs. Description-only advertisement (the ask itself
/// is artificial and the gate uses the shortness credit). [extra] tightens
/// the gate where self-play showed the bare arithmetic reaching thin slams
/// (a 19+ jump to game is unlimited, so opposite it the bare 33 relies
/// entirely on the shortness credit being real).
SaycRule blackwoodAskRule(Suit trump, int partnerMin,
    {int extra = 0, int minTrumps = 0}) {
  final gate = 33 - partnerMin + extra;
  return SaycRule(
    BidAction.noTrump(4),
    BidMeaning(
        description:
            "Blackwood: asking for aces (slam values opposite $partnerMin+)",
        artificial: true),
    ignoreInfo: true,
    // With a minor as trumps a low answer can pass five of it: with clubs
    // a one-ace answer (5D) is already above 5C, so ask only holding two
    // aces; with diamonds only holding one. With 33+ combined HCP at most
    // one ace is missing, partner's answer can't be that low, and the ask
    // is safe anyway.
    require: (h) =>
        h.count(trump) >= minTrumps &&
        fitSlamValue(h, trump) >= gate &&
        (h.hcp + partnerMin >= 33 ||
            h.aces >=
                switch (trump) {
                  Suit.clubs => 2,
                  Suit.diamonds => 1,
                  _ => 0,
                }),
  );
}

// Slam conventions: Blackwood (4NT over suits) and Gerber (4C over notrump)
// ---------------------------------------------------------------------------

List<SaycRule> blackwoodAnswerRules() {
  final steps = [
    (Suit.clubs, "0 or 4 aces", (HandAnalysis h) => h.aces == 0 || h.aces == 4),
    (Suit.diamonds, "1 ace", (HandAnalysis h) => h.aces == 1),
    (Suit.hearts, "2 aces", (HandAnalysis h) => h.aces == 2),
    (Suit.spades, "3 aces", (HandAnalysis h) => h.aces == 3),
  ];
  return [
    for (final (suit, desc, req) in steps)
      SaycRule(
        BidAction.contract(5, suit),
        BidMeaning(description: "Blackwood answer: $desc", artificial: true),
        require: req,
      ),
  ];
}

/// Place the contract after partner answered our 4NT ace-ask. Simplified:
/// bid a small slam missing at most one ace, otherwise stop at the five
/// level; no 5NT king-ask or grand-slam exploration.
List<SaycRule>? blackwoodPlacementRules(
    BidAction opening, BidAction response, BidAction rebid, BidAction answer,
    {Suit? trumpOverride}) {
  if (!answer.isBid ||
      answer.bid.count != 5 ||
      answer.bid.trump == null) {
    return null;
  }
  final answerSuit = answer.bid.trump!;
  final int? shown = switch (answerSuit) {
    Suit.clubs => null, // 0 or 4, disambiguated by our aces
    Suit.diamonds => 1,
    Suit.hearts => 2,
    Suit.spades => 3,
  };
  // The agreed trump suit.
  final openingBid =
      opening.bidOrNull;
  Suit? trump = trumpOverride;
  if (trump != null) {
    // Caller knows the agreed suit (e.g. a raise of opener's second suit).
  } else if (response == BidAction.noTrump(2) &&
      openingBid?.trump != null &&
      _isMajor(openingBid!.trump!)) {
    trump = openingBid.trump; // Jacoby 2NT
  } else if (rebid.isSuitBid &&
      response.isBid &&
      rebid.bid.trump == response.bid.trump) {
    trump = response.bid.trump;
  } else if (openingBid?.trump != null) {
    trump = openingBid!.trump;
  }
  if (trump == null) return null;
  final trumpSuit = trump;

  // The 5C answer is ambiguous (0 or 4). An asker with an ace resolves it
  // to 0 (only four exist). An ace-less asker reads it as 4: for both
  // hands to be ace-less, the partnership would need essentially all 24
  // non-ace HCP plus freak shape to reach a Blackwood auction, leaving
  // the silent opponents holding the four aces and a huge fit — not a
  // realistic deal. A human partner answering 5C is far more likely to
  // have shaded a strength cap while holding four aces (AAAA-and-nothing
  // hands are classically undervalued) than to hold the ace-less freak.
  int partnerAces(HandAnalysis h) => shown ?? (h.aces >= 1 ? 0 : 4);

  final rules = <SaycRule>[
    SaycRule(
      BidAction.contract(6, trumpSuit),
      BidMeaning(description: "Small slam: at most one ace missing"),
      require: (h) => h.aces + partnerAces(h) >= 3,
    ),
  ];
  if (trumpSuit == answerSuit) {
    // The answer landed in the trump suit: five of trumps is the current
    // contract, so the signoff is a pass.
    rules.add(SaycRule(
      BidAction.pass(),
      BidMeaning(description: "Signing off: two aces missing"),
    ));
  } else if (_strainOrder(trumpSuit) > _strainOrder(answerSuit)) {
    rules.add(SaycRule(
      BidAction.contract(5, trumpSuit),
      BidMeaning(description: "Signing off: two aces missing"),
    ));
  } else {
    rules.add(SaycRule(
      BidAction.contract(6, trumpSuit),
      BidMeaning(
          description:
              "Two aces missing, but the answer is past our five-level spot"),
    ));
  }
  return rules;
}

List<SaycRule> gerberAnswerRules(Range shownHcp) {
  final steps = [
    (Suit.diamonds as Suit?, "0 or 4 aces",
        (HandAnalysis h) => h.aces == 0 || h.aces == 4),
    (Suit.hearts as Suit?, "1 ace", (HandAnalysis h) => h.aces == 1),
    (Suit.spades as Suit?, "2 aces", (HandAnalysis h) => h.aces == 2),
    (null, "3 aces", (HandAnalysis h) => h.aces == 3),
  ];
  return [
    for (final (suit, desc, req) in steps)
      SaycRule(
        BidAction.withBid(ContractBid(4, suit)),
        BidMeaning(
            description: "Gerber answer: $desc",
            hcp: shownHcp,
            artificial: true),
        require: req,
      ),
  ];
}

/// Place the contract after partner answered our 4C ace-ask.
List<SaycRule>? gerberContinuationRules(BidAction answer) {
  if (!answer.isBid || answer.bid.count != 4) {
    return null;
  }
  final answerTrump = answer.bid.trump;
  if (answerTrump == Suit.clubs) return null;
  final int? shown = switch (answerTrump) {
    Suit.diamonds => null, // 0 or 4
    Suit.hearts => 1,
    Suit.spades => 2,
    null => 3,
    _ => null,
  };

  // Unlike Blackwood, assuming 4 on the ambiguous answer is provably safe
  // here: Gerber's HCP floors (18+ over 1NT, 13+ over 2NT) leave too few
  // non-ace HCP outstanding for the notrump opener to hold its range
  // without 3-4 aces, and with 3 it would have answered differently.
  int partnerAces(HandAnalysis h) => shown ?? (h.aces >= 1 ? 0 : 4);

  final rules = <SaycRule>[
    SaycRule(
      BidAction.noTrump(6),
      BidMeaning(description: "Small slam: at most one ace missing"),
      require: (h) => h.aces + partnerAces(h) >= 3,
    ),
  ];
  if (answerTrump != null) {
    rules.add(SaycRule(
      BidAction.noTrump(4),
      BidMeaning(description: "Signing off: two aces missing"),
    ));
  } else {
    rules.add(SaycRule(
      BidAction.pass(),
      BidMeaning(description: "Signing off: two aces missing"),
    ));
  }
  return rules;
}

// ---------------------------------------------------------------------------
// Opener's rebid (uncontested)
// ---------------------------------------------------------------------------

/// Opener's second-suit choice: longest 4+ suit biddable below the three
/// level, skipping reverses without 17+ points.
Suit? _secondSuitChoice(
    HandAnalysis hand, Suit mySuit, Set<Suit> excluded, ContractBid over) {
  final total = hand.totalPoints;
  final candidates = Suit.values
      .where((s) => !excluded.contains(s) && hand.count(s) >= 4)
      .toList();
  // Sort by preference, best first.
  candidates.sort((a, b) {
    final la = hand.count(a), lb = hand.count(b);
    if (la != lb) return lb - la;
    final ma = _isMajor(a) ? 1 : 0, mb = _isMajor(b) ? 1 : 0;
    if (ma != mb) return mb - ma;
    final ra = la >= 5 ? _strainOrder(a) : -_strainOrder(a);
    final rb = lb >= 5 ? _strainOrder(b) : -_strainOrder(b);
    return rb - ra;
  });
  for (final s in candidates) {
    final level = cheapestLevel(s, over);
    // Three-level second suits show 15+ (17+ for a high reverse).
    if (level > 3) continue;
    if (level >= 3 &&
        total < (_strainOrder(s) > _strainOrder(mySuit) ? 17 : 15)) {
      continue;
    }
    if (level == 2 && _strainOrder(s) > _strainOrder(mySuit) && total < 17) {
      continue;
    }
    return s;
  }
  return null;
}

/// A splinter is a double jump in a new suit over partner's major opening
/// (e.g. 1H-3S or 1S-4D). Only meaningful in uncontested auctions: the same
/// call in competition is a natural free bid.
bool _isSplinterResponse(ContractBid opening, ContractBid response) {
  final trump = opening.trump;
  if (trump == null || !_isMajor(trump) || opening.count != 1) return false;
  final responseSuit = response.trump;
  if (responseSuit == null || responseSuit == trump) return false;
  return response.count == cheapestLevel(responseSuit, opening) + 2;
}

List<SaycRule>? openerRebidRules(BidAction opening, BidAction response,
    {bool contested = false, bool released = false, ContractBid? overcall}) {
  if (!opening.isBid ||
      !response.isBid) {
    return null;
  }
  final openBid = opening.bid;
  if (openBid.trump == null && openBid.count == 1) {
    if (contested) {
      return _oneNtRebidAfterInterferenceRules(response, overcall);
    }
    return oneNtRebidRules(response);
  }
  if (openBid.trump == null && openBid.count == 2) {
    return twoNtRebidRules(response);
  }
  if (openBid == ContractBid(2, Suit.clubs)) {
    return twoClubRebidRules(response);
  }
  if (openBid.trump != null && openBid.count == 1) {
    return _oneSuitRebidRules(openBid, response.bid,
        contested: contested, released: released);
  }
  if (openBid.trump != null && openBid.count >= 2) {
    // Preemptive openings: the preemptor never bids again voluntarily.
    if (response.bid.trump == openBid.trump) {
      return _passOnly("Preemptive opener has nothing more to say");
    }
    final resp = response.bid;
    if (openBid.count == 2 &&
        resp.trump != null &&
        resp.count <= 3 &&
        resp.count < _gameLevel(resp.trump!)) {
      // Partner's new suit over the weak two is forcing (RONF): raise with
      // support, otherwise rebid the preempt suit.
      final pSuit = resp.trump!;
      return [
        SaycRule(
          BidAction.contract(cheapestLevel(pSuit, resp), pSuit),
          BidMeaning(
            description: "Raising partner's forcing new suit",
            suitLengths: {pSuit: const Range(low: 3)},
          ),
        ),
        SaycRule(
          BidAction.contract(cheapestLevel(openBid.trump!, resp), openBid.trump!),
          BidMeaning(
              description: "No fit for partner's suit: rebidding the preempt"),
          ignoreInfo: true,
        ),
      ];
    }
    return null;
  }
  return null;
}

/// Responder over 1NT (overcall). Stayman and transfers are off: a two-
/// level suit is to play, a three-level suit forces, 2NT and 3NT are
/// natural with their suit stopped, the cue bid of their suit is Stayman
/// (game forcing, a four-card unbid major), and double is for penalties.
/// Over a preempt (three-level overcall or higher), a long minor forces at
/// the four level and double is cooperative (values, no clear bid).
List<SaycRule> oneNtInterferenceResponseRules(ContractBid overcall) {
  final theirSuit = overcall.trump!;
  final theirName = _suitNames[theirSuit]!;
  final unbidMajors =
      [Suit.hearts, Suit.spades].where((m) => m != theirSuit).toList();
  final cueLevel = cheapestLevel(theirSuit, overcall);
  final ntLevel = cheapestLevel(null, overcall);
  final preempt = overcall.count >= 3;
  Suit? fiveCardSuit(HandAnalysis h) => bestSuit(
      h, Suit.values.where((s) => s != theirSuit && h.count(s) >= 5));
  return [
    SaycRule(
      BidAction.double(),
      BidMeaning(
        description: "Penalty double: $theirName tricks, 8+ HCP",
        hcp: const Range(low: 8),
        suitLengths: {theirSuit: const Range(low: 4)},
      ),
      ignoreInfo: true,
      require: (h) => h.hcp >= 8 && strongTrumpHolding(h, theirSuit),
    ),
    // A six-card major with game values (counting length) opposite 15-17.
    for (final m in unbidMajors)
      if (cheapestLevel(m, overcall) <= 4)
        SaycRule(
          BidAction.contract(4, m),
          BidMeaning(
            description:
                "Game in ${_suitNames[m]}: 6+ cards, 10+ total points",
            totalPoints: const Range(low: 10),
            hcp: const Range(high: 15),
            suitLengths: {m: const Range(low: 6)},
          ),
          ignoreInfo: true,
          require: (h) =>
              h.totalPoints >= 10 && h.hcp <= 15 && h.count(m) >= 6,
        ),
    // Game values with a five-card suit: forcing at the three level.
    for (final s in Suit.values)
      if (s != theirSuit && cheapestLevel(s, overcall) <= 3)
        SaycRule(
          BidAction.contract(3, s),
          BidMeaning(
            description: "Forcing: 5+ ${_suitNames[s]}, 10+ HCP",
            hcp: const Range(low: 10),
            suitLengths: {s: const Range(low: 5)},
          ),
          ignoreInfo: true,
          require: (h) =>
              h.hcp >= 10 &&
              fiveCardSuit(h) == s &&
              // Prefer 3NT with a minor and their suit stopped.
              (_isMajor(s) || !h.hasStopper(theirSuit)),
        ),
    if (cueLevel <= 3 && unbidMajors.isNotEmpty)
      SaycRule(
        BidAction.contract(cueLevel, theirSuit),
        BidMeaning(
          description: "Cue bid: Stayman, game forcing, a four-card major",
          hcp: const Range(low: 10),
          artificial: true,
        ),
        ignoreInfo: true,
        require: (h) =>
            h.hcp >= 10 && unbidMajors.any((m) => h.count(m) >= 4),
      ),
    if (ntLevel <= 3)
      SaycRule(
        BidAction.noTrump(3),
        BidMeaning(
            description: "Game in notrump: $theirName stopped, 10-15 HCP",
            hcp: const Range(low: 10, high: 15)),
        ignoreInfo: true,
        require: (h) =>
            h.hcp >= 10 && h.hcp <= 15 && h.hasStopper(theirSuit),
      ),
    if (ntLevel <= 2)
      SaycRule(
        BidAction.noTrump(2),
        BidMeaning(
            description: "Inviting 3NT: $theirName stopped, 8-9 HCP",
            hcp: const Range(low: 8, high: 9)),
        ignoreInfo: true,
        require: (h) =>
            h.hcp >= 8 && h.hcp <= 9 && h.hasStopper(theirSuit),
      ),
    // Over a preempt (three-level overcall or higher): a long minor with
    // game values forces at the four level, and double shows values
    // without a clear bid (cooperative, not strictly penalty), leaving
    // opener to choose; a double with their suit stacked comes first.
    if (preempt) ...[
      for (final s in [Suit.clubs, Suit.diamonds])
        if (s != theirSuit && cheapestLevel(s, overcall) == 4)
          SaycRule(
            BidAction.contract(4, s),
            BidMeaning(
              description: "Forcing: 6+ ${_suitNames[s]}, 10+ HCP",
              hcp: const Range(low: 10),
              suitLengths: {s: const Range(low: 6)},
            ),
            ignoreInfo: true,
            require: (h) => h.hcp >= 10 && h.count(s) >= 6,
          ),
      SaycRule(
        BidAction.double(),
        BidMeaning(
          description:
              "Cooperative double of their preempt: 10+ HCP, no clear bid",
          hcp: const Range(low: 10),
          artificial: true,
        ),
        ignoreInfo: true,
        require: (h) => h.hcp >= 10,
      ),
    ],
    // Weak with a five-card suit: compete at the two level, to play.
    for (final s in Suit.values)
      if (s != theirSuit && cheapestLevel(s, overcall) == 2)
        SaycRule(
          BidAction.contract(2, s),
          BidMeaning(
            description: "Natural: 5+ ${_suitNames[s]}, to play",
            hcp: const Range(high: 9),
            suitLengths: {s: const Range(low: 5)},
          ),
          ignoreInfo: true,
          require: (h) => h.hcp <= 9 && fiveCardSuit(h) == s,
        ),
    SaycRule(
      BidAction.pass(),
      BidMeaning(description: "Nothing to say over their overcall"),
    ),
  ];
}

/// The 1NT opener after partner's cooperative double of a preempt (10+,
/// no clear bid): pass with their suit stacked, otherwise 3NT with a
/// stopper (the double doesn't promise the unbid major), game in a
/// four-card unbid major, or pass to defend.
List<SaycRule> oneNtCooperativeDoubleRebidRules(ContractBid overcall) {
  final theirSuit = overcall.trump!;
  final majors = [Suit.hearts, Suit.spades].where(
      (m) => m != theirSuit && cheapestLevel(m, overcall) <= 4);
  return [
    SaycRule(
      BidAction.pass(),
      BidMeaning(
          description:
              "Converting the double: ${_suitNames[theirSuit]} tricks"),
      ignoreInfo: true,
      require: (h) => strongTrumpHolding(h, theirSuit),
    ),
    if (cheapestLevel(null, overcall) <= 3)
      SaycRule(
        BidAction.noTrump(3),
        BidMeaning(
            description:
                "Game in notrump: ${_suitNames[theirSuit]} stopped"),
        ignoreInfo: true,
        require: (h) => h.hasStopper(theirSuit),
      ),
    for (final m in majors)
      SaycRule(
        BidAction.contract(4, m),
        BidMeaning(
          description: "Game in ${_suitNames[m]}: four-card suit",
          suitLengths: {m: const Range(low: 4)},
        ),
        ignoreInfo: true,
        require: (h) =>
            h.count(m) >= 4 &&
            // With both, hearts (partner more likely holds the unbid
            // major it didn't show at the three level).
            (m == Suit.hearts ||
                !majors.contains(Suit.hearts) ||
                h.count(Suit.hearts) < 4),
      ),
    SaycRule(
      BidAction.pass(),
      BidMeaning(description: "Defending their preempt doubled"),
    ),
  ];
}

/// Responder after its cue bid over 1NT (overcall) and opener's answer:
/// game in a major fit, otherwise 3NT; game bids are passed.
List<SaycRule> oneNtInterferenceResponderRebidRules(
    ContractBid overcall, ContractBid response, ContractBid rebid) {
  final done = _passOnly("Partner chose the game");
  if (response.trump != overcall.trump) return done;
  final major = rebid.trump;
  if (major != null && _isMajor(major) && rebid.count == 3) {
    return [
      SaycRule(
        BidAction.contract(4, major),
        BidMeaning(
          description: "Game in the ${_suitNames[major]} fit",
          suitLengths: {major: const Range(low: 4)},
        ),
        ignoreInfo: true,
        require: (h) => h.count(major) >= 4,
      ),
      SaycRule(
        BidAction.noTrump(3),
        BidMeaning(description: "No major fit: game in notrump"),
        ignoreInfo: true,
      ),
    ];
  }
  return done;
}

/// The 1NT opener's rebid after an overcall (see
/// [oneNtInterferenceResponseRules]): a cue bid of their suit is Stayman,
/// answered with a four-card unbid major or 3NT; a three-level suit is
/// forcing (raise a major with three, else 3NT); a two-level suit is to
/// play; 2NT invites. Anything else is left to the fallback.
List<SaycRule>? _oneNtRebidAfterInterferenceRules(
    BidAction response, ContractBid? overcall) {
  final bid = response.bid;
  final theirSuit = overcall?.trump;
  if (theirSuit != null && bid.trump == theirSuit) {
    final majors = [Suit.hearts, Suit.spades].where((m) => m != theirSuit);
    return [
      for (final m in majors)
        if (cheapestLevel(m, bid) <= 3)
          SaycRule(
            BidAction.contract(cheapestLevel(m, bid), m),
            BidMeaning(
              description: "Answering the cue bid: 4 ${_suitNames[m]}",
              suitLengths: {m: const Range(low: 4)},
            ),
            ignoreInfo: true,
            require: (h) =>
                h.count(m) >= 4 &&
                // With both, hearts first (the cheaper).
                (m == Suit.hearts ||
                    !majors.contains(Suit.hearts) ||
                    h.count(Suit.hearts) < 4),
          ),
      SaycRule(
        BidAction.noTrump(3),
        BidMeaning(description: "Answering the cue bid: no four-card major"),
        ignoreInfo: true,
      ),
    ];
  }
  if (bid.trump != null &&
      !_isMajor(bid.trump!) &&
      bid.count == 4 &&
      theirSuit != null &&
      overcall!.count >= 3) {
    // Partner's four-level minor over the preempt forces to game.
    return [
      SaycRule(
        BidAction.contract(5, bid.trump!),
        BidMeaning(
            description: "Raising partner's forcing ${_suitNames[bid.trump]}"),
        ignoreInfo: true,
      ),
    ];
  }
  if (bid.trump != null && bid.count == 3 && theirSuit != null) {
    final suit = bid.trump!;
    return [
      if (_isMajor(suit))
        SaycRule(
          BidAction.contract(4, suit),
          BidMeaning(
            description: "Raising partner's forcing ${_suitNames[suit]}",
            suitLengths: {suit: const Range(low: 3)},
          ),
          ignoreInfo: true,
          require: (h) => h.count(suit) >= 3,
        ),
      SaycRule(
        BidAction.noTrump(3),
        BidMeaning(description: "Game in notrump over the forcing suit"),
        ignoreInfo: true,
      ),
    ];
  }
  if (bid.trump != null && bid.count == 2) {
    return _passOnly("Partner's natural bid over theirs: to play");
  }
  if (bid == ContractBid.noTrump(2)) {
    return [
      SaycRule(
        BidAction.noTrump(3),
        BidMeaning(
            description: "Accepting the invitation",
            hcp: const Range(low: 16, high: 17)),
      ),
      SaycRule(
        BidAction.pass(),
        BidMeaning(
            description: "Declining the invitation",
            hcp: const Range(low: 15, high: 15)),
      ),
    ];
  }
  return null;
}

List<SaycRule>? oneNtRebidRules(BidAction response,
    {Range ntRange = const Range(low: 15, high: 17)}) {
  if (response == BidAction.contract(4, Suit.clubs)) {
    return gerberAnswerRules(ntRange);
  }
  if (response == BidAction.contract(2, Suit.clubs)) {
    // Stayman.
    return [
      SaycRule(
        BidAction.contract(2, Suit.hearts),
        BidMeaning(
          description: "4 hearts (may also hold 4 spades)",
          hcp: ntRange,
          suitLengths: {Suit.hearts: const Range(low: 4, high: 5)},
        ),
      ),
      SaycRule(
        BidAction.contract(2, Suit.spades),
        BidMeaning(
          description: "4 spades, fewer than 4 hearts",
          hcp: ntRange,
          suitLengths: {
            Suit.spades: const Range(low: 4, high: 5),
            Suit.hearts: const Range(high: 3),
          },
        ),
      ),
      SaycRule(
        BidAction.contract(2, Suit.diamonds),
        BidMeaning(
          description: "Denies a 4-card major",
          hcp: ntRange,
          artificial: true,
          suitLengths: {
            Suit.spades: const Range(high: 3),
            Suit.hearts: const Range(high: 3),
          },
        ),
      ),
    ];
  }
  if (response == BidAction.contract(2, Suit.diamonds)) {
    return [
      SaycRule(
        BidAction.contract(2, Suit.hearts),
        BidMeaning(
            description: "Completing the transfer (forced)", artificial: true),
      )
    ];
  }
  if (response == BidAction.contract(2, Suit.hearts)) {
    return [
      SaycRule(
        BidAction.contract(2, Suit.spades),
        BidMeaning(
            description: "Completing the transfer (forced)", artificial: true),
      )
    ];
  }
  if (response == BidAction.noTrump(2)) {
    // Accept with the top two points of the range, decline below.
    return [
      SaycRule(
        BidAction.noTrump(3),
        BidMeaning(
            description: "Accepting the invitation",
            hcp: Range(low: ntRange.high! - 1, high: ntRange.high)),
      ),
      SaycRule(
        BidAction.pass(),
        BidMeaning(
            description: "Declining the invitation",
            hcp: Range(low: ntRange.low, high: ntRange.high! - 2)),
      ),
    ];
  }
  if (response == BidAction.noTrump(4)) {
    return [
      SaycRule(
        BidAction.noTrump(6),
        BidMeaning(
            description: "Accepting the slam invitation",
            hcp: Range(low: ntRange.high, high: ntRange.high)),
      ),
      SaycRule(
        BidAction.pass(),
        BidMeaning(
            description: "Declining the slam invitation",
            hcp: Range(low: ntRange.low, high: ntRange.high! - 1)),
      ),
    ];
  }
  if (response == BidAction.noTrump(3) ||
      response == BidAction.contract(4, Suit.hearts) ||
      response == BidAction.contract(4, Suit.spades)) {
    return _passOnly("Respecting partner's signoff");
  }
  return null;
}

List<SaycRule>? twoNtRebidRules(BidAction response) {
  if (response == BidAction.contract(3, Suit.clubs)) {
    // Stayman at the three level.
    return [
      SaycRule(
        BidAction.contract(3, Suit.hearts),
        BidMeaning(
          description: "4 hearts (may also hold 4 spades)",
          hcp: const Range(low: 20, high: 21),
          suitLengths: {Suit.hearts: const Range(low: 4, high: 5)},
        ),
      ),
      SaycRule(
        BidAction.contract(3, Suit.spades),
        BidMeaning(
          description: "4 spades, fewer than 4 hearts",
          hcp: const Range(low: 20, high: 21),
          suitLengths: {
            Suit.spades: const Range(low: 4, high: 5),
            Suit.hearts: const Range(high: 3),
          },
        ),
      ),
      SaycRule(
        BidAction.contract(3, Suit.diamonds),
        BidMeaning(
          description: "Denies a 4-card major",
          hcp: const Range(low: 20, high: 21),
          artificial: true,
          suitLengths: {
            Suit.spades: const Range(high: 3),
            Suit.hearts: const Range(high: 3),
          },
        ),
      ),
    ];
  }
  if (response == BidAction.contract(3, Suit.diamonds)) {
    return [
      SaycRule(
        BidAction.contract(3, Suit.hearts),
        BidMeaning(
            description: "Completing the transfer (forced)", artificial: true),
      )
    ];
  }
  if (response == BidAction.contract(3, Suit.hearts)) {
    return [
      SaycRule(
        BidAction.contract(3, Suit.spades),
        BidMeaning(
            description: "Completing the transfer (forced)", artificial: true),
      )
    ];
  }
  if (response == BidAction.contract(4, Suit.clubs)) {
    return gerberAnswerRules(const Range(low: 20, high: 21));
  }
  if (response == BidAction.noTrump(4)) {
    return [
      SaycRule(
        BidAction.noTrump(6),
        BidMeaning(
            description: "Accepting the slam invitation",
            hcp: const Range(low: 21, high: 21)),
      ),
      SaycRule(
        BidAction.pass(),
        BidMeaning(
            description: "Declining the slam invitation",
            hcp: const Range(low: 20, high: 20)),
      ),
    ];
  }
  if (response.isBid && response.bid.trump == null) {
    return _passOnly("Respecting partner's signoff");
  }
  return null;
}

List<SaycRule>? twoClubRebidRules(BidAction response) {
  final responseBidOrNull = response.contractBid;
  // Positive responses (game-forcing): 2NT, or a suit at its cheapest
  // non-2D level.
  if (response == BidAction.noTrump(2)) {
    return [
      for (final suit in [Suit.spades, Suit.hearts, Suit.diamonds, Suit.clubs])
        SaycRule(
          BidAction.contract(cheapestLevel(suit, ContractBid.noTrump(2)), suit),
          BidMeaning(
            description: "Natural: 5+ ${_suitNames[suit]}, game-forcing",
            hcp: const Range(low: 22),
            suitLengths: {suit: const Range(low: 5)},
          ),
          ignoreInfo: true,
          require: (h) => h.count(suit) >= 5 && h.longestSuit == suit,
        ),
      SaycRule(
        BidAction.noTrump(3),
        BidMeaning(
            description: "22-24 HCP, balanced",
            hcp: const Range(low: 22, high: 24),
            balanced: true),
      ),
      SaycRule(
        BidAction.noTrump(6),
        BidMeaning(
            description: "25+ opposite a positive: 33+ combined",
            hcp: const Range(low: 25)),
      ),
      SaycRule(
        BidAction.noTrump(3),
        BidMeaning(
            description: "No long suit to show: game in notrump",
            hcp: const Range(low: 22)),
        ignoreInfo: true,
      ),
    ];
  }
  if (responseBidOrNull != null &&
      responseBidOrNull.trump != null &&
      responseBidOrNull != ContractBid(2, Suit.diamonds)) {
    final pSuit = responseBidOrNull.trump!;
    final pName = _suitNames[pSuit]!;
    return [
      SaycRule(
        BidAction.contract(responseBidOrNull.count + 1, pSuit),
        BidMeaning(
          description: "Raise: 3+ $pName, game-forcing",
          hcp: const Range(low: 22),
          suitLengths: {pSuit: const Range(low: 3)},
        ),
      ),
      SaycRule(
        BidAction.noTrump(cheapestLevel(null, responseBidOrNull)),
        BidMeaning(
            description: "22-24 HCP, balanced, no fit",
            hcp: const Range(low: 22, high: 24),
            balanced: true),
      ),
      for (final suit in Suit.values)
        if (suit != pSuit)
          SaycRule(
            BidAction.contract(cheapestLevel(suit, responseBidOrNull), suit),
            BidMeaning(
              description: "Natural: 5+ ${_suitNames[suit]}, game-forcing",
              hcp: const Range(low: 22),
              suitLengths: {suit: const Range(low: 5)},
            ),
            ignoreInfo: true,
            require: (h) => h.count(suit) >= 5 && h.longestSuit == suit,
          ),
      SaycRule(
        BidAction.noTrump(cheapestLevel(null, responseBidOrNull)),
        BidMeaning(
            description: "No fit and no long suit to show, game-forcing",
            hcp: const Range(low: 22)),
        ignoreInfo: true,
      ),
    ];
  }
  if (response != BidAction.contract(2, Suit.diamonds)) return null;
  final rules = <SaycRule>[
    SaycRule(
      BidAction.noTrump(2),
      BidMeaning(
          description: "22-24 HCP, balanced",
          hcp: const Range(low: 22, high: 24),
          balanced: true),
    ),
    SaycRule(
      BidAction.noTrump(4),
      BidMeaning(
          description: "28-30 HCP, balanced",
          hcp: const Range(low: 28, high: 30),
          balanced: true),
      ignoreInfo: true,
      require: (h) => h.isBalanced && h.hcp >= 28,
    ),
    SaycRule(
      BidAction.noTrump(3),
      BidMeaning(
          description: "25-27 HCP, balanced",
          hcp: const Range(low: 25, high: 27),
          balanced: true),
      ignoreInfo: true,
      require: (h) => h.isBalanced && h.hcp <= 27,
    ),
  ];
  final responseBid = ContractBid(2, Suit.diamonds);
  for (final suit in [Suit.spades, Suit.hearts, Suit.diamonds, Suit.clubs]) {
    rules.add(SaycRule(
      BidAction.contract(cheapestLevel(suit, responseBid), suit),
      BidMeaning(
        description:
            "Natural, longest suit (usually 5+ ${_suitNames[suit]}), game-forcing",
        hcp: const Range(low: 22),
        suitLengths: {suit: const Range(low: 4)},
      ),
      ignoreInfo: true,
      require: (h) => h.longestSuit == suit,
    ));
  }
  return rules;
}

List<SaycRule> _oneSuitRebidRules(ContractBid opening, ContractBid response,
    {bool contested = false, bool released = false}) {
  final mySuit = opening.trump!;

  if (!contested && _isSplinterResponse(opening, response)) {
    return [
      SaycRule(
        BidAction.noTrump(4),
        BidMeaning(
            description:
                "Blackwood: asking for aces (slam interest opposite the splinter)",
            totalPoints: const Range(low: 16),
            artificial: true),
      ),
      SaycRule(
        BidAction.contract(4, mySuit),
        BidMeaning(
            description: "Signing off in game opposite the splinter",
            totalPoints: const Range(low: 12, high: 15)),
        ignoreInfo: true,
      ),
    ];
  }
  if (response.trump == mySuit) {
    return _rebidAfterRaiseRules(opening, response);
  }
  if (response.trump == null && response.count == 2) {
    if (contested) {
      // In competition 2NT is a natural invite (11-12), not Jacoby and not
      // the 13-15 balanced minor response; accept with 14+.
      return [
        if (_isMajor(mySuit))
          SaycRule(
            BidAction.contract(4, mySuit),
            BidMeaning(
              description: "Accepting the invitation with a 6+ suit",
              totalPoints: const Range(low: 14),
              suitLengths: {mySuit: const Range(low: 6)},
            ),
            ignoreInfo: true,
            require: (h) => h.totalPoints >= 14 && h.count(mySuit) >= 6,
          ),
        SaycRule(
          BidAction.noTrump(3),
          BidMeaning(
              description: "Accepting the invitation",
              totalPoints: const Range(low: 14)),
          ignoreInfo: true,
          require: (h) => h.totalPoints >= 14,
        ),
        SaycRule(
          BidAction.contract(3, mySuit),
          BidMeaning(
            description: "Declining the invitation with a 6+ suit",
            totalPoints: const Range(high: 13),
            suitLengths: {mySuit: const Range(low: 6)},
          ),
          ignoreInfo: true,
          require: (h) => h.count(mySuit) >= 6,
        ),
        SaycRule(
          BidAction.pass(),
          BidMeaning(
              description: "Declining the invitation",
              totalPoints: const Range(high: 13)),
          ignoreInfo: true,
        ),
      ];
    }
    if (_isMajor(mySuit)) {
      // Jacoby 2NT.
      return [
        blackwoodAskRule(mySuit, 13),
        SaycRule(
          BidAction.contract(4, mySuit),
          BidMeaning(
              description: "Minimum opening, no interest beyond game",
              totalPoints: const Range(low: 12, high: 15)),
          ignoreInfo: true,
          require: (h) => h.totalPoints <= 15,
        ),
        SaycRule(
          BidAction.contract(3, mySuit),
          BidMeaning(
              description: "Extra values opposite the game-forcing raise",
              totalPoints: const Range(low: 16, high: 21)),
          ignoreInfo: true,
        ),
      ];
    }
    return [
      SaycRule(
        BidAction.noTrump(6),
        BidMeaning(
            description: "Slam: 33+ combined HCP opposite 13-15 balanced",
            hcp: const Range(low: 20)),
        ignoreInfo: true,
        require: (h) => h.hcp >= 20,
      ),
      SaycRule(
        BidAction.noTrump(4),
        BidMeaning(
            description: "Quantitative: invites 6NT opposite 13-15",
            hcp: const Range(low: 18, high: 19)),
        ignoreInfo: true,
        require: (h) => h.hcp >= 18,
      ),
      SaycRule(
        BidAction.noTrump(3),
        BidMeaning(
            description: "Accepting 3NT opposite 13-15 balanced",
            hcp: const Range(high: 17)),
        ignoreInfo: true,
      )
    ];
  }
  if (response.trump == null && response.count == 1) {
    return _rebidAfter1ntResponseRules(opening);
  }
  if (response.trump == null) {
    if (!contested && response.count == 4 && !_isMajor(mySuit)) {
      // Quantitative 4NT response (19-20 balanced): accept with 14+.
      return [
        SaycRule(
          BidAction.noTrump(6),
          BidMeaning(
              description: "Accepting the slam invitation",
              hcp: const Range(low: 14)),
        ),
        SaycRule(
          BidAction.pass(),
          BidMeaning(
              description: "Declining the slam invitation",
              hcp: const Range(high: 13)),
        ),
      ];
    }
    if (!contested && response.count == 6) {
      return _passOnly("Respecting partner's slam decision");
    }
    if (!contested && response.count == 3 && !_isMajor(mySuit)) {
      // The 3NT response to a minor showed 16+ balanced: 17 of our own
      // makes 33+ combined a certainty.
      return [
        SaycRule(
          BidAction.noTrump(6),
          BidMeaning(
              description: "Slam: 33+ combined HCP opposite the 16+ response",
              hcp: const Range(low: 17)),
        ),
        SaycRule(
          BidAction.pass(),
          BidMeaning(description: "Respecting partner's signoff"),
          ignoreInfo: true,
        ),
      ];
    }
    return _passOnly("Respecting partner's signoff");
  }
  return _rebidAfterNewSuitRules(opening, response, released: released);
}

List<SaycRule> _rebidAfterRaiseRules(ContractBid opening, ContractBid response) {
  final mySuit = opening.trump!;
  final name = _suitNames[mySuit]!;
  final gameLevel = _gameLevel(mySuit);

  // Game opposite a minor raise: 3NT (nine tricks) unless a singleton or
  // void makes eleven tricks in the minor realistic.
  List<SaycRule> minorGame(int ntMin, int shortMin) => [
        SaycRule(
          BidAction.noTrump(3),
          BidMeaning(
              description: "Game in notrump opposite the $name raise",
              totalPoints: Range(low: ntMin)),
          ignoreInfo: true,
          require: (h) =>
              h.totalPoints >= ntMin && !h.hasShortnessOutside(mySuit),
        ),
        SaycRule(
          BidAction.contract(5, mySuit),
          BidMeaning(
              description: "Game in $name with shortness",
              totalPoints: Range(low: shortMin)),
          ignoreInfo: true,
          require: (h) =>
              h.totalPoints >= shortMin && h.hasShortnessOutside(mySuit),
        ),
      ];
  if (response.count == 2) {
    // Single raise, 6-10.
    final singleInvite = _isMajor(mySuit) ? 15 : 16;
    return [
      SaycRule(
        BidAction.pass(),
        BidMeaning(
            description: "Minimum opening, no game interest",
            totalPoints: Range(low: 12, high: singleInvite - 1)),
        ignoreInfo: true,
        require: (h) => h.totalPoints < singleInvite,
      ),
      // In a major, one point lighter than the textbook 16-18 / 19+
      // (opposite 6-10 with a fit; measured over 20000 deals against
      // non-vulnerable par). A minor keeps 16-18, with 3NT the usual game.
      SaycRule(
        BidAction.contract(3, mySuit),
        BidMeaning(
            description: "Inviting game in $name",
            totalPoints: Range(low: singleInvite, high: singleInvite + 2)),
        ignoreInfo: true,
        require: (h) => h.totalPoints <= singleInvite + 2,
      ),
      blackwoodAskRule(mySuit, 6),
      if (!_isMajor(mySuit)) ...minorGame(19, 19),
      SaycRule(
        BidAction.contract(gameLevel, mySuit),
        BidMeaning(
            description: "Accepting game",
            totalPoints: Range(low: singleInvite + 3)),
        ignoreInfo: true,
      ),
    ];
  }
  if (response.count == 3) {
    // Limit raise, 11-12 (11-13 for a minor).
    return [
      SaycRule(
        BidAction.pass(),
        BidMeaning(
            description: "Minimum opening, declining the invitation",
            totalPoints: Range(low: 12, high: _isMajor(mySuit) ? 12 : 13)),
        ignoreInfo: true,
        // A major limit raise is accepted with 13+ (24+ combined with an
        // eight-card fit); only a 12-point Rule of 20 opener declines.
        // Over 20000 deals accepting with 12 or 13 scored alike, and the
        // textbook 14 scored worse.
        require: (h) => h.totalPoints <= (_isMajor(mySuit) ? 12 : 13),
      ),
      blackwoodAskRule(mySuit, 11),
      if (!_isMajor(mySuit)) ...[
        ...minorGame(14, 15),
        SaycRule(
          BidAction.contract(5, mySuit),
          BidMeaning(
              description: "Game in $name with extras",
              totalPoints: const Range(low: 17)),
          ignoreInfo: true,
          require: (h) => h.totalPoints >= 17,
        ),
        SaycRule(
          BidAction.pass(),
          BidMeaning(
              description:
                  "Declining: shortness but too little for eleven tricks",
              totalPoints: const Range(low: 14, high: 14)),
          ignoreInfo: true,
        ),
      ],
      SaycRule(
        BidAction.contract(gameLevel, mySuit),
        BidMeaning(
            description: "Accepting the game invitation",
            totalPoints: Range(low: _isMajor(mySuit) ? 13 : 14)),
        ignoreInfo: true,
      ),
    ];
  }
  return _passOnly("Respecting partner's signoff");
}

List<SaycRule> _rebidAfter1ntResponseRules(ContractBid opening) {
  final mySuit = opening.trump!;
  final name = _suitNames[mySuit]!;
  final response = ContractBid.noTrump(1);
  final rules = <SaycRule>[
    SaycRule(
      BidAction.contract(2, mySuit),
      BidMeaning(
        description: "6+ $name, minimum opening",
        totalPoints: const Range(low: 12, high: 15),
        suitLengths: {mySuit: const Range(low: 6)},
      ),
      ignoreInfo: true,
      require: (h) => h.count(mySuit) >= 6 && h.totalPoints <= 15,
    ),
    if (_isMajor(mySuit))
      SaycRule(
        BidAction.contract(4, mySuit),
        BidMeaning(
          description: "Game rebid: self-sufficient $name suit, 19+",
          totalPoints: const Range(low: 19),
          suitLengths: {mySuit: const Range(low: 6)},
        ),
        ignoreInfo: true,
        require: (h) => h.count(mySuit) >= 6 && h.totalPoints >= 19,
      ),
    // With a long minor and 19+, gamble 3NT with the other suits stopped;
    // otherwise force with a jump to four of the minor.
    if (!_isMajor(mySuit)) ...[
      SaycRule(
        BidAction.noTrump(3),
        BidMeaning(
          description: "Long $name suit and 19+ points, other suits stopped",
          totalPoints: const Range(low: 19),
          suitLengths: {mySuit: const Range(low: 6)},
        ),
        ignoreInfo: true,
        // A notrump hand: no singleton or void outside the long minor
        // (a 6-5 with two singletons belongs in a suit).
        require: (h) =>
            h.count(mySuit) >= 6 &&
            h.totalPoints >= 19 &&
            h.stopsAllBut({mySuit}) &&
            Suit.values.where((su) => su != mySuit).every((su) => h.count(su) >= 2),
      ),
      SaycRule(
        BidAction.contract(4, mySuit),
        BidMeaning(
          description: "Game-forcing rebid: 6+ $name, 19+ points",
          totalPoints: const Range(low: 19),
          suitLengths: {mySuit: const Range(low: 6)},
        ),
        ignoreInfo: true,
        require: (h) => h.count(mySuit) >= 6 && h.totalPoints >= 19,
      ),
    ],
    SaycRule(
      BidAction.contract(3, mySuit),
      BidMeaning(
        description: "6+ $name, inviting game",
        totalPoints: const Range(low: 16, high: 18),
        suitLengths: {mySuit: const Range(low: 6)},
      ),
      ignoreInfo: true,
      require: (h) => h.count(mySuit) >= 6 && h.totalPoints <= 18,
    ),
    SaycRule(
      BidAction.noTrump(2),
      BidMeaning(
          description: "18-19 HCP, balanced",
          hcp: const Range(low: 18, high: 19),
          balanced: true),
      ignoreInfo: true,
      require: (h) => h.isBalanced && h.hcp >= 18,
    ),
    SaycRule(
      BidAction.pass(),
      BidMeaning(
          description: "Balanced minimum, content to play 1NT",
          hcp: const Range(low: 12, high: 14)),
      ignoreInfo: true,
      require: (h) => h.isBalanced,
    ),
  ];
  // Jump shifts: 18+, lower-ranking suits only.
  for (final s in Suit.values) {
    if (s == mySuit || _strainOrder(s) > _strainOrder(mySuit)) continue;
    rules.add(SaycRule(
      BidAction.contract(3, s),
      BidMeaning(
        description: "Jump shift: 4+ ${_suitNames[s]}, 18+ points",
        totalPoints: const Range(low: 18),
        suitLengths: {s: const Range(low: 4)},
      ),
      ignoreInfo: true,
      require: (h) =>
          h.totalPoints >= 18 &&
          _secondSuitChoice(h, mySuit, {mySuit}, response) == s,
    ));
  }
  for (final s in Suit.values) {
    if (s == mySuit) continue;
    final isReverse = _strainOrder(s) > _strainOrder(mySuit);
    rules.add(SaycRule(
      BidAction.contract(2, s),
      BidMeaning(
        description: "Second suit: 4+ ${_suitNames[s]}"
            "${isReverse ? ', reverse showing extra strength' : ''}",
        // The reverse has no ceiling: hands just below a 2C opening have
        // no other rebid.
        totalPoints: isReverse
            ? const Range(low: 17)
            : const Range(low: 12, high: 17),
        suitLengths: {
          s: const Range(low: 4),
          mySuit: Range(low: _isMajor(mySuit) ? 5 : 3),
        },
      ),
      ignoreInfo: true,
      require: (h) => _secondSuitChoice(h, mySuit, {mySuit}, response) == s,
    ));
  }
  rules.add(SaycRule(
    BidAction.pass(),
    BidMeaning(
        description: "Minimum with no better rebid",
        totalPoints: const Range(low: 12, high: 16)),
    ignoreInfo: true,
  ));
  return rules;
}

List<SaycRule> _rebidAfterNewSuitRules(
    ContractBid opening, ContractBid response, {bool released = false}) {
  final mySuit = opening.trump!;
  final partnerSuit = response.trump!;
  final myName = _suitNames[mySuit]!;
  final pName = _suitNames[partnerSuit]!;
  final partnerMajor = _isMajor(partnerSuit);

  // A two-level heart response to 1S promised five hearts, so three-card
  // support completes an eight-card fit; every other new suit shows only
  // four and needs four-card support to raise.
  final minSupport = (mySuit == Suit.spades &&
          partnerSuit == Suit.hearts &&
          response.count == 2)
      ? 3
      : 4;

  List<SaycRule> raiseRules() {
    final out = <SaycRule>[
      SaycRule(
        BidAction.contract(response.count + 1, partnerSuit),
        BidMeaning(
          description: "Raise: $minSupport+ $pName, minimum opening",
          totalPoints: const Range(low: 12, high: 15),
          suitLengths: {partnerSuit: Range(low: minSupport)},
        ),
        ignoreInfo: true,
        require: (h) =>
            h.count(partnerSuit) >= minSupport && h.totalPoints <= 15,
      ),
      SaycRule(
        BidAction.contract(response.count + 2, partnerSuit),
        BidMeaning(
          description: "Jump raise: $minSupport+ $pName, extra values",
          totalPoints:
              partnerMajor ? const Range(low: 16, high: 18) : const Range(low: 16),
          suitLengths: {partnerSuit: Range(low: minSupport)},
        ),
        ignoreInfo: true,
        require: (h) =>
            h.count(partnerSuit) >= minSupport &&
            (h.totalPoints <= 18 || !partnerMajor),
      ),
    ];
    if (partnerMajor) {
      out.add(SaycRule(
        BidAction.contract(4, partnerSuit),
        BidMeaning(
          description: "Raise to game: $minSupport+ $pName, maximum opening",
          totalPoints: const Range(low: 19),
          suitLengths: {partnerSuit: Range(low: minSupport)},
        ),
        ignoreInfo: true,
        require: (h) => h.count(partnerSuit) >= minSupport,
      ));
    }
    return out;
  }

  final rules = <SaycRule>[];
  if (partnerMajor) {
    rules.addAll(raiseRules());
  } else {
    if (response.count == 1) {
      // Over a minor-suit response, show a 4-card major before raising.
      // With 18+ it isn't forcing enough: balanced hands rebid 2NT and the
      // rest jump-shift (below).
      for (final major in [Suit.hearts, Suit.spades]) {
        rules.add(SaycRule(
          BidAction.contract(1, major),
          BidMeaning(
            description: "Second suit: 4+ ${_suitNames[major]}",
            totalPoints: const Range(low: 12, high: 17),
            suitLengths: {major: const Range(low: 4)},
          ),
          ignoreInfo: true,
          require: (h) => h.count(major) >= 4 && h.totalPoints <= 17,
        ));
      }
    }
    if (response.count == 2) {
      // The jump raise of a two-over-one minor lands at the four level,
      // past 3NT — with game values, a fit, and the unbid suits stopped,
      // nine tricks in notrump beat eleven in the minor.
      rules.add(SaycRule(
        BidAction.noTrump(3),
        BidMeaning(
          description: "Game values with a $pName fit, unbid suits stopped",
          totalPoints: const Range(low: 16, high: 18),
          suitLengths: {partnerSuit: const Range(low: 4)},
        ),
        ignoreInfo: true,
        require: (h) =>
            h.count(partnerSuit) >= 4 &&
            h.totalPoints >= 16 &&
            h.totalPoints <= 18 &&
            h.stopsAllBut({mySuit, partnerSuit}),
      ));
    }
    rules.addAll(raiseRules());
  }

  rules.addAll([
    SaycRule(
      BidAction.noTrump(response.count + 1),
      BidMeaning(
          description: "18-19 HCP, balanced",
          hcp: const Range(low: 18, high: 19),
          balanced: true),
      ignoreInfo: true,
      require: (h) => h.isBalanced && h.hcp >= 18,
    ),
    // Matches any balanced hand with no upper bound on purpose: a
    // balanced 15-17 always opens 1NT, so engine-opened hands can't be
    // stronger than 14 here. An off-book 15-17 (a human-style 1M opening
    // on a good suit) is deliberately absorbed rather than given its own
    // rung: keeping this bid's advertised 12-14 — and the 3NT rebid's
    // 18-19 — crisp is worth more to hand inference (fallback floors
    // today, Monte Carlo constraints later) than an accurate rebid on a
    // hand the engine would never open this way.
    SaycRule(
      BidAction.noTrump(response.count),
      BidMeaning(
          description: "12-14 HCP, balanced",
          hcp: const Range(low: 12, high: 14),
          balanced: true),
      ignoreInfo: true,
      require: (h) => h.isBalanced,
    ),
    SaycRule(
      BidAction.contract(cheapestLevel(mySuit, response), mySuit),
      BidMeaning(
        description: "6+ $myName, minimum opening",
        totalPoints: const Range(low: 12, high: 15),
        suitLengths: {mySuit: const Range(low: 6)},
      ),
      ignoreInfo: true,
      require: (h) => h.count(mySuit) >= 6 && h.totalPoints <= 15,
    ),
    // Opposite a two-over-one (10+) a self-sufficient major with slam
    // values asks for aces rather than jumping to game (the jump would
    // show a minimum in a game-forcing auction).
    if (_isMajor(mySuit) &&
        response.count == 2 &&
        cheapestLevel(partnerSuit, opening) == 2)
      blackwoodAskRule(mySuit, 10, minTrumps: 6, extra: 2),
    if (_isMajor(mySuit))
      SaycRule(
        BidAction.contract(4, mySuit),
        BidMeaning(
          description: "Game rebid: self-sufficient $myName suit, 19+",
          totalPoints: const Range(low: 19),
          suitLengths: {mySuit: const Range(low: 6)},
        ),
        ignoreInfo: true,
        require: (h) => h.count(mySuit) >= 6 && h.totalPoints >= 19,
      ),
    // With a long minor and 19+, gamble 3NT with the unbid suits stopped;
    // otherwise force with a jump to four of the minor.
    if (!_isMajor(mySuit)) ...[
      SaycRule(
        BidAction.noTrump(3),
        BidMeaning(
          description: "Long $myName suit and 19+ points, other suits stopped",
          totalPoints: const Range(low: 19),
          suitLengths: {mySuit: const Range(low: 6)},
        ),
        ignoreInfo: true,
        // A notrump hand: no singleton or void outside the long minor
        // (a 6-5 with two singletons belongs in a suit).
        require: (h) =>
            h.count(mySuit) >= 6 &&
            h.totalPoints >= 19 &&
            h.stopsAllBut({mySuit, partnerSuit}) &&
            Suit.values
                .where((su) => su != mySuit)
                .every((su) => h.count(su) >= 2),
      ),
      SaycRule(
        BidAction.contract(4, mySuit),
        BidMeaning(
          description: "Game-forcing rebid: 6+ $myName, 19+ points",
          totalPoints: const Range(low: 19),
          suitLengths: {mySuit: const Range(low: 6)},
        ),
        ignoreInfo: true,
        // A one-suiter: with four cards in another suit, the jump shift (a
        // lower suit, or a higher one biddable at the one level) or the
        // reverse (a higher one at the two level) below shows both suits
        // and keeps 3NT available.
        require: (h) =>
            h.count(mySuit) >= 6 &&
            h.totalPoints >= 19 &&
            !Suit.values.any((x) =>
                x != mySuit &&
                x != partnerSuit &&
                h.count(x) >= 4 &&
                (_strainOrder(x) < _strainOrder(mySuit)
                    ? cheapestLevel(x, response) + 1 <= 3
                    : cheapestLevel(x, response) <= 2)),
      ),
    ],
    SaycRule(
      BidAction.contract(cheapestLevel(mySuit, response) + 1, mySuit),
      BidMeaning(
        description: "6+ $myName, extra values",
        totalPoints: const Range(low: 16, high: 18),
        suitLengths: {mySuit: const Range(low: 6)},
      ),
      ignoreInfo: true,
      require: (h) => h.count(mySuit) >= 6 && h.totalPoints <= 18,
    ),
  ]);
  // Jump shifts: 18+, lower-ranking suits, or a higher one biddable at the
  // one level (jumping to the two level; a higher suit at the two level
  // would be a reverse instead).
  for (final s in Suit.values) {
    if (s == mySuit ||
        s == partnerSuit ||
        (_strainOrder(s) > _strainOrder(mySuit) &&
            cheapestLevel(s, response) != 1)) {
      continue;
    }
    final jumpLevel = cheapestLevel(s, response) + 1;
    if (jumpLevel > 3) continue;
    rules.add(SaycRule(
      BidAction.contract(jumpLevel, s),
      BidMeaning(
        description: "Jump shift: 4+ ${_suitNames[s]}, 18+ points",
        totalPoints: const Range(low: 18),
        suitLengths: {s: const Range(low: 4)},
      ),
      ignoreInfo: true,
      require: (h) =>
          h.totalPoints >= 18 &&
          _secondSuitChoice(h, mySuit, {mySuit, partnerSuit}, response) == s,
    ));
  }
  for (final s in Suit.values) {
    if (s == mySuit || s == partnerSuit) continue;
    final level = cheapestLevel(s, response);
    // A second suit at the three level (only after a two-level response)
    // forces the auction higher, so it shows extra strength.
    if (level > 3 || (level == 3 && response.count < 2)) continue;
    final isReverse = level >= 2 && _strainOrder(s) > _strainOrder(mySuit);
    final highLevel = level >= 3;
    // Without a jump shift available in this suit, the simple second suit
    // has no upper limit.
    final hasJumpShift = _strainOrder(s) < _strainOrder(mySuit) &&
        cheapestLevel(s, response) + 1 <= 3;
    rules.add(SaycRule(
      BidAction.contract(level, s),
      BidMeaning(
        description: "Second suit: 4+ ${_suitNames[s]}"
            "${isReverse ? ', reverse showing extra strength' : highLevel ? ', extra strength at the three level' : ''}",
        totalPoints: isReverse
            ? const Range(low: 17)
            : highLevel
                ? const Range(low: 15)
                : hasJumpShift
                    ? const Range(low: 12, high: 17)
                    : const Range(low: 12),
        suitLengths: {s: const Range(low: 4)},
      ),
      ignoreInfo: true,
      require: (h) =>
          (!highLevel || h.totalPoints >= (isReverse ? 17 : 15)) &&
          _secondSuitChoice(h, mySuit, {mySuit, partnerSuit}, response) == s,
    ));
  }
  if (released) {
    // RHO's bid over the response released opener from the obligation to
    // rebid (after an overcall, partner's new suit still forces): with a
    // minimum and nothing descriptive, pass.
    rules.add(SaycRule(
      BidAction.pass(),
      BidMeaning(
          description: "Minimum opening with nothing to add over their bid",
          totalPoints: const Range(high: 15)),
      ignoreInfo: true,
      require: (h) => h.totalPoints <= 15,
    ));
  }
  rules.add(SaycRule(
    BidAction.contract(cheapestLevel(mySuit, response), mySuit),
    BidMeaning(
      description: "Suit rebid, minimum with no better option",
      totalPoints: const Range(low: 12),
      suitLengths: {mySuit: Range(low: _isMajor(mySuit) ? 5 : 3)},
    ),
    ignoreInfo: true,
  ));
  return rules;
}

// ---------------------------------------------------------------------------
// Responder's rebid (fourth call of the auction)
// ---------------------------------------------------------------------------

List<SaycRule>? responderRebidRules(
    BidAction opening, BidAction response, BidAction rebid,
    {bool contested = false}) {
  final base = _responderRebidRulesBase(opening, response, rebid,
      contested: contested);
  if (base == null) return null;
  var rules = base;
  final openBid =
      opening.bidOrNull;
  final respBid =
      response.bidOrNull;
  final rebidBid = rebid.bidOrNull;

  // Wherever responder would choose 3NT as the game (or 6NT as the slam),
  // prefer, on the same values as that notrump rule:
  final alternatives = <SaycRule Function(SaycRule nt, int level)>[];
  // - its own self-sufficient major (seven cards, or six with AKQ);
  final ownMajor = respBid?.trump;
  if (ownMajor != null && _isMajor(ownMajor)) {
    alternatives.add((nt, level) => SaycRule(
          BidAction.contract(level, ownMajor),
          BidMeaning(
            description: "${level == 6 ? 'Slam' : 'Game'} in our "
                "self-sufficient ${_suitNames[ownMajor]}",
            hcp: nt.meaning.hcp,
            totalPoints: nt.meaning.totalPoints,
            suitLengths: {ownMajor: const Range(low: 6)},
          ),
          ignoreInfo: true,
          require: (h) =>
              (h.count(ownMajor) >= 7 ||
                  (h.count(ownMajor) == 6 &&
                      h.topHonorCount(ownMajor) == 3)) &&
              nt.matches(h),
        ));
  }
  // - opener's major, promised five, with three-card support;
  final openMajor = openBid?.trump;
  if (openBid != null &&
      openBid.count == 1 &&
      openMajor != null &&
      _isMajor(openMajor)) {
    alternatives.add((nt, level) => SaycRule(
          BidAction.contract(level, openMajor),
          BidMeaning(
            description: "${level == 6 ? 'Slam' : 'Game'} in the known "
                "${_suitNames[openMajor]} fit: 3+ support",
            hcp: nt.meaning.hcp,
            totalPoints: nt.meaning.totalPoints,
            suitLengths: {openMajor: const Range(low: 3)},
          ),
          ignoreInfo: true,
          require: (h) => h.count(openMajor) >= 3 && nt.matches(h),
        ));
  }
  final majorAlternatives = alternatives.length;
  // - five of our minor once opener has raised it, with a singleton or
  //   void in a suit our side hasn't bid (3NT would rely on partner
  //   stopping it). Measured against requiring a void: over 20000 deals
  //   the singleton version reached 5m 15 times (5m alone made 5, 3NT
  //   alone 2, both 6) and scored slightly better against par.
  final minor = respBid?.trump;
  if (minor != null &&
      !_isMajor(minor) &&
      rebidBid?.trump == minor &&
      rebidBid!.count < 5) {
    final ourSuits = {openBid?.trump, minor};
    const shortMax = 1;
    alternatives.add((nt, level) => SaycRule(
          BidAction.contract(level == 4 ? 5 : level, minor),
          BidMeaning(
            description: "Game in our ${_suitNames[minor]} fit: "
                "singleton or void in an unbid suit",
            hcp: nt.meaning.hcp,
            totalPoints: nt.meaning.totalPoints,
          ),
          ignoreInfo: true,
          require: (h) =>
              Suit.values.any(
                  (x) => !ourSuits.contains(x) && h.count(x) <= shortMax) &&
              nt.matches(h),
        ));
  }
  // Slam values opposite a one-level opening and a natural suit rebid:
  // 19+ HCP makes about 33 combined opposite a typical minimum rebid, so
  // 6NT stands where responder would bid 3NT (4NT here would be Blackwood,
  // not quantitative). The alternatives below turn it into six of a known
  // major fit. Over 20000 deals 19 scored best of 19-22 against par short
  // of thresholds (18) that lean on double-dummy declarer play.
  if (!contested &&
      openBid != null &&
      openBid.count == 1 &&
      openBid.trump != null &&
      rebidBid != null &&
      rebidBid.trump != null &&
      rebidBid.count <= 3 &&
      !rules.any((r) => r.action == BidAction.noTrump(6))) {
    final i = rules.indexWhere((r) => r.action == BidAction.noTrump(3));
    if (i >= 0) {
      rules = [
        ...rules.take(i),
        SaycRule(
          BidAction.noTrump(6),
          BidMeaning(
              description: "Slam: 33+ combined HCP opposite the opening",
              hcp: const Range(low: 19)),
          ignoreInfo: true,
          require: (h) => h.hcp >= 19,
        ),
        ...rules.skip(i),
      ];
    }
  }
  if (alternatives.isEmpty) return rules;
  final out = [
    for (final r in rules) ...[
      if (r.action == BidAction.noTrump(3))
        for (final alt in alternatives) alt(r, 4),
      // At the slam level only the major fits apply (the minor-suit
      // shortness rule is about game).
      if (r.action == BidAction.noTrump(6))
        for (final alt in alternatives.take(majorAlternatives)) alt(r, 6),
      r,
    ],
  ];
  // Once the auction is past 3NT (no 3NT rule can stand), the
  // self-sufficient major still plays game on its own values, ahead of
  // passing.
  if (ownMajor != null &&
      _isMajor(ownMajor) &&
      rebidBid != null &&
      cheapestLevel(null, rebidBid) > 3) {
    final passAt = out.indexWhere((r) => r.action == BidAction.pass());
    final game = alternatives.first(
        SaycRule(
            BidAction.noTrump(3),
            BidMeaning(
                description: "13+ total points",
                totalPoints: const Range(low: 13)),
            ignoreInfo: true,
            require: (h) => h.totalPoints >= 13),
        4);
    out.insert(passAt < 0 ? out.length : passAt, game);
  }
  return out;
}

List<SaycRule>? _responderRebidRulesBase(
    BidAction opening, BidAction response, BidAction rebid,
    {bool contested = false}) {
  if (!rebid.isBid) return null;
  if (opening == BidAction.noTrump(1)) {
    return _responderRebidAfter1ntRules(response, rebid);
  }
  if (opening == BidAction.noTrump(2)) {
    if (response == BidAction.contract(4, Suit.clubs)) {
      return gerberContinuationRules(rebid);
    }
    if (response == BidAction.noTrump(4)) {
      return _passOnly("Respecting partner's decision");
    }
    final rebidBid = rebid.bid;
    if (response == BidAction.contract(3, Suit.clubs)) {
      // Stayman continuation: everything is game-going over 2NT.
      final rules = <SaycRule>[];
      if (rebidBid.trump != null && _isMajor(rebidBid.trump!)) {
        final major = rebidBid.trump!;
        rules.addAll([
          // A fit and 33+ combined opposite 20-21: bid the slam (no two
          // aces can be missing), as after a 1NT opening.
          SaycRule(
            BidAction.contract(6, major),
            BidMeaning(
              description: "Slam in ${_suitNames[major]}: 13+ HCP with the fit",
              hcp: const Range(low: 13),
              suitLengths: {major: const Range(low: 4)},
            ),
            ignoreInfo: true,
            require: (h) => h.count(major) >= 4 && h.hcp >= 13,
          ),
          SaycRule(
            BidAction.contract(4, major),
            BidMeaning(
              description: "Raise to game: 4 ${_suitNames[major]}",
              suitLengths: {major: const Range(low: 4)},
            ),
            ignoreInfo: true,
            require: (h) => h.count(major) >= 4,
          ),
        ]);
      }
      rules.addAll([
        SaycRule(
          BidAction.noTrump(6),
          BidMeaning(
              description: "Slam: 13+ opposite the 2NT opening",
              hcp: const Range(low: 13)),
          ignoreInfo: true,
          require: (h) => h.hcp >= 13,
        ),
        SaycRule(
          BidAction.noTrump(4),
          BidMeaning(
              description: "Quantitative: invites 6NT, no fit",
              hcp: const Range(low: 11, high: 12)),
        ),
        SaycRule(
          BidAction.noTrump(3),
          BidMeaning(
              description: "To play, no major-suit fit",
              hcp: const Range(low: 5, high: 10)),
          ignoreInfo: true,
        ),
      ]);
      return rules;
    }
    final transferTargets = {
      BidAction.contract(3, Suit.diamonds): Suit.hearts,
      BidAction.contract(3, Suit.hearts): Suit.spades,
    };
    if (transferTargets.containsKey(response)) {
      final major = transferTargets[response]!;
      final name = _suitNames[major]!;
      return [
        // The suit rung counts total points: with six trumps opposite a
        // 2NT opening the fit is known, so length points count toward game.
        SaycRule(
          BidAction.contract(4, major),
          BidMeaning(
            description: "To play: 6+ $name, game values",
            totalPoints: const Range(low: 5),
            suitLengths: {major: const Range(low: 6)},
          ),
          ignoreInfo: true,
          require: (h) =>
              h.count(major) >= 6 && h.totalPoints >= 5 && h.hcp <= 10,
        ),
        SaycRule(
          BidAction.pass(),
          BidMeaning(
              description: "Signing off after the transfer",
              hcp: const Range(high: 4)),
        ),
        SaycRule(
          BidAction.noTrump(6),
          BidMeaning(
            description: "Slam: 13+ with 5+ $name",
            hcp: const Range(low: 13),
            suitLengths: {major: const Range(low: 5)},
          ),
          ignoreInfo: true,
          require: (h) => h.hcp >= 13,
        ),
        SaycRule(
          BidAction.noTrump(4),
          BidMeaning(
            description: "Quantitative: invites slam with 5+ $name",
            hcp: const Range(low: 11, high: 12),
            suitLengths: {major: const Range(low: 5)},
          ),
          ignoreInfo: true,
          require: (h) => h.hcp >= 11,
        ),
        SaycRule(
          BidAction.noTrump(3),
          BidMeaning(
            description:
                "Choice of games: exactly 5 $name, opener corrects with a fit",
            hcp: const Range(low: 5, high: 10),
            suitLengths: {major: const Range(low: 5, high: 5)},
          ),
          ignoreInfo: true,
        ),
      ];
    }
    return null;
  }
  if (opening == BidAction.contract(2, Suit.clubs)) {
    return _responderRebidAfter2cRules(response, rebid);
  }
  if (opening.isOneLevelSuitBid) {
    return _responderRebidAfterSuitRules(
        opening.bid, response, rebid.bid,
        contested: contested);
  }
  if (opening.isSuitBid &&
      opening.bid.count == 2 &&
      opening.bid.trump != Suit.clubs) {
    return _responderRebidAfterWeakTwoRules(
        opening.bid, response, rebid.bid);
  }
  return null;
}

/// Responder's continuation after a forcing new suit (RONF) over partner's
/// weak two: opener has raised with support or rebid the preempt suit.
List<SaycRule>? _responderRebidAfterWeakTwoRules(
    ContractBid opening, BidAction response, ContractBid rebid) {
  final oSuit = opening.trump!;
  final respBid =
      response.bidOrNull;
  if (respBid == null || respBid.trump == null || respBid.trump == oSuit) {
    return null;
  }
  final mySuit = respBid.trump!;
  final myGameLevel = _gameLevel(mySuit);
  if (rebid.trump == mySuit) {
    // Opener raised the forcing suit: the eight-card fit is found.
    if (rebid.count >= myGameLevel) {
      return _passOnly("Game reached opposite the raise");
    }
    return [
      SaycRule(
        BidAction.contract(myGameLevel, mySuit),
        BidMeaning(
            description: "Bidding game opposite the raise",
            totalPoints: const Range(low: 17)),
        ignoreInfo: true,
        require: (h) => h.totalPoints >= 17,
      ),
      SaycRule(
        BidAction.pass(),
        BidMeaning(
            description: "Minimum for the forcing bid; stopping here",
            totalPoints: const Range(low: 15, high: 16)),
        ignoreInfo: true,
      ),
    ];
  }
  if (rebid.trump == oSuit) {
    // No fit: play in our own long suit if we have one, else in the
    // preempt suit.
    final level = cheapestLevel(mySuit, rebid);
    return [
      if (level <= myGameLevel)
        SaycRule(
          BidAction.contract(level, mySuit),
          BidMeaning(
            description: "Rebidding a self-sufficient 6+ card suit",
            suitLengths: {mySuit: const Range(low: 6)},
          ),
          ignoreInfo: true,
          require: (h) => h.count(mySuit) >= 6,
        ),
      SaycRule(
        BidAction.pass(),
        BidMeaning(description: "No fit; settling for the preempt suit"),
        ignoreInfo: true,
      ),
    ];
  }
  return null;
}

List<SaycRule>? _responderRebidAfter1ntRules(
    BidAction response, BidAction rebid,
    {int hcpShift = 0}) {
  // Systems on over a 1NT overcall reuse these rules; opposite the lighter
  // balancing 1NT (11-16) all strength thresholds rise by `hcpShift`.
  final int s = hcpShift;
  if (response == BidAction.contract(4, Suit.clubs)) {
    return gerberContinuationRules(rebid);
  }
  final rebidBid = rebid.bid;
  if (response == BidAction.contract(2, Suit.clubs)) {
    // Stayman.
    final rules = <SaycRule>[];
    if (rebidBid.trump != null && _isMajor(rebidBid.trump!)) {
      final major = rebidBid.trump!;
      final name = _suitNames[major]!;
      rules.addAll([
        SaycRule(
          BidAction.contract(3, major),
          BidMeaning(
            description:
                "Invitational raise: 4 $name, ${8 + s}-${9 + s} HCP",
            hcp: Range(low: 8 + s, high: 9 + s),
            suitLengths: {major: const Range(low: 4)},
          ),
          ignoreInfo: true,
          require: (h) => h.count(major) >= 4 && h.hcp <= 9 + s,
        ),
        // A fit and 33+ combined: no two aces can be missing (they're
        // eight points), so bid the slam.
        SaycRule(
          BidAction.contract(6, major),
          BidMeaning(
            description: "Slam in $name: ${18 + s}+ HCP with the fit",
            hcp: Range(low: 18 + s),
            suitLengths: {major: const Range(low: 4)},
          ),
          ignoreInfo: true,
          require: (h) => h.count(major) >= 4 && h.hcp >= 18 + s,
        ),
        SaycRule(
          BidAction.contract(4, major),
          BidMeaning(
            description: "Raise to game: 4 $name",
            hcp: Range(low: 10 + s),
            suitLengths: {major: const Range(low: 4)},
          ),
          ignoreInfo: true,
          // The invitational raise above catches invitational hands in
          // normal auctions, but an abnormal rebid can make it illegal.
          require: (h) => h.count(major) >= 4 && h.hcp >= 10 + s,
        ),
      ]);
    }
    rules.addAll([
      SaycRule(
        BidAction.noTrump(2),
        BidMeaning(
            description: "Inviting 3NT, no major-suit fit",
            hcp: Range(low: 8 + s, high: 9 + s)),
        ignoreInfo: true,
        require: (h) => h.hcp <= 9 + s,
      ),
      SaycRule(
        BidAction.noTrump(6),
        BidMeaning(
            description: "Slam: ${18 + s}+ opposite the notrump",
            hcp: Range(low: 18 + s)),
        ignoreInfo: true,
        require: (h) => h.hcp >= 18 + s,
      ),
      SaycRule(
        BidAction.noTrump(4),
        BidMeaning(
            description: "Quantitative: invites 6NT, no fit",
            hcp: Range(low: 16 + s, high: 17 + s)),
        ignoreInfo: true,
        require: (h) => h.hcp >= 16 + s,
      ),
      SaycRule(
        BidAction.noTrump(3),
        BidMeaning(
            description: "To play, no major-suit fit",
            hcp: Range(low: 10 + s, high: 15 + s)),
        ignoreInfo: true,
        // The invitational rungs below 3NT catch invitational hands in
        // normal auctions, but an abnormal rebid can make them illegal.
        require: (h) => h.hcp >= 10 + s,
      ),
    ]);
    return rules;
  }
  final transferTargets = {
    BidAction.contract(2, Suit.diamonds): Suit.hearts,
    BidAction.contract(2, Suit.hearts): Suit.spades,
  };
  if (transferTargets.containsKey(response)) {
    final major = transferTargets[response]!;
    final name = _suitNames[major]!;
    // With six or more trumps the fit is known, so length points count:
    // the suit rungs below use total points where the notrump rungs stay
    // in HCP. They sit ahead of the signoff so a shapely 7-HCP hand still
    // invites or bids game.
    return [
      SaycRule(
        BidAction.contract(3, major),
        BidMeaning(
          description:
              "Inviting game: 6+ $name, ${8 + s}-${9 + s} total points",
          totalPoints: Range(low: 8 + s, high: 9 + s),
          suitLengths: {major: const Range(low: 6)},
        ),
      ),
      SaycRule(
        BidAction.contract(4, major),
        BidMeaning(
          description: "To play: 6+ $name, game values",
          totalPoints: Range(low: 10 + s),
          suitLengths: {major: const Range(low: 6)},
        ),
        ignoreInfo: true,
        require: (h) =>
            h.count(major) >= 6 &&
            h.totalPoints >= 10 + s &&
            h.hcp <= 15 + s,
      ),
      SaycRule(
        BidAction.pass(),
        BidMeaning(
            description: "Signing off after the transfer",
            hcp: Range(high: 7 + s)),
      ),
      SaycRule(
        BidAction.noTrump(2),
        BidMeaning(
          description: "Inviting game: exactly 5 $name, ${8 + s}-${9 + s} HCP",
          hcp: Range(low: 8 + s, high: 9 + s),
          suitLengths: {major: const Range(low: 5, high: 5)},
        ),
      ),
      SaycRule(
        BidAction.noTrump(6),
        BidMeaning(
          description: "Slam: ${18 + s}+ with 5+ $name",
          hcp: Range(low: 18 + s),
          suitLengths: {major: const Range(low: 5)},
        ),
        ignoreInfo: true,
        require: (h) => h.hcp >= 18 + s,
      ),
      SaycRule(
        BidAction.noTrump(4),
        BidMeaning(
          description: "Quantitative: invites slam with 5+ $name",
          hcp: Range(low: 16 + s, high: 17 + s),
          suitLengths: {major: const Range(low: 5)},
        ),
        ignoreInfo: true,
        require: (h) => h.hcp >= 16 + s,
      ),
      SaycRule(
        BidAction.noTrump(3),
        BidMeaning(
          description:
              "Choice of games: exactly 5 $name, opener corrects with a fit",
          hcp: Range(low: 10 + s, high: 15 + s),
          suitLengths: {major: const Range(low: 5, high: 5)},
        ),
        ignoreInfo: true,
        // The invitational rungs above catch invitational hands in normal
        // auctions, but interference can make them illegal.
        require: (h) => h.hcp >= 10 + s,
      ),
    ];
  }
  if (rebid == BidAction.noTrump(3)) {
    return _passOnly("Respecting partner's signoff");
  }
  return null;
}

List<SaycRule>? _responderRebidAfter2cRules(
    BidAction response, BidAction rebid) {
  final positiveRules = _rebidAfter2cPositiveRules(response, rebid);
  if (positiveRules != null) return positiveRules;
  if (response != BidAction.contract(2, Suit.diamonds)) return null;
  final rebidBid = rebid.bid;
  if (rebid == BidAction.noTrump(2)) {
    // 22-24 balanced; simplified (no Stayman/transfers here yet).
    return [
      SaycRule(
        BidAction.noTrump(6),
        BidMeaning(
            description: "Slam: 33+ combined HCP opposite 22-24",
            hcp: const Range(low: 11)),
        ignoreInfo: true,
        require: (h) => h.hcp >= 11,
      ),
      SaycRule(
        BidAction.noTrump(4),
        BidMeaning(
            description: "Quantitative: invites 6NT opposite 22-24",
            hcp: const Range(low: 9, high: 10)),
        ignoreInfo: true,
        require: (h) => h.hcp >= 9,
      ),
      SaycRule(
        BidAction.noTrump(3),
        BidMeaning(description: "To play", hcp: const Range(low: 3)),
      ),
      SaycRule(
        BidAction.pass(),
        BidMeaning(
            description: "Bust hand, no game", hcp: const Range(high: 2)),
      ),
    ];
  }
  if (rebid == BidAction.noTrump(4)) {
    // 28-30 balanced.
    return [
      SaycRule(
        BidAction.noTrump(6),
        BidMeaning(
            description: "Raising to slam opposite 28-30",
            hcp: const Range(low: 5)),
      ),
      SaycRule(
        BidAction.pass(),
        BidMeaning(
            description: "Nothing useful for slam", hcp: const Range(high: 4)),
      ),
    ];
  }
  if (rebidBid.trump != null && _isMajor(rebidBid.trump!)) {
    final major = rebidBid.trump!;
    final name = _suitNames[major]!;
    return [
      // The slower raise is the stronger one, so opener can look for slam.
      SaycRule(
        BidAction.contract(rebidBid.count + 1, major),
        BidMeaning(
          description: "Positive raise: 3+ $name, 7+ points",
          totalPoints: const Range(low: 7),
          suitLengths: {major: const Range(low: 3)},
        ),
        ignoreInfo: true,
        require: (h) =>
            rebidBid.count + 1 < 4 &&
            h.count(major) >= 3 &&
            h.totalPoints >= 7,
      ),
      SaycRule(
        BidAction.contract(4, major),
        BidMeaning(
          description: "Weak raise to game: 3+ $name",
          suitLengths: {major: const Range(low: 3)},
        ),
      ),
      SaycRule(
        BidAction.noTrump(rebidBid.count == 2 ? 2 : 3),
        BidMeaning(
          description: "No fit for $name; keeping the auction alive",
          suitLengths: {major: const Range(high: 2)},
        ),
      ),
    ];
  }
  if (rebidBid.trump != null) {
    return [
      SaycRule(
        BidAction.noTrump(3),
        BidMeaning(description: "Game in notrump over partner's minor"),
      )
    ];
  }
  if (rebid == BidAction.noTrump(3)) {
    // 25-27 balanced.
    return [
      SaycRule(
        BidAction.noTrump(6),
        BidMeaning(
            description: "Slam: 33+ combined HCP opposite 25-27",
            hcp: const Range(low: 8)),
        ignoreInfo: true,
        require: (h) => h.hcp >= 8,
      ),
      SaycRule(
        BidAction.noTrump(4),
        BidMeaning(
            description: "Quantitative: invites 6NT opposite 25-27",
            hcp: const Range(low: 5, high: 7)),
        ignoreInfo: true,
        require: (h) => h.hcp >= 5,
      ),
      SaycRule(
        BidAction.pass(),
        BidMeaning(
            description: "No slam interest opposite 25-27",
            hcp: const Range(high: 4)),
        ignoreInfo: true,
      ),
    ];
  }
  return null;
}

bool _is2cPositiveSuitResponse(ContractBid response) {
  final suit = response.trump;
  if (suit == null) return false;
  return response.count == (_isMajor(suit) ? 2 : 3);
}

/// Responder's continuation after a positive response to 2C. The auction is
/// game-forcing with 30+ combined points, so slam is always in the picture;
/// with real extras responder drives via Blackwood or 6NT rather than a
/// quantitative raise (which opener's tables would read as an ace-ask).
List<SaycRule>? _rebidAfter2cPositiveRules(
    BidAction response, BidAction rebid) {
  final rebidBid = rebid.bid;
  final noFitGame = cheapestLevel(null, rebidBid) <= 3
      ? SaycRule(
          BidAction.noTrump(3),
          BidMeaning(description: "No fit: playing game in notrump"),
          ignoreInfo: true,
        )
      : SaycRule(
          BidAction.contract(5, rebidBid.trump ?? Suit.clubs),
          BidMeaning(description: "Playing game in partner's suit"),
          ignoreInfo: true,
        );
  if (response == BidAction.noTrump(2)) {
    if (rebid == BidAction.noTrump(3)) {
      return [
        SaycRule(
          BidAction.noTrump(6),
          BidMeaning(
              description: "Slam: 33+ combined points",
              hcp: const Range(low: 11)),
        ),
        SaycRule(
          BidAction.pass(),
          BidMeaning(description: "No slam interest opposite 22-24"),
          ignoreInfo: true,
        ),
      ];
    }
    if (rebid == BidAction.noTrump(6)) {
      return _passOnly("Respecting partner's decision");
    }
    if (rebidBid.trump != null) {
      return [
        SaycRule(
          BidAction.noTrump(6),
          BidMeaning(
              description: "Slam: 33+ combined points opposite the 2C opener",
              hcp: const Range(low: 11)),
        ),
        if (_isMajor(rebidBid.trump!))
          SaycRule(
            BidAction.contract(4, rebidBid.trump!),
            BidMeaning(
              description:
                  "Raise to game: 3+ ${_suitNames[rebidBid.trump!]}",
              suitLengths: {rebidBid.trump!: const Range(low: 3)},
            ),
          ),
        noFitGame,
      ];
    }
    return null;
  }
  final respBid = response.contractBid;
  if (respBid == null ||
      respBid.trump == null ||
      !_is2cPositiveSuitResponse(respBid)) {
    return null;
  }
  final pSuit = respBid.trump!;
  if (rebidBid.trump == pSuit) {
    // Opener raised our suit: trump agreed and the values are known, so
    // check for aces with any extras and otherwise sign off in game.
    return [
      SaycRule(
        BidAction.noTrump(4),
        BidMeaning(
            description: "Blackwood: asking for aces",
            totalPoints: const Range(low: 10),
            artificial: true),
      ),
      SaycRule(
        BidAction.contract(_gameLevel(pSuit), pSuit),
        BidMeaning(
            description: "Minimum positive: signing off in game",
            totalPoints: const Range(low: 8, high: 9)),
        ignoreInfo: true,
      ),
    ];
  }
  if (rebidBid.trump == null) {
    // 2NT or 3NT: 22-24 balanced without a fit for our suit.
    return [
      SaycRule(
        BidAction.noTrump(6),
        BidMeaning(
            description: "Slam: 33+ combined points",
            hcp: const Range(low: 11)),
      ),
      rebidBid.count >= 3
          ? SaycRule(
              BidAction.pass(),
              BidMeaning(description: "No slam interest opposite 22-24"),
              ignoreInfo: true,
            )
          : SaycRule(
              BidAction.noTrump(3),
              BidMeaning(description: "No slam interest: playing game"),
              ignoreInfo: true,
            ),
    ];
  }
  // Opener showed a suit of his own.
  return [
    SaycRule(
      BidAction.noTrump(6),
      BidMeaning(
          description: "Slam: 33+ combined points opposite the 2C opener",
          hcp: const Range(low: 11)),
    ),
    if (_isMajor(rebidBid.trump!))
      SaycRule(
        BidAction.contract(4, rebidBid.trump!),
        BidMeaning(
          description: "Raise to game: 3+ ${_suitNames[rebidBid.trump!]}",
          suitLengths: {rebidBid.trump!: const Range(low: 3)},
        ),
      ),
    noFitGame,
  ];
}

List<SaycRule> _responderRebidAfterSuitRules(
    ContractBid opening, BidAction response, ContractBid rebid,
    {bool contested = false}) {
  final oSuit = opening.trump!;
  final oMajor = _isMajor(oSuit);
  final oName = _suitNames[oSuit]!;
  final oGame =
      oMajor ? BidAction.contract(4, oSuit) : BidAction.noTrump(3);
  final responseBid =
      response.bidOrNull;

  if (!contested &&
      responseBid != null &&
      _isSplinterResponse(opening, responseBid)) {
    if (rebid == ContractBid.noTrump(4)) return blackwoodAnswerRules();
    return _passOnly("Respecting partner's decision opposite the splinter");
  }

  if (!contested &&
      !oMajor &&
      response == BidAction.noTrump(2) &&
      rebid == ContractBid.noTrump(4)) {
    // Opener's 4NT over our 13-15 balanced 2NT is quantitative (18-19):
    // accept at the top of our range.
    return [
      SaycRule(
        BidAction.noTrump(6),
        BidMeaning(
            description: "Accepting the slam invitation",
            hcp: const Range(low: 14, high: 15)),
        ignoreInfo: true,
        require: (h) => h.hcp >= 14,
      ),
      SaycRule(
        BidAction.pass(),
        BidMeaning(
            description: "Declining the slam invitation",
            hcp: const Range(low: 13, high: 13)),
        ignoreInfo: true,
      ),
    ];
  }

  // Our response was a raise: opener either invited or signed off.
  if (responseBid != null && responseBid.trump == oSuit) {
    if (rebid == ContractBid.noTrump(4)) return blackwoodAnswerRules();
    if (rebid == ContractBid(3, oSuit) && responseBid.count == 2) {
      return [
        SaycRule(
          oGame,
          BidMeaning(
              description: "Accepting the game try, maximum raise",
              totalPoints: const Range(low: 8, high: 10)),
          ignoreInfo: true,
          require: (h) => h.totalPoints >= 8,
        ),
        SaycRule(
          BidAction.pass(),
          BidMeaning(
              description: "Declining the game try",
              totalPoints: const Range(low: 6, high: 7)),
          ignoreInfo: true,
        ),
      ];
    }
    return _passOnly("Respecting partner's signoff");
  }

  // Our response was 2NT: Jacoby over a major, natural over a minor.
  if (response == BidAction.noTrump(2)) {
    if (oMajor) {
      if (rebid == ContractBid.noTrump(4)) {
        // Opener went straight to Blackwood over the Jacoby raise.
        return blackwoodAnswerRules();
      }
      if (rebid == ContractBid(4, oSuit)) {
        return [
          SaycRule(
            BidAction.noTrump(4),
            BidMeaning(
                description: "Blackwood: asking for aces",
                totalPoints: const Range(low: 18),
                artificial: true),
          ),
          SaycRule(
            BidAction.pass(),
            BidMeaning(
                description: "Game reached; no slam interest",
                totalPoints: const Range(low: 13, high: 17)),
            ignoreInfo: true,
          ),
        ];
      }
      return [
        SaycRule(
          BidAction.noTrump(4),
          BidMeaning(
              description: "Blackwood: asking for aces",
              totalPoints: const Range(low: 16),
              artificial: true),
        ),
        SaycRule(
          BidAction.contract(4, oSuit),
          BidMeaning(
              description: "Returning to game",
              totalPoints: const Range(low: 13, high: 15)),
          ignoreInfo: true,
        ),
      ];
    }
    if (rebid == ContractBid.noTrump(3)) {
      return _passOnly("Respecting partner's signoff");
    }
    return [
      SaycRule(BidAction.noTrump(3),
          BidMeaning(description: "Offering 3NT with 13-15 balanced"))
    ];
  }

  // Our response was 1NT (6-9): keep it low.
  if (response == BidAction.noTrump(1)) {
    if (rebid.trump == oSuit) {
      if (rebid.count == 2) {
        return [
          SaycRule(
            BidAction.pass(),
            BidMeaning(
                description: "Nothing more to say",
                totalPoints: const Range(low: 6, high: 9)),
          )
        ];
      }
      if (rebid.count == 3) {
        return [
          // Opener's jump showed six: a singleton is enough for game in
          // the suit, but with a void accept in notrump.
          if (oMajor)
            SaycRule(
              BidAction.noTrump(3),
              BidMeaning(
                  description: "Accepting the invitation: void in $oName",
                  totalPoints: const Range(low: 8, high: 9)),
              ignoreInfo: true,
              require: (h) => h.totalPoints >= 8 && h.count(oSuit) == 0,
            ),
          SaycRule(
            oGame,
            BidMeaning(
                description: "Accepting the invitation",
                totalPoints: const Range(low: 8, high: 9)),
            ignoreInfo: true,
            require: (h) => h.totalPoints >= 8,
          ),
          SaycRule(
            BidAction.pass(),
            BidMeaning(
                description: "Declining the invitation",
                totalPoints: const Range(low: 6, high: 7)),
            ignoreInfo: true,
          ),
        ];
      }
      if (!oMajor && rebid.count == 4) {
        // The double jump to four of the minor shows 19+ and forces to
        // game; we have no suit of our own after 1NT, so raise.
        return [
          SaycRule(
            BidAction.contract(5, oSuit),
            BidMeaning(
                description: "Raising the game-forcing rebid to game"),
            ignoreInfo: true,
          )
        ];
      }
      // Opener jumped to game (or beyond) himself.
      return _passOnly("Respecting partner's signoff");
    }
    if (rebid == ContractBid.noTrump(2)) {
      // 18-19.
      return [
        SaycRule(
          BidAction.noTrump(3),
          BidMeaning(
              // The top of the band covers the contested 1NT response,
              // which shows 6-10 rather than 6-9.
              description: "Raising to game", hcp: const Range(low: 7, high: 10)),
          ignoreInfo: true,
          require: (h) => h.hcp >= 7,
        ),
        SaycRule(
          BidAction.pass(),
          BidMeaning(
              description: "Minimum for the 1NT response",
              hcp: const Range(high: 6)),
          ignoreInfo: true,
        ),
      ];
    }
    if (rebid.trump != null) {
      final second = rebid.trump!;
      if (rebid.count > cheapestLevel(second, ContractBid.noTrump(1))) {
        // Jump shift after our 1NT: 18+, one-round force.
        final rules = <SaycRule>[];
        if (_isMajor(second)) {
          rules.add(SaycRule(
            BidAction.contract(4, second),
            BidMeaning(
              description:
                  "Game: fit for ${_suitNames[second]} opposite a jump shift",
              totalPoints: const Range(low: 6, high: 9),
              suitLengths: {second: const Range(low: 3)},
            ),
            ignoreInfo: true,
            // A 4-card fit raises with any 1NT response; 3 trumps need a
            // point beyond the bare minimum.
            require: (h) =>
                h.count(second) >= 4 ||
                (h.count(second) >= 3 && h.totalPoints >= 7),
          ));
        }
        if (cheapestLevel(null, rebid) <= 3) {
          rules.add(SaycRule(
            BidAction.noTrump(3),
            BidMeaning(
                description: "Game opposite a jump shift",
                totalPoints: const Range(low: 7, high: 9)),
            ignoreInfo: true,
            require: (h) => h.totalPoints >= 7,
          ));
        }
        rules.addAll([
          SaycRule(
            BidAction.contract(cheapestLevel(oSuit, rebid), oSuit),
            BidMeaning(
              description: "Minimum preference to $oName",
              totalPoints: const Range(low: 6, high: 6),
              suitLengths: {oSuit: const Range(low: 2)},
            ),
            ignoreInfo: true,
            // The stronger rungs above only exist below the four level, so
            // cap this to what it advertises.
            require: (h) => h.count(oSuit) >= 2 && h.totalPoints <= 6,
          ),
          // No fit and no tolerance: 3NT is the least bad forced call.
          if (cheapestLevel(null, rebid) <= 3)
            SaycRule(
              BidAction.noTrump(3),
              BidMeaning(
                  description:
                      "No fit for either suit opposite a jump shift"),
              ignoreInfo: true,
            )
          else
            SaycRule(
              BidAction.contract(cheapestLevel(oSuit, rebid), oSuit),
              BidMeaning(description: "Forced preference to $oName"),
              ignoreInfo: true,
            ),
        ]);
        return rules;
      }
      return [
        SaycRule(
          BidAction.contract(cheapestLevel(oSuit, rebid), oSuit),
          BidMeaning(
              description: "Preference to $oName, no extra values",
              totalPoints: const Range(low: 6, high: 10)),
          ignoreInfo: true,
          require: (h) => h.count(oSuit) >= h.count(second),
        ),
        SaycRule(
          BidAction.pass(),
          BidMeaning(
              description:
                  "Preferring ${_suitNames[second]}, no extra values",
              // 6-10: a free 1NT over an overcall can hold 10.
              totalPoints: const Range(low: 6, high: 10)),
          ignoreInfo: true,
        ),
      ];
    }
    return _passOnly("Nothing more to say");
  }

  if (responseBid == null || responseBid.trump == null) {
    // 3NT and higher notrump responses: partner decided.
    return _passOnly("Respecting partner's decision");
  }

  // Our response was a new suit.
  final mySuit = responseBid.trump!;
  final myName = _suitNames[mySuit]!;
  final myMajor = _isMajor(mySuit);
  final myGame =
      myMajor ? BidAction.contract(4, mySuit) : BidAction.noTrump(3);
  final myGameBid = myMajor ? ContractBid(4, mySuit) : ContractBid.noTrump(3);

  if (rebid.trump == mySuit) {
    // Opener raised us.
    final gameIsLegal = myGameBid.isHigherThan(rebid);
    if (rebid.count == responseBid.count + 1) {
      if (!gameIsLegal) {
        return _passOnly("Partner has bid game; nothing to add");
      }
      if (responseBid.count == 2) {
        return [
          blackwoodAskRule(mySuit, 13),
          SaycRule(
            myGame,
            BidMeaning(
                description: "Going on to game",
                totalPoints: const Range(low: 12)),
          ),
          SaycRule(
            BidAction.pass(),
            BidMeaning(
                description: "Minimum two-over-one",
                totalPoints: const Range(low: 10, high: 11)),
            ignoreInfo: true,
          ),
        ];
      }
      if (responseBid.count >= 3) {
        return [
          blackwoodAskRule(mySuit, 13),
          SaycRule(
            myGame,
            BidMeaning(
                description: "Going on to game",
                totalPoints: const Range(low: 12)),
          ),
          SaycRule(BidAction.pass(),
              BidMeaning(description: "Nothing more to say")),
        ];
      }
      final invite = myMajor
          ? BidAction.contract(responseBid.count + 2, mySuit)
          : BidAction.noTrump(2);
      return [
        SaycRule(
          BidAction.pass(),
          BidMeaning(
              description: "Minimum response",
              totalPoints: const Range(low: 6, high: 10)),
          ignoreInfo: true,
          require: (h) => h.totalPoints <= 10,
        ),
        SaycRule(
          invite,
          BidMeaning(
              description: "Inviting game",
              totalPoints: const Range(low: 11, high: 12)),
          ignoreInfo: true,
          require: (h) => h.totalPoints <= 12,
        ),
        blackwoodAskRule(mySuit, 13),
        SaycRule(
          myGame,
          BidMeaning(
              description: "Bidding game", totalPoints: const Range(low: 13)),
          ignoreInfo: true,
        ),
      ];
    }
    if (rebid.count == responseBid.count + 2) {
      // Jump raise, 16-18.
      if (!gameIsLegal) {
        if (!myMajor && rebid.count == 4) {
          // A two-over-one already promised 10+, so eleven tricks need
          // real extras; with less, four of the minor is the spot.
          return [
            blackwoodAskRule(mySuit, 16),
            SaycRule(
              BidAction.contract(5, mySuit),
              BidMeaning(
                  description: "Accepting the invitation",
                  totalPoints: const Range(low: 12)),
            ),
            SaycRule(
                BidAction.pass(),
                BidMeaning(description: "Declining the invitation"),
                ignoreInfo: true),
          ];
        }
        return [
          blackwoodAskRule(mySuit, 16),
          ..._passOnly("Partner has bid game; nothing to add"),
        ];
      }
      return [
        blackwoodAskRule(mySuit, 16),
        SaycRule(
          myGame,
          BidMeaning(
              description: "Accepting the invitation",
              totalPoints: const Range(low: 8)),
        ),
        SaycRule(
          BidAction.pass(),
          BidMeaning(
              description: "Declining the invitation",
              totalPoints: const Range(low: 6, high: 7)),
          ignoreInfo: true,
        ),
      ];
    }
    // A raise straight to game shows 19+.
    return [
      blackwoodAskRule(mySuit, 19, extra: 1),
      ..._passOnly("Respecting partner's signoff"),
    ];
  }

  if (rebid.trump == null) {
    if (rebid.count == 3 && responseBid.count == 1 && !oMajor) {
      // 3NT over a one-level response to a minor: 19+ with the long minor.
      return [
        SaycRule(
          BidAction.noTrump(6),
          BidMeaning(
              description: "Slam: 33+ combined opposite the 19+ notrump",
              hcp: const Range(low: 14)),
          ignoreInfo: true,
          require: (h) => h.hcp >= 14,
        ),
        SaycRule(
          BidAction.noTrump(4),
          BidMeaning(
              description: "Quantitative: invites 6NT opposite 19+",
              hcp: const Range(low: 12, high: 13)),
          ignoreInfo: true,
          require: (h) => h.hcp >= 12,
        ),
        ..._passOnly("Respecting partner's game decision"),
      ];
    }
    if (rebid.count == 3 && responseBid.count == 2) {
      // 3NT after a two-over-one shows 18-19 balanced: quantitative.
      return [
        SaycRule(
          BidAction.noTrump(6),
          BidMeaning(
              description: "Slam: 33+ combined HCP opposite 18-19",
              hcp: const Range(low: 15)),
          ignoreInfo: true,
          require: (h) => h.hcp >= 15,
        ),
        SaycRule(
          BidAction.noTrump(4),
          BidMeaning(
              description: "Quantitative: invites 6NT opposite 18-19",
              hcp: const Range(low: 13, high: 14)),
          ignoreInfo: true,
          require: (h) => h.hcp >= 13,
        ),
        ..._passOnly("Respecting partner's game decision"),
      ];
    }
    if (rebid.count >= 3) {
      return _passOnly("Respecting partner's game decision");
    }
    if (rebid.count == responseBid.count) {
      // Cheapest notrump.
      if (responseBid.count == 2) {
        // 2NT after a two-over-one (12-14).
        return [
          SaycRule(
            BidAction.noTrump(6),
            BidMeaning(
                description: "Slam: 33+ combined HCP opposite 12-14",
                hcp: const Range(low: 21)),
            ignoreInfo: true,
            require: (h) => h.hcp >= 21,
          ),
          SaycRule(
            BidAction.noTrump(4),
            BidMeaning(
                description: "Quantitative: invites 6NT opposite 12-14",
                hcp: const Range(low: 19, high: 20)),
            ignoreInfo: true,
            require: (h) => h.hcp >= 19,
          ),
          SaycRule(
            BidAction.noTrump(3),
            BidMeaning(
                description: "Raising to game",
                totalPoints: const Range(low: 12)),
          ),
          SaycRule(
            BidAction.pass(),
            BidMeaning(
                description: "Minimum two-over-one",
                totalPoints: const Range(low: 10, high: 11)),
            ignoreInfo: true,
          ),
        ];
      }
      // 1NT rebid, 12-14. Slam values (33+ combined) bid 6NT; 19-20
      // invites with a quantitative 4NT. A long major plays slam itself
      // via the wrapper's alternatives.
      return [
        SaycRule(
          BidAction.noTrump(6),
          BidMeaning(
              description: "Slam: 33+ combined HCP opposite 12-14",
              hcp: const Range(low: 21)),
          ignoreInfo: true,
          require: (h) => h.hcp >= 21,
        ),
        SaycRule(
          BidAction.noTrump(4),
          BidMeaning(
              description: "Quantitative: invites 6NT opposite 12-14",
              hcp: const Range(low: 19, high: 20)),
          ignoreInfo: true,
          require: (h) => h.hcp >= 19,
        ),
        SaycRule(
          BidAction.contract(2, mySuit),
          BidMeaning(
            description: "Signoff: 6+ $myName",
            totalPoints: const Range(low: 6, high: 10),
            suitLengths: {mySuit: const Range(low: 6)},
          ),
          ignoreInfo: true,
          require: (h) =>
              myMajor && h.count(mySuit) >= 6 && h.totalPoints <= 10,
        ),
        SaycRule(
          BidAction.contract(3, mySuit),
          BidMeaning(
            description: "Inviting game with 6+ $myName",
            totalPoints: const Range(low: 11, high: 12),
            suitLengths: {mySuit: const Range(low: 6)},
          ),
          ignoreInfo: true,
          require: (h) =>
              myMajor && h.count(mySuit) >= 6 && h.totalPoints <= 12,
        ),
        SaycRule(
          BidAction.contract(4, mySuit),
          BidMeaning(
            description: "Game with 6+ $myName",
            totalPoints: const Range(low: 13),
            suitLengths: {mySuit: const Range(low: 6)},
          ),
          ignoreInfo: true,
          require: (h) => myMajor && h.count(mySuit) >= 6,
        ),
        SaycRule(
          BidAction.pass(),
          BidMeaning(
              description: "Nothing more to say",
              totalPoints: const Range(low: 6, high: 10)),
          ignoreInfo: true,
          require: (h) => h.totalPoints <= 10,
        ),
        SaycRule(
          BidAction.noTrump(2),
          BidMeaning(
              description: "Inviting game",
              totalPoints: const Range(low: 11, high: 12)),
          ignoreInfo: true,
          require: (h) => h.totalPoints <= 12,
        ),
        SaycRule(
          BidAction.noTrump(3),
          BidMeaning(
              description: "Bidding game", totalPoints: const Range(low: 13)),
          ignoreInfo: true,
        ),
      ];
    }
    // Jump to 2NT (18-19).
    return [
      SaycRule(
        BidAction.contract(4, mySuit),
        BidMeaning(
          description: "Game with 6+ $myName",
          suitLengths: {mySuit: const Range(low: 6)},
        ),
        ignoreInfo: true,
        require: (h) => myMajor && h.count(mySuit) >= 6,
      ),
      SaycRule(
        BidAction.noTrump(6),
        BidMeaning(
            description: "Slam: 33+ combined HCP opposite 18-19",
            hcp: const Range(low: 15)),
        ignoreInfo: true,
        require: (h) => h.hcp >= 15,
      ),
      SaycRule(
        BidAction.noTrump(4),
        BidMeaning(
            description: "Quantitative: invites 6NT opposite 18-19",
            hcp: const Range(low: 13, high: 14)),
        ignoreInfo: true,
        require: (h) => h.hcp >= 13,
      ),
      SaycRule(
          BidAction.noTrump(3), BidMeaning(description: "Raising to game")),
    ];
  }

  if (rebid.trump == oSuit) {
    // Opener rebid its own suit.
    if (rebid.count == cheapestLevel(oSuit, responseBid)) {
      // Minimum rebid.
      final rules = <SaycRule>[
        SaycRule(
          BidAction.contract(cheapestLevel(mySuit, rebid), mySuit),
          BidMeaning(
            description: "Signoff: 6+ $myName",
            totalPoints: const Range(low: 6, high: 10),
            suitLengths: {mySuit: const Range(low: 6)},
          ),
          ignoreInfo: true,
          require: (h) =>
              myMajor && h.count(mySuit) >= 6 && h.totalPoints <= 10,
        ),
        SaycRule(
          BidAction.pass(),
          BidMeaning(
              description: "Nothing more to say",
              totalPoints: const Range(low: 6, high: 10)),
          ignoreInfo: true,
          require: (h) => h.totalPoints <= 10,
        ),
      ];
      if (rebid.count + 1 < _gameLevel(oSuit)) {
        rules.add(SaycRule(
          BidAction.contract(rebid.count + 1, oSuit),
          BidMeaning(
            description: "Inviting game in $oName",
            totalPoints: const Range(low: 11, high: 12),
            suitLengths: {oSuit: const Range(low: 3)},
          ),
          ignoreInfo: true,
          require: (h) => h.totalPoints <= 12 && h.count(oSuit) >= 3,
        ));
      }
      if (cheapestLevel(null, rebid) <= 2) {
        rules.add(SaycRule(
          BidAction.noTrump(2),
          BidMeaning(
              description: "Inviting game",
              totalPoints: const Range(low: 11, high: 12)),
          ignoreInfo: true,
          require: (h) => h.totalPoints <= 12,
        ));
      }
      rules.addAll([
        SaycRule(
          BidAction.contract(4, oSuit),
          BidMeaning(
              description: "Bidding game", totalPoints: const Range(low: 13)),
          ignoreInfo: true,
          require: (h) =>
              oMajor &&
              rebid.count < 4 &&
              h.count(oSuit) >= 2 &&
              h.totalPoints >= 13,
        ),
        SaycRule(
          BidAction.noTrump(3),
          BidMeaning(
              description: "Bidding game", totalPoints: const Range(low: 13)),
          ignoreInfo: true,
          require: (h) =>
              h.totalPoints >= 13 && cheapestLevel(null, rebid) <= 3,
        ),
        SaycRule(
            BidAction.pass(),
            BidMeaning(
                description: "No convenient call; settling for a partscore"),
            ignoreInfo: true),
      ]);
      return rules;
    }
    // Jump rebid, 16-18; a jump to game shows a self-sufficient suit, 19+.
    if (rebid.count >= 4) {
      if (!oMajor && rebid.count == 4) {
        // Opener's double jump to four of the minor shows 19+ and forces
        // to game: bid our own self-sufficient major, else raise.
        return [
          SaycRule(
            BidAction.contract(4, mySuit),
            BidMeaning(
              description: "Game in our self-sufficient major over the forcing raise",
              suitLengths: {mySuit: const Range(low: 6)},
            ),
            ignoreInfo: true,
            require: (h) =>
                myMajor &&
                h.count(mySuit) >= 6 &&
                h.topHonorCount(mySuit) >= 2,
          ),
          blackwoodAskRule(oSuit, 19, minTrumps: 2),
          SaycRule(
            BidAction.contract(5, oSuit),
            BidMeaning(
                description: "Raising the game-forcing rebid to game"),
            ignoreInfo: true,
          ),
        ];
      }
      return [
        blackwoodAskRule(oSuit, 19, extra: 1),
        ..._passOnly("Respecting partner's game decision"),
      ];
    }
    return [
      blackwoodAskRule(oSuit, 16, minTrumps: 2),
      SaycRule(
        BidAction.contract(4, oSuit),
        BidMeaning(
            description: "Accepting the invitation",
            totalPoints: const Range(low: 8)),
        ignoreInfo: true,
        require: (h) =>
            h.totalPoints >= 8 && oMajor && h.count(oSuit) >= 2,
      ),
      // No fit for opener's suit but a self-sufficient major of our own.
      if (myMajor)
        SaycRule(
          BidAction.contract(4, mySuit),
          BidMeaning(
            description: "Game in our own $myName: 7+ cards",
            totalPoints: const Range(low: 8),
            suitLengths: {mySuit: const Range(low: 7)},
          ),
          ignoreInfo: true,
          require: (h) => h.totalPoints >= 8 && h.count(mySuit) >= 7,
        ),
      SaycRule(
        BidAction.noTrump(3),
        BidMeaning(
            description: "Accepting the invitation",
            totalPoints: const Range(low: 8)),
      ),
      SaycRule(
        BidAction.pass(),
        BidMeaning(
            description: "Declining the invitation",
            totalPoints: const Range(low: 6, high: 7)),
        ignoreInfo: true,
      ),
    ];
  }

  // Opener showed a second suit.
  final second = rebid.trump!;
  final sName = _suitNames[second]!;
  final isReverse =
      rebid.count >= 2 && _strainOrder(second) > _strainOrder(oSuit);
  final isJump = rebid.count > cheapestLevel(second, responseBid);
  if (isReverse || isJump || rebid.count >= 3) {
    // A reverse or jump shift shows 17+ and a three-level second suit
    // 15+: responder moves toward game with 8+ and otherwise retreats as
    // cheaply as possible.
    final rules = <SaycRule>[];
    if (!_isMajor(second) && cheapestLevel(second, rebid) <= 4) {
      // With support and shortness in opener's first suit, a minor fit
      // plays better than 3NT: raise to four, forcing.
      rules.add(SaycRule(
        BidAction.contract(4, second),
        BidMeaning(
          description: "Forcing raise: 4+ $sName, short in $oName",
          totalPoints: const Range(low: 10),
          suitLengths: {second: const Range(low: 4), oSuit: const Range(high: 1)},
        ),
        ignoreInfo: true,
        require: (h) =>
            h.count(second) >= 4 &&
            h.count(oSuit) <= 1 &&
            h.totalPoints >= 10,
      ));
    }
    if (_isMajor(second)) {
      rules.add(SaycRule(
        BidAction.contract(4, second),
        BidMeaning(
          description: "Raise to game: 4+ $sName opposite a strong rebid",
          totalPoints: Range(low: isJump ? 6 : 8),
          suitLengths: {second: const Range(low: 4)},
        ),
        ignoreInfo: true,
        // A jump shift is forcing to game, so any 4-card fit raises.
        require: (h) =>
            h.count(second) >= 4 && (isJump || h.totalPoints >= 8),
      ));
    }
    if (cheapestLevel(null, rebid) <= 3) {
      // Balanced with enough for 33 opposite the strong rebid (18+ for a
      // jump shift, 17+ for a reverse): bid the slam.
      final slamHcp = isJump ? 15 : 16;
      rules.add(SaycRule(
        BidAction.noTrump(6),
        BidMeaning(
            description: "Slam opposite a strong rebid: $slamHcp+ HCP, "
                "balanced",
            hcp: Range(low: slamHcp),
            balanced: true),
        ignoreInfo: true,
        require: (h) => h.isBalanced && h.hcp >= slamHcp,
      ));
      rules.add(SaycRule(
        BidAction.noTrump(3),
        BidMeaning(
            description: "Choosing game opposite a strong rebid",
            totalPoints: const Range(low: 8)),
        ignoreInfo: true,
        require: (h) => h.totalPoints >= 8,
      ));
    }
    rules.addAll([
      SaycRule(
        BidAction.contract(cheapestLevel(mySuit, rebid), mySuit),
        BidMeaning(
          description: "Minimum rebid of a 5+ card suit",
          totalPoints: const Range(low: 6, high: 7),
          suitLengths: {mySuit: const Range(low: 5)},
        ),
        ignoreInfo: true,
        require: (h) => h.count(mySuit) >= 5 && h.totalPoints <= 7,
      ),
      SaycRule(
        BidAction.contract(cheapestLevel(oSuit, rebid), oSuit),
        BidMeaning(
          description: "Minimum preference to $oName",
          totalPoints: const Range(low: 6, high: 7),
          suitLengths: {oSuit: const Range(low: 2)},
        ),
        ignoreInfo: true,
        require: (h) => h.totalPoints <= 7 && h.count(oSuit) >= 2,
      ),
      // The rebid is forcing, so with no fit and no tolerance retreat to
      // notrump rather than pass.
      SaycRule(
        BidAction.noTrump(cheapestLevel(null, rebid)),
        BidMeaning(
            description: "No fit for either suit opposite a strong rebid"),
        ignoreInfo: true,
      ),
    ]);
    return rules;
  }
  final rules = <SaycRule>[];
  if (_isMajor(second)) {
    rules.addAll([
      SaycRule(
        BidAction.contract(rebid.count + 1, second),
        BidMeaning(
          description: "Raise: 4+ $sName, minimum",
          totalPoints: const Range(low: 6, high: 9),
          suitLengths: {second: const Range(low: 4)},
        ),
      ),
      SaycRule(
        BidAction.contract(rebid.count + 2 > 4 ? 4 : rebid.count + 2, second),
        BidMeaning(
          description: "Jump raise: 4+ $sName, invitational",
          totalPoints: const Range(low: 10, high: 12),
          suitLengths: {second: const Range(low: 4)},
        ),
      ),
      SaycRule(
        BidAction.contract(4, second),
        BidMeaning(
          description: "Raise to game: 4+ $sName",
          totalPoints: const Range(low: 13),
          suitLengths: {second: const Range(low: 4)},
        ),
        ignoreInfo: true,
        require: (h) => h.count(second) >= 4,
      ),
    ]);
  }
  rules.add(SaycRule(
    BidAction.contract(cheapestLevel(mySuit, rebid), mySuit),
    BidMeaning(
      description: "Signoff: 6+ $myName",
      totalPoints: const Range(low: 6, high: 10),
      suitLengths: {mySuit: const Range(low: 6)},
    ),
    ignoreInfo: true,
    require: (h) =>
        myMajor && h.count(mySuit) >= 6 && h.totalPoints <= 10,
  ));
  if (rebid.count == 1) {
    rules.add(SaycRule(
      BidAction.noTrump(1),
      BidMeaning(
          description: "6-10, no fit for either suit",
          totalPoints: const Range(low: 6, high: 10)),
      ignoreInfo: true,
      require: (h) => h.totalPoints <= 10,
    ));
  } else {
    rules.addAll([
      SaycRule(
        BidAction.contract(cheapestLevel(oSuit, rebid), oSuit),
        BidMeaning(
            description: "Preference to $oName, no extra values",
            totalPoints: const Range(low: 6, high: 10)),
        ignoreInfo: true,
        require: (h) =>
            h.totalPoints <= 10 && h.count(oSuit) >= h.count(second),
      ),
      SaycRule(
        BidAction.pass(),
        BidMeaning(
            description: "Preferring $sName, no extra values",
            totalPoints: const Range(low: 6, high: 10)),
        ignoreInfo: true,
        require: (h) => h.totalPoints <= 10,
      ),
    ]);
  }
  if (cheapestLevel(null, rebid) <= 2) {
    rules.add(SaycRule(
      BidAction.noTrump(2),
      BidMeaning(
          description: "Inviting game",
          totalPoints: const Range(low: 11, high: 12)),
      ignoreInfo: true,
      require: (h) => h.totalPoints <= 12,
    ));
  }
  if (cheapestLevel(null, rebid) <= 3) {
    rules.add(SaycRule(
      BidAction.noTrump(3),
      BidMeaning(
          description: "Bidding game", totalPoints: const Range(low: 13)),
      ignoreInfo: true,
    ));
  }
  rules.add(SaycRule(
      BidAction.pass(), BidMeaning(description: "Nothing suitable"),
      ignoreInfo: true));
  return rules;
}

// ---------------------------------------------------------------------------
// Opener's third call (fifth call of the auction, uncontested)
// ---------------------------------------------------------------------------

List<SaycRule>? openerThirdCallRules(
    BidAction opening, BidAction response, BidAction rebid, BidAction r2) {
  if (!r2.isBid) return null;
  if (opening == BidAction.noTrump(1)) {
    return _oneNtOpenerThirdRules(response, rebid, r2);
  }
  if (opening == BidAction.noTrump(2)) {
    return _twoNtOpenerThirdRules(response, rebid, r2);
  }
  if (opening == BidAction.contract(2, Suit.clubs)) {
    if (r2 == BidAction.noTrump(4)) {
      // 4NT directly over our notrump rebid is quantitative; with a suit
      // in the picture it is Blackwood.
      if (rebid == BidAction.noTrump(2)) {
        // 22-24 shown: accept at the top.
        return [
          SaycRule(
            BidAction.noTrump(6),
            BidMeaning(
                description: "Accepting the slam invitation",
                hcp: const Range(low: 24, high: 24)),
          ),
          SaycRule(
            BidAction.pass(),
            BidMeaning(
                description: "Declining the slam invitation",
                hcp: const Range(low: 22, high: 23)),
          ),
        ];
      }
      if (rebid == BidAction.noTrump(3)) {
        // 25-27 shown: accept at the top.
        return [
          SaycRule(
            BidAction.noTrump(6),
            BidMeaning(
                description: "Accepting the slam invitation",
                hcp: const Range(low: 27, high: 27)),
          ),
          SaycRule(
            BidAction.pass(),
            BidMeaning(
                description: "Declining the slam invitation",
                hcp: const Range(low: 25, high: 26)),
          ),
        ];
      }
      return blackwoodAnswerRules();
    }
    if (r2 == BidAction.noTrump(2)) {
      // Responder denied a fit but the 2C auction is game-forcing.
      final rules = <SaycRule>[];
      final rebidBid =
          rebid.bidOrNull;
      if (rebidBid?.trump != null && _isMajor(rebidBid!.trump!)) {
        final major = rebidBid.trump!;
        rules.add(SaycRule(
          BidAction.contract(4, major),
          BidMeaning(
            description: "Insisting on game with a self-sufficient suit",
            suitLengths: {major: const Range(low: 6)},
          ),
          require: (h) => h.count(major) >= 6,
        ));
      }
      rules.add(SaycRule(
        BidAction.noTrump(3),
        BidMeaning(
            description: "Choosing game; the 2C auction is game-forcing"),
      ));
      return rules;
    }
    final respBid2c =
        response.bidOrNull;
    final positiveResponse = response == BidAction.noTrump(2) ||
        (respBid2c != null &&
            respBid2c.trump != null &&
            _is2cPositiveSuitResponse(respBid2c));
    final rebidBid2c =
        rebid.bidOrNull;
    if (response == BidAction.contract(2, Suit.diamonds) &&
        rebidBid2c?.trump != null &&
        _isMajor(rebidBid2c!.trump!) &&
        r2 == BidAction.contract(rebidBid2c.count + 1, rebidBid2c.trump!)) {
      // Responder's positive raise (7+): ask with slam values, else game.
      final major = rebidBid2c.trump!;
      return [
        blackwoodAskRule(major, 7),
        SaycRule(
          BidAction.contract(4, major),
          BidMeaning(
              description:
                  "Game in ${_suitNames[major]} opposite the positive raise"),
        ),
      ];
    }
    if (positiveResponse && r2 == BidAction.noTrump(3)) {
      // Responder's positive showed 8+ HCP; with 25+ of our own, 33+
      // combined is certain even opposite the minimum.
      return [
        SaycRule(
          BidAction.noTrump(6),
          BidMeaning(
              description: "Slam: 33+ combined points opposite the positive",
              hcp: const Range(low: 25)),
        ),
        SaycRule(
          BidAction.pass(),
          BidMeaning(description: "Responder has placed the contract"),
          ignoreInfo: true,
        ),
      ];
    }
    return _passOnly("Responder has placed the contract");
  }
  if (opening.isOneLevelSuitBid) {
    return _oneSuitOpenerThirdRules(
        opening.bid, response, rebid, r2.bid);
  }
  return _passOnly("Preemptive opener never bids again");
}

List<SaycRule> _twoNtOpenerThirdRules(
    BidAction response, BidAction rebid, BidAction r2) {
  final defaultRules = _passOnly("Responder has placed the contract");
  List<SaycRule> quantitative() => [
        SaycRule(
          BidAction.noTrump(6),
          BidMeaning(
              description: "Accepting the slam invitation",
              hcp: const Range(low: 21, high: 21)),
        ),
        SaycRule(
          BidAction.pass(),
          BidMeaning(
              description: "Declining the slam invitation",
              hcp: const Range(low: 20, high: 20)),
        ),
      ];

  if (response == BidAction.contract(3, Suit.clubs)) {
    // Stayman.
    if (r2 == BidAction.noTrump(4)) return quantitative();
    if (r2 == BidAction.noTrump(3) &&
        rebid == BidAction.contract(3, Suit.hearts)) {
      // Responder's major was spades; with four we belong there.
      return [
        SaycRule(
          BidAction.contract(4, Suit.spades),
          BidMeaning(
            description: "Correcting to the 4-4 spade fit",
            suitLengths: {Suit.spades: const Range(low: 4, high: 5)},
          ),
        ),
        SaycRule(
          BidAction.pass(),
          BidMeaning(
            description: "No spade fit; 3NT stands",
            suitLengths: {Suit.spades: const Range(high: 3)},
          ),
        ),
      ];
    }
    return defaultRules;
  }
  final transferTargets = {
    BidAction.contract(3, Suit.diamonds): Suit.hearts,
    BidAction.contract(3, Suit.hearts): Suit.spades,
  };
  if (transferTargets.containsKey(response)) {
    final major = transferTargets[response]!;
    if (r2 == BidAction.noTrump(3)) {
      // Choice of games with exactly five of the major.
      return [
        SaycRule(
          BidAction.contract(4, major),
          BidMeaning(
            description: "Choice of games: 3+ ${_suitNames[major]}",
            suitLengths: {major: const Range(low: 3, high: 5)},
          ),
        ),
        SaycRule(
          BidAction.pass(),
          BidMeaning(
            description: "Doubleton ${_suitNames[major]}; 3NT stands",
            suitLengths: {major: const Range(high: 2)},
          ),
        ),
      ];
    }
    if (r2 == BidAction.noTrump(4)) return quantitative();
    return defaultRules;
  }
  return defaultRules;
}

List<SaycRule> _oneNtOpenerThirdRules(
    BidAction response, BidAction rebid, BidAction r2) {
  final defaultRules = _passOnly("Responder has placed the contract");
  List<SaycRule> quantitative() => [
        SaycRule(
          BidAction.noTrump(6),
          BidMeaning(
              description: "Accepting the slam invitation",
              hcp: const Range(low: 17, high: 17)),
        ),
        SaycRule(
          BidAction.pass(),
          BidMeaning(
              description: "Declining the slam invitation",
              hcp: const Range(low: 15, high: 16)),
        ),
      ];

  if (response == BidAction.contract(2, Suit.clubs)) {
    // Stayman.
    if (r2 == BidAction.noTrump(4)) return quantitative();
    if (r2 == BidAction.noTrump(2)) {
      final rules = <SaycRule>[];
      if (rebid == BidAction.contract(2, Suit.hearts)) {
        // Responder's major was spades; with four we belong there.
        rules.add(SaycRule(
          BidAction.contract(4, Suit.spades),
          BidMeaning(
            description: "Maximum with four spades (responder's major)",
            hcp: const Range(low: 16, high: 17),
            suitLengths: {Suit.spades: const Range(low: 4, high: 5)},
          ),
        ));
      }
      rules.addAll([
        SaycRule(
          BidAction.noTrump(3),
          BidMeaning(
              description: "Accepting the invitation",
              hcp: const Range(low: 16, high: 17)),
        ),
        SaycRule(
          BidAction.pass(),
          BidMeaning(
              description: "Declining the invitation",
              hcp: const Range(low: 15, high: 15)),
        ),
      ]);
      return rules;
    }
    if (r2 == BidAction.noTrump(3)) {
      if (rebid == BidAction.contract(2, Suit.hearts)) {
        return [
          SaycRule(
            BidAction.contract(4, Suit.spades),
            BidMeaning(
              description: "Correcting to the 4-4 spade fit",
              suitLengths: {Suit.spades: const Range(low: 4, high: 5)},
            ),
          ),
          SaycRule(
            BidAction.pass(),
            BidMeaning(
              description: "No spade fit; 3NT stands",
              suitLengths: {Suit.spades: const Range(high: 3)},
            ),
          ),
        ];
      }
      return defaultRules;
    }
    if (r2.isBid &&
        r2.bid.count == 3 &&
        r2.bid.trump != null &&
        _isMajor(r2.bid.trump!) &&
        rebid.isBid &&
        r2.bid.trump == rebid.bid.trump) {
      // Invitational raise of our major.
      return [
        SaycRule(
          BidAction.contract(4, r2.bid.trump!),
          BidMeaning(
              description: "Accepting the invitation",
              hcp: const Range(low: 16, high: 17)),
        ),
        SaycRule(
          BidAction.pass(),
          BidMeaning(
              description: "Declining the invitation",
              hcp: const Range(low: 15, high: 15)),
        ),
      ];
    }
    return defaultRules;
  }
  final transferTargets = {
    BidAction.contract(2, Suit.diamonds): Suit.hearts,
    BidAction.contract(2, Suit.hearts): Suit.spades,
  };
  if (transferTargets.containsKey(response)) {
    final major = transferTargets[response]!;
    final name = _suitNames[major]!;
    if (r2 == BidAction.noTrump(2)) {
      // Invitation with exactly five of the major.
      return [
        SaycRule(
          BidAction.contract(4, major),
          BidMeaning(
            description: "Accepting with four $name: 9-card fit",
            hcp: const Range(low: 15, high: 17),
            suitLengths: {major: const Range(low: 4)},
          ),
        ),
        SaycRule(
          BidAction.contract(4, major),
          BidMeaning(
            description: "Maximum with 3 $name",
            hcp: const Range(low: 16, high: 17),
            suitLengths: {major: const Range(low: 3, high: 5)},
          ),
        ),
        SaycRule(
          BidAction.noTrump(3),
          BidMeaning(
              description: "Maximum, no fit",
              hcp: const Range(low: 16, high: 17)),
        ),
        SaycRule(
          BidAction.contract(3, major),
          BidMeaning(
            description: "Minimum, but 3 $name: the 5-3 fit plays better",
            hcp: const Range(low: 15, high: 15),
            suitLengths: {major: const Range(low: 3, high: 3)},
          ),
        ),
        SaycRule(
          BidAction.pass(),
          BidMeaning(
              description: "Minimum, no fit",
              hcp: const Range(low: 15, high: 15)),
        ),
      ];
    }
    if (r2 == BidAction.contract(3, major)) {
      return [
        SaycRule(
          BidAction.contract(4, major),
          BidMeaning(
              description: "Accepting the invitation",
              hcp: const Range(low: 16, high: 17)),
        ),
        SaycRule(
          BidAction.pass(),
          BidMeaning(
              description: "Declining the invitation",
              hcp: const Range(low: 15, high: 15)),
        ),
      ];
    }
    if (r2 == BidAction.noTrump(3)) {
      // Choice of games with exactly five of the major.
      return [
        SaycRule(
          BidAction.contract(4, major),
          BidMeaning(
            description: "Choice of games: 3+ $name",
            suitLengths: {major: const Range(low: 3, high: 5)},
          ),
        ),
        SaycRule(
          BidAction.pass(),
          BidMeaning(
            description: "Doubleton $name; 3NT stands",
            suitLengths: {major: const Range(high: 2)},
          ),
        ),
      ];
    }
    if (r2 == BidAction.noTrump(4)) return quantitative();
    return defaultRules;
  }
  return defaultRules;
}

List<SaycRule> _oneSuitOpenerThirdRules(
    ContractBid opening, BidAction response, BidAction rebid, ContractBid r2) {
  final oSuit = opening.trump!;
  final defaultRules = _passOnly("Responder has placed the contract");
  final rebidBid =
      rebid.bidOrNull;
  final responseBid =
      response.bidOrNull;
  if (rebidBid == null || responseBid == null) return defaultRules;

  // We asked Blackwood (e.g. over a splinter): place the contract.
  if (rebid == BidAction.noTrump(4) && r2.trump != null && r2.count == 5) {
    return blackwoodPlacementRules(BidAction.withBid(opening), response,
            rebid, BidAction.withBid(r2)) ??
        defaultRules;
  }

  // 4NT: quantitative over our notrump rebid, Blackwood otherwise.
  if (r2 == ContractBid.noTrump(4)) {
    if (rebidBid == ContractBid.noTrump(3) &&
        responseBid.count == 1 &&
        !_isMajor(oSuit)) {
      // Our 3NT showed 19+ with the long minor (counted with length);
      // partner's 4NT 12-13: accept with 21+.
      return [
        SaycRule(
          BidAction.noTrump(6),
          BidMeaning(
              description: "Accepting the slam invitation",
              totalPoints: const Range(low: 21)),
          ignoreInfo: true,
          require: (h) => h.totalPoints >= 21,
        ),
        SaycRule(
          BidAction.pass(),
          BidMeaning(
              description: "Declining the slam invitation",
              totalPoints: const Range(high: 20)),
          ignoreInfo: true,
        ),
      ];
    }
    if (rebidBid.trump == null) {
      if (rebidBid.count == responseBid.count) {
        // 12-14 shown.
        return [
          SaycRule(
            BidAction.noTrump(6),
            BidMeaning(
                description: "Accepting the slam invitation",
                hcp: const Range(low: 14, high: 14)),
          ),
          SaycRule(
            BidAction.pass(),
            BidMeaning(
                description: "Declining the slam invitation",
                hcp: const Range(low: 12, high: 13)),
          ),
        ];
      }
      // 18-19 shown.
      return [
        SaycRule(
          BidAction.noTrump(6),
          BidMeaning(
              description: "Accepting the slam invitation",
              hcp: const Range(low: 19, high: 19)),
        ),
        SaycRule(
          BidAction.pass(),
          BidMeaning(
              description: "Declining the slam invitation",
              hcp: const Range(low: 18, high: 18)),
        ),
      ];
    }
    return blackwoodAnswerRules();
  }

  List<SaycRule> inviteRules(
      BidAction accept, int threshold, Range shown, bool useHcp) {
    int value(HandAnalysis h) => useHcp ? h.hcp : h.totalPoints;
    final acceptRange = Range(low: threshold, high: shown.high);
    final declineRange = Range(low: shown.low, high: threshold - 1);
    return [
      SaycRule(
        accept,
        useHcp
            ? BidMeaning(
                description: "Accepting the invitation", hcp: acceptRange)
            : BidMeaning(
                description: "Accepting the invitation",
                totalPoints: acceptRange),
        ignoreInfo: true,
        require: (h) => value(h) >= threshold,
      ),
      SaycRule(
        BidAction.pass(),
        useHcp
            ? BidMeaning(
                description: "Declining the invitation", hcp: declineRange)
            : BidMeaning(
                description: "Declining the invitation",
                totalPoints: declineRange),
        ignoreInfo: true,
      ),
    ];
  }

  BidAction suitGame(Suit suit) {
    if (_isMajor(suit)) return BidAction.contract(4, suit);
    // Minor-suit game: prefer 3NT when still available over responder's
    // last call, otherwise five of the minor.
    if (cheapestLevel(null, r2) <= 3) return BidAction.noTrump(3);
    return BidAction.contract(5, suit);
  }

  if (rebidBid.trump == null && rebidBid.count == responseBid.count) {
    // 12-14 notrump rebid.
    if (r2 == ContractBid.noTrump(2)) {
      return inviteRules(
          BidAction.noTrump(3), 13, const Range(low: 12, high: 14), true);
    }
    if (r2.trump != null && r2.count == 3) {
      return inviteRules(
          suitGame(r2.trump!), 13, const Range(low: 12, high: 14), true);
    }
    return defaultRules;
  }
  if (rebidBid.trump == null) {
    // 18-19 jump: responder placed the contract.
    return defaultRules;
  }
  if (responseBid.trump != null && rebidBid.trump == responseBid.trump) {
    // We raised responder's suit — or, when the "response" was a raise of
    // our own opened suit, we re-raised, which shows 16-18 rather than a
    // single raise's 13-15.
    final single =
        rebidBid.count == responseBid.count + 1 && responseBid.trump != oSuit;
    // Opposite responder's invitation (11-12) the single raise accepts
    // even with a minimum: the known 4-4 or better fit and 24+ combined
    // make game a favorite. Measured over 20000 deals against declining
    // with 13 (+89 IMPs over 50 changed deals, non-vulnerable par).
    final threshold = single ? 13 : 17;
    final shown =
        single ? const Range(low: 12, high: 15) : const Range(low: 16, high: 18);
    final gameLevel = _gameLevel(responseBid.trump!);
    if (r2.trump == responseBid.trump &&
        r2.count == rebidBid.count + 1 &&
        r2.count < gameLevel) {
      return inviteRules(suitGame(responseBid.trump!), threshold, shown, false);
    }
    if (r2 == ContractBid.noTrump(2)) {
      return inviteRules(suitGame(responseBid.trump!), threshold, shown, false);
    }
    return defaultRules;
  }
  if (rebidBid.trump == oSuit) {
    // We rebid our own suit.
    final single = rebidBid.count == cheapestLevel(oSuit, responseBid);
    final threshold = single ? 14 : 17;
    // The cheapest rebid is unlimited when the hand had no better option.
    final shown =
        single ? const Range(low: 12) : const Range(low: 16, high: 18);
    final gameLevel = _gameLevel(oSuit);
    if (r2.trump == oSuit &&
        r2.count == rebidBid.count + 1 &&
        r2.count < gameLevel) {
      return inviteRules(suitGame(oSuit), threshold, shown, false);
    }
    if (r2 == ContractBid.noTrump(2)) {
      return inviteRules(BidAction.noTrump(3), threshold, shown, false);
    }
    return defaultRules;
  }
  // We showed a second suit (13-18, or 18+ for a jump shift).
  final second = rebidBid.trump!;
  final isJumpShift =
      rebidBid.count > cheapestLevel(second, responseBid);
  final r2BelowGame =
      r2.trump != null && r2.count < _gameLevel(r2.trump!);
  if (isJumpShift && r2BelowGame) {
    // Our jump shift forces to game; responder's minimum retreat can't end
    // the auction.
    if (r2.trump == oSuit || r2.trump == second) {
      return [
        SaycRule(
          suitGame(r2.trump!),
          BidMeaning(
              description: "Continuing to game: the jump shift is forcing"),
          ignoreInfo: true,
        )
      ];
    }
    // Responder retreated to their own suit.
    return [
      SaycRule(
        suitGame(r2.trump!),
        BidMeaning(
          description: "Raising responder's suit to game",
          suitLengths: {r2.trump!: const Range(low: 3)},
        ),
        ignoreInfo: true,
        require: (h) => h.count(r2.trump!) >= 3,
      ),
      if (cheapestLevel(null, r2) <= 3)
        SaycRule(
          BidAction.noTrump(3),
          BidMeaning(description: "Choosing game in notrump"),
          ignoreInfo: true,
        )
      else
        SaycRule(
          suitGame(oSuit),
          BidMeaning(description: "Choosing game in the original suit"),
          ignoreInfo: true,
        ),
    ];
  }
  if (r2 == ContractBid.noTrump(1)) {
    return [
      SaycRule(
        BidAction.noTrump(3),
        BidMeaning(
            description: "Bidding game opposite the notrump preference",
            totalPoints: const Range(low: 19)),
        ignoreInfo: true,
        require: (h) => h.totalPoints >= 19,
      ),
      SaycRule(
        BidAction.noTrump(2),
        BidMeaning(
            description: "Inviting game with extra values",
            totalPoints: const Range(low: 17, high: 18)),
        ignoreInfo: true,
        require: (h) => h.totalPoints >= 17,
      ),
      ...defaultRules,
    ];
  }
  if (r2 == ContractBid.noTrump(2)) {
    return inviteRules(
        BidAction.noTrump(3), 15, const Range(low: 12), false);
  }
  if (rebidBid.trump != null &&
      !_isMajor(rebidBid.trump!) &&
      r2.trump == rebidBid.trump &&
      r2.count == 4) {
    // Responder's forcing four-of-a-minor raise (10+, short in our suit).
    final minor = rebidBid.trump!;
    return [
      blackwoodAskRule(minor, 10),
      SaycRule(
        BidAction.contract(5, minor),
        BidMeaning(
            description:
                "Game in ${_suitNames[minor]} opposite the forcing raise"),
      ),
    ];
  }
  if (r2.trump == rebidBid.trump &&
      r2.count == rebidBid.count + 2 &&
      r2.count < _gameLevel(rebidBid.trump!)) {
    // Invitational jump raise of the second suit (10-12).
    return [
      blackwoodAskRule(rebidBid.trump!, 10),
      ...inviteRules(
          suitGame(rebidBid.trump!), 15, const Range(low: 12), false),
    ];
  }
  if (rebidBid.trump != null &&
      rebidBid.trump != oSuit &&
      r2.trump == oSuit &&
      r2.count == cheapestLevel(oSuit, rebidBid)) {
    // Responder gave simple preference to our first suit. After a strong
    // rebid (a reverse or jump shift, 17+) the preference shows a weak
    // hand but big hands must still bid on.
    final strong =
        rebidBid.count > cheapestLevel(rebidBid.trump!, responseBid) ||
            _strainOrder(rebidBid.trump!) > _strainOrder(oSuit);
    if (strong) {
      final game = _isMajor(oSuit) && r2.count < 4
          ? BidAction.contract(4, oSuit)
          : BidAction.noTrump(3);
      return [
        if (isLegalCall(game, [BidAction.withBid(r2)]))
          SaycRule(
            game,
            BidMeaning(
                description: "Bidding game opposite the preference",
                totalPoints: const Range(low: 20)),
            ignoreInfo: true,
            require: (h) => h.totalPoints >= 20,
          ),
        SaycRule(
          BidAction.pass(),
          BidMeaning(
              description: "Minimum for the strong rebid",
              totalPoints: const Range(high: 19)),
          ignoreInfo: true,
        ),
      ];
    }
  }
  return defaultRules;
}

// ---------------------------------------------------------------------------
// Competitive bidding: overcalls, takeout doubles, negative doubles, advances
// ---------------------------------------------------------------------------

Suit? _overcallSuitChoice(HandAnalysis hand, Set<Suit> excluded) {
  return bestSuit(
      hand,
      Suit.values
          .where((s) => !excluded.contains(s) && hand.count(s) >= 5));
}

/// Direct (or balancing) action after an opponent's opening bid.
/// How much lighter suit overcalls and takeout doubles are in the
/// balancing seat: the textbook "borrow a king". Scored for the balancing
/// side over 20000 self-play deals, 3 beat 0-2 (par scoring, which charges
/// the opponents' resulting misjudgments to the balancer, preferred 1).
const _balancingShift = 3;

List<SaycRule> directActionRules(ContractBid opening,
    {bool balancing = false}) {
  if (opening.trump == null) {
    // Simplified defense to their notrump: natural 2-level bid with a good
    // 6-card suit; no conventional defenses (Cappelletti/DONT) yet.
    final rules = <SaycRule>[];
    if (opening.count == 1) {
      // A double of 1NT is penalty-oriented: a hand at least as good as
      // their opening (partner pulls only when weak with a long suit).
      rules.add(SaycRule(
        BidAction.double(),
        BidMeaning(
          description: "Penalty double of 1NT: 15+ HCP",
          hcp: const Range(low: 15),
        ),
      ));
      for (final suit in Suit.values) {
        rules.add(SaycRule(
          BidAction.contract(2, suit),
          BidMeaning(
            description: "Natural overcall of 1NT: 6+ ${_suitNames[suit]}",
            hcp: const Range(low: 10, high: 15),
            suitLengths: {suit: const Range(low: 6)},
          ),
          require: (h) => h.longestSuit == suit,
        ));
      }
      if (!balancing) {
        // Preempt at the three level, below the natural overcall's range:
        // seven cards, or a good six (two of the top three honors). It
        // takes away their Stayman and transfers.
        for (final suit in Suit.values) {
          rules.add(SaycRule(
            BidAction.contract(3, suit),
            BidMeaning(
              description: "Preempt over 1NT: 7+ ${_suitNames[suit]} "
                  "(or a good 6), 5-9 HCP",
              hcp: const Range(low: 5, high: 9),
              suitLengths: {suit: const Range(low: 6)},
            ),
            ignoreInfo: true,
            require: (h) =>
                h.hcp >= 5 &&
                h.hcp <= 9 &&
                h.longestSuit == suit &&
                (h.count(suit) >= 7 ||
                    (h.count(suit) == 6 && h.topHonorCount(suit) >= 2)),
          ));
        }
      }
    }
    rules.add(SaycRule(
      BidAction.pass(),
      BidMeaning(description: "No suitable action over their notrump opening"),
    ));
    return rules;
  }

  final theirSuit = opening.trump!;
  final theirName = _suitNames[theirSuit]!;
  // In the balancing seat partner is marked with values (the opener's
  // partner passed), so suit overcalls and takeout doubles "borrow a king".
  final shift = balancing ? _balancingShift : 0;
  final rules = <SaycRule>[
    // A self-sufficient suit (eight or more headed by AKQ) with some
    // values outside takes ten tricks or close: bid game in it rather than
    // a simple overcall.
    for (final suit in Suit.values)
      if (suit != theirSuit &&
          cheapestLevel(suit, opening) <= _gameLevel(suit))
        SaycRule(
          BidAction.contract(_gameLevel(suit), suit),
          BidMeaning(
            description:
                "Game with a self-sufficient ${_suitNames[suit]} suit: "
                "8+ cards headed by AKQ, 15+ points",
            totalPoints: const Range(low: 15),
            suitLengths: {suit: const Range(low: 8)},
          ),
          ignoreInfo: true,
          require: (h) =>
              h.count(suit) >= 8 &&
              h.topHonorCount(suit) == 3 &&
              h.totalPoints >= 15,
        ),
  ];

  // 1NT (or 2NT over a weak two) overcall: 15-18 balanced with a stopper.
  // In the balancing (passout) seat a reopening 1NT is lighter, 11-16;
  // 17+ balanced doubles first instead.
  if (opening.count <= 2) {
    final lighter = balancing && opening.count == 1;
    rules.add(SaycRule(
      BidAction.noTrump(opening.count),
      BidMeaning(
        description: lighter
            ? "Balancing notrump: balanced with a $theirName stopper"
            : "Notrump overcall: balanced with a $theirName stopper",
        hcp: lighter
            ? const Range(low: 11, high: 16)
            : const Range(low: 15, high: 18),
        balanced: true,
      ),
      require: (h) => h.hasStopper(theirSuit),
    ));
  }
  // Michaels and the unusual 2NT (direct seat only).
  if (opening.count == 1 && !balancing) {
    rules.addAll(_twoSuitedOvercallRules(opening));
  }
  // Weak jump overcall over their one-level opening. In the balancing seat
  // a weak hand with a long suit just overcalls (lighter there).
  if (opening.count == 1 && !balancing) {
    for (final suit in Suit.values) {
      if (suit == theirSuit) continue;
      rules.add(SaycRule(
        BidAction.contract(cheapestLevel(suit, opening) + 1, suit),
        BidMeaning(
          description: "Weak jump overcall: 6+ ${_suitNames[suit]}, 5-9 HCP",
          hcp: const Range(low: 5, high: 9),
          suitLengths: {suit: const Range(low: 6)},
        ),
        require: (h) =>
            bestSuit(
                h,
                Suit.values.where(
                    (x) => x != theirSuit && h.count(x) >= 6)) ==
            suit,
      ));
    }
  }
  // Simple overcall in a 5+ card suit.
  for (final suit in Suit.values) {
    if (suit == theirSuit) continue;
    final level = cheapestLevel(suit, opening);
    bool isBest(HandAnalysis h) => _overcallSuitChoice(h, {theirSuit}) == suit;
    if (opening.count == 1) {
      if (level == 1) {
        rules.add(SaycRule(
          BidAction.contract(1, suit),
          BidMeaning(
            description: "Overcall: 5+ ${_suitNames[suit]}, ${8 - shift}-16 HCP",
            hcp: Range(low: 8 - shift, high: 16),
            suitLengths: {suit: const Range(low: 5)},
          ),
          require: isBest,
        ));
      } else if (level == 2) {
        rules.add(SaycRule(
          BidAction.contract(2, suit),
          BidMeaning(
            description:
                "Two-level overcall: 5+ ${_suitNames[suit]}, ${10 - shift}-16 HCP",
            hcp: Range(low: 10 - shift, high: 16),
            suitLengths: {suit: const Range(low: 5)},
          ),
          require: isBest,
        ));
      }
    } else if (level <= 3) {
      rules.add(SaycRule(
        BidAction.contract(level, suit),
        BidMeaning(
          description: balancing
              ? "Balancing overcall of their preempt: 5+ ${_suitNames[suit]}"
              : "Overcall of their preempt: 5+ ${_suitNames[suit]}, opening values",
          totalPoints: Range(low: 13 - shift),
          suitLengths: {suit: const Range(low: 5)},
        ),
        ignoreInfo: true,
        require: (h) =>
            h.totalPoints >= 13 - shift && h.hcp <= 17 && isBest(h),
      ));
    } else if (level == 4 && opening.count == 3) {
      // Over a three-level preempt a four-level overcall needs a good
      // six-card suit and more than opening values.
      rules.add(SaycRule(
        BidAction.contract(4, suit),
        BidMeaning(
          description: "Four-level overcall of their preempt: 6+ "
              "${_suitNames[suit]}, 16+ points",
          totalPoints: const Range(low: 16),
          suitLengths: {suit: const Range(low: 6)},
        ),
        ignoreInfo: true,
        require: (h) =>
            h.totalPoints >= 16 &&
            h.count(suit) >= 6 &&
            h.topHonorCount(suit) >= 2 &&
            isBest(h),
      ));
    }
  }

  if (opening.count >= 4) {
    // At the four level a double is optional/penalty-leaning; below that a
    // direct double is takeout, and trump-stack hands trap-pass instead
    // (converting partner's reopening double).
    rules.add(SaycRule(
      BidAction.double(),
      BidMeaning(
        description:
            "Optional double of their preempt: strong $theirName sitting over the bidder",
        totalPoints: const Range(low: 12),
        suitLengths: {theirSuit: const Range(low: 4)},
      ),
      require: (h) => h.suitHcp(theirSuit) >= 6,
    ));
  }
  rules.addAll([
    SaycRule(
      BidAction.double(),
      BidMeaning(
        description:
            "Takeout double: support for the unbid suits (or 17+ any shape)",
        totalPoints: Range(low: 13 - shift),
        artificial: true,
      ),
      ignoreInfo: true,
      require: (h) =>
          (h.totalPoints >= 13 - shift &&
              h.count(theirSuit) <= 2 &&
              Suit.values
                  .where((s) => s != theirSuit)
                  .every((s) => h.count(s) >= 3)) ||
          h.hcp >= 17,
    ),
    SaycRule(BidAction.pass(),
        BidMeaning(description: "No suitable action over their opening")),
  ]);
  return rules;
}

// ---------------------------------------------------------------------------
// Two-suited overcalls: Michaels cue bids and the unusual 2NT
// ---------------------------------------------------------------------------

/// The suits shown by a two-suited overcall.
class _TwoSuited {
  /// The suits named exactly (one for a Michaels cue of a major).
  final List<Suit> suits;

  /// A Michaels cue of a major also shows an unspecified minor.
  final bool unknownMinor;

  const _TwoSuited(this.suits, {this.unknownMinor = false});

  String get description => unknownMinor
      ? "5+ ${_suitNames[suits[0]]} and a 5+ minor"
      : "5+ ${_suitNames[suits[0]]} and 5+ ${_suitNames[suits[1]]}";

  /// Whether [h] has the shape: both suits 5+ (for an unknown minor,
  /// either minor).
  bool fits(HandAnalysis h) =>
      suits.every((s) => h.count(s) >= 5) &&
      (!unknownMinor ||
          h.count(Suit.clubs) >= 5 ||
          h.count(Suit.diamonds) >= 5);
}


/// HCP range of Michaels and the unusual 2NT. Stronger two-suiters double
/// first (17+ doubles with any shape).
const _twoSuitedHcp = Range(low: 8, high: 16);

/// What [call] shows if it's a two-suited direct overcall of [opening]: a
/// cue bid of their one-level suit (Michaels: both majors over a minor,
/// the other major and a minor over a major) or a jump to 2NT (unusual:
/// the two lowest unbid suits). Null for any other call or opening.
_TwoSuited? _twoSuitedShown(BidAction opening, BidAction call) {
  if (!opening.isOneLevelSuitBid || !call.isBid) return null;
  final theirSuit = opening.bid.trump!;
  if (call.bid == ContractBid(2, theirSuit)) {
    return _isMajor(theirSuit)
        ? _TwoSuited([theirSuit == Suit.hearts ? Suit.spades : Suit.hearts],
            unknownMinor: true)
        : const _TwoSuited([Suit.hearts, Suit.spades]);
  }
  if (call.bid == ContractBid.noTrump(2)) {
    final lowest = [Suit.clubs, Suit.diamonds, Suit.hearts]
        .where((s) => s != theirSuit)
        .take(2)
        .toList();
    return _TwoSuited(lowest);
  }
  return null;
}

/// Michaels and the unusual 2NT over their one-level suit opening.
List<SaycRule> _twoSuitedOvercallRules(ContractBid opening) {
  final open = BidAction.withBid(opening);
  return [
    for (final call in [
      BidAction.contract(2, opening.trump!),
      BidAction.noTrump(2),
    ])
      if (_twoSuitedShown(open, call) case final shown?)
        SaycRule(
          call,
          BidMeaning(
            description: "${call.bid.trump == null ? 'Unusual 2NT' : 'Michaels cue bid'}: "
                "${shown.description}",
            hcp: _twoSuitedHcp,
            suitLengths: {for (final s in shown.suits) s: const Range(low: 5)},
            artificial: true,
          ),
          require: shown.fits,
        ),
  ];
}

/// The better of the two-suited overcall's suits for [h] to play in:
/// the longer, ties going to a major, then the higher-ranking suit.
Suit _twoSuitedChoice(HandAnalysis h, List<Suit> suits) {
  int key(Suit s) => h.count(s) * 10 + (_isMajor(s) ? 5 : 0) + s.index;
  return suits.reduce((a, b) => key(a) >= key(b) ? a : b);
}

/// Advancing partner's Michaels or unusual 2NT; [over] is the last bid and
/// [free] is true when RHO bid over it (no obligation to bid).
List<SaycRule> _twoSuitedAdvanceRules(
    ContractBid theirOpening, _TwoSuited shown, ContractBid over,
    {required bool free}) {
  final theirSuit = theirOpening.trump!;
  final rules = <SaycRule>[];
  for (final suit in shown.suits) {
    final name = _suitNames[suit]!;
    final level = cheapestLevel(suit, over);
    final game = _gameLevel(suit);
    if (level > game) continue;
    // Opposite a 5-5 two-suiter a fit plays well: game in a major with 11+
    // and three trumps (9+ with four), in a minor with 13+ (11+); a jump
    // invitation when it lands below game, 8-10 for a major and 10-12 for a
    // minor (eleven tricks, and the jump is already at the four level).
    rules.add(SaycRule(
      BidAction.contract(game, suit),
      BidMeaning(
        description: "Game in $name opposite the two-suiter",
        totalPoints: Range(low: _isMajor(suit) ? 9 : 11),
        suitLengths: {suit: const Range(low: 3)},
      ),
      ignoreInfo: true,
      require: (h) =>
          _twoSuitedChoice(h, shown.suits) == suit &&
          ((h.count(suit) >= 3 && h.totalPoints >= (_isMajor(suit) ? 11 : 13)) ||
              (h.count(suit) >= 4 &&
                  h.totalPoints >= (_isMajor(suit) ? 9 : 11))),
    ));
    if (level + 1 < game) {
      rules.add(SaycRule(
        BidAction.contract(level + 1, suit),
        BidMeaning(
          description: "Invitational jump in $name: 3+ cards, "
              "${_isMajor(suit) ? '8-10' : '10-12'} points",
          totalPoints: _isMajor(suit)
              ? const Range(low: 8, high: 10)
              : const Range(low: 10, high: 12),
          suitLengths: {suit: const Range(low: 3)},
        ),
        ignoreInfo: true,
        require: (h) =>
            _twoSuitedChoice(h, shown.suits) == suit &&
            h.count(suit) >= 3 &&
            h.totalPoints >= (_isMajor(suit) ? 8 : 10) &&
            h.totalPoints <= (_isMajor(suit) ? 10 : 12),
      ));
    }
  }
  if (cheapestLevel(null, over) <= 3) {
    rules.add(SaycRule(
      BidAction.noTrump(3),
      BidMeaning(
        description: "3NT to play: 13+ HCP, ${_suitNames[theirSuit]} stopped",
        hcp: const Range(low: 13),
      ),
      ignoreInfo: true,
      require: (h) => h.hcp >= 13 && h.hasStopper(theirSuit),
    ));
  }
  final knownMajor = shown.unknownMinor ? shown.suits[0] : null;
  if (knownMajor != null && !free && over.count == 2 && over.trump != null) {
    // Without support for the known major, ask for the minor.
    rules.add(SaycRule(
      BidAction.noTrump(2),
      BidMeaning(
        description: "Asking for partner's minor: fewer than three "
            "${_suitNames[knownMajor]}",
        suitLengths: {knownMajor: const Range(high: 2)},
        artificial: true,
      ),
      ignoreInfo: true,
      require: (h) => h.count(knownMajor) <= 2,
    ));
  }
  // A long suit of our own with no fit for partner's.
  for (final suit in Suit.values) {
    if (suit == theirSuit || shown.suits.contains(suit)) continue;
    if (shown.unknownMinor && !_isMajor(suit)) continue;
    final level = cheapestLevel(suit, over);
    if (level > 3) continue;
    rules.add(SaycRule(
      BidAction.contract(level, suit),
      BidMeaning(
        description: "Natural: 6+ ${_suitNames[suit]}, no fit for "
            "partner's suits",
        suitLengths: {suit: const Range(low: 6)},
      ),
      ignoreInfo: true,
      require: (h) =>
          h.count(suit) >= 6 && shown.suits.every((s) => h.count(s) <= 2),
    ));
  }
  for (final suit in shown.suits) {
    final level = cheapestLevel(suit, over);
    if (level > _gameLevel(suit)) continue;
    // Competing freely follows the law of total tricks: three trumps (an
    // eight-card fit) to the three level, four to the four level.
    if (free && level > 4) continue;
    final needed = level >= 4 ? 4 : 3;
    rules.add(SaycRule(
      BidAction.contract(level, suit),
      BidMeaning(
        description: free
            ? "Competing in partner's ${_suitNames[suit]}: $needed+ cards"
            : "Preference: partner's ${_suitNames[suit]}",
        suitLengths: free ? {suit: Range(low: needed)} : const {},
      ),
      ignoreInfo: true,
      require: (h) =>
          _twoSuitedChoice(h, shown.suits) == suit &&
          (!free || h.count(suit) >= needed),
    ));
  }
  rules.add(SaycRule(
    BidAction.pass(),
    BidMeaning(
        description: free
            ? "No fit worth competing with"
            : "Passing partner's two-suiter (no better spot)"),
  ));
  return rules;
}

/// The advancer's call after asking for the Michaels bidder's minor and
/// hearing it ([minor]): game with a fit or their suit stopped.
List<SaycRule> _twoSuitedAskContinuationRules(
    ContractBid theirOpening, Suit minor, ContractBid over) {
  final theirSuit = theirOpening.trump!;
  return [
    if (cheapestLevel(null, over) <= 3)
      SaycRule(
        BidAction.noTrump(3),
        BidMeaning(
          description: "3NT: 12+ HCP, ${_suitNames[theirSuit]} stopped",
          hcp: const Range(low: 12),
        ),
        ignoreInfo: true,
        require: (h) => h.hcp >= 12 && h.hasStopper(theirSuit),
      ),
    if (cheapestLevel(minor, over) <= 5)
      SaycRule(
        BidAction.contract(5, minor),
        BidMeaning(
          description: "Game in ${_suitNames[minor]}: 4+ cards, 12+ points",
          totalPoints: const Range(low: 12),
          suitLengths: {minor: const Range(low: 4)},
        ),
        ignoreInfo: true,
        require: (h) => h.count(minor) >= 4 && h.totalPoints >= 12,
      ),
    SaycRule(BidAction.pass(),
        BidMeaning(description: "Playing partner's minor below game")),
  ];
}

/// The two-suited overcaller's rebid after partner's advance ([advance],
/// with [over] the last bid).
List<SaycRule> _twoSuitedRebidRules(
    _TwoSuited shown, ContractBid advance, ContractBid over) {
  if (advance == ContractBid.noTrump(2) && over == advance) {
    // Partner asked for the minor.
    return [
      for (final minor in [Suit.clubs, Suit.diamonds])
        SaycRule(
          BidAction.contract(3, minor),
          BidMeaning(
            description: "Showing the minor: 5+ ${_suitNames[minor]}",
            suitLengths: {minor: const Range(low: 5)},
          ),
          require: (h) =>
              h.count(minor) >= 5 &&
              (minor == Suit.diamonds || h.count(minor) >= h.count(Suit.diamonds)),
        ),
    ];
  }
  final suit = advance.trump;
  if (suit != null &&
      over == advance &&
      shown.suits.contains(suit) &&
      advance.count + 1 == _gameLevel(suit)) {
    // Partner's invitational jump: accept with the upper part of the
    // 8-16 range, more for five of a minor (eleven tricks).
    final accept = _isMajor(suit) ? 12 : 14;
    return [
      SaycRule(
        BidAction.contract(_gameLevel(suit), suit),
        BidMeaning(
          description: "Accepting the invitation: $accept+ HCP",
          hcp: Range(low: accept),
        ),
      ),
      _passOnly("Declining the invitation")[0],
    ];
  }
  return _passOnly("Two-suiter fully described");
}

/// Responder's call after partner's one-level suit opening and RHO's
/// two-suited overcall.
List<SaycRule> _twoSuitedInterferenceRules(
    ContractBid opening, _TwoSuited shown, ContractBid overcall) {
  final suit = opening.trump!;
  final name = _suitNames[suit]!;
  final level = cheapestLevel(suit, overcall);
  final major = _isMajor(suit);
  final minSupport = major ? 3 : 4;
  final theirs = {...shown.suits, suit};
  return [
    if (level <= _gameLevel(suit))
      SaycRule(
        BidAction.contract(_gameLevel(suit), suit),
        BidMeaning(
          description: "Game in $name over their two-suiter",
          totalPoints: const Range(low: 6),
          suitLengths: {suit: Range(low: minSupport)},
        ),
        ignoreInfo: true,
        require: (h) =>
            major &&
            h.count(suit) >= 3 &&
            (h.totalPoints >= 11 ||
                (h.totalPoints >= 6 && h.hasRaiseShape(suit))),
      ),
    if (cheapestLevel(null, overcall) <= 3)
      SaycRule(
        BidAction.noTrump(3),
        BidMeaning(
          description: "3NT: 13+ with their suits stopped",
          hcp: const Range(low: 13),
        ),
        ignoreInfo: true,
        require: (h) =>
            h.hcp >= 13 &&
            h.count(suit) < minSupport &&
            !shown.unknownMinor &&
            shown.suits.every(h.hasStopper),
      ),
    SaycRule(
      BidAction.double(),
      BidMeaning(
        description: "Values over their two-suiter: 10+ HCP, "
            "interested in penalizing",
        hcp: const Range(low: 10),
      ),
    ),
    if (level <= 3)
      SaycRule(
        BidAction.contract(level, suit),
        BidMeaning(
          description: "Raise over their two-suiter: $minSupport+ $name",
          totalPoints: const Range(low: 6, high: 12),
          suitLengths: {suit: Range(low: minSupport)},
        ),
      ),
    for (final s in Suit.values)
      if (!theirs.contains(s) &&
          !(shown.unknownMinor && !_isMajor(s)) &&
          cheapestLevel(s, overcall) <= 3)
        SaycRule(
          BidAction.contract(cheapestLevel(s, overcall), s),
          BidMeaning(
            description: "Natural: 6+ ${_suitNames[s]}",
            totalPoints: const Range(low: 6),
            suitLengths: {s: const Range(low: 6)},
          ),
          ignoreInfo: true,
          require: (h) => h.count(s) >= 6 && h.totalPoints >= 6,
        ),
    SaycRule(BidAction.pass(),
        BidMeaning(description: "Nothing to say over their two-suiter")),
  ];
}

/// After responder doubled their two-suiter and the advancer chose a
/// suit ([theirs]): the opener's call ([forcingPass] false), or the
/// doubler's after the opener's forcing pass. Our side has the balance of
/// strength, so their contract is doubled for penalties unless there's a
/// better game: the opener doubles with trump length, otherwise passes
/// (forcing), and the doubler then doubles with nothing better to do.
List<SaycRule> _twoSuitedPenaltyRules(ContractBid opening, _TwoSuited shown,
    ContractBid theirs, {required bool forcingPass}) {
  final mySuit = opening.trump!;
  final myName = _suitNames[mySuit]!;
  final trump = theirs.trump;
  final ntLevel = cheapestLevel(null, theirs);
  final suitLevel = cheapestLevel(mySuit, theirs);
  bool stoppers(HandAnalysis h) =>
      !shown.unknownMinor && shown.suits.every(h.hasStopper);
  return [
    if (trump != null && !forcingPass)
      SaycRule(
        BidAction.double(),
        BidMeaning(
          description: "Penalty double: 3+ ${_suitNames[trump]}",
          suitLengths: {trump: const Range(low: 3)},
        ),
      ),
    if (ntLevel <= 3)
      SaycRule(
        BidAction.noTrump(3),
        BidMeaning(
          description: "3NT with their suits stopped",
          hcp: Range(low: forcingPass ? 10 : 15),
        ),
        ignoreInfo: true,
        require: (h) => h.hcp >= (forcingPass ? 10 : 15) && stoppers(h),
      ),
    if (forcingPass && _isMajor(mySuit) && suitLevel <= 4)
      SaycRule(
        BidAction.contract(4, mySuit),
        BidMeaning(
          description: "Game in $myName: 3+ support",
          suitLengths: {mySuit: const Range(low: 3)},
        ),
        ignoreInfo: true,
        require: (h) => h.count(mySuit) >= 3 && h.totalPoints >= 12,
      ),
    if (!forcingPass && suitLevel <= 3)
      SaycRule(
        BidAction.contract(suitLevel, mySuit),
        BidMeaning(
          description: "Rebidding $myName: 6+ cards, no penalty double",
          suitLengths: {mySuit: const Range(low: 6)},
        ),
      ),
    forcingPass
        ? SaycRule(
            BidAction.double(),
            BidMeaning(
                description:
                    "Penalty double: the balance of strength, nothing better"),
          )
        : SaycRule(
            BidAction.pass(),
            BidMeaning(
              description: "Forcing pass: no trump length for a penalty double",
              suitLengths: {if (trump != null) trump: const Range(high: 2)},
            ),
          ),
  ];
}

SaycRule? _negativeDoubleRule(ContractBid opening, ContractBid overcall) {
  final unbid = [Suit.hearts, Suit.spades]
      .where((m) => m != opening.trump && m != overcall.trump)
      .toList();
  if (unbid.isEmpty) return null;
  final implied =
      unbid.map((m) => cheapestLevel(m, overcall)).reduce((a, b) => a < b ? a : b);
  final needed = switch (implied) { 1 => 6, 2 => 8, _ => 10 };
  if (unbid.length == 2) {
    return SaycRule(
      BidAction.double(),
      BidMeaning(
        description: "Negative double: 4+ cards in both majors",
        totalPoints: Range(low: needed),
        artificial: true,
        suitLengths: {
          Suit.hearts: const Range(low: 4),
          Suit.spades: const Range(low: 4),
        },
      ),
    );
  }
  final major = unbid[0];
  final level = cheapestLevel(major, overcall);
  return SaycRule(
    BidAction.double(),
    BidMeaning(
      description: "Negative double: 4+ ${_suitNames[major]}",
      totalPoints: Range(low: needed),
      artificial: true,
      suitLengths: {major: const Range(low: 4)},
    ),
    require: (h) {
      final length = h.count(major);
      if (level == 1 && length != 4) {
        return false; // with 5+ bid the suit at the one level instead
      }
      if (length >= 5 && h.totalPoints >= (level == 2 ? 10 : 12)) {
        return false; // strong enough to bid the suit freely
      }
      return true;
    },
  );
}

/// Opener's call after a strong one-major negative double: opener bid the
/// other major, and responder then showed its own four-card major
/// (forcing). Raise with three-card support, 3NT with their suit stopped,
/// otherwise game in the opened minor with length or the 4-3 major fit.
List<SaycRule> negativeDoubleMajorShownRules(
    ContractBid opening, ContractBid overcall, Suit responderMajor) {
  final oSuit = opening.trump!;
  final theirSuit = overcall.trump!;
  final name = _suitNames[responderMajor]!;
  return [
    SaycRule(
      BidAction.contract(4, responderMajor),
      BidMeaning(
        description: "Raising $name with three-card support",
        suitLengths: {responderMajor: const Range(low: 3)},
      ),
      ignoreInfo: true,
      require: (h) => h.count(responderMajor) >= 3,
    ),
    SaycRule(
      BidAction.noTrump(3),
      BidMeaning(
          description: "Game in notrump: ${_suitNames[theirSuit]} stopped"),
      ignoreInfo: true,
      require: (h) => h.hasStopper(theirSuit),
    ),
    if (!_isMajor(oSuit))
      SaycRule(
        BidAction.contract(5, oSuit),
        BidMeaning(
          description: "Game in ${_suitNames[oSuit]}: long suit, no stopper",
          suitLengths: {oSuit: const Range(low: 5)},
        ),
        ignoreInfo: true,
        require: (h) => h.count(oSuit) >= 5,
      ),
    SaycRule(
      BidAction.contract(4, responderMajor),
      BidMeaning(description: "Game in $name: no better spot"),
      ignoreInfo: true,
    ),
  ];
}

/// Responder's options after partner opens one of a suit and RHO overcalls.
List<SaycRule> interferenceResponseRules(
    ContractBid opening, ContractBid overcall) {
  if (overcall.trump == null) {
    return [
      SaycRule(
        BidAction.double(),
        BidMeaning(
            description: "Penalty double of the notrump overcall: 10+ HCP",
            hcp: const Range(low: 10)),
      ),
      SaycRule(
        BidAction.pass(),
        BidMeaning(
            description: "Nothing to say over the notrump overcall",
            hcp: const Range(high: 9)),
      ),
    ];
  }

  final suit = opening.trump!;
  final isMajor = _isMajor(suit);
  final name = _suitNames[suit]!;
  final minSupport = isMajor ? 3 : 4;
  final cheapest = cheapestLevel(suit, overcall);

  final raiseRules = <SaycRule>[];
  if (isMajor && cheapest <= 4) {
    // Preemptive raise to game: bid to the level of the fit at once. The
    // uncontested 5+ trump raise applies, and in competition four trumps
    // with a singleton or void qualify too; strong raises (13+) go through
    // the cue bid instead, so this covers everything below that.
    raiseRules.add(SaycRule(
      BidAction.contract(4, suit),
      BidMeaning(
        description:
            "Preemptive raise to game: 5+ $name (or 4 with a singleton or void), 6-12 points",
        totalPoints: const Range(low: 6, high: 12),
        suitLengths: {suit: const Range(low: 4)},
      ),
      ignoreInfo: true,
      require: (h) =>
          h.totalPoints >= 6 &&
          h.totalPoints <= 12 &&
          h.hasRaiseShape(suit),
    ));
  }
  if (cheapest == 2) {
    raiseRules.add(SaycRule(
      BidAction.contract(2, suit),
      BidMeaning(
        description:
            "Single raise in competition: $minSupport+ $name, 6-10 points",
        totalPoints: const Range(low: 6, high: 10),
        suitLengths: {suit: Range(low: minSupport)},
      ),
    ));
  }
  if (cheapest <= 3) {
    raiseRules.add(SaycRule(
      BidAction.contract(3, suit),
      BidMeaning(
        description:
            "Limit raise in competition: $minSupport+ $name, 11-12 points",
        totalPoints: const Range(low: 11, high: 12),
        suitLengths: {suit: Range(low: minSupport)},
      ),
    ));
  }
  if (cheapest == 3 && isMajor) {
    // Over a jump overcall, compete to the three level on the nine-card
    // fit even with a weak hand; this takes priority over a negative
    // double when holding four trumps.
    raiseRules.add(SaycRule(
      BidAction.contract(3, suit),
      BidMeaning(
        description:
            "Competitive raise over the jump overcall: 4+ $name, 6-10 points",
        totalPoints: const Range(low: 6, high: 10),
        suitLengths: {suit: const Range(low: 4)},
      ),
    ));
  }
  // Game-forcing raise: cue-bid their suit (any number of trumps). For
  // a major this is the normal route with 3-card support (the 5-3 fit is
  // preferred to 3NT) and ranks with the raises; for a minor it is the hand
  // with support but no stopper (with a stopper 3NT is bid directly) and
  // comes after the free bids, so a biddable major is shown first.
  final theirSuit = overcall.trump!;
  final cueLevel = cheapestLevel(theirSuit, overcall);
  final cueRule = cueLevel > 3
      ? null
      : SaycRule(
          BidAction.contract(cueLevel, theirSuit),
          BidMeaning(
            description:
                "Cue bid: $minSupport+ $name, 13+ points, game forcing",
            totalPoints: const Range(low: 13),
            suitLengths: {suit: Range(low: minSupport)},
            artificial: true,
          ),
          ignoreInfo: true,
          require: (h) =>
              h.count(suit) >= minSupport &&
              h.totalPoints >= 13 &&
              (isMajor || !h.hasStopper(theirSuit)),
        );
  if (isMajor && cueRule != null) raiseRules.add(cueRule);
  // A jump overcall that leaves no cue below game (e.g. 1H 3S or 1H 3C):
  // the game-forcing raise bids the game itself. A major with 3+ support
  // goes straight to four; a minor with 4+ support and no stopper bids four
  // of the minor, which opener raises with extras (see
  // [jumpOvercallRaiseRebidRules]).
  final noCueGameRaise = cueRule != null || cheapest > 4
      ? null
      : SaycRule(
          BidAction.contract(4, suit),
          BidMeaning(
            description: isMajor
                ? "Raise to game: 3+ $name, 13+ points (no cue bid available)"
                : "Raise to four $name: 4+ $name, 13+ points, no ${_suitNames[theirSuit]} stopper",
            totalPoints: const Range(low: 13),
            suitLengths: {suit: Range(low: minSupport)},
          ),
          ignoreInfo: true,
          require: (h) =>
              h.count(suit) >= minSupport &&
              h.totalPoints >= 13 &&
              (isMajor || !h.hasStopper(theirSuit)),
        );
  if (isMajor && noCueGameRaise != null) raiseRules.add(noCueGameRaise);
  final negDouble = _negativeDoubleRule(opening, overcall);

  final rules = <SaycRule>[
    SaycRule(
      BidAction.pass(),
      BidMeaning(
          description: "Too weak to act over the overcall",
          totalPoints: const Range(high: 5)),
    ),
  ];
  if (isMajor) {
    rules.addAll(raiseRules);
    if (negDouble != null) rules.add(negDouble);
  } else {
    if (negDouble != null) rules.add(negDouble);
    rules.addAll(raiseRules);
  }

  // Free bid of a new suit.
  Suit? freeBidChoice(HandAnalysis h) {
    final eligible = <Suit>[];
    for (final s in Suit.values) {
      if (s == opening.trump || s == overcall.trump) continue;
      final level = cheapestLevel(s, overcall);
      final length = h.count(s);
      if (level == 1 && length >= 4) {
        eligible.add(s);
      } else if (level == 2 && length >= 5 && h.totalPoints >= 10) {
        eligible.add(s);
      } else if (level == 3 && length >= 5 && h.totalPoints >= 12) {
        eligible.add(s);
      }
    }
    return eligible.isEmpty ? null : bestSuit(h, eligible);
  }

  for (final s in Suit.values) {
    if (s == opening.trump || s == overcall.trump) continue;
    final level = cheapestLevel(s, overcall);
    if (level > 3) continue;
    final (minLen, minPts) = switch (level) {
      1 => (4, 6),
      2 => (5, 10),
      _ => (5, 12),
    };
    rules.add(SaycRule(
      BidAction.contract(level, s),
      BidMeaning(
        description:
            "Free bid: $minLen+ ${_suitNames[s]}, $minPts+ points, forcing",
        totalPoints: Range(low: minPts),
        suitLengths: {s: Range(low: minLen)},
      ),
      ignoreInfo: true,
      require: (h) => freeBidChoice(h) == s,
    ));
  }
  if (!isMajor && cueRule != null) rules.add(cueRule);
  if (!isMajor && noCueGameRaise != null) rules.add(noCueGameRaise);

  // Notrump with a stopper in the overcalled suit.
  final overcallSuit = overcall.trump!;
  final ntLevel = cheapestLevel(null, overcall);
  if (ntLevel == 1) {
    rules.add(SaycRule(
      BidAction.noTrump(1),
      BidMeaning(
          description: "6-10 with a ${_suitNames[overcallSuit]} stopper",
          totalPoints: const Range(low: 6, high: 10)),
      require: (h) => h.hasStopper(overcallSuit),
    ));
  }
  if (ntLevel <= 2) {
    rules.add(SaycRule(
      BidAction.noTrump(2),
      BidMeaning(
          description:
              "Inviting game with a ${_suitNames[overcallSuit]} stopper",
          totalPoints: const Range(low: 11, high: 12)),
      require: (h) => h.hasStopper(overcallSuit),
    ));
  }
  if (ntLevel <= 3) {
    rules.add(SaycRule(
      BidAction.noTrump(3),
      BidMeaning(
          description:
              "Game values with a ${_suitNames[overcallSuit]} stopper",
          totalPoints: const Range(low: 13)),
      ignoreInfo: true,
      require: (h) => h.totalPoints >= 13 && h.hasStopper(overcallSuit),
    ));
  }
  // With both majors unbid the negative double normally shows both; a
  // hand with one four-card major and game values but no natural call
  // (no five-card suit, no stopper for notrump) doubles too, planning to
  // bid again.
  final unbidMajors = [Suit.hearts, Suit.spades]
      .where((m) => m != suit && m != overcallSuit)
      .toList();
  if (unbidMajors.length == 2 &&
      unbidMajors.every((m) => cheapestLevel(m, overcall) <= 2)) {
    rules.add(SaycRule(
      BidAction.double(),
      BidMeaning(
        description:
            "Negative double: one 4-card major, 13+ points, will bid again",
        totalPoints: const Range(low: 13),
        artificial: true,
      ),
      ignoreInfo: true,
      require: (h) =>
          h.totalPoints >= 13 && unbidMajors.any((m) => h.count(m) >= 4),
    ));
  }
  rules.add(SaycRule(BidAction.pass(),
      BidMeaning(description: "No suitable action over the overcall")));
  return rules;
}

/// Responder's options after partner opens and RHO makes a takeout double.
List<SaycRule>? rhoDoubleRules(BidAction opening) {
  final rules = <SaycRule>[];
  final openBid =
      opening.bidOrNull;
  if (openBid != null && openBid.trump != null && openBid.count == 1) {
    rules.add(SaycRule(
      BidAction.redouble(),
      BidMeaning(
        description: "Redouble: 10+ HCP, no fit, interested in penalizing",
        hcp: const Range(low: 10),
        suitLengths: {openBid.trump!: const Range(high: 2)},
      ),
    ));
  }
  // Otherwise systems on (simplified; no Jordan 2NT or preemptive raises).
  final responses = responseRules(opening);
  if (responses == null) return null;
  return rules + responses;
}

/// Advance partner's takeout double. `over` is the last bid in the auction;
/// when RHO passed the advance is forced. When RHO redoubled, all passes are
/// suppressed: even a worthless hand runs to a suit rather than offering to
/// defend a redoubled contract.
/// Advancing partner's penalty double of a 1NT opening. The double shows a
/// hand that expects to beat 1NT, so passing to defend is the default; only
/// a weak hand with a long suit pulls (it offers no defensive tricks and a
/// suit partscore rates better than defending with nothing). If the
/// opener's side runs to a suit ([runout] non-null), a double of that is
/// penalty too.
List<SaycRule> oneNtDoubleAdvanceRules(ContractBid? runout) {
  if (runout?.trump != null) {
    final theirSuit = runout!.trump!;
    return [
      SaycRule(
        BidAction.double(),
        BidMeaning(
          description:
              "Penalty double of the runout: 4+ ${_suitNames[theirSuit]}, 8+ HCP",
          hcp: const Range(low: 8),
          suitLengths: {theirSuit: const Range(low: 4)},
        ),
        ignoreInfo: true,
        require: (h) => h.hcp >= 8 && h.count(theirSuit) >= 4,
      ),
      SaycRule(
        BidAction.pass(),
        BidMeaning(description: "Nothing to say over the runout"),
      ),
    ];
  }
  return [
    for (final suit in Suit.values)
      SaycRule(
        BidAction.contract(2, suit),
        BidMeaning(
          description:
              "Pulling the penalty double: weak with 5+ ${_suitNames[suit]}",
          hcp: const Range(high: 4),
          suitLengths: {suit: const Range(low: 5)},
        ),
        ignoreInfo: true,
        require: (h) =>
            h.hcp <= 4 &&
            h.count(suit) >= 5 &&
            bestSuit(h, Suit.values.where((s) => h.count(s) >= 5)) == suit,
      ),
    SaycRule(
      BidAction.pass(),
      BidMeaning(description: "Leaving the penalty double in"),
    ),
  ];
}

List<SaycRule> advanceDoubleRules(
    ContractBid theirOpening, ContractBid over, bool forced,
    {bool redoubled = false}) {
  final theirSuit = theirOpening.trump;
  final excluded = <Suit>{
    if (theirSuit != null) theirSuit,
    if (over.trump != null) over.trump!,
  };

  Suit? best(HandAnalysis h) =>
      bestSuit(h, Suit.values.where((s) => !excluded.contains(s)));

  final rules = <SaycRule>[];
  if (forced && theirSuit != null) {
    // Converting the takeout double with strong trumps in their suit. Over
    // a four-level contract partner's double already carries the values,
    // so the trump tricks matter more than outside strength.
    final highLevel = over.count >= 4;
    final minHcp = highLevel ? 4 : 8;
    rules.add(SaycRule(
      BidAction.pass(),
      BidMeaning(
        description:
            "Penalty pass: converting the double with ${_suitNames[theirSuit]} tricks",
        hcp: Range(low: minHcp),
        suitLengths: {theirSuit: const Range(low: 4)},
      ),
      ignoreInfo: true,
      require: (h) =>
          h.hcp >= minHcp &&
          strongTrumpHolding(h, theirSuit, highLevel: highLevel),
    ));
    if (theirOpening == ContractBid(1, Suit.spades) &&
        over == ContractBid(4, Suit.spades)) {
      // After 1S-P-4S-X-P, bidding means the five level, usually in a poor
      // fit without a five-card suit. In self-play scored double dummy,
      // passing was slightly better with those hands (and much better if
      // they double us when we go down), and worse with a longer suit.
      // Over 4H, bidding 4S is cheap enough that it's better than passing.
      rules.add(SaycRule(
        BidAction.pass(),
        BidMeaning(
          description:
              "Leaving the double in: no five-card suit to bid at the five level",
          suitLengths: {
            for (final s in Suit.values)
              if (s != theirSuit) s: const Range(high: 4),
          },
        ),
      ));
    }
  }
  if (!forced && !redoubled) {
    rules.add(SaycRule(
      BidAction.pass(),
      BidMeaning(
          description: "Too weak to act freely over their raise",
          totalPoints: const Range(high: 5)),
    ));
  }
  for (final tier in ["cheap", "jump", "game"]) {
    for (final suit in Suit.values) {
      if (excluded.contains(suit)) continue;
      final level = cheapestLevel(suit, over);
      final name = _suitNames[suit]!;
      if (tier == "cheap") {
        // When the invitational jump would land in game (see the jump tier)
        // it doesn't exist, and the cheap advance covers everything below
        // game-forcing strength.
        final maxPoints = level + 1 <= 3 ? 8 : 11;
        rules.add(SaycRule(
          BidAction.contract(level, suit),
          BidMeaning(
            description: redoubled
                ? "Advance of the takeout double over the redouble: best suit ($name), 0-$maxPoints points"
                : forced
                    ? "Forced advance of the takeout double: best suit ($name), 0-$maxPoints points"
                    : "Advance of the takeout double: best suit ($name), 6-$maxPoints points",
            totalPoints: (forced || redoubled)
                ? Range(high: maxPoints)
                : Range(low: 6, high: maxPoints),
          ),
          require: (h) => best(h) == suit,
        ));
      } else if (tier == "jump") {
        // An invitational jump must stay at the three level: a major jump
        // to four is game, and a minor jump to four bypasses 3NT (the
        // likelier game when the doubler holds their suit stopped). Hands
        // worth game use the "game" tier.
        if (level + 1 > 3) continue;
        rules.add(SaycRule(
          BidAction.contract(level + 1, suit),
          BidMeaning(
            description: "Jump advance: 4+ $name, 9-11 points, invitational",
            totalPoints: const Range(low: 9, high: 11),
            suitLengths: {suit: const Range(low: 4)},
          ),
          ignoreInfo: true,
          require: (h) =>
              best(h) == suit &&
              h.count(suit) >= 4 &&
              h.totalPoints >= 9 &&
              h.totalPoints <= 11,
        ));
      } else if (_isMajor(suit) && level <= 4) {
        rules.add(SaycRule(
          BidAction.contract(4, suit),
          BidMeaning(
            description: "Game advance: 4+ $name, 12+ points",
            totalPoints: const Range(low: 12),
            suitLengths: {suit: const Range(low: 4)},
          ),
          ignoreInfo: true,
          require: (h) =>
              best(h) == suit && h.count(suit) >= 4 && h.totalPoints >= 12,
        ));
      }
    }
  }
  rules.add(SaycRule(
    BidAction.noTrump(3),
    BidMeaning(
        description: "Game advance with a stopper in their suit",
        totalPoints: const Range(low: 12)),
    require: (h) => theirSuit == null || h.hasStopper(theirSuit),
  ));
  for (final suit in Suit.values) {
    if (excluded.contains(suit)) continue;
    final level = cheapestLevel(suit, over);
    if (level + 1 > 4) continue; // never jump past game
    rules.add(SaycRule(
      BidAction.contract(level + 1, suit),
      BidMeaning(
        description: "Jump advance: 4+ ${_suitNames[suit]}, 9+ points",
        totalPoints: const Range(low: 9),
        suitLengths: {suit: const Range(low: 4)},
      ),
      ignoreInfo: true,
      require: (h) =>
          best(h) == suit && h.count(suit) >= 4 && h.totalPoints >= 12,
    ));
  }
  // With no 4-card suit available, advance as cheaply as possible in the
  // best suit we have.
  for (final suit in Suit.values) {
    if (excluded.contains(suit)) continue;
    rules.add(SaycRule(
      BidAction.contract(cheapestLevel(suit, over), suit),
      BidMeaning(
        description: "Advance in the best available suit (${_suitNames[suit]})",
        totalPoints: const Range(low: 9),
      ),
      ignoreInfo: true,
      require: (h) => best(h) == suit && h.totalPoints >= 9,
    ));
  }
  return rules;
}

/// After our takeout double was redoubled and both partner and the opener
/// passed, passing again would leave the opponents in a redoubled contract
/// they are happy with; run to the best unbid suit (the double promised
/// support for all of them).
List<SaycRule> doublerRedoubleRescueRules(ContractBid theirOpening) {
  final theirSuit = theirOpening.trump!;
  Suit? best(HandAnalysis h) =>
      bestSuit(h, Suit.values.where((s) => s != theirSuit));

  return [
    for (final suit in Suit.values)
      if (suit != theirSuit)
        SaycRule(
          BidAction.contract(cheapestLevel(suit, theirOpening), suit),
          BidMeaning(
            description:
                "Rescuing the redoubled takeout double: best suit (${_suitNames[suit]})",
            suitLengths: {suit: const Range(low: 3)},
          ),
          require: (h) => best(h) == suit,
        ),
  ];
}

/// The takeout doubler's second call after partner advanced in a suit and
/// the opponents passed. `over` is the contract the advance was bid over
/// (for detecting an invitational jump).
List<SaycRule> doublerRebidRules(
    ContractBid theirOpening, ContractBid over, ContractBid advance) {
  final theirSuit = theirOpening.trump!;
  final aSuit = advance.trump!;
  final gameLevel = _gameLevel(aSuit);
  if (advance.count >= gameLevel) {
    // A cheapest-level advance at game (5C over a four-level preempt) was
    // forced, not a game decision: a self-sufficient major still corrects.
    final forcedAtGame = advance.count == cheapestLevel(aSuit, over);
    return [
      for (final s in [Suit.spades, Suit.hearts])
        if (forcedAtGame &&
            s != theirSuit &&
            s != aSuit &&
            cheapestLevel(s, advance) <= 5)
          SaycRule(
            BidAction.contract(cheapestLevel(s, advance), s),
            BidMeaning(
              description: "Correcting the forced advance: self-sufficient "
                  "${_suitNames[s]} suit, 20+ points",
              totalPoints: const Range(low: 20),
              suitLengths: {s: const Range(low: 6)},
            ),
            ignoreInfo: true,
            require: (h) =>
                h.totalPoints >= 20 &&
                h.count(s) >= 6 &&
                h.topHonorCount(s) >= 2,
          ),
      SaycRule(BidAction.pass(),
          BidMeaning(description: "Respecting partner's game decision")),
    ];
  }

  if (advance.count > cheapestLevel(aSuit, over)) {
    // The invitational jump advance (9-11): accept with a bit extra.
    return [
      if (!_isMajor(aSuit))
        SaycRule(
          BidAction.noTrump(3),
          BidMeaning(
              description: "Accepting the invitation in notrump",
              totalPoints: const Range(low: 15)),
          ignoreInfo: true,
          require: (h) =>
              h.totalPoints >= 15 &&
              h.hasStopper(theirSuit) &&
              cheapestLevel(null, advance) <= 3,
        ),
      SaycRule(
        BidAction.contract(gameLevel, aSuit),
        BidMeaning(
            description: "Accepting the invitation",
            totalPoints: const Range(low: 15)),
        ignoreInfo: true,
        require: (h) => h.totalPoints >= 15,
      ),
      SaycRule(
        BidAction.pass(),
        BidMeaning(
            description: "Declining the invitation",
            totalPoints: const Range(high: 14)),
        ignoreInfo: true,
      ),
    ];
  }

  // Partner's advance was forced and may be worthless; bidding on shows
  // the big-hand (17+) double.
  final rules = <SaycRule>[];
  for (final s in [Suit.spades, Suit.hearts]) {
    if (s == theirSuit || s == aSuit || cheapestLevel(s, advance) > 4) {
      continue;
    }
    rules.add(SaycRule(
      BidAction.contract(4, s),
      BidMeaning(
        description: "Doubled intending to bid: self-sufficient "
            "${_suitNames[s]} suit, 20+ points",
        totalPoints: const Range(low: 20),
        suitLengths: {s: const Range(low: 6)},
      ),
      ignoreInfo: true,
      require: (h) =>
          h.totalPoints >= 20 && h.count(s) >= 6 && h.topHonorCount(s) >= 2,
    ));
  }
  rules.addAll([
    SaycRule(
      BidAction.noTrump(3),
      BidMeaning(
          description:
              "Doubled with game in hand: 21+ HCP, ${_suitNames[theirSuit]} stopped",
          hcp: const Range(low: 21)),
      ignoreInfo: true,
      require: (h) =>
          h.hcp >= 21 &&
          h.hasStopper(theirSuit) &&
          cheapestLevel(null, advance) <= 3,
    ),
    // With the values to raise a minor advance to game, nine tricks in
    // notrump beat eleven in the minor when their suit is stopped and the
    // hand has no ruffing value.
    if (!_isMajor(aSuit))
      SaycRule(
        BidAction.noTrump(3),
        BidMeaning(
            description:
                "Game in notrump: 20+ points, ${_suitNames[theirSuit]} stopped",
            totalPoints: const Range(low: 20)),
        ignoreInfo: true,
        require: (h) =>
            h.totalPoints >= 20 &&
            h.hasStopper(theirSuit) &&
            !h.hasShortnessOutside(aSuit) &&
            cheapestLevel(null, advance) <= 3,
      ),
    SaycRule(
      BidAction.contract(gameLevel, aSuit),
      BidMeaning(
        description: "Raising the forced advance to game: 20+ points",
        totalPoints: const Range(low: 20),
        suitLengths: {aSuit: const Range(low: 3)},
      ),
      ignoreInfo: true,
      require: (h) => h.totalPoints >= 20 && h.count(aSuit) >= 3,
    ),
    if (advance.count + 1 < gameLevel)
      SaycRule(
        BidAction.contract(advance.count + 1, aSuit),
        BidMeaning(
          description: "Raising the forced advance: 17-19 points",
          totalPoints: const Range(low: 17, high: 19),
          suitLengths: {aSuit: const Range(low: 3)},
        ),
        ignoreInfo: true,
        require: (h) => h.totalPoints >= 17 && h.count(aSuit) >= 3,
      ),
    SaycRule(
      BidAction.noTrump(cheapestLevel(null, advance)),
      BidMeaning(
          description: "Doubled then notrump: 18-20 HCP, "
              "${_suitNames[theirSuit]} stopped",
          hcp: const Range(low: 18, high: 20),
          balanced: true),
      ignoreInfo: true,
      require: (h) =>
          h.isBalanced &&
          h.hcp >= 18 &&
          h.hasStopper(theirSuit) &&
          cheapestLevel(null, advance) <= 2,
    ),
  ]);
  // A new suit (too strong to overcall).
  for (final su in Suit.values) {
    if (su == theirSuit || su == aSuit) continue;
    final level = cheapestLevel(su, advance);
    if (level > 3) continue;
    rules.add(SaycRule(
      BidAction.contract(level, su),
      BidMeaning(
        description:
            "Doubled intending to bid ${_suitNames[su]}: 17+ points, 5+ cards",
        totalPoints: const Range(low: 17),
        suitLengths: {su: const Range(low: 5)},
      ),
      ignoreInfo: true,
      require: (h) =>
          h.totalPoints >= 17 &&
          h.count(su) >= 5 &&
          bestSuit(h, Suit.values.where((x) => x != theirSuit && x != aSuit)) ==
              su,
    ));
  }
  rules.add(SaycRule(
    BidAction.pass(),
    BidMeaning(description: "Minimum double with nothing more to say"),
    ignoreInfo: true,
  ));
  return rules;
}

/// The overcaller's rebid after partner advanced in a new suit (neither
/// ours nor the opponents') and the opponents passed.
List<SaycRule> overcallerNewSuitRebidRules(
    ContractBid theirOpening, ContractBid myOvercall, ContractBid advance) {
  final theirSuit = theirOpening.trump!;
  final mySuit = myOvercall.trump!;
  final myName = _suitNames[mySuit]!;
  final aSuit = advance.trump!;
  final aName = _suitNames[aSuit]!;
  final gameLevel = _gameLevel(aSuit);
  if (advance.count >= gameLevel) {
    return _passOnly("Respecting partner's game decision");
  }
  // A new suit at the three level is forcing; at the two level it is
  // constructive and may be passed with a misfit minimum.
  final forcing = advance.count >= 3;

  final ownMajorGame = SaycRule(
    BidAction.contract(4, mySuit),
    BidMeaning(
      description: "Game rebid: self-sufficient $myName suit, maximum overcall",
      totalPoints: const Range(low: 14),
      suitLengths: {mySuit: const Range(low: 6)},
    ),
    ignoreInfo: true,
    require: (h) =>
        h.totalPoints >= 14 &&
        h.count(mySuit) >= 6 &&
        h.topHonorCount(mySuit) >= 2,
  );
  // Even over a forcing advance, game needs a real fit and a maximum:
  // the advance is unlimited (10+), so a strong advancer will move again
  // over any cheaper descriptive rebid, and the forced catch-alls below
  // guarantee the overcaller has one.
  final gameRaise = SaycRule(
    BidAction.contract(gameLevel, aSuit),
    BidMeaning(
      description: "Raising partner's $aName to game",
      totalPoints: Range(low: _isMajor(aSuit) ? 14 : 15),
      suitLengths: {aSuit: Range(low: _isMajor(aSuit) ? 3 : 4)},
    ),
    ignoreInfo: true,
    require: (h) =>
        h.totalPoints >= (_isMajor(aSuit) ? 14 : 15) &&
        h.count(aSuit) >= (_isMajor(aSuit) ? 3 : 4),
  );
  // The advance showed only 10+: game in notrump needs 14 from the
  // overcaller — or 13 when the overcalled suit is a running 6+ carder
  // whose tricks make up for the missing point.
  final nt3 = SaycRule(
    BidAction.noTrump(3),
    BidMeaning(
        description:
            "Game in notrump with ${_suitNames[theirSuit]} stopped",
        totalPoints: const Range(low: 13)),
    ignoreInfo: true,
    require: (h) =>
        (h.totalPoints >= 14 ||
            (h.totalPoints >= 13 &&
                h.count(mySuit) >= 6 &&
                h.topHonorCount(mySuit) >= 2)) &&
        h.hasStopper(theirSuit) &&
        cheapestLevel(null, advance) <= 3,
  );

  final rules = <SaycRule>[
    if (_isMajor(mySuit)) ownMajorGame,
    ...(_isMajor(aSuit) ? [gameRaise, nt3] : [nt3, gameRaise]),
    if (advance.count + 1 < gameLevel)
      SaycRule(
        BidAction.contract(advance.count + 1, aSuit),
        BidMeaning(
          description: "Raising partner's $aName",
          // Below a major game raise the range is 11-13; a minor raise
          // also carries maximums that lack the 4th trump for 5m.
          totalPoints: _isMajor(aSuit)
              ? const Range(low: 11, high: 13)
              : const Range(low: 11),
          suitLengths: {aSuit: const Range(low: 3)},
        ),
        ignoreInfo: true,
        require: (h) => h.totalPoints >= 11 && h.count(aSuit) >= 3,
      ),
    if (cheapestLevel(mySuit, advance) <= 3)
      SaycRule(
        BidAction.contract(cheapestLevel(mySuit, advance), mySuit),
        BidMeaning(
          description: "Rebidding a 6+ card $myName suit",
          suitLengths: {mySuit: const Range(low: 6)},
        ),
        ignoreInfo: true,
        require: (h) => h.count(mySuit) >= 6,
      ),
    if (cheapestLevel(null, advance) <= 2)
      SaycRule(
        BidAction.noTrump(cheapestLevel(null, advance)),
        BidMeaning(
            description:
                "Notrump with ${_suitNames[theirSuit]} stopped",
            hcp: const Range(low: 11, high: 14)),
        ignoreInfo: true,
        require: (h) => h.hcp >= 11 && h.hasStopper(theirSuit),
      ),
    for (final s in Suit.values)
      if (s != mySuit &&
          s != aSuit &&
          s != theirSuit &&
          cheapestLevel(s, advance) <= 2)
        SaycRule(
          BidAction.contract(cheapestLevel(s, advance), s),
          BidMeaning(
            description: "Second suit: 5+ ${_suitNames[s]}, extra values",
            totalPoints: const Range(low: 14),
            suitLengths: {s: const Range(low: 5)},
          ),
          ignoreInfo: true,
          require: (h) =>
              h.totalPoints >= 14 &&
              h.count(s) >= 5 &&
              bestSuit(
                      h,
                      Suit.values.where((t) =>
                          t != mySuit &&
                          t != aSuit &&
                          t != theirSuit &&
                          h.count(t) >= 5 &&
                          cheapestLevel(t, advance) <= 2)) ==
                  s,
        ),
    if (forcing)
      SaycRule(
        BidAction.contract(cheapestLevel(mySuit, advance), mySuit),
        BidMeaning(
          description: "Forced rebid of the overcalled suit",
          suitLengths: {mySuit: const Range(low: 5)},
        ),
        ignoreInfo: true,
      )
    else
      SaycRule(
        BidAction.pass(),
        // Shape information only: the overcall itself already limited the
        // hand, and stronger hands with no descriptive rebid also pass.
        BidMeaning(description: "No fit and no descriptive rebid"),
        ignoreInfo: true,
      ),
  ];
  return rules;
}

/// Advance partner's overcall; `over` is the last bid in the auction.
List<SaycRule>? advanceOvercallRules(
    ContractBid theirOpening, ContractBid overcall, ContractBid over,
    {bool balancingNt = false, bool rhoDoubled = false}) {
  if (overcall.trump == null) {
    if (over == overcall) {
      if (overcall.count == 1) {
        // Systems on over partner's 1NT overcall. Opposite the lighter
        // balancing 1NT (11-16), strength thresholds rise by a king.
        return oneNtResponseRules(hcpShift: balancingNt ? 3 : 0);
      }
      // 2NT overcall of their weak two (15-18): simple raise-or-pass.
      return [
        SaycRule(
          BidAction.noTrump(3),
          BidMeaning(
              description: "Raising partner's 2NT overcall to game",
              hcp: const Range(low: 7)),
        ),
        SaycRule(
          BidAction.pass(),
          BidMeaning(
              description: "Too weak for game opposite 15-18",
              hcp: const Range(high: 6)),
        ),
      ];
    }
    return null;
  }
  final suit = overcall.trump!;
  final name = _suitNames[suit]!;
  final theirSuit = theirOpening.trump;
  final raiseLevel = cheapestLevel(suit, over);
  // A weak jump overcall showed only 5-9 HCP: constructive advances need
  // about a king more than opposite a sound overcall (raises stay
  // preemptive and keep their normal ranges).
  final weakJump = theirOpening.count == 1 &&
      overcall.count > cheapestLevel(suit, theirOpening);
  final shift = weakJump ? 4 : 0;

  bool stopperOk(HandAnalysis h) =>
      theirSuit == null || h.hasStopper(theirSuit);
  final stopPhrase = theirSuit != null
      ? "a ${_suitNames[theirSuit]} stopper"
      : "no wasted values";

  final rules = <SaycRule>[
    SaycRule(
      BidAction.pass(),
      BidMeaning(
          description: "Too weak to advance the overcall",
          totalPoints: const Range(high: 5)),
    ),
  ];
  // Raises, as in SAYC: the single raise (6-10, 3+ trumps), preemptive
  // jumps (a single jump with four trumps, the jump to game in a major with
  // more shape), and the cue bid of their suit as "limit raise or better"
  // (11+), forcing for a round: the overcaller signs off with a minimum and
  // the advancer bids game with the values for it (see
  // [overcallCueRebidRules] and [advanceAfterCueSignoffRules]). Jumps stay
  // at the three level (a minor jump past 3NT bypasses the likelier game).
  // Opposite a weak jump overcall the cue would force to game, so there
  // (and when no cue is available, as over their notrump) the older direct
  // raises stand: the single raise widens to 6-12 and a major raises to
  // game with 13+. No jump is possible below game in those auctions: a
  // three-level jump needs a one-level overcall of a suit opening, where
  // the cue is always available.
  final jumpBelowGame = raiseLevel + 1 <= 3;
  final cueLevel = theirSuit == null ? 99 : cheapestLevel(theirSuit, over);
  final useCue = !weakJump && theirSuit != null && cueLevel <= 3;
  const cueFloor = 11;
  final singleMax = jumpBelowGame || useCue ? 10 : 12;
  if (_isMajor(suit) && raiseLevel < 4) {
    // Preemptive jump to game: bid to the level of the fit at once with a
    // weak, shapely hand (strong raises go through the cue bid). Matches
    // responder's preemptive raise in competition.
    rules.add(SaycRule(
      BidAction.contract(4, suit),
      BidMeaning(
        description:
            "Preemptive raise to game: 5+ $name (or 4 with a singleton or void), 6-10 points",
        totalPoints: const Range(low: 6, high: 10),
        suitLengths: {suit: const Range(low: 4)},
      ),
      ignoreInfo: true,
      require: (h) =>
          h.totalPoints >= 6 &&
          h.totalPoints <= 10 &&
          h.hasRaiseShape(suit),
    ));
  }
  if (jumpBelowGame && useCue) {
    rules.add(SaycRule(
      BidAction.contract(raiseLevel + 1, suit),
      BidMeaning(
        description: "Preemptive jump raise: 4+ $name, 6-10 points",
        totalPoints: const Range(low: 6, high: 10),
        suitLengths: {suit: const Range(low: 4)},
      ),
    ));
  }
  // A single raise that lands at the four level is game in a major and
  // bypasses 3NT in a minor, so opposite a sound overcall it needs real
  // values (9+) or trump length and shape to compete on (five trumps, or
  // four with a singleton or void). Raises of a weak jump overcall stay
  // preemptive.
  // (Opposite a weak jump the four-level raise furthers the preempt, but
  // the five level still needs shape: nine trumps don't take eleven tricks.)
  final fourLevelRaise = (raiseLevel >= 4 && !weakJump) || raiseLevel >= 5;
  rules.add(SaycRule(
    BidAction.contract(raiseLevel, suit),
    BidMeaning(
      description: !fourLevelRaise
          ? "Raise: 3+ $name, 6-$singleMax points"
          : raiseLevel == 4
              ? "Raise: 3+ $name, 9-$singleMax points "
                  "(or 6+ with trump length and shortness)"
              : "Competitive raise: trump length and shortness",
      totalPoints: Range(low: 6, high: singleMax),
      suitLengths: {suit: const Range(low: 3)},
    ),
    // At the five level points alone don't justify outbidding their game
    // (defend with values); only competitive shape does.
    require: fourLevelRaise
        ? (h) =>
            (raiseLevel == 4 && h.totalPoints >= 9) || h.hasRaiseShape(suit)
        : null,
  ));
  // Opposite a weak jump overcall (six or seven cards) a strong hand
  // raises a major to game on a doubleton.
  if (weakJump && _isMajor(suit) && raiseLevel <= 4) {
    rules.add(SaycRule(
      BidAction.contract(4, suit),
      BidMeaning(
        description: "Game opposite the preempt: 2+ $name, 15+ HCP",
        hcp: const Range(low: 15),
        suitLengths: {suit: const Range(low: 2)},
      ),
      ignoreInfo: true,
      require: (h) => h.hcp >= 15 && h.count(suit) >= 2,
    ));
  }
  final cueRule = !useCue
      ? null
      : SaycRule(
          BidAction.contract(cueLevel, theirSuit),
          BidMeaning(
            description:
                "Cue bid: limit raise or better in $name, $cueFloor+ points",
            totalPoints: Range(low: cueFloor),
            suitLengths: {suit: const Range(low: 3)},
            artificial: true,
          ),
        );
  // A major's support comes first; for a minor, natural notrump with their
  // suit stopped and the direct minor game rank ahead of the cue (below).
  if (cueRule != null && _isMajor(suit)) {
    rules.add(cueRule);
  } else if (cueRule == null && _isMajor(suit)) {
    // Raises keep their normal ranges opposite a weak jump (the fit, not
    // the overcaller's strength, makes the game).
    rules.add(SaycRule(
      BidAction.contract(4, suit),
      BidMeaning(
        description: "Raise to game: 3+ $name",
        totalPoints: const Range(low: 13),
        suitLengths: {suit: const Range(low: 3)},
      ),
    ));
  }
  if (rhoDoubled && theirSuit != null && !weakJump) {
    // Over their negative double: 10+ without a fit for partner, warning
    // that our side may hold the balance of power (with a fit, raise or
    // cue-bid as usual).
    rules.add(SaycRule(
      BidAction.redouble(),
      BidMeaning(
        description:
            "Redouble: 10+ points, usually without $name support",
        totalPoints: const Range(low: 10),
        suitLengths: {suit: const Range(high: 2)},
      ),
      ignoreInfo: true,
      require: (h) => h.totalPoints >= 10 && h.count(suit) <= 2,
    ));
  }

  Suit? newSuitChoice(HandAnalysis h) {
    final eligible = Suit.values.where((s) =>
        s != suit &&
        s != theirSuit &&
        h.count(s) >= 5 &&
        cheapestLevel(s, over) <= 3);
    return bestSuit(h, eligible);
  }

  for (final s in Suit.values) {
    if (s == suit || s == theirSuit) continue;
    final level = cheapestLevel(s, over);
    if (level > 3) continue;
    rules.add(SaycRule(
      BidAction.contract(level, s),
      BidMeaning(
        description: "New suit: 5+ ${_suitNames[s]}, ${10 + shift}+ points",
        totalPoints: Range(low: 10 + shift),
        suitLengths: {s: const Range(low: 5)},
      ),
      // With support and cue-bid values (or game values when no cue is
      // available), the forcing raise is preferred to this non-forcing
      // change of suit, which the overcaller may pass.
      require: (h) =>
          newSuitChoice(h) == s &&
          (h.count(suit) < 3 ||
              h.totalPoints < (useCue ? cueFloor : 13 + shift)),
    ));
  }
  final ntLevel = cheapestLevel(null, over);
  if (ntLevel == 1) {
    rules.add(SaycRule(
      BidAction.noTrump(1),
      BidMeaning(
          description: "8-11 with $stopPhrase",
          totalPoints: const Range(low: 8, high: 11)),
      require: stopperOk,
    ));
  }
  if (ntLevel <= 2) {
    rules.add(SaycRule(
      BidAction.noTrump(2),
      BidMeaning(
          description: "Inviting game with $stopPhrase",
          totalPoints: Range(low: 12 + shift, high: 13 + shift)),
      require: stopperOk,
    ));
  }
  if (ntLevel <= 3) {
    // An overcall of their preempt showed sound values (13+), so less is
    // needed from the advancer.
    final strongOvercall = theirOpening.count >= 2;
    rules.add(SaycRule(
      BidAction.noTrump(3),
      BidMeaning(
          description: "Game values with $stopPhrase",
          totalPoints: Range(low: (strongOvercall ? 12 : 14) + shift)),
      require: stopperOk,
    ));
  }
  if (!_isMajor(suit) && cheapestLevel(suit, over) <= 5) {
    // Game values but no stopper for notrump: raise the minor to game with
    // a real fit, otherwise cue-bid (or, with no cue, jump raise as a
    // stopgap with three trumps).
    rules.add(SaycRule(
      BidAction.contract(5, suit),
      BidMeaning(
        description: "Raise to game: 4+ $name, ${13 + shift}+ points",
        totalPoints: Range(low: 13 + shift),
        suitLengths: {suit: const Range(low: 4)},
      ),
    ));
    if (cueRule != null) {
      rules.add(cueRule);
    } else if (theirSuit != null && cueLevel <= 3) {
      rules.add(SaycRule(
        BidAction.contract(cueLevel, theirSuit),
        BidMeaning(
          description: "Cue bid: raise of $name, game values",
          totalPoints: Range(low: 13 + shift),
          suitLengths: {suit: const Range(low: 3)},
          artificial: true,
        ),
      ));
    } else if (raiseLevel + 1 < 5) {
      rules.add(SaycRule(
        BidAction.contract(raiseLevel + 1, suit),
        BidMeaning(
          description: "Jump raise: 3 $name, game values, no stopper",
          totalPoints: Range(low: 13 + shift),
          suitLengths: {suit: const Range(low: 3)},
        ),
      ));
    }
  }
  rules.add(SaycRule(BidAction.pass(),
      BidMeaning(description: "No suitable advance of the overcall")));
  return rules;
}

/// Overcaller's rebid after partner cue-bids the opponents' suit (a limit
/// raise or better of the overcall). The cue is forcing: with a stopper in
/// their suit choose 3NT, with extras raise to game, otherwise sign off in
/// the overcalled suit. [forced] is false when an opponent bid over the cue.
List<SaycRule> overcallCueRebidRules(ContractBid theirOpening,
    ContractBid overcall, ContractBid over, bool forced) {
  final suit = overcall.trump!;
  final name = _suitNames[suit]!;
  final theirSuit = theirOpening.trump;
  final gameCount = _gameLevel(suit);
  // The cue shows 11+ (limit raise or better; see [advanceOvercallRules]).
  const cueFloor = 11;
  const ntMin = 25 - cueFloor;
  final minorGameMin = 15;
  final rules = <SaycRule>[];
  // With a major the cue has found the eight-card fit, so game is played
  // there; 3NT is the alternative only for a minor.
  if (!_isMajor(suit) &&
      theirSuit != null &&
      cheapestLevel(null, over) <= 3) {
    rules.add(SaycRule(
      BidAction.noTrump(3),
      BidMeaning(
          description: "Game in notrump: ${_suitNames[theirSuit]} stopped",
          totalPoints: Range(low: ntMin)),
      ignoreInfo: true,
      require: (h) => h.totalPoints >= ntMin && h.hasStopper(theirSuit),
    ));
  }
  final level = cheapestLevel(suit, over);
  if (level <= gameCount) {
    final gameMin = _isMajor(suit) ? 13 : minorGameMin;
    rules.add(SaycRule(
      BidAction.contract(gameCount, suit),
      BidMeaning(
          description: "Game raise: extra values opposite the cue bid",
          totalPoints: Range(low: gameMin)),
      ignoreInfo: true,
      require: (h) => h.totalPoints >= gameMin,
    ));
  }
  if (forced && level <= gameCount) {
    rules.add(SaycRule(
      BidAction.contract(level, suit),
      BidMeaning(description: "Minimum overcall: signing off in $name"),
      ignoreInfo: true,
    ));
  } else {
    rules.add(SaycRule(BidAction.pass(),
        BidMeaning(description: "Nothing more to say over the cue bid")));
  }
  return rules;
}

/// Advancer's call after cue-bidding a raise of partner's overcall and
/// hearing the answer. Over the minimum signoff: game with the values for
/// it (4M with 13+; for a minor 3NT with 13+ and a stopper in their suit,
/// five with 16+), otherwise pass. Over game or 3NT, pass.
List<SaycRule> advanceAfterCueSignoffRules(
    ContractBid theirOpening, ContractBid overcall, ContractBid answer) {
  final suit = overcall.trump!;
  final name = _suitNames[suit]!;
  final theirSuit = theirOpening.trump!;
  final done = _passOnly("Partner placed the contract");
  if (answer.trump != suit || answer.count >= _gameLevel(suit)) {
    return done;
  }
  if (_isMajor(suit)) {
    return [
      SaycRule(
        BidAction.contract(4, suit),
        BidMeaning(
            description: "Game opposite the minimum overcall",
            totalPoints: const Range(low: 13)),
        ignoreInfo: true,
        require: (h) => h.totalPoints >= 13,
      ),
      SaycRule(
        BidAction.pass(),
        BidMeaning(
            description: "Limit raise opposite a minimum",
            totalPoints: const Range(high: 12)),
        ignoreInfo: true,
      ),
    ];
  }
  return [
    if (answer.count <= 3)
      SaycRule(
        BidAction.noTrump(3),
        BidMeaning(
            description:
                "Game in notrump: ${_suitNames[theirSuit]} stopped, 13+",
            totalPoints: const Range(low: 13)),
        ignoreInfo: true,
        require: (h) => h.totalPoints >= 13 && h.hasStopper(theirSuit),
      ),
    SaycRule(
      BidAction.contract(5, suit),
      BidMeaning(
          description: "Game in $name opposite the minimum overcall",
          totalPoints: const Range(low: 16)),
      ignoreInfo: true,
      require: (h) => h.totalPoints >= 16,
    ),
    SaycRule(
      BidAction.pass(),
      BidMeaning(
          description: "No game opposite the minimum overcall",
          totalPoints: const Range(high: 15)),
      ignoreInfo: true,
    ),
  ];
}

/// Responder's call after passing, when partner reopened with a double.
List<SaycRule> reopeningDoubleAdvanceRules(
    ContractBid opening, ContractBid overcall) {
  final base = advanceDoubleRules(overcall, overcall, true);
  final oSuit = opening.trump;
  // Only a major opening promises a real (5+) suit worth returning to
  // with 3-card support; opposite a minor the double's promised suits
  // rank first and the best-suit logic may still pick a long minor.
  if (oSuit == null || !_isMajor(oSuit)) return base;
  final level = cheapestLevel(oSuit, overcall);
  if (level > 3) return base;
  // Unlike a direct takeout double, the reopening doubler has shown a real
  // suit by opening it; with 3+ support prefer the known fit to a possibly
  // unsupported "best suit" (often at a higher level). The strength tiers
  // mirror the generic advance: a cheap preference, an invitational jump
  // when it lands below game, and game with 12+. The initial pass usually
  // caps the hand well below game values, but a 3-card raise that had no
  // direct bid (e.g. 9 points over a two-level overcall) is common.
  // The penalty pass stays ahead of all of them.
  final name = _suitNames[oSuit]!;
  final jumpBelowGame = level + 1 < 4;
  final cheapMax = jumpBelowGame ? 8 : 11;
  final preferences = <SaycRule>[
    SaycRule(
      BidAction.contract(4, oSuit),
      BidMeaning(
        description: "Game preference: 3+ $name, 12+ points",
        totalPoints: const Range(low: 12),
        suitLengths: {oSuit: const Range(low: 3)},
      ),
      ignoreInfo: true,
      require: (h) => h.count(oSuit) >= 3 && h.totalPoints >= 12,
    ),
    if (jumpBelowGame)
      SaycRule(
        BidAction.contract(level + 1, oSuit),
        BidMeaning(
          description:
              "Jump preference: 3+ $name, 9-11 points, invitational",
          totalPoints: const Range(low: 9, high: 11),
          suitLengths: {oSuit: const Range(low: 3)},
        ),
        ignoreInfo: true,
        require: (h) =>
            h.count(oSuit) >= 3 && h.totalPoints >= 9 && h.totalPoints <= 11,
      ),
    SaycRule(
      BidAction.contract(level, oSuit),
      BidMeaning(
        description: "Returning to opener's $name with support, 0-$cheapMax points",
        totalPoints: Range(high: cheapMax),
        suitLengths: {oSuit: const Range(low: 3)},
      ),
      ignoreInfo: true,
      require: (h) => h.count(oSuit) >= 3 && h.totalPoints <= cheapMax,
    ),
  ];
  final passIndex = base.indexWhere((r) => r.action == BidAction.pass());
  return [
    ...base.take(passIndex + 1),
    ...preferences,
    ...base.skip(passIndex + 1),
  ];
}

/// Opener's rebid after responder cue-bid the overcalled suit (a game-forcing
/// raise; see [interferenceResponseRules]). A major has its 5-3 fit: bid the
/// game. Opposite a minor raise, 3NT with a stopper in their suit, else five
/// of the minor with extras and four of it (not forcing) as a minimum.
/// [over] is the last bid (the cue, or LHO's raise of it); returns null when
/// no game bid is available over it, leaving the decision to the fallback.
List<SaycRule>? cueBidRaiseRebidRules(
    ContractBid opening, ContractBid overcall, ContractBid over) {
  final suit = opening.trump!;
  final name = _suitNames[suit]!;
  final theirSuit = overcall.trump!;
  if (_isMajor(suit)) {
    if (cheapestLevel(suit, over) > 4) return null;
    return [
      SaycRule(
        BidAction.contract(4, suit),
        BidMeaning(description: "Game in $name opposite the cue-bid raise"),
      ),
    ];
  }
  final ntLevel = cheapestLevel(null, over);
  final suitLevel = cheapestLevel(suit, over);
  if (suitLevel > 5 && ntLevel > 3) return null;
  return [
    if (ntLevel <= 3)
      SaycRule(
        BidAction.noTrump(3),
        BidMeaning(
            description:
                "Game in notrump: ${_suitNames[theirSuit]} stopped"),
        ignoreInfo: true,
        require: (h) => h.hasStopper(theirSuit),
      ),
    if (suitLevel <= 5)
      SaycRule(
        BidAction.contract(5, suit),
        BidMeaning(
            description:
                "Game in $name: extras, no ${_suitNames[theirSuit]} stopper",
            totalPoints: const Range(low: 15)),
        ignoreInfo: true,
        require: (h) => h.totalPoints >= 15,
      ),
    if (suitLevel <= 4)
      SaycRule(
        BidAction.contract(4, suit),
        BidMeaning(
            description:
                "Minimum with no ${_suitNames[theirSuit]} stopper; partner may raise",
            totalPoints: const Range(high: 14)),
        ignoreInfo: true,
      )
    else
      SaycRule(
        BidAction.pass(),
        BidMeaning(
            description:
                "Minimum with no ${_suitNames[theirSuit]} stopper over their raise; the cue keeps this forcing",
            totalPoints: const Range(high: 14)),
        ignoreInfo: true,
      ),
  ];
}

/// Opener's rebid after a jump overcall took away the cue and responder
/// raised a minor to four (4+ support, 13+, no stopper in their suit; see
/// [interferenceResponseRules]). Five needs extras; otherwise the four-level
/// partscore is the accepted stop with no stopper for notrump.
List<SaycRule> jumpOvercallRaiseRebidRules(
    ContractBid opening, ContractBid overcall) {
  final suit = opening.trump!;
  final name = _suitNames[suit]!;
  return [
    SaycRule(
      BidAction.contract(5, suit),
      BidMeaning(
          description: "Game in $name with extras opposite the four-level raise",
          totalPoints: const Range(low: 15)),
      ignoreInfo: true,
      require: (h) => h.totalPoints >= 15,
    ),
    SaycRule(
      BidAction.pass(),
      BidMeaning(
          description: "Minimum opposite the four-level raise; no stopper for notrump",
          totalPoints: const Range(high: 14)),
    ),
  ];
}

/// Responder's call after cue-bidding a raise and hearing opener's choice.
List<SaycRule> cueBidRaiseResponderRules(
    ContractBid opening, ContractBid rebid) {
  final suit = opening.trump!;
  if (rebid.trump == suit && rebid.count == 4 && !_isMajor(suit)) {
    // Opener's 4m showed a minimum with no stopper: raise with extras.
    return [
      SaycRule(
        BidAction.contract(5, suit),
        BidMeaning(
            description: "Raising to game with extras for the cue bid",
            totalPoints: const Range(low: 16)),
        ignoreInfo: true,
        require: (h) => h.totalPoints >= 16,
      ),
      SaycRule(
        BidAction.pass(),
        BidMeaning(
            description: "Minimum for the cue bid; no stopper for notrump",
            totalPoints: const Range(high: 15)),
      ),
    ];
  }
  return _passOnly("Partner chose the game over the cue bid");
}

/// Opener's call after reopening with a double and hearing partner return
/// to the opened major (see [reopeningDoubleAdvanceRules] for the tiers
/// partner's preference can show). Returns null for other advances, which
/// the fallback bidder handles.
List<SaycRule>? reopeningDoubleContinuationRules(
    ContractBid opening, ContractBid overcall, ContractBid advance) {
  final oSuit = opening.trump;
  if (oSuit == null || !_isMajor(oSuit) || advance.trump != oSuit) {
    return null;
  }
  final name = _suitNames[oSuit]!;
  final level = cheapestLevel(oSuit, overcall);
  if (advance.count >= 4) {
    return _passOnly("Partner bid the game; nothing to add");
  }
  // Partner's range and the strength we need opposite it: the 9-11 jump
  // wants a sound 16; the cheap preference is 0-8 (or 0-11 when the jump
  // would have been game) and only a big hand tries for game opposite it.
  final isJump = advance.count == level + 1;
  final int partnerLow = isJump ? 9 : 0;
  final int partnerHigh = isJump ? 11 : (level + 1 < 4 ? 8 : 11);
  final int gameMin = isJump ? 16 : (partnerHigh == 8 ? 19 : 18);
  return [
    SaycRule(
      BidAction.contract(4, oSuit),
      BidMeaning(
        description:
            "Bidding game opposite the $partnerLow-$partnerHigh preference",
        totalPoints: Range(low: gameMin),
      ),
      ignoreInfo: true,
      require: (h) => h.totalPoints >= gameMin,
    ),
    SaycRule(
      BidAction.pass(),
      BidMeaning(
        description:
            "Not enough for game opposite the $partnerLow-$partnerHigh $name preference",
        totalPoints: Range(high: gameMin - 1),
      ),
    ),
  ];
}

/// Responder after 2C (overcall) pass pass and opener's suit: the 2C
/// opening still forces to game. Raise with support, 3NT with their suit
/// stopped, otherwise game in opener's suit anyway.
List<SaycRule> twoClubsSuitAfterOvercallRules(
    ContractBid overcall, ContractBid rebid) {
  final suit = rebid.trump!;
  final theirSuit = overcall.trump!;
  final major = _isMajor(suit);
  final game = BidAction.contract(_gameLevel(suit), suit);
  return [
    SaycRule(
      game,
      BidMeaning(
        description: "Raising the strong opener's ${_suitNames[suit]} to game",
        suitLengths: {suit: Range(low: major ? 3 : 4)},
      ),
      ignoreInfo: true,
      require: (h) => h.count(suit) >= (major ? 3 : 4),
    ),
    if (cheapestLevel(null, rebid) <= 3)
      SaycRule(
        BidAction.noTrump(3),
        BidMeaning(
            description:
                "Game in notrump: ${_suitNames[theirSuit]} stopped"),
        ignoreInfo: true,
        require: (h) => h.hasStopper(theirSuit),
      ),
    SaycRule(
      game,
      BidMeaning(description: "Game opposite the strong opening"),
      ignoreInfo: true,
    ),
  ];
}

/// The takeout doubler after the opponents bid again (a raise with partner
/// passing, or a rebid over partner's [advance]): a penalty double with
/// their suit stacked; otherwise partner may have little, so only a strong
/// hand (17+) acts again: raising partner's advance with four, its own
/// five-card suit at the cheapest level (the classic strong "double then
/// bid"), notrump with 18-19 balanced and their suit stopped, or a second
/// takeout double when short in their suit; otherwise pass.
List<SaycRule> strongDoublerAfterRaiseRules(
    ContractBid opening, ContractBid raise, {ContractBid? advance}) {
  final theirSuit = opening.trump!;
  Suit? ownSuit(HandAnalysis h) => bestSuit(
      h, Suit.values.where((s) => s != theirSuit && h.count(s) >= 5));
  final ntLevel = cheapestLevel(null, raise);
  final aSuit = advance?.trump;
  return [
    // With support for partner's advance, raise it (17+, four cards).
    if (aSuit != null &&
        aSuit != theirSuit &&
        cheapestLevel(aSuit, raise) <= _gameLevel(aSuit))
      SaycRule(
        BidAction.contract(cheapestLevel(aSuit, raise), aSuit),
        BidMeaning(
          description:
              "Raising partner's ${_suitNames[aSuit]}: 4+ cards, 17+ points",
          totalPoints: const Range(low: 17),
          suitLengths: {aSuit: const Range(low: 4)},
        ),
        ignoreInfo: true,
        require: (h) => h.totalPoints >= 17 && h.count(aSuit) >= 4,
      ),
    SaycRule(
      BidAction.double(),
      BidMeaning(
        description:
            "Penalty double: ${_suitNames[theirSuit]} tricks, 10+ HCP",
        hcp: const Range(low: 10),
        suitLengths: {theirSuit: const Range(low: 4)},
      ),
      ignoreInfo: true,
      require: (h) => h.hcp >= 10 && strongTrumpHolding(h, theirSuit),
    ),
    for (final s in Suit.values)
      if (s != theirSuit && cheapestLevel(s, raise) <= 3)
        SaycRule(
          BidAction.contract(cheapestLevel(s, raise), s),
          BidMeaning(
            description:
                "Doubled then bid: 5+ ${_suitNames[s]}, 17+ points",
            totalPoints: const Range(low: 17),
            suitLengths: {s: const Range(low: 5)},
          ),
          ignoreInfo: true,
          require: (h) => h.totalPoints >= 17 && ownSuit(h) == s,
        ),
    if (ntLevel <= 2)
      SaycRule(
        BidAction.noTrump(ntLevel),
        BidMeaning(
            description:
                "Doubled then notrump: 18-19 balanced, ${_suitNames[theirSuit]} stopped",
            hcp: const Range(low: 18, high: 19),
            balanced: true),
        ignoreInfo: true,
        require: (h) =>
            h.isBalanced &&
            h.hcp >= 18 &&
            h.hcp <= 19 &&
            h.hasStopper(theirSuit),
      ),
    SaycRule(
      BidAction.double(),
      BidMeaning(
        description: "Second takeout double: 17+, short in "
            "${_suitNames[theirSuit]}",
        totalPoints: const Range(low: 17),
        suitLengths: {theirSuit: const Range(high: 1)},
        artificial: true,
      ),
      ignoreInfo: true,
      require: (h) => h.totalPoints >= 17 && h.count(theirSuit) <= 1,
    ),
    SaycRule(
      BidAction.pass(),
      BidMeaning(description: "Nothing more to show over their bid"),
    ),
  ];
}

/// Advancer after partner's 1NT overcall is doubled (penalty): with a weak
/// hand and a five-card suit, run to two of it, natural and to play;
/// otherwise stay and defend.
List<SaycRule> oneNtOvercallDoubledRules(ContractBid opening) {
  final theirSuit = opening.trump;
  Suit? escape(HandAnalysis h) => bestSuit(
      h, Suit.values.where((s) => s != theirSuit && h.count(s) >= 5));
  return [
    for (final s in Suit.values)
      if (s != theirSuit)
        SaycRule(
          BidAction.contract(2, s),
          BidMeaning(
            description:
                "Escaping from 1NT doubled: 5+ ${_suitNames[s]}, weak",
            hcp: const Range(high: 7),
            suitLengths: {s: const Range(low: 5)},
          ),
          ignoreInfo: true,
          require: (h) => h.hcp <= 7 && escape(h) == s,
        ),
    SaycRule(
      BidAction.pass(),
      BidMeaning(description: "Defending 1NT doubled"),
    ),
  ];
}

/// The 2C opener after 2C (overcall) pass pass: partner's pass showed
/// nothing, but the strong opening must not sell out. Notrump with a
/// stopper in their suit and a balanced hand, otherwise the best suit at
/// the cheapest level (partner can pass with nothing).
List<SaycRule> twoClubsAfterOvercallPassedRules(ContractBid overcall) {
  final theirSuit = overcall.trump!;
  final ntLevel = cheapestLevel(null, overcall);
  Suit? best(HandAnalysis h) => bestSuit(
      h, Suit.values.where((s) => s != theirSuit && h.count(s) >= 5));
  return [
    if (ntLevel <= 3)
      SaycRule(
        BidAction.noTrump(ntLevel),
        BidMeaning(
            description:
                "Balanced 22+ with a ${_suitNames[theirSuit]} stopper",
            hcp: const Range(low: 22),
            balanced: true),
        ignoreInfo: true,
        require: (h) => h.isBalanced && h.hasStopper(theirSuit),
      ),
    for (final s in Suit.values)
      if (s != theirSuit && cheapestLevel(s, overcall) <= 4)
        SaycRule(
          BidAction.contract(cheapestLevel(s, overcall), s),
          BidMeaning(
            description: "Strong opening: 5+ ${_suitNames[s]}",
            suitLengths: {s: const Range(low: 5)},
          ),
          ignoreInfo: true,
          require: (h) => best(h) == s,
        ),
    SaycRule(
      BidAction.double(),
      BidMeaning(
          description:
              "Strong opening with no long suit: double for takeout or penalties",
          artificial: true),
      ignoreInfo: true,
    ),
  ];
}

/// Opener's action in the pass-out seat: we opened, LHO overcalled, partner
/// and RHO passed.
List<SaycRule> reopeningRules(ContractBid opening, ContractBid overcall,
    {int doubleMin = 13}) {
  final mySuit = opening.trump!;
  final myName = _suitNames[mySuit]!;
  final theirSuit = overcall.trump!;
  final theirName = _suitNames[theirSuit]!;

  // A one-level reopening double can be light and shape-flexible, but
  // doubling a higher overcall forces partner to answer at that level, so
  // it promises support for the unbid majors.
  final unbidMajors = [Suit.spades, Suit.hearts]
      .where((s) => s != mySuit && s != theirSuit && overcall.count >= 2);
  // Strong one-suiters show their strength rather than rebid like a
  // minimum: game with 20+ and a strong suit, a jump with 16-19.
  final rebidLevel = cheapestLevel(mySuit, overcall);
  final gameLevel = _gameLevel(mySuit);
  final rules = <SaycRule>[
    if (_isMajor(mySuit) && rebidLevel <= 4)
      SaycRule(
        BidAction.contract(4, mySuit),
        BidMeaning(
          description: "Reopening game: 6+ $myName, 20+ points",
          totalPoints: const Range(low: 20),
          suitLengths: {mySuit: const Range(low: 6)},
        ),
        ignoreInfo: true,
        require: (h) =>
            h.totalPoints >= 20 &&
            h.count(mySuit) >= 6 &&
            h.topHonorCount(mySuit) >= 2,
      ),
    if (rebidLevel + 1 < gameLevel)
      SaycRule(
        BidAction.contract(rebidLevel + 1, mySuit),
        BidMeaning(
          description: "Reopening jump: 6+ $myName, 16-19 points",
          totalPoints: const Range(low: 16, high: 19),
          suitLengths: {mySuit: const Range(low: 6)},
        ),
        ignoreInfo: true,
        require: (h) =>
            h.totalPoints >= 16 &&
            h.totalPoints <= 19 &&
            h.count(mySuit) >= 6,
      ),
    SaycRule(
      BidAction.double(),
      BidMeaning(
        description:
            "Reopening takeout double: at most two $theirName"
            "${unbidMajors.isNotEmpty ? ', support for the unbid majors' : ''}"
            " (partner may pass for penalty)",
        totalPoints: Range(low: doubleMin),
        artificial: true,
        suitLengths: {
          theirSuit: const Range(high: 2),
          for (final s in unbidMajors) s: const Range(low: 3),
        },
      ),
    ),
    SaycRule(
      BidAction.contract(cheapestLevel(mySuit, overcall), mySuit),
      BidMeaning(
        description: "Reopening rebid: 6+ $myName",
        totalPoints: const Range(low: 12),
        suitLengths: {mySuit: const Range(low: 6)},
      ),
      ignoreInfo: true,
      require: (h) => h.count(mySuit) >= 6,
    ),
    SaycRule(
      BidAction.withBid(ContractBid(cheapestLevel(null, overcall), null)),
      BidMeaning(
        description: "Reopening notrump: 18-19 balanced with a $theirName stopper",
        hcp: const Range(low: 18, high: 19),
        balanced: true,
      ),
      ignoreInfo: true,
      require: (h) =>
          h.isBalanced && h.hasStopper(theirSuit) && h.hcp >= 18,
    ),
  ];
  for (final s in Suit.values) {
    if (s == mySuit || s == theirSuit) continue;
    final level = cheapestLevel(s, overcall);
    if (level >= 3) continue;
    final isReverse = level >= 2 && _strainOrder(s) > _strainOrder(mySuit);
    rules.add(SaycRule(
      BidAction.contract(level, s),
      BidMeaning(
        description: "Second suit: 4+ ${_suitNames[s]}",
        // Uncapped: a reopening reverse is the strongest action available.
        totalPoints:
            isReverse ? const Range(low: 17) : const Range(low: 12),
        suitLengths: {s: const Range(low: 4)},
      ),
      ignoreInfo: true,
      require: (h) =>
          _secondSuitChoice(h, mySuit, {mySuit, theirSuit}, overcall) == s,
    ));
  }
  rules.add(SaycRule(
    BidAction.pass(),
    BidMeaning(
        description: "Nothing suitable to reopen with (or a trap pass); defending"),
  ));
  return rules;
}

/// Action with both opponents having bid and our side silent so far
/// (including the balancing seat after opener's suit is raised).
List<SaycRule> sandwichActionRules(ContractBid firstBid, ContractBid secondBid) {
  final firstSuit = firstBid.trump!;
  final over = secondBid;
  final rules = <SaycRule>[];

  if (secondBid.trump == null && secondBid.count >= 3) {
    // Responder bid a notrump game or higher. That shows a strong hand (over
    // a weak opening too), so partner can't have enough for us to compete at
    // the four level. A double is for penalties.
    return [
      if (secondBid.count == 3)
        SaycRule(
          BidAction.double(),
          BidMeaning(
            description: "Penalty double of 3NT: 17+ HCP with "
                "a ${_suitNames[firstSuit]} stopper",
            hcp: const Range(low: 17),
          ),
          require: (h) => h.hasStopper(firstSuit),
        ),
      SaycRule(
        BidAction.pass(),
        BidMeaning(description: "Defending their notrump contract"),
      ),
    ];
  }

  if (secondBid.trump == null) {
    // Responder bid 1NT or 2NT: only the opening suit is really "theirs", so
    // act as over one suit, a level higher. 2NT shows game interest or
    // better, so competing over it needs more: a good suit or six cards to
    // overcall, and a very strong hand to double.
    final theirSuit = firstSuit;
    final over2nt = secondBid.count == 2;
    for (final s in Suit.values) {
      if (s == theirSuit) continue;
      final level = cheapestLevel(s, over);
      if (level > 3) continue;
      rules.add(SaycRule(
        BidAction.contract(level, s),
        BidMeaning(
          description: "Overcall over their notrump response: "
              "${over2nt ? 'good 5-card or 6+' : '5+'} ${_suitNames[s]}, "
              "opening values",
          totalPoints: const Range(low: 13),
          suitLengths: {s: const Range(low: 5)},
        ),
        ignoreInfo: true,
        require: (h) =>
            h.totalPoints >= 13 &&
            h.hcp <= 17 &&
            _overcallSuitChoice(h, {theirSuit}) == s &&
            (!over2nt || h.count(s) >= 6 || h.topHonorCount(s) >= 2),
      ));
    }
    rules.addAll([
      SaycRule(
        BidAction.double(),
        BidMeaning(
          description: over2nt
              ? "Takeout of the opening suit: 17+ HCP, any shape"
              : "Takeout of the opening suit "
                  "(support for the unbid suits, or 17+ any shape)",
          hcp: over2nt ? const Range(low: 17) : const Range(),
          totalPoints: over2nt ? const Range(low: 17) : const Range(low: 13),
          artificial: true,
        ),
        ignoreInfo: true,
        require: (h) =>
            (!over2nt &&
                h.totalPoints >= 13 &&
                h.count(theirSuit) <= 2 &&
                Suit.values
                    .where((s) => s != theirSuit)
                    .every((s) => h.count(s) >= 3)) ||
            h.hcp >= 17,
      ),
      SaycRule(
          BidAction.pass(),
          BidMeaning(
              description:
                  "No suitable action with both opponents bidding")),
    ]);
    return rules;
  }
  final secondSuit = secondBid.trump!;

  if (firstSuit == secondSuit) {
    // They bid and raised one suit.
    final theirSuit = firstSuit;
    for (final s in Suit.values) {
      if (s == theirSuit) continue;
      final level = cheapestLevel(s, over);
      if (level > 3) continue;
      rules.add(SaycRule(
        BidAction.contract(level, s),
        BidMeaning(
          description:
              "Overcall of their raised suit: 5+ ${_suitNames[s]}, opening values",
          totalPoints: const Range(low: 13),
          suitLengths: {s: const Range(low: 5)},
        ),
        ignoreInfo: true,
        require: (h) =>
            h.totalPoints >= 13 &&
            h.hcp <= 17 &&
            _overcallSuitChoice(h, {theirSuit}) == s,
      ));
    }
    // Over a weak two raised to three, a long suit is worth bidding at the
    // four level. Self-play scored double dummy strongly favored 4H over
    // passing or doubling with these hands. A minor at the four level was
    // better than passing but worse than a double, so it comes after it.
    // Over a limit raise, passing was as good.
    final fourLevelSuits = [
      if (firstBid.count == 2 && secondBid.count == 3)
        for (final s in Suit.values)
          if (s != theirSuit && cheapestLevel(s, over) == 4) s
    ];
    if (fourLevelSuits.contains(Suit.hearts)) {
      rules.add(SaycRule(
        BidAction.contract(4, Suit.hearts),
        BidMeaning(
          description: "Overcall of their raised weak two: "
              "6+ hearts with 13+ points, or 5 hearts with 16+",
          totalPoints: const Range(low: 13),
          suitLengths: {Suit.hearts: const Range(low: 5)},
        ),
        require: (h) =>
            (h.count(Suit.hearts) >= 6 || h.totalPoints >= 16) &&
            _overcallSuitChoice(h, {theirSuit}) == Suit.hearts,
      ));
    }
    // Doubling usually makes partner bid at a high level, so it only pays
    // when their raise can be weak: a single raise, a major opening
    // jumped to game, or a raise of a weak opening below game. After a limit
    // raise, or a weak opening raised to game, partner has too little. In
    // self-play scored double dummy, doubling then lost about 1 IMP and 5
    // IMPs respectively compared with passing, and 17+ HCP didn't make it a
    // winner.
    final limitRaise = firstBid.count == 1 && secondBid.count == 3;
    final gameRaise = secondBid.count >= _gameLevel(theirSuit);
    final preemptiveGameRaise =
        gameRaise && firstBid.count == 1 && _isMajor(theirSuit);
    final strongGameRaise = gameRaise && !preemptiveGameRaise;
    // Over 1M-P-4M the double gains less, and only if they rarely double us
    // when we go down, so it needs extra strength.
    final minHcp = preemptiveGameRaise ? 15 : 0;
    if (!limitRaise && !strongGameRaise) {
      rules.add(SaycRule(
        BidAction.double(),
        BidMeaning(
          description: "Takeout double of their raised suit "
              "(${preemptiveGameRaise ? '15+ HCP with ' : ''}"
              "support for the unbid suits, or 17+ any shape)",
          hcp: preemptiveGameRaise ? Range(low: minHcp) : null,
          totalPoints: Range(low: preemptiveGameRaise ? minHcp : 13),
          artificial: true,
        ),
        ignoreInfo: true,
        require: (h) =>
            (h.totalPoints >= 13 &&
                h.hcp >= minHcp &&
                h.count(theirSuit) <= 2 &&
                Suit.values
                    .where((s) => s != theirSuit)
                    .every((s) => h.count(s) >= 3)) ||
            h.hcp >= 17,
      ));
    }
    for (final s in fourLevelSuits) {
      if (_isMajor(s)) continue;
      rules.add(SaycRule(
        BidAction.contract(4, s),
        BidMeaning(
          description: "Overcall of their raised weak two: "
              "6+ ${_suitNames[s]}, 14+ points",
          totalPoints: const Range(low: 14),
          suitLengths: {s: const Range(low: 6)},
        ),
        require: (h) => _overcallSuitChoice(h, {theirSuit}) == s,
      ));
    }
  } else {
    // They bid two different suits.
    final unbid =
        Suit.values.where((s) => s != firstSuit && s != secondSuit).toList();
    rules.addAll([
      SaycRule(
        BidAction.double(),
        BidMeaning(
          description: "Takeout of their two suits: 4+ cards in both unbid suits",
          totalPoints: const Range(low: 13),
          artificial: true,
          suitLengths: {for (final s in unbid) s: const Range(low: 4)},
        ),
      ),
      SaycRule(
        BidAction.withBid(ContractBid(cheapestLevel(null, over), null)),
        BidMeaning(
          description: "Notrump overcall: balanced with stoppers in both their suits",
          hcp: const Range(low: 15, high: 18),
          balanced: true,
        ),
        require: (h) => h.hasStopper(firstSuit) && h.hasStopper(secondSuit),
      ),
    ]);
    for (final s in unbid) {
      final level = cheapestLevel(s, over);
      if (level > 3) continue;
      rules.add(SaycRule(
        BidAction.contract(level, s),
        BidMeaning(
          description: "Sandwich overcall: 5+ ${_suitNames[s]}, opening values",
          totalPoints: const Range(low: 13),
          suitLengths: {s: const Range(low: 5)},
        ),
        ignoreInfo: true,
        require: (h) =>
            h.totalPoints >= 13 &&
            h.hcp <= 17 &&
            _overcallSuitChoice(h, {firstSuit, secondSuit}) == s,
      ));
    }
  }
  rules.add(SaycRule(BidAction.pass(),
      BidMeaning(description: "No suitable action with both opponents bidding")));
  return rules;
}

/// Opener's rebid after partner's negative double (RHO passed).
List<SaycRule> negativeDoubleRebidRules(
    ContractBid opening, ContractBid overcall) {
  final mySuit = opening.trump!;
  final myName = _suitNames[mySuit]!;
  final overcallSuit = overcall.trump!;
  final rules = <SaycRule>[];

  // Bid the major partner's double implied, with 4-card support.
  for (final major in [Suit.hearts, Suit.spades]) {
    if (major == opening.trump || major == overcall.trump) continue;
    final level = cheapestLevel(major, overcall);
    final name = _suitNames[major]!;
    rules.addAll([
      SaycRule(
        BidAction.contract(level, major),
        BidMeaning(
          description: "Minimum opening with 4 $name",
          totalPoints: const Range(low: 12, high: 15),
          suitLengths: {major: const Range(low: 4)},
        ),
        ignoreInfo: true,
        require: (h) => h.count(major) >= 4 && h.totalPoints <= 15,
      ),
      SaycRule(
        BidAction.contract(level + 1 > 4 ? 4 : level + 1, major),
        BidMeaning(
          description: "Jump: 4 $name, extra values",
          totalPoints: const Range(low: 16, high: 18),
          suitLengths: {major: const Range(low: 4)},
        ),
        ignoreInfo: true,
        require: (h) => h.count(major) >= 4 && h.totalPoints <= 18,
      ),
      SaycRule(
        BidAction.contract(4, major),
        BidMeaning(
          description: "Game: 4 $name, maximum opening",
          totalPoints: const Range(low: 19, high: 21),
          suitLengths: {major: const Range(low: 4)},
        ),
        ignoreInfo: true,
        require: (h) => h.count(major) >= 4,
      ),
    ]);
  }
  final ntLevel = cheapestLevel(null, overcall);
  rules.addAll([
    // Notrump rebids are level-aware: below game the cheapest notrump is
    // a 12-14 minimum and the jump shows 18-19, but when the cheapest
    // notrump is already 3NT it commits to game and needs a real hand.
    if (ntLevel <= 2) ...[
      SaycRule(
        BidAction.withBid(ContractBid(ntLevel + 1, null)),
        BidMeaning(
            description: "18-19 balanced with a stopper",
            hcp: const Range(low: 18, high: 19),
            balanced: true),
        ignoreInfo: true,
        require: (h) =>
            h.isBalanced && h.hasStopper(overcallSuit) && h.hcp >= 18,
      ),
      // Unbounded above like the 12-14 rebid in _rebidAfterNewSuitRules:
      // stronger balanced hands opened 1NT, and off-book ones are
      // absorbed to keep the advertised range crisp for inference.
      SaycRule(
        BidAction.withBid(ContractBid(ntLevel, null)),
        BidMeaning(
            description: "12-14 balanced with a stopper",
            hcp: const Range(low: 12, high: 14),
            balanced: true),
        ignoreInfo: true,
        require: (h) => h.isBalanced && h.hasStopper(overcallSuit),
      ),
    ] else
      SaycRule(
        BidAction.noTrump(3),
        BidMeaning(
            description: "Game in notrump: 15+ with a stopper",
            hcp: const Range(low: 15)),
        ignoreInfo: true,
        require: (h) => h.hcp >= 15 && h.hasStopper(overcallSuit),
      ),
    SaycRule(
      BidAction.contract(cheapestLevel(mySuit, overcall), mySuit),
      BidMeaning(
        description: "6+ $myName, minimum opening",
        totalPoints: const Range(low: 12, high: 15),
        suitLengths: {mySuit: const Range(low: 6)},
      ),
      ignoreInfo: true,
      require: (h) => h.count(mySuit) >= 6 && h.totalPoints <= 15,
    ),
    if (_isMajor(mySuit))
      SaycRule(
        BidAction.contract(4, mySuit),
        BidMeaning(
          description: "Game rebid: self-sufficient $myName suit, 19+",
          totalPoints: const Range(low: 19),
          suitLengths: {mySuit: const Range(low: 6)},
        ),
        ignoreInfo: true,
        require: (h) => h.count(mySuit) >= 6 && h.totalPoints >= 19,
      ),
    SaycRule(
      BidAction.contract(cheapestLevel(mySuit, overcall) + 1, mySuit),
      BidMeaning(
        description: "6+ $myName, extra values",
        totalPoints: _isMajor(mySuit)
            ? const Range(low: 16, high: 18)
            : const Range(low: 16),
        suitLengths: {mySuit: const Range(low: 6)},
      ),
      ignoreInfo: true,
      require: (h) =>
          h.count(mySuit) >= 6 && (h.totalPoints <= 18 || !_isMajor(mySuit)),
    ),
  ]);
  for (final s in Suit.values) {
    if (s == mySuit || s == overcallSuit) continue;
    final level = cheapestLevel(s, overcall);
    if (level >= 3) continue;
    final isReverse = level >= 2 && _strainOrder(s) > _strainOrder(mySuit);
    rules.add(SaycRule(
      BidAction.contract(level, s),
      BidMeaning(
        description: "Second suit: 4+ ${_suitNames[s]}",
        totalPoints: isReverse
            ? const Range(low: 17, high: 21)
            : const Range(low: 12),
        suitLengths: {s: const Range(low: 4)},
      ),
      ignoreInfo: true,
      require: (h) =>
          _secondSuitChoice(h, mySuit, {mySuit, overcallSuit}, overcall) == s,
    ));
  }
  rules.add(SaycRule(
    BidAction.contract(cheapestLevel(mySuit, overcall), mySuit),
    BidMeaning(
      description: "Suit rebid, no better option",
      totalPoints: const Range(low: 12),
      suitLengths: {mySuit: Range(low: _isMajor(mySuit) ? 5 : 3)},
    ),
    ignoreInfo: true,
  ));
  return rules;
}

/// Responder's second call: we made a negative double, partner bid.
List<SaycRule> negativeDoubleResponseRebidRules(
    ContractBid opening, ContractBid overcall, ContractBid rebid,
    {ContractBid? over}) {
  // Opener's rebid is "cheapest" or a jump relative to the last bid before
  // it: the overcall, or the advancer's raise when they competed.
  final before = over ?? overcall;
  final oSuit = opening.trump!;
  final oMajor = _isMajor(oSuit);
  final oName = _suitNames[oSuit]!;
  final theirSuit = overcall.trump!;
  final implied = [Suit.hearts, Suit.spades]
      .where((m) => m != opening.trump && m != overcall.trump)
      .toList();

  if (rebid.trump != null && implied.contains(rebid.trump)) {
    final major = rebid.trump!;
    final name = _suitNames[major]!;
    if (rebid.count >= 4) {
      return _passOnly("Game reached; nothing more to say");
    }
    // Without four-card support (a strong double with the other major):
    // 3NT with their suit stopped, else show the other major naturally
    // (forcing, since the double promised another bid).
    final otherMajor = implied.where((m) => m != major).firstOrNull;
    final noFit = <SaycRule>[
      if (cheapestLevel(null, rebid) <= 3)
        SaycRule(
          BidAction.noTrump(3),
          BidMeaning(
              description:
                  "No $name fit: game in notrump with ${_suitNames[theirSuit]} stopped",
              totalPoints: const Range(low: 13)),
          ignoreInfo: true,
          require: (h) =>
              h.count(major) < 4 &&
              h.totalPoints >= 13 &&
              h.hasStopper(theirSuit),
        ),
      if (otherMajor != null && cheapestLevel(otherMajor, rebid) <= 3)
        SaycRule(
          BidAction.contract(cheapestLevel(otherMajor, rebid), otherMajor),
          BidMeaning(
            description:
                "No $name fit: 4+ ${_suitNames[otherMajor]}, 13+ points, forcing",
            totalPoints: const Range(low: 13),
            suitLengths: {otherMajor: const Range(low: 4)},
          ),
          ignoreInfo: true,
          require: (h) =>
              h.count(major) < 4 &&
              h.totalPoints >= 13 &&
              h.count(otherMajor) >= 4,
        ),
    ];
    if (rebid.count == cheapestLevel(major, before)) {
      // Partner 13-15.
      return [
        SaycRule(
          BidAction.pass(),
          BidMeaning(
              description: "Minimum negative double, no game interest",
              totalPoints: const Range(low: 6, high: 9)),
          ignoreInfo: true,
          require: (h) => h.totalPoints <= 9,
        ),
        ...noFit,
        SaycRule(
          BidAction.contract(rebid.count + 1, major),
          BidMeaning(
            description: "Inviting game in $name",
            totalPoints: const Range(low: 10, high: 12),
            suitLengths: {major: const Range(low: 4)},
          ),
          ignoreInfo: true,
          require: (h) => h.totalPoints <= 12,
        ),
        SaycRule(
          BidAction.contract(4, major),
          BidMeaning(
            description: "Bidding game in $name",
            totalPoints: const Range(low: 13),
            suitLengths: {major: const Range(low: 4)},
          ),
          ignoreInfo: true,
        ),
      ];
    }
    // Partner jumped, 16-18.
    return [
      ...noFit,
      // With only three-card support and nothing else to say, the 4-3 fit
      // is game with 29+ combined.
      SaycRule(
        BidAction.contract(4, major),
        BidMeaning(
          description: "Game in the 4-3 $name fit opposite the jump",
          totalPoints: const Range(low: 13),
          suitLengths: {major: const Range(low: 3, high: 3)},
        ),
        ignoreInfo: true,
        require: (h) => h.count(major) == 3 && h.totalPoints >= 13,
      ),
      SaycRule(
        BidAction.contract(4, major),
        BidMeaning(
          description: "Accepting the invitation",
          totalPoints: const Range(low: 8),
          suitLengths: {major: const Range(low: 4)},
        ),
      ),
      SaycRule(
        BidAction.pass(),
        BidMeaning(
            description: "Declining the invitation",
            totalPoints: const Range(low: 6, high: 7)),
        ignoreInfo: true,
      ),
    ];
  }
  if (rebid.trump == null) {
    if (rebid.count >= 3) {
      return _passOnly("Respecting partner's game decision");
    }
    if (rebid.count == cheapestLevel(null, before)) {
      // 12-14.
      return [
        SaycRule(
          BidAction.pass(),
          BidMeaning(
              description: "No game interest",
              totalPoints: const Range(low: 6, high: 10)),
          ignoreInfo: true,
          require: (h) => h.totalPoints <= 10,
        ),
        SaycRule(
          BidAction.withBid(ContractBid(rebid.count + 1, null)),
          BidMeaning(
              description: "Inviting game",
              totalPoints: const Range(low: 11, high: 12)),
          ignoreInfo: true,
          require: (h) => h.totalPoints <= 12,
        ),
        SaycRule(
          BidAction.noTrump(3),
          BidMeaning(
              description: "Bidding game", totalPoints: const Range(low: 13)),
          ignoreInfo: true,
        ),
      ];
    }
    // Jump, 18-19.
    return [
      SaycRule(
        BidAction.noTrump(3),
        BidMeaning(
            description: "Raising to game", totalPoints: const Range(low: 8)),
      ),
      SaycRule(
        BidAction.pass(),
        BidMeaning(
            description: "Minimum for the double",
            totalPoints: const Range(low: 6, high: 7)),
        ignoreInfo: true,
      ),
    ];
  }
  if (rebid.trump == oSuit) {
    if (rebid.count > cheapestLevel(oSuit, before)) {
      // Opener jumped in his own suit, showing 16+: drive to game with
      // 10+ instead of the usual 13.
      return [
        SaycRule(
          BidAction.pass(),
          BidMeaning(
              description: "Declining opposite opener's jump rebid",
              totalPoints: const Range(low: 6, high: 9)),
          ignoreInfo: true,
          require: (h) => h.totalPoints <= 9,
        ),
        if (cheapestLevel(null, rebid) <= 3)
          SaycRule(
            BidAction.noTrump(3),
            BidMeaning(
                description: "Bidding game with a stopper",
                totalPoints: const Range(low: 10)),
            ignoreInfo: true,
            require: (h) => h.hasStopper(theirSuit),
          ),
        if (oMajor)
          SaycRule(
            BidAction.contract(4, oSuit),
            BidMeaning(
                description: "Bidding game",
                totalPoints: const Range(low: 10),
                suitLengths: {oSuit: const Range(low: 2)}),
            ignoreInfo: true,
            require: (h) => h.count(oSuit) >= 2,
          )
        else
          SaycRule(
            BidAction.contract(5, oSuit),
            BidMeaning(
                description: "Raising to game in $oName",
                totalPoints: const Range(low: 10),
                suitLengths: {oSuit: const Range(low: 3)}),
            ignoreInfo: true,
            require: (h) => h.count(oSuit) >= 3,
          ),
        SaycRule(
            BidAction.pass(),
            BidMeaning(
                description: "No clear direction; settling for a partscore"),
            ignoreInfo: true),
      ];
    }
    final rules = <SaycRule>[
      SaycRule(
        BidAction.pass(),
        BidMeaning(
            description: "Minimum negative double, no game interest",
            totalPoints: const Range(low: 6, high: 10)),
        ignoreInfo: true,
        require: (h) => h.totalPoints <= 10,
      ),
    ];
    if (rebid.count == 2) {
      rules.add(SaycRule(
        BidAction.noTrump(2),
        BidMeaning(
            description: "Inviting game with a stopper",
            totalPoints: const Range(low: 11, high: 12)),
        ignoreInfo: true,
        require: (h) => h.totalPoints <= 12 && h.hasStopper(theirSuit),
      ));
    }
    if (oMajor) {
      rules.add(SaycRule(
        BidAction.contract(4, oSuit),
        BidMeaning(
            description: "Bidding game", totalPoints: const Range(low: 13)),
        ignoreInfo: true,
        require: (h) => h.count(oSuit) >= 2 && h.totalPoints >= 13,
      ));
    }
    if (cheapestLevel(null, rebid) <= 3) {
      rules.add(SaycRule(
        BidAction.noTrump(3),
        BidMeaning(
            description: "Bidding game with a stopper",
            totalPoints: const Range(low: 13)),
        ignoreInfo: true,
        require: (h) => h.totalPoints >= 13 && h.hasStopper(theirSuit),
      ));
    }
    if (rebid.count + 1 < _gameLevel(oSuit)) {
      rules.add(SaycRule(
        BidAction.contract(rebid.count + 1, oSuit),
        BidMeaning(
          description: "Inviting game in $oName: 3+ support",
          totalPoints: const Range(low: 11, high: 13),
          suitLengths: {oSuit: const Range(low: 3)},
        ),
        ignoreInfo: true,
        require: (h) => h.totalPoints <= 13 && h.count(oSuit) >= 3,
      ));
    }
    if (!oMajor && rebid.count < 5) {
      // Game values, support, and no stopper for notrump: five of the
      // minor opposite opener's long suit.
      rules.add(SaycRule(
        BidAction.contract(5, oSuit),
        BidMeaning(
          description: "Game in $oName: 3+ support, no stopper for notrump",
          totalPoints: const Range(low: 14),
          suitLengths: {oSuit: const Range(low: 3)},
        ),
        ignoreInfo: true,
        require: (h) => h.totalPoints >= 14 && h.count(oSuit) >= 3,
      ));
    }
    if (!oMajor && rebid.count == 4) {
      rules.add(SaycRule(
        BidAction.contract(5, oSuit),
        BidMeaning(
            description: "Raising to game in $oName",
            totalPoints: const Range(low: 13)),
        ignoreInfo: true,
        require: (h) => h.totalPoints >= 13,
      ));
    }
    rules.add(SaycRule(
        BidAction.pass(),
        BidMeaning(
            description: "No clear direction; settling for a partscore"),
        ignoreInfo: true));
    return rules;
  }
  // Partner bid a second suit (not the implied major).
  final second = rebid.trump!;
  final sName = _suitNames[second]!;
  final rules = <SaycRule>[];
  if (_isMajor(second)) {
    rules.add(SaycRule(
      BidAction.contract(4, second),
      BidMeaning(
        description: "Raise to game: 4+ $sName",
        totalPoints: const Range(low: 13),
        suitLengths: {second: const Range(low: 4)},
      ),
      ignoreInfo: true,
      require: (h) => h.count(second) >= 4,
    ));
  }
  rules.addAll([
    SaycRule(
      BidAction.contract(rebid.count + 1 > 4 ? 4 : rebid.count + 1, second),
      BidMeaning(
        description: "Invitational raise: 4+ $sName",
        totalPoints: const Range(low: 10, high: 12),
        suitLengths: {second: const Range(low: 4)},
      ),
      ignoreInfo: true,
      require: (h) =>
          h.count(second) >= 4 && h.totalPoints >= 10 && h.totalPoints <= 12,
    ),
    SaycRule(
      BidAction.pass(),
      BidMeaning(
          description: "Content with $sName",
          totalPoints: const Range(low: 6, high: 9)),
      ignoreInfo: true,
      require: (h) => h.totalPoints <= 9 && h.count(second) >= h.count(oSuit),
    ),
    SaycRule(
      BidAction.contract(cheapestLevel(oSuit, rebid), oSuit),
      BidMeaning(
          description: "Preference to $oName",
          totalPoints: const Range(low: 6, high: 9)),
      ignoreInfo: true,
      require: (h) => h.totalPoints <= 9,
    ),
    SaycRule(
      BidAction.noTrump(3),
      BidMeaning(
          description: "Bidding game with a stopper",
          totalPoints: const Range(low: 13)),
      ignoreInfo: true,
      require: (h) => h.totalPoints >= 13 && h.hasStopper(theirSuit),
    ),
  ]);
  if (cheapestLevel(null, rebid) <= 2) {
    rules.add(SaycRule(
      BidAction.noTrump(2),
      BidMeaning(
          description: "Inviting game with a stopper",
          totalPoints: const Range(low: 10, high: 12)),
      ignoreInfo: true,
      require: (h) => h.totalPoints <= 12 && h.hasStopper(theirSuit),
    ));
  }
  rules.add(SaycRule(BidAction.pass(),
      BidMeaning(description: "Nothing suitable"),
      ignoreInfo: true));
  return rules;
}

/// Partner passed over LHO's bid; responder may compete once more.
List<SaycRule> competitiveRebidRules(ContractBid opening, BidAction rhoAction,
    BidAction myResponse, ContractBid lastBid) {
  final oSuit = opening.trump!;
  final rules = <SaycRule>[];
  final myBid =
      myResponse.bidOrNull;
  if (myBid != null && myBid.trump == oSuit) {
    final level = cheapestLevel(oSuit, lastBid);
    if (level <= 3) {
      rules.add(SaycRule(
        BidAction.contract(level, oSuit),
        BidMeaning(
          description:
              "Competing with 4+ ${_suitNames[oSuit]} (law of total tricks)",
          totalPoints: const Range(low: 6, high: 10),
          suitLengths: {oSuit: const Range(low: 4)},
        ),
        ignoreInfo: true,
        require: (h) => h.count(oSuit) >= 4 && h.totalPoints <= 10,
      ));
    }
  } else if (myBid != null && myBid.trump != null) {
    final mySuit = myBid.trump!;
    final level = cheapestLevel(mySuit, lastBid);
    if (level <= 3) {
      rules.add(SaycRule(
        BidAction.contract(level, mySuit),
        BidMeaning(
          description: "Competing with a 6+ card ${_suitNames[mySuit]} suit",
          suitLengths: {mySuit: const Range(low: 6)},
        ),
        ignoreInfo: true,
        require: (h) => h.count(mySuit) >= 6,
      ));
    }
  } else if (myResponse.isDouble &&
      rhoAction.isSuitBid) {
    for (final major in [Suit.hearts, Suit.spades]) {
      if (major == opening.trump || major == rhoAction.bid.trump) {
        continue;
      }
      final level = cheapestLevel(major, lastBid);
      if (level <= 3) {
        rules.add(SaycRule(
          BidAction.contract(level, major),
          BidMeaning(
            description: "Competing with 5+ ${_suitNames[major]}",
            totalPoints: const Range(low: 10),
            suitLengths: {major: const Range(low: 5)},
          ),
          ignoreInfo: true,
          require: (h) => h.count(major) >= 5 && h.totalPoints >= 10,
        ));
      }
    }
  }
  // Value-showing actions: with an opener opposite, 11+ must not sell out
  // to a low contract.
  final enemySuits = <Suit>{
    if (rhoAction.isSuitBid)
      rhoAction.bid.trump!,
    if (lastBid.trump != null) lastBid.trump!,
  };
  final ntLevel = cheapestLevel(null, lastBid);
  if (ntLevel <= 3) {
    rules.add(SaycRule(
      BidAction.noTrump(3),
      BidMeaning(
          description: "Game in notrump: 13+ with their suit stopped",
          totalPoints: const Range(low: 13)),
      ignoreInfo: true,
      require: (h) => h.totalPoints >= 13 && enemySuits.every(h.hasStopper),
    ));
  }
  if (ntLevel <= 2) {
    rules.add(SaycRule(
      BidAction.noTrump(ntLevel),
      BidMeaning(
          description: "Natural: 11-12 with their suit stopped",
          totalPoints: const Range(low: 11, high: 12)),
      ignoreInfo: true,
      require: (h) =>
          h.totalPoints >= 11 &&
          h.totalPoints <= 12 &&
          enemySuits.every(h.hasStopper),
    ));
  }
  rules.add(SaycRule(
    BidAction.double(),
    BidMeaning(
        description: "Action double: 11+, no clear bid "
            "(partner may pass for penalty)",
        totalPoints: const Range(low: 11)),
    ignoreInfo: true,
    require: (h) => h.totalPoints >= 11,
  ));
  rules.add(SaycRule(BidAction.pass(),
      BidMeaning(description: "Nothing more to say; defending")));
  return rules;
}

/// Opener's choice after passing the overcall and hearing partner's
/// action double: convert to penalties with trump length, else pull to
/// the cheapest fit.
List<SaycRule> actionDoubleAdvanceRules(
    ContractBid opening, ContractBid response, ContractBid theirBid) {
  final theirSuit = theirBid.trump!;
  final oSuit = opening.trump!;
  final rSuit = response.trump;
  return [
    // The action double showed only 11+ with no clear bid, so converting
    // needs real trump tricks: four trumps, or three with honors sitting
    // over declarer. A doubleton pulls to the cheapest fit below.
    SaycRule(
      BidAction.pass(),
      BidMeaning(
          description:
              "Converting the double to penalties with trump tricks",
          suitLengths: {theirSuit: const Range(low: 3)}),
      ignoreInfo: true,
      require: (h) =>
          h.count(theirSuit) >= 4 ||
          (h.count(theirSuit) == 3 && h.suitHcp(theirSuit) >= 4),
    ),
    if (rSuit != null &&
        rSuit != theirSuit &&
        cheapestLevel(rSuit, theirBid) <= 3)
      SaycRule(
        BidAction.contract(cheapestLevel(rSuit, theirBid), rSuit),
        BidMeaning(
          description: "Pulling the double: 3+ ${_suitNames[rSuit]}",
          suitLengths: {rSuit: const Range(low: 3)},
        ),
        ignoreInfo: true,
        require: (h) => h.count(rSuit) >= 3,
      ),
    if (cheapestLevel(oSuit, theirBid) <= 3)
      SaycRule(
        BidAction.contract(cheapestLevel(oSuit, theirBid), oSuit),
        BidMeaning(
          description: "Pulling the double: rebidding ${_suitNames[oSuit]}",
          suitLengths: {oSuit: const Range(low: 4)},
        ),
        ignoreInfo: true,
        require: (h) => h.count(oSuit) >= 4,
      ),
    SaycRule(BidAction.pass(),
        BidMeaning(description: "No better spot; defending"),
        ignoreInfo: true),
  ];
}

// ---------------------------------------------------------------------------
// Fallback bidder: generic decisions outside the rule tables
// ---------------------------------------------------------------------------

/// Accumulated constraints partner has shown, from the caller's perspective.
BidMeaning? partnerShown(List<BidAction> calls) {
  final n = calls.length;
  BidMeaning? result;
  for (int i = 0; i < n; i++) {
    if ((n - i) % 4 != 2) continue;
    BidMeaning? meaning;
    try {
      meaning = describeSaycCall(calls.sublist(0, i), calls[i]);
    } on StateError {
      meaning = null;
    }
    if (meaning == null) continue;
    result = result == null ? meaning : result.intersectedWith(meaning);
  }
  return result;
}

/// A reasonable generic call for auction positions outside the rule tables.
///
/// Combines the hand with partner's accumulated constraints: bid game with
/// 25+ combined points (preferring a known 8-card fit, then a six-card
/// major of our own, else 3NT with stoppers in the opponents' suits),
/// compete to the level of the combined trump count (law of total tricks),
/// double for penalty with a strong trump stack over their 2-level+
/// contract or when they preempt into 23+ combined points, and otherwise
/// pass. It never initiates slams.
SaycBid fallbackBid(List<SuitedCard> hand, List<BidAction> calls) {
  final analysis = HandAnalysis(hand);
  final partner = partnerShown(calls);

  int partnerMinPoints() {
    if (partner == null) return 0;
    final t = partner.totalPoints?.low ?? 0;
    final h = partner.hcp?.low ?? 0;
    return t > h ? t : h;
  }

  int partnerMinLength(Suit suit) =>
      partner?.suitLengths[suit]?.low ?? 0;

  final myTotal = analysis.totalPoints;
  final combined = myTotal + partnerMinPoints();
  final n = calls.length;

  final lastIndex = _lastBidIndex(calls);
  SaycBid result(BidAction action, String description) =>
      SaycBid(action, BidMeaning(description: description));
  if (lastIndex == null) {
    return result(BidAction.pass(), "Fallback: nothing to act on");
  }
  final lastBid = calls[lastIndex].bid;
  final ours = (n - lastIndex) % 2 == 0;

  // The opponents' suits, leaving out cue bids of a suit our side bid
  // first (Michaels, a cue-bid raise).
  final ourSuits = <Suit>{};
  final enemySuits = <Suit>{};
  for (int i = 0; i < n; i++) {
    final suit = calls[i].bidOrNull?.trump;
    if (suit == null) continue;
    if ((n - i) % 2 == 0) {
      ourSuits.add(suit);
    } else if (!ourSuits.contains(suit)) {
      enemySuits.add(suit);
    }
  }

  Suit? findBestFit() {
    final candidates = Suit.values
        .where((s) => analysis.count(s) + partnerMinLength(s) >= 8)
        .toList();
    if (candidates.isEmpty) return null;
    Suit best = candidates[0];
    for (final s in candidates.skip(1)) {
      final cs = analysis.count(s) + partnerMinLength(s);
      final cb = analysis.count(best) + partnerMinLength(best);
      if (cs > cb ||
          (cs == cb &&
              ((_isMajor(s) && !_isMajor(best)) ||
                  (_isMajor(s) == _isMajor(best) &&
                      _strainOrder(s) > _strainOrder(best))))) {
        best = s;
      }
    }
    return best;
  }

  // A long major of our own (six or more cards) is the trump suit even
  // with no support promised: play game there rather than in 3NT
  // (partner may hold a void, but the suit's tricks need no entries and
  // ruffs protect the weak side).
  SaycBid? longMajorGame() {
    for (final major in [Suit.spades, Suit.hearts]) {
      if (analysis.count(major) >= 6 &&
          !enemySuits.contains(major) &&
          cheapestLevel(major, lastBid) <= 4) {
        return result(BidAction.contract(4, major),
            "Fallback: game in our long ${_suitNames[major]} suit");
      }
    }
    return null;
  }

  if (ours) {
    if (lastBid.count >= _gameLevel(lastBid.trump)) {
      return result(BidAction.pass(), "Fallback: game already reached; passing");
    }
    if (combined >= 25) {
      // Game in a minor needs eleven tricks: prefer nine in notrump unless
      // clearly strong (28+ combined) with an unbalanced hand.
      SaycBid? minorGame(Suit minor) {
        if (combined >= 28 &&
            !analysis.isBalanced &&
            cheapestLevel(minor, lastBid) <= 5) {
          return result(BidAction.contract(5, minor),
              "Fallback: bidding game in our minor fit");
        }
        if (cheapestLevel(null, lastBid) <= 3) {
          return result(BidAction.noTrump(3),
              "Fallback: 3NT over game in a minor");
        }
        if (combined >= 28 && cheapestLevel(minor, lastBid) <= 5) {
          return result(BidAction.contract(5, minor),
              "Fallback: bidding game in our minor fit");
        }
        return null;
      }

      if (lastBid.trump != null && analysis.count(lastBid.trump!) >= 4) {
        if (_isMajor(lastBid.trump!)) {
          return result(BidAction.contract(4, lastBid.trump!),
              "Fallback: raising to game (25+ combined points, 4+ support)");
        }
        final g = minorGame(lastBid.trump!);
        if (g != null) return g;
      }
      final fit = findBestFit();
      if (fit != null && cheapestLevel(fit, lastBid) <= _gameLevel(fit)) {
        if (_isMajor(fit)) {
          return result(BidAction.contract(4, fit),
              "Fallback: bidding game in our known fit");
        }
        final g = minorGame(fit);
        if (g != null) return g;
      }
      final longMajor = longMajorGame();
      if (longMajor != null) return longMajor;
      if (cheapestLevel(null, lastBid) <= 3) {
        return result(BidAction.noTrump(3),
            "Fallback: bidding 3NT (25+ combined points)");
      }
    }
    return result(BidAction.pass(), "Fallback: no reason to bid on");
  }

  // The opponents hold the contract.
  final alreadyDoubled = calls
      .sublist(lastIndex + 1)
      .any((c) => c.isDouble || c.isRedouble);
  if (!alreadyDoubled &&
      lastBid.trump != null &&
      lastBid.count >= 2 &&
      analysis.count(lastBid.trump!) >= 4 &&
      analysis.suitHcp(lastBid.trump!) >= 6 &&
      myTotal >= 10) {
    return result(BidAction.double(),
        "Fallback: penalty double with strong trumps in their suit");
  }
  final fit = findBestFit();
  if (fit != null) {
    final trumps = analysis.count(fit) + partnerMinLength(fit);
    final level = cheapestLevel(fit, lastBid);
    if (combined >= 25 && level <= _gameLevel(fit)) {
      if (_isMajor(fit)) {
        return result(BidAction.contract(4, fit),
            "Fallback: bidding game in our major fit");
      }
      final longMajor = longMajorGame();
      if (longMajor != null) return longMajor;
      if (enemySuits.every(analysis.hasStopper) &&
          cheapestLevel(null, lastBid) <= 3) {
        return result(BidAction.noTrump(3),
            "Fallback: 3NT with stoppers in their suits");
      }
      return result(BidAction.contract(5, fit),
          "Fallback: bidding game in our minor fit");
    }
    if (level <= trumps - 6 && level < _gameLevel(fit) && myTotal >= 6) {
      return result(BidAction.contract(level, fit),
          "Fallback: competing to the level of our combined trumps");
    }
  }
  if (combined >= 25) {
    final longMajor = longMajorGame();
    if (longMajor != null) return longMajor;
  }
  if (combined >= 25 &&
      enemySuits.isNotEmpty &&
      enemySuits.every(analysis.hasStopper) &&
      cheapestLevel(null, lastBid) <= 3) {
    return result(
        BidAction.noTrump(3), "Fallback: 3NT with stoppers in their suits");
  }
  // Doubling on combined strength is for a genuine preempt (their side's
  // only bid); once they've bid twice they've shown values and a fit, and
  // the double needs some defense in their suit.
  final theirContractBids = [
    for (int i = 0; i < n; i++)
      if ((n - i) % 2 == 1 && calls[i].isBid) i
  ].length;
  final theirSuit = lastBid.trump;
  final trumpDefense = theirSuit == null ||
      (analysis.count(theirSuit) >= 3 && analysis.suitHcp(theirSuit) >= 3);
  if (lastBid.count >= 3 &&
      combined >= 23 &&
      !alreadyDoubled &&
      (theirContractBids == 1 || trumpDefense)) {
    return result(BidAction.double(),
        "Fallback: doubling their preempt on combined strength");
  }
  return result(BidAction.pass(), "Fallback: nothing suitable; defending");
}

// ---------------------------------------------------------------------------
// Auction dispatch and public API
// ---------------------------------------------------------------------------

/// The ordered candidate rules for the next call in this auction, or null if
/// the position has not been ported yet (callers should fall back to the
/// legacy engine). Throws [StateError] if the auction is already over.
/// [rules] with each one matching only hands that satisfy its stated
/// meaning, for positions where interference can skip the rung a rule's
/// own requirements assumed came first.
List<SaycRule> _heldToMeaning(List<SaycRule> rules) => [
      for (final r in rules)
        SaycRule(r.action, r.meaning, require: r.require)
    ];

/// Blackwood in a contested auction, where the position-specific tables
/// don't reach: answering partner's 4NT and placing the contract after
/// partner's answer. 4NT counts as Blackwood when the bid before it was
/// ours (not a takeout 4NT over their bid) and our side hasn't bid
/// notrump; the opponents must have passed since.
List<SaycRule>? _contestedBlackwoodRules(List<BidAction> calls) {
  final n = calls.length;
  bool ours(int i) => (n - i) % 2 == 0;
  bool isBlackwood(int ask) {
    if (calls[ask] != BidAction.noTrump(4)) return false;
    final previous = _lastBidIndex(calls, ask);
    if (previous == null || ours(previous) != ours(ask)) return false;
    for (int i = 0; i < ask; i++) {
      if (ours(i) == ours(ask) &&
          calls[i].isBid &&
          calls[i].bid.trump == null) {
        return false;
      }
    }
    return true;
  }

  // A double of 4NT or of the answer changes nothing here.
  bool quiet(int i) =>
      calls[i].isPass || calls[i].isDouble;
  // Partner asked; the opponent passed (or doubled).
  if (n >= 2 && quiet(n - 1) && isBlackwood(n - 2)) {
    return blackwoodAnswerRules();
  }
  // We asked, partner answered, the opponents passed: place the contract
  // in the suit both of us bid most recently (else partner's last suit).
  if (n >= 4 && quiet(n - 3) && quiet(n - 1) && isBlackwood(n - 4)) {
    Suit? trump;
    final mine = <Suit>{};
    final partners = <Suit>{};
    for (int i = 0; i < n - 4; i++) {
      final c = calls[i];
      if (!c.isBid || c.bid.trump == null) {
        continue;
      }
      if ((n - i) % 4 == 0) mine.add(c.bid.trump!);
      if ((n - i) % 4 == 2) partners.add(c.bid.trump!);
    }
    for (int i = n - 5; i >= 0 && trump == null; i--) {
      final c = calls[i];
      if (ours(i) &&
          c.isSuitBid &&
          mine.contains(c.bid.trump) &&
          partners.contains(c.bid.trump)) {
        trump = c.bid.trump;
      }
    }
    for (int i = n - 5; i >= 0 && trump == null; i--) {
      final c = calls[i];
      if ((n - i) % 4 == 2 &&
          c.isSuitBid) {
        trump = c.bid.trump;
      }
    }
    if (trump == null) return null;
    return blackwoodPlacementRules(
        BidAction.pass(), BidAction.pass(), BidAction.pass(), calls[n - 2],
        trumpOverride: trump);
  }
  return null;
}

/// The auction as seen by the player about to call. Positions are named
/// from the opening: [overcall] is the next seat's call (the opener's LHO),
/// [response] the opener's partner's, [advance] the overcaller's partner's,
/// then each player's later calls in turn. [back] counts back from the
/// caller: back(1) is the call just made (RHO's), back(2) partner's.
class _Auction {
  final List<BidAction> calls;
  final int n;

  /// Index of the opening bid (the first call that isn't a pass).
  final int first;

  /// Non-pass calls by the caller, partner, and the opponents, in order.
  final List<BidAction> my, partner, opp;

  _Auction(this.calls, this.first)
      : n = calls.length,
        my = _actionsOf(calls, 0),
        partner = _actionsOf(calls, 2),
        opp = [
          for (int i = 0; i < calls.length; i++)
            if ((calls.length - i) % 2 == 1 && !calls[i].isPass) calls[i]
        ];

  /// Non-pass calls by the seat [seatsBack] before the caller (0 is the
  /// caller, 2 partner).
  static List<BidAction> _actionsOf(List<BidAction> calls, int seatsBack) => [
        for (int i = 0; i < calls.length; i++)
          if ((calls.length - i) % 4 == seatsBack && !calls[i].isPass) calls[i]
      ];

  BidAction get opening => calls[first];
  bool get theyOpened => (n - first) % 2 == 1;
  bool get partnerOpened => (n - first) % 4 == 2;

  /// Calls made since (and including) the opening.
  int get sinceOpening => n - first;

  /// The call [k] seats after the opening (0 is the opening itself).
  BidAction at(int k) => calls[first + k];
  BidAction get overcall => at(1);
  BidAction get response => at(2);
  BidAction get advance => at(3);
  BidAction get openerRebid => at(4);
  BidAction get overcallerRebid => at(5);
  BidAction get responderRebid => at(6);
  BidAction get advancerRebid => at(7);
  BidAction get openerThirdCall => at(8);
  BidAction get responderThirdCall => at(10);
  BidAction get openerFourthCall => at(12);

  /// The call made [k] calls ago (1 is RHO's last call, 2 partner's).
  BidAction back(int k) => calls[n - k];

  /// The latest contract bid before index [end] (default: the whole
  /// auction so far).
  ContractBid? lastBid([int? end]) {
    final i = _lastBidIndex(calls, end);
    return i == null ? null : calls[i].bid;
  }

  /// Index of the first non-pass call by the seat [seatsBack] before the
  /// caller (0 the caller, 2 partner), or -1.
  int firstActionIndex(int seatsBack) {
    for (int i = 0; i < n; i++) {
      if ((n - i) % 4 == seatsBack && !calls[i].isPass) return i;
    }
    return -1;
  }

  /// Whether the call at [i] came after two passes (the balancing seat).
  bool afterTwoPasses(int i) =>
      i >= 2 && calls[i - 1].isPass && calls[i - 2].isPass;
}

/// Our Jacoby transfer over partner's 1NT (opening or overcall) was doubled
/// and partner passed: complete it ourselves rather than leave the side
/// playing the transfer suit (usually theirs) doubled.
List<SaycRule>? _doubledTransferRescueRules(List<BidAction> calls) {
  final n = calls.length;
  bool firstActionOf(int index) =>
      [for (int i = index % 4; i < index; i += 4) calls[i]]
          .every((c) => c.isPass);
  if (n >= 6 &&
      calls[n - 6] == BidAction.noTrump(1) &&
      firstActionOf(n - 6) &&
      firstActionOf(n - 4) &&
      calls[n - 5].isPass &&
      (calls[n - 4] == BidAction.contract(2, Suit.diamonds) ||
          calls[n - 4] == BidAction.contract(2, Suit.hearts)) &&
      calls[n - 3].isDouble &&
      calls[n - 2].isPass &&
      calls[n - 1].isPass) {
    final target = calls[n - 4] == BidAction.contract(2, Suit.diamonds)
        ? Suit.hearts
        : Suit.spades;
    return [
      SaycRule(
        BidAction.contract(2, target),
        BidMeaning(
          description:
              "Completing our doubled transfer: 5+ ${_suitNames[target]}",
          suitLengths: {target: const Range(low: 5)},
        ),
        ignoreInfo: true,
      ),
    ];
  }
  return null;
}

List<SaycRule>? saycRulesForAuction(List<BidAction> calls) {
  final n = calls.length;
  if (n >= 4 && calls.sublist(n - 3).every((c) => c.isPass)) {
    throw StateError("The auction is already over");
  }
  final first = calls.indexWhere((c) => !c.isPass);
  if (first < 0) return openingRules();

  final rescue = _doubledTransferRescueRules(calls);
  if (rescue != null) return rescue;

  final a = _Auction(calls, first);
  if (a.opp.isNotEmpty) {
    final blackwood = _contestedBlackwoodRules(calls);
    if (blackwood != null) return blackwood;
  }
  if (a.theyOpened) return _defenderRules(a);
  if (a.partnerOpened) return _responderSideRules(a);
  return _openerSideRules(a);
}

/// An opponent opened: overcalls, doubles, and their continuations.
List<SaycRule>? _defenderRules(_Auction a) {
  if (!a.opening.isBid) return null;
  final openBid = a.opening.bid;
  final my = a.my, partner = a.partner, opp = a.opp;

  // Our side's Michaels or unusual 2NT: its own advance and rebid tables,
  // then the fallback (which bids from the stated meanings).
  final twoSuited =
      a.sinceOpening >= 2 ? _twoSuitedShown(a.opening, a.overcall) : null;
  if (twoSuited != null) {
    final mine = (a.n - a.first - 1) % 4 == 0;
    final last = a.lastBid()!;
    if (!mine && my.isEmpty && partner.length == 1) {
      return _twoSuitedAdvanceRules(openBid, twoSuited, last,
          free: !(a.back(1).isPass || a.back(1).isDouble));
    }
    if (!mine &&
        my.length == 1 &&
        my[0] == BidAction.noTrump(2) &&
        partner.length == 2 &&
        a.back(2) == partner[1] &&
        partner[1].isSuitBid &&
        !_isMajor(partner[1].bid.trump!) &&
        (a.back(1).isPass || a.back(1).isDouble)) {
      return _twoSuitedAskContinuationRules(
          openBid, partner[1].bid.trump!, last);
    }
    if (mine && my.length == 1 && partner.length == 1 && partner[0].isBid) {
      return _twoSuitedRebidRules(twoSuited, partner[0].bid, last);
    }
    if (mine && my.length == 1 && partner.isEmpty) {
      return _passOnly("Two-suiter described; partner declined to bid");
    }
    return null;
  }

  if (partner.isEmpty && my.isEmpty) {
    if (opp.length == 1) {
      // If the call before us was a pass (their opening was followed by
      // two passes), we're in the balancing seat.
      return directActionRules(openBid, balancing: a.back(1).isPass);
    }
    if (opp.length == 2 && opp[0].isSuitBid && opp[1].isBid) {
      return sandwichActionRules(opp[0].bid, opp[1].bid);
    }
    return null;
  }
  if (partner.length == 1 &&
      my.isEmpty &&
      opp.length == 2 &&
      partner[0] == BidAction.noTrump(1) &&
      a.back(1).isDouble &&
      a.back(2) == partner[0]) {
    // Partner's 1NT overcall was doubled for penalties.
    return oneNtOvercallDoubledRules(openBid);
  }
  if (partner.length == 1 &&
      my.isEmpty &&
      opp.length == 2 &&
      partner[0].isSuitBid &&
      a.back(1).isDouble &&
      a.back(2) == partner[0]) {
    // RHO doubled partner's overcall (negative double): systems on, and
    // redouble becomes available.
    return advanceOvercallRules(
        openBid, partner[0].bid, partner[0].bid,
        rhoDoubled: true);
  }
  if (partner.length == 1 &&
      my.isEmpty &&
      opp.length <= 2 &&
      (a.back(1).isPass || a.back(1).isBid || a.back(1).isRedouble)) {
    final action = partner[0];
    final last = a.lastBid();
    if (last == null) return null;
    if (action.isDouble) {
      if (openBid.trump == null && openBid.count == 1) {
        // Partner's double of their 1NT opening is penalty, not takeout.
        return oneNtDoubleAdvanceRules(last == openBid ? null : last);
      }
      final doubled = a.lastBid(a.firstActionIndex(2));
      if (doubled == last && last.trump == null && last.count >= 3) {
        // Partner doubled their notrump game: penalty, see
        // [sandwichActionRules].
        return _passOnly("Leaving the penalty double in");
      }
      return advanceDoubleRules(openBid, last, a.back(1).isPass,
          redoubled: a.back(1).isRedouble);
    }
    if (action.isBid) {
      // Partner acted in the balancing seat if their call followed two
      // passes.
      return advanceOvercallRules(openBid, action.bid, last,
          balancingNt: a.afterTwoPasses(a.firstActionIndex(2)));
    }
  }
  if (my.length == 1 &&
      partner.length == 2 &&
      opp.skip(1).every((c) => c.isDouble) &&
      partner[0].isSuitBid &&
      openBid.trump != null &&
      my[0].isBid &&
      my[0].bid.trump == openBid.trump &&
      partner[1].isBid &&
      a.back(1).isPass) {
    // Partner answered my cue-bid raise of the overcall (a double of the
    // cue by their side changes nothing).
    return advanceAfterCueSignoffRules(
        openBid, partner[0].bid, partner[1].bid);
  }
  if (my.length == 1 &&
      partner.length == 1 &&
      opp.length <= 3 &&
      my[0].isSuitBid &&
      openBid.trump != null &&
      partner[0].isBid &&
      partner[0].bid.trump == openBid.trump) {
    // Partner cue-bid the opponents' suit over my overcall.
    final cue = partner[0].bid;
    final last = a.lastBid();
    if (last != null) {
      return overcallCueRebidRules(openBid, my[0].bid, last, last == cue);
    }
  }
  if (my.length == 1 &&
      partner.length == 2 &&
      partner[0] == BidAction.noTrump(1) &&
      my[0].isBid &&
      opp.length == 1 &&
      a.n >= 7 &&
      a.back(1).isPass &&
      a.back(2).isBid &&
      a.back(3).isPass &&
      a.back(4) == my[0] &&
      a.back(6) == BidAction.noTrump(1)) {
    // I responded to partner's 1NT overcall with systems on and partner
    // answered, the opponents staying silent since their opening bid:
    // continue as after a 1NT opening, with strength thresholds raised
    // opposite the lighter balancing 1NT (11-16).
    final balancing = a.afterTwoPasses(a.n - 6);
    return _responderRebidAfter1ntRules(my[0], a.back(2),
        hcpShift: balancing ? 3 : 0);
  }
  if (my.length == 1 &&
      my[0] == BidAction.noTrump(1) &&
      partner.length == 1 &&
      partner[0].isBid &&
      opp.length <= 2 &&
      (a.back(1).isPass || a.back(1).isDouble)) {
    // Partner responded to my 1NT overcall (direct or balancing) with
    // systems on; answer as a 1NT opener would (Stayman, transfer
    // completions, Gerber). Only when the opponents haven't bid over
    // the response; a double of it (typically lead-directing) takes no
    // room, so the answers stand, as after a 1NT opening. If the 1NT
    // itself was doubled, partner's bid was a natural escape.
    if (a.back(3).isDouble) {
      return _passOnly("Partner's escape from 1NT doubled");
    }
    final last = a.lastBid();
    if (last != null && last == partner[0].bid) {
      // A direct 1NT overcall shows 15-18; a balancing one (after two
      // passes) only 11-16. The continuation rules match on that range.
      final balancing = a.afterTwoPasses(a.firstActionIndex(0));
      return oneNtRebidRules(partner[0],
          ntRange: balancing
              ? const Range(low: 11, high: 16)
              : const Range(low: 15, high: 18));
    }
  }
  if (my.length == 1 &&
      my[0].isDouble &&
      partner.length == 1 &&
      partner[0].isSuitBid &&
      openBid.trump != null &&
      opp.length == 2 &&
      opp[1].isSuitBid &&
      a.back(1) == opp[1] &&
      a.back(2) == partner[0]) {
    // Partner advanced my takeout double and the opponents bid again.
    return strongDoublerAfterRaiseRules(openBid, opp[1].bid,
        advance: partner[0].bid);
  }
  if (my.length == 1 &&
      my[0].isDouble &&
      partner.isEmpty &&
      openBid.trump != null &&
      opp.length == 2 &&
      opp[1].isSuitBid &&
      opp[1].bid.trump == openBid.trump &&
      a.back(1).isPass) {
    // They raised over my takeout double and partner passed.
    return strongDoublerAfterRaiseRules(openBid, opp[1].bid);
  }
  if (my.length == 1 &&
      partner.length == 1 &&
      partner[0].isSuitBid &&
      openBid.trump != null &&
      opp.length <= 2 &&
      a.back(1).isPass) {
    // Partner advanced my takeout double or overcall in a suit that is
    // neither ours nor the opponents'; choose our rebid. The advance must
    // be the last bid, with nothing by the opponents after it.
    final advance = partner[0].bid;
    final partnerIndex = a.firstActionIndex(2);
    final noneAfter =
        a.calls.sublist(partnerIndex + 1).every((c) => c.isPass);
    final over = a.lastBid(partnerIndex);
    if (noneAfter && over != null && advance.trump != openBid.trump) {
      if (my[0].isDouble) {
        return doublerRebidRules(openBid, over, advance);
      }
      if (my[0].isSuitBid && advance.trump != my[0].bid.trump) {
        return overcallerNewSuitRebidRules(openBid, my[0].bid, advance);
      }
    }
  }
  if (my.length == 1 &&
      my[0].isDouble &&
      partner.isEmpty &&
      opp.length == 2 &&
      opp[1].isRedouble &&
      openBid.trump != null &&
      a.back(1).isPass &&
      a.back(2).isPass) {
    // My takeout double was redoubled, and partner's pass asked me to
    // pick a suit; passing would end the auction in their redoubled
    // contract.
    return doublerRedoubleRescueRules(openBid);
  }
  return null;
}

/// Partner opened: responses and responder's later calls.
List<SaycRule>? _responderSideRules(_Auction a) {
  final opening = a.opening;
  if (a.opp.isEmpty) {
    if (a.sinceOpening == 2) return responseRules(opening);
    if (a.sinceOpening == 6 &&
        a.openerRebid == BidAction.noTrump(4) &&
        opening.isOneLevelSuitBid &&
        a.response.isSuitBid &&
        a.response.bid.count == 2) {
      // Opener asked for aces over our two-over-one.
      return blackwoodAnswerRules();
    }
    if (a.sinceOpening == 6) {
      return responderRebidRules(opening, a.response, a.openerRebid);
    }
    if (a.sinceOpening == 10 && a.responderRebid == BidAction.noTrump(4)) {
      // Placing the contract after partner answered our Blackwood 4NT.
      return blackwoodPlacementRules(
          opening, a.response, a.openerRebid, a.openerThirdCall);
    }
    if (a.sinceOpening == 10 && a.openerThirdCall == BidAction.noTrump(4)) {
      // Opener asked Blackwood at its third call.
      return blackwoodAnswerRules();
    }
    return null;
  }
  final twoSuited = _twoSuitedShown(opening, a.overcall);
  if (twoSuited != null) {
    // RHO's Michaels or unusual 2NT: our own table for the first call,
    // the fallback afterwards.
    if (a.sinceOpening == 2) {
      return _twoSuitedInterferenceRules(
          opening.bid, twoSuited, a.overcall.bid);
    }
    if (a.sinceOpening == 6 &&
        a.response.isDouble &&
        a.advance.isBid &&
        a.openerRebid.isPass &&
        a.overcallerRebid.isPass) {
      return _twoSuitedPenaltyRules(opening.bid, twoSuited, a.advance.bid,
          forcingPass: true);
    }
    return null;
  }
  if (a.sinceOpening == 2) {
    final rho = a.overcall;
    if (rho.isDouble) return rhoDoubleRules(opening);
    if (rho.isBid && opening.isOneLevelSuitBid) {
      return interferenceResponseRules(opening.bid, rho.bid);
    }
    if (opening == BidAction.noTrump(1) && rho.isSuitBid) {
      return oneNtInterferenceResponseRules(rho.bid);
    }
    if (opening.isSuitBid &&
        opening.bid.count == 2 &&
        opening.bid.trump != Suit.clubs &&
        rho.isSuitBid) {
      return weakTwoInterferenceRules(opening.bid, rho.bid);
    }
    return null;
  }
  if (a.sinceOpening == 6 && a.overcallerRebid.isPass) {
    final overcall = a.overcall;
    final myResponse = a.response;
    final advance = a.advance;
    final partnerRebid = a.openerRebid;
    final suitOpening = opening.isOneLevelSuitBid;
    if (opening == BidAction.noTrump(1) &&
        overcall.isSuitBid &&
        advance.isPass &&
        partnerRebid.isBid &&
        myResponse.isBid) {
      return oneNtInterferenceResponderRebidRules(
          overcall.bid, myResponse.bid, partnerRebid.bid);
    }
    if (partnerRebid.isBid && myResponse.isBid) {
      if (!overcall.isPass && myResponse == BidAction.noTrump(2)) {
        // In competition our 2NT was natural (11-12), not Jacoby.
        return _passOnly("Respecting partner's decision over our natural 2NT");
      }
      if (suitOpening &&
          overcall.isSuitBid &&
          myResponse.bid.trump == overcall.bid.trump) {
        // Our cue bid of their suit was a game-forcing raise.
        return cueBidRaiseResponderRules(opening.bid, partnerRebid.bid);
      }
      // Both calls were natural bids: the uncontested continuation logic
      // applies (levels adapt via the actual calls).
      return responderRebidRules(opening, myResponse, partnerRebid,
          contested: true);
    }
    if (opening == BidAction.contract(2, Suit.clubs) &&
        overcall.isSuitBid &&
        myResponse.isPass &&
        advance.isPass &&
        partnerRebid.isSuitBid) {
      // 2C (overcall) pass pass, opener's suit: still game forcing.
      return twoClubsSuitAfterOvercallRules(overcall.bid, partnerRebid.bid);
    }
    if (partnerRebid.isBid &&
        myResponse.isDouble &&
        suitOpening &&
        overcall.isSuitBid) {
      return negativeDoubleResponseRebidRules(
          opening.bid, overcall.bid, partnerRebid.bid,
          over: advance.isBid ? advance.bid : null);
    }
    if (partnerRebid.isPass && advance.isBid && suitOpening) {
      return competitiveRebidRules(
          opening.bid, overcall, myResponse, advance.bid);
    }
    if (partnerRebid.isDouble &&
        myResponse.isPass &&
        suitOpening &&
        overcall.isSuitBid &&
        advance.isPass) {
      return reopeningDoubleAdvanceRules(opening.bid, overcall.bid);
    }
    if (partnerRebid.isDouble &&
        myResponse.isPass &&
        suitOpening &&
        advance.isSuitBid &&
        advance.bid.trump != opening.bid.trump &&
        (overcall.isPass ||
            (overcall.isSuitBid &&
                advance.bid.trump == overcall.bid.trump))) {
      // Partner's competitive double after RHO balanced (1x P P 2y X) or
      // raised the overcall (1x 2y P 3y X): takeout, as when reopening.
      return reopeningDoubleAdvanceRules(opening.bid, advance.bid);
    }
  }
  return null;
}

/// We opened: rebids and later calls by the opener.
List<SaycRule>? _openerSideRules(_Auction a) {
  final opening = a.opening;
  final twoSuited =
      a.sinceOpening >= 2 ? _twoSuitedShown(opening, a.overcall) : null;
  if (twoSuited != null) {
    if (a.sinceOpening == 4 && a.response.isDouble && a.advance.isBid) {
      return _twoSuitedPenaltyRules(opening.bid, twoSuited, a.advance.bid,
          forcingPass: false);
    }
    // Otherwise the fallback bids from the meanings.
    return null;
  }
  if (a.sinceOpening == 8 &&
      opening.isSuitBid &&
      a.response.isBid &&
      a.advance.isSuitBid &&
      a.openerRebid.isPass &&
      a.overcallerRebid.isPass &&
      a.responderRebid.isDouble &&
      a.advancerRebid.isPass) {
    // Partner responded, they overcalled, we and RHO passed, and partner
    // doubled: choose between penalties and the cheapest fit.
    return actionDoubleAdvanceRules(
        opening.bid, a.response.bid, a.advance.bid);
  }
  if (a.sinceOpening == 8 &&
      opening.isOneLevelSuitBid &&
      a.overcall.isSuitBid &&
      a.response.isDouble &&
      a.advance.isPass &&
      a.openerRebid.isSuitBid &&
      _isMajor(a.openerRebid.bid.trump!) &&
      a.overcallerRebid.isPass &&
      a.responderRebid.isSuitBid &&
      _isMajor(a.responderRebid.bid.trump!) &&
      a.responderRebid.bid.trump != a.openerRebid.bid.trump &&
      a.advancerRebid.isPass) {
    // Partner's strong negative double showed the other major.
    return negativeDoubleMajorShownRules(
        opening.bid, a.overcall.bid, a.responderRebid.bid.trump!);
  }
  if (a.sinceOpening == 8 &&
      opening.isOneLevelSuitBid &&
      a.overcall.isSuitBid &&
      a.response.isPass &&
      a.advance.isPass &&
      a.openerRebid.isDouble &&
      a.overcallerRebid.isPass &&
      a.responderRebid.isBid &&
      a.advancerRebid.isPass) {
    // We reopened with a double and partner advanced.
    final rules = reopeningDoubleContinuationRules(
        opening.bid, a.overcall.bid, a.responderRebid.bid);
    if (rules != null) return rules;
  }
  if (a.opp.isEmpty) {
    if (a.sinceOpening == 4) {
      return openerRebidRules(opening, a.response);
    }
    if (a.sinceOpening == 8) {
      return openerThirdCallRules(
          opening, a.response, a.openerRebid, a.responderRebid);
    }
    if (a.sinceOpening == 12 &&
        a.openerThirdCall == BidAction.noTrump(4) &&
        a.responderRebid.isBid) {
      // Placing the contract after partner answered the Blackwood 4NT we
      // asked at our third call; the trump suit is what partner raised.
      return blackwoodPlacementRules(
          opening, a.response, a.openerRebid, a.responderThirdCall,
          trumpOverride: a.responderRebid.bid.trump);
    }
    return null;
  }
  if (a.sinceOpening == 4 &&
      opening.isOneLevelSuitBid &&
      a.overcall.isPass &&
      a.response.isBid &&
      a.advance.isSuitBid) {
    // RHO bid over partner's response: rebid as usual where the call is
    // still available (contested), otherwise the fallback decides. The
    // tables measure levels from partner's response, so when RHO's bid
    // takes away a cheap rebid a minimum hand could land on a stronger
    // rung: hold every rule to its stated meaning here.
    final rules = openerRebidRules(opening, a.response,
        contested: true, released: true);
    return rules == null ? null : _heldToMeaning(rules);
  }
  if (a.sinceOpening == 4 &&
      a.overcall.isPass &&
      a.response.isBid &&
      a.advance.isDouble) {
    // RHO doubled partner's natural response. The double takes away no
    // bidding space and partner's new suit is still forcing, so rebid
    // exactly as if there were no interference (systems on).
    return openerRebidRules(opening, a.response);
  }
  if (a.sinceOpening == 4 &&
      opening.isOneLevelSuitBid &&
      a.overcall.isSuitBid &&
      a.response.isBid &&
      a.response.bid.trump == a.overcall.bid.trump &&
      !a.advance.isDouble) {
    // Partner cue-bid their suit: a game-forcing raise of our suit. RHO may
    // have raised over it.
    final rules = cueBidRaiseRebidRules(opening.bid, a.overcall.bid,
        a.advance.isBid ? a.advance.bid : a.response.bid);
    if (rules != null) return rules;
  }
  if (a.sinceOpening == 4 &&
      opening.isOneLevelSuitBid &&
      !_isMajor(opening.bid.trump!) &&
      a.overcall.isSuitBid &&
      cheapestLevel(a.overcall.bid.trump!, a.overcall.bid) > 3 &&
      a.response == BidAction.contract(4, opening.bid.trump!) &&
      a.advance.isPass) {
    // Their jump overcall took away the cue; partner's 4m is the
    // game-forcing raise with no stopper.
    return jumpOvercallRaiseRebidRules(opening.bid, a.overcall.bid);
  }
  if (a.sinceOpening == 4 &&
      opening.isOneLevelSuitBid &&
      a.overcall.isSuitBid &&
      a.response.isDouble &&
      a.advance.isRedouble) {
    // The advancer redoubled partner's negative double: answer the double
    // as usual rather than leaving their contract redoubled.
    return negativeDoubleRebidRules(opening.bid, a.overcall.bid);
  }
  if (a.sinceOpening == 4 && a.advance.isPass) {
    final overcall = a.overcall;
    final partnerCall = a.response;
    if (overcall.isDouble && partnerCall.isBid) {
      // Partner responded naturally over the takeout double (systems on),
      // so rebid as if there were no interference; a new-suit response is
      // still forcing and must not be passed.
      return openerRebidRules(opening, partnerCall);
    }
    if (overcall.isSuitBid && partnerCall.isDouble) {
      if (opening == BidAction.noTrump(1) && overcall.bid.count >= 3) {
        return oneNtCooperativeDoubleRebidRules(overcall.bid);
      }
      if (opening.isOneLevelSuitBid) {
        return negativeDoubleRebidRules(opening.bid, overcall.bid);
      }
      // Partner doubled after our preempt or notrump opening: our hand is
      // already fully described.
      return _passOnly("Nothing to add; partner's double stands");
    }
    if (overcall.isBid && partnerCall.isBid) {
      // Partner's free bid carries at least its uncontested meaning.
      return openerRebidRules(opening, partnerCall,
          contested: true,
          overcall: overcall.isSuitBid ? overcall.bid : null);
    }
    if (overcall.isSuitBid &&
        partnerCall.isPass &&
        opening.isOneLevelSuitBid) {
      return reopeningRules(opening.bid, overcall.bid);
    }
    if (overcall.isSuitBid &&
        partnerCall.isPass &&
        opening == BidAction.contract(2, Suit.clubs)) {
      return twoClubsAfterOvercallPassedRules(overcall.bid);
    }
  }
  if (a.sinceOpening == 4 &&
      opening.isOneLevelSuitBid &&
      a.response.isPass &&
      a.advance.isSuitBid &&
      a.advance.bid.count <= 3 &&
      a.advance.bid.trump != opening.bid.trump &&
      (a.overcall.isPass ||
          (a.overcall.isSuitBid &&
              a.advance.bid.trump == a.overcall.bid.trump))) {
    // Partner passed and the opponents have one suit between them: RHO
    // balanced (1x P P 2y) or raised LHO's overcall (1x 2y P 3y). Compete
    // as in the pass-out seat: show a big hand, rebid a long suit, or
    // double for takeout.
    return reopeningRules(opening.bid, a.advance.bid,
        doubleMin: 18);
  }
  return null; // fallback bidder handles anything else
}

class SaycBid {
  final BidAction action;
  final BidMeaning meaning;

  SaycBid(this.action, this.meaning);

  @override
  String toString() => "$action (${meaning.summary()})";
}

/// Choose a call for `hand` given the auction so far (dealer's call first).
/// Positions outside the rule tables are handled by the constraint-based
/// fallback bidder (descriptions prefixed with "Fallback:").
/// Whether `call` is legal given the auction so far: a contract bid must
/// outrank the last one, a double needs an undoubled opposing contract, and
/// a redouble needs our own doubled contract.
bool isLegalCall(BidAction call, List<BidAction> history) {
  final bids = [
    for (int i = 0; i < history.length; i++) PlayerBid(i % 4, history[i])
  ];
  return switch (call.bidType) {
    BidType.pass => true,
    BidType.contract => canCurrentBidderMakeContractBid(bids, call.bid),
    BidType.double => canCurrentBidderDouble(bids),
    BidType.redouble => canCurrentBidderRedouble(bids),
  };
}

SaycBid _legalized(SaycBid bid, List<BidAction> history) =>
    isLegalCall(bid.action, history)
        ? bid
        : SaycBid(BidAction.pass(), BidMeaning(description: "Nothing legal to bid"));

SaycBid selectSaycBid(List<SuitedCard> hand, List<BidAction> history,
    {Vulnerability vulnerability = Vulnerability.neither}) {
  final rules = saycRulesForAuction(history);
  if (rules == null) return _legalized(fallbackBid(hand, history), history);
  final analysis = HandAnalysis(hand);
  for (final rule in rules) {
    // Rules are written for the auctions the engine expects; a human partner
    // or opponent can create positions where a rule's action is no longer
    // legal (e.g. a "return to game" bid below the current contract). Skip
    // such rules so a later one (usually pass) can apply.
    if (!isLegalCall(rule.action, history)) continue;
    if (rule.matches(analysis)) return SaycBid(rule.action, rule.meaning);
  }
  // A rule set exists for this auction but none of its rules fit the hand
  // (a coverage hole, e.g. a hand too strong for every listed response).
  // Let the heuristic fallback bidder act rather than passing blindly.
  final fb = fallbackBid(hand, history);
  return _legalized(
      SaycBid(fb.action,
          BidMeaning(description: "No rule matched; ${fb.meaning.description}")),
      history);
}

/// What `call` would show in this auction, independent of any hand. Returns
/// null when the position is not ported or the engine attaches no meaning to
/// that call here. When a call has several meanings, the merged (union)
/// interpretation is returned.
BidMeaning? describeSaycCall(List<BidAction> history, BidAction call) {
  final rules = saycRulesForAuction(history);
  if (rules == null) return null;
  BidMeaning? merged;
  for (final rule in rules.where((r) => r.action == call)) {
    merged = merged == null ? rule.meaning : merged.mergedWith(rule.meaning);
  }
  return merged;
}

class SaycCallExplanation {
  final BidAction action;
  final BidMeaning? meaning; // null: no defined meaning / not ported

  SaycCallExplanation(this.action, this.meaning);
}

class SaycAuctionExplanation {
  final List<SaycCallExplanation> calls;

  /// Seat index from the dealer (0-3) -> accumulated constraints.
  final Map<int, BidMeaning> players;

  SaycAuctionExplanation(this.calls, this.players);
}

/// Interpret every call in an auction and accumulate per-seat constraints.
SaycAuctionExplanation explainSaycAuction(List<BidAction> history) {
  final explained = <SaycCallExplanation>[];
  for (int i = 0; i < history.length; i++) {
    BidMeaning? meaning;
    try {
      meaning = describeSaycCall(history.sublist(0, i), history[i]);
    } on StateError {
      meaning = null;
    }
    explained.add(SaycCallExplanation(history[i], meaning));
  }
  final players = <int, BidMeaning>{};
  for (int i = 0; i < explained.length; i++) {
    final meaning = explained[i].meaning;
    if (meaning == null) continue;
    final seat = i % 4;
    players[seat] = players.containsKey(seat)
        ? players[seat]!.intersectedWith(meaning)
        : meaning;
  }
  return SaycAuctionExplanation(explained, players);
}
