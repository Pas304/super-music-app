import 'dart:js_interop';
import 'dart:typed_data';

import 'package:flutter/services.dart' show PlatformException;

import '../providers/recognizer.dart';

/// In `web/microphone.js`.
@JS('openMicrophone')
external JSPromise<_Recording> _open();

extension type _Recording(JSObject _) implements JSObject {
  external JSPromise<JSUint8Array> soFar();
  external JSFloat32Array latest();
  external String words();
  external void stop();
}

/// Throws a [PlatformException] if there is none to use.
Future<Microphone> openMicrophone() async {
  try {
    return _WebMicrophone(await _open().toDart);
  } catch (error) {
    throw PlatformException(code: 'microphone', message: '$error');
  }
}

class _WebMicrophone implements Microphone {
  _WebMicrophone(this._recording);

  final _Recording _recording;

  @override
  Future<Uint8List> soFar() async => (await _recording.soFar().toDart).toDart;

  @override
  Float32List get latest => _recording.latest().toDart;

  @override
  String get words => _recording.words();

  @override
  void stop() => _recording.stop();
}
