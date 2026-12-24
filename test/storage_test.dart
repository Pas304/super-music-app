import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:super_music_app/core/database.dart';
import 'package:super_music_app/core/models.dart';
import 'package:super_music_app/lyrics/lyrics.dart';
import 'package:super_music_app/providers/local_provider.dart';
import 'package:super_music_app/providers/music_provider.dart';

Track track(String id, {String provider = 'local', String title = 'Song'}) =>
    Track(
      id: id,
      providerId: provider,
      title: title,
      uri: id,
      duration: const Duration(seconds: 100),
    );

class BrokenProvider implements MusicProvider {
  @override
  String get id => 'broken';
  @override
  String get name => 'Broken';
  @override
  Future<List<Track>> search(String query) =>
      throw const SocketException('down');
  @override
  Future<Uri> resolve(Track track) => throw UnimplementedError();
}

void main() {
  late MusicDatabase db;
  late Directory temp;

  setUp(() async {
    db = await MusicDatabase.open(
      databaseFactoryFfiNoIsolate,
      inMemoryDatabasePath,
    );
    temp = await Directory.systemTemp.createTemp('music_test');
  });
  tearDown(() async {
    await db.close();
    await temp.delete(recursive: true);
  });

  test('rescanning a track keeps it in its playlists', () async {
    final id = await db.createPlaylist('Mix');
    await db.addToPlaylist(id, [track('b')]);
    await db.addToPlaylist(id, [track('a')]);
    await db.upsertTracks([track('b', title: 'Renamed')]);
    expect((await db.playlistTracks(id)).map((t) => t.title), [
      'Renamed',
      'Song',
    ]);

    await db.removeTrack('b');
    expect((await db.playlists()).single.trackCount, 1);
  });

  test('library holds local and cached tracks, not every remote one', () async {
    final id = await db.createPlaylist('Mix');
    await db.addToPlaylist(id, [track('r1', provider: 'remote')]);
    await db.addCachedTrack(track('r2', provider: 'remote'), 'file', 1);
    await db.upsertTracks([track('l')]);
    expect((await db.library()).map((t) => t.id), unorderedEquals(['r2', 'l']));
  });

  test('likes and plays keep the saved wording and feed taste', () async {
    await db.upsertTracks([track('a', provider: 'x', title: 'Mine')]);
    expect(await db.tasteTracks(), isEmpty);
    final other = track('a', provider: 'x', title: 'Upload title');
    await db.recordPlay(other);
    await db.recordPlay(track('b', provider: 'x'));
    await db.setLiked(other, true);
    expect((await db.recentTracks()).map((t) => t.id), ['b', 'a']);
    expect((await db.likedTracks()).single.title, 'Mine');
    expect((await db.tasteTracks()).length, 2);
    await db.setLiked(other, false);
    expect(await db.likedTracks(), isEmpty);
  });

  test('search treats % literally and isolates failing providers', () async {
    await db.upsertTracks([track('1', title: '100% Pure'), track('2')]);
    final local = LocalProvider(db, root: temp.path, artDir: temp.path);
    final registry = ProviderRegistry()
      ..register(BrokenProvider())
      ..register(local);
    final results = registry.search('0%');
    await expectLater(
      results[registry['broken']],
      throwsA(isA<SocketException>()),
    );
    expect((await results[local]!).tracks.single.id, '1');
    registry.disabled.add('broken');
    expect(registry.search('0%').keys, [local]);
    expect(() => registry.register(local), throwsArgumentError);
  });

  test('scan lists untagged files; import never overwrites', () async {
    final root = await Directory('${temp.path}/root').create();
    final incoming = await Directory('${temp.path}/in').create();
    final local = LocalProvider(db, root: root.path, artDir: temp.path);
    await File('${root.path}/song.mp3').writeAsString('first');
    final other = await File('${incoming.path}/song.mp3')
        .writeAsString('different');
    await local.import([other.path]);
    await local.import([other.path]);

    expect(await local.scan(root.path), 2);
    expect(await File('${root.path}/song.mp3').readAsString(), 'first');
    final tracks = await db.library();
    expect(
      tracks.map((t) => t.uri),
      unorderedEquals(['song.mp3', 'song (2).mp3']),
    );
    expect((await local.resolve(tracks.first)).isScheme('file'), isTrue);
    expect(
      local.resolve(track('gone.mp3')),
      throwsA(isA<FileSystemException>()),
    );
  });

  test(
    'lyrics fall back to a same-length match and are then offline',
    () async {
      var calls = 0;
      final service = LyricsService(
        db,
        client: MockClient((request) async {
          calls++;
          if (request.url.path == '/api/get') return http.Response('{}', 404);
          return http.Response.bytes(
            utf8.encode(
              jsonEncode([
                {'duration': 240.0, 'syncedLyrics': '[00:01.00]Wrong'},
                {'duration': 101.0, 'syncedLyrics': '[00:01.00]Café'},
              ]),
            ),
            200,
          );
        }),
      );
      expect((await service.forTrack(track('x')))!.lines.single.text, 'Café');
      expect((await service.forTrack(track('x')))!.lines.single.text, 'Café');
      expect(calls, 2);
    },
  );
}
