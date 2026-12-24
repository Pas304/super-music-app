import 'dart:async';
import 'dart:convert';
import 'dart:io';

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
import '../ui/youtube_stub.dart'
    if (dart.library.js_interop) '../ui/youtube_web.dart';
import 'equalizer.dart';
import 'lazy_audio_source.dart';
import 'segmented_audio.dart';

/// Owns the player and mirrors its state to the OS media controls.
class PlayerHandler extends BaseAudioHandler with SeekHandler {
  PlayerHandler(
    this._providers,
    this._db, {
    required this.cacheDir,
    required this.artUri,
  }) {
    player.playbackEventStream.listen((_) => _broadcast(), onError: (_) {});
    player.playingStream.listen((_) => _broadcast());
    player.errorStream.listen((e) {
      // Reported by playTracks if no other source has the song either.
      if (_starting || video.value != null) return;
      // Its address has expired since it was looked up.
      if (track case final song?
          when _isLate(song) && player.position == Duration.zero) {
        return _restart();
      }
      final message = e.message ?? 'Playback failed';
      // Online tracks go through a local proxy, whose address says nothing.
      _errors.add(
        message.contains('//127.0.0.1')
            ? 'That song is unavailable right now'
            : message,
      );
    });
    video.addListener(() {
      // Not left to the page, which a hidden browser tab does not redraw.
      if (video.value == null) stopYouTube();
    });
    player.playingStream.listen((playing) {
      if (playing) video.value = null;
      _lookUpLate();
    });
    player.sequenceStateStream.listen((_) => _lookUpLate());
    trackStream.listen((track) {
      mediaItem.add(track == null ? null : _item(track));
      if (track != null) unawaited(_db.touchCachedTrack(track.id));
    });
    player.currentIndexStream.listen((_) => unawaited(_extend()));
    // Whatever plays becomes available offline. Waiting until it has buffered
    // keeps the save from competing with playback for a slow server.
    player.bufferedPositionStream.listen((buffered) {
      final current = track;
      final duration = player.duration;
      if (kIsWeb ||
          dataSaver ||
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
  final player = AudioPlayer();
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
  bool _extending = false;

  /// The song that YouTube's own player shows, in browsers only.
  final video = ValueNotifier<Track?>(null);

  void videoEnded({bool failed = false}) {
    if (failed) {
      _errors.add('YouTube does not let ${video.value?.title} play here');
    }
    video.value = null;
    _playBeside(1);
  }

  /// What was picked last. It is not in the player while its address is looked
  /// up, or while its video shows.
  ({List<Track> tracks, int index, Future<List<Track>> Function()? more})?
  _picked;
  bool get _outsideQueue => _starting || video.value != null;

  /// Whether to play once loaded; a pause in the meantime takes it back.
  bool _wanted = false;

  /// Plays the song [step] places from the picked one, if there is one.
  bool _playBeside(int step) {
    final (:tracks, :index, :more) = _picked!;
    final next = index + step;
    if (next < 0 || next >= tracks.length) return false;
    unawaited(playTracks(tracks, index: next, more: more));
    return true;
  }

  /// Plays a song that is in the queue already.
  Future<void> playAt(int index) async {
    _dropPending();
    video.value = null;
    await player.seek(Duration.zero, index: index);
    await play();
  }

  /// Keeps a song that is still being looked up from starting later.
  void _dropPending() {
    if (!_starting) return;
    _loaded = ++_request;
    _starting = false;
  }

  /// Finds a song that does not play on another source, and keeps that one.
  Future<Track?> Function(Track track)? findElsewhere;
  bool _starting = false;

  /// The request whose queue is in the player; behind [_request] while loading.
  int _loaded = 0;

  static const defaultCacheLimit = 2 * 1024 * 1024 * 1024;

  Stream<String> get errors => _errors.stream;

  /// Emits a track once it is available offline, or null when any were removed.
  Stream<Track?> get cached => _cached.stream;

  Track? get track => player.sequenceState.currentSource?.tag as Track?;
  late final Stream<Track?> trackStream = player.sequenceStateStream
      .map((s) => s.currentSource?.tag as Track?)
      .distinct((a, b) => a?.id == b?.id)
      .asBroadcastStream();

  /// Whether the queue is endless.
  bool get isRadio => _more != null;

  bool _queueable(Track track) => _providers.has(track.providerId);

  /// Browsers want every address up front, but those from YouTube expire. Such a
  /// song waits in the queue as [_silence] until it is next.
  static bool _isLate(Track track) =>
      kIsWeb && track.providerId == 'invidious_piped';

  /// Longer than a lookup takes. An iPhone only lets a locked page go on while
  /// something plays.
  static final _silence = Uri.base.resolve('silence.wav');
  static bool _isSilence(AudioSource? source) =>
      source is UriAudioSource && source.uri == _silence;
  AudioSource? _lookedUp;

  /// Gives the next song its address, or starts over at the current one if it
  /// still has none.
  void _lookUpLate() {
    if (!kIsWeb || _starting) return;
    if (_isSilence(player.sequenceState.currentSource)) {
      if (player.playing) _restart();
      return;
    }
    final next = player.nextIndex;
    if (next == null || next >= player.sequence.length) return;
    final source = player.sequence[next];
    if (!_isSilence(source) || identical(source, _lookedUp)) return;
    _lookedUp = source;
    unawaited(_replace(source, _request));
  }

  Future<void> _replace(IndexedAudioSource source, int request) async {
    try {
      final found = await _source(source.tag as Track, selected: true);
      if (request != _request) return;
      final index = player.sequence.indexOf(source);
      if (index < 0 || index == player.currentIndex) return;
      await player.insertAudioSources(index, [found]);
      // The queue may have changed meanwhile.
      final old = player.sequence.indexOf(source);
      if (old >= 0) await player.removeAudioSourceAt(old);
    } catch (_) {
      // Its turn brings the other sources and YouTube's own player.
    }
  }

  void _restart() => unawaited(
    playTracks(
      [for (final source in player.sequence) source.tag as Track],
      index: player.currentIndex,
      more: _more,
    ),
  );

  /// A locked phone does not play videos.
  static bool get _locked =>
      defaultTargetPlatform != TargetPlatform.windows &&
      defaultTargetPlatform != TargetPlatform.macOS &&
      defaultTargetPlatform != TargetPlatform.linux &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.hidden;

  /// Starts at [index], or at the first song that can play here. With [more],
  /// the queue never ends: it is asked for songs near the end.
  Future<void> playTracks(
    List<Track> tracks, {
    int? index,
    Future<List<Track>> Function()? more,
  }) async {
    final request = ++_request;
    video.value = null;
    if (index == null) {
      index = tracks.indexWhere(_queueable);
      if (index < 0) index = 0;
    }
    final selected = tracks[index];
    _picked = (tracks: tracks, index: index, more: more);
    _starting = _wanted = true;
    // The old song stops at the tap, not when the new one is ready.
    if (!_isSilence(player.sequenceState.currentSource)) await player.pause();
    if (request != _request) return;
    Future<Track?> elsewhere() async => findElsewhere?.call(selected);
    final attempts = [() async => selected, elsewhere];
    // Public YouTube servers are unreliable, so there they come last.
    final order = _queueable(selected) && !_isLate(selected)
        ? attempts
        : attempts.reversed;
    Object? problem;
    try {
      for (final attempt in order) {
        try {
          final track = await attempt();
          if (request != _request) return;
          if (track == null) continue;
          await _start(request, [...tracks]..[index] = track, index, more);
          return;
        } on PlayerInterruptedException {
          return; // A newer request took over.
        } catch (error) {
          // The song's own failure says more than that of a replacement.
          problem ??= error;
        }
        if (request != _request) return;
      }
    } finally {
      if (request == _request) _starting = false;
    }
    if (_isLate(selected)) {
      if (_locked && _wanted && _playBeside(1)) return;
      await player.pause();
      if (request == _request && _wanted) video.value = selected;
      return;
    }
    final reason = problem is PlayerException
        ? 'it is unavailable right now'
        : problem;
    _errors.add('Could not play ${selected.title}: $reason');
  }

  Future<void> _start(
    int request,
    List<Track> tracks,
    int index,
    Future<List<Track>> Function()? more,
  ) async {
    final selected = tracks[index];
    // The chosen track must resolve; other unavailable ones just drop out.
    final sources = await Future.wait([
      for (final track in tracks)
        if (identical(track, selected))
          _source(track, selected: true)
        else if (_queueable(track))
          _source(track).then<AudioSource?>((s) => s, onError: (_) => null),
    ]);
    if (request != _request) return;
    _more = more;
    await _load(
      sources.nonNulls.toList(),
      sources.take(tracks.take(index).where(_queueable).length).nonNulls.length,
    );
    if (request != _request) return;
    _loaded = request;
    if (_wanted) unawaited(player.play());
    unawaited(_extend());
  }

  /// Puts [tracks] last in the queue, or right after the current song.
  Future<void> addToQueue(List<Track> tracks, {bool next = false}) async {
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

  /// Takes the songs that [refused] picks out of an endless queue.
  Future<void> dropFromRadio(bool Function(Track track) refused) async {
    if (!isRadio) return;
    final current = player.currentIndex ?? 0;
    for (var i = player.sequence.length - 1; i > current; i--) {
      if (refused(player.sequence[i].tag as Track)) {
        await player.removeAudioSourceAt(i);
      }
    }
    if (track case final playing? when refused(playing)) await skipToNext();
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
  Future<void> _load(List<AudioSource> sources, int index) {
    final failed = Completer<void>();
    final errors = player.errorStream.listen((e) {
      if (!failed.isCompleted) failed.completeError(e);
    });
    return Future.any([
      player.setAudioSources(sources, initialIndex: index),
      failed.future,
    ]).timeout(const Duration(seconds: 20)).whenComplete(errors.cancel);
  }

  /// The rest of an online queue resolves only when its turn comes: stream links
  /// expire, and free services should not get a request per queued track.
  Future<AudioSource> _source(Track track, {bool selected = false}) async {
    final file = await _cachedFile(track);
    if (file != null) return AudioSource.uri(file.uri, tag: track);
    if (_isLate(track) && !selected) {
      return AudioSource.uri(_silence, tag: track);
    }
    final provider = _providers[track.providerId];
    // Browsers have no local proxy to look an address up late.
    if (kIsWeb || track.providerId == 'local') {
      return AudioSource.uri(await provider.resolve(track), tag: track);
    }
    return LazyAudioSource(
      () => provider.resolve(track),
      // Looked up now, so a failure can be reported with its reason.
      uri: selected ? await provider.resolve(track) : null,
      saved: () => _fetchAhead(track),
      tag: track,
    );
  }

  Future<File?> _fetchAhead(Track track) async {
    if (dataSaver && track.id != this.track?.id) {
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
      if (entry.trackId == track?.id) continue;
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
    // Until then the player still holds the song before it.
    if (!_starting) await player.play();
  }

  @override
  Future<void> pause() {
    _wanted = false;
    video.value = null;
    return player.pause();
  }

  @override
  Future<void> seek(Duration position) => player.seek(position);
  @override
  Future<void> skipToNext() async {
    if (!_outsideQueue) return player.seekToNext();
    if (!_playBeside(1)) await pause();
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
    video.value = null;
    await player.stop();
    await super.stop();
  }

  MediaItem _item(Track track) => MediaItem(
    id: track.id,
    title: track.title,
    artist: track.artist,
    album: track.album,
    duration: track.duration ?? player.duration,
    artUri: artUri(track),
  );

  void _broadcast() {
    // Untagged files only reveal their duration once loaded.
    final item = mediaItem.value;
    if (item != null && item.duration == null && player.duration != null) {
      mediaItem.add(item.copyWith(duration: player.duration));
    }
    playbackState.add(
      PlaybackState(
        controls: [
          MediaControl.skipToPrevious,
          player.playing ? MediaControl.pause : MediaControl.play,
          MediaControl.skipToNext,
        ],
        systemActions: const {MediaAction.seek},
        processingState: switch (player.processingState) {
          ProcessingState.idle => AudioProcessingState.idle,
          ProcessingState.loading => AudioProcessingState.loading,
          ProcessingState.buffering => AudioProcessingState.buffering,
          ProcessingState.ready => AudioProcessingState.ready,
          ProcessingState.completed => AudioProcessingState.completed,
        },
        playing: player.playing,
        updatePosition: player.position,
        bufferedPosition: player.bufferedPosition,
        speed: player.speed,
        queueIndex: player.currentIndex,
      ),
    );
  }
}
