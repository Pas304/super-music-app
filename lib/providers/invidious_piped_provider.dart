import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:http/http.dart' as http;

import '../core/models.dart';
import 'music_provider.dart';

typedef _Instance = ({Uri base, bool piped});

/// Songs from YouTube Music's own search, with audio through volunteer-run
/// Piped and Invidious servers.
///
/// Many of them switch their API off, so nothing here relies on a single one:
/// the first to answer is kept until it fails, then all are tried again.
class InvidiousPipedProvider
    implements
        MusicProvider,
        CollectionProvider,
        ConfigurableProvider,
        PreparingProvider,
        RadioProvider,
        LookupProvider,
        BandwidthProvider {
  InvidiousPipedProvider({http.Client? client})
    : _client = client ?? http.Client();

  final http.Client _client;

  static final _public = <_Instance>[
    for (final host in ['api.piped.private.coffee', 'pipedapi.ducks.party'])
      (base: Uri.https(host), piped: true),
    (base: Uri.https('yt.chocolatemoo53.com'), piped: false),
  ];

  /// Searching and streaming are separate: some servers only offer the former.
  _Instance? _searcher, _streamer;
  List<_Instance>? _listed;
  DateTime? _streamsFailedAt;

  @override
  bool dataSaver = false;

  String _config = '';
  @override
  String get config => _config;
  @override
  set config(String value) {
    final uri = Uri.tryParse(value);
    if (value.isNotEmpty &&
        (uri == null ||
            !(uri.isScheme('https') || uri.isScheme('http')) ||
            uri.host.isEmpty)) {
      throw const FormatException('Enter an address like https://example.com');
    }
    _config = value;
    _searcher = _streamer = _streamsFailedAt = null;
  }

  @override
  String get configLabel => 'Your Piped API or Invidious address';
  @override
  String get configHelp =>
      'Optional. Tried before the public servers, which often refuse audio.';

  @override
  String get id => 'invidious_piped';
  @override
  String get name => 'YouTube Music';

  @override
  Future<List<Track>> search(String query) async {
    final tracks = await _official(query)
        .catchError((_) => _searchServers(query));
    if (!looksUpLate && tracks.isNotEmpty) _requireStreams(tracks.first);
    return tracks;
  }

  /// From YouTube's official embedding service, which does not say the length.
  @override
  Future<Track?> lookup(Track track) async {
    try {
      final video = await getJson(
        _client,
        Uri.https('www.youtube.com', '/oembed', {
          'format': 'json',
          'url': 'https://www.youtube.com/watch?v=${track.uri}',
        }),
      ) as Map;
      return _track(
        track.uri,
        '${video['title']}',
        '${video['author_name']}',
        track.duration?.inSeconds ?? 0,
        track.art,
      );
    } on ProviderException catch (error) {
      // Removed, private or not allowed outside YouTube.
      if (const {400, 401, 403, 404}.contains(error.statusCode)) return null;
      rethrow;
    }
  }

  /// The "Songs" of YouTube Music: studio versions that labels delivered.
  Future<List<Track>> _official(String query) async {
    if (kIsWeb) {
      return parseMusicSongs(await getJson(_client, relay({'music': query})));
    }
    return parseMusicSongs(
      await getJson(
        _client,
        Uri.https('music.youtube.com', '/youtubei/v1/search', {
          'prettyPrint': 'false',
        }),
        body: {
          'context': musicContext,
          'query': query,
          'params': 'EgWKAQIIAWoKEAkQBRAKEAMQBA==',
        },
      ),
    );
  }

  Future<List<Track>> _searchServers(String query) => _search((server) async {
    final rows = server.piped
        ? (await _get(server, 'search', {'q': query, 'filter': 'music_songs'})
              as Map)['items']
        : await _get(server, 'api/v1/search', {'q': query, 'type': 'video'});
    return _tracks(rows, server);
  });

  bool get _failedLately {
    final failed = _streamsFailedAt;
    return failed != null &&
        DateTime.now().difference(failed) < const Duration(minutes: 5);
  }

  /// Results that cannot be played are worse than none, so say so up front.
  /// The first search does not wait to find out.
  void _requireStreams(Track sample) {
    if (_streamer != null) return;
    if (!_failedLately) {
      // Remembered by resolve.
      return abortable(null, () => resolve(sample).ignore());
    }
    throw const ProviderException(
      'no public server is providing audio right now. '
      'You can add your own server in Settings',
    );
  }

  @override
  Future<List<Collection>> searchCollections(String query) =>
      _search((server) async {
        // Invidious only knows channels and playlists, by whoever made them.
        if (!server.piped) throw const ProviderException('no albums');
        Future<List<Collection>> find(CollectionKind kind) async {
          final artist = kind == CollectionKind.artist;
          final json = await _get(server, 'search', {
            'q': query,
            'filter': artist ? 'music_artists' : 'music_albums',
          }) as Map;
          return [
            for (final r in (json['items'] as List).cast<Map>().take(4))
              Collection(
                // "/playlist?list=ID" or "/channel/ID".
                id: (r['url'] as String).split(RegExp('[/=]')).last,
                providerId: id,
                title: r['name'] as String,
                kind: kind,
              ),
          ];
        }

        return [
          ...await find(CollectionKind.artist),
          ...await find(CollectionKind.album),
        ];
      });

  @override
  Future<List<Track>> tracksIn(Collection collection) => _search((
    server,
  ) async {
    final artist = collection.kind == CollectionKind.artist;
    final path = server.piped
        ? '${artist ? 'channel' : 'playlists'}/${collection.id}'
        : artist
        ? 'api/v1/channels/${collection.id}/videos'
        : 'api/v1/playlists/${collection.id}';
    final json = await _get(server, path) as Map;
    return _tracks(json[server.piped ? 'relatedStreams' : 'videos'], server);
  });

  @override
  Future<Uri> resolve(Track track) async {
    try {
      try {
        return await _resolve(track);
      } on TimeoutException {
        // By now the server may have it at hand.
        return await _resolve(track);
      }
    } catch (_) {
      // One missing song says nothing about a server that gave others.
      if (_streamer == null) _streamsFailedAt = DateTime.now();
      rethrow;
    }
  }

  @override
  Future<(Uri, Duration)> prepare(Track track) async {
    final uri = await resolve(track);
    final end = int.tryParse(uri.queryParameters['expire'] ?? '');
    return (
      uri,
      end == null
          ? const Duration(hours: 1)
          : DateTime.fromMillisecondsSinceEpoch(end * 1000)
                    .difference(DateTime.now()) -
                const Duration(minutes: 30),
    );
  }

  Future<Uri> _resolve(Track track) async {
    final (server, uri) = await _first(_streamer, (server) async {
      final json = await _get(
        server,
        server.piped ? 'streams/${track.uri}' : 'api/v1/videos/${track.uri}',
        // Direct links only work from the server's own address.
        server.piped ? const {} : const {'local': 'true'},
        const Duration(milliseconds: 2500),
      ) as Map;
      final seconds = json[server.piped ? 'duration' : 'lengthSeconds'];
      if (seconds is num &&
          isWrongLength(track.duration, Duration(seconds: seconds.round()))) {
        throw const ProviderException('it has another length');
      }
      final formats =
          (json[server.piped ? 'audioStreams' : 'adaptiveFormats'] as List)
              .cast<Map<String, dynamic>>()
              .where(
                // Safari cannot play every WebM file.
                (f) => '${f['mimeType'] ?? f['type']}'.startsWith(
                  kIsWeb ? 'audio/mp4' : 'audio/',
                ),
              )
              .toList()
            ..sort((a, b) => _bitrate(b).compareTo(_bitrate(a)));
      // The best one, or with Data Saver the best up to about 128 kbps.
      final format = dataSaver
          ? formats.firstWhere(
              (f) => _bitrate(f) <= 140000,
              orElse: () => formats.last,
            )
          : formats.first;
      // Invidious may return a path on its own host.
      return server.base.resolve(format['url'] as String);
    });
    _streamer = server;
    return uri;
  }

  @override
  Future<List<Track>> similar(Track track) async {
    final (_, tracks) = await _first(_streamer, (server) async {
      final json = await _get(
        server,
        server.piped ? 'streams/${track.uri}' : 'api/v1/videos/${track.uri}',
      ) as Map;
      final rows =
          json[server.piped ? 'relatedStreams' : 'recommendedVideos'] as List;
      return _tracks([
        for (final r in rows.cast<Map<String, dynamic>>())
          // Recommendations are any kind of video: keep those named like songs.
          if (_dash.hasMatch('${r['title']}') ||
              '${r['uploaderName'] ?? r['author']}'.endsWith(' - Topic'))
            r,
      ], server);
    });
    return tracks;
  }

  int _bitrate(Map<String, dynamic> format) =>
      int.tryParse('${format['bitrate']}') ?? 0;

  List<Track> _tracks(Object? rows, _Instance server) => [
    for (final r in (rows as List).cast<Map<String, dynamic>>())
      if ((server.piped
              ? Uri.parse(r['url'] as String? ?? '').queryParameters['v']
              : r['videoId'])
          case final String videoId)
        _track(
          videoId,
          r['title'] as String,
          (server.piped ? r['uploaderName'] : r['author']) as String? ?? '',
          ((server.piped ? r['duration'] : r['lengthSeconds']) as num?)
                  ?.round() ??
              0,
          server.piped
              ? r['thumbnail'] as String?
              : _thumbnail(r['videoThumbnails'], server),
        ),
  ];

  Track _track(
    String videoId,
    String title,
    String author,
    int seconds,
    String? art,
  ) {
    final song = parseVideoTitle(title, author);
    return Track(
      id: '$id:$videoId',
      providerId: id,
      title: song.title,
      artist: song.artist,
      album: 'YouTube',
      duration: seconds > 0 ? Duration(seconds: seconds) : null,
      uri: videoId,
      art: art,
    );
  }

  String? _thumbnail(Object? sizes, _Instance server) {
    if (sizes is! List || sizes.isEmpty) return null;
    final best = sizes.cast<Map<String, dynamic>>().firstWhere(
      (s) => s['quality'] == 'medium',
      orElse: () => sizes.last as Map<String, dynamic>,
    );
    return server.base.resolve(best['url'] as String).toString();
  }

  Future<T> _search<T>(Future<T> Function(_Instance server) ask) async {
    final (server, value) = await _first(_searcher, ask);
    _searcher = server;
    return value;
  }

  /// Asks the known-good server, then the user's own, then all public ones at
  /// once, taking the first that succeeds.
  Future<(_Instance, T)> _first<T>(
    _Instance? known,
    Future<T> Function(_Instance server) ask,
  ) async {
    final own = Uri.tryParse(_config);
    final groups = [
      if (known != null) [known],
      if (_config.isNotEmpty)
        [(base: own!, piped: true), (base: own, piped: false)],
      _public,
      const <_Instance>[], // Stands for the list, which only then is fetched.
    ];
    var slow = false;
    for (var group in groups) {
      if (group.isEmpty) {
        group = _listed ??= await abortable(null, _fetchList) ?? const [];
        if (group.isEmpty) continue;
      }
      final winner = Completer<(_Instance, T)?>();
      var pending = group.length;
      for (final server in group) {
        // Future.sync: an unexpected reply must count as that server failing.
        unawaited(
          Future.sync(() => ask(server)).then(
            (value) {
              if (!winner.isCompleted) winner.complete((server, value));
            },
            onError: (error) {
              slow |= error is TimeoutException;
              if (--pending == 0) winner.complete(null);
            },
          ),
        );
      }
      if (await winner.future case final result?) return result;
    }
    if (slow) throw TimeoutException('The servers take too long to answer');
    throw const ProviderException('no public server is answering right now');
  }

  /// Adds servers from the official list whose operators offer their API.
  Future<List<_Instance>?> _fetchList() async {
    try {
      final list = await getJson(
        _client,
        Uri.https('api.invidious.io', '/instances.json'),
      ) as List;
      return [
        for (final entry in list.cast<List<dynamic>>())
          if (entry[1] case {
            'api': true,
            'type': 'https',
            'uri': final String uri,
          })
            (base: Uri.parse(uri), piped: false),
      ];
    } catch (_) {
      return null;
    }
  }

  Future<Object?> _get(
    _Instance server,
    String path, [
    Map<String, String> query = const {},
    Duration timeout = const Duration(seconds: 6),
  ]) => getJson(
    _client,
    server.base.replace(
      path: '${server.base.path.replaceFirst(RegExp(r'/$'), '')}/$path',
      queryParameters: query.isEmpty ? null : query,
    ),
    timeout: timeout,
  );
}

/// Says to YouTube Music which kind of answer is wanted.
const musicContext = {
  'client': {
    'clientName': 'WEB_REMIX',
    'clientVersion': '1.20240101.01.00',
    'hl': 'en',
  },
};

/// The songs in an answer of YouTube Music's search.
List<Track> parseMusicSongs(Object? json) {
  final songs = <Track>[];
  void walk(Object? node) {
    if (node is List) return node.forEach(walk);
    if (node is! Map) return;
    final row = node['musicResponsiveListItemRenderer'];
    if (row == null) return node.values.forEach(walk);
    if (row case {
      'playlistItemData': {'videoId': final String videoId},
      'flexColumns': [final title, final about, ...],
    }) {
      List<Map> runs(Object? column) => switch (column) {
        {
          'musicResponsiveListItemFlexColumnRenderer': {
            'text': {'runs': final List<dynamic> runs},
          },
        } =>
          runs.cast<Map>(),
        _ => const [],
      };
      // "Artist, Artist • Album • 3:44", with links on artists and album.
      final parts = runs(about);
      Iterable<String> linked(String prefix) => parts
          .where(
            (r) => switch (r['navigationEndpoint']) {
              {'browseEndpoint': {'browseId': final String id}} =>
                id.startsWith(prefix),
              _ => false,
            },
          )
          .map((r) => '${r['text']}');
      final name = runs(title).map((r) => r['text']).join();
      final artists = linked('UC').join(', ');
      final time = RegExp(r'^(?:(\d+):)?(\d+):(\d\d)$')
          .firstMatch('${parts.lastOrNull?['text']}');
      if (name.isEmpty || time == null) return;
      songs.add(
        Track(
          id: 'invidious_piped:$videoId',
          providerId: 'invidious_piped',
          title: name,
          artist: artists.isEmpty ? '${parts.first['text']}' : artists,
          album: linked('MPRE').firstOrNull ?? 'YouTube Music',
          duration: Duration(
            hours: int.parse(time[1] ?? '0'),
            minutes: int.parse(time[2]!),
            seconds: int.parse(time[3]!),
          ),
          uri: videoId,
          art: switch (row['thumbnail']) {
            {
              'musicThumbnailRenderer': {
                'thumbnail': {'thumbnails': [..., {'url': final String url}]},
              },
            } =>
              url,
            _ => null,
          },
          official: true,
        ),
      );
    }
  }

  walk(json);
  return songs;
}

final _noise = RegExp(
  r'\s*[(\[](?![^)\]]*\b(?:live|cover|remix|karaoke|instrumental|acoustic|slowed|sped)\b)'
  r'[^)\]]*\b(official|video|audio|lyrics?|visuali[sz]er|hd|hq|4k)\b[^)\]]*[)\]]',
  caseSensitive: false,
);

final _dash = RegExp(' [-–—] ');

/// "Artist - Song (Official Video)" to its parts, so lyrics can be found.
({String artist, String title}) parseVideoTitle(String title, String author) {
  final clean = title.replaceAll(_noise, '').trim();
  final channel = author.replaceFirst(RegExp(r' - Topic$'), '').trim();
  final dash = clean.indexOf(_dash);
  if (dash > 0 && dash + 3 < clean.length) {
    return (
      artist: clean.substring(0, dash).trim(),
      title: clean.substring(dash + 3).trim(),
    );
  }
  return (
    artist: channel.isEmpty ? 'Unknown artist' : channel,
    title: clean.isEmpty ? title : clean,
  );
}
