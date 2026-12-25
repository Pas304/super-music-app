import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:super_music_app/core/database.dart';
import 'package:super_music_app/core/models.dart';
import 'package:super_music_app/providers/artist_catalog.dart';
import 'package:super_music_app/providers/audius_provider.dart';
import 'package:super_music_app/providers/cover_art.dart';
import 'package:super_music_app/providers/invidious_piped_provider.dart';
import 'package:super_music_app/providers/music_provider.dart';
import 'package:super_music_app/providers/playlist_import.dart';

Track track(
  String title, {
  String artist = 'Band',
  String source = 'soundcloud',
  int seconds = 200,
  bool official = false,
}) => Track(
  id: '$source:$title:$artist',
  providerId: source,
  title: title,
  artist: artist,
  duration: Duration(seconds: seconds),
  uri: title,
  official: official,
);

class Source implements MusicProvider {
  Source(this.id, this.tracks);
  final List<Track> tracks;
  @override
  final String id;
  @override
  String get name => id;
  @override
  Future<List<Track>> search(String query) async => tracks;
  @override
  Future<Uri> resolve(Track track) => throw UnimplementedError();
}

const ImportedSong wanted = (
  title: 'Song',
  artist: 'Band',
  duration: Duration(seconds: 200),
);

void main() {
  Future<Track?> match(List<MusicProvider> sources, {bool only = false}) async {
    final registry = ProviderRegistry();
    sources.forEach(registry.register);
    return (await matchSongs(
      registry,
      [wanted],
      onProgress: (_, _) {},
      cancelled: () => false,
      retryDelay: Duration.zero,
      officialOnly: only,
    )).single;
  }

  test('an official release beats a closer upload by somebody else', () async {
    final upload = Source('soundcloud', [track('Song')]);
    final studio = Source('invidious_piped', [
      track('Song', source: 'invidious_piped', seconds: 203, official: true),
    ]);
    expect((await match([upload, studio]))!.providerId, 'invidious_piped');
    expect((await match([upload]))!.providerId, 'soundcloud');
    expect(await match([upload], only: true), isNull);
  });

  test('remixes, covers, talks and the like are refused', () async {
    for (final word in [
      'Remix', 'Mashup', 'Slowed', 'Reverb', 'Sped Up', 'Podcast', 'Speech', //
      'Motivational', 'Cover', 'Karaoke',
    ]) {
      expect(matchScore(wanted, track('Song ($word)')), isNull, reason: word);
      expect(
        matchScore(wanted, track('Band - Song', artist: 'Best $word')),
        isNull,
        reason: 'uploader: $word',
      );
      final asked = (
        title: 'Song ($word)',
        artist: 'Band',
        duration: wanted.duration,
      );
      expect(matchScore(asked, track('Song ($word)')), 0, reason: word);
    }
    final registry = ProviderRegistry()
      ..register(Source('soundcloud', [track('Song'), track('Song (Remix)')]));
    Future<int> found(String query) async =>
        (await registry.search(query).values.single).length;
    expect(await found('song'), 1);
    expect(await found('song remix'), 2);
  });

  test('a new search stops the requests of the old one', () async {
    final stopped = <String>[];
    final client = MockClient.streaming((request, _) async {
      await (request as http.Abortable).abortTrigger;
      stopped.add(request.url.host);
      throw http.RequestAbortedException(request.url);
    });
    final abort = Completer<void>();
    final registry = ProviderRegistry()
      ..register(AudiusProvider(client: client));
    final search = abortable(
      abort.future,
      () => registry.search('x').values.single,
    );
    await Future<void>.delayed(Duration.zero);
    expect(stopped, isEmpty);
    abort.complete();
    await expectLater(search, throwsA(isA<http.RequestAbortedException>()));
    expect(stopped, ['api.audius.co']);
  });

  test('artist names with a comma of their own stay whole', () {
    expect(artistNames('Tyler, The Creator, Kali Uchis'), [
      'Tyler, The Creator',
      'Kali Uchis',
    ]);
    expect(artistNames('Earth, Wind & Fire; A'), ['Earth, Wind & Fire', 'A']);
    expect(firstArtist(''), '');
  });

  test('reads songs from YouTube Music', () {
    Map<String, Object?> column(List<(String, String?)> runs) => {
      'musicResponsiveListItemFlexColumnRenderer': {
        'text': {
          'runs': [
            for (final (text, id) in runs)
              {
                'text': text,
                if (id != null)
                  'navigationEndpoint': {
                    'browseEndpoint': {'browseId': id},
                  },
              },
          ],
        },
      },
    };
    Map<String, Object?> row(String length) => {
      'musicResponsiveListItemRenderer': {
        'thumbnail': {
          'musicThumbnailRenderer': {
            'thumbnail': {
              'thumbnails': [
                {'url': 'https://yt3.googleusercontent.com/x=w120-h120-l90-rj'},
              ],
            },
          },
        },
        'flexColumns': [
          column([('Loser', null)]),
          column([
            ('Tame Impala', 'UC1'),
            (' & ', null),
            ('Guest', 'UC2'),
            (' • ', null),
            ('Deadbeat', 'MPREb_1'),
            (' • ', null),
            (length, null),
          ]),
        ],
        'playlistItemData': {'videoId': 'abc'},
      },
    };
    final song = parseMusicSongs({
      'contents': [row('3:44'), row('no length'), 5, null],
    }).single;
    expect(
      (song.id, song.title, song.artist, song.album, song.duration),
      (
        'invidious_piped:abc',
        'Loser',
        'Tame Impala, Guest',
        'Deadbeat',
        const Duration(minutes: 3, seconds: 44),
      ),
    );
    expect(song.official, isTrue);
    expect(sizedCover(song.art!, 500), contains('=w600-h600-'));
  });

  test('artist page: the real artist, albums newest first; no uploader '
      'pictures', () async {
    final db = await MusicDatabase.open(
      databaseFactoryFfiNoIsolate,
      inMemoryDatabasePath,
    );
    addTearDown(db.close);
    Map<String, Object> artist(int id, String name, int fans) => {
      'id': id,
      'name': name,
      'nb_fan': fans,
      'picture_xl': 'https://cdn/images/artist/$id/1000x1000-0.jpg',
    };
    Map<String, Object> album(String title, String date, String type) => {
      'id': 1,
      'title': title,
      'cover_xl': 'c',
      'release_date': date,
      'record_type': type,
    };
    final covers = CoverArt(
      db,
      client: MockClient(
        (request) async => http.Response(
          jsonEncode({
            'data': switch (request.url.path) {
              '/search/artist' => [
                artist(1, 'Band Tribute', 9),
                artist(2, 'band', 3),
                artist(3, 'Band', 8),
              ],
              '/artist/3/top' => [
                {
                  'title': 'Song',
                  'duration': 200,
                  'artist': {'name': 'Band'},
                  'contributors': [
                    {'name': 'Band'},
                    {'name': 'Guest'},
                  ],
                  'album': {'cover_xl': 'cover'},
                },
              ],
              '/artist/3/albums' => [
                album('Old', '2001-01-01', 'album'),
                album('One song', '2009-01-01', 'single'),
                album('New', '2005-01-01', 'album'),
                album('old', '2002-01-01', 'album'),
              ],
              _ => const <Object>[],
            },
          }),
          200,
        ),
      ),
    );
    final found = (await findArtist(covers, 'Band'))!;
    expect(found.photo, contains('/artist/3/'));
    expect(found.songs.single.$1.artist, 'Band, Guest');
    expect([for (final a in found.albums) a.title], ['New', 'Old']);
    expect(await findArtist(covers, 'Nobody'), isNull);

    const upload = Track(
      id: 'soundcloud:1',
      providerId: 'soundcloud',
      title: 'x',
      uri: '1',
      art: 'https://i1.sndcdn.com/a-t300x300.jpg',
    );
    expect(covers.of(upload), isNull);
  });
}
