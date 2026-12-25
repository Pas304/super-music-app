import 'dart:js_interop';

/// In `web/index.html`.
@JS('showYouTube')
external void _show(
  JSObject host,
  String videoId,
  JSFunction onEnd,
  JSFunction onPlaying,
);

void showYouTube(
  Object host,
  String videoId,
  void Function(bool failed) onEnd,
  void Function(bool playing) onPlaying,
) => _show(host as JSObject, videoId, onEnd.toJS, onPlaying.toJS);

@JS('playYouTube')
external void playYouTube();

@JS('pauseYouTube')
external void pauseYouTube();

@JS('stopYouTube')
external void stopYouTube();
