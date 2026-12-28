import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../audio/equalizer.dart';
import '../audio/player_handler.dart';
import '../lyrics/lyrics.dart';
import '../providers/artist_catalog.dart';
import '../providers/cover_art.dart';
import '../providers/local_provider.dart';
import '../providers/music_info.dart';
import '../providers/music_provider.dart';
import '../providers/playlist_import.dart';
import '../providers/recognizer.dart' show FoundSong;
import '../theme/app_theme.dart';
import 'cloud_sync.dart';
import 'database.dart';
import 'models.dart';
import 'sync_data.dart';
import 'radio.dart';

/// App-wide state that widgets rebuild on. Playback position and the like come
/// straight from the player's streams instead.
class AppController extends ChangeNotifier {
  AppController({
    required this.db,
    required this.providers,
    required this.local,
    required this.player,
    required this.lyrics,
    required this.covers,
    required List<AppTheme> builtInThemes,
    http.Client? syncClient,
  }) : _builtInThemes = builtInThemes,
       themes = builtInThemes,
       theme = builtInThemes.first {
    cloud = CloudSync(db, onApplied: _reloadShared, client: syncClient);
    player.findElsewhere = findElsewhere;
    player.findAhead = (track) => findElsewhere(track, keep: false);
    player.cached.listen((track) {
      refreshLibrary();
      // Saves the lyrics too, so an offline song has them.
      if (track != null) lyrics.forTrack(track).ignore();
    });
    player.trackStream.listen((track) async {
      if (track == null || player.isRestored) return;
      await db.recordPlay(track);
      recent = await db.recentTracks();
      cloud.changed();
      notifyListeners();
      if (kIsWeb) await saveSession();
    });
    // A pause may come from the lock screen, and the page may end after it.
    if (kIsWeb) player.player.playingStream.listen((_) => saveSession());
  }

  final MusicDatabase db;
  final ProviderRegistry providers;
  final LocalProvider local;
  final PlayerHandler player;
  final LyricsService lyrics;
  final CoverArt covers;
  final info = MusicInfo();
  late final CloudSync cloud;

  /// Whether Home should offer to set up [cloud].
  bool offerSync = false;
  final List<AppTheme> _builtInThemes;

  List<Track> library = const [];
  List<Playlist> playlists = const [];
  List<AppTheme> themes;
  List<Track> recent = const [];
  List<Track> _taste = const [];
  List<(Track, String)> _searchable = const [];
  List<Mix> mixes = const [];
  List<TopArtist> artists = const [];
  List<Mix> artistMix = const [];
  Set<String> likedIds = const {};

  /// By [songKey], so that other uploads of the song count too.
  final blockedSongs = <String>{};

  /// Names in lower case.
  final blockedArtists = <String>{};

  /// Recognized by ear, newest first.
  Songs foundSongs = const {};

  /// Photos by name.
  final followedArtists = <String, String?>{};

  /// With [accent] applied.
  AppTheme theme;

  /// A colour like `#1db954`; empty for the theme's own.
  String accent = '';
  List<double> eqGains = eqPresets['Flat']!;
  int cacheLimit = PlayerHandler.defaultCacheLimit;
  int cacheUsed = 0;

  /// Goes up when sources change, so open searches know to run again.
  int sourcesVersion = 0;
  Set<String> _libraryIds = const {};

  static const youTube = 'invidious_piped';

  /// How far [leaveYouTube] is; null when it is not running.
  ({int done, int total})? migration;

  /// How far [reverify] is; null when it is not running.
  ({int done, int total})? checking;

  /// Whose page is open over the others, if any.
  String? artist;

  /// Words to look for that came from outside the app; taken by the search page.
  String? sharedSearch;

  void openArtist(String? name) {
    artist = name;
    notifyListeners();
  }

  int get youTubeSongs => _taste.where((t) => t.providerId == youTube).length;

  static String _plain(String text) =>
      text.toLowerCase().replaceAll(RegExp("['’]"), '');

  /// The user's own songs with every word of [query], from memory.
  List<Track> searchOwn(String query) {
    final words = _plain(query).split(' ').where((w) => w.isNotEmpty);
    if (words.isEmpty) return const [];
    return [
      for (final (track, text) in _searchable)
        if (words.every(text.contains)) track,
    ];
  }

  bool isOffline(Track track) => _libraryIds.contains(track.id);

  Future<void> load() async {
    cacheLimit =
        int.tryParse(await db.setting('cache_limit') ?? '') ?? cacheLimit;
    await player.setCacheLimit(cacheLimit);
    final disabled = await db.setting('disabled_sources');
    providers.disabled.addAll(
      disabled == null
          ? const []
          : (jsonDecode(disabled) as List).cast<String>(),
    );
    _applyDataSaver(await db.setting('data_saver') == 'true');
    for (final provider in providers.all) {
      if (provider case final ConfigurableProvider source) {
        source.config = await db.setting('config_${provider.id}') ?? '';
      }
    }
    await player.streams.load();
    await covers.load();
    if (await db.setting('followed_artists') case final String saved) {
      followedArtists.addAll((jsonDecode(saved) as Map).cast());
    }
    if (await db.setting('home_catalog') case final String saved) {
      _catalog.addAll((jsonDecode(saved) as Map).cast());
    }
    await _refreshThemes();
    await _reloadShared();
    await cloud.load();
    offerSync = await db.setting('sync_declined') == null;
    if (await db.setting('eq') case final String saved) {
      eqGains = (jsonDecode(saved) as List)
          .cast<num>()
          .map((g) => g.toDouble())
          .toList();
      await player.setEqualizer(eqGains);
    }
    notifyListeners();
  }

  Future<void> _reloadShared() async {
    for (final (setting, blocked) in [
      ('blocked_songs', blockedSongs),
      ('blocked_artists', blockedArtists),
    ]) {
      blocked.clear();
      if (await db.setting(setting) case final String saved) {
        blocked.addAll((jsonDecode(saved) as List).cast<String>());
      }
    }
    foundSongs = SyncData.foundSongs(await db.setting('found_songs'));
    accent = await db.setting('accent') ?? '';
    _setTheme(await db.setting('theme'));
    recent = await db.recentTracks();
    playlists = await db.playlists();
    await refreshLibrary();
  }

  /// Keeps the queue for the next visit: an iPhone throws a page away when it
  /// needs the memory.
  Future<void> saveSession() async {
    if (player.session case final session?) {
      await db.saveSetting('session', jsonEncode(session));
    }
  }

  Future<void> restoreSession() async {
    final saved = await db.setting('session');
    if (saved != null) player.restore(jsonDecode(saved) as Map);
  }

  Future<void> addFound(FoundSong song) async {
    final row = {
      'title': song.title,
      'artist': song.artist,
      'duration_ms': song.duration?.inMilliseconds,
      'at': DateTime.now().millisecondsSinceEpoch,
      'art': song.art,
    };
    foundSongs = Map.fromEntries(
      {
        songId(row): row,
        ...{...foundSongs}..remove(songId(row)),
      }.entries.take(foundLength),
    );
    notifyListeners();
    await db.saveSetting('found_songs', jsonEncode(foundSongs.values.toList()));
    cloud.changed();
  }

  Future<void> declineSync() async {
    offerSync = false;
    notifyListeners();
    await db.saveSetting('sync_declined', 'true');
  }

  /// Looks again for the songs of a playlist that no source had. Returns how
  /// many turned up.
  Future<int> retryMissing(
    int playlistId, {
    required void Function(int done, int total) onProgress,
  }) async {
    final missing = await db.missingSongs(playlistId);
    final found = await matchSongs(
      providers,
      missing.values.toList(),
      onProgress: (done, _) => onProgress(done, missing.length),
      cancelled: () => false,
    );
    final present = {
      for (final track in await db.playlistTracks(playlistId)) track.id,
    };
    var count = 0;
    for (final (i, position) in missing.keys.indexed) {
      final track = found[i];
      // One that is there already belongs to another song.
      if (track == null || !present.add(track.id)) continue;
      await db.resolveMissing(playlistId, position, track);
      count++;
    }
    await refreshPlaylists();
    return count;
  }

  Future<void> refreshLibrary() async {
    library = await db.library();
    _libraryIds = {for (final track in library) track.id};
    cacheUsed = (await db.cachedTracks()).fold(0, (sum, e) => sum + e.bytes);
    await _refreshTaste();
  }

  Future<void> _refreshTaste() async {
    _taste = await db.tasteTracks();
    _searchable = [
      for (final t in _taste) (t, _plain('${t.title} ${t.artist} ${t.album}')),
    ];
    likedIds = {for (final track in await db.likedTracks()) track.id};
    final liked = _taste.where(recommends).toList();
    final played = await db.recentTracks(limit: historyLength);
    final today = DateTime.now();
    mixes = dailyMixes(liked, today);
    artists = topArtists(liked, {for (final track in played) track.id});
    artistMix = artistMixes(artists, today);
    cloud.changed();
    notifyListeners();
  }

  Future<void> toggleLike(Track track) async {
    await db.setLiked(track, !likedIds.contains(track.id));
    await _refreshTaste();
  }

  /// Starts "My Wave". Throws a [ProviderException] if there is nothing to play.
  Future<void> playWave() async {
    final wave = Wave(
      providers,
      taste: _taste,
      likedIds: likedIds,
      allows: recommends,
    );
    await player.playTracks(
      await wave.next(),
      more: wave.next,
      from: 'My Wave',
    );
  }

  /// Plays [seed] and then, without end, songs like it.
  Future<void> startStation(Track seed) => playMix([seed]);

  /// Plays [seeds] mixed with songs like them, without end.
  Future<void> playMix(List<Track> seeds) async {
    final station = Wave(
      providers,
      taste: seeds,
      likedIds: const {},
      allows: (track) => seeds.contains(track) || recommends(track),
    );
    await player.playTracks(
      await station.next(),
      more: station.next,
      from: '${firstArtist(seeds.first.artist)} mix',
    );
  }

  /// The songs of an artist's mix; the artist's best known ones fill it up if
  /// no source has enough that are similar.
  Future<List<Track>> artistMixSongs(Mix mix) async {
    final songs = await loadMix(providers, mix, allows: recommends);
    if (songs.length >= mixLength) return songs;
    final seen = {for (final song in songs) songKey(song)};
    final more = <CatalogSong>[];
    try {
      final artist = firstArtist(mix.tracks.first.artist);
      for (final song in await findTopSongs(covers, artist)) {
        final (:title, :artist, duration: _) = song.$1;
        final key = '${firstArtist(artist)}|${coreTitle(title)}'.toLowerCase();
        if (seen.add(key)) more.add(song);
      }
      return [
        ...songs,
        // A few more than needed, as the sources may not have them all.
        for (final song in await playable(
          more.take(mixLength - songs.length + 5).toList(),
        ))
          if (recommends(song)) song,
      ].take(mixLength).toList();
    } catch (_) {
      return songs;
    }
  }

  int _mixRequest = 0;

  /// Starts with the user's own songs at once, and adds the similar ones when
  /// they are found.
  Future<void> playArtistMix(Mix mix) async {
    final request = ++_mixRequest;
    final own = mix.tracks.take(ownInMix).toList();
    await player.playTracks(own, from: mix.label);
    final all = await artistMixSongs(mix);
    // Something else may have been picked meanwhile.
    if (request != _mixRequest || player.from != mix.label) return;
    final ids = {for (final track in own) track.id};
    await player.addToQueue([
      for (final track in all)
        if (!ids.contains(track.id)) track,
    ]);
  }

  /// Answers of Deezer's catalogue that Home needs each time, by question.
  final _catalog = <String, Object?>{};
  final _asking = <String, Future<Object?>>{};

  /// What [_catalog] has for [key], or else [ask] says. Failures are not kept.
  Future<Object?> _lookUp(String key, Future<Object?> Function() ask) async {
    if (_catalog.containsKey(key)) return _catalog[key];
    try {
      final answer = await (_asking[key] ??= ask());
      _catalog[key] = answer;
      await db.saveSetting('home_catalog', jsonEncode(_catalog));
      return answer;
    } finally {
      _asking.remove(key);
    }
  }

  /// Null until [findArtistPhoto] has found it.
  String? artistPhoto(String name) =>
      followedArtists[name] ?? _catalog['photo $name'] as String?;

  Future<String?> findArtistPhoto(String name) async =>
      artistPhoto(name) ??
      await _lookUp('photo $name', () => findPhoto(covers, name)) as String?;

  /// Some songs of the favourite artists, a few of each, to find albums by.
  List<Track> get albumSeeds => [
    for (var i = 0; i < 4; i++)
      for (final artist in artists.take(8)) ?artist.songs.elementAtOrNull(i),
  ].take(24).toList();

  Future<List<LikedAlbum>> albumsWith(List<Track> songs) async {
    final found = <int, LikedAlbum>{};
    Object? problem;
    // A few at a time: Deezer refuses more than 50 requests in 5 seconds.
    for (var start = 0; start < songs.length; start += 6) {
      await Future.wait([
        for (final song in songs.skip(start).take(6))
          _lookUp('album ${songKey(song)}', () async {
            final hit = await findAlbum(covers, song);
            return hit == null
                ? null
                : [hit.album.id, hit.album.title, hit.album.art, hit.artist];
          }).then(
            (row) {
              if (row case [
                final int id,
                final String title,
                final String art,
                final String artist,
              ]) {
                found[id] ??= (
                  album: (id: id, title: title, art: art, year: ''),
                  artist: artist,
                );
              }
            },
            onError: (Object error) {
              problem = error;
            },
          ),
      ]);
    }
    if (found.isEmpty && problem != null) throw problem!;
    return found.values.toList();
  }

  /// Whether mixes, My Wave and stations may pick [track].
  bool recommends(Track track) =>
      !blockedSongs.contains(songKey(track)) &&
      !artistNames(track.artist)
          .any((name) => blockedArtists.contains(name.toLowerCase()));

  /// shortcut: only on this device, add it to [SyncData] to share it.
  Future<void> toggleFollow(String artist, String? photo) async {
    if (followedArtists.containsKey(artist)) {
      followedArtists.remove(artist);
    } else {
      followedArtists[artist] = photo;
    }
    notifyListeners();
    await db.saveSetting('followed_artists', jsonEncode(followedArtists));
  }

  /// Who wrote and produced [track], as far as YouTube Music says.
  Future<Credits> credits(Track track) async {
    var song = track;
    if (track.providerId != youTube) {
      final found = await _onYouTube((
        title: track.title,
        artist: track.artist,
        duration: track.duration,
      ));
      if (found == null) return const {};
      song = found;
    }
    return info.credits(song.uri);
  }

  Future<Track?> _onYouTube(ImportedSong song) =>
      _match(ProviderRegistry()..register(providers[youTube]), song);

  /// A recording of [found] to play, or null if no source has it.
  Future<Track?> playableSong(FoundSong found) async {
    final song = (
      title: found.title,
      artist: found.artist,
      duration: found.duration,
    );
    final track = await _match(providers, song);
    if (track == null || track.providerId == 'local') return track;
    final release = await covers
        .find(song)
        .then<Release?>((r) => r, onError: (_) => null);
    if (release != null) await covers.save(track.id, release);
    return track;
  }

  Future<Track?> _match(ProviderRegistry sources, ImportedSong song) async =>
      (await matchSongs(
        sources,
        [song],
        onProgress: (_, _) {},
        cancelled: () => false,
        retryDelay: Duration.zero,
      )).single;

  Future<void> toggleBlockedSong(Track track) =>
      _toggleBlocked('blocked_songs', blockedSongs, songKey(track));

  Future<void> toggleBlockedArtist(Track track) => _toggleBlocked(
    'blocked_artists',
    blockedArtists,
    firstArtist(track.artist).toLowerCase(),
  );

  Future<void> _toggleBlocked(
    String setting,
    Set<String> blocked,
    String key,
  ) async {
    if (!blocked.remove(key)) blocked.add(key);
    await db.saveSetting(setting, jsonEncode(blocked.toList()));
    await _refreshTaste();
    await player.dropFromRadio((track) => !recommends(track));
  }

  Future<void> refreshPlaylists() async {
    playlists = await db.playlists();
    await _refreshTaste();
  }

  Future<int> scan(String directory) async {
    final count = await local.scan(directory);
    await refreshLibrary();
    return count;
  }

  Future<void> setCacheLimit(int bytes) async {
    cacheLimit = bytes;
    notifyListeners();
    await db.saveSetting('cache_limit', '$bytes');
    await player.setCacheLimit(bytes);
  }

  bool get dataSaver => player.dataSaver;

  Future<void> setDataSaver(bool on) async {
    _applyDataSaver(on);
    player.streams.clear();
    notifyListeners();
    await db.saveSetting('data_saver', '$on');
  }

  void _applyDataSaver(bool on) {
    player.dataSaver = on;
    for (final provider in providers.all) {
      if (provider case final BandwidthProvider source) source.dataSaver = on;
    }
  }

  /// Looks for [track] on the other sources. What turns up takes its place in
  /// the library and on the user's other devices.
  Future<Track?> findElsewhere(Track track, {bool keep = true}) async {
    if (track.providerId == 'local') return null;
    final sources = ProviderRegistry();
    providers.enabled
        .where((s) => s.id != youTube || track.providerId != youTube)
        .forEach(sources.register);
    final song = (
      title: track.title,
      artist: track.artist,
      duration: track.duration,
    );
    // An upload's length includes intros; the album's is the right one.
    final release = await covers
        .find(song)
        .then<Release?>((r) => r, onError: (_) => null);
    final match = (await matchSongs(
      sources,
      [
        (
          title: song.title,
          artist: song.artist,
          duration: release?.duration ?? song.duration,
        ),
      ],
      onProgress: (_, _) {},
      cancelled: () => false,
      retryDelay: Duration.zero,
    )).single;
    if (match == null || match.id == track.id) return null;
    if (!keep) return match;
    // Good enough for now, but the library keeps the official one.
    if (track.providerId == youTube && !match.official) return match;
    if (await db.replaceTrack(track.id, match)) {
      if (release != null) await covers.save(match.id, release);
      await refreshPlaylists();
      await refreshLibrary();
    }
    return match;
  }

  /// Moves saved songs from YouTube to the other enabled sources. A song that
  /// none of them has stays as it is, and is only looked for once unless [again].
  /// Returns how many were moved.
  Future<int> leaveYouTube({
    bool again = false,
    Duration retryDelay = const Duration(seconds: 2),
  }) async {
    if (migration != null || checking != null) return 0;
    final sources = ProviderRegistry();
    providers.enabled
        .where((source) => source.id != youTube)
        .forEach(sources.register);
    final tried = {
      if (await db.setting('youtube_kept') case final String saved)
        ...(jsonDecode(saved) as List).cast<String>(),
    };
    final songs = [
      for (final track in await db.tasteTracks())
        if (track.providerId == youTube && (again || !tried.contains(track.id)))
          track,
    ];
    var moved = 0;
    try {
      // In batches, so that closing the app loses little.
      for (var start = 0; start < songs.length; start += 12) {
        migration = (done: start, total: songs.length);
        notifyListeners();
        final batch = songs.skip(start).take(12).toList();
        // An upload's length includes intros; the album's is the right one.
        final releases = await Future.wait([
          for (final track in batch)
            covers
                .find((
                  title: track.title,
                  artist: track.artist,
                  duration: track.duration,
                ))
                .then<Release?>((r) => r, onError: (_) => null),
        ]);
        final unsure = <int>{};
        final found = await matchSongs(
          sources,
          [
            for (final (i, track) in batch.indexed)
              (
                title: track.title,
                artist: track.artist,
                duration: releases[i]?.duration ?? track.duration,
              ),
          ],
          onProgress: (_, _) {},
          cancelled: () => false,
          unsure: unsure,
          officialOnly: !providers.disabled.contains(youTube),
          retryDelay: retryDelay,
        );
        for (final (i, track) in batch.indexed) {
          final match = found[i];
          if (match != null && await db.replaceTrack(track.id, match)) {
            moved++;
            if (releases[i] case final release?) {
              await covers.save(match.id, release);
            }
          } else if (!unsure.contains(i)) {
            tried.add(track.id);
          }
        }
        await db.saveSetting('youtube_kept', jsonEncode(tried.toList()));
        recent = await db.recentTracks();
        await refreshLibrary();
        if (unsure.length == batch.length) break; // Offline.
      }
    } finally {
      migration = null;
      notifyListeners();
    }
    return moved;
  }

  static const _checkedSongs = 'checked_songs_2'; // Counted up with the rules.

  /// Checks that saved songs are what their title, artist and official length
  /// say, and puts the right one in place of any that is not. A song that no
  /// source has stays as it is. Each is checked once, unless [again].
  Future<({int checked, int fixed, int unsure})> reverify({
    bool again = false,
    Duration retryDelay = const Duration(seconds: 2),
  }) async {
    if (checking != null || migration != null) {
      return (checked: 0, fixed: 0, unsure: 0);
    }
    final done = {
      if (await db.setting(_checkedSongs) case final String saved)
        ...(jsonDecode(saved) as List).cast<String>(),
    };
    final songs = [
      for (final track in await db.tasteTracks())
        if (track.providerId != 'local' && (again || !done.contains(track.id)))
          track,
    ];
    var (checked, fixed, unknown) = (0, 0, 0);
    try {
      // In batches, so that closing the app loses little.
      for (var start = 0; start < songs.length; start += 12) {
        checking = (done: start, total: songs.length);
        notifyListeners();
        final batch = songs.skip(start).take(12).toList();
        final releases = await Future.wait(batch.map(_official));
        final wanted = [
          for (final (i, track) in batch.indexed)
            (
              title: track.title,
              artist: track.artist,
              duration: releases[i]?.duration ?? track.duration,
            ),
        ];
        final right = await Future.wait([
          for (final (i, track) in batch.indexed) _isRight(track, wanted[i]),
        ]);
        final wrong = [
          for (final (i, ok) in right.indexed)
            if (ok == false) i,
        ];
        final missed = <int>{};
        final matches = await matchSongs(
          providers,
          [for (final i in wrong) wanted[i]],
          onProgress: (_, _) {},
          cancelled: () => false,
          unsure: missed,
          retryDelay: retryDelay,
          current: [for (final i in wrong) batch[i]],
        );
        final found = {
          for (final (at, i) in wrong.indexed) i: matches[at],
          for (final (i, ok) in right.indexed)
            if (ok ?? false) i: batch[i],
        };
        final unsure = {
          for (final at in missed) wrong[at],
          for (final (i, ok) in right.indexed)
            if (ok == null) i,
        };
        var replaced = false;
        for (final (i, track) in batch.indexed) {
          if (unsure.contains(i)) continue;
          final match = found[i];
          if (match != null && match.id != track.id) {
            // Its saved audio is of the wrong song too.
            await player.removeDownload(track);
            if (await db.cachedFile(track.id) != null) continue; // In use.
            if (await db.replaceTrack(track.id, match)) {
              if (releases[i] case final release?) {
                await covers.save(match.id, release);
              }
              // Not the wrong one: another device may bring it back.
              done.add(match.id);
              fixed++;
              replaced = true;
            }
          } else {
            if (match == null) unknown++;
            done.add(track.id);
          }
          checked++;
        }
        await db.saveSetting(_checkedSongs, jsonEncode(done.toList()));
        if (replaced) {
          recent = await db.recentTracks();
          await refreshLibrary();
        }
        if (unsure.length == batch.length) break; // Offline.
      }
    } finally {
      checking = null;
      await refreshPlaylists();
    }
    return (checked: checked, fixed: fixed, unsure: unknown);
  }

  /// Whether [track] streams [song], going by what its source says about it.
  /// Null if that source did not answer; false if it cannot say.
  Future<bool?> _isRight(Track track, ImportedSong song) async {
    if (!providers.has(track.providerId)) return false;
    final source = providers[track.providerId];
    if (source is! LookupProvider) return false;
    try {
      final real = await (source as LookupProvider).lookup(track);
      return real != null &&
          (matchScore(song, real) ?? broadScore(song, real)) != null;
    } catch (_) {
      return null;
    }
  }

  /// The official release of [track]; without its length if that is no help,
  /// as the saved upload may be of another song.
  Future<Release?> _official(Track track) async {
    for (final duration in {track.duration, null}) {
      try {
        if (await covers.find((
              title: track.title,
              artist: track.artist,
              duration: duration,
            ))
            case final release?) {
          return release;
        }
      } catch (_) {
        return null; // Offline or busy: its own length has to do.
      }
    }
    return null;
  }

  /// Finds the songs of [playlist] and saves it. The id is null if no source has
  /// any of them, or if [cancelled].
  Future<({int? id, int found})> importPlaylist(
    ImportedPlaylist playlist, {
    required void Function(int done, ImportedSong song) onProgress,
    required bool Function() cancelled,
  }) async {
    final songs = [...playlist.songs];
    final releases = <int, Release>{};
    // A video's length includes intros; the album's is the right one.
    final videos = playlist.videos.iterator;
    Future<void> work() async {
      while (!cancelled() && videos.moveNext()) {
        final i = videos.current;
        final (:title, :artist, duration: _) = songs[i];
        onProgress(0, songs[i]);
        final release = await covers
            .find((title: title, artist: artist, duration: null))
            .then<Release?>((r) => r, onError: (_) => null);
        if (release == null) continue;
        releases[i] = release;
        songs[i] = (
          title: title,
          artist: artist,
          duration: release.duration ?? songs[i].duration,
        );
      }
    }

    await Future.wait([for (var i = 0; i < 4; i++) work()]);
    final tracks = await matchSongs(
      providers,
      songs,
      onProgress: onProgress,
      cancelled: cancelled,
    );
    final found = tracks.nonNulls.length;
    if (cancelled() || found == 0) return (id: null, found: 0);
    for (final (i, art) in playlist.arts.indexed) {
      if (tracks[i] case final track?
          when art != null && track.providerId != 'local') {
        tracks[i] = Track.fromRow({...track.toRow(), 'art': art});
      }
    }
    final id = await db.importPlaylist(
      playlist.name,
      songs,
      tracks,
      art: playlist.art,
    );
    for (final MapEntry(key: i, value: release) in releases.entries) {
      if (tracks[i] case final track? when track.providerId != 'local') {
        await covers.save(track.id, release);
      }
    }
    await refreshPlaylists();
    return (id: id, found: found);
  }

  /// The songs of a catalogue that a source has, under their official covers.
  Future<List<Track>> playable(List<CatalogSong> songs) async {
    final found = await matchSongs(
      providers,
      [for (final (song, _) in songs) song],
      onProgress: (_, _) {},
      cancelled: () => false,
      retryDelay: Duration.zero,
    );
    final tracks = <String, Track>{};
    for (final (i, track) in found.indexed) {
      if (track == null || tracks.containsKey(track.id)) continue;
      tracks[track.id] = track;
      if (track.providerId != 'local') {
        await covers.save(track.id, songs[i].$2);
      }
    }
    return tracks.values.toList();
  }

  /// For artists that the catalogue lacks: what the sources have by [name].
  Future<List<Track>> uploadsBy(String name) async {
    final results = await Future.wait([
      for (final result in providers.search(name).values)
        result.catchError((_) => const <Track>[]),
    ]);
    return [
      for (final track in results.expand((tracks) => tracks))
        if (artistNames(track.artist).any((a) => sameArtist(a, name))) track,
    ].take(20).toList();
  }

  Future<void> setSourceEnabled(MusicProvider source, bool enabled) async {
    enabled
        ? providers.disabled.remove(source.id)
        : providers.disabled.add(source.id);
    sourcesVersion++;
    notifyListeners();
    await db.saveSetting(
      'disabled_sources',
      jsonEncode(providers.disabled.toList()),
    );
  }

  /// Throws a [FormatException] if the source rejects [value].
  Future<void> configureSource(MusicProvider source, String value) async {
    (source as ConfigurableProvider).config = value;
    player.streams.clear();
    sourcesVersion++;
    notifyListeners();
    await db.saveSetting('config_${source.id}', value);
  }

  Future<void> removeTrack(Track track) async {
    // An online track only gives up its file; playlists keep streaming it.
    if (track.providerId != 'local') return player.removeDownload(track);
    await db.removeTrack(track.id);
    await refreshLibrary();
    await refreshPlaylists();
  }

  /// Updates the UI while a slider moves; [commitEqualizer] applies and saves.
  void previewEqualizer(List<double> gains) {
    eqGains = gains;
    notifyListeners();
  }

  Future<void> commitEqualizer(List<double> gains) async {
    previewEqualizer(gains);
    await player.setEqualizer(gains);
    await db.saveSetting('eq', jsonEncode(gains));
  }

  Future<void> selectTheme(AppTheme selected) async {
    _setTheme(selected.name);
    notifyListeners();
    await db.saveSetting('theme', selected.name);
    cloud.changed();
  }

  void _setTheme(String? name) {
    // One that was imported on another device is not here.
    final chosen =
        themes.where((t) => t.name == name).firstOrNull ?? themes.first;
    theme = AppTheme.isColor(accent) ? chosen.withAccent(accent) : chosen;
  }

  /// Shows [color] while a slider moves; [commitAccent] saves it.
  void previewAccent(String color) {
    accent = color;
    _setTheme(theme.name);
    notifyListeners();
  }

  Future<void> commitAccent(String color) async {
    previewAccent(color);
    await db.saveSetting('accent', color);
    cloud.changed();
  }

  /// Throws a [FormatException] if [source] is not a valid theme.
  Future<void> importTheme(String source) async {
    final imported = AppTheme.parse(source);
    if (_builtInThemes.any((t) => t.name == imported.name)) {
      throw FormatException(
        '"${imported.name}" is a built-in theme; rename yours',
      );
    }
    await db.saveTheme(imported.name, source);
    await _refreshThemes();
    await selectTheme(imported);
  }

  Future<void> _refreshThemes() async {
    themes = [..._builtInThemes];
    for (final source in (await db.themes()).values) {
      try {
        themes.add(AppTheme.parse(source));
      } on FormatException {
        // Saved by a version with other variables: leave it stored, don't list it.
      }
    }
  }

  /// Sharp at [pixels] wide. Changes when [covers] notifies.
  ImageProvider? artOf(Track track, int pixels) => switch (covers.of(track)) {
    null => null,
    final art when art.startsWith('http') => NetworkImage(
      sizedCover(art, pixels),
    ),
    final art => FileImage(File(p.join(local.artDir, art))),
  };
}

class AppScope extends InheritedNotifier<AppController> {
  const AppScope({
    super.key,
    required AppController controller,
    required super.child,
  }) : super(notifier: controller);

  static AppController of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppScope>()!.notifier!;
}
