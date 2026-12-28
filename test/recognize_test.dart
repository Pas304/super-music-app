import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:super_music_app/providers/music_info.dart';
import 'package:super_music_app/providers/music_provider.dart';
import 'package:super_music_app/providers/recognizer.dart';
import 'package:super_music_app/ui/now_playing.dart';

const nothing = (song: null, silent: false, tried: ['Shazam: no match']);
const song = (title: 'A', artist: 'B', duration: null, art: null);

void main() {
  /// Runs [identify] with [answers], one for each time it asks. Returns when it
  /// asked, in seconds, when it ended, and how.
  Future<List<Object?>> listen(
    WidgetTester tester,
    List<Future<Answer> Function()> answers, {
    int cancelAt = 99,
  }) async {
    var stopped = false;
    final microphone = Microphone(
      48000,
      words: () => '',
      stop: () => stopped = true,
    );
    final asked = <double>[];
    var second = 0.0;
    (double, Object?)? end;
    identify(
      microphone,
      onLookUp: (_) {},
      onAnswer: (_) {},
      cancelled: () => second >= cancelAt,
      ask: (_, {required last}) {
        if (last != (asked.length == 4)) throw StateError('last');
        asked.add(second);
        return answers[asked.length - 1]();
      },
    ).then<Object?>((answer) => answer.song, onError: (Object e) => e).then((
      result,
    ) {
      end = (second, result);
    });
    while (end == null && second < 60) {
      expect(stopped, second >= 12);
      second += 0.5;
      await tester.pump(const Duration(milliseconds: 500));
    }
    expect(stopped, isTrue);
    await tester.pump(const Duration(seconds: 20));
    return [asked, end!.$1, end!.$2];
  }

  testWidgets('looks up a song from 1.5 seconds on, for 12 at most', (
    tester,
  ) async {
    Future<Answer> none() async => nothing;
    Future<Answer> silence() async =>
        (song: null, silent: true, tried: const <String>[]);
    Future<Answer> found() async =>
        (song: song, silent: false, tried: const <String>[]);
    Future<Answer> fails() async => throw const ProviderException('down');
    Future<Answer> slow() =>
        Future.delayed(const Duration(seconds: 9), () => found());

    expect(await listen(tester, [found]), [
      [1.5],
      1.5,
      song,
    ]);
    const all = [1.5, 3, 5.5, 8, 12];
    // Neither no match nor a failure ends it early.
    expect(await listen(tester, [none, fails, none, none, none]), [
      all,
      12,
      null,
    ]);
    expect(await listen(tester, [none, fails, found]), [
      [1.5, 3, 5.5],
      5.5,
      song,
    ]);
    // An answer on its way is waited for, and one from before still counts.
    expect(await listen(tester, [none, none, none, none, slow]), [
      all,
      21,
      song,
    ]);
    expect(await listen(tester, [slow, none, none, none, none]), [
      [1.5, 3, 5.5, 8],
      10.5,
      song,
    ]);

    Matcher says(String text) => isA<ProviderException>().having(
      (e) => e.message,
      'message',
      contains(text),
    );
    expect(await listen(tester, List.filled(5, fails)), [
      all,
      12,
      says('down'),
    ]);
    expect(await listen(tester, List.filled(5, silence)), [
      all,
      12,
      says('heard nothing'),
    ]);
    expect(await listen(tester, [none], cancelAt: 2), [
      [1.5],
      3,
      null,
    ]);
  });

  test('sound becomes a small WAV file of 16000 Hz', () {
    for (final rate in [16000, 44100, 48000]) {
      final microphone = Microphone(rate, words: () => '', stop: () {});
      // 1.5 seconds of a 440 Hz tone, in the parts that browsers give.
      final tone = Float32List.fromList([
        for (var i = 0; i < rate * 1.5; i++) 0.5 * sin(2 * pi * 440 * i / rate),
      ]);
      for (var i = 0; i < tone.length; i += 1024) {
        microphone.add(
          Float32List.sublistView(tone, i, min(i + 1024, tone.length)),
        );
      }
      final wav = microphone.soFar();
      final data = ByteData.sublistView(wav);
      expect(wav.length, closeTo(44 + 48000, 2));
      expect(String.fromCharCodes(wav.take(4)), 'RIFF');
      expect(data.getUint32(4, Endian.little), wav.length - 8);
      expect(data.getUint32(24, Endian.little), 16000);
      expect(data.getUint32(40, Endian.little), wav.length - 44);
      var rises = 0;
      for (var i = 46; i < wav.length; i += 2) {
        if (data.getInt16(i - 2, Endian.little) < 0 &&
            data.getInt16(i, Endian.little) >= 0) {
          rises++;
        }
      }
      expect(rises, closeTo(660, 2));
      expect(microphone.loudest, closeTo(-9, 0.5));
    }
    final low = Float32List.fromList([
      for (var i = 0; i < 1024; i++) sin(2 * pi * 100 * i / 48000),
    ]);
    final bars = loudness(low, 48000, 24);
    expect(bars.first, 1);
    expect(bars.last, lessThan(0.5));
    expect(loudness(Float32List(1024), 48000, 24), everyElement(0));
  });

  test('the loudest and the middle part of a video are looked up', () async {
    expect(excerpts(Float32List(16000)).single, hasLength(44 + 32000));
    // 60 seconds, loud from 40 to 46.
    final parts = excerpts(
      Float32List.fromList([
        for (var i = 0; i < 960000; i++)
          i >= 640000 && i < 736000
              ? 0.5
              : i >= 432000 && i < 528000
              ? 0.25
              : 0,
      ]),
    );
    int sample(Uint8List wav, int at) =>
        ByteData.sublistView(wav).getInt16(at, Endian.little);
    expect(parts.map((p) => p.length), [44 + 192000, 44 + 192000]);
    for (final (part, level) in [(parts[0], 16384), (parts[1], 8192)]) {
      expect(sample(part, 44), level);
      expect(sample(part, part.length - 2), level);
    }

    final asked = <bool>[];
    Future<Answer> ask(Uint8List part, {required bool last}) async {
      asked.add(last);
      return last ? (song: song, silent: false, tried: <String>[]) : nothing;
    }

    expect((await identifyParts(parts, ask: ask)).song, song);
    expect(asked, [false, true]);
  });

  test('answers of the recognition service', () async {
    final asked = <Uri>[];
    Future<Answer> ask(Object? answer, {bool last = false}) => recognize(
      Uint8List(4),
      last: last,
      client: MockClient((request) async {
        asked.add(request.url);
        expect(request.bodyBytes, hasLength(4));
        return http.Response(
          answer is String ? answer : jsonEncode(answer),
          200,
        );
      }),
    );
    final row = {'title': 'A', 'artist': 'B', 'duration_ms': 1500, 'art': null};
    expect((await ask({'song': row, 'silent': false})).song, (
      title: 'A',
      artist: 'B',
      duration: const Duration(milliseconds: 1500),
      art: null,
    ));
    final none = await ask({
      'song': null,
      'silent': false,
      'tried': ['Shazam: no match'],
    }, last: true);
    expect((none.song, none.silent), (null, false));
    expect(none.tried, ['Shazam: no match']);
    expect(asked.map((uri) => '${uri.path}?${uri.query}'), [
      '/api/recognize?',
      '/api/recognize?last=1',
    ]);
    for (final bad in [
      {'error': 'why'},
      '<html>',
    ]) {
      expect(() => ask(bad), throwsA(isA<ProviderException>()));
    }
  });

  test('artists and credits of YouTube Music', () {
    Map<String, Object?> runs(List<String> texts) => {
      'runs': [
        for (final text in texts) {'text': text},
      ],
    };
    Map<String, Object?> row(String name, List<String> about, String id) => {
      'musicResponsiveListItemRenderer': {
        'flexColumns': [
          for (final text in [
            [name],
            about,
          ])
            {
              'musicResponsiveListItemFlexColumnRenderer': {'text': runs(text)},
            },
        ],
        'navigationEndpoint': {
          'browseEndpoint': {'browseId': id},
        },
      },
    };
    final search = [
      row('Tribute to X', ['Artist', ' • ', '1K subscribers'], 'UC1'),
      row('X', ['Artist', ' • ', '2M monthly audience'], 'UC2'),
      row('Y', ['Artist'], 'UC3'),
    ];
    expect(parseArtist(search, 'x'), (
      id: 'UC2',
      audience: '2M monthly audience',
    ));
    expect(parseArtist(search, 'Y')?.audience, isNull);
    expect(parseArtist(search, 'Z'), isNull);

    expect(
      parseCredits({
        'dismissableDialogContentSectionRenderer': {
          'title': runs(['Written by']),
          'subtitle': runs(['A', '\n', 'B']),
        },
      }),
      {
        'Written by': ['A', 'B'],
      },
    );
    expect(featured('Song (feat. A & B) [Live]'), ['A', 'B']);
    expect(featured('Left behind'), isEmpty);
  });
}
