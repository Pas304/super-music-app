import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart' show PlatformException;
import 'package:record/record.dart';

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

/// Only browsers can: they read the sound of a video by themselves.
Future<List<Uint8List>?> pickSound({required void Function() onPicked}) =>
    throw UnsupportedError('pickSound');
