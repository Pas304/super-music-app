import 'package:sqflite/sqflite.dart';

import 'models.dart';

class MusicDatabase {
  MusicDatabase._(this._db);

  final Database _db;

  static Future<MusicDatabase> open(
    DatabaseFactory factory,
    String path,
  ) async {
    final db = await factory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 6,
        onConfigure: (db) => db.execute('PRAGMA foreign_keys = ON'),
        onUpgrade: (db, from, _) async {
          if (from < 2) {
            for (final column in ['bytes', 'used_at']) {
              await db.execute(
                'ALTER TABLE cached_tracks '
                'ADD COLUMN $column INTEGER NOT NULL DEFAULT 0',
              );
            }
          }
          if (from < 3) {
            await db.execute('ALTER TABLE playlists ADD COLUMN art TEXT');
          }
          if (from < 4) {
            for (final column in ['liked_at', 'played_at']) {
              await db.execute('ALTER TABLE tracks ADD COLUMN $column INTEGER');
            }
            await db.execute(
              'ALTER TABLE playlist_tracks '
              'ADD COLUMN position INTEGER NOT NULL DEFAULT 0',
            );
            await db.execute('UPDATE playlist_tracks SET position = rowid');
            await db.execute(_missingSongs);
          }
          if (from < 6) {
            // Only a copy of what the catalogues say, so it can start again.
            await db.execute('DROP TABLE IF EXISTS covers');
            await db.execute(_covers);
          }
        },
        onCreate: (db, _) async {
          for (final statement in _schema) {
            await db.execute(statement);
          }
        },
      ),
    );
    return MusicDatabase._(db);
  }

  static const _missingSongs = '''CREATE TABLE missing_songs(
      playlist_id INTEGER NOT NULL REFERENCES playlists(id) ON DELETE CASCADE,
      position INTEGER NOT NULL, title TEXT NOT NULL, artist TEXT NOT NULL,
      duration_ms INTEGER, PRIMARY KEY(playlist_id, position))''';

  /// Also for songs that are not saved, such as search results.
  static const _covers =
      'CREATE TABLE covers(track_id TEXT PRIMARY KEY, url TEXT, '
      'explicit INTEGER NOT NULL DEFAULT 0, link TEXT)';

  static const _schema = [
    '''CREATE TABLE tracks(
      id TEXT PRIMARY KEY, provider TEXT NOT NULL, title TEXT NOT NULL,
      artist TEXT NOT NULL, album TEXT NOT NULL, duration_ms INTEGER,
      uri TEXT NOT NULL, art TEXT,
      liked_at INTEGER, played_at INTEGER)''',
    '''CREATE TABLE playlists(
      id INTEGER PRIMARY KEY, name TEXT NOT NULL, art TEXT)''',
    '''CREATE TABLE playlist_tracks(
      playlist_id INTEGER NOT NULL REFERENCES playlists(id) ON DELETE CASCADE,
      track_id TEXT NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
      position INTEGER NOT NULL DEFAULT 0,
      PRIMARY KEY(playlist_id, track_id))''',
    '''CREATE TABLE cached_tracks(
      track_id TEXT PRIMARY KEY REFERENCES tracks(id) ON DELETE CASCADE,
      file TEXT NOT NULL,
      bytes INTEGER NOT NULL DEFAULT 0, used_at INTEGER NOT NULL DEFAULT 0)''',
    '''CREATE TABLE lyrics(
      track_id TEXT PRIMARY KEY, words TEXT, synced TEXT, plain TEXT)''',
    _missingSongs,
    _covers,
    'CREATE TABLE themes(name TEXT PRIMARY KEY, json TEXT NOT NULL)',
    'CREATE TABLE settings(key TEXT PRIMARY KEY, value TEXT NOT NULL)',
  ];

  Future<void> close() => _db.close();

  /// Updates in place: REPLACE would delete the row and cascade into playlists.
  Future<void> upsertTracks(Iterable<Track> tracks) async {
    final batch = _db.batch();
    _upsert(batch, tracks);
    await batch.commit(noResult: true);
  }

  void _upsert(Batch batch, Iterable<Track> tracks) {
    for (final track in tracks) {
      final row = track.toRow();
      final updates = row.keys
          .where((k) => k != 'id')
          .map((k) => '$k = excluded.$k')
          .join(', ');
      batch.rawInsert(
        'INSERT INTO tracks(${row.keys.join(', ')}) '
        'VALUES(${List.filled(row.length, '?').join(', ')}) '
        'ON CONFLICT(id) DO UPDATE SET $updates',
        row.values.toList(),
      );
    }
  }

  /// Everything playable offline: local files plus cached streams.
  Future<List<Track>> library() async => _tracks(
    await _db.rawQuery(
      '''
      SELECT * FROM tracks
      WHERE provider = 'local' OR id IN (SELECT track_id FROM cached_tracks)
      ORDER BY artist COLLATE NOCASE, album COLLATE NOCASE, title COLLATE NOCASE''',
    ),
  );

  Future<List<Track>> searchTracks(String providerId, String query) async {
    final escaped = query.replaceAllMapped(
      RegExp(r'[\\%_]'),
      (m) => '\\${m[0]}',
    );
    return _tracks(
      await _db.rawQuery(
        r'''SELECT * FROM tracks WHERE provider = ?1 AND (title LIKE ?2 ESCAPE '\'
            OR artist LIKE ?2 ESCAPE '\' OR album LIKE ?2 ESCAPE '\')
            ORDER BY title COLLATE NOCASE''',
        [providerId, '%$escaped%'],
      ),
    );
  }

  Future<void> removeTrack(String id) =>
      _db.delete('tracks', where: 'id = ?', whereArgs: [id]);

  Future<List<Playlist>> playlists() async {
    final rows = await _db.rawQuery('''
      SELECT p.id, p.name, p.art, COUNT(t.track_id) AS n,
        (SELECT COUNT(*) FROM missing_songs m WHERE m.playlist_id = p.id)
          AS missing FROM playlists p
      LEFT JOIN playlist_tracks t ON t.playlist_id = p.id
      GROUP BY p.id ORDER BY p.name COLLATE NOCASE''');
    return [
      for (final r in rows)
        Playlist(
          id: r['id'] as int,
          name: r['name'] as String,
          trackCount: r['n'] as int,
          missingCount: r['missing'] as int,
          art: r['art'] as String?,
        ),
    ];
  }

  Future<int> createPlaylist(String name) =>
      _db.insert('playlists', {'name': name});

  /// Saves the whole playlist or, if anything fails, none of it. [tracks] lines
  /// up with [songs]; a song without a track is kept as missing. Returns the id.
  Future<int> importPlaylist(
    String name,
    List<ImportedSong> songs,
    List<Track?> tracks, {
    String? art,
  }) => _db.transaction((txn) async {
    final id = await txn.insert('playlists', {'name': name, 'art': art});
    final batch = txn.batch();
    _upsert(batch, tracks.nonNulls);
    for (final (i, song) in songs.indexed) {
      if (tracks[i] case final track?) {
        _link(batch, id, track, i);
      } else {
        batch.insert('missing_songs', {
          'playlist_id': id,
          'position': i,
          'title': song.title,
          'artist': song.artist,
          'duration_ms': song.duration?.inMilliseconds,
        });
      }
    }
    await batch.commit(noResult: true);
    return id;
  });

  void _link(Batch batch, int playlistId, Track track, int position) =>
      batch.insert('playlist_tracks', {
        'playlist_id': playlistId,
        'track_id': track.id,
        'position': position,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);

  /// Imported songs no source had, by their position in the playlist.
  Future<Map<int, ImportedSong>> missingSongs(int playlistId) async => {
    for (final r in await _db.query(
      'missing_songs',
      where: 'playlist_id = ?',
      whereArgs: [playlistId],
      orderBy: 'position',
    ))
      r['position'] as int: (
        title: r['title'] as String,
        artist: r['artist'] as String,
        duration: switch (r['duration_ms']) {
          final int ms => Duration(milliseconds: ms),
          _ => null,
        },
      ),
  };

  /// Puts [track] where the missing song belongs, or gives up on it if null.
  Future<void> resolveMissing(int playlistId, int position, Track? track) =>
      _db.transaction((txn) async {
        final batch = txn.batch();
        if (track != null) {
          _upsert(batch, [track]);
          _link(batch, playlistId, track, position);
        }
        batch.delete(
          'missing_songs',
          where: 'playlist_id = ? AND position = ?',
          whereArgs: [playlistId, position],
        );
        await batch.commit(noResult: true);
      });

  Future<void> deletePlaylist(int id) =>
      _db.delete('playlists', where: 'id = ?', whereArgs: [id]);

  Future<List<Track>> playlistTracks(int id) async => _tracks(
    await _db.rawQuery(
      '''SELECT t.* FROM playlist_tracks p JOIN tracks t ON t.id = p.track_id
         WHERE p.playlist_id = ? ORDER BY p.position, p.rowid''',
      [id],
    ),
  );

  Future<void> addToPlaylist(int playlistId, List<Track> tracks) =>
      _db.transaction((txn) async {
        final last = Sqflite.firstIntValue(
          await txn.rawQuery(
            'SELECT MAX(position) FROM (SELECT position FROM playlist_tracks '
            'WHERE playlist_id = ?1 UNION ALL SELECT position FROM '
            'missing_songs WHERE playlist_id = ?1)',
            [playlistId],
          ),
        );
        final batch = txn.batch();
        _upsert(batch, tracks);
        for (final (i, track) in tracks.indexed) {
          _link(batch, playlistId, track, (last ?? -1) + 1 + i);
        }
        await batch.commit(noResult: true);
      });

  /// Puts [track] wherever the song [oldId] was: playlists, likes, history and
  /// its offline file. False, changing nothing, if a playlist already has both.
  Future<bool> replaceTrack(String oldId, Track track) =>
      _db.transaction((txn) async {
        final both = await txn.rawQuery(
          'SELECT 1 FROM playlist_tracks a JOIN playlist_tracks b '
          'ON a.playlist_id = b.playlist_id '
          'WHERE a.track_id = ? AND b.track_id = ?',
          [oldId, track.id],
        );
        if (both.isNotEmpty) return false;
        final batch = txn.batch();
        _upsert(batch, [track]);
        for (final column in ['liked_at', 'played_at']) {
          batch.rawUpdate(
            'UPDATE tracks SET $column = COALESCE($column, '
            '(SELECT $column FROM tracks WHERE id = ?)) WHERE id = ?',
            [oldId, track.id],
          );
        }
        for (final table in ['playlist_tracks', 'cached_tracks']) {
          batch.rawUpdate(
            'UPDATE OR IGNORE $table SET track_id = ? WHERE track_id = ?',
            [track.id, oldId],
          );
        }
        batch.delete('tracks', where: 'id = ?', whereArgs: [oldId]);
        await batch.commit(noResult: true);
        return true;
      });

  Future<List<Map<String, Object?>>> covers() => _db.query('covers');

  Future<void> saveCover(String trackId, Map<String, Object?> release) =>
      _put('covers', {'track_id': trackId, ...release});

  Future<void> setLiked(Track track, bool liked) =>
      _mark(track, {'liked_at': liked ? _now : null});

  Future<void> recordPlay(Track track) => _mark(track, {'played_at': _now});

  /// Leaves the wording of a track that is already saved alone.
  Future<void> _mark(Track track, Map<String, Object?> values) async {
    final batch = _db.batch()
      ..insert(
        'tracks',
        track.toRow(),
        conflictAlgorithm: ConflictAlgorithm.ignore,
      )
      ..update('tracks', values, where: 'id = ?', whereArgs: [track.id]);
    await batch.commit(noResult: true);
  }

  Future<List<Track>> likedTracks() async => _tracks(
    await _db.query(
      'tracks',
      where: 'liked_at IS NOT NULL',
      orderBy: 'liked_at DESC',
    ),
  );

  Future<List<Track>> recentTracks() async => _tracks(
    await _db.query(
      'tracks',
      where: 'played_at IS NOT NULL',
      orderBy: 'played_at DESC',
      limit: 12,
    ),
  );

  /// Everything the user liked, played, saved or put in a playlist.
  Future<List<Track>> tasteTracks() async => _tracks(
    await _db.rawQuery('''
      SELECT * FROM tracks WHERE provider = 'local' OR liked_at IS NOT NULL
      OR played_at IS NOT NULL OR id IN (SELECT track_id FROM playlist_tracks)
      OR id IN (SELECT track_id FROM cached_tracks) ORDER BY id'''),
  );

  Future<void> removeFromPlaylist(int playlistId, String trackId) => _db.delete(
    'playlist_tracks',
    where: 'playlist_id = ? AND track_id = ?',
    whereArgs: [playlistId, trackId],
  );

  Future<String?> cachedFile(String trackId) async =>
      (await _one('cached_tracks', 'track_id', trackId))?['file'] as String?;

  Future<void> addCachedTrack(Track track, String file, int bytes) async {
    await upsertTracks([track]);
    await _put('cached_tracks', {
      'track_id': track.id,
      'file': file,
      'bytes': bytes,
      'used_at': _now,
    });
  }

  Future<void> touchCachedTrack(String trackId) => _db.update(
    'cached_tracks',
    {'used_at': _now},
    where: 'track_id = ?',
    whereArgs: [trackId],
  );

  Future<void> removeCachedTrack(String trackId) =>
      _db.delete('cached_tracks', where: 'track_id = ?', whereArgs: [trackId]);

  /// Least recently played first.
  Future<List<({String trackId, String file, int bytes})>>
  cachedTracks() async => [
    for (final r in await _db.query('cached_tracks', orderBy: 'used_at'))
      (
        trackId: r['track_id'] as String,
        file: r['file'] as String,
        bytes: r['bytes'] as int,
      ),
  ];

  int get _now => DateTime.now().microsecondsSinceEpoch;

  Future<Map<String, Object?>?> lyrics(String trackId) =>
      _one('lyrics', 'track_id', trackId);

  Future<void> saveLyrics(String trackId, Map<String, Object?> lyrics) =>
      _put('lyrics', {'track_id': trackId, ...lyrics});

  Future<Map<String, String>> themes() async => {
    for (final r in await _db.query('themes'))
      r['name'] as String: r['json'] as String,
  };

  Future<void> saveTheme(String name, String json) =>
      _put('themes', {'name': name, 'json': json});

  Future<String?> setting(String key) async =>
      (await _one('settings', 'key', key))?['value'] as String?;

  Future<void> saveSetting(String key, String value) =>
      _put('settings', {'key': key, 'value': value});

  Future<void> _put(String table, Map<String, Object?> row) =>
      _db.insert(table, row, conflictAlgorithm: ConflictAlgorithm.replace);

  Future<Map<String, Object?>?> _one(
    String table,
    String column,
    String value,
  ) async => (await _db.query(
    table,
    where: '$column = ?',
    whereArgs: [value],
  )).firstOrNull;

  List<Track> _tracks(List<Map<String, Object?>> rows) =>
      rows.map(Track.fromRow).toList();
}
