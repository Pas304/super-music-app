import 'dart:js_interop';

import 'package:flutter/widgets.dart';

Uri webFile(String name) => Uri.base.resolve(name);

/// In `web/youtube.js`.
@JS('showYouTube')
external void _show(
  JSObject host,
  String videoId,
  JSFunction onEnd,
  JSFunction onPlaying,
);

class YouTubeView extends StatelessWidget {
  const YouTubeView(
    this.videoId, {
    super.key,
    required this.onEnd,
    required this.onPlaying,
  });

  final String videoId;
  final void Function(bool failed) onEnd;
  final void Function(bool playing) onPlaying;

  @override
  Widget build(BuildContext context) => HtmlElementView.fromTagName(
    tagName: 'div',
    onElementCreated: (host) =>
        _show(host as JSObject, videoId, onEnd.toJS, onPlaying.toJS),
  );
}

@JS('prepareYouTube')
external void prepareYouTube();

@JS('playYouTube')
external void playYouTube();

@JS('pauseYouTube')
external void pauseYouTube();

@JS('stopYouTube')
external void stopYouTube();
