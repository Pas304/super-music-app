import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart' show kIsWeb, setEquals;
import 'package:http/http.dart' as http;

import '../core/models.dart';
import 'music_provider.dart';

class ImportedPlaylist {
  const ImportedPlaylist(
    this.name,
    this.songs, {
    this.art,
    this.arts = const [],
    this.videos = const {},
    this.spotifyIds = const [],
    this.total,
  });

  final String name;
  final List<ImportedSong> songs;
  final String? art;

  /// The official covers, if known. Lines up with [songs], or is empty.
  final List<String?> arts;

  /// Which of [songs] are videos, whose length may not be the song's.
  final Set<int> videos;

  /// Lines up with [songs] when they came from a Spotify link.
  final List<String> spotifyIds;

  /// How many songs the service says it has, if that is more than it listed.
  final int? total;

  bool get isPartial => total != null && songs.length < total!;
}

/// Spotify's embed page lists no more than this.
const _spotifyPageLimit = 100;

/// Reads a public playlist or album from the page Spotify offers for embedding,
/// which needs no account.
Future<ImportedPlaylist> fetchSpotify(
  String link, {
  http.Client? client,
}) async {
  final match = RegExp(
    r'spotify(?:\.com/|:)(?:\S*[/:])?(playlist|album)[/:]([A-Za-z0-9]{22})\b',
  ).firstMatch(link);
  if (match == null) {
    throw const FormatException(
      'Paste a link like https://open.spotify.com/playlist/…',
    );
  }
  final path = '${match[1]}/${match[2]}';
  if (await _spotifyEntity(path, client)
      case {'name': final String name, 'trackList': final List<dynamic> rows} &&
          final Map<String, dynamic> entity) {
    final songs = <String, ImportedSong>{};
    for (final (i, row) in rows.cast<Map<String, dynamic>>().indexed) {
      if (row['entityType'] == 'episode') continue;
      final song = _song(
        row['title'],
        row['subtitle'],
        Duration(milliseconds: (row['duration'] as num?)?.round() ?? 0),
      );
      if (song != null) songs['${row['uri'] ?? i}'.split(':').last] = song;
    }
    return ImportedPlaylist(
      name,
      songs.values.toList(),
      spotifyIds: songs.keys.toList(),
      total: rows.length < _spotifyPageLimit
          ? null
          : await _spotifyCount(path, client),
      art: switch (entity['coverArt']) {
        {'sources': [{'url': final String url}, ...]} => url,
        _ => null,
      },
    );
  }
  throw const ProviderException(
    'Spotify did not show this playlist. Check that it is public',
  );
}

Future<String> _spotifyPage(String path, http.Client? client) async {
  if (kIsWeb) {
    throw const FormatException(
      'Browsers cannot read Spotify links. Use a playlist file here, or the '
      'app for Windows or iPhone',
    );
  }
  final uri = Uri.https('open.spotify.com', '/$path');
  const headers = agentHeader;
  final response =
      await (client?.get(uri, headers: headers) ??
              http.get(uri, headers: headers))
          .timeout(const Duration(seconds: 20));
  if (response.statusCode != 200) {
    throw ProviderException('Spotify returned ${response.statusCode}');
  }
  return utf8.decode(response.bodyBytes);
}

/// What an embed page is about; null if Spotify does not show it publicly.
Future<Map<String, dynamic>?> _spotifyEntity(
  String path,
  http.Client? client,
) async {
  final data = RegExp(
    r'<script id="__NEXT_DATA__"[^>]*>(.*?)</script>',
    dotAll: true,
  ).firstMatch(await _spotifyPage('embed/$path', client))?[1];
  if (data == null) {
    throw const ProviderException(
      'Spotify changed its page; use a file instead',
    );
  }
  return switch (jsonDecode(data)) {
    {
      'props': {
        'pageProps': {
          'state': {'data': {'entity': final Map<String, dynamic> entity}},
        },
      },
    } =>
      entity,
    _ => null,
  };
}

/// The number of songs, which only the full page gives.
Future<int?> _spotifyCount(String path, http.Client? client) async {
  try {
    final count = RegExp(r'music:song_count"\s+content="(\d+)"')
        .firstMatch(await _spotifyPage(path, client))?[1];
    return count == null ? null : int.parse(count);
  } catch (_) {
    return null; // Only used to tell the user that songs are missing.
  }
}

/// Adds the songs behind [copied] Spotify song links to [playlist]. This is how
/// songs past the page limit get in: Spotify's app copies one link per song,
/// and every song has its own public page.
Future<ImportedPlaylist> addSpotifySongs(
  ImportedPlaylist playlist,
  String copied, {
  http.Client? client,
  void Function(int done, int total)? onProgress,
  bool Function()? cancelled,
  Duration retryDelay = const Duration(seconds: 3),
}) async {
  final known = playlist.spotifyIds.toSet();
  final ids = {
    for (final m in RegExp(r'track[/:]([A-Za-z0-9]{22})').allMatches(copied))
      m[1]!,
  }.difference(known).toList();
  if (ids.isEmpty) {
    throw const FormatException(
      'No new song links were copied. Follow the steps and try again',
    );
  }
  final songs = List<ImportedSong?>.filled(ids.length, null);
  var next = 0;
  var done = 0;
  Future<void> work() async {
    while (next < ids.length && !(cancelled?.call() ?? false)) {
      final index = next++;
      Map<String, dynamic>? entity;
      for (var attempt = 0; ; attempt++) {
        try {
          entity = await _spotifyEntity('track/${ids[index]}', client);
          break;
        } catch (_) {
          if (attempt == 2) {
            next = ids.length; // The others need not go on.
            rethrow;
          }
          await Future<void>.delayed(retryDelay * (attempt + 1));
        }
      }
      if (entity case {'title': final title, 'artists': final List artists}) {
        songs[index] = _jsonSong({
          'title': title,
          'artists': artists,
          'duration_ms': entity['duration'],
        });
      }
      onProgress?.call(++done, ids.length);
    }
  }

  await Future.wait([for (var i = 0; i < 4; i++) work()]);
  return ImportedPlaylist(
    playlist.name,
    [...playlist.songs, ...songs.nonNulls],
    spotifyIds: [
      ...playlist.spotifyIds,
      for (final (i, id) in ids.indexed)
        if (songs[i] != null) id,
    ],
    art: playlist.art,
    total: playlist.total,
  );
}

/// Reads CSV (Exportify), JSON (Spotify's data export or a plain list) and M3U.
/// Spotify's data export holds several playlists in one file.
List<ImportedPlaylist> parsePlaylistFile(String fileName, List<int> bytes) {
  String text;
  try {
    text = utf8.decode(bytes);
  } on FormatException {
    text = latin1.decode(bytes); // Older M3U files.
  }
  text = text.replaceFirst('\uFEFF', '');
  final dot = fileName.lastIndexOf('.');
  final name = (dot > 0 ? fileName.substring(0, dot) : fileName).replaceAll(
    '_',
    ' ',
  );
  final playlists = switch (fileName.substring(dot + 1).toLowerCase()) {
    'csv' => [ImportedPlaylist(name, _parseCsv(text))],
    'json' => _parseJson(name, jsonDecode(text)),
    _ => [ImportedPlaylist(name, _parseM3u(text))],
  }.where((p) => p.songs.isNotEmpty).toList();
  if (playlists.isEmpty) throw const FormatException('No songs found in it');
  return playlists;
}

ImportedSong? _song(Object? title, Object? artist, [Duration? duration]) {
  String clean(Object? text) =>
      '${text ?? ''}'.replaceAll('\u00A0', ' ').trim();
  if (clean(title).isEmpty) return null;
  return (
    title: clean(title),
    artist: clean(artist),
    duration: duration == null || duration <= Duration.zero ? null : duration,
  );
}

List<ImportedSong> _parseCsv(String text) {
  final rows = csvRows(text);
  if (rows.isEmpty) return const [];
  final header = [for (final cell in rows.first) cell.trim().toLowerCase()];
  int column(List<String> names) => names
      .map(header.indexOf)
      .firstWhere((index) => index >= 0, orElse: () => -1);
  final title = column(['track name', 'title', 'track', 'song', 'name']);
  final artist = column([
    'artist name(s)',
    'artist name',
    'artist names',
    'artist',
    'artists',
  ]);
  final length = column(['duration (ms)', 'track duration (ms)']);
  if (title < 0 || artist < 0) {
    throw const FormatException(
      'It needs a header row with "Track Name" and "Artist Name(s)"',
    );
  }
  return [
    for (final row in rows.skip(1))
      if (row.length > max(title, artist))
        _song(
          row[title],
          row[artist],
          length >= 0 && length < row.length
              ? Duration(milliseconds: int.tryParse(row[length]) ?? 0)
              : null,
        ),
  ].nonNulls.toList();
}

/// Quoted cells may hold commas, line breaks and doubled quotes.
List<List<String>> csvRows(String text) {
  final rows = <List<String>>[];
  var row = <String>[];
  final cell = RegExp(
    r'(?:"((?:[^"]|"")*)"|([^",\r\n][^,\r\n]*)?)(,|\r?\n|\r|$)',
  );
  for (var at = 0; at < text.length;) {
    final match = cell.matchAsPrefix(text, at);
    if (match == null) throw const FormatException('A quote is not closed');
    row.add(match[1]?.replaceAll('""', '"') ?? match[2] ?? '');
    if (match[3] != ',') {
      rows.add(row);
      row = [];
    }
    at = match.end;
  }
  if (row.isNotEmpty) rows.add(row);
  return rows;
}

List<ImportedPlaylist> _parseJson(String name, Object? json) => switch (json) {
  {'playlists': final List<dynamic> playlists} => [
    for (final playlist in playlists) ..._parseJson(name, playlist),
  ],
  final List<dynamic> rows => [
    ImportedPlaylist(name, rows.map(_jsonSong).nonNulls.toList()),
  ],
  final Map<String, dynamic> map => [
    if (map['items'] ?? map['tracks'] ?? map['songs']
        case final List<dynamic> rows)
      ImportedPlaylist(
        '${map['name'] ?? map['title'] ?? name}',
        rows.map(_jsonSong).nonNulls.toList(),
      ),
  ],
  _ => const [],
};

ImportedSong? _jsonSong(Object? row) {
  if (row is! Map) return null;
  if (row['track'] case final Map<dynamic, dynamic> track) {
    return _jsonSong(track);
  }
  final artist = row['artistName'] ?? row['artist'] ?? row['artists'];
  final length = row['duration_ms'];
  return _song(
    row['trackName'] ?? row['title'] ?? row['name'],
    artist is List
        ? artist.map((a) => a is Map ? a['name'] : a).join(', ')
        : artist,
    length is num ? Duration(milliseconds: length.round()) : null,
  );
}

List<ImportedSong> _parseM3u(String text) {
  ImportedSong? song(String label, [int seconds = 0]) {
    final dash = label.indexOf(' - ');
    return _song(
      dash > 0 ? label.substring(dash + 3) : label,
      dash > 0 ? label.substring(0, dash) : '',
      Duration(seconds: seconds),
    );
  }

  final info = RegExp(r'^#EXTINF:\s*(-?\d+)[^,]*,(.*)$');
  final songs = <ImportedSong?>[];
  ImportedSong? described;
  for (final line in const LineSplitter().convert(text).map((l) => l.trim())) {
    if (info.firstMatch(line) case final match?) {
      described = song(match[2]!, int.parse(match[1]!));
    } else if (line.isNotEmpty && !line.startsWith('#')) {
      final file = line.split(RegExp(r'[/\\]')).last;
      songs.add(described ?? song(file.replaceFirst(RegExp(r'\.\w+$'), '')));
      described = null;
    }
  }
  return songs.nonNulls.toList();
}

/// Finds each song on the enabled sources. The result lines up with [songs];
/// null means no source has it. Calls [onProgress] after every song, and stops
/// early once [cancelled] returns true. [unsure] receives the songs that were
/// not found while a source was failing. An official release beats any other
/// upload; with [officialOnly], others do not count at all. A song's upload in
/// [current] stays its match if it holds up, or if its source is down.
Future<List<Track?>> matchSongs(
  ProviderRegistry providers,
  List<ImportedSong> songs, {
  required void Function(int done, ImportedSong song) onProgress,
  required bool Function() cancelled,
  Duration retryDelay = const Duration(seconds: 2),
  Set<int>? unsure,
  bool officialOnly = false,
  List<Track>? current,
}) async {
  final found = List<Track?>.filled(songs.length, null);
  final failures = <MusicProvider, int>{};
  // Songs not found while a source was failing: they get a second try.
  final uncertain = <int>{};
  var queue = [for (var i = 0; i < songs.length; i++) i];
  var secondTry = false;
  var next = 0;
  var done = 0;

  Future<List<Track>> search(
    MusicProvider provider,
    ImportedSong song,
    bool broad,
  ) async {
    final query = provider.id == 'local'
        // Files are searched one field at a time, so use a single word.
        ? _longestWord(song.title)
        : broad
        ? '${song.title.replaceAll(_tags, '')} ${song.artist}'.trim()
        : '${firstArtist(song.artist)} ${coreTitle(song.title)}'.trim();
    for (var attempt = 0; ; attempt++) {
      try {
        final tracks = await provider
            .search(query)
            .timeout(const Duration(seconds: 30));
        failures[provider] = 0;
        return tracks;
      } catch (_) {
        if (attempt == 0 && !cancelled()) {
          await Future<void>.delayed(retryDelay);
          continue;
        }
        failures.update(provider, (n) => n + 1, ifAbsent: () => 1);
        return const [];
      }
    }
  }

  Future<void> work() async {
    while (next < queue.length && !cancelled()) {
      final index = queue[next++];
      final song = songs[index];
      final now = current?[index];
      final sources = [
        ...providers.enabled.where((p) => p.id == now?.providerId),
        ...providers.enabled.where((p) => p.id != now?.providerId),
      ];
      (Track, int)? best;
      for (final broad in [false, true]) {
        for (final provider in sources) {
          // A source that keeps failing would only slow the rest down.
          if ((failures[provider] ?? 0) >= 3) {
            uncertain.add(index);
            continue;
          }
          for (final track in await search(provider, song, broad)) {
            final score = broad
                ? broadScore(song, track)
                : matchScore(song, track);
            if (score == null) continue;
            final official = track.official || track.providerId == 'local';
            if (officialOnly && !official) continue;
            final rank = track.id == now?.id
                ? -1
                : official
                ? score
                : score + 1000;
            if (best == null || rank < best.$2) best = (track, rank);
          }
          if ((failures[provider] ?? 0) > 0) uncertain.add(index);
          if (best != null && best.$2 <= 5) break;
        }
        if (best != null || cancelled()) break;
      }
      if (now != null &&
          best?.$1.id != now.id &&
          sources.any(
            (p) => p.id == now.providerId && (failures[p] ?? 0) > 0,
          )) {
        best = null;
      }
      found[index] = best == null ? null : asImported(song, best.$1);
      if (found[index] != null || secondTry || !uncertain.contains(index)) {
        onProgress(++done, song);
      }
    }
  }

  // A few at a time: free servers refuse bursts.
  await Future.wait([for (var i = 0; i < 3; i++) work()]);
  queue = [
    for (final i in uncertain)
      if (found[i] == null) i,
  ];
  if (queue.isNotEmpty && !cancelled()) {
    await Future<void>.delayed(retryDelay * 5);
    failures.clear();
    uncertain.clear();
    secondTry = true;
    next = 0;
    await Future.wait([for (var i = 0; i < 3; i++) work()]);
  }
  unsure?.addAll(uncertain.where((i) => found[i] == null));
  return found;
}

/// The playlist's own wording is cleaner than an upload's title.
Track asImported(ImportedSong song, Track track) => track.providerId == 'local'
    ? track
    : Track(
        id: track.id,
        providerId: track.providerId,
        title: song.title,
        artist: song.artist.isEmpty ? track.artist : song.artist,
        album: track.album,
        duration: track.duration,
        uri: track.uri,
        art: track.art,
      );

const _versions = {
  'live', 'cover', 'covers', 'remix', 'karaoke', 'instrumental', 'acoustic', //
  'sped', 'slowed', 'reverb', 'nightcore', '8d', 'reaction', 'tutorial',
  'podcast',
  'speech',
  'motivational',
  'tribute',
  'mashup',
  'react',
  'reacts',
  'reacting',
  'lesson',
  'lessons',
  'interview',
  'trailer',
  'acapella',
  'parody',
  'demo',
  'concert',
  'concerts',
  'loop',
  'hour',
};

/// Never what somebody looks for, unless they say so.
const _unwanted = {
  'remix', 'remixes', 'mashup', 'mashups', 'slowed', 'reverb', 'sped', //
  'podcast', 'podcasts', 'speech', 'speeches', 'motivational', 'cover',
  'covers', 'karaoke',
};

/// Whether the title or uploader of [track] gives away a remix, a cover, a
/// podcast or the like that [wanted] does not mention.
bool isUnwanted(Track track, String wanted) => {
  ..._words(track.title),
  ..._words(track.artist),
}.intersection(_unwanted).difference(_words(wanted)).isNotEmpty;

bool sameArtist(String a, String b) => setEquals(_words(a), _words(b));

/// Marks someone else's version, but only in an upload's title: a playlist may
/// ask for a "Radio Edit" that the upload does not mention.
const _remakes = {
  'bootleg', 'flip', 'edit', 'rmx', 'vip', 'remake', 'refix', 'rework', //
  'dub', 'mix', 'unreleased', 'snippet', 'preview', 'dj',
};

const _filler = {
  'official', 'video', 'audio', 'music', 'lyric', 'lyrics', 'visualizer', //
  'hd', 'hq', '4k', 'feat', 'ft', 'featuring', 'with', 'and', 'the', 'explicit',
  'remaster', 'remastered', 'original', 'version', 'mv', 'prod', 'topic',
  'by',
};

/// Says nothing about the recording in a stranger's upload.
const _harmless = {
  ..._filler, 'mp3', 'wav', 'm4a', 'clip', 'officiel', 'full', 'song', //
  'single', 'free', 'download', 'dl', 'high', 'quality', '320kbps', 'x',
  'main', 'spotisaver',
};

/// SoundCloud and Audius: full of edits, covers and songs under a wrong name.
const _uploads = {'soundcloud', 'audius'};

/// Whether a stranger's upload says something that [song] does not, such as
/// "432", "only drums" or "type beat". No list of such words is ever complete,
/// so whatever is not known to be harmless counts. "Song (Artist)" is how covers
/// are named.
bool _isAltered(ImportedSong song, Track track) {
  if (track.official || !_uploads.contains(track.providerId)) return false;
  final known = {..._harmless, ..._words(song.title), ..._words(song.artist)};
  final artist = _words(firstArtist(song.artist)).difference(_filler);
  final title = track.title.replaceFirst(
    // Its producer, or the film it is from.
    RegExp(r'[(\[]?\b(?:prod|from)\b.*$', caseSensitive: false),
    '',
  );
  if (_words(title)
      .difference(known)
      // Years and the numbers of files.
      .any((word) => !RegExp(r'^((19|20)\d\d|\d{5,})$').hasMatch(word))) {
    return true;
  }
  // Without the artist in the title, the rest is what names them.
  final bare = title.replaceAll(RegExp(r'[(\[][^)\]]*[)\]]'), '');
  if (artist.isEmpty || _words(bare).containsAll(artist)) return false;
  final by = _words(track.artist).difference(_filler);
  return by.containsAll(artist)
      ? by.difference(known).isNotEmpty
      : !by.join().contains(artist.join());
}

/// Whether the uploader or the title of [track] names [artist]. The song's own
/// [title] does not count: "Killer Queen" need not be by Queen.
bool _namesArtist(Track track, String artist, Set<String> title) {
  final words = _words(artist).difference({'and'});
  final uploader = _words(track.artist);
  if ({
    ...uploader,
    ..._words(track.title).difference(title),
  }.containsAll(words)) {
    return true;
  }
  // "AdeleVEVO"
  final name = words.join();
  return name.length >= 4 && uploader.join().contains(name);
}

/// The parts of an upload's title that may be the song's name, without what
/// says nothing about it.
Iterable<Set<String>> _names(ImportedSong song, Track track) {
  final noise = {
    ..._filler,
    ..._words(song.artist).difference(_words(song.title)),
  };
  return track.title
      .split(
        RegExp(
          r'[()\[\]|]|\s[-–—]\s|\b(?:feat|ft|featuring|prod)\b',
          caseSensitive: false,
        ),
      )
      .map((part) => _words(part).difference(noise))
      .where((words) => words.isNotEmpty);
}

/// Whether [track] is called what [song] is: "Hello Goodbye" is not "Hello".
bool _sameTitle(ImportedSong song, Track track) {
  final core = _words(coreTitle(song.title));
  final title = core.difference(_filler);
  if (title.isEmpty) return _words(track.title).containsAll(core);
  final all = _words(song.title);
  return _names(
    song,
    track,
  ).any((name) => name.containsAll(title) && all.containsAll(name));
}

/// [track] with its title and artist the right way round: uploads are called
/// "Song - Artist" about as often as "Artist - Song".
Track _oriented(ImportedSong song, Track track) {
  final title = _words(coreTitle(song.title)).difference(_filler);
  final artist = _words(firstArtist(song.artist));
  final (called, by) = (_words(track.title), _words(track.artist));
  if (title.isEmpty ||
      artist.isEmpty ||
      called.containsAll(title) ||
      !by.containsAll(title) ||
      !called.containsAll(artist)) {
    return track;
  }
  return Track(
    id: track.id,
    providerId: track.providerId,
    title: track.artist,
    artist: track.title,
    duration: track.duration,
    uri: track.uri,
    official: track.official,
  );
}

/// How far [upload] is from [song], in seconds of length plus a penalty for
/// unexpected words; null if it is a different song or another version of it.
int? matchScore(ImportedSong song, Track upload) {
  final track = _oriented(song, upload);
  final title = _words(coreTitle(song.title));
  final wanted = {..._words(song.title), ..._words(song.artist)};
  final foundTitle = _words(track.title);
  if (title.isEmpty || !_sameTitle(song, track)) return null;
  if (!_namesArtist(track, firstArtist(song.artist), _words(song.title))) {
    return null;
  }
  if (_otherVersion(song, track) || _isAltered(song, track)) return null;
  final extra = foundTitle.difference(wanted);
  var off = 5;
  if ((song.duration, track.duration) case (final a?, final b?)) {
    off = (a - b).inSeconds.abs();
    // Among edits only the album's length will do.
    if (off > (_uploads.contains(track.providerId) ? 5 : lengthTolerance)) {
      return null;
    }
  } else if (track.duration case final length? when length.inSeconds <= 31) {
    return null; // A clip, most likely.
  } else if (song.duration != null && track.providerId != 'local') {
    return null; // Nothing to check it by.
  }
  return off + 3 * extra.difference(_filler).length;
}

/// Whether [track] is a plain song: no cover, live take, reaction or the like.
bool isPlainVersion(Track track) =>
    _words(track.title).intersection({..._versions, ..._remakes}).isEmpty;

/// A live take for a studio song, or the original for a remix.
bool _otherVersion(ImportedSong song, Track track) {
  final wanted = {..._words(song.title), ..._words(song.artist)};
  final foundTitle = _words(track.title);
  return isUnwanted(track, '${song.title} ${song.artist}') ||
      foundTitle
          .difference(wanted)
          .any((w) => _versions.contains(w) || _remakes.contains(w)) ||
      // "Super Slowed" is not "Slowed".
      foundTitle.contains('slowed') &&
          foundTitle
              .difference(wanted)
              .any(const {'super', 'ultra', 'very'}.contains) ||
      _words(song.title)
          .intersection(_versions)
          .difference({...foundTitle, ..._words(track.artist)})
          .isNotEmpty;
}

/// Like [matchScore] for titles that are worded differently: half of the title
/// and any one of the artists will do, but then the length has to agree.
int? broadScore(ImportedSong song, Track upload) {
  final track = _oriented(song, upload);
  if ((song.duration, track.duration) case (final a?, final b?)) {
    final off = (a - b).inSeconds.abs();
    // The same name and artist may be a shorter or longer edit.
    final name = _words(track.title)
        .difference(_filler)
        .difference(_words(song.artist));
    final sameName = [
      coreTitle(song.title),
      song.title,
    ].any((t) => setEquals(name, _words(t).difference(_filler)));
    if (off > (sameName ? lengthTolerance : 5) ||
        _otherVersion(song, track) ||
        _isAltered(song, track)) {
      return null;
    }
    final all = _words(song.title);
    final title = all.difference(_filler);
    final hasArtist = artistNames(song.artist)
        .any((artist) => _namesArtist(track, artist, all));
    final hasTitle =
        _sameTitle(song, track) ||
        _names(song, track).any(
          (name) => all.containsAll(name) && name.length * 2 >= title.length,
        );
    return hasArtist && hasTitle && title.isNotEmpty ? off : null;
  }
  return null;
}

/// "(feat. …)", "- Remastered 2011", "- Single Version": not part of the name.
final _tags = RegExp(
  r'\s*[(\[][^)\]]*\b(?:remaster(?:ed)?|feat|ft|featuring|(?:single|album) version)\b[^)\]]*[)\]]'
  r'|\s+-\s+[^-]*\b(?:remaster(?:ed)?|(?:single|album) version)\b.*$'
  r'|\s+(?:feat|ft)\.\s.*$',
  caseSensitive: false,
);

/// The name without "(feat. …)", "[From …]" or "- Remastered 2011".
String coreTitle(String title) {
  final core = title
      .replaceAll(_tags, '')
      .replaceAll(RegExp(r'\s*[(\[][^)\]]*[)\]]'), '')
      .replaceFirst(RegExp(r'\s+-\s+.*$'), '')
      .trim();
  return core.isEmpty ? title : core;
}

/// The names in "A, B; C".
/// shortcut: only the two best-known names with a comma stay whole, add others
/// as they turn up.
List<String> artistNames(String artists) => artists
    .split(
      RegExp(
        r'[,;](?!\s*(?:the creator\b|wind (?:&|and) fire\b))',
        caseSensitive: false,
      ),
    )
    .map((name) => name.trim())
    .where((name) => name.isNotEmpty)
    .toList();

String firstArtist(String artists) => artistNames(artists).firstOrNull ?? '';

String _longestWord(String title) => RegExp(r'[\p{L}\p{N}]+', unicode: true)
    .allMatches(coreTitle(title))
    .map((m) => m[0]!)
    .fold(title, (best, w) {
      return best == title || w.length > best.length ? w : best;
    });

const _accented = 'àáâãäåçèéêëìíîïñòóôõöøùúûüýÿšžčćğışřěůńłśźżąę';
const _plain = 'aaaaaaceeeeiiiinoooooouuuuyyszccgisreunlszzae';

Set<String> _words(String text) {
  final folded = text
      .toLowerCase()
      .replaceAll(RegExp("['’‘`]"), '')
      .split('')
      .map((c) {
        final i = _accented.indexOf(c);
        return i < 0 ? c : _plain[i];
      })
      .join();
  return {
    for (final m in RegExp(r'[\p{L}\p{N}]+', unicode: true).allMatches(folded))
      m[0]!,
  };
}
