import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:http/http.dart' as http;

import '../core/models.dart';
import 'invidious_piped_provider.dart' show parseVideoTitle;
import 'music_provider.dart';

/// SoundCloud through the API its website uses, without an account.
///
/// Many official releases are previews or encrypted there; those are left out,
/// so what remains is mostly uploads by users and independent artists.
///
/// It refuses requests from browsers, so the web version goes through
/// `api/proxy.js` on its own server.
class SoundCloudProvider
    implements
        MusicProvider,
        PreparingProvider,
        RadioProvider,
        LookupProvider,
        BandwidthProvider {
  SoundCloudProvider({http.Client? client, this.playsHls = false})
    : _client = client ?? http.Client();

  /// Whether this browser plays lists of pieces. The others get a joined file.
  bool playsHls;

  final http.Client _client;
  Future<String>? _clientId;

  @override
  bool dataSaver = false;

  @override
  String get id => 'soundcloud';
  @override
  String get name => 'SoundCloud';

  @override
  Future<List<Track>> search(String query) async =>
      _tracks(await _get('search/tracks', {'q': query, 'limit': '30'}));

  @override
  Future<List<Track>> similar(Track track) async =>
      _tracks(await _get('tracks/${track.uri}/related', {'limit': '20'}));

  @override
  Future<Track?> lookup(Track track) async {
    try {
      final json = await _get('tracks/${track.uri}');
      return _streams(json).isEmpty ? null : _track(json);
    } on ProviderException catch (error) {
      if (error.statusCode == 404) return null;
      rethrow;
    }
  }

  @override
  Future<Uri> resolve(Track track) async {
    if (kIsWeb) {
      return playsHls
          ? Uri.base.resolve(
              '/stream/${track.uri}.m3u8${dataSaver ? '?light=1' : ''}',
            )
          : relay({'stream': track.uri, if (dataSaver) 'light': '1'});
    }
    final json = await _get('tracks/${track.uri}');
    final streams = _streams(json);
    if (streams.isEmpty) {
      throw const ProviderException('SoundCloud only offers a preview of it');
    }
    final wanted = dataSaver
        ? const ['aac_96k', 'mp3', 'aac_160k']
        : const ['aac_160k', 'mp3', 'aac_96k'];
    int rank(Map<String, dynamic> stream) {
      final at = wanted.indexWhere('${stream['preset']}'.startsWith);
      return at < 0 ? wanted.length : at;
    }

    streams.sort((a, b) => rank(a).compareTo(rank(b)));
    final link = await _get(
      Uri.parse(streams.first['url'] as String).path.substring(1),
      {'track_authorization': '${json['track_authorization']}'},
    );
    return Uri.parse(link['url'] as String);
  }

  @override
  Future<(Uri, Duration)> prepare(Track track) async {
    final uri = await resolve(track);
    // SoundCloud's own links expire after five minutes.
    if (!kIsWeb) return (uri, const Duration(minutes: 4));
    // The relay keeps what it finds for half an hour.
    final answer = await (playsHls ? _client.get(uri) : _client.head(uri));
    if (answer.statusCode != 200) {
      throw ProviderException(
        'SoundCloud returned ${answer.statusCode}',
        statusCode: answer.statusCode,
      );
    }
    return (uri, const Duration(minutes: 25));
  }

  List<Track> _tracks(Map<String, dynamic> json) => [
    for (final t in (json['collection'] as List).cast<Map<String, dynamic>>())
      if (_streams(t).isNotEmpty) _track(t),
  ];

  Track _track(Map<String, dynamic> t) {
    final user = t['user'] as Map?;
    final release = t['publisher_metadata'] as Map?;
    String? text(Object? value) =>
        value is String && value.trim().isNotEmpty ? value.trim() : null;
    final song = parseVideoTitle(
      t['title'] as String,
      text(release?['artist']) ?? text(user?['username']) ?? '',
    );
    final uploader = text(user?['username']);
    return Track(
      id: '$id:${t['id']}',
      providerId: id,
      title: song.title,
      artist: song.artist,
      album: text(release?['album_title']) ?? 'SoundCloud',
      duration: Duration(milliseconds: (t['duration'] as num).round()),
      uri: '${t['id']}',
      art: (text(t['artwork_url']) ?? text(user?['avatar_url']))?.replaceFirst(
        '-large.',
        '-t300x300.',
      ),
      // Verified people also upload songs by others.
      official:
          user?['verified'] == true &&
          uploader != null &&
          song.artist.toLowerCase().contains(uploader.toLowerCase()),
    );
  }

  Duration? _length(Object? ms) =>
      ms is num ? Duration(milliseconds: ms.round()) : null;

  /// The complete, unencrypted streams of a track.
  List<Map<String, dynamic>> _streams(Map<String, dynamic> track) => [
    if (track['policy'] != 'SNIP' &&
        track['policy'] != 'BLOCK' &&
        !isWrongLength(
          _length(track['full_duration']),
          _length(track['duration']),
        ))
      for (final s
          in ((track['media'] as Map?)?['transcodings'] as List? ?? const [])
              .cast<Map<String, dynamic>>())
        if (s['snipped'] != true &&
            !'${s['preset']}'.startsWith('abr') &&
            const {
              'hls',
              'progressive',
            }.contains((s['format'] as Map)['protocol']))
          s,
  ];

  Future<Map<String, dynamic>> _get(
    String path, [
    Map<String, String> query = const {},
  ]) async {
    if (kIsWeb) {
      return await getJson(_client, relay({...query, 'path': path}))
          as Map<String, dynamic>;
    }
    Future<Object?> ask() async => getJson(
      _client,
      Uri.https('api-v2.soundcloud.com', '/$path', {
        ...query,
        'client_id': await _id(),
      }),
    );
    try {
      return await ask() as Map<String, dynamic>;
    } on ProviderException catch (error) {
      if (error.statusCode != 401 && error.statusCode != 403) rethrow;
      // The website changes its ID now and then.
      _clientId = null;
      return await ask() as Map<String, dynamic>;
    }
  }

  /// Shared by requests that start together; a failure is not remembered.
  Future<String> _id() {
    final known = _clientId;
    if (known != null) return known;
    final found = _clientId = _findId();
    found.then<void>(
      (_) {},
      onError: (_) {
        if (identical(_clientId, found)) _clientId = null;
      },
    );
    return found;
  }

  Future<String> _findId() async {
    final page = await _text(Uri.https('soundcloud.com', '/discover'));
    final scripts = RegExp(r'https://a-v2\.sndcdn\.com/assets/[\w./-]+\.js')
        .allMatches(page)
        .map((m) => m[0]!)
        .toSet();
    // It has always been in one of the last scripts.
    for (final script in scripts.toList().reversed) {
      final id = RegExp(r'client_id[:=]"?(\w{32})\b')
          .firstMatch(await _text(Uri.parse(script)));
      if (id != null) return id[1]!;
    }
    throw const ProviderException('SoundCloud changed its website');
  }

  Future<String> _text(Uri uri) async {
    final response = await _client
        .get(uri, headers: {'User-Agent': userAgent})
        .timeout(const Duration(seconds: 10));
    if (response.statusCode != 200) {
      throw ProviderException('${uri.host} returned ${response.statusCode}');
    }
    return response.body;
  }
}
