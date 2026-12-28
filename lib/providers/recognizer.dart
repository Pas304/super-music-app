import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:http/http.dart' as http;

import 'music_provider.dart';

typedef FoundSong = ({
  String title,
  String artist,
  Duration? duration,
  String? art,
});

/// A recording under way.
abstract interface class Microphone {
  /// All of it since the start, as a file.
  Future<Uint8List> soFar();

  /// The newest samples, from -1 to 1.
  Float32List get latest;

  /// What was sung or said, where the browser can tell.
  String get words;

  void stop();
}

/// Samples per second of what [wavFile] takes: one channel, 16 bits each.
const recordingRate = 44100;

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

/// `api/recognize.js`, which only the web version has on its own server.
final _service =
    (kIsWeb ? Uri.base : Uri.https('super-music-app-eosin.vercel.app')).resolve(
      '/api/recognize',
    );

typedef Answer = ({FoundSong? song, bool silent});

/// Looks up the song in [recording]. The [last] time, it asks AudD too.
Future<Answer> recognize(
  Uint8List recording, {
  required bool last,
  http.Client? client,
}) async {
  final own = client ?? http.Client();
  try {
    final response = await own
        .post(
          last ? _service.replace(query: 'last=1') : _service,
          headers: {...agentHeader, 'Content-Type': 'application/octet-stream'},
          body: recording,
        )
        .timeout(const Duration(seconds: 20));
    return switch (jsonDecode(utf8.decode(response.bodyBytes))) {
      {'song': null, 'silent': final bool silent} => (
        song: null,
        silent: silent,
      ),
      {
        'song': {
          'title': final String title,
          'artist': final String artist,
          'duration_ms': final int? ms,
          'art': final String? art,
        },
      } =>
        (
          song: (
            title: title,
            artist: artist,
            duration: ms == null ? null : Duration(milliseconds: ms),
            art: art,
          ),
          silent: false,
        ),
      {'error': final String message} => throw ProviderException(message),
      _ => throw const ProviderException('the recognition service changed'),
    };
  } on FormatException {
    throw const ProviderException('the recognition service is not answering');
  } finally {
    if (client == null) own.close();
  }
}

/// When the recording so far is looked up, while it goes on.
const lookUpAfter = [
  Duration(seconds: 4),
  Duration(seconds: 8),
  Duration(seconds: 12),
];
const listenFor = Duration(seconds: 14);

/// Listens until the song is found, and for [listenFor] at most. Null if nobody
/// knows the song. Stops [microphone] when it has heard enough.
Future<FoundSong?> identify(
  Microphone microphone, {
  required void Function(int lookUps) onLookUp,
  required bool Function() cancelled,
  Future<Answer> Function(Uint8List recording, {required bool last}) ask =
      recognize,
}) async {
  final found = Completer<FoundSong>();
  var answered = false;
  var heard = false;
  Object? problem;

  Future<void> lookUp({required bool last}) async {
    try {
      final (:song, :silent) = await ask(await microphone.soFar(), last: last);
      answered = true;
      heard |= !silent;
      if (song != null && !found.isCompleted) found.complete(song);
    } catch (error) {
      // The next one may work.
      problem = error;
    }
  }

  final lookUps = <Future<void>>[];
  var time = Duration.zero;
  try {
    for (final next in [...lookUpAfter, listenFor]) {
      await Future.any([found.future, Future<void>.delayed(next - time)]);
      if (found.isCompleted || cancelled()) break;
      time = next;
      if (next == listenFor) break;
      lookUps.add(lookUp(last: next == lookUpAfter.last));
      onLookUp(lookUps.length);
    }
  } finally {
    microphone.stop();
  }
  if (cancelled()) return null;
  await Future.any([found.future, Future.wait(lookUps)]);
  if (found.isCompleted) return found.future;
  if (!answered) throw problem!;
  if (!heard) {
    throw const ProviderException('it heard nothing, is the sound on?');
  }
  return null;
}

/// How loud each of [count] pitches is in [samples], low to high, from 0 to 1.
List<double> loudness(Float32List samples, int count) => [
  for (var i = 0; i < count; i++)
    () {
      // From 100 Hz to 6400 Hz; the exact pitch does not matter.
      final step = 2 * pi * 100 * pow(64, i / (count - 1)) / recordingRate;
      var (re, im) = (0.0, 0.0);
      for (final (n, sample) in samples.indexed) {
        re += sample * cos(step * n);
        im += sample * sin(step * n);
      }
      final level = sqrt(re * re + im * im) / max(1, samples.length);
      // From -80 to -20 decibels.
      return ((20 * log(level + 1e-9) / ln10 + 80) / 60).clamp(0.0, 1.0);
    }(),
];
