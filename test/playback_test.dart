import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:audio_service/audio_service.dart'
    show AudioProcessingState, MediaAction;
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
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
    final at = request.initialPosition ?? Duration.zero;
    if (at > Duration.zero) log.add('at ${at.inSeconds}');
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

  @override
  Future<ConcatenatingRemoveRangeResponse> concatenatingRemoveRange(
    ConcatenatingRemoveRangeRequest request,
  ) async {
    _songs.removeRange(request.startIndex, request.endIndex);
    return ConcatenatingRemoveRangeResponse();
  }

  var _songs = <AudioSourceMessage>[];

  /// The song breaks off, as when its address has expired.
  void fail() => _events.add(
    PlaybackEventMessage(
      processingState: ProcessingStateMessage.idle,
      updateTime: DateTime.now(),
      updatePosition: Duration.zero,
      bufferedPosition: Duration.zero,
      duration: null,
      icyMetadata: null,
      currentIndex: 0,
      androidAudioSessionId: null,
      errorCode: 4,
      errorMessage: 'gone',
    ),
  );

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
    if (name == 'ready-dead') {
      throw PlatformException(code: '4', message: 'expired');
    }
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
  late FakeEngine engine;

  @override
  Future<AudioPlayerPlatform> init(InitRequest request) async =>
      engine = FakeEngine(request.id, log);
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

/// Notes how it is asked for addresses.
class CountingProvider extends SlowProvider implements PreparingProvider {
  CountingProvider() : super('soundcloud');

  final prepared = <String>[], resolved = <String>[];
  int _now = 0, most = 0;

  @override
  Future<(Uri, Duration)> prepare(Track track) async {
    prepared.add(track.uri);
    most = max(most, ++_now);
    await Future<void>.delayed(const Duration(milliseconds: 2));
    _now--;
    return (
      Uri.parse('https://example.com/ready-${track.uri}'),
      const Duration(minutes: 25),
    );
  }

  @override
  Future<Uri> resolve(Track track) async {
    resolved.add(track.uri);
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

  test('songs queued while the first one loads come after it', () async {
    unawaited(player.playTracks([song('a')]));
    await settle();
    final added = player.addToQueue([song('b')]);
    await player.addToQueue(const []);
    provider.lookups['b'] = Completer()..complete();
    await found('a');
    await added;
    expect(player.track?.title, 'a');
    expect(player.player.sequence.map((s) => (s.tag as Track).title), [
      'a',
      'b',
    ]);
  });

  test('the last visit comes back paused, and goes on where it was', () async {
    for (final name in ['a', 'b', 'c']) {
      provider.lookups[name] = Completer()..complete();
    }
    await player.playTracks([song('a'), song('b')], index: 1, from: 'Mix');
    final saved = jsonDecode(jsonEncode(player.session)) as Map;
    expect((saved['tracks'] as List), hasLength(1));
    saved['position_ms'] = 65000;

    await settle();
    platform.log.clear();
    final next = PlayerHandler(
      ProviderRegistry()..register(provider),
      await MusicDatabase.open(
        databaseFactoryFfiNoIsolate,
        inMemoryDatabasePath,
      ),
      cacheDir: '',
      artUri: (_) => null,
    )..restore(saved);
    await settle();
    expect(next.track?.title, 'b');
    expect(next.from, 'Mix');
    expect(next.position, const Duration(seconds: 65));
    expect(next.isLoaded, isFalse);
    expect(platform.log, isNot(contains('play')));
    await next.addToQueue([song('c')]);
    expect(next.session!['position_ms'], 65000);
    expect(next.session!['tracks'], hasLength(2));

    await next.play();
    await settle();
    expect(platform.log, contains('at 65'));
    expect(platform.log, contains('play'));
    expect(next.isRestored, isFalse);
    // Something plays, so an old session is not shown any more.
    next.restore({...saved, 'from': 'Other'});
    expect(next.from, 'Mix');
  });

  test('the lock screen gets the real length and every button', () async {
    provider.lookups['close'] = Completer()..complete();
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    await player.playTracks([song('close')]);
    await settle();
    // The tag says 3:00, the file is longer.
    expect(player.mediaItem.value!.duration, const Duration(seconds: 194));
    List<MediaAction> actions() => [
      for (final c in player.playbackState.value.controls) c.action,
    ];
    expect(actions(), [
      MediaAction.skipToPrevious,
      MediaAction.pause,
      MediaAction.skipToNext,
    ]);
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    player.refresh();
    expect(
      actions(),
      containsAll([MediaAction.rewind, MediaAction.fastForward]),
    );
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

    // No server and no other source.
    final error = browser.errors.first;
    youTube.lookups['b']!.completeError('down');
    await settle();
    expect(await error, contains('Could not play b'));
    expect(browser.starting.value, isFalse);
    expect(browser.player.playing, isFalse);

    // A song picked while the silence is loaded is not taken for a clip.
    youTube.lookups['c'] = Completer()..complete();
    await browser.playTracks([song('a'), late('b'), late('c')], index: 0);
    await browser.player.seek(Duration.zero, index: 1);
    await settle();
    await browser.playTracks([late('b'), late('c')], index: 1);
    await settle();
    expect(browser.isLoaded, isTrue);
    expect(browser.track?.title, 'c');
  });

  test('Windows: a queue goes on after a song that no source has', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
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
    await app.playTracks([
      song('a'),
      song('b', source: 'invidious_piped'),
      song('c'),
    ], index: 0);
    await settle();
    youTube.lookups['b']!.completeError('down');
    await settle();
    await app.player.seek(Duration.zero, index: 1);
    await settle();
    expect(app.track?.title, 'c');
    expect(app.player.playing, isTrue);
  });

  group("YouTube's servers and the other sources race", () {
    late SlowProvider youTube;
    late PlayerHandler player;
    final wanted = song('wanted', source: 'invidious_piped');
    setUp(() async {
      youTube = SlowProvider('invidious_piped');
      player = await inBrowser(youTube);
      provider.lookups['other'] = Completer()..complete();
    });

    test('and the first one plays', () async {
      player.findElsewhere = (_) async => song('other');
      await player.playTracks([wanted]);
      expect(player.track?.title, 'other');
      expect(player.player.playing, isTrue);

      // The late answer is there for the next time.
      youTube.lookups['wanted']!.complete();
      await settle();
      await player.playTracks([wanted]);
      expect(player.track?.title, 'wanted');
    });

    test('without waiting for one that never answers', () async {
      player.findElsewhere = (_) => Completer<Track?>().future;
      youTube.lookups['wanted'] = Completer()..complete();
      await player.playTracks([wanted]);
      expect(player.track?.title, 'wanted');
      expect(player.player.playing, isTrue);
    });

    test('and the other one steps in if the first one does not load', () async {
      player.findElsewhere = (_) async => song('other');
      final clip = song('clip', source: 'invidious_piped');
      youTube.lookups['clip'] = Completer()..complete();
      await player.playTracks([clip]);
      expect(player.track?.title, 'other');
      expect(player.player.playing, isTrue);
    });

    test('and the lock screen shows the song from the tap on', () async {
      player.findElsewhere = (_) => Completer<Track?>().future;
      unawaited(player.playTracks([wanted]));
      await settle();
      expect(player.mediaItem.value?.title, 'wanted');
      final state = player.playbackState.value;
      expect(state.playing, isTrue);
      expect(state.processingState, AudioProcessingState.loading);
      expect(state.updatePosition, Duration.zero);
      await player.pause();
      expect(player.playbackState.value.playing, isFalse);
      youTube.lookups['wanted']!.complete();
      await settle();
      expect(
        player.playbackState.value.processingState,
        AudioProcessingState.ready,
      );
    });

    test('and a tap does not hang if none answers', () async {
      player.findElsewhere = (_) => Completer<Track?>().future;
      final error = player.errors.first;
      final watch = Stopwatch()..start();
      await player.playTracks([wanted]);
      expect(watch.elapsed, lessThan(const Duration(seconds: 8)));
      expect(player.starting.value, isFalse);
      expect(await error, contains('Could not play wanted'));
    });
  });

  group('songs prepared ahead', () {
    test('start without another look-up, also after a restart', () async {
      final db = await MusicDatabase.open(
        databaseFactoryFfiNoIsolate,
        inMemoryDatabasePath,
      );
      Future<(CountingProvider, PlayerHandler)> launch() async {
        final online = CountingProvider();
        final player = PlayerHandler(
          ProviderRegistry()..register(online),
          db,
          cacheDir: '',
          artUri: (_) => null,
          browser: true,
        );
        await player.streams.load();
        return (online, player);
      }

      final songs = [
        for (var i = 0; i < 20; i++) song('$i', source: 'soundcloud'),
      ];
      var (online, player) = await launch();
      player.prepareSongs(songs);
      await settle();
      expect(online.prepared, [for (var i = 0; i < 15; i++) '$i']);
      expect(online.most, 3);

      await player.playTracks([songs[4]]);
      expect(loaded().last, 'load ready-4');
      expect(online.resolved, isEmpty);
      player.prepareSongs(songs);
      await settle();
      expect(online.prepared, hasLength(15));
      await Future<void>.delayed(const Duration(milliseconds: 1100));

      (online, player) = await launch();
      await player.playTracks([songs[7]]);
      expect(loaded().last, 'load ready-7');
      expect(online.resolved, isEmpty);

      // Until its address is outdated.
      final found = player.streams[songs[7].id]!;
      player.streams[songs[7].id] = (
        track: found.track,
        uri: found.uri,
        until: DateTime.now(),
      );
      await player.playTracks([songs[7]]);
      expect(loaded().last, 'load 7');
    });

    test('an address that is no good any more is looked up again', () async {
      final online = CountingProvider();
      final player = await inBrowser(online);
      final dead = song('dead', source: 'soundcloud');
      player.prepareSongs([dead]);
      await settle();
      await player.playTracks([dead]);
      expect(loaded(), ['load ready-dead', 'load dead']);
      expect(player.player.playing, isTrue);

      // The same if it breaks off later, once. The lock screen keeps the song.
      final states = <AudioProcessingState>[];
      player.playbackState.skip(1).listen((s) => states.add(s.processingState));
      platform.engine.fail();
      await settle();
      final loads = loaded().length;
      expect(loads, greaterThan(2));
      expect(loaded().last, 'load dead');
      expect(player.player.playing, isTrue);
      expect(player.track?.title, 'dead');
      expect(states, isNot(contains(AudioProcessingState.idle)));
      platform.engine.fail();
      await settle();
      expect(loaded(), hasLength(loads));
    });

    test('a song that no source has is not looked up all the time', () async {
      final youTube = SlowProvider('invidious_piped');
      final player = await inBrowser(youTube);
      var searches = 0;
      player.findElsewhere = (_) async {
        searches++;
        return null;
      };
      final rare = song('rare', source: 'invidious_piped');
      player.prepareSongs([rare]);
      await settle();
      youTube.lookups['rare']!.completeError(const ProviderException('no'));
      await settle();
      expect(searches, 1);
      player.prepareSongs([rare]);
      await settle();
      expect(searches, 1);
      // A tap still tries.
      youTube.lookups['rare'] = Completer()..complete();
      await player.playTracks([rare]);
      expect(player.track?.title, 'rare');
      expect(player.player.playing, isTrue);
    });

    test('a replacement found ahead is what plays', () async {
      final youTube = SlowProvider('invidious_piped');
      final player = await inBrowser(youTube);
      player.findElsewhere = (_) async => song('other');
      provider.lookups['other'] = Completer()..complete();
      final gone = song('gone', source: 'invidious_piped');
      player.prepareSongs([gone]);
      await settle();
      youTube.lookups['gone']!.completeError(const ProviderException('no'));
      await settle();
      youTube.lookups.remove('gone');
      await player.playTracks([gone]);
      expect(player.track?.title, 'other');
      expect(player.player.playing, isTrue);

      // Nor is it searched for again once its address is outdated.
      final found = player.streams[gone.id]!;
      player.streams[gone.id] = (
        track: found.track,
        uri: found.uri,
        until: DateTime.now(),
      );
      player.findElsewhere = (_) => fail('searched again');
      await player.playTracks([gone]);
      expect(player.track?.title, 'other');
      expect(youTube.lookups, isEmpty);
    });
  });

  test(
    'the lock screen follows when the engine goes to the next song',
    () async {
      for (final name in ['a', 'b']) {
        provider.lookups[name] = Completer()..complete();
      }
      await player.playTracks([song('a'), song('b')], index: 0);
      await settle();
      expect(player.mediaItem.value?.title, 'a');
      // As the engine reports it when a song ends.
      await player.player.seek(Duration.zero, index: 1);
      await settle();
      expect(player.mediaItem.value?.title, 'b');
      expect(player.mediaItem.value?.duration, const Duration(minutes: 3));
      final state = player.playbackState.value;
      expect(state.playing, isTrue);
      expect(state.queueIndex, 1);
      expect(state.updatePosition, lessThan(const Duration(seconds: 1)));
    },
  );
}
