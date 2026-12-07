import 'package:cards_with_cats/soundeffects.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test("Each effect sound has files in the app's assets", () async {
    final assets = (await AssetManifest.loadFromAssetBundle(rootBundle)).listAssets();
    for (final sound in EffectSound.values) {
      final files = assets.where((a) => a.startsWith("assets/audio/${sound.directory}/") && a.endsWith(".mp3"));
      expect(files, isNotEmpty, reason: sound.directory);
    }
    // The original files aren't included.
    expect(assets.where((a) => a.startsWith("assets/audio/original/")), isEmpty);
  });

  test("The cat sounds are in the app's assets", () async {
    final assets = (await AssetManifest.loadFromAssetBundle(rootBundle)).listAssets();
    for (final directory in [catHappyDirectory, catMadDirectory]) {
      final files = assets.where((a) => a.startsWith("$audioAssetsPath/$directory/") && a.endsWith(".mp3"));
      expect(files, isNotEmpty, reason: directory);
    }
  });
}
