import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'music_provider.dart';

typedef FoundSong = ({
  String title,
  String artist,
  Duration? duration,
  String? art,
});

/// Samples per second of what [recognize] takes: one channel, 16 bits each.
const recordingRate = 44100;

/// Whether [pcm] is too quiet to hold a song. Asking about it would use up one of
/// the day's few recognitions.
bool isSilent(Uint8List pcm) {
  final samples = ByteData.sublistView(pcm);
  for (var i = 0; i + 1 < pcm.length; i += 2) {
    if (samples.getInt16(i, Endian.little).abs() > 150) return false;
  }
  return true;
}

/// [pcm] as a WAV file.
Uint8List wavFile(Uint8List pcm) {
  final header = ByteData(44);
  void text(int at, String text) {
    for (final (i, unit) in text.codeUnits.indexed) {
      header.setUint8(at + i, unit);
    }
  }

  void number(int at, int value) => header.setUint32(at, value, Endian.little);
  text(0, 'RIFF');
  number(4, 36 + pcm.length);
  text(8, 'WAVEfmt ');
  number(16, 16);
  header
    ..setUint16(20, 1, Endian.little) // Uncompressed.
    ..setUint16(22, 1, Endian.little); // One channel.
  number(24, recordingRate);
  number(28, recordingRate * 2);
  header
    ..setUint16(32, 2, Endian.little)
    ..setUint16(34, 16, Endian.little);
  text(36, 'data');
  number(40, pcm.length);
  return (BytesBuilder()
        ..add(header.buffer.asUint8List())
        ..add(pcm))
      .takeBytes();
}

/// Names the song in [pcm], or null if AudD does not know it.
/// shortcut: AudD's public test token allows about 10 songs a day, put a token
/// from its dashboard here if that is too few.
Future<FoundSong?> recognize(Uint8List pcm, {http.Client? client}) async {
  final own = client ?? http.Client();
  try {
    final request = http.MultipartRequest('POST', Uri.https('api.audd.io', '/'))
      ..headers.addAll(agentHeader)
      ..fields.addAll({'api_token': 'test', 'return': 'apple_music'})
      ..files.add(
        http.MultipartFile.fromBytes('file', wavFile(pcm), filename: 'a.wav'),
      );
    final response = await http.Response.fromStream(await own.send(request))
        .timeout(const Duration(seconds: 25));
    if (response.statusCode != 200) {
      throw ProviderException(
        'the recognition service answered ${response.statusCode}',
        statusCode: response.statusCode,
      );
    }
    return parseRecognized(jsonDecode(utf8.decode(response.bodyBytes)));
  } finally {
    if (client == null) own.close();
  }
}

FoundSong? parseRecognized(Object? json) {
  switch (json) {
    case {'status': 'success', 'result': null}:
      return null;
    case {
      'status': 'success',
      'result':
          {'title': final String title, 'artist': final String artist} &&
          final Map<String, dynamic> song,
    }:
      final apple = song['apple_music'];
      return (
        title: title,
        artist: artist,
        duration: switch (apple) {
          {'durationInMillis': final int ms} => Duration(milliseconds: ms),
          _ => null,
        },
        art: switch (apple) {
          {'artwork': {'url': final String url}} => url.replaceFirst(
            '{w}x{h}',
            '600x600',
          ),
          _ => null,
        },
      );
    case {'error': {'error_code': 901 || 902}}:
      throw const ProviderException(
        "today's free recognitions are used up, try again tomorrow",
      );
    case {'error': {'error_message': final String message}}:
      throw ProviderException(message);
    default:
      throw const ProviderException('the recognition service changed');
  }
}
