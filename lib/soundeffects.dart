import 'dart:math';

import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';

// Sounds for visual effects. Each one plays a random file from its directory
// under assets/audio, so sounds can be added or removed without code changes
// (the directory also needs to be listed in pubspec.yaml).
enum EffectSound {
  heartsBroken("break"),
  queenOfSpades("scary"),
  celebration("shiny"),
  trump("trump"),
  victory("victory");

  final String directory;
  const EffectSound(this.directory);
}

const audioAssetsPath = 'assets/audio';
const catHappyDirectory = 'cat_happy';
const catMadDirectory = 'cat_mad';

// Plays the cats' happy and mad sounds, and the sounds for visual effects.
// Each kind of sound plays a random file from its directory under
// assets/audio.
class SoundEffectPlayer {
  final rng = Random();
  final madSoundPlayers = <AudioPlayer>[];
  final happySoundPlayers = <AudioPlayer>[];
  final effectSoundPlayers = <EffectSound, List<AudioPlayer>>{};
  final effectSoundFiles = <EffectSound, List<String>>{};
  bool enabled = false;
  bool soundsLoaded = false;

  void init() async {
    soundsLoaded = false;
    madSoundPlayers.clear();
    happySoundPlayers.clear();
    effectSoundPlayers.clear();
    effectSoundFiles.clear();
    try {
      final assets = (await AssetManifest.loadFromAssetBundle(rootBundle)).listAssets();
      madSoundPlayers.addAll((await _loadDirectory(assets, catMadDirectory)).players);
      happySoundPlayers.addAll((await _loadDirectory(assets, catHappyDirectory)).players);
      for (final sound in EffectSound.values) {
        final (:players, :files) = await _loadDirectory(assets, sound.directory);
        effectSoundPlayers[sound] = players;
        effectSoundFiles[sound] = files;
      }
    } catch (e) {
      print("Error loading sounds: $e");
    }
    soundsLoaded = true;
  }

  // Makes players for the mp3 files in a directory under assets/audio, in
  // order by file name. Also returns the file names.
  Future<({List<AudioPlayer> players, List<String> files})> _loadDirectory(
    Iterable<String> assets,
    String directory,
  ) async {
    final prefix = '$audioAssetsPath/$directory/';
    final paths = assets.where((a) => a.startsWith(prefix) && a.endsWith('.mp3')).toList()..sort();
    return (
      players: [for (final path in paths) await _makePlayer(path)],
      files: [for (final path in paths) path.substring(prefix.length)],
    );
  }

  int loopIndex = 0;

  void _playRandomSoundFrom(final List<AudioPlayer> players) async {
    if (players.isNotEmpty) {
      _playSound(players[rng.nextInt(players.length)]);
    }
  }

  void _playSound(AudioPlayer player) async {
    if (!enabled || !soundsLoaded) {
      return;
    }
    await player.seek(Duration.zero);
    await player.play();
  }

  void playMadSound() async {
    print("SOUND: mad");
    _playRandomSoundFrom(madSoundPlayers);
  }

  void playHappySound() async {
    print("SOUND: happy");
    _playRandomSoundFrom(happySoundPlayers);
  }

  void playEffectSound(EffectSound sound) {
    print("SOUND: ${sound.name}");
    _playRandomSoundFrom(effectSoundPlayers[sound] ?? const []);
  }

  // For trying out sounds in the debug panel: plays a specific file for the
  // sound, by its index in `effectSoundFiles`.
  void playEffectSoundFile(EffectSound sound, int index) {
    final players = effectSoundPlayers[sound] ?? const [];
    if (index >= 0 && index < players.length) {
      _playSound(players[index]);
    }
  }
}

Future<AudioPlayer> _makePlayer(String assetPath) async {
  final player = AudioPlayer();
  await player.setAsset(assetPath);
  return player;
}
