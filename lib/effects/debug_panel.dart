import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../soundeffects.dart';
import 'effects.dart';

// A panel for looking at effects in detail, shown in debug builds. It can
// force the next card played to have a specific effect, replay the last card
// effect, show end of round celebrations now or force one at the end of the
// next round, try out each sound file, and slow down all animations.
class EffectsDebugPanel extends StatefulWidget {
  final EffectsController controller;
  // The cat images for each player, for celebrations that show a cat.
  final List<int> catImageIndices;
  final SoundEffectPlayer? soundPlayer;

  const EffectsDebugPanel({super.key, required this.controller, this.catImageIndices = const [], this.soundPlayer});

  static const speeds = [1.0, 0.5, 0.25, 0.1];

  @override
  State<EffectsDebugPanel> createState() => _EffectsDebugPanelState();
}

class _EffectsDebugPanelState extends State<EffectsDebugPanel> {
  bool expanded = false;
  RoundCelebration selectedCelebration = RoundCelebration.moonShot;
  // Who the celebration is for: 0 for you, or the cat at that player index.
  int celebrationPlayer = 0;
  // Which file of each sound plays next, and the last one played.
  final nextSoundFile = <EffectSound, int>{};
  String? lastSoundPlayed;

  // Plays each file for the sound in turn, so they can be compared.
  void _playNextSoundFile(EffectSound sound) {
    final player = widget.soundPlayer;
    final files = player?.effectSoundFiles[sound] ?? const [];
    if (player == null || files.isEmpty) {
      setState(() => lastSoundPlayed = "No ${sound.directory} sounds loaded");
      return;
    }
    final index = (nextSoundFile[sound] ?? 0) % files.length;
    player.playEffectSoundFile(sound, index);
    setState(() {
      nextSoundFile[sound] = index + 1;
      lastSoundPlayed = "${sound.directory}/${files[index]} (${index + 1} of ${files.length})";
    });
  }

  void _playCelebrationNow() {
    final p = celebrationPlayer;
    widget.controller.celebrateRound(
      selectedCelebration,
      catImageIndex: (p == 0 || p >= widget.catImageIndices.length) ? null : widget.catImageIndices[p],
    );
  }

  void _setSpeed(double speed) {
    setState(() {
      timeDilation = 1 / speed;
    });
  }

  String _speedLabel(double speed) => switch (speed) {
    1.0 => "1x",
    0.5 => "½x",
    0.25 => "¼x",
    0.1 => "⅒x",
    _ => "${speed}x",
  };

  @override
  Widget build(BuildContext context) {
    final speed = 1 / timeDilation;
    if (!expanded) {
      return Material(
        color: Colors.black54,
        shape: const CircleBorder(),
        child: IconButton(
          icon: Icon(Icons.bug_report, color: speed < 1 ? Colors.amber : Colors.white),
          onPressed: () => setState(() => expanded = true),
        ),
      );
    }
    final controller = widget.controller;
    const labelStyle = TextStyle(color: Colors.white70, fontSize: 12);
    return DecoratedBox(
      decoration: BoxDecoration(color: Colors.black87, borderRadius: BorderRadius.circular(10)),
      child: Material(
        type: MaterialType.transparency,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 4, 4, 10),
          child: SizedBox(
            width: 270,
            child: ConstrainedBox(
              // Scrolls if it doesn't fit, e.g. on phones in landscape.
              constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height - 40),
              child: ListenableBuilder(
                listenable: controller,
                builder: (context, _) => SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Expanded(
                            child: Text(
                              "Effects debug",
                              style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
                            ),
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            icon: const Icon(Icons.close, color: Colors.white, size: 20),
                            onPressed: () => setState(() => expanded = false),
                          ),
                        ],
                      ),
                      if (!controller.enabled)
                        const Padding(
                          padding: EdgeInsets.only(bottom: 6),
                          child: Text(
                            "Animations and effects are off in preferences.",
                            style: TextStyle(color: Colors.orangeAccent, fontSize: 12),
                          ),
                        ),
                      const Text("Effect for next card played", style: labelStyle),
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 4,
                        runSpacing: 4,
                        children: [
                          for (final effect in CardEffect.values)
                            ChoiceChip(
                              label: Text(effect.name),
                              visualDensity: VisualDensity.compact,
                              selected: controller.forcedCardEffect == effect,
                              onSelected: (selected) => controller.forcedCardEffect = selected ? effect : null,
                            ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.white,
                          visualDensity: VisualDensity.compact,
                        ),
                        icon: const Icon(Icons.replay, size: 18),
                        label: const Text("Replay last card effect"),
                        onPressed: controller.canReplayCardBurst ? controller.replayLastCardBurst : null,
                      ),
                      const SizedBox(height: 8),
                      const Text("End of round", style: labelStyle),
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 4,
                        runSpacing: 4,
                        children: [
                          for (final c in RoundCelebration.values)
                            ChoiceChip(
                              label: Text(c.label),
                              tooltip: c.game,
                              visualDensity: VisualDensity.compact,
                              selected: selectedCelebration == c,
                              onSelected: (_) => setState(() => selectedCelebration = c),
                            ),
                        ],
                      ),
                      if (selectedCelebration.showsCat) ...[
                        const SizedBox(height: 4),
                        Wrap(
                          spacing: 4,
                          children: [
                            for (final (player, label) in const [(0, "You"), (1, "Left cat"), (2, "Top cat")])
                              ChoiceChip(
                                label: Text(label),
                                visualDensity: VisualDensity.compact,
                                selected: celebrationPlayer == player,
                                onSelected: (_) => setState(() => celebrationPlayer = player),
                              ),
                          ],
                        ),
                      ],
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.white,
                              visualDensity: VisualDensity.compact,
                            ),
                            icon: const Icon(Icons.play_arrow, size: 18),
                            label: const Text("Play now"),
                            onPressed: _playCelebrationNow,
                          ),
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: controller.forcedRoundCelebration != null ? Colors.amber : Colors.white,
                              visualDensity: VisualDensity.compact,
                            ),
                            icon: const Icon(Icons.flag, size: 18),
                            label: const Text("At round end"),
                            onPressed: () =>
                                controller.forceRoundCelebration(selectedCelebration, player: celebrationPlayer),
                          ),
                        ],
                      ),
                      if (controller.forcedRoundCelebration case final forced?)
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                "Next round end: ${forced.label}"
                                "${forced.showsCat && controller.forcedCelebrationPlayer != 0 ? " (cat)" : ""}",
                                style: const TextStyle(color: Colors.amber, fontSize: 12),
                              ),
                            ),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              icon: const Icon(Icons.close, color: Colors.amber, size: 16),
                              onPressed: () => controller.forceRoundCelebration(null),
                            ),
                          ],
                        ),
                      const SizedBox(height: 8),
                      const Text("Sounds (each tap plays the next file)", style: labelStyle),
                      if (widget.soundPlayer?.enabled == false)
                        const Text(
                          "Sound is off in preferences.",
                          style: TextStyle(color: Colors.orangeAccent, fontSize: 12),
                        ),
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 4,
                        runSpacing: 4,
                        children: [
                          for (final sound in EffectSound.values)
                            ActionChip(
                              label: Text(sound.directory),
                              visualDensity: VisualDensity.compact,
                              onPressed: () => _playNextSoundFile(sound),
                            ),
                        ],
                      ),
                      if (lastSoundPlayed case final played?)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(played, style: const TextStyle(color: Colors.white, fontSize: 12)),
                        ),
                      const SizedBox(height: 8),
                      const Text("Animation speed", style: labelStyle),
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 4,
                        children: [
                          for (final s in EffectsDebugPanel.speeds)
                            ChoiceChip(
                              label: Text(_speedLabel(s)),
                              visualDensity: VisualDensity.compact,
                              selected: (speed - s).abs() < 0.001,
                              onSelected: (_) => _setSpeed(s),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
