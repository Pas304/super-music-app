import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:super_music_app/audio/player_handler.dart';
import 'package:super_music_app/core/database.dart';
import 'package:super_music_app/core/models.dart';
import 'package:super_music_app/providers/music_provider.dart';

/// Notes what it is told to do; every song loads at once.
class FakeEngine extends AudioPlayerPlatform {
  FakeEngine(super.id, this.log);

  final List<String> log;
  final _events = StreamController<PlaybackEventMessage>.broadcast();

  @override
  Stream<PlaybackEventMessage> get playbackEventMessageStream => _events.stream;

  @override
  Future<LoadResponse> load(LoadRequest request) async {
    final songs =
        (request.audioSourceMessage as ConcatenatingAudioSourceMessage).children
            .cast<UriAudioSourceMessage>();
    final index = request.initialIndex ?? 0;
    log.add('load ${Uri.parse(songs[index].uri).pathSegments.last}');
    _events.add(
      PlaybackEventMessage(
        processingState: ProcessingStateMessage.ready,
        updateTime: DateTime.now(),
        updatePosition: Duration.zero,
        bufferedPosition: Duration.zero,
        duration: const Duration(minutes: 3),
        icyMetadata: null,
        currentIndex: index,
        androidAudioSessionId: null,
      ),
    );
    return LoadResponse(duration: const Duration(minutes: 3));
  }

  @override
  Future<PlayResponse> play(PlayRequest request) async {
    log.add('play');
    return PlayResponse();
  }

  @override
  Future<PauseResponse> pause(PauseRequest request) async {
    log.add('pause');
    return PauseResponse();
  }

  @override
  Future<SetVolumeResponse> setVolume(SetVolumeRequest request) async =>
      SetVolumeResponse();
  @override
  Future<SetSpeedResponse> setSpeed(SetSpeedRequest request) async =>
      SetSpeedResponse();
  @override
  Future<SetPitchResponse> setPitch(SetPitchRequest request) async =>
      SetPitchResponse();
  @override
  Future<SetSkipSilenceResponse> setSkipSilence(
    SetSkipSilenceRequest request,
  ) async => SetSkipSilenceResponse();
  @override
  Future<SetLoopModeResponse> setLoopMode(SetLoopModeRequest request) async =>
      SetLoopModeResponse();
  @override
  Future<SetShuffleModeResponse> setShuffleMode(
    SetShuffleModeRequest request,
  ) async => SetShuffleModeResponse();
  @override
  Future<SetShuffleOrderResponse> setShuffleOrder(
    SetShuffleOrderRequest request,
  ) async => SetShuffleOrderResponse();
}

class FakePlatform extends JustAudioPlatform {
  final log = <String>[];

  @override
  Future<AudioPlayerPlatform> init(InitRequest request) async =>
      FakeEngine(request.id, log);
  @override
  Future<DisposePlayerResponse> disposePlayer(
    DisposePlayerRequest request,
  ) async => DisposePlayerResponse();
  @override
  Future<DisposeAllPlayersResponse> disposeAllPlayers(
    DisposeAllPlayersRequest request,
  ) async => DisposeAllPlayersResponse();
}

/// Looks an address up only when the test says so.
class SlowProvider implements MusicProvider {
  final lookups = <String, Completer<void>>{};

  @override
  String get id => 'local';
  @override
  String get name => 'Slow';
  @override
  Future<List<Track>> search(String query) async => const [];
  @override
  Future<Uri> resolve(Track track) async {
    await (lookups[track.uri] ??= Completer()).future;
    return Uri.parse('https://example.com/${track.uri}');
  }
}

Track song(String name) =>
    Track(id: 'local:$name', providerId: 'local', title: name, uri: name);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakePlatform platform;
  late SlowProvider provider;
  late PlayerHandler player;

  setUp(() async {
    JustAudioPlatform.instance = platform = FakePlatform();
    provider = SlowProvider();
    player = PlayerHandler(
      ProviderRegistry()..register(provider),
      await MusicDatabase.open(
        databaseFactoryFfiNoIsolate,
        inMemoryDatabasePath,
      ),
      cacheDir: '',
      artUri: (_) => null,
    );
  });

  Future<void> settle() => Future.delayed(const Duration(milliseconds: 50));
  Future<void> found(String name) {
    (provider.lookups[name] ??= Completer()).complete();
    return settle();
  }

  List<String> loaded() => [
    for (final line in platform.log)
      if (line.startsWith('load')) line,
  ];

  test('a slow song never starts after another one was picked', () async {
    unawaited(player.playTracks([song('a')]));
    await settle();
    unawaited(player.playTracks([song('b')]));
    await found('b');
    expect(player.player.playing, isTrue);
    await found('a');
    expect(loaded(), ['load b']);
    expect(player.track?.title, 'b');
  });

  test('the old song stops at the tap', () async {
    unawaited(player.playTracks([song('a')]));
    await found('a');
    expect(player.player.playing, isTrue);
    unawaited(player.playTracks([song('b')]));
    await settle();
    expect(player.player.playing, isFalse);
    // The old song must not come back while the new one is looked up.
    await player.play();
    expect(player.player.playing, isFalse);
    await found('b');
    expect(player.player.playing, isTrue);
    expect(player.track?.title, 'b');
  });

  test('pause during the lookup keeps the song silent', () async {
    unawaited(player.playTracks([song('a')]));
    await settle();
    await player.pause();
    await found('a');
    expect(player.track?.title, 'a');
    expect(player.player.playing, isFalse);
    await player.play();
    expect(player.player.playing, isTrue);
  });

  test('next during the lookup goes to the song after it', () async {
    provider.lookups['b'] = Completer()..complete();
    unawaited(player.playTracks([song('a'), song('b')], index: 0));
    await settle();
    await player.skipToNext();
    await found('a');
    expect(loaded(), ['load b']);
    expect(player.player.playing, isTrue);
  });
}
