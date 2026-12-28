import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:super_music_app/core/cloud_sync.dart';
import 'package:super_music_app/core/database.dart';
import 'package:super_music_app/core/models.dart';
import 'package:super_music_app/core/sync_data.dart';
import 'package:super_music_app/providers/music_provider.dart';
import 'package:super_music_app/providers/playlist_import.dart';

Track song(String title, {String source = 'soundcloud'}) => Track(
  id: '$source:$title',
  providerId: source,
  title: title,
  artist: 'Band',
  duration: const Duration(seconds: 200),
  uri: source == 'local' ? r'C:\Users\someone\song.mp3' : title,
);

/// As much of Supabase as sync uses, for one account.
class FakeSupabase {
  static const password = 'good-password';

  /// Every saved copy, oldest first.
  final versions = <String>[];
  bool offline = false;
  int _sessions = 0;
  final _live = <String>{};

  /// Runs once, just before the next save lands.
  void Function()? beforeSave;

  void endSessions() => _live.clear();

  late final client = MockClient((request) async {
    if (offline) throw http.ClientException('offline');
    http.Response json(Object body, [int status = 200]) =>
        http.Response.bytes(utf8.encode(jsonEncode(body)), status);
    final query = request.url.queryParameters;
    final body = request.body.isEmpty ? const {} : jsonDecode(request.body);
    http.Response session() {
      final refresh = 'refresh-${_sessions++}';
      _live.add(refresh);
      return json({
        'access_token': 'access',
        // Over at once, so every request needs the newest refresh token.
        'expires_in': 0,
        'refresh_token': refresh,
        'user': {'id': 'u1'},
      });
    }

    switch (request.url.path) {
      case '/auth/v1/signup':
        return session();
      case '/auth/v1/token' when query['grant_type'] == 'password':
        return body['password'] == password
            ? session()
            : json({'code': 400, 'error_code': 'invalid_credentials'}, 400);
      case '/auth/v1/token':
        return _live.remove(body['refresh_token'])
            ? session()
            : json({'code': 400, 'msg': 'Refresh token is not valid'}, 400);
      case '/auth/v1/logout':
        return http.Response('', 204);
    }
    expect(request.url.path, '/rest/v1/user_libraries');
    expect(request.headers['Authorization'], 'Bearer access');
    if (request.method == 'GET') {
      return json([
        if (versions.isNotEmpty)
          {
            'data': jsonDecode(versions.last),
            'updated_at': 'v+${versions.length}',
          },
      ]);
    }
    beforeSave?.call();
    beforeSave = null;
    expect(body['user_id'], 'u1');
    if (request.method == 'POST') {
      if (versions.isNotEmpty) return json({'code': '23505'}, 409);
    } else if (query['updated_at'] != 'eq.v+${versions.length}') {
      return json([]);
    }
    versions.add(jsonEncode(body['data']));
    return json([{}]);
  });
}

void main() {
  late FakeSupabase server;
  late MusicDatabase pc, phone;
  late Directory temp;
  late CloudSync pcSync, phoneSync;

  CloudSync syncOf(MusicDatabase db) =>
      CloudSync(db, onApplied: () async {}, client: server.client);

  setUp(() async {
    server = FakeSupabase();
    // In files, as databases in memory with one path are one database.
    temp = await Directory.systemTemp.createTemp('sync_test');
    Future<MusicDatabase> open(String name) =>
        MusicDatabase.open(databaseFactoryFfiNoIsolate, '${temp.path}/$name');
    pc = await open('pc.db');
    phone = await open('phone.db');
    pcSync = syncOf(pc);
    phoneSync = syncOf(phone);
  });
  tearDown(() async {
    await pc.close();
    await phone.close();
    await temp.delete(recursive: true);
  });

  Future<Map<String, List<String>>> library(MusicDatabase db) async => {
    for (final p in await db.playlists())
      p.name: [for (final t in await db.playlistTracks(p.id)) t.title],
    'liked': [for (final t in await db.likedTracks()) t.title]..sort(),
  };
  Future<int> idOf(MusicDatabase db, String name) async =>
      (await db.playlists()).firstWhere((p) => p.name == name).id;

  Future<void> syncAll() async {
    for (final device in [pcSync, phoneSync, pcSync]) {
      await device.sync();
      expect(device.error, isNull);
    }
  }

  test('two devices become alike, and removals stay removed', () async {
    final mix = await pc.createPlaylist('Mix');
    await pc.addToPlaylist(mix, [song('A'), song('B'), song('C')]);
    await pc.addToPlaylist(await pc.createPlaylist('Old'), [song('A')]);
    await pc.setLiked(song('A'), true);
    await pc.recordPlay(song('B'));
    await pc.saveSetting('blocked_artists', '["loud"]');
    await phone.addToPlaylist(await phone.createPlaylist('Phone'), [song('D')]);
    await phone.setLiked(song('D'), true);

    await pcSync.signIn('me@example.com', FakeSupabase.password);
    await phoneSync.signIn('me@example.com', FakeSupabase.password);
    await pcSync.sync();
    final both = {
      'Mix': ['A', 'B', 'C'],
      'Old': ['A'],
      'Phone': ['D'],
      'liked': ['A', 'D'],
    };
    expect(await library(pc), both);
    expect(await library(phone), both);
    expect((await phone.recentTracks()).single.title, 'B');
    expect(await phone.setting('blocked_artists'), '["loud"]');

    // Each device changes something while the other does not know.
    await pc.deletePlaylist(await idOf(pc, 'Old'));
    await pc.removeFromPlaylist(mix, song('B').id);
    await phone.setLiked(song('A'), false);
    await phone.addToPlaylist(await idOf(phone, 'Mix'), [song('E')]);
    await syncAll();
    final after = {
      'Mix': ['A', 'C', 'E'],
      'Phone': ['D'],
      'liked': ['D'],
    };
    expect(await library(pc), after);
    expect(await library(phone), after);

    // With nothing new, nothing is saved.
    final saves = server.versions.length;
    await syncAll();
    expect(server.versions, hasLength(saves));
    expect(server.versions.join(), isNot(contains(FakeSupabase.password)));
  });

  test('the theme and accent color follow the last change', () async {
    await pcSync.signIn('me@example.com', FakeSupabase.password);
    await phoneSync.signIn('me@example.com', FakeSupabase.password);
    await pc.saveSetting('theme', 'Cobalt Blue');
    await syncAll();
    expect(await phone.setting('theme'), 'Cobalt Blue');
    expect(await phone.setting('accent'), isNull);

    await phone.saveSetting('theme', 'Crimson Velvet');
    await phone.saveSetting('accent', '#facc15');
    await phoneSync.sync();
    await syncAll();
    expect(await pc.setting('theme'), 'Crimson Velvet');
    expect(await pc.setting('accent'), '#facc15');

    // Back to the theme's own color.
    await pc.saveSetting('accent', '');
    await syncAll();
    expect(await phone.setting('accent'), '');
    final saves = server.versions.length;
    await syncAll();
    expect(server.versions, hasLength(saves));
  });

  test('recognized songs reach the other device, newest first', () async {
    Future<void> found(MusicDatabase db, String title, int at) =>
        db.saveSetting(
          'found_songs',
          jsonEncode([
            {
              'title': title,
              'artist': 'Band',
              'duration_ms': 1,
              'at': at,
              'art': 'https://x/$title.jpg',
            },
          ]),
        );
    await found(pc, 'A', 1);
    await found(phone, 'B', 2);
    await pcSync.signIn('me@example.com', FakeSupabase.password);
    await phoneSync.signIn('me@example.com', FakeSupabase.password);
    // An older version of the app saves everything but these.
    server.versions.add(
      jsonEncode((jsonDecode(server.versions.last) as Map)..remove('found')),
    );
    await syncAll();
    for (final db in [pc, phone]) {
      final songs = SyncData.foundSongs(await db.setting('found_songs'));
      expect(songs.values.map((s) => s['title']), ['B', 'A']);
      expect(songs.values.first['art'], 'https://x/B.jpg');
    }
    final saves = server.versions.length;
    await syncAll();
    expect(server.versions, hasLength(saves));
  });

  test('a new order reaches the other device and stays', () async {
    final mix = await pc.createPlaylist('Mix');
    await pc.addToPlaylist(mix, [for (final t in 'ABCD'.split('')) song(t)]);
    for (final device in [pcSync, phoneSync]) {
      await device.signIn('me@example.com', FakeSupabase.password);
    }
    Future<void> reorder(MusicDatabase db, String order) async =>
        db.reorderPlaylist(await idOf(db, 'Mix'), [
          for (final t in order.split('')) song(t).id,
        ]);
    Future<void> expectOrder(String order) async {
      await syncAll();
      for (final db in [pc, phone]) {
        expect((await library(db))['Mix']!.join(), order);
      }
    }

    await reorder(pc, 'DABC');
    await expectOrder('DABC');
    // The other device moves songs too, while this one adds and removes some.
    await reorder(phone, 'CDAB');
    await pc.removeFromPlaylist(mix, song('A').id);
    await pc.addToPlaylist(mix, [song('E')]);
    await expectOrder('CDBE');
    final saves = server.versions.length;
    await syncAll();
    expect(server.versions, hasLength(saves));
  });

  test('a corrected song reaches the other device and stays', () async {
    Track upload(String source, String id, String title) => Track(
      id: '$source:$id',
      providerId: source,
      title: title,
      artist: 'Band',
      duration: const Duration(seconds: 200),
      uri: id,
    );
    Future<List<String>> ids(MusicDatabase db) async => [
      for (final t in await db.playlistTracks(await idOf(db, 'Mix'))) t.id,
    ];
    final wrong = [
      upload('soundcloud', 'mashup', 'One'),
      upload('soundcloud', 'cover', 'Two'),
    ];
    await pc.importPlaylist('Mix', [
      for (final t in wrong)
        (title: t.title, artist: t.artist, duration: t.duration),
    ], wrong);
    for (final device in [pcSync, phoneSync]) {
      await device.signIn('me@example.com', FakeSupabase.password);
    }
    await syncAll();

    await pc.replaceTrack(
      'soundcloud:mashup',
      upload('invidious_piped', 'studio', 'One'),
    );
    await phone.replaceTrack(
      'soundcloud:cover',
      upload('soundcloud', 'studio', 'Two'),
    );
    await syncAll();
    await syncAll();
    final right = ['invidious_piped:studio', 'soundcloud:studio'];
    expect(await ids(pc), right);
    expect(await ids(phone), right);

    // Nor does a device undo it that still has an old upload, and either lost
    // what it last synced or picked that upload itself since.
    for (final lost in [true, false]) {
      await phone.replaceTrack(right.first, wrong.first);
      if (lost) {
        await phone.saveSetting('sync_base', '');
      } else {
        await pc.replaceTrack(
          right.first,
          upload('invidious_piped', 'album', 'One'),
        );
        right.first = 'invidious_piped:album';
        await pcSync.sync();
      }
      await phoneSync.sync();
      await pcSync.sync();
      expect(await ids(phone), right);
      expect(await ids(pc), right);
    }
  });

  test('a new, empty device takes everything and removes nothing', () async {
    await pc.addToPlaylist(await pc.createPlaylist('Mix'), [song('A')]);
    await pcSync.signIn('me@example.com', FakeSupabase.password);
    await phoneSync.signIn('me@example.com', FakeSupabase.password);
    await pcSync.sync();
    expect((await library(pc))['Mix'], ['A']);
    expect((await library(phone))['Mix'], ['A']);

    // Neither does a copy that was deleted on the server.
    server.versions.clear();
    await syncAll();
    expect((await library(pc))['Mix'], ['A']);
    expect((await library(phone))['Mix'], ['A']);
  });

  test('a save by the other device in between is not lost', () async {
    final mix = await pc.createPlaylist('Mix');
    await pc.addToPlaylist(mix, [song('A')]);
    await pcSync.signIn('me@example.com', FakeSupabase.password);
    await pc.addToPlaylist(mix, [song('B')]);
    server.beforeSave = () {
      final other = SyncData.parse(server.versions.last);
      final c = songOf(song('C'));
      other.playlists['Mix']!.songs[songId(c)] = c;
      server.versions.add(other.encode());
    };
    await pcSync.sync();
    expect(pcSync.error, isNull);
    expect((await library(pc))['Mix'], unorderedEquals(['A', 'B', 'C']));
    expect(
      SyncData.parse(server.versions.last).playlists['Mix']!.songs,
      hasLength(3),
    );
  });

  test('a file on the PC is a song to find on the phone', () async {
    final id = await pc.createPlaylist('Mix');
    await pc.addToPlaylist(id, [song('Mine', source: 'local'), song('B')]);
    await pcSync.signIn('me@example.com', FakeSupabase.password);
    expect(server.versions.last, isNot(contains('someone')));
    await phoneSync.signIn('me@example.com', FakeSupabase.password);
    final there = await idOf(phone, 'Mix');
    final missing = await phone.missingSongs(there);
    expect(missing.values.single.title, 'Mine');

    // Found there, the PC still plays its own file.
    await phone.resolveMissing(there, missing.keys.single, song('Mine'));
    await syncAll();
    expect(
      [for (final t in await pc.playlistTracks(id)) t.providerId],
      ['local', 'soundcloud'],
    );
    expect((await library(phone))['Mix'], ['Mine', 'B']);
  });

  test('a wrong token or no connection changes nothing', () async {
    await pc.setLiked(song('A'), true);
    await expectLater(
      pcSync.signIn('me@example.com', 'typo'),
      throwsA(isA<ProviderException>()),
    );
    expect(pcSync.connected, isFalse);
    expect(await pc.setting('sync_session') ?? '', isEmpty);

    await pcSync.signIn('me@example.com', FakeSupabase.password);
    server.offline = true;
    await pcSync.sync();
    expect(pcSync.error, contains('No connection'));
    expect((await library(pc))['liked'], ['A']);
    server.offline = false;

    // A damaged copy is reported, and not overwritten.
    server.versions.add('{"app":"super-music","version":1}');
    await pcSync.sync();
    expect(pcSync.error, contains('damaged'));
    expect(server.versions, hasLength(2));
    expect((await library(pc))['liked'], ['A']);

    final later = syncOf(pc);
    await later.load();
    expect((later.connected, later.account), (true, 'me@example.com'));
    // A session that ended is not retried forever, and keeps the music.
    server.endSessions();
    await later.sync();
    expect(later.error, contains('Sign in again'));
    expect(later.connected, isFalse);
    expect((await library(pc))['liked'], ['A']);
    await later.signOut();
    expect(await pc.setting('sync_session'), '');
    expect(await pc.setting('sync_account'), '');
  });

  test('two devices that sign up at once both keep their music', () async {
    await pc.setLiked(song('A'), true);
    server.beforeSave = () {
      server.versions.add(
        SyncData(liked: {songId(songOf(song('B'))): songOf(song('B'))})
            .encode(),
      );
    };
    await pcSync.signIn('me@example.com', 'x', create: true);
    expect(pcSync.error, isNull);
    expect((await library(pc))['liked'], ['A', 'B']);
  });

  test('the GitHub token of the last version is erased', () async {
    for (final key in ['token', 'gist', 'account', 'base']) {
      await pc.saveSetting('sync_$key', 'old');
    }
    await pcSync.load();
    expect(pcSync.connected, isFalse);
    for (final key in ['token', 'gist', 'account', 'base']) {
      expect(await pc.setting('sync_$key'), '');
    }
  });

  test('a backup adds to what is there, without the token', () async {
    await pc.addToPlaylist(await pc.createPlaylist('Mix'), [song('A')]);
    await pcSync.signIn('me@example.com', FakeSupabase.password);
    final backup = await pcSync.backup();
    expect(backup, isNot(contains(FakeSupabase.password)));

    await phone.setLiked(song('Z'), true);
    await phoneSync.restore(backup);
    expect(await library(phone), {
      'Mix': ['A'],
      'liked': ['Z'],
    });
    for (final bad in ['hello', '[]', '{}', '{"app":"super-music"}']) {
      await expectLater(phoneSync.restore(bad), throwsFormatException);
    }
  });

  test('titles lose their edition before a search', () {
    for (final title in [
      'Hello (Remastered 2011)',
      'Hello - Remastered 2011',
      'Hello - 2011 Remaster',
      'Hello (feat. Someone)',
      'Hello - Single Version',
      'Hello feat. Someone',
    ]) {
      expect(coreTitle(title), 'Hello');
    }
    expect(coreTitle('Defeat'), 'Defeat');
  });
}
