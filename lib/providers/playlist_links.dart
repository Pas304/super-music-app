import 'dart:convert';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:http/http.dart' as http;

import '../core/models.dart';
import 'invidious_piped_provider.dart';
import 'music_provider.dart';
import 'playlist_import.dart';

const _timeout = Duration(seconds: 20);

/// Reads the public playlist or album behind a link from Spotify, YouTube
/// (Music) or Apple Music. None of them needs an account.
Future<ImportedPlaylist> fetchPlaylist(
  String link, {
  http.Client? client,
}) async {
  final own = client ?? http.Client();
  try {
    if (RegExp(r'spotify(\.com/|:)').hasMatch(link)) {
      return await fetchSpotify(link, own);
    }
    if (RegExp(
          r'music\.apple\.com/(?:([a-z]{2})/)?(playlist|album)/'
          r'(?:[^/?#\s]+/)?(pl\.[\w-]+|\d+)',
        ).firstMatch(link)
        case final match?) {
      return await _apple('${match[1] ?? 'us'}/${match[2]}/${match[3]}', own);
    }
    if (RegExp(
          r'(?:youtube\.com|youtu\.be)/\S*?(?:[?&]list=|browse/VL)([\w-]+)',
        ).firstMatch(link)
        case final match?) {
      return await _youTube(match[1]!, own);
    }
  } finally {
    if (client == null) own.close();
  }
  throw const FormatException(
    'Paste a link to a public playlist or album from Spotify, YouTube Music or '
    'Apple Music',
  );
}

Future<ImportedPlaylist> _youTube(String list, http.Client client) async {
  Future<Object?> page([String? more]) => kIsWeb
      ? getJson(
          client,
          relay({'youtube': list, 'more': ?more}),
          timeout: _timeout,
        )
      : getJson(
          client,
          Uri.https('music.youtube.com', '/youtubei/v1/browse', {
            'prettyPrint': 'false',
          }),
          body: {
            'context': musicContext,
            if (more == null) 'browseId': 'VL$list' else 'continuation': more,
          },
          timeout: _timeout,
        );

  var json = await page();
  final header = allUnder(json, 'musicResponsiveHeaderRenderer').firstOrNull;
  // What is below the playlist's own shelf are suggestions.
  final shelf = allUnder(json, 'musicPlaylistShelfRenderer').firstOrNull;
  if (shelf == null) {
    throw const ProviderException(
      'YouTube did not show this playlist. Check that it is public',
    );
  }
  final songs = <ImportedSong>[];
  final arts = <String?>[];
  final videos = <int>{};
  json = shelf;
  final seen = <String>{};
  while (true) {
    for (final row in allUnder(json, 'musicResponsiveListItemRenderer')) {
      final type = allUnder(row, 'musicVideoType').firstOrNull;
      final song = _youTubeSong(row as Map, type);
      if (song == null) continue;
      final isStudio = type == 'MUSIC_VIDEO_TYPE_ATV';
      if (!isStudio) videos.add(songs.length);
      songs.add(song);
      arts.add(isStudio ? _picture(row['thumbnail']) : null);
    }
    final more = allUnder(
      json,
      'continuationItemRenderer',
    ).expand((item) => allUnder(item, 'token')).firstOrNull;
    if (more is! String || !seen.add(more)) break;
    json = await page(more);
  }
  // An album comes without a header, but its songs name it and have its cover.
  final album = switch (allUnder(shelf, 'flexColumns').firstOrNull) {
    [_, _, final column, ...] => column,
    _ => null,
  };
  final name = _runs(header is Map ? header['title'] : album)
      .map((r) => r['text'])
      .join();
  return ImportedPlaylist(
    name.isEmpty ? 'YouTube playlist' : name,
    songs,
    art: header is Map
        ? _picture(header['thumbnail'])
        : arts.nonNulls.firstOrNull,
    arts: arts,
    videos: videos,
  );
}

ImportedSong? _youTubeSong(Map row, Object? type) {
  if (type == 'MUSIC_VIDEO_TYPE_PODCAST_EPISODE') return null;
  final columns = row['flexColumns'];
  if (columns is! List || columns.length < 2) return null;
  String text(Iterable<Map> runs) => runs.map((r) => r['text']).join();
  final by = _runs(columns[1]);
  final linked = [
    for (final run in by)
      if (run['navigationEndpoint'] != null) '${run['text']}',
  ];
  var title = text(_runs(columns[0])).trim();
  var artist = linked.isEmpty ? text(by).trim() : linked.join(', ');
  if (title.isEmpty) return null;
  if (type != 'MUSIC_VIDEO_TYPE_ATV') {
    // "Artist - Song (Official Video)", by whoever uploaded it. For official
    // videos the artist is known, so "Song - Remix" stays whole.
    final parsed = parseVideoTitle(title, artist);
    if (type == 'MUSIC_VIDEO_TYPE_UGC' ||
        artist.toLowerCase().contains(parsed.artist.toLowerCase())) {
      title = parsed.title;
      if (type == 'MUSIC_VIDEO_TYPE_UGC') artist = parsed.artist;
    }
  }
  final time = text(_runs(row['fixedColumns']));
  return (
    title: title,
    artist: artist,
    duration: RegExp(r'^\d+(:\d\d)+$').hasMatch(time)
        ? Duration(
            seconds: time
                .split(':')
                .fold(0, (sum, part) => sum * 60 + int.parse(part)),
          )
        : null,
  );
}

/// The largest of the thumbnails in [node].
String? _picture(Object? node) =>
    switch (allUnder(node, 'thumbnails').firstOrNull) {
      [..., {'url': final String url}] => url,
      _ => null,
    };

Iterable<Map> _runs(Object? node) =>
    allUnder(node, 'runs').expand((runs) => (runs as List).cast<Map>());

/// Every value under [key] in [node], in order.
Iterable<Object?> allUnder(Object? node, String key) sync* {
  if (node is List) {
    for (final item in node) {
      yield* allUnder(item, key);
    }
  } else if (node is Map) {
    for (final MapEntry(key: name, :value) in node.entries) {
      if (name == key) {
        yield value;
      } else {
        yield* allUnder(value, key);
      }
    }
  }
}

Future<ImportedPlaylist> _apple(String path, http.Client client) async {
  final Object? json;
  try {
    json = kIsWeb
        ? await getJson(client, relay({'apple': path}), timeout: _timeout)
        : await _applePage(path, client);
  } on ProviderException catch (error) {
    if (error.statusCode != 404) rethrow;
    throw const ProviderException(
      'Apple Music did not show this playlist. Check that it is public',
    );
  }
  if (json case {
    'data': [{'data': {'sections': final List<dynamic> sections}}, ...],
  }) {
    Iterable<Map> items(String kind) => sections
        .cast<Map>()
        .where((s) => s['itemKind'] == kind)
        .expand((s) => (s['items'] as List).cast<Map>());
    if (items('containerDetailHeaderLockup').firstOrNull
        case {'title': final String name} && final head) {
      final art = _appleArt(head);
      final rows = items('trackLockup').where((t) => t['title'] is String);
      return ImportedPlaylist(
        name,
        [
          for (final row in rows)
            (
              title: row['title'] as String,
              artist: row['artistName'] as String? ?? '',
              duration: switch (row['duration']) {
                final int ms when ms > 0 => Duration(milliseconds: ms),
                _ => null,
              },
            ),
        ],
        art: art,
        // The songs of an album only have the album's cover.
        arts: [for (final row in rows) _appleArt(row) ?? art],
        total: head['trackCount'] as int?,
      );
    }
  }
  throw const ProviderException('Apple Music changed its page');
}

Future<Object?> _applePage(String path, http.Client client) async {
  final response = await client
      .get(Uri.https('music.apple.com', '/$path'), headers: agentHeader)
      .timeout(_timeout);
  if (response.statusCode != 200) {
    throw ProviderException(
      'Apple Music returned ${response.statusCode}',
      statusCode: response.statusCode,
    );
  }
  final data = RegExp(
    r'<script[^>]*id="serialized-server-data"[^>]*>(.*?)</script>',
    dotAll: true,
  ).firstMatch(utf8.decode(response.bodyBytes))?[1];
  return data == null ? null : jsonDecode(data);
}

String? _appleArt(Map item) => switch (item['artwork']) {
  {'dictionary': {'url': final String url}} =>
    url.replaceFirst('{w}x{h}', '600x600').replaceFirst('{f}', 'jpg'),
  _ => null,
};
