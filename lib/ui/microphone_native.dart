import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart' show PlatformException;
import 'package:record/record.dart';

import '../providers/recognizer.dart';

/// Throws a [PlatformException] if there is none to use.
Future<Microphone> openMicrophone() async {
  final recorder = AudioRecorder();
  try {
    if (!await recorder.hasPermission()) {
      throw PlatformException(code: 'denied');
    }
    // Its filters, which take music for noise, are off unless asked for.
    final sound = await recorder.startStream(
      const RecordConfig(
        encoder: AudioEncoder.pcm16bits,
        sampleRate: recordingRate,
        numChannels: 1,
      ),
    );
    return _NativeMicrophone(recorder, sound);
  } catch (_) {
    unawaited(recorder.dispose());
    rethrow;
  }
}

class _NativeMicrophone implements Microphone {
  _NativeMicrophone(this._recorder, Stream<Uint8List> sound) {
    sound.listen((part) {
      _sound.add(part);
      final samples = ByteData.sublistView(part);
      latest = Float32List.fromList([
        for (var i = 0; i + 1 < part.length && i < 2048; i += 2)
          samples.getInt16(i, Endian.little) / 32768,
      ]);
    }, onError: (_) {});
  }

  AudioRecorder? _recorder;
  final _sound = BytesBuilder();

  @override
  Float32List latest = Float32List(0);

  @override
  String get words => '';

  @override
  Future<Uint8List> soFar() async => wavFile(_sound.toBytes());

  @override
  void stop() {
    unawaited(_recorder?.dispose());
    _recorder = null;
  }
}
