import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:super_music_app/providers/music_info.dart';
import 'package:super_music_app/providers/music_provider.dart';
import 'package:super_music_app/providers/recognizer.dart';
import 'package:super_music_app/ui/now_playing.dart';

void main() {
  test('a recording becomes a WAV file, silence is noticed', () {
    final wav = wavFile(Uint8List(8));
    final header = ByteData.sublistView(wav);
    expect(wav.length, 52);
    expect(String.fromCharCodes(wav.take(4)), 'RIFF');
    expect(String.fromCharCodes(wav.skip(8).take(8)), 'WAVEfmt ');
    expect(header.getUint32(4, Endian.little), 44);
    expect(header.getUint32(28, Endian.little), 88200);
    expect(header.getUint32(40, Endian.little), 8);
    expect(isSilent(Uint8List(8)), isTrue);
    expect(isSilent(Uint8List.fromList([0, 0, 0, 200])), isFalse);
  });

  test("AudD's answers", () {
    final song = parseRecognized({
      'status': 'success',
      'result': {
        'title': 'A',
        'artist': 'B',
        'apple_music': {
          'durationInMillis': 1500,
          'artwork': {'url': 'https://x/{w}x{h}bb.jpg'},
        },
      },
    })!;
    expect(song.title, 'A');
    expect(song.artist, 'B');
    expect(song.duration, const Duration(milliseconds: 1500));
    expect(song.art, 'https://x/600x600bb.jpg');
    expect(parseRecognized({'status': 'success', 'result': null}), isNull);
    expect(
      parseRecognized({
        'status': 'success',
        'result': {'title': 'A', 'artist': 'B'},
      })!.art,
      isNull,
    );
    for (final code in [900, 901]) {
      expect(
        () => parseRecognized({
          'status': 'error',
          'error': {'error_code': code, 'error_message': 'why'},
        }),
        throwsA(
          isA<ProviderException>().having(
            (e) => e.message,
            'message',
            code == 901 ? contains('tomorrow') : 'why',
          ),
        ),
      );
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
