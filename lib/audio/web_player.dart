import 'dart:js_interop';

import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:just_audio_web/just_audio_web.dart';

/// just_audio_web 0.4.16 knows a queue by an ID that never changes, so it went
/// on with the first queue, and its silences, whatever was loaded later.
class _WebPlayer extends Html5AudioPlayer {
  _WebPlayer({required super.id});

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
    }
    return super.load(request);
  }
}

class _WebPlugin extends JustAudioPlugin {
  @override
  Future<AudioPlayerPlatform> init(InitRequest request) async =>
      players[request.id] = _WebPlayer(id: request.id);
}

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
