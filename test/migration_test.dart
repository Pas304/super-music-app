import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:super_music_app/audio/player_handler.dart';
import 'package:super_music_app/core/app_controller.dart';
import 'package:super_music_app/core/database.dart';
import 'package:super_music_app/core/models.dart';
import 'package:super_music_app/lyrics/lyrics.dart';
import 'package:super_music_app/providers/cover_art.dart';
import 'package:super_music_app/providers/local_provider.dart';
import 'package:super_music_app/providers/music_provider.dart';
import 'package:super_music_app/theme/app_theme.dart';

Track song(String title, String source, int seconds) => Track(
  id: '$source:$title',
  providerId: source,
  title: title,
  artist: 'Band',
  duration: Duration(seconds: seconds),
  uri: title,
);

class FakeSource implements MusicProvider, LookupProvider {
  bool offline = false;
  int searches = 0;

  @override
  String get id => 'soundcloud';
  @override
  String get name => id;
  @override
  Future<List<Track>> search(String query) async {
    searches++;
    if (offline) throw const SocketException('down');
    return [song('Known', id, 200)];
  }

  @override
  Future<Track?> lookup(Track track) async {
    if (offline) throw const SocketException('down');
    return track.uri == 'Gone' ? null : song(track.uri, id, 200);
  }

  @override
  Future<Uri> resolve(Track track) => throw UnimplementedError();
}

const _cover = 'https://cdn-images.dzcdn.net/images/cover/a/1000x1000-0-80.jpg';

http.Client deezer({int busy = 0}) => MockClient((request) async {
  if (request.url.host != 'api.deezer.com') {
    return http.Response('{"results": []}', 200);
  }
  if (busy-- > 0) {
    return http.Response('{"error": {"code": 4, "message": "Quota"}}', 200);
  }
  Map<String, Object> row(String artist, int seconds, String art) => {
    'title': 'Known',
    'duration': seconds,
    'explicit_lyrics': true,
    'link': 'https://deezer/1',
    'artist': {'name': artist},
    'album': {'title': 'Album', 'cover_xl': art},
  };
  return http.Response(
    jsonEncode({
      'data': [row('Tribute', 200, 'wrong'), row('Band', 200, _cover)],
    }),
    200,
  );
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late MusicDatabase db;
  setUp(
    () async => db = await MusicDatabase.open(
      databaseFactoryFfiNoIsolate,
      inMemoryDatabasePath,
    ),
  );
  tearDown(() => db.close());

  test('covers: the right release, waits when busy, remembers', () async {
    final covers = CoverArt(
      db,
      client: deezer(busy: 1),
      busyDelay: Duration.zero,
    );
    covers.of(song('Known', 'x', 205));
    covers.of(song('Unknown', 'x', 205));
    Future<Map<Object?, Object?>> urls() async => {
      for (final row in await db.covers()) row['track_id']: row['url'],
    };
    while ((await urls()).length < 2) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(await urls(), {'x:Known': _cover, 'x:Unknown': null});
    final later = CoverArt(db, client: MockClient((_) => fail('asked again')));
    await later.load();
    expect(later.of(song('Known', 'x', 205)), _cover);
    expect(later.of(song('Unknown', 'x', 205)), isNull);
    final release = later.release(song('Known', 'x', 205))!;
    expect((release.explicit, release.link), (true, 'https://deezer/1'));
  });

  test('covers come in the size they are shown in', () {
    expect(sizedCover(_cover, 55), contains('/250x250-'));
    expect(sizedCover(_cover, 350), contains('/600x600-'));
    expect(
      sizedCover('https://is1.mzstatic.com/a/100x100bb.jpg', 700),
      endsWith('/1000x1000bb.jpg'),
    );
    for (final small in ['00004851', '00001e02']) {
      expect(
        sizedCover('https://i.scdn.co/image/ab67616d${small}ff', 55),
        'https://i.scdn.co/image/ab67616d0000b273ff',
      );
    }
  });

  AppController controller(FakeSource source) {
    final local = LocalProvider(db, root: '', artDir: '');
    final providers = ProviderRegistry()
      ..register(local)
      ..register(source)
      ..disabled.add(AppController.youTube);
    return AppController(
      db: db,
      providers: providers,
      local: local,
      player: PlayerHandler(providers, db, cacheDir: '', artUri: (_) => null),
      lyrics: LyricsService(db),
      covers: CoverArt(db, client: deezer()),
      builtInThemes: [
        AppTheme.parse(File('themes/midnight.json').readAsStringSync()),
      ],
    );
  }

  test('checking replaces wrong songs only, and each once', () async {
    final source = FakeSource();
    final app = controller(source);
    // Another song under the right name, as a loose match saved it.
    final wrong = Track(
      id: 'soundcloud:Other',
      providerId: 'soundcloud',
      title: 'Known',
      artist: 'Band',
      duration: const Duration(seconds: 320),
      uri: 'Other',
    );
    // Right, although no search shows it.
    final rare = song('Rare', 'soundcloud', 200);
    final gone = song('Gone', 'soundcloud', 200);
    final id = await db.createPlaylist('Mix');
    await db.addToPlaylist(id, [wrong, rare, gone]);
    await db.setLiked(wrong, true);
    await db.addCachedTrack(wrong, 'no such file', 1);

    source.offline = true;
    var result = await app.reverify(retryDelay: Duration.zero);
    expect(result, (checked: 0, fixed: 0, unsure: 0));

    source.offline = false;
    result = await app.reverify(retryDelay: Duration.zero);
    expect(result, (checked: 3, fixed: 1, unsure: 1));
    expect((await db.playlistTracks(id)).map((t) => t.id), [
      'soundcloud:Known',
      rare.id,
      gone.id,
    ]);
    expect((await db.likedTracks()).single.id, 'soundcloud:Known');
    // The wrong song's audio must not play as the right one.
    expect(await db.cachedFile('soundcloud:Known'), isNull);

    source.searches = 0;
    expect((await app.reverify()).checked, 0);
    expect(source.searches, 0);
    result = await app.reverify(again: true, retryDelay: Duration.zero);
    expect(result, (checked: 3, fixed: 0, unsure: 1));

    // A device that has not checked yet may bring the wrong song back.
    await db.replaceTrack('soundcloud:Known', wrong);
    result = await app.reverify(retryDelay: Duration.zero);
    expect(result, (checked: 1, fixed: 1, unsure: 0));
  });

  test('leaving YouTube moves what it can and loses nothing', () async {
    final source = FakeSource();
    final app = controller(source);
    // The upload has a 15 second intro, so only the album's length can match.
    final known = song('Known', AppController.youTube, 215);
    final rare = song('Rare', AppController.youTube, 100);
    final id = await db.createPlaylist('Mix');
    await db.addToPlaylist(id, [rare, known, song('Last', 'soundcloud', 1)]);
    await db.setLiked(known, true);
    await db.addCachedTrack(known, 'file', 1);
    Future<List<String>> ids() async => [
      for (final track in await db.playlistTracks(id)) track.id,
    ];
    final before = await ids();

    source.offline = true;
    expect(await app.leaveYouTube(retryDelay: Duration.zero), 0);
    expect(await ids(), before);

    source.offline = false;
    expect(await app.leaveYouTube(), 1);
    expect(await ids(), [rare.id, 'soundcloud:Known', 'soundcloud:Last']);
    expect((await db.likedTracks()).single.id, 'soundcloud:Known');
    expect(await db.cachedFile('soundcloud:Known'), 'file');
    expect((await db.covers()).single['url'], _cover);

    // The one that is nowhere else is not looked for at every start.
    source.searches = 0;
    expect(await app.leaveYouTube(), 0);
    expect(source.searches, 0);
    await app.leaveYouTube(again: true);
    expect(source.searches, greaterThan(0));

    // Tapping a song that does not play does the same for that song.
    final gone = song('Known', 'audius', 200);
    final other = await db.createPlaylist('Other');
    await db.addToPlaylist(other, [gone]);
    expect((await app.player.findElsewhere!(gone))?.id, 'soundcloud:Known');
    expect((await db.playlistTracks(other)).single.id, 'soundcloud:Known');
    expect(await app.findElsewhere(rare), isNull);

    // Two saved songs never become one.
    await db.addToPlaylist(id, [known]);
    expect(await app.leaveYouTube(), 0);
    expect(await ids(), hasLength(4));
  });
}
