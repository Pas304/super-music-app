import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:super_music_app/audio/lazy_audio_source.dart';
import 'package:super_music_app/audio/player_handler.dart';
import 'package:super_music_app/audio/segmented_audio.dart';
import 'package:super_music_app/core/database.dart';
import 'package:super_music_app/core/models.dart';
import 'package:super_music_app/providers/audius_provider.dart';
import 'package:super_music_app/providers/invidious_piped_provider.dart';
import 'package:super_music_app/providers/music_provider.dart';
import 'package:super_music_app/providers/soundcloud_provider.dart';

/// Serves 100-byte songs from a local server.
class FakeProvider implements MusicProvider {
  FakeProvider(this.server);
  final HttpServer server;

  @override
  String get id => 'fake';
  @override
  String get name => 'Fake';
  @override
  Future<List<Track>> search(String query) async => const [];
  @override
  Future<Uri> resolve(Track track) async =>
      Uri.parse('http://127.0.0.1:${server.port}/${track.uri}');
}

Track song(String id) => Track(id: id, providerId: 'fake', title: id, uri: id);

http.Response json(Object body) =>
    http.Response.bytes(utf8.encode(jsonEncode(body)), 200);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // The binding replaces HTTP with a stub; these tests use a local server.
  HttpOverrides.global = null;

  group('offline cache', () {
    late Directory temp;
    late MusicDatabase db;
    late HttpServer server;
    late PlayerHandler player;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('music_cache_test');
      db = await MusicDatabase.open(
        databaseFactoryFfiNoIsolate,
        inMemoryDatabasePath,
      );
      server = await HttpServer.bind('127.0.0.1', 0);
      server.listen((request) {
        final page = request.uri.path == '/page';
        request.response
          ..headers.contentType = page
              ? ContentType.html
              : ContentType('audio', 'mpeg')
          ..add(List.filled(100, 1))
          ..close();
      });
      player = PlayerHandler(
        ProviderRegistry()..register(FakeProvider(server)),
        db,
        cacheDir: temp.path,
        artUri: (_) => null,
      );
    });
    tearDown(() async {
      await server.close(force: true);
      await db.close();
      await temp.delete(recursive: true);
    });

    Future<Set<String>> cached() async => {
      for (final entry in await db.cachedTracks()) entry.trackId,
    };

    test('evicts the least recently played, keeping playlists', () async {
      final mix = await db.createPlaylist('Mix');
      await db.addToPlaylist(mix, [song('b')]);
      await player.setCacheLimit(250);
      await player.download(song('a'));
      await player.download(song('b'));
      await player.download(song('a')); // Counts as played again.
      await player.download(song('c'));

      expect(await cached(), {'a', 'c'});
      expect(temp.listSync(), hasLength(2));
      expect((await db.playlistTracks(mix)).single.id, 'b');

      await player.setCacheLimit(100);
      expect(await cached(), {'c'});
      expect(temp.listSync(), hasLength(1));
    });

    test('a song over the limit or a web page is not saved', () async {
      await player.setCacheLimit(250);
      await player.download(song('a'));
      await player.setCacheLimit(100);
      await player.download(song('page'));
      await player.setCacheLimit(50);
      await player.download(song('b'));
      expect(await cached(), isEmpty);
      expect(temp.listSync(), isEmpty);
    });

    test('a database from the first version keeps its data', () async {
      final path = '${temp.path}/old.db';
      final old = await databaseFactoryFfiNoIsolate.openDatabase(path);
      await old.execute(
        'CREATE TABLE tracks(id TEXT PRIMARY KEY, provider TEXT '
        "DEFAULT 'x', title TEXT DEFAULT 't', artist TEXT DEFAULT '', "
        "album TEXT DEFAULT '', duration_ms INTEGER, uri TEXT DEFAULT '', "
        'art TEXT)',
      );
      await old.execute(
        'CREATE TABLE cached_tracks(track_id TEXT PRIMARY KEY, file TEXT)',
      );
      await old.execute(
        'CREATE TABLE playlists(id INTEGER PRIMARY KEY, name TEXT)',
      );
      await old.execute(
        'CREATE TABLE playlist_tracks(playlist_id INTEGER, track_id TEXT)',
      );
      await old.insert('playlists', {'name': 'Mix'});
      await old.insert('cached_tracks', {'track_id': 'a', 'file': 'f'});
      for (final id in ['b', 'a']) {
        await old.insert('tracks', {'id': id});
        await old.insert('playlist_tracks', {'playlist_id': 1, 'track_id': id});
      }
      await old.setVersion(1);
      await old.close();
      final upgraded = await MusicDatabase.open(
        databaseFactoryFfiNoIsolate,
        path,
      );
      expect((await upgraded.cachedTracks()).single.trackId, 'a');
      expect((await upgraded.playlists()).single.name, 'Mix');
      expect((await upgraded.playlistTracks(1)).map((t) => t.id), ['b', 'a']);
      expect(await upgraded.missingSongs(1), isEmpty);
      await upgraded.close();
    });
  });

  test('a queued track is looked up once, and again after a failure', () async {
    final server = await HttpServer.bind('127.0.0.1', 0);
    var status = 206;
    server.listen((request) {
      expect(request.headers.value('range'), 'bytes=5-9');
      request.response
        ..statusCode = status
        ..headers.set('content-range', 'bytes 5-9/100')
        ..add(List.filled(5, 1))
        ..close();
    });
    var lookups = 0;
    final source = LazyAudioSource(() async {
      lookups++;
      return Uri.parse('http://127.0.0.1:${server.port}/');
    });
    final response = await source.request(5, 10);
    expect((response.offset, response.sourceLength), (5, 100));
    expect(await response.stream.expand((b) => b).length, 5);
    await source.request(5, 10);
    expect(lookups, 1);
    status = 403;
    await expectLater(source.request(5, 10), throwsException);
    expect(lookups, 2);
    await server.close(force: true);
  });

  test('YouTube skips failing servers and picks the best audio', () async {
    final asked = <String>[];
    final provider = InvidiousPipedProvider(
      client: MockClient((request) async {
        final url = request.url;
        asked.add(url.host);
        if (url.host == 'api.invidious.io') {
          return json([
            [
              'good',
              {'api': true, 'type': 'https', 'uri': 'https://good.example'},
            ],
            [
              'closed',
              {'api': false, 'type': 'https', 'uri': 'https://closed.example'},
            ],
          ]);
        }
        if (url.host != 'good.example') return http.Response('down', 502);
        if (url.path == '/api/v1/search') {
          return json([
            {
              'type': 'video',
              'title': 'Daft Punk - One More Time (Official Video)',
              'videoId': 'x1',
              'author': 'Daft Punk',
              'lengthSeconds': 320,
            },
          ]);
        }
        return json({
          'adaptiveFormats': [
            {'type': 'audio/mp4', 'bitrate': '128000', 'url': '/low'},
            {'type': 'video/mp4', 'bitrate': '900000', 'url': '/video'},
            {'type': 'audio/webm', 'bitrate': '160000', 'url': '/high'},
          ],
        });
      }),
    );
    final track = (await provider.search('one more time')).single;
    expect((track.artist, track.title), ('Daft Punk', 'One More Time'));
    expect(asked, isNot(contains('closed.example')));

    await provider.resolve(track);
    asked.clear();
    expect('${await provider.resolve(track)}', 'https://good.example/high');
    expect(asked, ['good.example']); // The one that worked is reused.
    expect(() => provider.config = 'not a url', throwsFormatException);
  });

  test('YouTube does not wait for a server that hangs', () async {
    final provider = InvidiousPipedProvider(
      client: MockClient(
        (request) => request.url.host == 'yt.chocolatemoo53.com'
            ? Future.value(
                json({
                  'adaptiveFormats': [
                    {'type': 'audio/mp4', 'bitrate': '1', 'url': 'https://a/b'},
                  ],
                }),
              )
            : Completer<http.Response>().future,
      ),
    );
    const track = Track(id: 'y', providerId: 'y', title: 't', uri: 'v');
    final address = provider.resolve(track);
    expect(
      '${await address.timeout(const Duration(seconds: 1))}',
      'https://a/b',
    );
  });

  test('YouTube says so when no server gives audio', () async {
    final provider = InvidiousPipedProvider(
      client: MockClient(
        (request) async => request.url.path == '/api/v1/search'
            ? json([
                {'title': 'Song', 'videoId': 'x', 'author': 'A - Topic'},
              ])
            : http.Response('disabled', 403),
      ),
    );
    // The first search does not wait to find out.
    final track = (await provider.search('song')).single;
    await expectLater(provider.resolve(track), throwsA(anything));
    await expectLater(
      provider.search('song'),
      throwsA(isA<ProviderException>()),
    );
  });

  test(
    'SoundCloud: finds the web ID, renews it, leaves out previews',
    () async {
      final ids = ['a' * 32, 'b' * 32];
      var current = 0;
      Map<String, Object> stream(String preset, String protocol) => {
        'url': 'https://api-v2.soundcloud.com/media/$preset/stream',
        'preset': preset,
        'snipped': false,
        'format': {'protocol': protocol},
      };
      Map<String, Object> song(int id, String policy, List<Object> streams) => {
        'id': id,
        'title': 'Artist - Song $id',
        'duration': 200400,
        'policy': policy,
        'track_authorization': 'auth',
        'user': {'username': 'uploader'},
        'media': {'transcodings': streams},
      };
      final open = song(1, 'ALLOW', [
        stream('abr_sq', 'hls'),
        stream('aac_96k', 'hls'),
        stream('aac_160k', 'hls'),
      ]);
      final provider = SoundCloudProvider(
        client: MockClient((request) async {
          final uri = request.url;
          if (uri.host == 'soundcloud.com') {
            return http.Response(
              '<script src="https://a-v2.sndcdn.com/assets/0-x.js"></script>'
              '<script src="https://a-v2.sndcdn.com/assets/1-y.js"></script>',
              200,
            );
          }
          if (uri.host == 'a-v2.sndcdn.com') {
            return http.Response(
              uri.path.contains('0-x') ? '{client_id:"${ids[current]}"}' : '',
              200,
            );
          }
          if (uri.queryParameters['client_id'] != ids[current]) {
            return http.Response('', 401);
          }
          if (uri.path == '/tracks/1') return json(open);
          if (uri.path.startsWith('/media/')) {
            expect(uri.queryParameters['track_authorization'], 'auth');
            return json({'url': 'https://cdn${uri.path}'});
          }
          return json({
            'collection': [
              open,
              song(2, 'SNIP', [stream('aac_160k', 'hls')]),
              song(3, 'MONETIZE', [stream('aac_160k', 'ctr-encrypted-hls')]),
            ],
          });
        }),
      );
      final track = (await provider.search('x')).single;
      expect((track.artist, track.title), ('Artist', 'Song 1'));
      expect(track.duration!.inSeconds, 200);
      current = 1;
      expect((await provider.resolve(track)).path, '/media/aac_160k/stream');
      provider.dataSaver = true;
      expect((await provider.resolve(track)).path, '/media/aac_96k/stream');
    },
  );

  test('YouTube picks a light stream with Data Saver', () async {
    final provider = InvidiousPipedProvider(
      client: MockClient(
        (_) async => json({
          'adaptiveFormats': [
            for (final rate in [50000, 129000, 160000])
              {
                'type': 'audio/mp4',
                'bitrate': '$rate',
                'url': 'https://a/$rate',
              },
          ],
          'audioStreams': <Object>[],
        }),
      ),
    );
    const track = Track(id: 'y', providerId: 'y', title: 't', uri: 'v');
    expect((await provider.resolve(track)).path, '/160000');
    provider.dataSaver = true;
    expect((await provider.resolve(track)).path, '/129000');
  });

  test('a segmented stream reads like one file, unless encrypted', () async {
    const playlist =
        '#EXTM3U\n#EXT-X-MAP:URI="https://a/i"\n#EXTINF:9,\nb12\n/c\n';
    final client = MockClient((request) async {
      final body = request.url.path;
      final range = RegExp(r'bytes=(\d+)-(\d+)')
          .firstMatch(request.headers['Range'] ?? '');
      if (range == null || body == '/x/list') {
        return http.Response(
          body == '/x/list' ? playlist : body,
          200,
          headers: {
            'content-length': '${body.length}',
            if (body == '/x/list') 'content-type': 'application/x-mpegURL',
          },
        );
      }
      return http.Response(
        body.substring(int.parse(range[1]!), int.parse(range[2]!) + 1),
        206,
      );
    });
    final base = Uri.https('a', '/x/list');
    final audio = await SegmentedAudio.open(client, base, playlist);
    Future<String> read(int start, int end) async =>
        utf8.decodeStream(await audio.read(start, end));
    const whole = '/i/x/b12/c';
    expect(audio.length, whole.length);
    for (final (start, end) in [(0, 10), (1, 9), (2, 8), (3, 5), (10, 10)]) {
      expect(await read(start, end), whole.substring(start, end));
    }
    await expectLater(
      SegmentedAudio.open(client, base, '#EXT-X-KEY:METHOD=AES-128\n/b'),
      throwsA(isA<ProviderException>()),
    );
  });

  test('a queued song plays from its saved copy without a look-up', () async {
    final dir = await Directory.systemTemp.createTemp('saved');
    addTearDown(() => dir.delete(recursive: true));
    final file = await File('${dir.path}/song').writeAsString('0123456789');
    final source = LazyAudioSource(
      () => throw StateError('looked up'),
      saved: () async => file,
    );
    final response = await source.request(2, 6);
    expect(await utf8.decodeStream(response.stream), '2345');
    expect((response.sourceLength, response.contentLength), (10, 4));
  });

  test('a busy server is asked again', () async {
    var busy = 2;
    final client = MockClient(
      (_) async => busy-- > 0
          ? http.Response('', 429, headers: {'retry-after': '0'})
          : http.Response('[1]', 200),
    );
    expect(await getJson(client, Uri.https('x')), [1]);
  });

  test('Audius leaves out tracks that need a purchase', () async {
    final provider = AudiusProvider(
      client: MockClient(
        (_) async => json({
          'data': [
            {
              'id': 'a',
              'title': 'Free',
              'duration': 60,
              'user': {'name': 'N'},
            },
            {
              'id': 'b',
              'title': 'Paid',
              'duration': 60,
              'is_stream_gated': true,
            },
          ],
        }),
      ),
    );
    final tracks = await provider.search('x');
    expect(tracks.single.artist, 'N');
  });
}
