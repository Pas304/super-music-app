import 'dart:js_interop';
import 'dart:typed_data';

import 'package:flutter/services.dart' show PlatformException;

import '../providers/music_provider.dart' show ProviderException;
import '../providers/recognizer.dart';

/// In `web/microphone.js`.
@JS('openMicrophone')
external JSPromise<_Recording> _open();

extension type _Recording(JSObject _) implements JSObject {
  external double get rate;
  external void listen(JSFunction onSound);
  external String words();
  external void stop();
}

/// Throws a [PlatformException] if there is none to use.
Future<Microphone> openMicrophone() async {
  try {
    final recording = await _open().toDart;
    final microphone = Microphone(
      recording.rate.round(),
      words: () => recording.words(),
      stop: () => recording.stop(),
    );
    recording.listen(
      ((JSFloat32Array part) => microphone.add(part.toDart)).toJS,
    );
    return microphone;
  } catch (error) {
    throw PlatformException(code: 'microphone', message: '$error');
  }
}

@JS('pickSound')
external JSPromise<_Picked?> _pick(JSFunction onPicked);

extension type _Picked(JSObject _) implements JSObject {
  external JSFloat32Array? get samples;
  external JSUint8Array? get file;
}

/// Lets the user pick a video or sound, and gives the parts of it to look up, or
/// null if they pick none.
Future<List<Uint8List>?> pickSound({required void Function() onPicked}) async {
  try {
    final picked = await _pick(onPicked.toJS).toDart;
    if (picked == null) return null;
    final samples = picked.samples;
    return samples == null ? [picked.file!.toDart] : excerpts(samples.toDart);
  } catch (error) {
    throw ProviderException('$error');
  }
}
