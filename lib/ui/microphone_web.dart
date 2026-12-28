import 'dart:js_interop';

import 'package:flutter/services.dart' show PlatformException;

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
