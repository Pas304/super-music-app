class Track {
  const Track({
    required this.id,
    required this.providerId,
    required this.title,
    required this.uri,
    this.artist = 'Unknown artist',
    this.album = 'Unknown album',
    this.duration,
    this.art,
    this.official = false,
  });

  /// Globally unique; providers prefix it with their own id.
  final String id;
  final String providerId;
  final String title;
  final String artist;
  final String album;
  final Duration? duration;

  /// Opaque to everything except the provider that made the track.
  final String uri;

  /// An http(s) URL, or a file name inside the app's art folder.
  final String? art;

  /// The artist's or label's own release. Only known in search results.
  final bool official;

  Map<String, Object?> toRow() => {
    'id': id,
    'provider': providerId,
    'title': title,
    'artist': artist,
    'album': album,
    'duration_ms': duration?.inMilliseconds,
    'uri': uri,
    'art': art,
  };

  factory Track.fromRow(Map<String, Object?> row) => Track(
    id: row['id'] as String,
    providerId: row['provider'] as String,
    title: row['title'] as String,
    artist: row['artist'] as String,
    album: row['album'] as String,
    duration: switch (row['duration_ms']) {
      final int ms => Duration(milliseconds: ms),
      _ => null,
    },
    uri: row['uri'] as String,
    art: row['art'] as String?,
  );
}

/// A song as another app's playlist describes it.
typedef ImportedSong = ({String title, String artist, Duration? duration});

/// An online album, playlist or artist that opens into tracks.
class Collection {
  const Collection({
    required this.id,
    required this.providerId,
    required this.title,
    required this.kind,
    this.artist = '',
    this.art,
  });

  final String id;
  final String providerId;
  final String title;
  final CollectionKind kind;
  final String artist;
  final String? art;
}

enum CollectionKind { album, artist }

class Playlist {
  const Playlist({
    required this.id,
    required this.name,
    this.trackCount = 0,
    this.missingCount = 0,
    this.art,
  });

  final int id;
  final String name;
  final int trackCount;

  /// Imported songs that no source had.
  final int missingCount;

  /// Cover URL of an imported playlist.
  final String? art;
}
