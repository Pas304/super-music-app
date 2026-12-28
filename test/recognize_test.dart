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

class FakeMicrophone implements Microphone {
  bool stopped = false;

  @override
  Future<Uint8List> soFar() async => Uint8List(0);
  @override
  Float32List latest = Float32List(0);
  @override
  String words = '';
  @override
  void stop() => stopped = true;
}

const nothing = (song: null, silent: false);
const song = (title: 'A', artist: 'B', duration: null, art: null);

void main() {
  /// Runs [identify] with [answers], one for each time it asks. Returns when it
  /// asked, in seconds, when it ended, and how.
  Future<List<Object?>> listen(
    WidgetTester tester,
    List<Future<Answer> Function()> answers, {
    int cancelAt = 99,
  }) async {
    final microphone = FakeMicrophone();
    final asked = <int>[];
    var second = 0;
    (int, Object?)? end;
    identify(
      microphone,
      onLookUp: (_) {},
      cancelled: () => second >= cancelAt,
      ask: (_, {required last}) {
        if (last != (asked.length == 2)) throw StateError('last');
        asked.add(second);
        return answers[asked.length - 1]();
      },
    ).then<Object?>((s) => s, onError: (Object e) => e).then((result) {
      end = (second, result);
    });
    while (end == null && second < 60) {
      expect(microphone.stopped, second >= 14);
      second++;
      await tester.pump(const Duration(seconds: 1));
    }
    expect(microphone.stopped, isTrue);
    await tester.pump(const Duration(seconds: 20));
    return [asked, end!.$1, end!.$2];
  }

  testWidgets('listens on until a song is found, 14 seconds at most', (
    tester,
  ) async {
    Future<Answer> none() async => nothing;
    Future<Answer> silence() async => (song: null, silent: true);
    Future<Answer> found() async => (song: song, silent: false);
    Future<Answer> fails() async => throw const ProviderException('down');
    Future<Answer> slow() =>
        Future.delayed(const Duration(seconds: 9), () => found());

    expect(await listen(tester, [found]), [
      [4],
      4,
      song,
    ]);
    const all = [4, 8, 12];
    // Neither no match nor a failure ends it early.
    expect(await listen(tester, [none, none, none]), [all, 14, null]);
    expect(await listen(tester, [fails, none, found]), [all, 12, song]);
    // An answer on its way is waited for, and one from before still counts.
    expect(await listen(tester, [none, none, slow]), [all, 21, song]);
    expect(await listen(tester, [slow, none, none]), [all, 13, song]);

    Matcher says(String text) => isA<ProviderException>().having(
      (e) => e.message,
      'message',
      contains(text),
    );
    expect(await listen(tester, [fails, fails, fails]), [
      all,
      14,
      says('down'),
    ]);
    expect(await listen(tester, [silence, silence, silence]), [
      all,
      14,
      says('heard nothing'),
    ]);
    expect(await listen(tester, [none], cancelAt: 6), [
      [4],
      8,
      null,
    ]);
  });

  test('a recording becomes a WAV file, and pitches bars', () {
    final wav = wavFile(Uint8List(8));
    final header = ByteData.sublistView(wav);
    expect(wav.length, 52);
    expect(String.fromCharCodes(wav.take(4)), 'RIFF');
    expect(String.fromCharCodes(wav.skip(8).take(8)), 'WAVEfmt ');
    expect(header.getUint32(4, Endian.little), 44);
    expect(header.getUint32(28, Endian.little), 88200);
    expect(header.getUint32(40, Endian.little), 8);
    final low = Float32List.fromList([
      for (var i = 0; i < 1024; i++) sin(2 * pi * 100 * i / recordingRate),
    ]);
    final bars = loudness(low, 24);
    expect(bars.first, 1);
    expect(bars.last, lessThan(0.5));
    expect(loudness(Float32List(1024), 24), everyElement(0));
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
    expect(await ask({'song': null, 'silent': true}, last: true), (
      song: null,
      silent: true,
    ));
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
