import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../core/database.dart';
import '../core/models.dart';
import 'music_provider.dart';
import 'playlist_import.dart';

/// A song as the catalogues list it.
typedef Release = ({
  String art,
  bool explicit,
  String? link,
  Duration? duration,
});

/// Official album covers from Deezer's and Apple's public catalogues, in place
/// of whatever picture an upload came with. Looked up once and remembered.
class CoverArt extends ChangeNotifier {
  CoverArt(
    this._db, {
    http.Client? client,
    this.busyDelay = const Duration(seconds: 5),
  }) : _client = client ?? http.Client();

  final MusicDatabase _db;
  final http.Client _client;
  final Duration busyDelay;

  /// By track id; null when neither catalogue has the song.
  final _known = <String, Release?>{};
  final _asked = <String>{};

  /// The latest first: older ones may have scrolled or been typed away.
  final _waiting = <Track>[];
  int _workers = 0;

  Future<void> load() async {
    for (final row in await _db.covers()) {
      _known[row['track_id'] as String] = switch (row['url']) {
        final String art => (
          art: art,
          explicit: row['explicit'] == 1,
          link: row['link'] as String?,
          duration: null,
        ),
        _ => null,
      };
    }
  }

  /// What is known by now; [of] is what looks it up.
  Release? release(Track track) => _known[track.id];

  /// The best cover known by now. Looks for the official one in the background
  /// and notifies when it is there. A local file's own cover is left alone.
  String? of(Track track) {
    final art = track.art;
    if (art != null && !art.startsWith('http')) return art;
    if (track.artist != 'Unknown artist' &&
        !_known.containsKey(track.id) &&
        _asked.add(track.id)) {
      _waiting.add(track);
      if (_workers < 2) unawaited(_work());
    }
    return _known[track.id]?.art ??
        // Whatever picture the uploader chose.
        (art != null && art.contains('.sndcdn.com/') ? null : art);
  }

  Future<void> _work() async {
    _workers++;
    while (_waiting.isNotEmpty) {
      final track = _waiting.removeLast();
      try {
        final release = await find((
          title: track.title,
          artist: track.artist,
          duration: track.duration,
        ));
        await save(track.id, release);
      } catch (_) {
        // Offline, perhaps. The next start of the app asks again.
      }
    }
    _workers--;
  }

  Future<void> save(String trackId, Release? release) async {
    _known[trackId] = release;
    if (release != null) notifyListeners();
    await _db.saveCover(trackId, {
      'url': release?.art,
      'explicit': (release?.explicit ?? false) ? 1 : 0,
      'link': release?.link,
    });
  }

  /// The official release of [song].
  Future<Release?> find(ImportedSong song) async {
    final query = '${firstArtist(song.artist)} ${coreTitle(song.title)}'.trim();
    // Browsers reach Apple directly, but Deezer only through a relay.
    Object? problem;
    for (final source in kIsWeb ? [_apple, _deezer] : [_deezer, _apple]) {
      try {
        if (_best(song, await source(query)) case final release?) {
          return release;
        }
      } catch (error) {
        problem = error; // Apple soon refuses whoever asks a lot.
      }
    }
    if (problem != null) throw problem;
    return null;
  }

  Release? _best(ImportedSong song, List<(Track, Release)> found) {
    (Release, int)? best;
    for (final (track, release) in found) {
      final score = matchScore(song, track);
      if (score != null && (best == null || score < best.$2)) {
        best = (release, score);
      }
    }
    return best?.$1;
  }

  /// The `data` rows of an answer from Deezer's public catalogue.
  Future<List<Map>> deezer(String path, Map<String, String> query) async {
    final uri = kIsWeb
        ? relay({...query, 'deezer': path})
        : Uri.https('api.deezer.com', '/$path', query);
    for (var attempt = 0; ; attempt++) {
      final json = await getJson(_client, uri) as Map;
      // Its "too many requests" (50 in 5 seconds) comes as a normal answer.
      if (json['error'] case final Map<dynamic, dynamic> error) {
        if (attempt == 3) throw ProviderException('${error['message']}');
        await Future<void>.delayed(busyDelay);
        continue;
      }
      return (json['data'] as List? ?? const []).cast<Map>();
    }
  }

  Future<List<(Track, Release)>> _deezer(String query) async => [
    for (final row in await deezer('search', {'q': query, 'limit': '5'}))
      if (deezerSong(row) case (final song, final release)?)
        _found(song.title, song.artist, release),
  ];

  Future<List<(Track, Release)>> _apple(String query) async {
    final json = await getJson(
      _client,
      Uri.https('itunes.apple.com', '/search', {
        'media': 'music',
        'entity': 'song',
        'limit': '5',
        'term': query,
      }),
    ) as Map;
    return [
      for (final song in (json['results'] as List? ?? const []).cast<Map>())
        if (song case {
          'trackName': final String title,
          'artistName': final String artist,
          'trackTimeMillis': final int ms,
          'artworkUrl100': final String art,
        })
          _found(title, artist, (
            art: art,
            explicit: song['trackExplicitness'] == 'explicit',
            link: song['trackViewUrl'] as String?,
            duration: Duration(milliseconds: ms),
          )),
    ];
  }

  /// As a track too, which is what [matchScore] compares.
  (Track, Release) _found(String title, String artist, Release release) => (
    Track(
      id: '',
      providerId: '',
      title: title,
      artist: artist,
      duration: release.duration,
      uri: '',
    ),
    release,
  );
}

/// A song in Deezer's catalogue; null if it lacks a cover. The songs of an album
/// come without one, so pass its [cover].
(ImportedSong, Release)? deezerSong(Map row, {String? cover}) {
  final art = cover ?? (row['album'] as Map?)?['cover_xl'];
  if (row
      case {
        'title': final String title,
        'duration': final int seconds,
        'artist': {'name': final String artist},
      }
      when art is String && art.isNotEmpty && !art.contains('/cover//')) {
    final artists = [
      for (final a in (row['contributors'] as List? ?? const []).cast<Map>())
        '${a['name']}',
    ];
    final duration = Duration(seconds: seconds);
    return (
      (
        title: title,
        artist: artists.isEmpty ? artist : artists.join(', '),
        duration: duration,
      ),
      (
        art: art,
        explicit: row['explicit_lyrics'] == true,
        link: row['link'] as String?,
        duration: duration,
      ),
    );
  }
  return null;
}

/// [url] in a size that is sharp at [pixels] wide. A full-size cover is half a
/// megabyte, too much for every row of a list.
String sizedCover(String url, int pixels) {
  final size = pixels <= 250
      ? 250
      : pixels <= 600
      ? 600
      : 1000;
  if (url.contains('.dzcdn.net/')) {
    return url.replaceFirst(RegExp(r'/\d+x\d+-'), '/${size}x$size-');
  }
  if (url.contains('.mzstatic.com/')) {
    return url.replaceFirst(RegExp(r'\d+x\d+bb'), '${size}x${size}bb');
  }
  if (url.contains('.googleusercontent.com/')) {
    return url.replaceFirst(RegExp(r'=w\d+-h\d+'), '=w$size-h$size');
  }
  if (url.contains('scdn.co/image/')) {
    return url.replaceFirst(
      RegExp('ab67616d0000(4851|1e02)'),
      'ab67616d0000b273',
    );
  }
  // Audius
  return pixels <= 480 ? url : url.replaceFirst('/480x480.', '/1000x1000.');
}
