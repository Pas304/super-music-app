import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:media_kit/media_kit.dart';
import 'package:path/path.dart' as p;
import 'package:record/record.dart';

import '../providers/local_provider.dart' show audioExtensions;
import '../providers/music_provider.dart' show ProviderException;
import '../providers/recognizer.dart';

/// Throws a [PlatformException] if there is none to use.
Future<Microphone> openMicrophone() async {
  const rate = 44100;
  final recorder = AudioRecorder();
  try {
    if (!await recorder.hasPermission()) {
      throw PlatformException(code: 'denied');
    }
    // Its filters, which take music for noise, are off unless asked for.
    final sound = await recorder.startStream(
      const RecordConfig(
        encoder: AudioEncoder.pcm16bits,
        sampleRate: rate,
        numChannels: 1,
      ),
    );
    var open = true;
    final microphone = Microphone(
      rate,
      words: () => '',
      stop: () {
        if (open) unawaited(recorder.dispose());
        open = false;
      },
    );
    sound.listen((part) {
      final samples = ByteData.sublistView(part);
      microphone.add(
        Float32List.fromList([
          for (var i = 0; i + 1 < part.length; i += 2)
            samples.getInt16(i, Endian.little) / 32768,
        ]),
      );
    }, onError: (_) {});
    return microphone;
  } catch (_) {
    unawaited(recorder.dispose());
    rethrow;
  }
}

/// Lets the user pick a video or sound, and gives the parts of it to look up, or
/// null if they pick none.
Future<List<Uint8List>?> pickSound({required void Function() onPicked}) async {
  final picked = await FilePicker.pickFile(
    type: FileType.custom,
    allowedExtensions: [
      ...['mp4', 'mov', 'm4v', 'webm', 'mkv', 'avi'],
      ...audioExtensions,
    ],
  );
  final path = picked?.path;
  if (path == null) return null;
  onPicked();
  return excerpts(await readSound(path));
}

/// The sound of the video or audio file at [path], [recordingRate] samples a
/// second. mpv, which also plays the songs, writes it to a file.
Future<Float32List> readSound(String path) async {
  final folder = await Directory.systemTemp.createTemp('sound');
  final file = File(p.join(folder.path, 'sound.pcm'));
  final player = Player();
  try {
    final mpv = player.platform! as NativePlayer;
    for (final MapEntry(:key, :value) in {
      'ao': 'pcm',
      'ao-pcm-file': file.path,
      'ao-pcm-waveheader': 'no',
      'audio-format': 's16',
      'audio-samplerate': '$recordingRate',
      'audio-channels': 'mono',
      // shortcut: the first 30 minutes, more if people pick whole concerts.
      'length': '1800',
    }.entries) {
      await mpv.setProperty(key, value);
    }
    // After an error, what was read until then may do.
    final done = Future.any([
      player.stream.completed.firstWhere((completed) => completed),
      player.stream.error.first,
      // A video without sound never completes. Two are always listed: auto, no.
      player.stream.tracks.firstWhere(
        (tracks) => tracks.video.length > 2 && tracks.audio.length <= 2,
      ),
    ]).timeout(const Duration(minutes: 1));
    await player.open(Media(path));
    await done;
  } finally {
    await player.dispose();
  }
  final bytes = await file.exists() ? await file.readAsBytes() : Uint8List(0);
  await folder.delete(recursive: true);
  if (bytes.isEmpty) {
    throw const ProviderException('there is no sound in it that can be read');
  }
  final samples = bytes.buffer.asInt16List(0, bytes.length ~/ 2);
  return Float32List.fromList([for (final s in samples) s / 32768]);
}
