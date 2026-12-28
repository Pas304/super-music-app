import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:super_music_app/core/database.dart';
import 'package:super_music_app/core/models.dart';
import 'package:super_music_app/providers/invidious_piped_provider.dart';
import 'package:super_music_app/providers/music_provider.dart';
import 'package:super_music_app/providers/playlist_import.dart';
import 'package:super_music_app/providers/playlist_links.dart';

const id = '37i9dQZF1DXcBWIGoYBM5M';

ImportedSong song(String title, String artist, [int? seconds]) => (
  title: title,
  artist: artist,
  duration: seconds == null ? null : Duration(seconds: seconds),
);

Track track(String title, String artist, [int seconds = 200]) => Track(
  id: 'x:$title',
  providerId: 'x',
  title: title,
  artist: artist,
  duration: Duration(seconds: seconds),
  uri: title,
);

class Source implements MusicProvider {
  Source(this.id, this.find);
  final List<Track> Function(String query) find;
  int calls = 0;

  @override
  final String id;
  @override
  String get name => id;
  @override
  Future<List<Track>> search(String query) async {
    calls++;
    return find(query);
  }

  @override
  Future<Uri> resolve(Track track) => throw UnimplementedError();
}

void main() {
  http.Response page(Object pageProps) => http.Response.bytes(
    utf8.encode(
      '<html><script id="__NEXT_DATA__" type="application/json">'
      '${jsonEncode({
        'props': {'pageProps': pageProps},
      })}</script></html>',
    ),
    200,
  );

  test('Spotify: link forms, page parsing and private playlists', () async {
    final asked = <String>[];
    final client = MockClient((request) async {
      asked.add('${request.url}');
      return page({
        'state': {
          'data': {
            'entity': {
              'name': 'Été',
              'coverArt': {
                'sources': [
                  {'url': 'https://img/1'},
                ],
              },
              'trackList': [
                {'title': 'A', 'subtitle': 'X,\u00A0Y', 'duration': 1000},
                {'title': 'Talk', 'subtitle': 'Z', 'entityType': 'episode'},
              ],
            },
          },
        },
      });
    });
    for (final link in [
      'https://open.spotify.com/playlist/$id?si=abc',
      ' https://open.spotify.com/intl-fr/playlist/$id',
      'open.spotify.com/embed/playlist/$id',
      'spotify:playlist:$id',
    ]) {
      final playlist = await fetchSpotify(link, client: client);
      expect((playlist.name, playlist.art), ('Été', 'https://img/1'));
      expect(playlist.songs, [song('A', 'X, Y', 1)]);
    }
    expect(asked.toSet(), {'https://open.spotify.com/embed/playlist/$id'});
    for (final link in [
      '',
      'https://example.com/playlist/$id',
      'spotify.com',
    ]) {
      expect(fetchSpotify(link, client: client), throwsFormatException);
    }
    await expectLater(
      fetchSpotify(
        'spotify:playlist:$id',
        client: MockClient((_) async => page({'status': 404})),
      ),
      throwsA(isA<ProviderException>()),
    );
  });

  test('YouTube: link forms, pages, videos and private playlists', () async {
    const list = 'PLMC9KNkIncKtPzgY-5rmhvj7fax8fdxoj';
    Map text(String text, {bool linked = false}) => {
      'text': {
        'runs': [
          {'text': text, if (linked) 'navigationEndpoint': {}},
        ],
      },
    };
    Map row(String title, String artist, String time, String type) => {
      'musicResponsiveListItemRenderer': {
        'thumbnail': {
          'thumbnails': [
            {'url': 'https://img/small'},
            {'url': 'https://img/$title'},
          ],
        },
        'flexColumns': [text(title), text(artist, linked: true)],
        'fixedColumns': [text(time)],
        'menu': {'musicVideoType': 'MUSIC_VIDEO_TYPE_$type'},
      },
    };
    final asked = <Map>[];
    final client = MockClient((request) async {
      expect(
        '${request.url}',
        contains('music.youtube.com/youtubei/v1/browse'),
      );
      final body = jsonDecode(request.body) as Map;
      asked.add(body);
      if (body['browseId'] == 'VLPLprivate') return http.Response('{}', 200);
      if (body['browseId'] == 'VLOLAK5uy_1') {
        final first = row('One', 'X', '1:00', 'ATV');
        final cells = first['musicResponsiveListItemRenderer'] as Map;
        (cells['flexColumns'] as List).add(text('The album'));
        return http.Response(
          jsonEncode({
            'musicPlaylistShelfRenderer': {
              'contents': [first],
            },
          }),
          200,
        );
      }
      return http.Response.bytes(
        utf8.encode(
          jsonEncode(
            body['continuation'] == 'next'
                ? {
                    'items': [row('Last', 'Z', '1:02:03', 'ATV')],
                  }
                : {
                    'header': {
                      'musicResponsiveHeaderRenderer': {
                        'title': text('Été')['text'],
                        'thumbnail': {
                          'thumbnails': [
                            {'url': 'https://img/list'},
                          ],
                        },
                      },
                    },
                    'musicPlaylistShelfRenderer': {
                      'contents': [
                        row('Studio', 'X', '3:44', 'ATV'),
                        row('Clip (Official Video)', 'Y', '4:13', 'OMV'),
                        row('W - Fan upload', 'Someone', '2:00', 'UGC'),
                        row('Talk', 'P', '59:00', 'PODCAST_EPISODE'),
                        {
                          'continuationItemRenderer': {'token': 'next'},
                        },
                      ],
                    },
                    'suggestions': [row('Not in it', 'Q', '3:00', 'ATV')],
                  },
          ),
        ),
        200,
      );
    });
    for (final link in [
      'https://music.youtube.com/playlist?list=$list&si=abc',
      'https://www.youtube.com/watch?v=aAkMkVFwAoo&list=$list',
      ' youtu.be/aAkMkVFwAoo?list=$list',
      'https://music.youtube.com/browse/VL$list',
    ]) {
      asked.clear();
      final playlist = await fetchPlaylist(link, client: client);
      expect(asked.map((b) => b['browseId'] ?? b['continuation']), [
        'VL$list', 'next', //
      ]);
      expect((playlist.name, playlist.art), ('Été', 'https://img/list'));
      expect(playlist.songs, [
        song('Studio', 'X', 224),
        song('Clip', 'Y', 253),
        song('Fan upload', 'W', 120),
        song('Last', 'Z', 3723),
      ]);
      expect(playlist.videos, {1, 2});
      expect(playlist.arts, [
        'https://img/Studio', null, null, 'https://img/Last', //
      ]);
      expect(playlist.isPartial, isFalse);
    }
    final album = await fetchPlaylist(
      'music.youtube.com/playlist?list=OLAK5uy_1',
      client: client,
    );
    expect((album.name, album.art), ('The album', 'https://img/One'));
    expect(album.songs, [song('One', 'X', 60)]);
    await expectLater(
      fetchPlaylist('youtube.com/playlist?list=PLprivate', client: client),
      throwsA(isA<ProviderException>()),
    );
    for (final link in ['', 'https://youtu.be/aAkMkVFwAoo', 'example.com']) {
      expect(fetchPlaylist(link, client: client), throwsFormatException);
    }
  });

  test('Apple Music: playlists, albums and private ones', () async {
    Map art(String name) => {
      'dictionary': {'url': 'https://img/$name/{w}x{h}bb.{f}'},
    };
    final asked = <String>[];
    final client = MockClient((request) async {
      asked.add(request.url.path);
      if (request.url.path.endsWith('private')) return http.Response('', 404);
      final data = jsonEncode({
        'data': [
          {
            'data': {
              'sections': [
                {
                  'itemKind': 'containerDetailHeaderLockup',
                  'items': [
                    {'title': 'Été', 'trackCount': 3, 'artwork': art('list')},
                  ],
                },
                {
                  'itemKind': 'trackLockup',
                  'items': [
                    {
                      'title': 'A',
                      'artistName': 'X & Y',
                      'duration': 198840,
                      'artwork': art('a'),
                    },
                    {'title': 'B', 'artistName': 'Z'},
                  ],
                },
                {
                  'itemKind': 'squareLockup',
                  'items': [
                    {'title': 'Another album'},
                  ],
                },
              ],
            },
          },
        ],
      });
      return http.Response.bytes(
        utf8.encode(
          '<script type="application/json" id="serialized-server-data">'
          '$data</script>',
        ),
        200,
      );
    });
    for (final (link, path) in [
      (
        'https://music.apple.com/fr/playlist/tubes-du-moment/pl.f4d1-6f?l=en',
        '/fr/playlist/pl.f4d1-6f',
      ),
      ('music.apple.com/playlist/pl.u-abc', '/us/playlist/pl.u-abc'),
      (
        'https://music.apple.com/us/album/merry-christmas/585972750?i=5859',
        '/us/album/585972750',
      ),
    ]) {
      final playlist = await fetchPlaylist(link, client: client);
      expect(asked.last, path);
      expect(
        (playlist.name, playlist.art),
        (
          'Été', 'https://img/list/600x600bb.jpg', //
        ),
      );
      expect(playlist.songs, [
        (
          title: 'A',
          artist: 'X & Y',
          duration: const Duration(milliseconds: 198840),
        ),
        song('B', 'Z'),
      ]);
      expect(playlist.arts, [
        'https://img/a/600x600bb.jpg', 'https://img/list/600x600bb.jpg', //
      ]);
      expect(playlist.isPartial, isTrue);
    }
    await expectLater(
      fetchPlaylist('music.apple.com/us/playlist/pl.private', client: client),
      throwsA(
        isA<ProviderException>().having((e) => '$e', '', contains('public')),
      ),
    );
  });

  test('Spotify: copied links bring in songs past the first 100', () async {
    String songId(int i) => '$i'.padLeft(22, '0');
    var failures = 1;
    final client = MockClient((request) async {
      final path = request.url.path;
      if (path == '/playlist/$id') {
        return http.Response(
          '<meta name="music:song_count" content="103"/>',
          200,
        );
      }
      if (path == '/embed/playlist/$id') {
        return page({
          'state': {
            'data': {
              'entity': {
                'name': 'Big',
                'trackList': [
                  for (var i = 0; i < 100; i++)
                    {'title': 'T$i', 'uri': 'spotify:track:${songId(i)}'},
                ],
              },
            },
          },
        });
      }
      final i = int.parse(path.split('/').last);
      if (i == 101 && failures-- > 0) return http.Response('', 429);
      if (i == 102) return page({'status': 404});
      return page({
        'state': {
          'data': {
            'entity': {
              'title': 'T$i',
              'artists': [
                {'name': 'A'},
                {'name': 'B'},
              ],
              'duration': 3000,
            },
          },
        },
      });
    });
    final first = await fetchSpotify('spotify:playlist:$id', client: client);
    expect(
      (first.songs.length, first.total, first.isPartial),
      (100, 103, true),
    );
    Future<ImportedPlaylist> add(String copied) => addSpotifySongs(
      first,
      copied,
      client: client,
      retryDelay: Duration.zero,
    );
    final all = await add(
      [
        for (var i = 0; i < 103; i++)
          'https://open.spotify.com/track/${songId(i)}',
      ].join('\n'),
    );
    expect(all.songs.length, 102, reason: 'one song is no longer public');
    expect(all.songs.last, song('T101', 'A, B', 3));
    expect(all.spotifyIds.last, songId(101));
    expect(add('nothing'), throwsFormatException);
  });

  test('files: Exportify CSV, Spotify JSON and M3U', () {
    List<ImportedPlaylist> read(String name, String text) =>
        parsePlaylistFile(name, utf8.encode(text));
    final csv = read(
      'my_mix.csv',
      '\uFEFF"Track URI","Track Name","Artist Name(s)","Duration (ms)"\r\n'
          'u,"Say ""Hi"", now","A,B",2000\r\nu,Plain,C,\r\n',
    ).single;
    expect(csv.name, 'my mix');
    expect(csv.songs, [song('Say "Hi", now', 'A,B', 2), song('Plain', 'C')]);
    expect(() => read('x.csv', 'a,b\n1,2'), throwsFormatException);
    expect(() => read('x.csv', 'name,artist\n"open,b'), throwsFormatException);

    final json = read(
      'Playlist1.json',
      '{"playlists":[{"name":"P","items":[{"track":{"trackName":"T",'
          '"artistName":"A"}},{"track":null}]},{"name":"Empty","items":[]}]}',
    );
    expect(json.single.name, 'P');
    expect(json.single.songs, [song('T', 'A')]);

    final m3u = read(
      'l.m3u',
      '#EXTM3U\n#EXTINF:123,Artist - Song\nC:\\m\\a.mp3\n\nm/Other - Two.flac',
    );
    expect(m3u.single.songs, [
      song('Song', 'Artist', 123),
      song('Two', 'Other'),
    ]);
  });

  test('matching accepts the song and refuses other versions', () {
    final hello = song('Hello - Remastered', 'ADÉLE, Someone', 200);
    expect(matchScore(hello, track('Hello', 'Adele')), 0);
    expect(matchScore(hello, track('Adele – Hello (Audio)', 'Vevo')), 0);
    expect(matchScore(hello, track('Hello (Live)', 'Adele')), isNull);
    expect(matchScore(hello, track('Hello', 'Lionel Richie')), isNull);
    expect(matchScore(hello, track('Hello', 'Adele', 260)), isNull);
    expect(matchScore(hello, track('Hello Goodbye', 'Adele')), isNull);
    expect(matchScore(hello, track('Hello', 'Adele', 216)), isNull);
    expect(matchScore(hello, track('Hello', 'AdeleVEVO', 210)), 10);
    // The singer has to be named apart from the song's own title.
    final queen = song('Killer Queen', 'Queen', 200);
    expect(matchScore(queen, track('Killer Queen', 'Some Band')), isNull);
    expect(broadScore(queen, track('Killer Queen', 'Some Band')), isNull);
    expect(matchScore(queen, track('Killer Queen', 'Queen')), 0);
    expect(matchScore(queen, track('Queen (Official)', 'Killer Queen')), 0);
    expect(matchScore(queen, track('Queen', 'Someone X Killer Queen')), isNull);
    final mind = song('Bad State of Mind', 'Band', 200);
    expect(broadScore(mind, track('State of Grace', 'Band')), isNull);
    final gong = song('Bang a Gong (Get It On)', 'T. Rex', 266);
    final upload = track('Get It On (Official Video)', 'T. Rex', 264);
    expect(matchScore(gong, upload), isNull);
    expect(broadScore(gong, upload), 2);
    expect(broadScore(gong, track('Get It On', 'Power Station', 266)), isNull);
    expect(broadScore(gong, track('Get It On (Live)', 'T Rex', 266)), isNull);
    expect(broadScore(gong, track('Get It On', 'T. Rex', 290)), isNull);
    Track upload2(String title, int seconds) => Track(
      id: title,
      providerId: 'soundcloud',
      title: title,
      artist: 'T. Rex',
      duration: Duration(seconds: seconds),
      uri: title,
    );
    expect(matchScore(gong, upload2('Bang a Gong', 268)), isNotNull);
    expect(matchScore(gong, upload2('Bang a Gong', 275)), isNull);
    // A slightly different edit will do if nothing else differs.
    expect(broadScore(gong, upload2('Bang a Gong', 275)), 9);
    expect(broadScore(gong, upload2('Bang a Gong', 285)), isNull);
    expect(broadScore(gong, upload2('Bang a Gong Again', 275)), isNull);
    expect(matchScore(gong, upload2('Bang a Gong (X Flip)', 266)), isNull);
    // A stranger's upload may hold nothing that is not accounted for.
    Track fan(String title, String by) => Track(
      id: title,
      providerId: 'soundcloud',
      title: title,
      artist: by,
      duration: const Duration(seconds: 200),
      uri: title,
    );
    final plain = song('Hello (feat. Someone)', 'ADÉLE, Someone', 200);
    for (final (title, by) in [
      ('Hello', 'Adele'),
      ('Hello', 'AdeleVEVO'),
      ('Adele ft. Someone Hello (Clip Officiel) 2015.mp3', 'a fan'),
      ('Hello (prod. Maker)', 'Adele'),
    ]) {
      expect(matchScore(plain, fan(title, by)), isNotNull, reason: title);
    }
    for (final (title, by) in [
      ('Hello 432', 'Adele'),
      ('Hello (Only Drums)', 'Adele'),
      ('Hello', 'Mexican Adele'),
      ('Hello (Adele)', 'Another Band'),
      ('Hello', 'Another Band'),
    ]) {
      expect(matchScore(plain, fan(title, by)), isNull, reason: title);
      expect(broadScore(plain, fan(title, by)), isNull, reason: title);
    }
    final remix = song('Hello (Club Remix)', 'Adele', 200);
    expect(matchScore(remix, track('Hello', 'Adele')), isNull);
    expect(matchScore(remix, track('Hello (Club Remix)', 'Adele')), 0);
    final slow = song('Hello - Slowed', 'Adele', 200);
    expect(matchScore(slow, track('Hello (Slowed)', 'Adele')), 0);
    expect(matchScore(slow, track('Hello (Super Slowed)', 'Adele')), isNull);
    expect(
      parseVideoTitle('Adele - Hello (Live Video)', '').title,
      'Hello (Live Video)',
    );
  });

  test('import falls through sources, keeps order, drops a dead one', () async {
    final dead = Source('dead', (_) => throw Exception('down'));
    final first = Source(
      'first',
      (q) => [if (q.contains('S1')) track('S1', 'A')],
    );
    final second = Source(
      'second',
      (q) => [
        if (!q.contains('S3'))
          track('${q.split(' ').last} Official Video', 'A'),
      ],
    );
    final registry = ProviderRegistry()
      ..register(dead)
      ..register(first)
      ..register(second);
    final songs = [for (var i = 0; i < 20; i++) song('S$i', 'A', 200)];
    final progress = <int>[];
    final tracks = await matchSongs(
      registry,
      songs,
      onProgress: (done, _) => progress.add(done),
      cancelled: () => false,
      retryDelay: Duration.zero,
    );
    expect(progress, [for (var i = 1; i <= 20; i++) i]);
    expect(tracks[3], isNull);
    expect(tracks[1]!.id, 'x:S1');
    expect(tracks[7]!.title, 'S7');
    expect(dead.calls, lessThan(20));

    final db = await MusicDatabase.open(
      databaseFactoryFfiNoIsolate,
      inMemoryDatabasePath,
    );
    await db.importPlaylist('Mix', songs, tracks, art: 'https://img');
    final saved = (await db.playlists()).single;
    expect((saved.trackCount, saved.art), (19, 'https://img'));
    expect((await db.playlistTracks(saved.id)).take(4).map((t) => t.title), [
      'S0', 'S1', 'S2', 'S4', //
    ]);
    expect(saved.missingCount, 1);
    expect(await db.missingSongs(saved.id), {3: songs[3]});
    await db.resolveMissing(saved.id, 3, track('By hand', 'A'));
    expect((await db.playlistTracks(saved.id))[3].title, 'By hand');
    expect((await db.playlists()).single.missingCount, 0);
    await db.close();

    var down = 12;
    final flaky = Source('flaky', (q) {
      if (down-- > 0) throw Exception('busy');
      return [track(q.split(' ').last, 'A')];
    });
    final recovered = <int>[];
    final all = await matchSongs(
      ProviderRegistry()..register(flaky),
      songs,
      onProgress: (done, _) => recovered.add(done),
      cancelled: () => false,
      retryDelay: Duration.zero,
    );
    expect(all, isNot(contains(null)), reason: 'an outage is not "not found"');
    expect(recovered.last, 20);

    var asked = 0;
    await matchSongs(
      ProviderRegistry()..register(second),
      songs,
      onProgress: (done, _) => asked = done,
      cancelled: () => asked >= 2,
    );
    expect(asked, lessThan(6));
  });
}
