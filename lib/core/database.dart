import 'package:sqflite/sqflite.dart';

import 'dart:convert';

import 'models.dart';
import 'sync_data.dart';

/// [held] is what is saved here now, in the words of [merged].
typedef SyncResult = ({SyncData merged, SyncData held, bool changed});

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

  /// Songs that are not in [trackIds] go last; missing ones keep their places.
  Future<void> reorderPlaylist(int playlistId, List<String> trackIds) =>
      _db.transaction((txn) async {
        final rows = await txn.query(
          'playlist_tracks',
          where: 'playlist_id = ?',
          whereArgs: [playlistId],
          orderBy: 'position, rowid',
        );
        final saved = [for (final row in rows) row['track_id'] as String];
        final order = {...trackIds.where(saved.contains), ...saved};
        final batch = txn.batch();
        for (final (i, id) in order.indexed) {
          batch.update(
            'playlist_tracks',
            {'position': rows[i]['position']},
            where: 'playlist_id = ? AND track_id = ?',
            whereArgs: [playlistId, id],
          );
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

  Future<SyncData> syncData() =>
      _db.transaction((txn) async => (await _syncData(txn)).data);

  /// What devices share, with the rows behind it by the same keys.
  Future<_Shared> _syncData(Transaction txn) async {
    Future<String?> setting(String key) async {
      final rows = await txn.query(
        'settings',
        where: 'key = ?',
        whereArgs: [key],
      );
      return rows.firstOrNull?['value'] as String?;
    }

    Future<Set<String>> strings(String key) async => {
      if (await setting(key) case final String saved)
        ...(jsonDecode(saved) as List).cast<String>(),
    };

    Future<(Songs, Map<String, Track>)> marked(String column) async {
      final songs = <String, Map<String, Object?>>{};
      final tracks = <String, Track>{};
      for (final row in await txn.query(
        'tracks',
        where: '$column IS NOT NULL',
        orderBy: '$column DESC, id',
        limit: column == 'played_at' ? historyLength : null,
      )) {
        final track = Track.fromRow(row);
        final song = songOf(track, at: row[column] as int);
        final key = unusedKey(songs, songId(song));
        songs[key] = song;
        tracks[key] = track;
      }
      return (songs, tracks);
    }

    final playlists = <String, SyncedPlaylist>{};
    final ids = <String, int>{};
    final playlistTracks = <String, Map<String, Track>>{};
    for (final p in await txn.query('playlists', orderBy: 'id')) {
      final rows = [
        ...await txn.rawQuery(
          'SELECT t.*, p.position FROM playlist_tracks p '
          'JOIN tracks t ON t.id = p.track_id WHERE p.playlist_id = ? '
          'ORDER BY p.position, p.rowid',
          [p['id']],
        ),
        ...await txn.query(
          'missing_songs',
          where: 'playlist_id = ?',
          whereArgs: [p['id']],
        ),
      ];
      // Not stable by itself, so rows that share a position go by their order.
      final order = List.generate(rows.length, (i) => i)
        ..sort((a, b) {
          final by = (rows[a]['position'] as int).compareTo(
            rows[b]['position'] as int,
          );
          return by == 0 ? a.compareTo(b) : by;
        });
      final songs = <String, Map<String, Object?>>{};
      final tracks = <String, Track>{};
      for (final row in order.map((i) => rows[i])) {
        final track = row.containsKey('id') ? Track.fromRow(row) : null;
        final song = track == null
            ? {
                for (final key in ['title', 'artist', 'duration_ms'])
                  key: row[key],
              }
            : songOf(track);
        final key = unusedKey(songs, songId(song));
        songs[key] = song;
        if (track != null) tracks[key] = track;
      }
      final name = p['name'] as String;
      final key = unusedKey(playlists, name);
      playlists[key] = (name: name, art: p['art'] as String?, songs: songs);
      ids[key] = p['id'] as int;
      playlistTracks[key] = tracks;
    }
    final (liked, likedTracks) = await marked('liked_at');
    final (played, playedTracks) = await marked('played_at');
    return (
      data: SyncData(
        playlists: playlists,
        liked: liked,
        played: played,
        found: SyncData.foundSongs(await setting('found_songs')),
        blockedSongs: await strings('blocked_songs'),
        blockedArtists: await strings('blocked_artists'),
        theme: await setting('theme'),
        accent: await setting('accent'),
      ),
      ids: ids,
      playlistTracks: playlistTracks,
      marked: {'liked_at': likedTracks, 'played_at': playedTracks},
    );
  }

  /// Replaces what is shared by what [combine] makes of it, all or nothing.
  /// Songs and files that are only on this device stay.
  Future<SyncResult> sync(
    SyncData Function(SyncData local) combine,
  ) => _db.transaction((txn) async {
    final before = await _syncData(txn);
    final merged = combine(before.data);
    final local = aligned(before.data, merged);
    // The rows behind `local`, which has the same order but other keys.
    Map<String, Track> rows(Songs old, Songs now, Map<String, Track> of) => {
      for (final (i, key) in old.keys.indexed) now.keys.elementAt(i): ?of[key],
    };
    var changed = false;
    final batch = txn.batch();
    void add(Track track) => batch.insert(
      'tracks',
      track.toRow(),
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );

    for (final MapEntry(:key, value: id) in before.ids.entries) {
      if (merged.playlists.containsKey(key)) continue;
      batch.delete('playlists', where: 'id = ?', whereArgs: [id]);
      changed = true;
    }
    for (final MapEntry(:key, value: playlist) in merged.playlists.entries) {
      final songs = local.playlists[key]?.songs ?? const {};
      final here = before.ids.containsKey(key)
          ? rows(
              before.data.playlists[key]!.songs,
              songs,
              before.playlistTracks[key]!,
            )
          : const <String, Track>{};
      final used = <String>{};
      final wanted = <String, Track?>{};
      for (final MapEntry(key: name, value: song) in playlist.songs.entries) {
        final mine = here[name];
        // What was combined already chose between the two devices' uploads.
        final track = mine?.providerId == 'local'
            ? mine
            : trackOf(song) ?? mine;
        // A playlist holds an upload once: the second song stays missing.
        wanted[name] = track != null && used.add(track.id) ? track : null;
      }
      final same =
          before.ids.containsKey(key) &&
          songs.length == wanted.length &&
          wanted.entries.indexed.every(
            (e) =>
                songs.keys.elementAt(e.$1) == e.$2.key &&
                here[e.$2.key]?.id == e.$2.value?.id,
          );
      if (same) continue;
      changed = true;
      final id =
          before.ids[key] ??
          await txn.insert('playlists', {
            'name': playlist.name,
            'art': playlist.art,
          });
      for (final table in ['playlist_tracks', 'missing_songs']) {
        batch.delete(table, where: 'playlist_id = ?', whereArgs: [id]);
      }
      for (final (i, MapEntry(key: name, value: track))
          in wanted.entries.indexed) {
        if (track != null) {
          add(track);
          _link(batch, id, track, i);
        } else {
          final song = playlist.songs[name]!;
          batch.insert('missing_songs', {
            'playlist_id': id,
            'position': i,
            for (final key in ['title', 'artist', 'duration_ms'])
              key: song[key],
          });
        }
      }
    }

    for (final (column, old, now, wanted) in [
      ('liked_at', before.data.liked, local.liked, merged.liked),
      ('played_at', before.data.played, local.played, merged.played),
    ]) {
      final here = rows(old, now, before.marked[column]!);
      void mark(String id, Object? at) {
        changed = true;
        batch.update('tracks', {column: at}, where: 'id = ?', whereArgs: [id]);
      }

      for (final MapEntry(:key, value: song) in wanted.entries) {
        final mine = here[key];
        final track = mine ?? trackOf(song);
        final at = song['at'] as int? ?? _now;
        if (track == null || mine != null && at == now[key]!['at']) continue;
        if (mine == null) add(track);
        mark(track.id, at);
      }
      if (column == 'played_at') continue; // Old plays only fall off the list.
      for (final MapEntry(:key, value: track) in here.entries) {
        if (!wanted.containsKey(key)) mark(track.id, null);
      }
    }

    for (final (key, old, now) in [
      ('blocked_songs', local.blockedSongs, merged.blockedSongs),
      ('blocked_artists', local.blockedArtists, merged.blockedArtists),
    ]) {
      if (old.length == now.length && old.containsAll(now)) continue;
      changed = true;
      batch.insert('settings', {
        'key': key,
        'value': jsonEncode(now.toList()),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    final found = jsonEncode(merged.found.values.toList());
    if (found != jsonEncode(local.found.values.toList())) {
      changed = true;
      batch.insert('settings', {
        'key': 'found_songs',
        'value': found,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    for (final (key, old, now) in [
      ('theme', local.theme, merged.theme),
      ('accent', local.accent, merged.accent),
    ]) {
      if (now == null || now == old) continue;
      changed = true;
      batch.insert('settings', {
        'key': key,
        'value': now,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
    final held = changed ? (await _syncData(txn)).data : before.data;
    return (merged: merged, held: aligned(held, merged), changed: changed);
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

  Future<List<Track>> recentTracks({int limit = 12}) async => _tracks(
    await _db.query(
      'tracks',
      where: 'played_at IS NOT NULL',
      orderBy: 'played_at DESC',
      limit: limit,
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

typedef _Shared = ({
  SyncData data,
  Map<String, int> ids,
  Map<String, Map<String, Track>> playlistTracks,
  Map<String, Map<String, Track>> marked,
});
