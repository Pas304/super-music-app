import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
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
    _songs = (request.audioSourceMessage as ConcatenatingAudioSourceMessage)
        .children;
    final length = _report(request.initialIndex ?? 0);
    return LoadResponse(duration: length);
  }

  @override
  Future<SeekResponse> seek(SeekRequest request) async {
    _report(request.index ?? 0);
    return SeekResponse();
  }

  @override
  Future<ConcatenatingMoveResponse> concatenatingMove(
    ConcatenatingMoveRequest request,
  ) async {
    _songs.insert(request.newIndex, _songs.removeAt(request.currentIndex));
    return ConcatenatingMoveResponse();
  }

  var _songs = <AudioSourceMessage>[];

  Duration _report(int index) {
    final (source, end) = switch (_songs[index]) {
      ClippingAudioSourceMessage(:final child, :final end) => (child, end),
      final other => (other as UriAudioSourceMessage, null),
    };
    final name = Uri.parse(source.uri).pathSegments.last;
    final full = Duration(
      seconds: switch (name) {
        'silence.wav' || 'clip' => 30,
        'twice' => 360,
        'close' => 194,
        _ => 180,
      },
    );
    final length = end != null && end < full ? end : full;
    log.add('load $name');
    _events.add(
      PlaybackEventMessage(
        processingState: ProcessingStateMessage.ready,
        updateTime: DateTime.now(),
        updatePosition: Duration.zero,
        bufferedPosition: Duration.zero,
        duration: length,
        icyMetadata: null,
        currentIndex: index,
        androidAudioSessionId: null,
      ),
    );
    return length;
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
  SlowProvider([this.id = 'local']);

  final lookups = <String, Completer<void>>{};

  @override
  final String id;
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

Track song(String name, {String source = 'local'}) => Track(
  id: '$source:$name',
  providerId: source,
  title: name,
  uri: name,
  duration: const Duration(minutes: 3),
);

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

  test('shuffles only what comes after the current song', () async {
    final names = [for (var i = 0; i < 30; i++) '$i'];
    for (final name in names) {
      provider.lookups[name] = Completer()..complete();
    }
    await player.playTracks(names.map(song).toList(), index: 2, from: 'Mix');
    await settle();
    await player.shuffleNext();
    final order = [
      for (final source in player.player.sequence) (source.tag as Track).title,
    ];
    expect(order.take(3), ['0', '1', '2']);
    expect(order, isNot(names));
    expect(order.toSet(), names.toSet());
    expect(order.length, 30);
    expect(player.track?.title, '2');
    expect(player.from, 'Mix');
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

  /// A player as in browsers, where no local proxy hides the addresses.
  Future<PlayerHandler> inBrowser(MusicProvider online) async => PlayerHandler(
    ProviderRegistry()
      ..register(provider)
      ..register(online),
    await MusicDatabase.open(databaseFactoryFfiNoIsolate, inMemoryDatabasePath),
    cacheDir: '',
    artUri: (_) => null,
    browser: true,
  );

  test('a clip or a loop is refused for another version', () async {
    final online = SlowProvider('soundcloud');
    final player = await inBrowser(online);
    for (final name in ['clip', 'twice', 'close', 'full']) {
      online.lookups[name] = Completer()..complete();
    }
    Track upload(String name) => song(name, source: 'soundcloud');
    for (final wrong in ['clip', 'twice']) {
      player.findElsewhere = (_) async => upload('full');
      await player.playTracks([upload(wrong)]);
      expect(player.track?.title, 'full');
      expect(player.duration, const Duration(minutes: 3));
      expect(player.player.playing, isTrue);

      // Known by now, so not even loaded; never played if it is all there is.
      platform.log.clear();
      player.findElsewhere = (_) async => null;
      final error = player.errors.first;
      await player.playTracks([upload(wrong)]);
      expect(loaded(), isEmpty);
      expect(platform.log, isNot(contains('play')));
      expect(await error, contains('another length'));
    }
    await player.playTracks([upload('close')]);
    expect(player.track?.title, 'close');
  });

  test("Safari's doubled length of a YouTube file is cut off", () async {
    final youTube = SlowProvider('invidious_piped');
    final player = await inBrowser(youTube);
    youTube.lookups['twice'] = Completer()..complete();
    await player.playTracks([song('twice', source: 'invidious_piped')]);
    expect(player.track?.title, 'twice');
    expect(player.duration, const Duration(minutes: 3));
    expect(player.player.playing, isTrue);
  });

  test('browsers: the tap shows the song, never the silence in its '
      'place', () async {
    final youTube = SlowProvider('invidious_piped');
    final browser = await inBrowser(youTube);
    Track late(String name) => song(name, source: 'invidious_piped');

    provider.lookups['a'] = Completer()..complete();
    // The next song has no server, so another source is found ahead of time.
    browser.findElsewhere = (_) async => null;
    unawaited(browser.playTracks([song('a'), late('b')], index: 0));
    await settle();
    expect(browser.isLoaded, isTrue);

    unawaited(browser.playTracks([song('a'), late('b')], index: 1));
    await settle();
    expect(browser.track?.title, 'b');
    expect(browser.duration, const Duration(minutes: 3));
    expect(browser.starting.value, isTrue);
    expect(browser.isLoaded, isFalse);

    // No server and no other source: YouTube's own player.
    youTube.lookups['b']!.completeError('down');
    await settle();
    expect(browser.video.value?.title, 'b');
    expect(browser.track?.title, 'b');
    expect(browser.duration, const Duration(minutes: 3));
    expect(browser.player.playing, isFalse);

    // A song picked while the silence is loaded is not taken for a clip.
    youTube.lookups['c'] = Completer()..complete();
    await browser.playTracks([song('a'), late('b'), late('c')], index: 0);
    await browser.player.seek(Duration.zero, index: 1);
    await settle();
    await browser.playTracks([late('b'), late('c')], index: 1);
    await settle();
    expect(browser.video.value, isNull);
    expect(browser.isLoaded, isTrue);
    expect(browser.track?.title, 'c');
  });

  test("Windows: YouTube's own player takes over in a queue, except while "
      'minimized', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final binding = TestWidgetsFlutterBinding.instance;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });
    final youTube = SlowProvider('invidious_piped');
    final app = PlayerHandler(
      ProviderRegistry()
        ..register(provider)
        ..register(youTube),
      await MusicDatabase.open(
        databaseFactoryFfiNoIsolate,
        inMemoryDatabasePath,
      ),
      cacheDir: '',
      artUri: (_) => null,
    )..findElsewhere = (_) async => null;
    for (final name in ['a', 'c']) {
      provider.lookups[name] = Completer()..complete();
    }
    final queue = [song('a'), song('b', source: 'invidious_piped'), song('c')];
    Future<void> reachB() async {
      youTube.lookups.remove('b');
      await app.playTracks(queue, index: 0);
      await settle();
      expect(app.track?.title, 'a');
      // While the song before it plays, and again at its turn.
      youTube.lookups['b']!.completeError('down');
      await settle();
      await app.player.seek(Duration.zero, index: 1);
      await settle();
    }

    await reachB();
    expect(app.video.value?.title, 'b');
    expect(app.player.playing, isFalse);
    app.videoEnded();
    await settle();
    expect(app.video.value, isNull);
    expect(app.track?.title, 'c');

    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
    ]) {
      binding.handleAppLifecycleStateChanged(state);
    }
    await reachB();
    expect(app.video.value, isNull);
    expect(app.track?.title, 'c');
  });
}
