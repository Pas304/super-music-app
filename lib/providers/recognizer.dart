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

/// Samples per second of what is looked up: one channel, 16 bits each.
const recordingRate = 16000;

/// A recording under way, of [rate] samples per second. The platform's part
/// [add]s what it hears.
class Microphone {
  Microphone(this.rate, {required this.words, required this.stop});

  final int rate;

  /// What was sung or said, where the browser can tell.
  final String Function() words;
  final void Function() stop;

  /// The newest samples, from -1 to 1.
  Float32List latest = Float32List(0);

  /// How loud those are and the loudest were, in decibels; 0 is the most.
  double level = -100;
  double loudest = -100;

  final _pcm = BytesBuilder();
  var _sum = 0.0;
  var _count = 0;
  var _due = 0;

  void add(Float32List part) {
    if (part.isEmpty) return;
    latest = part;
    var power = 0.0;
    final samples = ByteData(part.length * 2);
    var length = 0;
    for (final sample in part) {
      power += sample * sample;
      // The mean of the samples that become one.
      _sum += sample;
      _count++;
      _due += recordingRate;
      if (_due < rate) continue;
      _due -= rate;
      samples.setInt16(
        length,
        (_sum / _count * 32767).round().clamp(-32768, 32767),
        Endian.little,
      );
      length += 2;
      _sum = 0;
      _count = 0;
    }
    _pcm.add(Uint8List.sublistView(samples, 0, length));
    level = max(-100, 10 * log(power / part.length + 1e-10) / ln10);
    loudest = max(loudest, level);
  }

  /// All of it since the start, as a file.
  Uint8List soFar() => wavFile(_pcm.toBytes());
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

/// `api/recognize.js`, which only the web version has on its own server.
final _service =
    (kIsWeb ? Uri.base : Uri.https('super-music-app-eosin.vercel.app')).resolve(
      '/api/recognize',
    );

/// [tried] says what became of each service that did not name the song.
typedef Answer = ({FoundSong? song, bool silent, List<String> tried});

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
      {
        'song': null,
        'silent': final bool silent,
        'tried': final List<dynamic> tried,
      } =>
        (song: null, silent: silent, tried: tried.cast<String>()),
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
          tried: const <String>[],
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

/// When the recording so far is looked up, while it goes on. Most songs are found
/// by the second time; hard ones, or in noise, may take all of it.
const lookUpAfter = [
  Duration(milliseconds: 1500),
  Duration(seconds: 3),
  Duration(milliseconds: 5500),
  Duration(seconds: 8),
  Duration(seconds: 12),
];

/// Listens until the song is found or all of [lookUpAfter] has passed. Stops
/// [microphone] when it has heard enough. Tells [onAnswer] why there is none yet.
Future<Answer> identify(
  Microphone microphone, {
  required void Function(int lookUps) onLookUp,
  required void Function(String why) onAnswer,
  required bool Function() cancelled,
  Future<Answer> Function(Uint8List recording, {required bool last}) ask =
      recognize,
}) async {
  final found = Completer<Answer>();
  Answer? newest;
  var heard = false;
  Object? problem;

  Future<void> lookUp({required bool last}) async {
    try {
      final answer = await ask(microphone.soFar(), last: last);
      if (found.isCompleted) return;
      if (answer.song != null) return found.complete(answer);
      newest = answer;
      heard |= !answer.silent;
      if (!cancelled()) onAnswer(answer.tried.join(' · '));
    } catch (error) {
      // The next one may work.
      problem = error;
    }
  }

  final lookUps = <Future<void>>[];
  var time = Duration.zero;
  try {
    for (final next in lookUpAfter) {
      await Future.any([found.future, Future<void>.delayed(next - time)]);
      if (found.isCompleted || cancelled()) break;
      time = next;
      lookUps.add(lookUp(last: next == lookUpAfter.last));
      onLookUp(lookUps.length);
    }
  } finally {
    microphone.stop();
  }
  await Future.any([found.future, Future.wait(lookUps)]);
  if (found.isCompleted) return found.future;
  if (newest case final answer?) {
    if (heard || cancelled()) return answer;
    throw const ProviderException(
      'it heard nothing, check that the microphone is on',
    );
  }
  if (problem case final problem?) throw problem;
  return (song: null, silent: true, tried: const <String>[]); // Cancelled.
}

/// The loudest 6 seconds of [samples] and those in the middle, as files. The
/// first may be a voice or a bang.
List<Uint8List> excerpts(Float32List samples) {
  const size = 6 * recordingRate;
  double power(int from) {
    var sum = 0.0;
    for (var i = from; i < from + size; i++) {
      sum += samples[i] * samples[i];
    }
    return sum;
  }

  final starts = <int>{0};
  if (samples.length > size) {
    final spare = samples.length - size;
    var (loudest, most) = (0, -1.0);
    // At most 60 places, as a video may be long.
    for (var from = 0; from <= spare; from += max(recordingRate, spare ~/ 60)) {
      final now = power(from);
      if (now > most) (loudest, most) = (from, now);
    }
    starts
      ..clear()
      ..addAll([loudest, spare ~/ 2]);
  }
  return [
    for (final from in starts)
      (Microphone(recordingRate, words: () => '', stop: () {})..add(
            Float32List.sublistView(
              samples,
              from,
              min(from + size, samples.length),
            ),
          ))
          .soFar(),
  ];
}

/// Looks up [parts] of one recording, one by one until the song is found.
Future<Answer> identifyParts(
  List<Uint8List> parts, {
  Future<Answer> Function(Uint8List recording, {required bool last}) ask =
      recognize,
}) async {
  for (final part in parts.take(parts.length - 1)) {
    final answer = await ask(part, last: false);
    if (answer.song != null) return answer;
  }
  final answer = await ask(parts.last, last: true);
  if (answer.silent) throw const ProviderException('it has no sound');
  return answer;
}

/// How loud each of [count] pitches is in [samples], [rate] a second, low to high, from 0 to 1.
List<double> loudness(Float32List samples, int rate, int count) => [
  for (var i = 0; i < count; i++)
    () {
      // From 100 Hz to 6400 Hz.
      final step = 2 * pi * 100 * pow(64, i / (count - 1)) / rate;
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
