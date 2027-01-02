# SAYC Bidding Engine

A rules-based contract bridge bidding engine implementing a Standard American
(SAYC-style) system with two-over-one responses showing 10+ points.

**Scope:**
- Uncontested auctions through opener's third call (five calls deep, six for
  Blackwood/Gerber placement): openings, responses, rebids, Stayman/transfer
  machinery, invitation accept/decline, and slam conventions.
- Two rounds of competitive auctions: overcalls, takeout and negative
  doubles, advances (including penalty passes), reopening and sandwich
  seats, and both sides' second calls in competition.
- A constraint-based fallback bidder for everything else, so `selectSaycBid`
  always returns a call.

## Architecture

Every auction context is an ordered list of `SaycRule`s, each pairing a
candidate `BidAction` with the `BidMeaning` it shows and (when the public
meaning isn't the whole selection condition) a `require` predicate. A rule
matches a hand when the hand satisfies the meaning's constraints and the
predicate; `ignoreInfo: true` makes the predicate the sole selection
condition, used when the advertised range is narrower than the hands that
actually make the call (e.g. a "13-21" opening that a 23-point hand still
makes).

The same tables drive both directions:

- **Selection**: `selectSaycBid` returns the first rule the hand satisfies.
- **Interpretation**: `describeSaycCall` looks up what a call would show
  with no hand at all, merging (union) when a call has several meanings;
  `explainSaycAuction` interprets every call and intersects each seat's
  calls into a running constraint set.

Positions outside the rule tables (`saycRulesForAuction` returns null) go to
the fallback bidder: it accumulates everything partner has shown via the
interpretation layer, then bids game with 25+ combined points (preferring a
known 8-card fit, then a six-card major of its own, else 3NT with stoppers
in the opponents' suits), competes
to the level of the combined trump count (law of total tricks), doubles for
penalty with a strong trump stack over their 2-level+ contract or when they
preempt into 23+ combined points, and otherwise passes. It never initiates
slams and labels its output with a "Fallback:" description.

### Adding a convention: continuations don't consult meanings

Selection routes **structurally**: the dispatcher and the continuation
tables branch on the raw shape of earlier calls (suit, level, position),
not on what those calls meant. They never call `describeSaycCall`. So a new
conventional call is only half-defined by its rule — the tables for the
following calls will otherwise pattern-match its shape into some existing
natural branch and misplay it with confidence. (When splinters were added,
`1H-3S` was correctly *described* as a splinter while opener's rebid table
simultaneously treated it as a natural spade suit and "raised" the
singleton.) The interpretation layer and the continuation tables stay
consistent only by discipline; only the fallback bidder actually bids from
accumulated meanings.

Checklist for a new convention:
1. Add the rule (its `BidMeaning` doubles as the selection condition;
   ordering in the table sets priority).
2. Teach partner's next-call table to recognize the shape (and the table
   after that, if the sequence continues — e.g. an ace-ask needs answer
   *and* placement handling).
3. Check whether the same shape means something else in competition
   (a double jump is a splinter uncontested but a natural free bid over an
   overcall — the `contested` flag on the rebid delegations exists for
   this).
4. Run self-play: misread conventions surface as quality findings
   (silly-strain contracts, missed games) even when every call is legal.

## API

```dart
import 'package:cards_with_cats/bridge/sayc/sayc_bidding.dart';

// History is a flat List<BidAction> starting with the DEALER's first call;
// seats are derived from list positions relative to the caller (the next
// call belongs to the caller). BridgeRound.bidHistory is already
// dealer-first: round.bidHistory.map((b) => b.action).toList().
final result = selectSaycBid(hand, history);  // never null
result.action                 // BidAction
result.meaning                // BidMeaning: what the call shows
result.meaning.hcp            // Range? (null = unspecified)
result.meaning.totalPoints    // Range? (HCP + length points)
result.meaning.balanced       // bool?
result.meaning.artificial     // true for Stayman, transfers, ...
result.meaning.suitLengths    // Map<Suit, Range>
result.meaning.summary()      // "13-15 total points, 4+ spades"

// Interpretation, no hand needed:
final meaning = describeSaycCall(history, BidAction.fromString("X"));
// -> "8+ total points, 4+ hearts, artificial" for 1D-(1S)-X, or null when
//    the call has no defined meaning / the position isn't in the tables.

final ex = explainSaycAuction(history);
ex.calls[i].meaning           // per-call BidMeaning? (null = undefined)
ex.players[seat]              // accumulated constraints, seat 0 = dealer

saycRulesForAuction(history)  // raw candidate rules; null = fallback
                              // territory; throws StateError if the
                              // auction is already over
```

`parseHand` accepts 13 cards (`"AS QS 3S ..."`) or four suit groups, spades
first with `-` for a void (`"A2 AKJT Q32 9876"`); `handGroupString` formats
the reverse. `HandAnalysis` precomputes hcp/totalPoints/isBalanced/
hasStopper/aces for a hand. The `vulnerability` parameter is accepted and
reserved (e.g. for preempt aggressiveness, double-vs-bid-on) but not yet
consulted.

## System rules implemented

### Openings
- 5-card majors; better minor (4-4 opens 1D, 3-3 opens 1C; 1D can be 3 cards
  only with exactly 4=4=3=2).
- 1NT = 15-17 balanced (may contain a 5-card major); 2NT = 20-21 balanced.
- 2C = strong and artificial, 22+ HCP.
- Weak twos (2D/2H/2S) = 6-card suit, 5-10 HCP; 3-level = 7-card suit,
  4-level = 8+; preempts take priority over shape-based light openings.
- One-level suit openings need 13+ total points (HCP + length points) or
  the Rule of 20 with 11+ HCP (HCP plus the two longest suits' lengths:
  adds 12-HCP balanced hands and 11-HCP 5-4s), in every seat. Opener's
  minimum ranges advertise 12+ accordingly.

### Responses
- To one of a major: single raise 6-10 with 3+ trumps (raises take priority
  over new suits on minimum hands), limit raise 11-12, splinter (double jump
  in a new suit, e.g. 1H-3S or 1S-4D) = game-forcing raise with 4+ trumps,
  12-15, and a singleton or void in the bid suit, Jacoby 2NT = 13+ with
  4+ trumps (game-forcing, and the route for 16+ hands even with shortness);
  1S over 1H = 4+ spades, 6+; two-over-one = 10+ points, forcing (2H over 1S
  shows 5+ hearts); 1NT = 6-9, no fit. Opposite a splinter, opener signs off
  in game with 13-15 and bids Blackwood with 16+.
- To one of a minor: 4-card majors up the line (longer major first, 5-5 bids
  spades); 1D over 1C with 4+ diamonds; raises need 4+ support and deny a
  4-card major (6-10 / 11-12); 2NT = 13-15 balanced, 3NT = 16-18 balanced;
  two-over-one in the other minor = 10+.
- To 1NT: Jacoby transfers with any 5-card major (any strength), Stayman with
  a 4-card major and 8+ HCP, 2NT = 8-9, 3NT = 10-15, quantitative 4NT =
  16-17, Gerber 4C = 18+.
- To 2NT: Jacoby transfers (3D/3H) with any 5-card major, Stayman 3C with a
  4-card major and 5+ HCP, Gerber 4C = 13+, quantitative 4NT = 11-12,
  3NT = 5-10.
- To 2C: positives with 8+ HCP — a good 5+ card suit (two of the top three
  honors) at its cheapest non-2D level (2H/2S/3C/3D), else 2NT if balanced;
  2D waiting otherwise.
- To weak twos: preemptive raise with 3+ trumps, game with 15+ and 3+
  trumps or 16+ and a doubleton (the 8-card fit beats 3NT), 3NT to play
  with 16+ and no fit, and a new suit below game (RONF) = good 5+ suit
  with 15+, forcing one round: opener raises with 3+ support, else rebids
  the preempt suit, and responder then bids game with 17+ opposite the
  raise or retreats to a self-sufficient 6+ suit. Over 3-level preempts:
  game with 15+ and a fit (over a major); over a minor preempt 3NT needs
  the side suits stopped (15 with 3+ trumps — partner's suit supplies the
  tricks — or 16 without), and game values (16+) with 3+ trumps but an
  unstopped suit raise to five instead.

### Opener rebids
- After a new-suit response: raise partner's major with 4 trumps (13-15
  single, 16-18 jump, 19+ game) — 3 trumps suffice for the 2H response to
  1S, which promised five; over a minor response show a 4-card major
  first; over a minor two-over-one, 16-18 with a fit and the unbid suits
  stopped bids 3NT rather than the four-level jump raise; NT rebids show
  12-14 (cheapest) or 18-19 (jump) balanced; 6-card suit rebids (13-15
  cheap, 16+ jump); second suits at the cheapest level, with reverses
  requiring 17+ and jump shifts showing 18+; otherwise rebid the suit.
  A 3NT response to a minor (16+ balanced) is raised to 6NT with 17+
  (33+ combined is certain).
- After raises: over a major's single raise pass 13-14, invite with 15-17,
  bid game with 18+ (a minor keeps 16-18 / 19+); a major limit raise is
  accepted with 13+ (a minor's needs 14+). Responder accepts
  the 15-17 game try with 8-10.
- After Jacoby 2NT: 4M minimum, 3M with extras.
- After 1NT openings: Stayman answers (2D/2H/2S, hearts first with both),
  transfer completions, invitation accepted with 16+; the post-transfer 2NT
  invite is accepted with any 4 trumps (9-card fit), and a minimum with 3
  trumps declines into 3M rather than passing. After 2NT openings the
  same structures one level higher (3D/3H/3S Stayman answers, transfer
  completions); responder continues game-going (raise the found fit, 3NT
  choice-of-games with five, 4M with six) and opener corrects with a fit.
- After 2C-2D: 2NT = 22-24 balanced, 3NT = 25-27, otherwise longest suit.
- After a positive response to 2C: raise the suit with 3+ support
  (game-forcing; responder then signs off in game or bids Blackwood with
  10+), else cheapest NT with 22-24 balanced, else a natural 5+ suit; over
  the 2NT positive, 3NT with 22-24 and 6NT with 25+.

### Responder rebids
- 1NT auctions: raise Stayman-found fits (invite 8-9, game 10+), retreat to
  2NT/3NT without a fit; after a transfer, pass 0-7, invite with 8-9 (2NT
  with five trumps, 3M with six), and bid game with 10+ (3NT choice-of-games
  with five trumps, 4M with six). With six or more trumps the fit is known,
  so the suit rungs count total points (length included) while the notrump
  rungs stay in HCP — a 7-HCP hand with a seven-card suit bids game.
- After opener raises responder's suit: pass 6-10, invite 11-12, game 13+;
  over a jump raise, game with 8+.
- After opener's 1NT rebid: pass 6-10, 2NT invite 11-12, 3NT 13+, with
  signoffs/invites/games in a 6-card major.
- After opener rebids its own suit or a second suit: weak hands pass, sign
  off in a 6-card suit, or give preference to opener's first suit; 11-12
  invites (raise with fit, else 2NT); 13+ bids game. A second-suit major is
  raised with 4-card support (6-9 cheap, 10-12 jump, 13+ game). Reverses are
  one-round forces: responder chooses game with 8+ and otherwise retreats as
  cheaply as possible. Jump shifts force to game: any 4-card fit for the
  second suit raises (3+ with a point to spare after a 1NT response), a
  preference to opener's first suit needs a doubleton, and with no fit or
  tolerance responder retreats to notrump — never a singleton "preference";
  opener drives any below-game retreat on to game.
- Two-over-one auctions: opener's minimum rebids may be passed with 10-11;
  12+ drives to game.
- After 2C-2D: raise opener's major to game with 3+ support, mark time with
  the cheapest notrump without support, 3NT over 2NT with 3+ HCP.
- After a 2C positive: opposite a raise, Blackwood with 10+ else game;
  opposite a notrump rebid, 6NT with 11+ HCP (33+ combined) else game;
  opposite opener's own suit, raise a major to game with 3+ support else
  3NT.

### Slam bidding
- Gerber 4C over 1NT (18+ HCP) and 2NT (13+) openings: answers 4D/4H/4S/4NT
  = 0-4/1/2/3 aces; the asker bids 6NT missing at most one ace, else signs
  off in 4NT.
- Quantitative 4NT: over 1NT = 16-17 (opener accepts with 17), over 2NT =
  11-12 (accepts with 21), and over opener's notrump rebids (accepts at the
  top of the shown range). Also after Stayman/transfer sequences.
- Blackwood 4NT after suit agreement (currently launched from Jacoby 2NT
  sequences: 16+ opposite extras, 18+ opposite a minimum): answers
  5C/5D/5H/5S = 0-4/1/2/3 aces; the asker bids six missing at most one ace,
  else stops at five — passing when the answer itself is five of the trump
  suit. No 5NT king-ask or grand-slam machinery. An asker with an ace
  reads the ambiguous 0-or-4 answer as 0 (only four exist); an ace-less
  asker reads it as 4 — for both hands to be ace-less, the partnership
  would need essentially all 24 non-ace HCP plus freak shape while the
  silent opponents held the four aces and a huge fit, and a human partner
  answering 5C far more plausibly shaded a strength cap holding all four.
  2C auctions also raise directly to 6NT on proven
  strength: 11+ opposite the opener's suit rebid, and the opener raises
  responder's 3NT retreat with 25+ opposite a positive (8+).

### Opener's third call
- Accepts or declines responder's invitations based on the top of the range
  already shown (e.g. 13-14 of a 12-14 1NT rebid, 14-15 of a 13-15 raise),
  passes signoffs and game placements, corrects Stayman 3NT to a known 4-4
  spade fit, completes transfer choice-of-games sequences with a 3-card
  fit, and enforces the 2C game force (never passing responder's 2NT below
  game). 3NT accepts remain stopper-blind (a known simplification).

### Competitive bidding
- Direct-seat actions over their opening: simple overcalls (5+ suit, 8-16 at
  the one level, 10-16 at the two level), weak jump overcalls (6+ suit,
  5-9), 1NT overcall = 15-18 balanced with a stopper (2NT over a weak two),
  and takeout doubles (opening values with shortness and support for the
  unbid suits, or 17+ any shape). Doubles of 1-3 level openings are always
  takeout; trump-stack hands trap-pass and convert partner's reopening
  double. Over 4-level preempts a double is optional/penalty-leaning (4+
  cards with 6+ HCP in their suit, 12+ points). Balancing seat is treated
  like direct seat, except that a reopening 1NT over a one-level suit
  opening is lighter: 11-16 balanced with a stopper (17+ balanced doubles
  first). Balancing suit overcalls and takeout doubles "borrow a king"
  (3 points lighter), and weak jump overcalls aren't used there. Over a
  three-level preempt, a four-level overcall shows a good six-card suit
  and 16+.
- Two-suited overcalls (direct seat over a one-level suit opening, 8-16
  HCP, 5-5 or better): Michaels cue bid = both majors over a minor, the
  other major and a minor over a major; unusual 2NT = the two lowest
  unbid suits. The advancer prefers the better suit: a jump invites with
  8-10 points in a major or 10-12 in a minor (the overcaller accepts with
  12+ or 14+ HCP), game with a fit and 11+ in a major or 13+ in a minor
  (two less with four trumps); it bids 3NT with their suit stopped
  and 13+, or asks for the Michaels bidder's minor with 2NT (then raises
  to five or bids 3NT with values); a free advance after RHO's bid
  follows the law of total tricks. Against them, responder raises, bids
  3NT with both suits stopped, or doubles with 10+; after the double the
  opener doubles their choice with three trumps or passes (forcing), and
  the doubler then doubles unless 3NT or a major game is better. Later
  calls go to the fallback, which bids from the stated meanings.
- Opener with partner silent: after 1x P P (2y) or 1x (2y) P (3y), opener
  competes as in the pass-out seat (game or a jump with a big one-suiter,
  a six-card rebid, 18-19 notrump), up to the three level, but a takeout
  double there needs 18+.
- Advancing a forced takeout double includes the penalty pass: with 4+
  trumps (5+ HCP among them) and 8+ HCP, the double is converted rather
  than advanced. After 1S-P-4S-X-P, the double is also left in with no
  five-card suit to bid. Advances never jump past game; a takeout double is
  answered in the best unbid suit (0-8 cheap, 9-11 jump, 12+ game);
  overcalls are raised with 3+ support on the 6-10/11-12/13+ ladder (13+
  without a stopper for notrump raises a minor overcall to 5m with 4+
  support; with only three, a cue bid of their suit shows a limit raise
  or better and the overcaller chooses 3NT with a stopper, signs off at
  the cheapest level with a minimum, or raises to game with 13+);
  opposite a weak jump overcall (5-9) the constructive advances — new
  suits, notrump rungs, the game raise, and the cue — all need about a
  king more, while simple and jump raises stay preemptive; and
  3NT needs only 12 opposite a sound overcall of a preempt; systems on
  over partner's 1NT overcall (direct or balancing), with the overcaller
  answering Stayman and completing transfers like a 1NT opener. Opposite
  the lighter balancing 1NT the advancer's strength thresholds rise by a
  king (invite 11-12, game 13+, Stayman 11+; transfers stay
  any-strength), and a sub-15 balancer declines invites by falling
  through to pass.
- Responder over an overcall: raises keep their uncontested meanings (major
  raises take priority over a negative double); negative doubles show 4+
  cards in the unbid major (exactly four at the one level — with five, bid
  the suit; both majors 4-4 when two are unbid), 6+ points at the one
  level, 8+ at the two level; free new suits are forcing (4+ at the one
  level, 5+/10+ at the two level, 5+/12+ at the three level); notrump bids
  show a stopper in their suit.
- Over RHO's takeout double: redouble = 10+ HCP without a fit, otherwise
  systems on.
- Opener after partner's negative double: bids the implied major with four
  (cheap/jump/game by strength), otherwise notrump with a stopper, a 6-card
  suit rebid, or a second suit.
- Reopening (pass-out) seat after an overcall of our opening: takeout
  double with at most two of their suit, a 6-card suit rebid, 1NT with
  18-19 and a stopper, a second suit, or a (possibly trap) pass.
- Sandwich/balancing seat with both opponents bidding: over a raised suit,
  sound overcalls, and takeout doubles if the raise can be weak (not over a
  limit raise, or a weak opening raised to game; 15+ HCP over 1M-P-4M);
  over a weak two raised to three, also 4H with 6+ hearts and 13+ points or
  5 hearts and 16+, and four of a minor with 6+ cards and 14+ points if the
  hand doesn't qualify for a double;
  over two different suits, a double showing 4+ in both unbid suits, a
  notrump overcall with both stoppers, or a sound suit overcall; over a 1NT response, sound overcalls and a
  takeout double of the opening suit; over a 2NT response, overcalls with a
  good 5-card suit (two of the top three honors) or 6+ cards, and a double
  with 17+ HCP; over a 3NT
  response, only a penalty double (17+ HCP and a stopper in the opening
  suit), which partner leaves in.
- Responder's second call in competition: after a negative double, opener's
  rebid is passed with a minimum, invited with 10-12, and raised to game
  with 13+; natural-bid sequences reuse the uncontested continuation logic
  (except 2NT, which stays natural in competition); when partner passes
  over LHO's bid, responder competes once more with 4 trumps or a 6-card
  suit; a reopening double by partner is passed for penalty with 4+ trumps
  and 8+ HCP, otherwise advanced like a takeout double.

### Known simplifications
- No suit-quality checks on preempts; no seat/vulnerability adjustments.
- 2C is HCP-only (no playing-trick evaluation); slam moves after a positive
  go through Blackwood or direct 6NT, never a quantitative raise.
- No 2NT feature-ask over weak twos.
- No preemptive jump raises and no strong jump shifts by responder
  (opener's jump-shift rebids exist; splinter responses to majors exist).
- Splinters apply only in uncontested auctions (the same double jump in
  competition is a natural free bid).
- Responder with 19+ HCP opposite a one-level opening and a natural rebid
  bids 6NT (or six of a known major fit) where it would bid 3NT; after a
  1NT rebid 19-20 invites with a quantitative 4NT. Opener with a
  self-sufficient major and slam values asks Blackwood over a two-over-one
  rather than jumping to game.
- Jacoby 2NT rebids don't show shortness; slam machinery is limited to
  Blackwood/Gerber ace-asks and quantitative 4NT (no king-asks, cue bids,
  or grand slams), and the fallback bidder never initiates a slam.
- Raise decisions use total points as a stand-in for support points.
- Responder's game bids in notrump don't check for stoppers (except in
  competition, where a stopper in the enemy suit is required); no
  new-minor-forcing/checkback after opener's 1NT rebid.
- No cue-bid raises, Jordan 2NT, or conventional defenses to 1NT (natural
  6-card overcalls and responder's penalty double only).
- The card-play AI does not yet use bidding inferences; feeding
  `explainSaycAuction`'s per-seat constraints into the Monte Carlo card
  distributions is a natural next step.

## Tools

```sh
flutter test test/bridge/                         # 400 tests, includes a
                                                  # 500-deal chaos fuzz test

# Choose or interpret bids from the command line:
dart run scripts/bridge_cli.dart "A2 AKJT Q32 9876" "1H pass"
dart run scripts/bridge_cli.dart "1D 1S" --describe X
dart run scripts/bridge_cli.dart "1S pass 2S pass 3S" --explain

# Self-play over random deals (reproducible from seed + index): reports
# hard failures (exceptions, illegal calls, runaway auctions, bids outside
# their own advertised ranges — all held at zero) and heuristic quality
# flags (thin/missed games, bad trump fits, light slams). bridge_selfplay
# prints per-deal detail (hands + auction); bidding_audit groups the same
# findings by category and rule for scanning at volume:
dart run scripts/bridge_selfplay.dart --deals 2000 --seed 7 [--examples 5] \
    [--category missed-game]
dart run scripts/bidding_audit.dart --deals 4000 --seed 42 [--category X]

# Fuzzing: replace calls with random legal ones at probability P, checking
# that the engine responds to auctions it would never produce itself
# legally, without exceptions, and with honest advertised meanings:
dart run scripts/bidding_audit.dart --deals 5000 --chaos 0.15

# Bidding accuracy against double-dummy truth (needs cpp/build_libdds.sh);
# --workers splits the deals across child processes with identical results
# (6000 deals take about 3 minutes with 12 workers, versus about 15 with
# one):
DDS_LIB=native/libdds.dylib dart run scripts/bidding_accuracy.dart \
    --deals 6000 --workers 12

# Five-of-a-minor games vs 3NT by the same side, double dummy, grouped by
# the rule that chose 5m (the lints treat both games alike):
DDS_LIB=native/libdds.dylib dart run scripts/minor_game_scan.dart --deals 20000

# Worst self-play deals by IMP loss against double-dummy par (shared with
# bidding_accuracy via lib/bridge/dd_scoring.dart), with each call's stated
# meaning (recurring rules are the signal):
DDS_LIB=native/libdds.dylib dart run scripts/dd_loss_scan.dart --deals 3000

# Fast par scoring for tuning: solve deals double dummy once into a cache
# file (about 10 minutes for 20000 deals with 9 workers), then score the
# engine against par from the cache in seconds. dd_eval splits the IMPs
# lost into categories (from the losing side's view) and, with --save /
# --compare, lists the deals whose auction changed between two versions
# with the net IMPs. The comparison reports two nets: against par, and
# side-aware (each changed deal scored for the side whose call changed
# first, by its own score). Judge competitive decisions (overcalls,
# preempts, balancing) by the side-aware net: par charges an opponent's
# resulting misjudgment to the call that caused it. --decisions breaks the
# side-aware net down by that first call's rule:
# (build/ is gitignored, so build/dd_cache survives between sessions.)
DDS_LIB=native/libdds.dylib dart run scripts/dd_tables.dart --seed 2026 \
    --deals 20000 --workers 9 --out build/dd_cache/seed2026.txt
dart run scripts/dd_eval.dart --tables build/dd_cache/seed2026.txt \
    --save before.txt
dart run scripts/dd_eval.dart --tables build/dd_cache/seed2026.txt \
    --compare before.txt \
    [--decisions] [--top N] [--show CATEGORY] [--hcp]

# Behavior fingerprint for refactors: every self-play position's call and
# stated meaning, one per line. Record before a change that should not alter
# bidding and diff after (add --chaos P to cover off-system auctions):
dart run scripts/auction_dump.dart --deals 4000 --seed 1 > before.txt

# Many positions per run, one "hand | history" (or "auto: four hands")
# line each:
dart run scripts/bidding_probe.dart < probes.txt

# Prove a position is reachable in AI-only play: deal the unknown hands
# ("_") until the engine itself bids every call of the prefix:
dart run scripts/complete_deal.dart "1S 2C 2S pass 4NT pass" \
    "AKQJ432 AKJ2 K2 -" _ _ _
```

`test/bridge/sayc_audit_test.dart` holds the cases from an adversarial audit
(2026-10), all on AI-only deals, plus six follow-up siblings; all are now
fixed and plain tests. New
known failures can use its `knownFailure` wrapper: the suite passes while
the engine still makes the bad call, and the case fails with "now passes"
once a fix makes it pass, to be turned back into a plain `test`.

### Audit conventions and current results (2026-10-06)

Seed 1 over 3000 deals is the held-out **test set**: fixes are mined from
other seeds (42 at 4000 deals is the current dev seed) so that seed 1 stays
an untouched before/after comparison. Findings there are expected to drift
down as gaps get fixed; a jump up means a regression.

| Run | Result |
| --- | --- |
| seed 1, 3000 deals (test set) | 516 findings, 0 hard failures |
| seed 42, 4000 deals (dev) | 651 findings, 0 hard failures |
| chaos 0.15, 5000 deals | 0 hard failures |

Seed 1 findings by category: fallback-used 312, missed-game 125,
silly-strain 52, missed-slam 15, thin-game 10, slam-light 1,
no-rule-matched 1. Fallback-used is monitoring, not failure (calls after
Michaels and the unusual 2NT go there by design); the lints are
heuristics, and the double-dummy par score below is the better guide:
the October 2026 tuning traded a few more thin games for a better score. The missed-game lint excuses
stops below game when an opponent-bid suit is unstopped, there is no
eight-card major fit, and the side holds under 28 points (no game is
attractive there); missed-slam mostly reflects the deliberately minimal
slam machinery.

Double-dummy accuracy over 6000 deals: games bid make 70.3% of the time
(precision), and 65.9% of double-dummy-makeable games get bid (recall).
73 slams are bid, of which 63 make (86.3% precision; the quantitative
raises and fit-auction Blackwood entries together lifted this from 15 bid
/ 12 making). Recall is 7.9% of DD slam chances — most DD "slams" lack the
combined strength any bidding system would need.

Precision and recall leave doubled contracts out, so they can't see
sacrifices. The script also scores every deal (non-vulnerable, doubled
contracts included) against double-dummy par — the result of both sides
bidding optimally from the double-dummy trick table, including
sacrifices — and reports the average IMPs lost per deal: currently 4.43
(4.49 before the October 2026 tuning), with 28.5% of deals within 10
points of par. Because the engine sits in all four seats, par charges
the whole deviation to the engine: a preempt or overcall that leads the
opponents astray counts as a loss even though it won for the side that
made it. Competitive thresholds are therefore tuned with dd_eval's
side-aware comparison instead; they cost about 0.015 IMPs/deal of this
score, by design. The absolute number is
harsh by design (par sees all four hands); compare it between versions.
Doubled contracts that went down are split into good sacrifices (cheaper
than the opponents' best makeable contract: 73, saving 17580 points)
and bad ones (104, costing 24450). The split is from the declaring side's
point of view, so our penalty doubles of their contracts count here too.
