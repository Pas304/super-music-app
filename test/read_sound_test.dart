import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:super_music_app/providers/music_provider.dart';
import 'package:super_music_app/ui/microphone_native.dart';

void main() {
  final mpv = File('build/windows/x64/runner/Release/libmpv-2.dll');

  test('the sound of a video is read', () async {
    MediaKit.ensureInitialized(libmpv: mpv.absolute.path);
    final folder = await Directory.systemTemp.createTemp();
    addTearDown(() => folder.delete(recursive: true));
    // Tones of about 3.5 seconds, with names as saved videos have them.
    for (final name in ['tone.mp4', 'tone.webm']) {
      final video = await File('test/fixtures/$name')
          .copy('${folder.path}/été 100% #fyp 🎵 $name');
      final samples = await readSound(video.path);
      expect(samples.length / 16000, inInclusiveRange(2.5, 4), reason: name);
      expect(samples.any((s) => s.abs() > 0.05), isTrue, reason: name);
    }
    for (final name in ['test/fixtures/no_sound.mp4', 'README.md']) {
      await expectLater(
        readSound(File(name).absolute.path),
        throwsA(isA<ProviderException>()),
      );
    }
  }, skip: mpv.existsSync() ? false : 'needs a Windows release build');
}
