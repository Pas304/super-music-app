import 'dart:js_interop';

import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:just_audio_web/just_audio_web.dart';

/// just_audio_web 0.4.16 knows a queue by an ID that never changes, so it went
/// on with the first queue, and its silences, whatever was loaded later.
///
/// Its one <audio> element is a pair, see `web/decks.js`: this tells the pair
/// what comes next.
class _WebPlayer extends Html5AudioPlayer {
  _WebPlayer({required super.id}) {
    _decks = _currentDecks();
    playbackEventMessageStream.listen((event) {
      _index = event.currentIndex;
      _arm();
    }, onError: (_) {});
  }

  late final _Decks _decks;
  ConcatenatingAudioSourcePlayer? _queue;
  int? _index;
  LoopModeMessage _loop = LoopModeMessage.off;

  void _arm() {
    final songs = _queue?.sequence;
    final index = _index;
    if (songs == null || index == null || index >= songs.length) return;
    final order = this.order;
    var next = order.indexOf(index) + 1;
    if (next == order.length && _loop == LoopModeMessage.all) next = 0;
    final song = _loop == LoopModeMessage.one || next == order.length
        ? null
        : songs[order[next]];
    _decks.arm(_address(song)?.toString(), _end(song), _end(songs[index]));
  }

  static Uri? _address(IndexedAudioSourcePlayer? song) => switch (song) {
    UriAudioSourcePlayer(:final uri) => uri,
    ClippingAudioSourcePlayer(:final audioSourcePlayer) =>
      audioSourcePlayer.uri,
    _ => null,
  };

  static double? _end(IndexedAudioSourcePlayer? song) => switch (song) {
    ClippingAudioSourcePlayer(:final end?) => end.inMilliseconds / 1000,
    _ => null,
  };

  @override
  Future<Duration?> loadUri(Uri uri, Duration? initialPosition) {
    _decks.take(uri.toString());
    return super.loadUri(uri, initialPosition);
  }

  @override
  Future<SetLoopModeResponse> setLoopMode(SetLoopModeRequest request) {
    _loop = request.loopMode;
    _arm();
    return super.setLoopMode(request);
  }

  @override
  Future<LoadResponse> load(LoadRequest request) {
    final message = request.audioSourceMessage;
    if (message is ConcatenatingAudioSourceMessage) {
      final queue = getAudioSource(message) as ConcatenatingAudioSourcePlayer;
      for (final old in queue.sequence) {
        old.pause();
      }
      queue.audioSourcePlayers
        ..clear()
        ..addAll(getAudioSources(message.children));
      queue.setShuffleOrder(message.shuffleOrder);
      _queue = queue;
    }
    return super.load(request);
  }
}

class _WebPlugin extends JustAudioPlugin {
  @override
  Future<AudioPlayerPlatform> init(InitRequest request) async =>
      players[request.id] = _WebPlayer(id: request.id);
}

extension type _Decks(JSObject _) implements JSObject {
  external void arm(String? url, double? nextEnd, double? end);
  external bool take(String url);
}

@JS('currentDecks')
external _Decks _currentDecks();

@JS()
external bool playsHls();

/// A file of the `web` folder.
Uri webFile(String name) => Uri.base.resolve(name);

void fixWebPlayer() => JustAudioPlatform.instance = _WebPlugin();

/// In `web/session.js`, like the others.
@JS()
external bool isInstalled();

@JS()
external bool isSilenced();

@JS('onShared')
external void _onShared(JSFunction listener);

/// Tells [listener] about links and words that were shared with the app.
void onShared(void Function(String text) listener) => _onShared(listener.toJS);
