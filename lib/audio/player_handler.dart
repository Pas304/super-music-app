import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:audio_service/audio_service.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding;
import 'package:http/http.dart' as http;
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart'
    show JustAudioPlatform;
import 'package:path/path.dart' as p;

import '../core/database.dart';
import '../core/models.dart';
import '../providers/music_provider.dart';
import '../providers/soundcloud_provider.dart';
import 'equalizer.dart';
import 'lazy_audio_source.dart';
import 'segmented_audio.dart';
import 'stream_cache.dart';
import 'web_player_stub.dart' if (dart.library.js_interop) 'web_player.dart';

/// Owns the player and mirrors its state to the OS media controls.
class PlayerHandler extends BaseAudioHandler with SeekHandler {
  PlayerHandler(
    this._providers,
    this._db, {
    required this.cacheDir,
    required this.artUri,
    this.browser = kIsWeb,
  }) {
    player.playbackEventStream.listen((_) => _broadcast(), onError: (_) {});
    player.playingStream.listen((_) => _broadcast());
    starting.addListener(_broadcast);
    wanted.addListener(_broadcast);
    player.errorStream.listen((e) {
      // Reported by playTracks if no other source has the song either.
      if (_starting) return;
      // Its address has expired since it was looked up, perhaps during a pause.
      if (_loadedTrack case final song?
          when browser && song.providerId != 'local' && song.id != _retried) {
        _retried = song.id;
        streams.remove(song.id);
        final playing = _wanted;
        _restart(at: player.position);
        _wanted = playing;
        return;
      }
      final message = e.message ?? 'Playback failed';
      // Online tracks go through a local proxy, whose address says nothing.
      _errors.add(
        message.contains('//127.0.0.1')
            ? 'That song is unavailable right now'
            : message,
      );
    });
    player.playingStream.listen((_) => _lookUpLate());
    player.sequenceStateStream.listen((_) {
      _show();
      _lookUpLate();
    });
    player.playbackEventStream.listen((event) {
      // From one event, as the length of the source before it lingers elsewhere.
      final source = player.sequence.elementAtOrNull(event.currentIndex ?? 0);
      if (_starting ||
          source == null ||
          event.processingState != ProcessingState.ready ||
          _isSilence(source)) {
        return;
      }
      final song = source.tag as Track;
      // Loading it anew measures it for certain, and refuses it if need be.
      if (_isWrong(song, event.duration)) _restart();
    }, onError: (_) {});
    trackStream.listen((track) {
      if (track?.id != _retried) _retried = null;
      mediaItem.add(track == null ? null : _item(track));
      if (track != null) unawaited(_db.touchCachedTrack(track.id));
    });
    player.currentIndexStream.listen((index) {
      unawaited(_extend());
      if (index == null || _starting) return;
      _prepareNext();
    });
    // Whatever plays becomes available offline. Waiting until it has buffered
    // keeps the save from competing with playback for a slow server.
    player.bufferedPositionStream.listen((buffered) {
      final current = _loadedTrack;
      final duration = player.duration;
      if (kIsWeb ||
          dataSaver ||
          _isSilence(_current) ||
          current == null ||
          current.id == _autoSaved ||
          duration == null) {
        return;
      }
      if (duration > Duration.zero &&
          buffered >= duration - const Duration(seconds: 2)) {
        _autoSaved = current.id;
        unawaited(download(current, quiet: true));
      }
    });
  }

  final ProviderRegistry _providers;
  final MusicDatabase _db;
  final String cacheDir;
  final Uri? Function(Track track) artUri;

  /// Whether to play the way browsers need it; set by tests only.
  final bool browser;
  final player = AudioPlayer();
  late final streams = StreamCache(_db);

  /// The song that was started over after an error.
  String? _retried;
  final _errors = StreamController<String>.broadcast();
  final _cached = StreamController<Track?>.broadcast();

  /// Ids of tracks being saved for offline use.
  final downloading = ValueNotifier(const <String>{});
  Future<void> _downloads = Future.value();
  int _cacheLimit = defaultCacheLimit;
  int _request = 0;
  String? _autoSaved;

  /// Fetches every song once at most. The player asks for the next song while
  /// this one plays: that request becomes a download, played from disk. A song
  /// that was picked by hand streams right away and is not saved.
  bool dataSaver = false;
  Future<List<Track>> Function()? _more;

  /// The playlist, album or mix that the queue is from.
  String? from;
  bool _extending = false;

  /// What was picked last. It is not in the player while its address is looked
  /// up.
  ({List<Track> tracks, int index, Future<List<Track>> Function()? more})?
  _picked;
  bool get _outsideQueue => _starting || _resumeAt != null;

  /// Where the song from the last visit goes on. Not loaded until then: a page
  /// may only start one after a tap.
  Duration? _resumeAt;

  /// Whether the song is only shown: it was played in the last visit.
  bool get isRestored => _resumeAt != null;

  static const _sessionLength = 100;

  /// What [restore] needs to go on from here, or null if nothing plays.
  Map<String, Object?>? get session {
    final song = track;
    if (song == null) return null;
    final tracks = _outsideQueue
        ? _picked!.tracks
        : [for (final source in player.sequence) source.tag as Track];
    final index = _outsideQueue ? _picked!.index : player.currentIndex ?? 0;
    // shortcut: an endless queue ends after these, save where it came from to
    // go on with it.
    return {
      'tracks': [
        for (final track in tracks.skip(index).take(_sessionLength))
          track.toRow(),
      ],
      'position_ms': (_resumeAt ?? position).inMilliseconds,
      'from': from,
    };
  }

  /// Shows the song of a [session], paused, unless something plays already.
  void restore(Map session) {
    if (_picked != null) return;
    final tracks = [
      for (final row in session['tracks'] as List)
        Track.fromRow((row as Map).cast()),
    ];
    if (tracks.isEmpty) return;
    from = session['from'] as String?;
    _picked = (tracks: tracks, index: 0, more: null);
    _resumeAt = Duration(milliseconds: session['position_ms'] as int);
    _show();
  }

  /// Whether to play once loaded; a pause in the meantime takes it back.
  final wanted = ValueNotifier(false);
  bool get _wanted => wanted.value;
  set _wanted(bool value) => wanted.value = value;

  /// Plays the song [step] places from the picked one, if there is one.
  bool _playBeside(int step, {bool unasked = false}) {
    final (:tracks, :index, :more) = _picked!;
    final next = index + step;
    if (next < 0 || next >= tracks.length) return false;
    unawaited(
      playTracks(tracks, index: next, more: more, from: from, unasked: unasked),
    );
    return true;
  }

  /// Plays a song that is in the queue already.
  Future<void> playAt(int index) async {
    _dropPending();
    await player.seek(Duration.zero, index: index);
    await play();
  }

  /// Keeps a song that is still being looked up from starting later.
  void _dropPending() {
    if (!_starting) return;
    _loaded = ++_request;
    _starting = false;
    _show();
  }

  /// Finds a song that does not play on another source, and keeps that one.
  Future<Track?> Function(Track track)? findElsewhere;

  /// The same without keeping it.
  Future<Track?> Function(Track track)? findAhead;

  static const _ahead = 15;
  static const _workers = 3;
  final _finding = <String, Future<FoundStream>>{};
  var _toPrepare = <Track>[];
  int _working = 0;

  /// Finds out how to play the first of [tracks], so that they start at once
  /// when tapped. Takes the place of what an earlier call has not come to.
  void prepareSongs(Iterable<Track> tracks) {
    _toPrepare = tracks.take(_ahead).toList();
    while (_working < _workers && _working < _toPrepare.length) {
      unawaited(_work());
    }
  }

  void _prepareNext() {
    final next = (player.currentIndex ?? 0) + 1;
    prepareSongs([
      for (final source in player.sequence.skip(next).take(_workers))
        source.tag as Track,
      ..._toPrepare,
    ]);
  }

  Future<void> _work() async {
    _working++;
    while (_toPrepare.isNotEmpty) {
      final track = _toPrepare.removeAt(0);
      if (track.providerId == 'local' || !_queueable(track)) continue;
      if (streams[track.id] != null || _failed.contains(track.id)) continue;
      try {
        if (!browser && await _cachedFile(track) != null) continue;
        await _find(track);
      } catch (_) {
        // The tap tries again, and says why it fails.
      }
    }
    _working--;
  }

  /// YouTube songs that no source had, so that the servers are not asked for
  /// them all the time. A tap still does.
  final _failed = <String>{};

  Future<FoundStream> _find(Track track) => _finding[track.id] ??= () async {
    try {
      final found = await _lookUp(track);
      _failed.remove(track.id);
      return streams[track.id] = found;
    } catch (_) {
      if (_isLate(track)) _failed.add(track.id);
      rethrow;
    } finally {
      _finding.remove(track.id)?.ignore();
    }
  }();

  Future<FoundStream> _lookUp(Track track) async {
    if (streams.replacement(track.id) case final other?) {
      try {
        return await _address(other);
      } catch (_) {
        streams.remove(track.id);
      }
    }
    if (!_isLate(track)) return _address(track);
    try {
      return await _address(track);
    } catch (_) {
      final other = await (findAhead ?? findElsewhere)
          ?.call(track)
          .timeout(const Duration(seconds: 12));
      if (other == null) rethrow;
      return streams[other.id] = await _address(other);
    }
  }

  Future<FoundStream> _address(Track track) async {
    final provider = _providers[track.providerId];
    var (uri, lasts) = provider is PreparingProvider
        ? await (provider as PreparingProvider).prepare(track)
        : (await provider.resolve(track), const Duration(minutes: 4));
    if (!browser && await LazyAudioSource.open(uri)) {
      lasts = const Duration(hours: 1);
    }
    return (track: track, uri: uri, until: DateTime.now().add(lasts));
  }

  /// While the address of the picked song is looked up.
  final starting = ValueNotifier(false);
  bool get _starting => starting.value;
  set _starting(bool value) => starting.value = value;

  /// Songs that turned out to be a clip here.
  final _refused = <String>{};

  /// The request whose queue is in the player; behind [_request] while loading.
  int _loaded = 0;

  static const defaultCacheLimit = 2 * 1024 * 1024 * 1024;

  Stream<String> get errors => _errors.stream;

  /// Emits a track once it is available offline, or null when any were removed.
  Stream<Track?> get cached => _cached.stream;

  IndexedAudioSource? get _current => player.sequenceState.currentSource;
  Track? get _loadedTrack => _current?.tag as Track?;

  /// The song to show: the picked one from the tap on, not once it is loaded.
  Track? get track => _shown;
  Track? _shown;
  final _tracks = StreamController<Track?>.broadcast();
  Stream<Track?> get trackStream => _tracks.stream;

  void _show() {
    final song = _outsideQueue ? _picked!.tracks[_picked!.index] : _loadedTrack;
    final same = song?.id == _shown?.id;
    _shown = song;
    if (!same) _tracks.add(song);
  }

  /// Whether the player holds the shown song, rather than the one before it or
  /// the silence that waits in its place.
  bool get isLoaded => !_outsideQueue && !_isSilence(_current);
  Duration get position =>
      isLoaded ? player.position : _resumeAt ?? Duration.zero;
  Duration? get duration =>
      (isLoaded ? player.duration : null) ?? track?.duration;

  /// Whether the queue is endless.
  bool get isRadio => _more != null;

  bool _queueable(Track track) => _providers.has(track.providerId);

  /// Browsers want every address up front, but those from YouTube expire. Often
  /// there is none, and then another source has to be asked before the engine
  /// skips the song. So it waits in the queue as [_silence] until it is next.
  bool _isLate(Track track) =>
      (browser || looksUpLate) && track.providerId == 'invidious_piped';

  /// Longer than a lookup takes. An iPhone only lets a locked page go on while
  /// something plays.
  static final _silence = webFile('silence.wav');
  static bool _isSilence(AudioSource? source) =>
      source is UriAudioSource && source.uri == _silence;
  AudioSource? _lookedUp;

  static const _wrongLength = 'only a version of another length is available';

  /// The user's own files may play whatever their tags say.
  static bool _isWrong(Track track, Duration? length) =>
      track.providerId != 'local' && isWrongLength(track.duration, length);

  /// To be called when the app goes out of view.
  void lookAhead() => _lookUpLate();

  /// Gives the next song its address, or starts over at the current one if it
  /// still has none.
  void _lookUpLate() {
    if (_starting || _shuffling) return;
    if (_isSilence(_current)) {
      if (player.playing) _restart();
      return;
    }
    final next = player.nextIndex;
    if (next == null || next >= player.sequence.length) return;
    final source = player.sequence[next];
    if (!_isSilence(source)) return;
    // A locked phone skips it, so the next one that plays can load already.
    if (_locked &&
        _failed.contains((source.tag as Track).id) &&
        player.sequence
            .skip(next + 1)
            .any((source) => !_failed.contains((source.tag as Track).id))) {
      unawaited(player.removeAudioSourceAt(next));
      return;
    }
    if (identical(source, _lookedUp)) return;
    _lookedUp = source;
    unawaited(_replace(source, _request));
  }

  Future<void> _replace(IndexedAudioSource source, int request) async {
    try {
      final track = source.tag as Track;
      // Now rather than at its turn, which would start with a pause.
      final playable = (streams[track.id] ?? await _find(track)).track;
      final found = await _source(playable, selected: true);
      if (request != _request) return;
      final index = player.sequence.indexOf(source);
      if (index < 0 || index == player.currentIndex) return;
      await player.insertAudioSources(index, [found]);
      // The queue may have changed meanwhile.
      final old = player.sequence.indexOf(source);
      if (old >= 0) await player.removeAudioSourceAt(old);
    } catch (_) {
      // Its turn is another try, unless the phone is locked.
      if (_locked) _lookUpLate();
    }
  }

  void _restart({Duration? at}) => unawaited(
    playTracks(
      [for (final source in player.sequence) source.tag as Track],
      index: player.currentIndex,
      more: _more,
      from: from,
      at: at,
      unasked: true,
    ),
  );

  Future<Track?> _elsewhere(Track track) async =>
      findElsewhere?.call(track).timeout(const Duration(seconds: 12));

  /// Whether the page is on a phone in the pocket, which lets it fetch little.
  static bool get _locked =>
      (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.android) &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.hidden;

  /// How long the sources have to answer, and how long a song may take from the
  /// tap until it plays.
  static const _answerTime = Duration(seconds: 5);
  static const _startTime = Duration(milliseconds: 7500);

  /// Asks YouTube's servers and the other sources for [track] at once. The
  /// first future is of the one that has it first, the second of the other one;
  /// null stands for a source without it.
  List<Future<Track?>> _race(Track track, void Function(Object) onError) {
    Future<Track?> address(Future<Track?> song) async {
      final found = await song;
      if (found == null) return null;
      final ready = await _address(found);
      return (streams[found.id] = ready).track;
    }

    final places = [Completer<Track?>(), Completer<Track?>()];
    var next = 0;
    final racers = [
      address(Future.value(track)).onError<Object>((error, _) {
        onError(error);
        return null;
      }),
      // Not kept in the library: the servers may only be slower this time.
      address(Future(() => (findAhead ?? findElsewhere)?.call(track)))
          .onError<Object>((_, _) => null),
    ];
    unawaited(
      Future.wait([
        for (final racer in racers)
          racer.timeout(_answerTime, onTimeout: () => null).then((found) {
            if (found != null) places[next++].complete(found);
          }),
      ]).then((_) {
        for (final place in places.skip(next)) {
          place.complete(null);
        }
      }),
    );
    return [for (final place in places) place.future];
  }

  /// Starts at [index], or at the first song that can play here. With [more],
  /// the queue never ends: it is asked for songs near the end. The first song
  /// starts [at] a position. If nobody asked for it by hand and it does not
  /// play, the music goes on with the next one.
  Future<void> playTracks(
    List<Track> tracks, {
    int? index,
    Future<List<Track>> Function()? more,
    String? from,
    Duration? at,
    bool unasked = false,
  }) async {
    final request = ++_request;
    _resumeAt = null;
    this.from = from;
    if (index == null) {
      index = tracks.indexWhere(_queueable);
      if (index < 0) index = 0;
    }
    final selected = tracks[index];
    _picked = (tracks: tracks, index: index, more: more);
    _starting = _wanted = true;
    final until = DateTime.now().add(_startTime);
    _show();
    // The old song stops at the tap, not when the new one is ready.
    // Waits either way: this may be called from within an event of the player.
    await (_isSilence(_current) ? Future<void>.value() : player.pause());
    if (request != _request) return;
    // Not twice, if it is being prepared right now.
    final known =
        streams[selected.id] ??
        await _finding[selected.id]
            ?.then<FoundStream?>((found) => found, onError: (_) => null)
            .timeout(const Duration(seconds: 1), onTimeout: () => null);
    if (request != _request) return;
    final other = streams.replacement(selected.id);
    Object? problem;
    late final race = _race(selected, (error) => problem ??= error);
    final attempts = _isLate(selected) && known == null
        ? [() => race.first, () => race.last]
        : [() async => selected, () => _elsewhere(selected)];
    final order = [
      if (other != null) () async => other,
      ...(_queueable(selected) ? attempts : attempts.reversed),
    ];
    try {
      for (final attempt in order) {
        try {
          final track = await attempt().timeout(
            until.difference(DateTime.now()),
          );
          if (request != _request) return;
          if (track == null) continue;
          final queue = [...tracks]..[index] = track;
          try {
            await _start(request, queue, index, more, at, until);
          } on PlayerException {
            final provider = _providers[track.providerId];
            if (provider is SoundCloudProvider && provider.playsHls) {
              provider.playsHls = false;
            } else if (known?.uri == null) {
              rethrow;
            }
            // What was found ahead is no good any more: once more from scratch.
            streams.remove(track.id);
            if (request != _request) return;
            await _start(request, queue, index, more, at, until);
          }
          // Next time at once, if the song's own source does not answer still.
          if (_isLate(selected) && track != selected) {
            if (streams[track.id] case final found?) {
              streams[selected.id] = found;
            }
          }
          _failed.remove(selected.id);
          return;
        } on PlayerInterruptedException {
          return; // A newer request took over.
        } catch (error) {
          // The song's own failure says more than that of a replacement.
          problem ??= error;
          streams.remove(selected.id);
        }
        if (request != _request) return;
        if (DateTime.now().isAfter(until)) break;
      }
    } finally {
      if (request == _request) {
        _starting = false;
        if (_loaded == request) _show();
      }
    }
    _show();
    final reason = switch (problem) {
      TimeoutException() => 'its source takes too long to answer',
      null || PlayerException() => 'it is unavailable right now',
      final other => other,
    };
    _errors.add('Could not play ${selected.title}: $reason');
    // Not for ever: the phone may be offline.
    if (unasked && _wanted && _skipped++ < 5) _playBeside(1, unasked: true);
  }

  /// Songs in a row that did not play.
  int _skipped = 0;

  Future<void> _start(
    int request,
    List<Track> tracks,
    int index,
    Future<List<Track>> Function()? more,
    Duration? at,
    DateTime until,
  ) async {
    final selected = tracks[index];
    // The chosen track must resolve; other unavailable ones just drop out.
    final sources = await Future.wait([
      for (final track in tracks)
        if (identical(track, selected))
          _source(track, selected: true)
        else if (_queueable(track))
          _source(track).then<AudioSource?>((s) => s, onError: (_) => null),
    ]).timeout(until.difference(DateTime.now()));
    if (request != _request) return;
    _more = more;
    final length = await _load(
      sources.nonNulls.toList(),
      sources.take(tracks.take(index).where(_queueable).length).nonNulls.length,
      at,
      until,
    );
    if (request != _request) return;
    if (_isWrong(selected, length)) {
      _refused.add(selected.id);
      throw const ProviderException(_wrongLength);
    }
    _loaded = request;
    _skipped = 0;
    if (_wanted) unawaited(player.play());
    unawaited(_extend());
    _prepareNext();
  }

  /// Puts [tracks] last in the queue, or right after the current song.
  Future<void> addToQueue(List<Track> tracks, {bool next = false}) async {
    if (tracks.isEmpty) return;
    // A queue that is still loading replaces the one in the player.
    while (_starting) {
      final started = Completer<void>();
      void done() {
        starting.removeListener(done);
        started.complete();
      }

      starting.addListener(done);
      await started.future;
    }
    if (isRestored) {
      final (tracks: queue, :index, :more) = _picked!;
      _picked = (
        tracks: [...queue]..insertAll(next ? index + 1 : queue.length, tracks),
        index: index,
        more: more,
      );
      return;
    }
    if (player.sequence.isEmpty) return playTracks(tracks);
    try {
      final playable = tracks.where(_queueable);
      final sources = await Future.wait(
        (playable.isEmpty ? tracks : playable).map(_source),
      );
      final ended = player.processingState == ProcessingState.completed;
      final index = next
          ? (player.currentIndex ?? 0) + 1
          : player.sequence.length;
      await player.insertAudioSources(index, sources);
      if (!ended) return;
      await player.seek(Duration.zero, index: index);
      unawaited(play());
    } catch (error) {
      _errors.add('Could not queue ${tracks.first.title}: $error');
    }
  }

  bool _shuffling = false;

  /// Shuffles what comes after the current song.
  Future<void> shuffleNext() async {
    if (_shuffling) return;
    if (_outsideQueue) {
      final (:tracks, :index, :more) = _picked!;
      final rest = tracks.skip(index + 1).toList()..shuffle();
      final order = [...tracks.take(index + 1), ...rest];
      if (_starting) {
        return playTracks(order, index: index, more: more, from: from);
      }
      _picked = (tracks: order, index: index, more: more);
      return;
    }
    _shuffling = true;
    final request = _request;
    final random = Random();
    try {
      // Every move changes the queue, so it is looked at anew each time.
      for (
        var i = (player.currentIndex ?? 0) + 1;
        i < player.sequence.length - 1 && request == _request;
        i++
      ) {
        if (i <= (player.currentIndex ?? 0)) continue;
        final pick = i + random.nextInt(player.sequence.length - i);
        if (pick != i) await player.moveAudioSource(pick, i);
      }
    } finally {
      _shuffling = false;
      _lookUpLate();
    }
  }

  /// Takes the songs that [refused] picks out of an endless queue.
  Future<void> dropFromRadio(bool Function(Track track) refused) async {
    if (!isRadio) return;
    final current = player.currentIndex ?? 0;
    for (var i = player.sequence.length - 1; i > current; i--) {
      if (refused(player.sequence[i].tag as Track)) {
        await player.removeAudioSourceAt(i);
      }
    }
    if (_loadedTrack case final playing? when refused(playing)) {
      await skipToNext();
    }
  }

  Future<void> _extend() async {
    final more = _more;
    final index = player.currentIndex;
    if (more == null || _extending || index == null) return;
    if (_loaded != _request) return;
    if (index < player.sequence.length - 3) return;
    _extending = true;
    final request = _request;
    try {
      for (final track in await more()) {
        if (!_queueable(track)) continue;
        final source = await _source(track);
        if (request != _request) return;
        // One at a time: the media_kit bridge misplaces songs added together.
        await player.addAudioSources([source]);
      }
    } catch (_) {
      // Offline, perhaps. The next song change tries again.
    } finally {
      _extending = false;
    }
  }

  /// The media_kit bridge never completes a load that fails, so watch for the
  /// error as well.
  Future<Duration?> _load(
    List<AudioSource> sources,
    int index,
    Duration? at,
    DateTime until,
  ) {
    final failed = Completer<Duration?>();
    final errors = player.errorStream.listen((e) {
      if (!failed.isCompleted) failed.completeError(e);
    });
    return Future.any([
      player.setAudioSources(sources, initialIndex: index, initialPosition: at),
      failed.future,
    ]).timeout(until.difference(DateTime.now())).whenComplete(errors.cancel);
  }

  /// The rest of an online queue resolves only when its turn comes: stream links
  /// expire, and free services should not get a request per queued track.
  Future<AudioSource> _source(Track track, {bool selected = false}) async {
    if (selected && _refused.contains(track.id)) {
      throw const ProviderException(_wrongLength);
    }
    // Browsers save no files, and asking once per song of a queue takes long.
    final file = browser ? null : await _cachedFile(track);
    if (file != null) return AudioSource.uri(file.uri, tag: track);
    if (_isLate(track) && !selected) {
      return AudioSource.uri(_silence, tag: track);
    }
    final provider = _providers[track.providerId];
    // Browsers have no local proxy to look an address up late.
    if (browser || track.providerId == 'local') {
      final uri =
          (selected ? streams[track.id]?.uri : null) ??
          await provider.resolve(track);
      // Safari takes YouTube's files for twice as long as they are, and would
      // play silence after the song. The provider has checked the real length.
      return _isLate(track) && track.duration != null
          ? ClippingAudioSource(
              child: ProgressiveAudioSource(uri),
              end: track.duration,
              tag: track,
            )
          : AudioSource.uri(uri, tag: track);
    }
    Future<Uri> address() async =>
        streams[track.id]?.uri ?? await provider.resolve(track);
    var asked = selected;
    return LazyAudioSource(
      () {
        // Again, so what is known does not work.
        if (asked) streams.remove(track.id);
        asked = true;
        return address();
      },
      // Looked up now, so a failure can be reported with its reason.
      uri: selected ? await address() : null,
      saved: () => _fetchAhead(track),
      tag: track,
    );
  }

  Future<File?> _fetchAhead(Track track) async {
    if (dataSaver && track.id != _loadedTrack?.id) {
      // The player gives up on a silent source after 30 seconds.
      await download(
        track,
        quiet: true,
      ).timeout(const Duration(seconds: 20), onTimeout: () {});
    }
    return _cachedFile(track);
  }

  Future<File?> _cachedFile(Track track) async {
    final name = await _db.cachedFile(track.id);
    if (name == null) return null;
    final file = File(p.join(cacheDir, name));
    return await file.exists() ? file : null;
  }

  /// Saves an online track for offline use. Separate from playback because
  /// just_audio's LockCachingAudioSource cannot finish its file on Windows.
  Future<void> download(Track track, {bool quiet = false}) async {
    if (track.providerId == 'local') return;
    if (await _cachedFile(track) != null) return _db.touchCachedTrack(track.id);
    if (downloading.value.contains(track.id)) return;
    downloading.value = {...downloading.value, track.id};
    // One at a time, so the space check below cannot be raced.
    final job = _downloads.then((_) => _download(track));
    _downloads = job.catchError((_) {});
    try {
      await job;
      _cached.add(track);
    } catch (error) {
      if (!quiet) _errors.add('Could not download ${track.title}: $error');
    } finally {
      downloading.value = {...downloading.value}..remove(track.id);
    }
  }

  Future<void> _download(Track track) async {
    final uri = await _providers[track.providerId].resolve(track);
    final name = sha1.convert(utf8.encode(track.id)).toString();
    final part = File(p.join(cacheDir, '$name.part'));
    final client = http.Client();
    try {
      final response = await client
          .send(http.Request('GET', uri)..headers['User-Agent'] = userAgent)
          .timeout(const Duration(seconds: 30));
      final type = (response.headers['content-type'] ?? '').toLowerCase();
      if (response.statusCode != 200 || type.startsWith('text/')) {
        throw const ProviderException('the source did not send an audio file');
      }
      var audio = response.stream as Stream<List<int>>;
      var length = response.contentLength ?? 0;
      if (type.contains('mpegurl')) {
        final pieces = await SegmentedAudio.open(
          client,
          uri,
          await response.stream.bytesToString(),
        );
        length = pieces.length;
        audio = await pieces.read(0, length);
      }
      await _trimCache(reserve: length);
      var bytes = 0;
      final sink = part.openWrite();
      try {
        await sink.addStream(
          audio.timeout(const Duration(seconds: 30)).map((chunk) {
            bytes += chunk.length;
            if (bytes > _cacheLimit) throw _tooLarge;
            return chunk;
          }),
        );
      } finally {
        await sink.close();
      }
      await part.rename(p.join(cacheDir, name));
      await _db.addCachedTrack(track, name, bytes);
      await _trimCache();
    } finally {
      client.close();
      if (await part.exists()) await part.delete();
    }
  }

  static const _tooLarge = ProviderException(
    'it is larger than the cache limit',
  );

  /// Applies a new limit in bytes, removing the least recently played at once.
  Future<void> setCacheLimit(int bytes) async {
    _cacheLimit = bytes;
    await _trimCache();
  }

  Future<void> _trimCache({int reserve = 0}) async {
    if (reserve > _cacheLimit) throw _tooLarge;
    final entries = await _db.cachedTracks();
    var total = entries.fold(reserve, (sum, e) => sum + e.bytes);
    var removed = false;
    for (final entry in entries) {
      if (total <= _cacheLimit) break;
      if (entry.trackId == _loadedTrack?.id) continue;
      if (await _deleteCached(entry.trackId, entry.file)) {
        total -= entry.bytes;
        removed = true;
      }
    }
    if (removed) _cached.add(null);
  }

  Future<void> removeDownload(Track track) async {
    final name = await _db.cachedFile(track.id);
    if (name == null) return;
    if (await _deleteCached(track.id, name)) {
      _cached.add(null);
    } else {
      _errors.add('${track.title} is in use; try again after it stops playing');
    }
  }

  /// False if the file is still open, in which case it stays listed.
  Future<bool> _deleteCached(String trackId, String name) async {
    final file = File(p.join(cacheDir, name));
    try {
      if (await file.exists()) await file.delete();
    } on FileSystemException {
      return false;
    }
    await _db.removeCachedTrack(trackId);
    return true;
  }

  Future<void> setEqualizer(List<double> gains) async {
    if (JustAudioPlatform.instance case final JustAudioMediaKit engine) {
      await engine.setMpvProperty('replaygain-fallback', '${eqPreamp(gains)}');
      await engine.setMpvProperty('af', eqFilter(gains));
    }
  }

  @override
  Future<void> play() async {
    _wanted = true;
    if (_resumeAt case final at?) {
      return playTracks(_picked!.tracks, index: 0, from: from, at: at);
    }
    // Until then the player still holds the song before it.
    if (!_starting) await player.play();
  }

  @override
  Future<void> pause() {
    _wanted = false;
    return player.pause();
  }

  @override
  Future<void> seek(Duration position) => player.seek(position);
  @override
  Future<void> skipToNext() async {
    if (!_outsideQueue) return player.seekToNext();
    if (_playBeside(1)) return;
    await pause();
  }

  @override
  Future<void> skipToPrevious() async {
    if (_outsideQueue) {
      if (!_playBeside(-1)) _playBeside(0);
    } else if (player.position > const Duration(seconds: 3)) {
      await player.seek(Duration.zero);
    } else {
      await player.seekToPrevious();
    }
  }

  @override
  Future<void> stop() async {
    _dropPending();
    await player.stop();
    await super.stop();
  }

  MediaItem _item(Track track) => MediaItem(
    id: track.id,
    title: track.title,
    artist: track.artist,
    album: track.album,
    // The player's, as the lock screen shows a wrong one as a wrong position.
    duration: duration ?? track.duration,
    artUri: artUri(track),
  );

  /// To be called when the app is back in view: brings the lock screen up to
  /// date, and shows a song as paused that the phone has paused meanwhile, as
  /// for a call.
  void refresh() {
    if (player.playing &&
        player.processingState == ProcessingState.ready &&
        isSilenced()) {
      unawaited(pause());
    }
    _broadcast();
  }

  void _broadcast() {
    // From the tap on, the lock screen is about the picked song too.
    final playing = _starting ? _wanted : player.playing;
    // The length and the official cover may only be known later.
    final item = mediaItem.value;
    if (track case final song? when song.id == item?.id) {
      final now = _item(song);
      if (now.duration != item!.duration || now.artUri != item.artUri) {
        mediaItem.add(now);
      }
    }
    playbackState.add(
      PlaybackState(
        controls: [
          MediaControl.skipToPrevious,
          playing ? MediaControl.pause : MediaControl.play,
          MediaControl.skipToNext,
          // An iPhone shows these in place of the buttons for the previous and
          // the next song.
          if (defaultTargetPlatform != TargetPlatform.iOS) ...[
            MediaControl.rewind,
            MediaControl.fastForward,
          ],
        ],
        systemActions: const {MediaAction.seek},
        processingState: switch (player.processingState) {
          _ when _starting => AudioProcessingState.loading,
          // As after an error. "Idle" would empty the lock screen for good, even
          // though the song starts over.
          ProcessingState.idle when _loadedTrack != null =>
            AudioProcessingState.loading,
          ProcessingState.idle => AudioProcessingState.idle,
          ProcessingState.loading => AudioProcessingState.loading,
          ProcessingState.buffering => AudioProcessingState.buffering,
          ProcessingState.ready => AudioProcessingState.ready,
          ProcessingState.completed => AudioProcessingState.completed,
        },
        playing: playing,
        updatePosition: position,
        bufferedPosition: player.bufferedPosition,
        speed: player.speed,
        queueIndex: player.currentIndex,
      ),
    );
  }
}
