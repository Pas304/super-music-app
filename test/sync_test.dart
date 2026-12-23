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

/// As much of GitHub's gist API as sync uses, for one account.
class FakeGitHub {
  static const token = 'good-token';

  /// Every version, oldest first. Empty until the gist is made.
  final versions = <String>[];
  bool offline = false;

  /// Runs once, just before the next save lands.
  void Function()? beforeSave;

  late final client = MockClient((request) async {
    if (offline) throw http.ClientException('offline');
    http.Response json(Object body, [int status = 200]) =>
        http.Response.bytes(utf8.encode(jsonEncode(body)), status);
    if (request.headers['Authorization'] != 'Bearer $token') {
      return json({'message': 'Bad credentials'}, 401);
    }
    Map<String, Object> gist([int? version]) => {
      'id': 'g1',
      'files': {
        CloudSync.fileName: {
          'content': versions[version ?? versions.length - 1],
          'truncated': false,
        },
      },
      'history': [
        for (var i = version ?? versions.length - 1; i >= 0; i--)
          {'version': '$i'},
      ],
    };
    String sent() =>
        jsonDecode(request.body)['files'][CloudSync.fileName]['content']
            as String;
    final path = request.url.path;
    switch ((request.method, path)) {
      case ('GET', '/user'):
        return json({'login': 'someone'});
      case ('GET', '/gists'):
        return json([if (versions.isNotEmpty) gist()]);
      case ('POST', '/gists'):
        expect(jsonDecode(request.body)['public'], false);
        versions.add(sent());
        return json(gist(), 201);
      case ('PATCH', '/gists/g1'):
        beforeSave?.call();
        beforeSave = null;
        versions.add(sent());
        return json(gist());
      case ('GET', '/gists/g1') when versions.isNotEmpty:
        return json(gist());
      case ('GET', _) when path.startsWith('/gists/g1/'):
        return json(gist(int.parse(path.split('/').last)));
    }
    return json({'message': 'Not Found'}, 404);
  });
}

void main() {
  late FakeGitHub gitHub;
  late MusicDatabase pc, phone;
  late Directory temp;
  late CloudSync pcSync, phoneSync;

  CloudSync syncOf(MusicDatabase db) =>
      CloudSync(db, onApplied: () async {}, client: gitHub.client);

  setUp(() async {
    gitHub = FakeGitHub();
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

    await pcSync.connect(FakeGitHub.token);
    await phoneSync.connect(FakeGitHub.token);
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
    final saves = gitHub.versions.length;
    await syncAll();
    expect(gitHub.versions, hasLength(saves));
    expect(gitHub.versions.join(), isNot(contains(FakeGitHub.token)));
  });

  test('a new, empty device takes everything and removes nothing', () async {
    await pc.addToPlaylist(await pc.createPlaylist('Mix'), [song('A')]);
    await pcSync.connect(FakeGitHub.token);
    await phoneSync.connect(FakeGitHub.token);
    await pcSync.sync();
    expect((await library(pc))['Mix'], ['A']);
    expect((await library(phone))['Mix'], ['A']);

    // Neither does a gist that was deleted on GitHub.
    gitHub.versions.clear();
    await syncAll();
    expect((await library(pc))['Mix'], ['A']);
    expect((await library(phone))['Mix'], ['A']);
  });

  test('a save by the other device in between is not lost', () async {
    final mix = await pc.createPlaylist('Mix');
    await pc.addToPlaylist(mix, [song('A')]);
    await pcSync.connect(FakeGitHub.token);
    await pc.addToPlaylist(mix, [song('B')]);
    gitHub.beforeSave = () {
      final other = SyncData.parse(gitHub.versions.last);
      final c = songOf(song('C'));
      other.playlists['Mix']!.songs[songId(c)] = c;
      gitHub.versions.add(other.encode());
    };
    await pcSync.sync();
    expect(pcSync.error, isNull);
    expect((await library(pc))['Mix'], unorderedEquals(['A', 'B', 'C']));
    expect(
      SyncData.parse(gitHub.versions.last).playlists['Mix']!.songs,
      hasLength(3),
    );
  });

  test('a file on the PC is a song to find on the phone', () async {
    final id = await pc.createPlaylist('Mix');
    await pc.addToPlaylist(id, [song('Mine', source: 'local'), song('B')]);
    await pcSync.connect(FakeGitHub.token);
    expect(gitHub.versions.last, isNot(contains('someone')));
    await phoneSync.connect(FakeGitHub.token);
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
      pcSync.connect('typo'),
      throwsA(isA<ProviderException>()),
    );
    expect(pcSync.connected, isFalse);
    expect(await pc.setting('sync_token') ?? '', isEmpty);

    await pcSync.connect(FakeGitHub.token);
    gitHub.offline = true;
    await pcSync.sync();
    expect(pcSync.error, contains('No connection'));
    expect((await library(pc))['liked'], ['A']);
    gitHub.offline = false;

    // A damaged copy is reported, and not overwritten.
    gitHub.versions.add('{"app":"super-music","version":1}');
    await pcSync.sync();
    expect(pcSync.error, contains('damaged'));
    expect(gitHub.versions, hasLength(2));
    expect((await library(pc))['liked'], ['A']);

    final later = syncOf(pc);
    await later.load();
    expect((later.connected, later.account), (true, 'someone'));
    await later.disconnect();
    expect(await pc.setting('sync_token'), '');
  });

  test('a backup adds to what is there, without the token', () async {
    await pc.addToPlaylist(await pc.createPlaylist('Mix'), [song('A')]);
    await pcSync.connect(FakeGitHub.token);
    final backup = await pcSync.backup();
    expect(backup, isNot(contains(FakeGitHub.token)));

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
