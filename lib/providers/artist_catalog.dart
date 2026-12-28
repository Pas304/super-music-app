import '../core/models.dart';
import 'cover_art.dart';
import 'playlist_import.dart'
    show coreTitle, firstArtist, matchScore, sameArtist;

/// A song as Deezer lists it. It has no audio: a source has to have it too.
typedef CatalogSong = (ImportedSong, Release);

typedef CatalogAlbum = ({int id, String title, String art, String year});

typedef CatalogArtist = ({
  String name,
  String? photo,
  List<CatalogSong> songs,
  List<CatalogAlbum> albums,
});

/// An album with a song that the user has.
typedef LikedAlbum = ({CatalogAlbum album, String artist});

/// The album that [track] is on; null if it came out by itself.
Future<LikedAlbum?> findAlbum(CoverArt covers, Track track) async {
  final song = (
    title: track.title,
    artist: track.artist,
    duration: track.duration,
  );
  final title = coreTitle(track.title).toLowerCase();
  for (final row in await covers.deezer('search', {
    'q': '${firstArtist(track.artist)} $title'.trim(),
    'limit': '10',
  })) {
    if (row['album']
        case {
          'id': final int id,
          'title': final String name,
          'cover_xl': final String art,
        }
        when coreTitle(name).toLowerCase() != title) {
      final found = deezerSong(row)?.$1;
      if (found == null ||
          matchScore(
                song,
                Track(
                  id: '',
                  providerId: '',
                  title: found.title,
                  artist: found.artist,
                  duration: found.duration,
                  uri: '',
                ),
              ) ==
              null) {
        continue;
      }
      return (
        album: (id: id, title: name, art: art, year: ''),
        artist: firstArtist(found.artist),
      );
    }
  }
  return null;
}

Future<Map?> _artist(CoverArt covers, String name) async {
  final rows =
      (await covers.deezer('search/artist', {
          'q': name,
          'limit': '10',
        })).where((row) => sameArtist('${row['name']}', name)).toList()
        // The others of that name are tributes and mix-ups.
        ..sort((a, b) => (b['nb_fan'] as int).compareTo(a['nb_fan'] as int));
  return rows.firstOrNull;
}

String? _photo(Map artist) => switch ('${artist['picture_xl']}') {
  // Deezer's picture for an artist without one.
  final photo when photo.contains('/artist//') => null,
  final photo => photo,
};

Future<String?> findPhoto(CoverArt covers, String name) async {
  final artist = await _artist(covers, name);
  return artist == null ? null : _photo(artist);
}

/// The best known songs of an artist, up to 50.
Future<List<CatalogSong>> findTopSongs(CoverArt covers, String name) async {
  final artist = await _artist(covers, name);
  if (artist == null) return const [];
  final rows = await covers.deezer('artist/${artist['id']}/top', {
    'limit': '50',
  });
  return rows.map(deezerSong).nonNulls.toList();
}

/// The artist called [name], or null if Deezer has none.
Future<CatalogArtist?> findArtist(CoverArt covers, String name) async {
  final artist = await _artist(covers, name);
  if (artist == null) return null;
  final id = artist['id'];
  final [songs, albums] = await Future.wait([
    covers.deezer('artist/$id/top', {'limit': '10'}),
    covers.deezer('artist/$id/albums', {'limit': '50'}),
  ]);
  // The same album may be listed once per edition.
  final seen = <String>{};
  final releases = [
    for (final row in albums)
      if (row
          case {
            'id': final int id,
            'title': final String title,
            'cover_xl': final String art,
          }
          when seen.add(title.toLowerCase()))
        (
          single: row['record_type'] == 'single',
          album: (
            id: id,
            title: title,
            art: art,
            year: '${row['release_date'] ?? ''}'.split('-').first,
          ),
        ),
  ]..sort((a, b) => b.album.year.compareTo(a.album.year));
  final full = releases.where((r) => !r.single);
  return (
    name: '${artist['name']}',
    photo: _photo(artist),
    songs: songs.map(deezerSong).nonNulls.toList(),
    albums: [for (final r in full.isEmpty ? releases : full) r.album],
  );
}

Future<List<CatalogSong>> albumSongs(
  CoverArt covers,
  CatalogAlbum album,
) async => [
  for (final row in await covers.deezer('album/${album.id}/tracks', {
    'limit': '100',
  }))
    ?deezerSong(row, cover: album.art),
];
