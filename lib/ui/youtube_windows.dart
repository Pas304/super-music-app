import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:webview_windows/webview_windows.dart';

final _webFolder = p.join(
  p.dirname(Platform.resolvedExecutable),
  'data',
  'flutter_assets',
  'web',
);

/// A file of the `web` folder, which the Windows app has as assets.
Uri webFile(String name) => Uri.file(p.join(_webFolder, name));

WebviewController? _player;
Future<void>? _environment;

/// Changes when the video is stopped, also while its page still opens.
int _turn = 0;

void prepareYouTube() {}
void playYouTube() => _player?.executeScript('playYouTube()').ignore();
void pauseYouTube() => _player?.executeScript('pauseYouTube()').ignore();
void stopYouTube() {
  _turn++;
  _player?.dispose().ignore();
  _player = null;
}

/// YouTube's own player in Edge's WebView2, which Windows comes with.
class YouTubeView extends StatefulWidget {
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
  State<YouTubeView> createState() => _YouTubeViewState();
}

class _YouTubeViewState extends State<YouTubeView> {
  /// YouTube forbids playing from a window that does not show.
  late final _lifecycle = AppLifecycleListener(
    onHide: () => _playing ? _hold() : null,
    onShow: () {
      if (_held) playYouTube();
      _held = false;
    },
  );
  bool _playing = false;
  bool _held = false;
  WebviewController? _view;

  @override
  void initState() {
    super.initState();
    _lifecycle;
    unawaited(_open());
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  void _hold() {
    _held = true;
    pauseYouTube();
  }

  Future<void> _open() async {
    final turn = _turn;
    try {
      await (_environment ??= _prepare());
      if (turn != _turn) return;
      final view = _player = WebviewController();
      await view.initialize();
      view.webMessage.listen((message) {
        if (turn != _turn) return;
        switch (message) {
          case ['end', final bool failed]:
            widget.onEnd(failed);
          case ['playing', final bool playing]:
            _playing = playing;
            widget.onPlaying(playing);
            if (playing &&
                WidgetsBinding.instance.lifecycleState ==
                    AppLifecycleState.hidden) {
              _hold();
            }
        }
      });
      // YouTube only plays in pages that say which app they belong to.
      const host = 'super-music-app.example';
      await view.addVirtualHostNameMapping(
        host,
        _webFolder,
        WebviewHostResourceAccessKind.deny,
      );
      await view.loadUrl(
        '${Uri.https(host, '/player.html', {'v': widget.videoId})}',
      );
      if (mounted && turn == _turn) setState(() => _view = view);
    } catch (_) {
      if (turn == _turn) widget.onEnd(true);
    }
  }

  static Future<void> _prepare() async =>
      WebviewController.initializeEnvironment(
        userDataPath: p.join(
          (await getApplicationSupportDirectory()).path,
          'webview',
        ),
        // The click that chose the song was in the app, not in the page.
        additionalArguments: '--autoplay-policy=no-user-gesture-required',
      );

  @override
  Widget build(BuildContext context) => switch (_view) {
    final view? => Webview(view),
    null => const ColoredBox(color: Color(0xFF000000)),
  };
}
