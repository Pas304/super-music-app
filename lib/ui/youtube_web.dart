import 'dart:js_interop';

/// In `web/index.html`.
@JS('showYouTube')
external void _show(JSObject host, String videoId, JSFunction onEnd);

void showYouTube(
  Object host,
  String videoId,
  void Function(bool failed) onEnd,
) => _show(host as JSObject, videoId, onEnd.toJS);

@JS('stopYouTube')
external void stopYouTube();
