import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:super_music_app/audio/equalizer.dart';
import 'package:super_music_app/lyrics/lyrics.dart';
import 'package:super_music_app/theme/app_theme.dart';

void main() {
  test('LRC: repeated stamps, sorting, tags ignored', () {
    final lyrics = Lyrics(
      lines: parseLrc(
        '[ar:Someone]\n[00:20.50][00:05.00]Chorus\n[01:02.345]End',
      ),
    );
    expect(lyrics.lines.map((l) => (l.start.inMilliseconds, l.text)), [
      (5000, 'Chorus'),
      (20500, 'Chorus'),
      (62345, 'End'),
    ]);
    expect(lyrics.lineAt(Duration.zero), -1);
    expect(lyrics.lineAt(const Duration(seconds: 21)), 1);
  });

  test('lyricsfile: word timing', () {
    final line = parseLyricsFile('''
version: "1.0"
lines:
- text: "Hi you "
  start_ms: 100
  end_ms: 300
  words:
  - {text: "Hi ", start_ms: 100, end_ms: 200}
  - {text: "you ", start_ms: 200, end_ms: 300}
''').single;
    expect(line.text, 'Hi you');
    expect(line.words.map((w) => w.end.inMilliseconds), [200, 300]);
  });

  test('equalizer filter', () {
    expect(eqFilter(eqPresets['Flat']!), '');
    expect(
      eqFilter([6, 0, 0, 0, 0, 0, 0, 0, 0, -2]),
      'format=format=floatp,lavfi=[equalizer=f=31:t=o:w=1:g=6.0,equalizer=f=16000:t=o:w=1:g=-2.0]',
    );
    expect(eqPreamp([6, 0, -9]), -6);
    expect(eqPreamp([-3, -1]), 0);
    expect(eqPresets.values.every((p) => p.length == eqBands.length), isTrue);
  });

  test('themes: built-ins parse, var() resolves, bad input is refused', () {
    for (final file in Directory('themes').listSync().whereType<File>()) {
      AppTheme.parse(file.readAsStringSync());
    }
    AppTheme theme(String vars) =>
        AppTheme.parse('{"name":"T","vars":{$vars}}');
    expect(theme('"--sidebar":"var(--primary)"').sidebar, theme('').primary);
    for (final bad in [
      '"--primary":"red"',
      '"--nope":"1"',
      '"--radius":"-4px"',
      '"--radius":"NaN"',
      '"--sidebar-position":"top"',
      '"--sidebar":"var(--missing)"',
      '"--text":"var(--surface)","--surface":"var(--text)"',
    ]) {
      expect(() => theme(bad), throwsFormatException, reason: bad);
    }
  });
}
