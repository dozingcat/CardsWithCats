import 'dart:async';
import 'dart:collection';
import 'dart:math';
import 'dart:ui';

import 'package:flutter/material.dart';

import 'card_images.dart';
import 'cards/card.dart';
import 'cards/trick.dart';
import 'common.dart';
import 'effects/effects.dart';

enum AnimationMode {
  none,
  movingTrickCard,
  movingTrickToWinner,
}

enum AiMode {
  allAi,
  humanPlayer0,
}

const defaultCardImageSet = CardImageSet("default", "Default", .assets, "assets/cards/default", 521.0 / 726);

const cardImageSets = [
  defaultCardImageSet,
  CardImageSet("original", "Original", .assets, "assets/cards/original", 500.0 / 726),
  CardImageSet("large", "Large text", .assets, "assets/cards/large", 500.0 / 700),
  CardImageSet("large_four_color", "Large 4 color", .assets, "assets/cards/large_four_color", 500.0 / 700),
];

class Layout {
  late Size displaySize;
  late double playerHeight;
  late EdgeInsets padding;
  CardImageSet cardImageSet = defaultCardImageSet;

  double get cardAspectRatio => cardImageSet.aspectRatio;

  Rect cardArea() {
    final border = playerHeight * 0.9;
    return Rect.fromLTRB(border, border, displaySize.width - border, displaySize.height - border);
  }

  Size baseCardSize() {
    final ca = cardArea();
    return Size(ca.width * 0.4, ca.height * 0.4);
  }

  Rect trickCardAreaForPlayer(int playerIndex) {
    final ca = cardArea();
    final cs = baseCardSize();
    final centerXFrac = (playerIndex == 1)
        ? 0.25
        : (playerIndex == 3)
            ? 0.75
            : 0.5;
    final centerYFrac = (playerIndex == 0)
        ? 0.75
        : (playerIndex == 2)
            ? 0.25
            : 0.5;
    final centerX = ca.left + ca.width * centerXFrac;
    final centerY = ca.top + ca.height * centerYFrac;
    final fullRect = Rect.fromLTWH(centerX - cs.width / 2, centerY - cs.height / 2, cs.width, cs.height);
    return centeredSubrectWithAspectRatio(fullRect, cardAspectRatio);
  }

  Rect cardOriginAreaForPlayer(int playerIndex) {
    final w = displaySize.width;
    final h = displaySize.height;
    final ca = cardArea();
    final cardHeight = ca.height * 0.4;
    final cardWidth = ca.width * 0.4;
    switch (playerIndex) {
      case 0:
        return Rect.fromCenter(
            center: Offset(w / 2, h + cardHeight / 2), width: cardWidth, height: cardHeight);
      case 1:
        return Rect.fromCenter(
            center: Offset(-cardWidth / 2, h / 2), width: cardWidth, height: cardHeight);
      case 2:
        return Rect.fromCenter(
            center: Offset(w / 2, -cardHeight / 2), width: cardWidth, height: cardHeight);
      case 3:
        return Rect.fromCenter(
            center: Offset(w + cardWidth / 2, h / 2), width: cardWidth, height: cardHeight);
      default:
        throw Exception("Bad player index: $playerIndex");
    }
  }

  double dialogScale() {
    return (displaySize.shortestSide / 350).clamp(1.0, 2.0);
  }
}

Rect centeredSubrectWithAspectRatio(Rect parentRect, double aspectRatio) {
  final parentAspect = parentRect.width / parentRect.height;
  if (parentAspect > aspectRatio) {
    // Parent is wider, move in from left and right.
    final subrectWidth = parentRect.height * aspectRatio;
    return Rect.fromCenter(center: parentRect.center, width: subrectWidth, height: parentRect.height);
  }
  else {
    // Parent is taller, move in from top and bottom.
    final subrectHeight = parentRect.width / aspectRatio;
    return Rect.fromCenter(center: parentRect.center, width: parentRect.width, height: subrectHeight);
  }
}

const defaultTrumpBackgroundColor = Color.fromARGB(255, 255, 215, 0);

// Whether a card is a trump, for highlighting. Games where trumps aren't
// just the cards of one suit (e.g. the Rook card in Rook) provide their own.
typedef IsTrumpFn = bool Function(PlayingCard card);

// For games where the trumps are exactly the cards of the trump suit.
IsTrumpFn? trumpSuitPredicate(Suit? trumpSuit) =>
    trumpSuit == null ? null : (card) => card is SuitedCard && card.suit == trumpSuit;

// Not all card image sets have joker images, so fall back to this one.
const fallbackJokerImage = AssetImage("assets/cards/original/JOKER1.webp");

class PositionedCard extends StatelessWidget {
  final Rect rect;
  final PlayingCard card;
  final CardImageSet cardImageSet;
  final double dimming;
  final double rotation;
  final double opacity;
  final bool isTrump;
  final bool ignorePointer;
  final void Function(PlayingCard)? onCardClicked;
  final Color? backgroundColor;

  const PositionedCard({
    super.key,
    required this.rect,
    required this.card,
    required this.cardImageSet,
    this.onCardClicked,
    this.dimming = 0.0,
    this.rotation = 0.0,
    this.opacity = 1.0,
    this.ignorePointer = false,
    this.isTrump = false,
    this.backgroundColor,
  });

  Color? cardBackgroundColor() {
    if (backgroundColor != null) {
      return backgroundColor;
    }
    if (isTrump) {
      return defaultTrumpBackgroundColor;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final cardRect = centeredSubrectWithAspectRatio(rect, cardImageSet.aspectRatio);
    final cardStack = <Widget>[];
    // A background color tints the card by multiplying it with the card image,
    // so white areas become the background color and black areas stay black.
    // Dimming darkens the card by blending the tint color towards black.
    Color? tint = cardBackgroundColor();
    if (dimming > 0) {
      tint = Color.lerp(tint ?? Colors.white, Colors.black, dimming);
    }
    cardStack.add(Image(
      image: cardImageSet.imageProvider(card.toString()),
      color: tint,
      colorBlendMode: BlendMode.modulate,
      errorBuilder: (card is JokerCard) ? (context, error, stackTrace) => Image(
        image: fallbackJokerImage,
        fit: BoxFit.fill,
        color: tint,
        colorBlendMode: BlendMode.modulate,
      ) : null,
    ));

    // The card images don't have an edge border so we draw it manually.
    // Width of 0 makes the border one physical pixel.
    double cornerRadius = cardRect.width * 0.05;
    cardStack.add(Container(
      decoration: BoxDecoration(
        border: Border.all(
          color: const Color.fromRGBO(64, 64, 64, 1.0),
          width: 0,
        ),
        borderRadius: BorderRadius.circular(cornerRadius),
      ),
    ));

    // ClipRRect clips the card image to the rounded rect.
    return Positioned.fromRect(
      rect: cardRect,
      child: Transform.rotate(
        angle: rotation,
        child: GestureDetector(
          onTapDown: onCardClicked != null ? ((tap) => onCardClicked!(card)) : null,
          child: Opacity(
            opacity: opacity,
            child: IgnorePointer(
              ignoring: ignorePointer,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(cornerRadius),
                  boxShadow: [BoxShadow(
                    color: const Color(0x66000000),
                    blurRadius: cardRect.width * 0.02,
                  )],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(cornerRadius),
                  child: Stack(children: cardStack),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

String catImageForIndex(int index) => "assets/cats/cat${index + 1}.png";

class AiPlayerImage extends StatefulWidget {
  final Layout layout;
  final int playerIndex;
  final int? catImageIndex;
  // Called when the cat is tapped, to pet it.
  final void Function()? onTap;

  const AiPlayerImage({
    super.key,
    required this.layout,
    required this.playerIndex,
    this.catImageIndex,
    this.onTap,
  });

  static const imageAspectRatio = 156 / 112;

  // The area along the edge of the display for the player.
  static Rect playerRect(Layout layout, int playerIndex) {
    final displaySize = layout.displaySize;
    final playerSize = layout.playerHeight;
    switch (playerIndex) {
      case 0:
        return Rect.fromLTWH(0, displaySize.height - playerSize, displaySize.width, playerSize);
      case 1:
        return Rect.fromLTWH(1, 0, playerSize, displaySize.height);
      case 2:
        return Rect.fromLTWH(0, 1, displaySize.width, playerSize);
      case 3:
        return Rect.fromLTWH(
            displaySize.width - playerSize - 1, 0, playerSize, displaySize.height);
      default:
        return const Rect.fromLTWH(0, 0, 0, 0);
    }
  }

  // The area where the cat image is drawn, so that taps elsewhere in the
  // player's rect aren't treated as petting.
  static Rect visibleImageRect(Layout layout, int playerIndex) {
    final isSide = (playerIndex == 1 || playerIndex == 3);
    final playerSize = layout.playerHeight;
    final size = isSide
        ? Size(playerSize, playerSize * imageAspectRatio)
        : Size(playerSize * imageAspectRatio, playerSize);
    return Rect.fromCenter(center: playerRect(layout, playerIndex).center, width: size.width, height: size.height);
  }

  @override
  State<AiPlayerImage> createState() => _AiPlayerImageState();
}

class _AiPlayerImageState extends State<AiPlayerImage> with SingleTickerProviderStateMixin {
  // Squishes and bounces the cat when it's petted.
  late final AnimationController petAnimation =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 650));

  @override
  void dispose() {
    petAnimation.dispose();
    super.dispose();
  }

  void _handleTap() {
    final effects = Effects.of(context);
    if (effects != null) {
      petAnimation.forward(from: 0);
      effects.petHearts(widget.playerIndex);
    }
    widget.onTap?.call();
  }

  @override
  Widget build(BuildContext context) {
    final playerIndex = widget.playerIndex;
    final imageIndex = widget.catImageIndex ?? playerIndex;
    final imagePath = catImageForIndex(imageIndex);
    const imageAspectRatio = AiPlayerImage.imageAspectRatio;
    final rect = AiPlayerImage.playerRect(widget.layout, playerIndex);
    final angle = (playerIndex - 2) * pi / 2;
    final isSide = (playerIndex == 1 || playerIndex == 3);
    final scale = isSide ? imageAspectRatio : 1.0;
    final visibleImageSize = AiPlayerImage.visibleImageRect(widget.layout, playerIndex).size;

    // The squish is applied in a box sized to the image, so that it's
    // anchored at the image's edge. Side cats are laid out in a box as tall
    // as the display (they're only rotated when drawn), and scaling from the
    // bottom of that box would move the whole image.
    final image = Transform.rotate(
      angle: angle,
      child: Center(child: AspectRatio(
        aspectRatio: imageAspectRatio,
        child: AnimatedBuilder(
          animation: petAnimation,
          child: Image.asset(imagePath, fit: BoxFit.contain),
          builder: (context, child) {
            if (!petAnimation.isAnimating) {
              return child!;
            }
            // A damped squash and stretch, anchored at the cat's paws (the
            // bottom of the image before rotation, facing the table).
            final t = petAnimation.value;
            final wave = sin(t * 3 * pi) * (1 - t);
            return Transform(
              alignment: Alignment.bottomCenter,
              transform: Matrix4.diagonal3Values(1 + 0.12 * wave, 1 - 0.15 * wave, 1),
              child: child,
            );
          },
        ),
      )),
    );

    return Positioned.fromRect(
      rect: rect,
      child: Stack(children: [
        Container(
          color: Colors.transparent,
          width: rect.width,
          height: rect.height,
          // The image won't naturally take up the full width if rotated 90 degrees,
          // so in that case scale by the aspect ratio.
          child: Transform.scale(scale: scale, child: image),
        ),
        if (widget.onTap != null)
          Center(child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _handleTap,
            child: SizedBox.fromSize(size: visibleImageSize),
          )),
      ]),
    );
  }
}

class SpeechBubble extends StatelessWidget {
  final Layout layout;
  final int playerIndex;
  final String message;
  final double widthFraction;
  static const imageAspectRatio = 640.0 / 574;
  static const imagePath = "assets/misc/speech_bubble.png";

  const SpeechBubble({
    super.key,
    required this.layout,
    required this.playerIndex,
    required this.message,
    this.widthFraction = 0.2,
  });

  @override
  Widget build(BuildContext context) {
    var transform = Matrix4.identity();
    final dh = layout.displaySize.height;
    final dw = layout.displaySize.width;
    final playerHeight = layout.playerHeight;
    final imageWidth = min(playerHeight * 1.5, widthFraction * dw);
    final imageHeight = imageWidth / imageAspectRatio;
    final fontSize = imageHeight / 2;
    var top = 0.0;
    var left = 0.0;
    switch (playerIndex) {
      case 1:
        left = playerHeight / 2;
        top = dh / 2 - playerHeight * 1.6 / 2 - imageHeight;
        break;
      case 2:
        transform = Matrix4.rotationX(pi);
        left = dw / 2;
        top = playerHeight * 1.1;
        break;
      case 3:
        transform = Matrix4.rotationY(pi);
        left = dw - playerHeight / 2 - imageWidth;
        top = dh / 2 - playerHeight * 1.6 / 2 - imageHeight;
        break;
      case 0:
        left = dw / 2 - playerHeight / 2;
        top = dh - playerHeight - imageHeight;
        break;
    }

    return Positioned(
        top: top,
        left: left,
        width: imageWidth,
        height: imageHeight,
        child: Stack(
          children: [
            SizedBox(
              width: imageWidth,
              height: imageHeight,
              child: Transform(
                  alignment: Alignment.center,
                  transform: transform,
                  child: const Image(
                    image: AssetImage(imagePath),
                    fit: BoxFit.contain,
                    alignment: Alignment.center,
                  )),
            ),
            // Center the message in the content part of the bubble, which is
            // the upper ~73%. Except for player 2 where it's the lower 73%.
            Positioned(
                width: imageWidth,
                height: imageHeight * 0.73,
                top: (playerIndex == 2) ? 0.27 * imageHeight : 0,
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: imageWidth * 0.12),
                  child: Center(child: FittedBox(fit: BoxFit.scaleDown, child:
                    Text(message, style: TextStyle(fontSize: fontSize, height: 1)))))
            ),
          ],
        ));
  }
}

enum Mood { happy, veryHappy, mad }

class MoodBubble extends StatelessWidget {
  final Layout layout;
  final int playerIndex;
  final Mood mood;
  final double widthFraction;
  // If false, the bubble fills its parent instead of positioning itself, so
  // that it can be animated. Use `rectFor` to position it.
  final bool positioned;
  static const bubbleImageAspectRatio = 619.0 / 640;
  static const moodImageHeightFraction = 0.42;
  static const bubbleImagePath = "assets/misc/thought_bubble.png";
  static const moodImagePathPrefix = "assets/cats/";

  const MoodBubble({
    Key? key,
    required this.layout,
    required this.playerIndex,
    required this.mood,
    this.widthFraction = 0.2,
    this.positioned = true,
  }) : super(key: key);

  static Rect rectFor(Layout layout, int playerIndex, {double widthFraction = 0.2}) {
    final dh = layout.displaySize.height;
    final dw = layout.displaySize.width;
    final playerHeight = layout.playerHeight;
    final imageWidth = min(playerHeight * 1.5, widthFraction * dw);
    final imageHeight = imageWidth / bubbleImageAspectRatio;
    final (left, top) = switch (playerIndex) {
      1 => (playerHeight / 2, dh / 2 - playerHeight * 1.6 / 2 - imageHeight),
      2 => (dw / 2, playerHeight * 1.1),
      3 => (dw - playerHeight / 2 - imageWidth, dh / 2 - playerHeight * 1.6 / 2 - imageHeight),
      _ => (dw / 2 - playerHeight / 2, dh - playerHeight - imageHeight),
    };
    return Rect.fromLTWH(left, top, imageWidth, imageHeight);
  }

  String _moodImagePath() {
    switch (mood) {
      case Mood.happy:
        return moodImagePathPrefix + "emoji_happy_u1f63a.png";
      case Mood.veryHappy:
        return moodImagePathPrefix + "emoji_grin_u1f638.png";
      case Mood.mad:
        return moodImagePathPrefix + "emoji_mad_u1f63e.png";
    }
  }

  @override
  Widget build(BuildContext context) {
    final rect = rectFor(layout, playerIndex, widthFraction: widthFraction);
    final imageWidth = rect.width;
    final imageHeight = rect.height;
    final moodSize = imageHeight * moodImageHeightFraction;
    var transform = Matrix4.identity();
    final (moodXFrac, moodYFrac) = switch (playerIndex) {
      1 || 3 => (0.30, 0.15),
      2 => (0.33, 0.48),
      _ => (0.33, 0.12),
    };
    if (playerIndex == 2) {
      transform = Matrix4.rotationX(pi);
    } else if (playerIndex == 3) {
      transform = Matrix4.rotationY(pi);
    }

    final bubble = Opacity(
        opacity: 0.8,
        child: Stack(
          children: [
            SizedBox(
              width: imageWidth,
              height: imageHeight,
              child: Transform(
                alignment: Alignment.center,
                transform: transform,
                child: Image.asset(bubbleImagePath, fit: BoxFit.contain),
              ),
            ),
            Positioned(
              top: moodYFrac * imageHeight,
              left: moodXFrac * imageWidth,
              width: moodSize,
              height: moodSize,
              child: Image.asset(_moodImagePath(), fit: BoxFit.contain),
            ),
          ],
        ));
    return positioned ? Positioned.fromRect(rect: rect, child: bubble) : bubble;
  }
}

// The moods of the players, shared between the game displays (which set
// moods in response to game events) and the cat images (which can be petted).
// Games use it like a map from player index to mood. Moods from petting last
// for `petDuration` unless the game sets a mood for that player; `clear` and
// `containsValue` ignore them, since games clear moods after every card and
// check for moods to decide which sounds to play.
class PlayerMoodController extends ChangeNotifier {
  static const petDuration = Duration(seconds: 3);

  final Map<int, Mood> _moods = {};
  // Players who are happy because they were petted, rather than because of
  // something in the game. Their mood is removed when the timer fires.
  final Map<int, Timer> _petTimers = {};
  Timer? _clearTimer;

  Mood? operator [](int player) => _moods[player];

  // Game events take precedence over petting.
  void operator []=(int player, Mood mood) {
    _petTimers.remove(player)?.cancel();
    _moods[player] = mood;
    notifyListeners();
  }

  bool containsKey(int player) => _moods.containsKey(player);
  bool containsValue(Mood mood) => _moods.entries.any((e) => e.value == mood && !isPetted(e.key));
  bool get isEmpty => _moods.isEmpty;
  Map<int, Mood> get moods => UnmodifiableMapView(_moods);

  // Whether the player's mood is from being petted.
  bool isPetted(int player) => _petTimers.containsKey(player);

  // Removes the moods set by the game.
  void clear() {
    _clearTimer?.cancel();
    _clearTimer = null;
    final numMoods = _moods.length;
    _moods.removeWhere((player, _) => !isPetted(player));
    if (_moods.length != numMoods) {
      notifyListeners();
    }
  }

  // Calls `clear` after `delay`, unless it's called before then.
  void clearAfter(Duration delay) {
    _clearTimer?.cancel();
    _clearTimer = Timer(delay, clear);
  }

  // A happy or very happy cat stays that way. Otherwise the cat is happy for
  // `petDuration`, and then has no mood. Petting again restarts the timer.
  void pet(int player) {
    final mood = _moods[player];
    if ((mood == Mood.happy || mood == Mood.veryHappy) && !isPetted(player)) {
      return;
    }
    _petTimers.remove(player)?.cancel();
    _petTimers[player] = Timer(petDuration, () {
      _petTimers.remove(player);
      _moods.remove(player);
      notifyListeners();
    });
    _moods[player] = Mood.happy;
    notifyListeners();
  }

  @override
  void dispose() {
    _clearTimer?.cancel();
    for (final t in _petTimers.values) {
      t.cancel();
    }
    super.dispose();
  }
}

// Draws the mood bubbles for the AI players. Bubbles fade in when they
// appear, and fade out when they're removed if `fadeOutMillis` is nonzero.
class PlayerMoods extends StatelessWidget {
  final Layout layout;
  final PlayerMoodController moods;
  // Where each player is drawn, if not at their player index.
  final int Function(int playerIndex)? displayIndexForPlayer;
  final int fadeInMillis;
  final int fadeOutMillis;
  // Petting should show the bubble right away.
  static const petFadeInMillis = 200;

  const PlayerMoods({
    super.key,
    required this.layout,
    required this.moods,
    this.displayIndexForPlayer,
    this.fadeInMillis = 1000,
    this.fadeOutMillis = 0,
  });

  Widget _bubbleForPlayer(int player, bool fancy) {
    final mood = moods[player];
    final displayIndex = displayIndexForPlayer?.call(player) ?? player;
    return Positioned.fill(child: AnimatedSwitcher(
      duration: Duration(milliseconds: moods.isPetted(player) ? petFadeInMillis : fadeInMillis),
      reverseDuration: Duration(milliseconds: fadeOutMillis),
      child: (mood == null)
          ? const SizedBox.shrink()
          : Stack(
              // Keyed by display position too, so a bubble that moves (in
              // bridge when the display rotates) is redrawn there.
              key: ValueKey((mood, displayIndex)),
              children: [
                if (fancy)
                  Positioned.fromRect(
                    rect: MoodBubble.rectFor(layout, displayIndex),
                    child: AnimatedMoodBubble(
                      mood: mood,
                      playerIndex: displayIndex,
                      child: MoodBubble(layout: layout, playerIndex: displayIndex, mood: mood, positioned: false),
                    ),
                  )
                else
                  MoodBubble(layout: layout, playerIndex: displayIndex, mood: mood),
              ],
            ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    // Mood bubbles are decorative and are drawn above the dialogs. Image hit
    // tests as opaque across its whole box (transparent pixels included), so
    // without this the bubbles swallow taps aimed at whatever is underneath
    // them.
    final fancy = Effects.enabledOf(context);
    return IgnorePointer(child: ListenableBuilder(
      listenable: moods,
      builder: (context, _) => Stack(children: [
        for (final p in const [1, 2, 3]) _bubbleForPlayer(p, fancy),
      ]),
    ));
  }
}

// A mood bubble that pops out from the cat and bobs gently, with particles
// for the mood: sparkles when happy, hearts when very happy, and steam when
// mad (along with some shaking).
class AnimatedMoodBubble extends StatefulWidget {
  final Mood mood;
  final int playerIndex;
  final Widget child;

  const AnimatedMoodBubble({super.key, required this.mood, required this.playerIndex, required this.child});

  @override
  State<AnimatedMoodBubble> createState() => _AnimatedMoodBubbleState();
}

class _AnimatedMoodBubbleState extends State<AnimatedMoodBubble> with SingleTickerProviderStateMixin {
  late final AnimationController controller =
      AnimationController(vsync: this, duration: const Duration(seconds: 1000))..forward();
  double emitAccumulator = 0;
  Size size = Size.zero;

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  // Where the bubble pops out from: the corner nearest the cat.
  Alignment get _origin => switch (widget.playerIndex) {
        1 => Alignment.bottomLeft,
        2 => Alignment.topLeft,
        3 => Alignment.bottomRight,
        _ => Alignment.bottomLeft,
      };

  Iterable<Particle> _emit(double dt, Random rng) {
    final (rate, recipe) = switch (widget.mood) {
      Mood.happy => (2.5, _sparkle),
      Mood.veryHappy => (5.0, _heart),
      Mood.mad => (7.0, _steam),
    };
    emitAccumulator += dt * rate;
    final particles = <Particle>[];
    while (emitAccumulator >= 1) {
      emitAccumulator -= 1;
      particles.add(recipe(rng));
    }
    return particles;
  }

  double _between(Random rng, double lo, double hi) => lo + rng.nextDouble() * (hi - lo);

  Offset _randomEdgePoint(Random rng) =>
      Offset(_between(rng, 0.1, 0.9) * size.width, _between(rng, 0.05, 0.6) * size.height);

  Particle _sparkle(Random rng) => Particle(
        position: _randomEdgePoint(rng),
        velocity: Offset(0, -size.height * 0.15),
        size: size.width * _between(rng, 0.08, 0.14),
        color: rng.nextBool() ? const Color(0xFFFFD54F) : Colors.white,
        shape: ParticleShape.star,
        twinkle: true,
        phase: rng.nextDouble() * pi,
        lifetime: _between(rng, 0.6, 1.0),
      );

  Particle _heart(Random rng) {
    final s = size.width;
    return Particle(
      position: Offset(_between(rng, 0.15, 0.85) * s, size.height * _between(rng, 0.1, 0.4)),
      velocity: Offset(_between(rng, -0.15, 0.15) * s, -_between(rng, 0.45, 0.8) * s),
      size: s * _between(rng, 0.1, 0.17),
      color: [const Color(0xFFE91E63), const Color(0xFFFF4081), const Color(0xFFFFD54F)][rng.nextInt(3)],
      shape: rng.nextInt(4) == 0 ? ParticleShape.star : ParticleShape.heart,
      sway: s * 0.06,
      swayFrequency: 1.2,
      phase: rng.nextDouble() * 2 * pi,
      lifetime: _between(rng, 0.8, 1.2),
      fadeStart: 0.4,
    );
  }

  Particle _steam(Random rng) {
    final s = size.width;
    // Puffs rise from the top of the bubble (the bottom for the top player,
    // whose bubble is upside down).
    final fromTop = widget.playerIndex != 2;
    return Particle(
      position: Offset(_between(rng, 0.25, 0.75) * s, fromTop ? size.height * 0.08 : size.height * 0.92),
      velocity: Offset(_between(rng, -0.2, 0.2) * s, (fromTop ? -1 : 1) * _between(rng, 0.3, 0.55) * s),
      size: s * _between(rng, 0.12, 0.2),
      growth: 1.6,
      color: rng.nextInt(3) == 0 ? const Color(0x99D32F2F) : const Color(0x88616161),
      shape: ParticleShape.smoke,
      lifetime: _between(rng, 0.6, 0.9),
      fadeStart: 0.2,
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      size = constraints.biggest;
      return Stack(clipBehavior: Clip.none, children: [
        Positioned.fill(child: ParticleField(emitter: _emit)),
        AnimatedBuilder(
          animation: controller,
          child: widget.child,
          builder: (context, child) {
            final seconds = controller.value * 1000;
            final pop = Curves.elasticOut.transform((seconds / 0.7).clamp(0.0, 1.0));
            final bob = sin(seconds * 2 * pi * 0.6) * size.height * 0.03;
            final shake = (widget.mood == Mood.mad)
                ? sin(seconds * 2 * pi * 9) * size.width * 0.025 * (sin(seconds * 2 * pi * 0.5) > 0.3 ? 1 : 0)
                : 0.0;
            return Transform.translate(
              offset: Offset(shake, bob),
              child: Transform.scale(scale: max(0.0, pop), alignment: _origin, child: child),
            );
          },
        ),
      ]);
    });
  }
}

class PlayerMessagesOverlay extends StatelessWidget {
  final Layout layout;
  final List<String> messages;

  const PlayerMessagesOverlay({Key? key, required this.layout, required this.messages})
      : super(key: key);

  @override
  Widget build(BuildContext context) {
    Widget makeTextContainer(String msg, Offset offset) {
      return Transform.translate(
          offset: offset,
          child: Container(
              decoration: BoxDecoration(
                  color: const Color.fromARGB(208, 255, 255, 255),
                  border: Border.all(
                    color: const Color.fromARGB(128, 0, 0, 0),
                  ),
                  borderRadius: const BorderRadius.all(Radius.circular(20))),
              child: Padding(
                  padding: const EdgeInsets.all(10),
                  child: Text(msg,
                      style: const TextStyle(
                        color: Color.fromARGB(224, 0, 0, 0),
                        fontSize: 18,
                      )))));
    }

    const spacer = Expanded(child: SizedBox());
    // Get approximate height of the containers so we can position them accurately.
    final messageLineCounts = [...messages.map((m) => m.split("\n").length)];
    final approxContainerHeights = [...messageLineCounts.map((n) => 24 + 20 * n)];
    final p1Offset = Offset(0, layout.playerHeight * 0.75 + approxContainerHeights[1] / 2);
    final p3Offset = Offset(0, layout.playerHeight * 0.75 + approxContainerHeights[3] / 2);
    final overlays = Column(children: [
      Row(children: [
        spacer,
        makeTextContainer(messages[2], Offset(0, layout.playerHeight)),
        spacer,
      ]),
      Expanded(
          child: Row(children: [
        const SizedBox(width: 5),
        makeTextContainer(messages[1], p1Offset),
        spacer,
        makeTextContainer(messages[3], p3Offset),
        const SizedBox(width: 5),
      ])),
      Row(children: [
        spacer,
        makeTextContainer(messages[0], Offset(0, -layout.playerHeight / 2)),
        spacer,
      ]),
    ]);

    return TweenAnimationBuilder(
      tween: Tween(begin: 0.0, end: 1.0),
      duration: const Duration(milliseconds: 250),
      child: overlays,
      builder: (BuildContext context, double opacity, Widget? child) {
        return Opacity(opacity: opacity, child: child);
      },
    );
  }
}

class DisplayedHand {
  int playerIndex;
  List<PlayingCard> cards;
  HandDisplayStyle displayStyle;
  // If false, side hands are drawn close to the display edge instead of
  // leaving room for a player avatar.
  bool leaveAvatarSpace;

  DisplayedHand({
    required this.playerIndex,
    required this.cards,
    this.displayStyle = HandDisplayStyle.normal,
    this.leaveAvatarSpace = true,
  });
}

// HandOrdering describes how to sort cards for display. There's always a
// function to determine the relative order of two cards, and there may be a
// suit order used for UI like the dummy layout that puts suits in columns.
typedef HandOrderingCompareFn = int Function(PlayingCard a, PlayingCard b);

class HandOrdering {
  final HandOrderingCompareFn compareFn;
  final List<Suit>? suitOrder;

  const HandOrdering(this.compareFn, this.suitOrder);
}

HandOrdering handOrderingDescendingInSuitOrder(final List<Suit> suitOrder) {
  int compareFn(PlayingCard a, PlayingCard b) {
    final sa = a as SuitedCard;
    final sb = b as SuitedCard;
    int suitA = suitOrder.indexOf(sa.suit);
    int suitB = suitOrder.indexOf(sb.suit);
    if (suitA != suitB) {
      return (suitA < suitB) ? -1 : 1;
    }
    return sa.rank.isHigherThan(sb.rank) ? -1 : 1;
  }
  return HandOrdering(compareFn, suitOrder);
}

List<PlayingCard> sortedCardsWithOrdering(
    final List<PlayingCard> cards, final HandOrdering ordering) {
  final sorted = List.of(cards);
  sorted.sort(ordering.compareFn);
  return sorted;
}

class TrickCards extends StatelessWidget {
  final Layout layout;
  final TrickInProgress<PlayingCard> currentTrick;
  final List<Trick<PlayingCard>> previousTricks;
  final AnimationMode animationMode;
  final int numPlayers;
  final void Function() onTrickCardAnimationFinished;
  final void Function() onTrickToWinnerAnimationFinished;
  final List<DisplayedHand> displayedHands;
  final HandOrdering handOrdering;
  final IsTrumpFn? isTrump;
  final Map<PlayingCard, Color>? cardBackgroundColors;
  final bool transparentIfOverPlayerCards;
  final Function(PlayingCard)? onCardClicked;

  const TrickCards({
    super.key,
    required this.layout,
    required this.currentTrick,
    required this.previousTricks,
    required this.animationMode,
    required this.numPlayers,
    required this.onTrickCardAnimationFinished,
    required this.onTrickToWinnerAnimationFinished,
    required this.displayedHands,
    required this.handOrdering,
    this.isTrump,
    this.cardBackgroundColors,
    this.transparentIfOverPlayerCards = false,
    this.onCardClicked,
  });

  @override
  Widget build(BuildContext context) {
    if (animationMode == AnimationMode.movingTrickToWinner) {
      return _trickCardsAnimatingToWinner(layout, previousTricks.last);
    }
    List<Widget> cardWidgets = [];
    if (currentTrick.cards.isNotEmpty) {
      if (animationMode == AnimationMode.movingTrickCard) {
        cardWidgets.addAll(_trickCardsWithLastAnimating(
            layout, currentTrick.leader, numPlayers, currentTrick.cards));
      } else {
        cardWidgets
            .addAll(_staticTrickCards(layout, currentTrick.leader, numPlayers, currentTrick.cards));
      }
    } else if (previousTricks.isNotEmpty) {
      final trick = previousTricks.last;
      if (animationMode == AnimationMode.movingTrickCard) {
        cardWidgets
            .addAll(_trickCardsWithLastAnimating(layout, trick.leader, numPlayers, trick.cards));
      } else {
        // Finished animating trick to winner, don't show any cards.
      }
    }
    return Stack(children: cardWidgets);
  }

  Widget _trickCardForPlayer(
      final Layout layout, final PlayingCard card, int playerIndex,
      {double opacity = 1, bool ignorePointer = false}) {
    final cardRect = layout.trickCardAreaForPlayer(playerIndex);
    return PositionedCard(
        cardImageSet: layout.cardImageSet,
        rect: cardRect,
        card: card,
        isTrump: isTrump?.call(card) ?? false,
        backgroundColor: cardBackgroundColors?[card],
        onCardClicked: onCardClicked,
        opacity: opacity,
        ignorePointer: ignorePointer,
    );
  }

  // In the static case, use transparency if a trick card would intersect any
  // of the displayed player cards and if `transparentIfOverPlayerCards` is set,
  // which it is when the human is deciding which card to play.
  List<Widget> _staticTrickCards(
      final Layout layout, int leader, int numPlayers, List<PlayingCard> cards) {

    double scale = 1.0;
    final List<Rect> handRects = [];

    if (transparentIfOverPlayerCards) {
      scale = computeScaleForNonintersectingPlayerHands(
          layout: layout, playerHands: displayedHands, handOrdering: handOrdering);
      for (final h in displayedHands) {
        var rects = playerHandCardRects(
            layout, h.cards, handOrdering,
            playerIndex: h.playerIndex,
            displayStyle: h.displayStyle,
            scaleMultiplier: scale,
            leaveAvatarSpace: h.leaveAvatarSpace).values.toList();
        if (h.playerIndex == 1 || h.playerIndex == 3) {
          rects = rects.map((r) => Rect.fromCenter(center: r.center, width: r.height, height: r.width)).toList();
        }
        handRects.addAll(rects);
      }
    }

    List<Widget> cardWidgets = [];
    for (int i = 0; i < cards.length; i++) {
      int p = (leader + i) % numPlayers;
      final trickCardRect = layout.trickCardAreaForPlayer(p);
      bool intersects = transparentIfOverPlayerCards && anyRectsIntersect([trickCardRect], handRects);
      double opacity = intersects ? 0.7 : 1.0;
      cardWidgets.add(_trickCardForPlayer(layout, cards[i], p, opacity: opacity, ignorePointer: intersects));
    }
    return cardWidgets;
  }

  List<Widget> _trickCardsWithLastAnimating(
      final Layout layout, int leader, int numPlayers, List<PlayingCard> cards) {
    final cardsWithoutLast = cards.sublist(0, cards.length - 1);
    List<Widget> cardWidgets =
        List.of(_staticTrickCards(layout, leader, numPlayers, cardsWithoutLast));
    // animPlayer is the "internal" player index, not accounting for any display adjustment
    // (e.g. moving the dummy to the top in bridge).
    final animPlayer = (leader + cards.length - 1) % numPlayers;
    final endRect = layout.trickCardAreaForPlayer(animPlayer);
    var startRect = layout.cardOriginAreaForPlayer(animPlayer);
    List<DisplayedHand> matchingDisplayedHands = displayedHands.where((d) => d.playerIndex == animPlayer).toList();
    bool startsFromVisibleHand = false;
    int? playerDisplayIndex;
    if (matchingDisplayedHands.isNotEmpty) {
      final dh = matchingDisplayedHands[0];
      // We want to know where the card was drawn in the player's hand. It's not
      // there now, so we have to compute the card rects as if it were.
      // FIXME: This should take into account all displayed hands because they
      // might need to be scaled down to avoid intersections.
      final previousHandCards = [...dh.cards, cards.last];
      startRect =
          playerHandCardRects(layout, previousHandCards, handOrdering!, playerIndex: animPlayer, displayStyle: dh.displayStyle, leaveAvatarSpace: dh.leaveAvatarSpace)[cards.last]!;
      startsFromVisibleHand = true;
      playerDisplayIndex = dh.playerIndex;
    }

    cardWidgets.add(TweenAnimationBuilder(
        tween: Tween(begin: 0.0, end: 1.0),
        duration: const Duration(milliseconds: 200),
        onEnd: onTrickCardAnimationFinished,
        builder: (BuildContext context, double frac, Widget? child) {
          double rotation = 0;
          Rect animRect = Rect.lerp(startRect, endRect, frac)!;
          // Starting size and rotation for visible cards is determined by where the card was shown before.
          // For cards whose hand isn't shown, make it grow as it comes from the player's card origin.
          if (startsFromVisibleHand) {
            rotation = cardRotationForPlayerIndex(playerDisplayIndex ?? 1) * (1 - frac);
          }
          else {
            final scale = 0.25 + (0.75 * frac);
            animRect = Rect.fromCenter(center: animRect.center, width: startRect.width * scale, height: startRect.height * scale);
          }
          final lastCard = cards.last;
          return PositionedCard(
              cardImageSet: layout.cardImageSet,
              rect: animRect,
              card: cards.last,
              isTrump: isTrump?.call(lastCard) ?? false,
              backgroundColor: cardBackgroundColors?[lastCard],
              rotation: rotation,
              onCardClicked: onCardClicked,
          );
        }));

    return cardWidgets;
  }

  Widget _trickCardsAnimatingToWinner(final Layout layout, final Trick<PlayingCard> trick) {
    // Negative animation value means not moving. It might be better to have
    // a separate state for "waiting to move trick", but that would make state
    // transition logic more complex.
    return TweenAnimationBuilder(
        tween: Tween(begin: -3.0, end: 1.0),
        duration: const Duration(milliseconds: 1000),
        onEnd: onTrickToWinnerAnimationFinished,
        builder: (BuildContext context, double t, Widget? child) {
          final List<Widget> cardWidgets = [];
          final endRect = layout.cardOriginAreaForPlayer(trick.winner);
          for (int i = 0; i < trick.cards.length; i++) {
            int p = (trick.leader + i) % trick.cards.length;
            final startRect = layout.trickCardAreaForPlayer(p);
            final center = startRect.center + (endRect.center - startRect.center) * max(0, t);
            final scale = (t < 0) ? 1 : 1 - 0.75 * t;
            Rect animRect =
                Rect.fromCenter(center: center, width: endRect.width * scale, height: endRect.height * scale);
            cardWidgets.add(
                PositionedCard(
                    cardImageSet: layout.cardImageSet,
                    rect: animRect,
                    card: trick.cards[i],
                    isTrump: isTrump?.call(trick.cards[i]) ?? false,
                    backgroundColor: cardBackgroundColors?[trick.cards[i]],
                ));
          }
          return Stack(children: cardWidgets);
        });
  }
}

class BidTableEntry {
  final int player;
  final String label;

  const BidTableEntry(this.player, this.label);
}

/// An auction as a table with one column per player (in player index order),
/// and bids in order from left to right and top to bottom. Players don't have
/// to bid in strict rotation (e.g. in Rook, players who have passed are
/// skipped); a new row starts whenever the next bidder is at or to the left of
/// the previous one.
class BidTable extends StatelessWidget {
  // Exactly four header cells, in player index order.
  final List<Widget> headerCells;
  final List<BidTableEntry> entries;
  // The player who bid first (or will bid first if there are no entries yet),
  // which determines the empty cells at the start of the first row.
  final int firstBidder;
  // If not null, shows "?" in this player's column after the last entry.
  final int? nextBidder;
  // If not null, the entry at this index is highlighted.
  final int? selectedIndex;
  final void Function(int entryIndex)? onEntryTapped;

  const BidTable({
    super.key,
    required this.headerCells,
    required this.entries,
    required this.firstBidder,
    this.nextBidder,
    this.selectedIndex,
    this.onEntryTapped,
  });

  @override
  Widget build(BuildContext context) {
    const numColumns = 4;
    final List<List<Widget?>> rows = [];
    int previousColumn = firstBidder - 1;
    void addCell(int column, Widget cell) {
      if (rows.isEmpty || column <= previousColumn) {
        rows.add(List.filled(numColumns, null));
      }
      rows.last[column] = cell;
      previousColumn = column;
    }

    for (int i = 0; i < entries.length; i++) {
      final isSelected = (i == selectedIndex);
      addCell(entries[i].player, GestureDetector(
        onTap: (onEntryTapped != null) ? () => onEntryTapped!(i) : null,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: const BorderRadius.all(Radius.circular(12)),
            color: isSelected ? Colors.white : Colors.transparent,
          ),
          child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Text(entries[i].label, textAlign: TextAlign.center)),
        ),
      ));
    }
    if (nextBidder != null) {
      addCell(nextBidder!, const Text("?", textAlign: TextAlign.center));
    }

    return Table(
      defaultVerticalAlignment: TableCellVerticalAlignment.middle,
      defaultColumnWidth: const IntrinsicColumnWidth(),
      children: [
        TableRow(children: headerCells),
        for (final row in rows)
          TableRow(children: [for (final cell in row) cell ?? const SizedBox()]),
      ],
    );
  }
}

class GameTypeDropdown extends StatelessWidget {
  final GameType gameType;
  final Function(GameType?) onChanged;
  final TextStyle textStyle;

  const GameTypeDropdown({
    super.key,
    required this.gameType,
    required this.onChanged,
    required this.textStyle,
  });

  @override
  Widget build(BuildContext context) {
    return DropdownButton(
      value: gameType,
      items: [
        DropdownMenuItem(value: GameType.hearts, child: Text('Hearts', style: textStyle)),
        DropdownMenuItem(value: GameType.spades, child: Text('Spades', style: textStyle)),
        DropdownMenuItem(value: GameType.ohHell, child: Text('Oh Hell', style: textStyle)),
        DropdownMenuItem(value: GameType.bridge, child: Text('Bridge', style: textStyle)),
        DropdownMenuItem(value: GameType.rook, child: Text('Rook', style: textStyle)),
        DropdownMenuItem(value: GameType.fiveHundred, child: Text('500', style: textStyle)),
      ],
      onChanged: onChanged,
    );
  }
}

Widget paddingAll(final double paddingPx, final Widget child) {
  return Padding(padding: EdgeInsets.all(paddingPx), child: child);
}

Widget paddingHorizontal(final double paddingPx, final Widget child) {
  return Padding(padding: EdgeInsets.only(left: paddingPx, right: paddingPx), child: child);
}

class ClaimRemainingTricksDialog extends StatelessWidget {
  final Function() onOk;
  final String message;
  final bool isHuman;
  final int? catImageIndex;

  const ClaimRemainingTricksDialog({
    super.key,
    required this.onOk,
    this.message = "Remaining tricks claimed",
    this.isHuman = false,
    this.catImageIndex,
  });

  @override
  Widget build(BuildContext context) {
    Layout layout = computeLayout(context);
    const dialogBackgroundColor = Color.fromARGB(0x80, 0xd8, 0xd8, 0xd8);

    final dialog = Center(
        child: Transform.scale(scale: layout.dialogScale(), child: Dialog(
          insetPadding: EdgeInsets.zero,
          backgroundColor: dialogBackgroundColor,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            paddingAll(15, Text(message)),
            paddingAll(
                15,
                ElevatedButton(
                  onPressed: onOk,
                  child: const Text("OK"),
                )),
          ])
        ))
    );

    return dialog;
  }
}

enum HandDisplayStyle {
  normal,
  dummy,
}

double cardRotationForPlayerIndex(int playerIndex) {
  if (playerIndex == 1) {
    return -pi / 2;
  }
  if (playerIndex == 3) {
    return pi / 2;
  }
  return 0;
}

class PlayerHandCards extends StatelessWidget {
  final Layout layout;
  final HandOrdering handOrdering;
  final List<PlayingCard> cards;
  final Iterable<PlayingCard> highlightedCards;
  final void Function(PlayingCard)? onCardClicked;
  final List<PlayingCard>? animateFromCards;
  final IsTrumpFn? isTrump;
  final Map<PlayingCard, Color>? cardBackgroundColors;
  final int playerIndex;
  final HandDisplayStyle displayStyle;
  final double scaleMultiplier;
  final bool leaveAvatarSpace;

  const PlayerHandCards({
    super.key,
    required this.layout,
    required this.handOrdering,
    required this.cards,
    required this.highlightedCards,
    this.animateFromCards,
    this.isTrump,
    this.cardBackgroundColors,
    this.onCardClicked,
    this.playerIndex = 0,
    this.displayStyle = HandDisplayStyle.normal,
    this.scaleMultiplier = 1,
    this.leaveAvatarSpace = true,
  });

  @override
  Widget build(BuildContext context) {
    final rects = playerHandCardRects(layout, cards, handOrdering, playerIndex: playerIndex, displayStyle: displayStyle, scaleMultiplier: scaleMultiplier, leaveAvatarSpace: leaveAvatarSpace);

    double rotation = cardRotationForPlayerIndex(playerIndex);

    if (animateFromCards != null) {
      final previousRects = playerHandCardRects(layout, animateFromCards!, handOrdering, playerIndex: playerIndex, displayStyle: displayStyle, scaleMultiplier: scaleMultiplier, leaveAvatarSpace: leaveAvatarSpace);
      return TweenAnimationBuilder(
          tween: Tween(begin: 0.0, end: 1.0),
          duration: const Duration(milliseconds: 200),
          builder: (BuildContext context, double fraction, Widget? child) {
            final List<Widget> cardImages = [];
            for (final entry in rects.entries) {
              final card = entry.key;
              final startRect = previousRects[card]!;
              final endRect = entry.value;
              cardImages.add(PositionedCard(
                cardImageSet: layout.cardImageSet,
                rect: Rect.lerp(startRect, endRect, fraction)!,
                card: card,
                isTrump: isTrump?.call(card) ?? false,
                dimming: highlightedCards.contains(card) ? 0.0 : 0.5,
                onCardClicked: onCardClicked,
                rotation: rotation,
                backgroundColor: cardBackgroundColors?[card],
              ));
            }
            return Stack(children: cardImages);
          });
    }

    final List<Widget> cardImages = [];
    for (final entry in rects.entries) {
      final card = entry.key;
      cardImages.add(PositionedCard(
        cardImageSet: layout.cardImageSet,
        rect: entry.value,
        card: card,
        isTrump: isTrump?.call(card) ?? false,
        dimming: highlightedCards.contains(card) ? 0.0 : 0.5,
        onCardClicked: onCardClicked,
        rotation: rotation,
        backgroundColor: cardBackgroundColors?[card],
      ));
    }
    return Stack(children: cardImages);
  }
}

class PlayerHandParams {
  final Key? key;
  final int playerIndex;
  final List<PlayingCard> cards;
  final Iterable<PlayingCard> highlightedCards;
  final void Function(PlayingCard)? onCardClicked;
  final List<PlayingCard>? animateFromCards;
  final HandDisplayStyle displayStyle;
  // If false, side hands are drawn close to the display edge instead of
  // leaving room for a player avatar.
  final bool leaveAvatarSpace;

  PlayerHandParams({
    this.key,
    required this.playerIndex,
    required this.cards,
    required this.highlightedCards,
    this.animateFromCards,
    this.onCardClicked,
    this.displayStyle = HandDisplayStyle.normal,
    this.leaveAvatarSpace = true,
  });

  DisplayedHand toDisplayedHand() {
    return DisplayedHand(
      cards: cards,
      playerIndex: playerIndex,
      displayStyle: displayStyle,
      leaveAvatarSpace: leaveAvatarSpace,
    );
  }
}

class MultiplePlayerHandCards extends StatelessWidget {
  final Layout layout;
  final List<PlayerHandParams> playerHands;
  final HandOrdering handOrdering;
  final IsTrumpFn? isTrump;
  final Map<PlayingCard, Color>? cardBackgroundColors;

  const MultiplePlayerHandCards({
    super.key,
    required this.layout,
    required this.playerHands,
    required this.handOrdering,
    this.isTrump,
    this.cardBackgroundColors,
  });

  @override
  Widget build(BuildContext context) {
    final scaleMultiplier = computeScaleForNonintersectingPlayerHands(
      layout: layout,
      playerHands: playerHands.map((h) => h.toDisplayedHand()).toList(),
      handOrdering: handOrdering,
    );

    return Stack(children: [
      ...playerHands.map((ph) => PlayerHandCards(
        key: ph.key,
        layout: layout,
        playerIndex: ph.playerIndex,
        cards: ph.cards,
        highlightedCards: ph.highlightedCards,
        handOrdering: handOrdering,
        animateFromCards: ph.animateFromCards,
        isTrump: isTrump,
        cardBackgroundColors: cardBackgroundColors,
        onCardClicked: ph.onCardClicked,
        displayStyle: ph.displayStyle,
        scaleMultiplier: scaleMultiplier,
        leaveAvatarSpace: ph.leaveAvatarSpace,
      ))
    ]);
  }
}

bool anyRectsIntersect(List<Rect> rects1, List<Rect> rects2) {
  for (final r1 in rects1) {
    for (final r2 in rects2) {
      if (!r1.intersect(r2).isEmpty) {
        return true;
      }
    }
  }
  return false;
}

// Returns the factor by which all cards in `playerHands` should be scaled so
// that no two cards from different players will intersect. The return value
// will be 1 if no scaling is needed; otherwise it will be between 0 and 1.
double computeScaleForNonintersectingPlayerHands({
  required Layout layout,
  required List<DisplayedHand> playerHands,
  required HandOrdering handOrdering,
}) {

  bool hasCardIntersectionAtScaleMultiplier(double scaleMultiplier) {
    if (playerHands.length <= 1) {
      return false;
    }
    List<List<Rect>> perPlayerRects = [];
    // Slightly expand the rects when checking for intersections so that
    // the cards won't go right up to each other's edges.
    // HACK: Swap width/height for sideways cards since they'll be rotated when drawn.
    const bufferScale = 1.03;
    for (final ph in playerHands) {
      final rects = playerHandCardRects(
        layout, ph.cards, handOrdering,
        playerIndex: ph.playerIndex,
        displayStyle: ph.displayStyle,
        scaleMultiplier: scaleMultiplier,
        leaveAvatarSpace: ph.leaveAvatarSpace,
      ).values.toList(growable: false);
      if (ph.playerIndex == 1 || ph.playerIndex == 3) {
        for (int i = 0; i < rects.length; i++) {
          rects[i] = Rect.fromCenter(center: rects[i].center, width: rects[i].height * bufferScale, height: rects[i].width * bufferScale);
        }
      }
      else {
        for (int i = 0; i < rects.length; i++) {
          rects[i] = Rect.fromCenter(center: rects[i].center, width: rects[i].width * bufferScale, height: rects[i].height * bufferScale);
        }
      }
      perPlayerRects.add(rects);
    }

    // O(N**4) but hopefully ok.
    for (int i = 1; i < perPlayerRects.length; i++) {
      for (int j = 0; j < i; j++) {
        if (anyRectsIntersect(perPlayerRects[i], perPlayerRects[j])) {
          return true;
        }
      }
    }
    return false;
  }

  // Get all the card rects and see if any rect for player A intersects
  // a rect for player B. If so, adjust scaleMultiplier until there are
  // no more intersections.
  if (!hasCardIntersectionAtScaleMultiplier(1)) {
    return 1;
  }
  double min = 0;
  double max = 1;
  double current = 0.5;
  double best = 0;
  const nIters = 8;
  for (int i = 0; i < nIters; i++) {
    current = (min + max) / 2.0;
    if (hasCardIntersectionAtScaleMultiplier(current)) {
      // Too big, need to reduce scale.
      max = current;
    }
    else {
      best = current;
      min = current;
    }
  }
  return best;
}

LinkedHashMap<PlayingCard, Rect> _playerHandCardRectsForTopOrBottom(
    Layout layout,
    List<PlayingCard> cards,
    HandOrdering handOrdering,
    {required int playerIndex, double scaleMultiplier = 1, bool leaveAvatarSpace = true}
) {
  if (!(playerIndex == 0 || playerIndex == 2)) {
    throw Exception("invalid playerIndex: $playerIndex");
  }
  final rects = LinkedHashMap<PlayingCard, Rect>();
  const cardHeightFrac = 0.2;
  const cardOverlapFraction = 1.0 / 3;

  final ds = layout.displaySize;
  final cardHeight = ds.height * cardHeightFrac;
  final cardWidth = cardHeight * layout.cardAspectRatio;
  final pxBetweenCards = cardWidth * (1 - cardOverlapFraction);
  final maxAllowedTotalWidth = 0.95 * ds.width;

  final distanceToEdge = (leaveAvatarSpace && playerIndex == 2)
      ? layout.playerHeight
      : max(10.0, 0.02 * ds.height);

  double widthOfNCards(int n) => cardWidth + (n - 1) * pxBetweenCards;

  List<PlayingCard> sortedCards = sortedCardsWithOrdering(cards, handOrdering);
  final oneRowWidth = widthOfNCards(sortedCards.length);
  if (oneRowWidth < maxAllowedTotalWidth) {
    final scaledRowWidth = oneRowWidth * scaleMultiplier;
    final scaledCardWidth = cardWidth * scaleMultiplier;
    final scaledCardHeight = cardHeight * scaleMultiplier;
    // Show all cards in a single row.
    var startX = (ds.width - scaledRowWidth) / 2;
    var startY = playerIndex == 2
        ? distanceToEdge
        : ds.height - distanceToEdge - scaledCardHeight;
    for (int i = 0; i < sortedCards.length; i++) {
      final x = startX + i * pxBetweenCards * scaleMultiplier;
      final r = Rect.fromLTWH(x, startY, scaledCardWidth, scaledCardHeight);
      rects[sortedCards[i]] = r;
    }
    return rects;
  }
  final numUpperCards = sortedCards.length ~/ 2;
  final numLowerCards = sortedCards.length - numUpperCards;
  double twoRowWidth = widthOfNCards(numLowerCards);
  // Lower row is offset by half of cardOverlapFraction, so if it has the same
  // number of cards as the top row it extends the total width.
  if (numUpperCards == numLowerCards) {
    twoRowWidth += pxBetweenCards / 2;
  }
  final upperStartX = (ds.width - twoRowWidth) / 2;
  final lowerStartX = upperStartX + pxBetweenCards / 2;
  final scale = min(1.0, maxAllowedTotalWidth / twoRowWidth) * scaleMultiplier;
  final scaledCardWidth = scale * cardWidth;
  final scaledCardHeight = scale * cardHeight;

  final upperStartY = playerIndex == 2
      ? distanceToEdge
      : ds.height - distanceToEdge - scaledCardHeight * 1.5;
  final lowerStartY = upperStartY + scaledCardHeight / 2;

  final midX = ds.width / 2;
  for (int i = 0; i < numLowerCards; i++) {
    double baseLeft = upperStartX + i * pxBetweenCards;
    double scaledLeft = midX + (baseLeft - midX) * scale;
    // adjust Y for scale?
    final r = Rect.fromLTWH(scaledLeft, upperStartY, scaledCardWidth, scaledCardHeight);
    rects[sortedCards[i]] = r;
  }
  for (int i = 0; i < numUpperCards; i++) {
    double baseLeft = lowerStartX + i * pxBetweenCards;
    double scaledLeft = midX + (baseLeft - midX) * scale;
    // adjust Y for scale?
    final r = Rect.fromLTWH(scaledLeft, lowerStartY, scaledCardWidth, scaledCardHeight);
    rects[sortedCards[numLowerCards + i]] = r;
  }
  return rects;
}

LinkedHashMap<PlayingCard, Rect> _playerHandCardRectsForLeftOrRight(
    Layout layout,
    List<PlayingCard> cards,
    HandOrdering handOrdering,
    {required int playerIndex, double scaleMultiplier = 1.0, bool leaveAvatarSpace = true}
    ) {
  if (!(playerIndex == 1 || playerIndex == 3)) {
    throw Exception("invalid playerIndex: $playerIndex");
  }
  List<PlayingCard> sortedCards = sortedCardsWithOrdering(cards, handOrdering);

  final rects = LinkedHashMap<PlayingCard, Rect>();
  final ds = layout.displaySize;

  final preferredCardWidth = 0.2 * ds.height;
  final preferredCardHeight = preferredCardWidth * layout.cardAspectRatio;

  final availableHeight = 0.6 * ds.height;
  final availableWidth = 0.4 * ds.width;

  const cardOverlapFraction = 0.4;
  final preferredTotalHeight = (1 + (cards.length - 1) * cardOverlapFraction) * preferredCardHeight;

  double scale = 1.0;
  scale = min(scale, availableWidth / preferredCardWidth);
  scale = min(scale, availableHeight / preferredTotalHeight);
  scale *= scaleMultiplier;

  final actualCardWidth = scale * preferredCardWidth;
  final actualCardHeight = scale * preferredCardHeight;

  // final xCenter = 0.05 * ds.width + actualCardWidth / 2;
  final edgeInset =
      leaveAvatarSpace ? layout.playerHeight : 0.2 * layout.playerHeight;
  final xCenter = edgeInset + actualCardWidth / 2;
  final yDistanceBetweenCenters = cardOverlapFraction * actualCardHeight;

  if (playerIndex == 1) {
    // Left side, start at bottom and go up.
    final yCenterStart = ds.height / 2 + (sortedCards.length - 1) * yDistanceBetweenCenters / 2;
    for (int i = 0; i < sortedCards.length; i++) {
      final yCenter = yCenterStart - i * yDistanceBetweenCenters;
      // Because the card images get rotated 90 degrees, we need to swap width and height.
      Rect r = Rect.fromCenter(center: Offset(xCenter, yCenter), width: actualCardHeight, height: actualCardWidth);
      rects[sortedCards[i]] = r;
    }
  }
  else {
    // Right side, start at top and go down.
    final yCenterStart = ds.height / 2 - (sortedCards.length - 1) * yDistanceBetweenCenters / 2;
    for (int i = 0; i < sortedCards.length; i++) {
      final yCenter = yCenterStart + i * yDistanceBetweenCenters;
      Rect r = Rect.fromCenter(center: Offset(ds.width - xCenter, yCenter), width: actualCardHeight, height: actualCardWidth);
      rects[sortedCards[i]] = r;
    }
  }

  return rects;
}

LinkedHashMap<PlayingCard, Rect> _dummyCardRects({
  required Layout layout,
  required List<PlayingCard> cards,
  required HandOrdering handOrdering,
  required int playerIndex,
  double scaleMultiplier = 1,
}) {
  final rects = LinkedHashMap<PlayingCard, Rect>();
  if (cards.isEmpty) {
    return rects;
  }

  const preferredCardHeightFraction = 0.2;
  const cardOverlapFraction = 0.25;
  const cardColumnGapFraction = 0.1;

  final ds = layout.displaySize;
  final preferredCardHeight = ds.height * preferredCardHeightFraction;
  final preferredCardWidth = preferredCardHeight * layout.cardAspectRatio;

  List<List<PlayingCard>> cardsBySuit = [];
  int numCardsInLongestSuit = 0;
  for (final suit in handOrdering.suitOrder!) {
    cardsBySuit.add(sortedCardsInSuit(cards.cast<SuitedCard>(), suit));
    if (cardsBySuit.last.length > numCardsInLongestSuit) {
      numCardsInLongestSuit = cardsBySuit.last.length;
    }
  }

  if (playerIndex == 0 || playerIndex == 2) {
    // 4 columns, 3 gaps.
    final requiredWidth = (4 + 3 * cardColumnGapFraction) * preferredCardWidth;
    final requiredHeight = (1 + ((numCardsInLongestSuit - 1) * cardOverlapFraction)) * preferredCardHeight;
    final availableWidth = ds.width * 0.95;
    final availableHeight = ds.height * 0.6;

    double scale = 1.0;
    scale = min(scale, availableWidth / requiredWidth);
    scale = min(scale, availableHeight / requiredHeight);
    scale *= scaleMultiplier;
    final actualCardWidth = preferredCardWidth * scale;
    final actualCardHeight = preferredCardHeight * scale;
    final actualOverlap = cardOverlapFraction * actualCardHeight;
    final actualGap = cardColumnGapFraction * actualCardWidth;

    final cx = ds.width / 2;
    final xCenters = [
      cx - 1.5 * actualCardWidth - 1.5 * actualGap,
      cx - 0.5 * actualCardWidth - 0.5 * actualGap,
      cx + 0.5 * actualCardWidth + 0.5 * actualGap,
      cx + 1.5 * actualCardWidth + 1.5 * actualGap,
    ];

    final firstYCenter = (playerIndex == 0)
        ? 0.975 * ds.height - actualCardHeight / 2
        : 0.025 * ds.height + actualCardHeight / 2;
    final centerYDelta = (playerIndex == 0) ? -actualOverlap : actualOverlap;

    for (int i = 0; i < 4; i++) {
      final cardsInColumn = cardsBySuit[i];
      for (int j = 0; j < cardsInColumn.length; j++) {
        final center = Offset(xCenters[i], firstYCenter + j * centerYDelta);
        Rect rect = Rect.fromCenter(center: center, width: actualCardWidth, height: actualCardHeight);
        rects[cardsInColumn[j]] = rect;
      }
    }
  }
  else {
    assert(playerIndex == 1 || playerIndex == 3);
    final availableHeight = ds.height * 0.5;
    final availableWidth = ds.width * 0.5;
    // Rotated, so card "width" and column gap are the height.
    final requiredHeight = (4 + 3 * cardColumnGapFraction) * preferredCardWidth;
    final requiredWidth = (1 + ((numCardsInLongestSuit - 1) * cardOverlapFraction)) * preferredCardHeight;

    double scale = 1.0;
    scale = min(scale, availableWidth / requiredWidth);
    scale = min(scale, availableHeight / requiredHeight);
    scale *= scaleMultiplier;
    final actualCardWidth = preferredCardWidth * scale;
    final actualCardHeight = preferredCardHeight * scale;
    final actualOverlap = cardOverlapFraction * actualCardHeight;
    final actualGap = cardColumnGapFraction * actualCardWidth;

    final firstXCenter = (playerIndex == 1)
        ? 0.025 * ds.width + actualCardHeight / 2
        : 0.975 * ds.width - actualCardHeight / 2;
    final cy = ds.height * 0.4;
    final yDir = (playerIndex == 1) ? -1 : 1;
    final yCenters = [
      cy - yDir * (1.5 * actualCardWidth + 1.5 * actualGap),
      cy - yDir * (0.5 * actualCardWidth + 0.5 * actualGap),
      cy + yDir * (0.5 * actualCardWidth + 0.5 * actualGap),
      cy + yDir * (1.5 * actualCardWidth + 1.5 * actualGap),
    ];
    final centerXDelta = (playerIndex == 1) ? actualOverlap : -actualOverlap;

    for (int i = 0; i < 4; i++) {
      final cardsInColumn = cardsBySuit[i];
      for (int j = 0; j < cardsInColumn.length; j++) {
        final center = Offset(firstXCenter + j * centerXDelta, yCenters[i]);
        Rect rect = Rect.fromCenter(center: center, width: actualCardWidth, height: actualCardHeight);
        rects[cardsInColumn[j]] = rect;
      }
    }
  }

  return rects;
}

LinkedHashMap<PlayingCard, Rect> _normalCardRects(
    Layout layout,
    List<PlayingCard> cards,
    HandOrdering handOrdering,
    {int playerIndex = 0, double scaleMultiplier = 1, bool leaveAvatarSpace = true}
) {
  if (playerIndex == 0 || playerIndex == 2) {
    return _playerHandCardRectsForTopOrBottom(layout, cards, handOrdering, playerIndex: playerIndex, scaleMultiplier: scaleMultiplier, leaveAvatarSpace: leaveAvatarSpace);
  }
  else {
    return _playerHandCardRectsForLeftOrRight(layout, cards, handOrdering, playerIndex: playerIndex, scaleMultiplier: scaleMultiplier, leaveAvatarSpace: leaveAvatarSpace);
  }
}

LinkedHashMap<PlayingCard, Rect> playerHandCardRects(
    Layout layout,
    List<PlayingCard> cards,
    HandOrdering handOrdering,
    {int playerIndex = 0, HandDisplayStyle displayStyle = HandDisplayStyle.normal, scaleMultiplier = 1.0, bool leaveAvatarSpace = true}) {
  return switch (displayStyle) {
    HandDisplayStyle.dummy => _dummyCardRects(layout: layout, cards: cards, handOrdering: handOrdering, playerIndex: playerIndex, scaleMultiplier: scaleMultiplier),
    HandDisplayStyle.normal => _normalCardRects(layout, cards, handOrdering, playerIndex: playerIndex, scaleMultiplier: scaleMultiplier, leaveAvatarSpace: leaveAvatarSpace),
  };
}

enum IconButtonLocation {topLeft, bottomRight}

Widget menuIconButton({
  void Function()? onPressed,
  required Layout layout,
  IconButtonLocation location = .topLeft,
}) {
  final padding = switch (location) {
    .topLeft => const EdgeInsets.only(top: 10, left: 10),
    .bottomRight => EdgeInsets.only(
      top: layout.displaySize.height - 80,
      left: layout.displaySize.width - 80,
    )
  };
  return Padding(
    padding: padding,
    child: FloatingActionButton(
      onPressed: onPressed,
      child: const Icon(Icons.menu),
    )
  );
}

Widget scoreToggleIconButton({
  void Function()? onPressed,
  required Layout layout,
  required bool showingScore,
  IconButtonLocation location = .topLeft,
}) {
  final padding = switch (location) {
      .topLeft => const EdgeInsets.only(top: 80, left: 10),
      .bottomRight => EdgeInsets.only(
        top: layout.displaySize.height - 150,
        left: layout.displaySize.width - 80,
      ),
  };
  return Padding(
    padding: padding,
    child: FloatingActionButton(
      onPressed: onPressed,
      child: Icon(showingScore ? Icons.search_off : Icons.search),
    ),
  );
}

Layout computeLayout(BuildContext context, {CardImageSet cardImageSet = defaultCardImageSet}) {
  final baseSize = MediaQuery.sizeOf(context);
  // paddingOf returns the padding needed to avoid display cutouts.
  final padding = MediaQuery.paddingOf(context);
  final adjustedSize = Size(
      baseSize.width - padding.left - padding.right,
      baseSize.height - padding.top - padding.bottom);

  return Layout()
    ..displaySize = adjustedSize
    ..playerHeight = adjustedSize.shortestSide * 0.125
    ..padding = padding
    ..cardImageSet = cardImageSet
    ;
}
