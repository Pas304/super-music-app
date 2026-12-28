import 'package:http/http.dart' as http;

import '../core/models.dart';
import 'music_provider.dart';

/// Audius: free streaming of music uploaded by the artists, no key needed.
class AudiusProvider
    implements
        MusicProvider,
        PreparingProvider,
        DiscoveryProvider,
        CollectionProvider,
        RadioProvider,
        LookupProvider,
        ChartsProvider {
  AudiusProvider({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;

  @override
  String get id => 'audius';
  @override
  String get name => 'Audius';

  @override
  Future<List<Track>> search(String query) async =>
      _tracks(await _get('tracks/search', {'query': query, 'limit': '30'}));

  @override
  Future<List<Track>> discover() async =>
      _tracks(await _get('tracks/trending', {'limit': '30'}));

  @override
  Future<List<Track>> topInGenre(String genre) async =>
      _tracks(await _get('tracks/trending', {'genre': genre, 'limit': '30'}));

  @override
  Future<List<Collection>> topAlbums() async => [
    for (final a in await _get('playlists/trending', {
      'type': 'album',
      'limit': '15',
    }))
      Collection(
        id: a['id'] as String,
        providerId: id,
        title: a['playlist_name'] as String,
        kind: CollectionKind.album,
        artist: (a['user'] as Map?)?['name'] as String? ?? '',
        art: _art(a['artwork']),
      ),
  ];

  @override
  Future<List<Track>> similar(Track track) async =>
      _tracks(await _get('tracks/${track.uri}/related', {'limit': '20'}));

  @override
  Future<Track?> lookup(Track track) async =>
      _tracks(await _get('tracks', {'id': track.uri})).firstOrNull;

  @override
  Future<Uri> resolve(Track track) async => _uri('tracks/${track.uri}/stream');

  /// The file that [resolve] redirects to. It is signed for two days.
  @override
  Future<(Uri, Duration)> prepare(Track track) async {
    final json = await getJson(
      _client,
      _uri('tracks/${track.uri}/stream', {'no_redirect': 'true'}),
    ) as Map;
    return (Uri.parse(json['data'] as String), const Duration(hours: 12));
  }

  @override
  Future<List<Collection>> searchCollections(String query) async {
    final [artists, albums] = await Future.wait([
      _get('users/search', {'query': query, 'limit': '4'}),
      _get('playlists/search', {'query': query, 'limit': '4'}),
    ]);
    return [
      for (final a in artists.where((a) => a['track_count'] != 0))
        Collection(
          id: a['id'] as String,
          providerId: id,
          title: a['name'] as String,
          kind: CollectionKind.artist,
        ),
      for (final a in albums)
        Collection(
          id: a['id'] as String,
          providerId: id,
          title: a['playlist_name'] as String,
          kind: CollectionKind.album,
        ),
    ];
  }

  @override
  Future<List<Track>> tracksIn(Collection collection) async {
    final folder = collection.kind == CollectionKind.artist
        ? 'users'
        : 'playlists';
    return _tracks(await _get('$folder/${collection.id}/tracks', {}));
  }

  List<Track> _tracks(List<Map<String, dynamic>> rows) => [
    for (final t in rows)
      // Gated tracks need a purchase or a follow, so they would not play.
      if (t['is_streamable'] != false &&
          t['is_stream_gated'] != true &&
          t['is_delete'] != true)
        Track(
          id: '$id:${t['id']}',
          providerId: id,
          title: t['title'] as String,
          artist: (t['user'] as Map?)?['name'] as String? ?? 'Unknown artist',
          album:
              (t['album_backlink'] as Map?)?['playlist_name'] as String? ??
              'Single',
          duration: Duration(seconds: (t['duration'] as num?)?.round() ?? 0),
          uri: t['id'] as String,
          art: _art(t['artwork']),
          official: (t['user'] as Map?)?['is_verified'] == true,
        ),
  ];

  String? _art(Object? sizes) =>
      sizes is Map ? sizes['480x480'] as String? : null;

  Uri _uri(String path, [Map<String, String> query = const {}]) => Uri.https(
    'api.audius.co',
    '/v1/$path',
    {...query, 'app_name': 'FlutterMusicPlayer'},
  );

  Future<List<Map<String, dynamic>>> _get(
    String path,
    Map<String, String> query,
  ) async {
    final json = await getJson(_client, _uri(path, query)) as Map;
    return (json['data'] as List? ?? const []).cast<Map<String, dynamic>>();
  }
}
