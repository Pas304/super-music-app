import '../core/models.dart';
import 'cover_art.dart';
import 'playlist_import.dart' show sameArtist;

/// A song as Deezer lists it. It has no audio: a source has to have it too.
typedef CatalogSong = (ImportedSong, Release);

typedef CatalogAlbum = ({int id, String title, String art, String year});

typedef CatalogArtist = ({
  String name,
  String? photo,
  List<CatalogSong> songs,
  List<CatalogAlbum> albums,
});

/// The artist called [name], or null if Deezer has none.
Future<CatalogArtist?> findArtist(CoverArt covers, String name) async {
  final rows =
      (await covers.deezer('search/artist', {
          'q': name,
          'limit': '10',
        })).where((row) => sameArtist('${row['name']}', name)).toList()
        // The others of that name are tributes and mix-ups.
        ..sort((a, b) => (b['nb_fan'] as int).compareTo(a['nb_fan'] as int));
  if (rows.isEmpty) return null;
  final artist = rows.first;
  final id = artist['id'];
  final [songs, albums] = await Future.wait([
    covers.deezer('artist/$id/top', {'limit': '10'}),
    covers.deezer('artist/$id/albums', {'limit': '50'}),
  ]);
  final photo = '${artist['picture_xl']}';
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
    photo: photo.contains('/artist//') ? null : photo,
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
