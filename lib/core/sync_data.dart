import 'dart:convert';

import 'package:flutter/foundation.dart' show listEquals;

import 'models.dart';

/// Songs by [songId], in order. A song looks like
/// `{title, artist, duration_ms, at, track}`; `track` is where it streams from,
/// and is left out for a file that only one device has.
typedef Songs = Map<String, Map<String, Object?>>;

typedef SyncedPlaylist = ({String name, String? art, Songs songs});

/// What the user's devices share, and what a backup file holds.
class SyncData {
  SyncData({
    Map<String, SyncedPlaylist>? playlists,
    Songs? liked,
    Songs? played,
    Songs? found,
    Set<String>? blockedSongs,
    Set<String>? blockedArtists,
    this.theme,
    this.accent,
  }) : playlists = playlists ?? {},
       liked = liked ?? {},
       played = played ?? {},
       found = found ?? {},
       blockedSongs = blockedSongs ?? {},
       blockedArtists = blockedArtists ?? {};

  /// By name, the only thing that is the same on every device.
  final Map<String, SyncedPlaylist> playlists;
  final Songs liked;
  final Songs played;

  /// Recognized by ear, newest first. These have an `art`, but no `track`.
  final Songs found;
  final Set<String> blockedSongs;
  final Set<String> blockedArtists;

  /// The name of the theme, and a colour like `#1db954` in place of its own;
  /// an empty one is the theme's own. Null if the user never chose.
  final String? theme;
  final String? accent;

  static const _version = 1;

  /// Throws a [FormatException] if [text] is something else.
  factory SyncData.parse(String text) {
    try {
      final json = jsonDecode(text) as Map<String, dynamic>;
      if (json['app'] != 'super-music') {
        throw const FormatException('this is not a Super Music backup');
      }
      if (json['version'] != _version) {
        throw const FormatException(
          'it was made by a newer version of the app',
        );
      }
      Set<String> strings(String key) =>
          (json[key] as List).cast<String>().toSet();
      final playlists = <String, SyncedPlaylist>{};
      for (final p
          in (json['playlists'] as List).cast<Map<String, dynamic>>()) {
        final name = p['name'] as String;
        playlists[unusedKey(playlists, name)] = (
          name: name,
          art: _link(p['art']),
          songs: _songs(p['songs']),
        );
      }
      return SyncData(
        playlists: playlists,
        liked: _songs(json['liked']),
        played: _songs(json['played']),
        // Older versions of the app leave it out.
        found: _songs(json['found'] ?? const []),
        blockedSongs: strings('blocked_songs'),
        blockedArtists: strings('blocked_artists'),
        theme: json['theme'] as String?,
        accent: json['accent'] as String?,
      );
    } on TypeError {
      throw const FormatException('the file is damaged');
    }
  }

  /// What the setting `found_songs` holds.
  static Songs foundSongs(String? saved) =>
      _songs(saved == null ? const [] : jsonDecode(saved));

  static Songs _songs(Object? rows) {
    final songs = <String, Map<String, Object?>>{};
    for (final row in (rows as List).cast<Map<String, dynamic>>()) {
      final song = <String, Object?>{
        'title': row['title'] as String,
        'artist': row['artist'] as String,
        'duration_ms': row['duration_ms'] as int?,
        if (row['at'] case final int at) 'at': at,
        'art': ?_link(row['art']),
      };
      if (row['track'] case final Map<String, dynamic> t
          // A file path means nothing here, and must not come from outside.
          when t['provider'] != 'local') {
        song['track'] = {
          for (final key in ['id', 'provider', 'album', 'uri'])
            key: t[key] as String,
          'duration_ms': t['duration_ms'] as int?,
          'art': _link(t['art']),
        };
      }
      songs[unusedKey(songs, songId(song))] = song;
    }
    return songs;
  }

  static String? _link(Object? art) =>
      art is String && art.startsWith('http') ? art : null;

  String encode() => jsonEncode({
    'app': 'super-music',
    'version': _version,
    'playlists': [
      for (final p in playlists.values)
        {'name': p.name, 'art': p.art, 'songs': p.songs.values.toList()},
    ],
    'liked': liked.values.toList(),
    'played': played.values.toList(),
    'found': found.values.toList(),
    'blocked_songs': blockedSongs.toList(),
    'blocked_artists': blockedArtists.toList(),
    'theme': ?theme,
    'accent': ?accent,
  });

  /// The part of this that [held] has too.
  SyncData within(SyncData held) {
    Songs both(Songs songs, Songs? other) => {
      for (final MapEntry(:key, :value) in songs.entries)
        if (other != null && other.containsKey(key)) key: value,
    };
    return SyncData(
      playlists: {
        for (final MapEntry(:key, value: p) in playlists.entries)
          if (held.playlists[key] case final other?)
            key: (name: p.name, art: p.art, songs: both(p.songs, other.songs)),
      },
      liked: both(liked, held.liked),
      played: both(played, held.played),
      found: both(found, held.found),
      blockedSongs: blockedSongs.intersection(held.blockedSongs),
      blockedArtists: blockedArtists.intersection(held.blockedArtists),
      theme: theme,
      accent: accent,
    );
  }
}

/// The same on every device, whichever source each one plays the song from.
String songId(Map<String, Object?> song) =>
    '${song['artist']}|${song['title']}'.toLowerCase();

/// [wanted], numbered if [taken] has it already.
String unusedKey(Map<String, Object?> taken, String wanted) {
  var key = wanted;
  for (var i = 2; taken.containsKey(key); i++) {
    key = '$wanted#$i';
  }
  return key;
}

Map<String, Object?> songOf(Track track, {int? at}) => {
  'title': track.title,
  'artist': track.artist,
  'duration_ms': track.duration?.inMilliseconds,
  'at': ?at,
  if (track.providerId != 'local')
    'track': track.toRow()
      ..removeWhere((key, _) => key == 'title' || key == 'artist'),
};

Track? trackOf(Map<String, Object?> song) => switch (song['track']) {
  final Map<String, Object?> track => Track.fromRow({
    ...track,
    'title': song['title'],
    'artist': song['artist'],
  }),
  _ => null,
};

/// Combines two devices. [base] is what both had after they last synced: what
/// one of them has lost since then was removed on purpose. Without a [base]
/// nothing is ever removed.
SyncData merge(SyncData? base, SyncData local, SyncData remote) {
  final old = base ?? SyncData();
  local = aligned(local, remote);
  Songs newest(Songs mine, Songs theirs, int count) => Map.fromEntries(
    (_mergeSongs(const {}, mine, theirs).entries.toList()
          ..sort((a, b) => _at(b.value).compareTo(_at(a.value))))
        .take(count),
  );
  return SyncData(
    playlists: {
      for (final key in {...remote.playlists.keys, ...local.playlists.keys})
        key: ?_mergePlaylist(
          old.playlists[key],
          local.playlists[key],
          remote.playlists[key],
        ),
    },
    liked: _mergeSongs(old.liked, local.liked, remote.liked),
    played: newest(local.played, remote.played, historyLength),
    found: newest(local.found, remote.found, foundLength),
    blockedSongs: _mergeKeys(
      old.blockedSongs,
      local.blockedSongs,
      remote.blockedSongs,
    ),
    blockedArtists: _mergeKeys(
      old.blockedArtists,
      local.blockedArtists,
      remote.blockedArtists,
    ),
    theme: _mergeChoice(old.theme, local.theme, remote.theme),
    accent: _mergeChoice(old.accent, local.accent, remote.accent),
  );
}

/// The synced copy wins, unless the choice was changed here since [old].
String? _mergeChoice(String? old, String? local, String? remote) =>
    remote == null || old != null && local != null && local != old
    ? local
    : remote;

/// How much of the listening history is shared.
const historyLength = 200;

/// How many songs that were recognized are kept.
const foundLength = 50;

int _at(Map<String, Object?> song) => song['at'] as int? ?? 0;

Set<String> _mergeKeys(
  Set<String> old,
  Set<String> local,
  Set<String> remote,
) => {
  for (final key in remote)
    if (local.contains(key) || !old.contains(key)) key,
  for (final key in local)
    if (!old.contains(key)) key,
};

String? _upload(Map<String, Object?>? song) =>
    (song?['track'] as Map?)?['id'] as String?;

/// Whether to stream [mine]: a device that changed the song since [old] wins,
/// or else a corrected song would be undone by the other device. If both did, or
/// [old] is lost, the synced copy wins for the same reason.
bool _keepsMine(
  Map<String, Object?>? old,
  Map<String, Object?> mine,
  Map<String, Object?> theirs,
) {
  final before = _upload(old);
  bool changed(Map<String, Object?> song) =>
      before != null && _upload(song) != null && _upload(song) != before;
  return _upload(theirs) == null || changed(mine) && !changed(theirs);
}

/// Whether [now] has the songs of [old] in another order.
bool _isReordered(Songs old, Songs now) => !listEquals(
  old.keys.where(now.containsKey).toList(),
  now.keys.where(old.containsKey).toList(),
);

/// In the order of [remote], unless the user has reordered [local].
Songs _mergeSongs(Songs old, Songs local, Songs remote) => {
  for (final key
      in _isReordered(old, local)
          ? _mergeKeys({...old.keys}, {...remote.keys}, {...local.keys})
          : _mergeKeys({...old.keys}, {...local.keys}, {...remote.keys}))
    key: switch ((local[key], remote[key])) {
      (final mine?, final theirs?) => {
        ..._keepsMine(old[key], mine, theirs) ? mine : theirs,
        if (_at(mine) > _at(theirs)) 'at': _at(mine),
      },
      (final mine, final theirs) => (mine ?? theirs)!,
    },
};

SyncedPlaylist? _mergePlaylist(
  SyncedPlaylist? old,
  SyncedPlaylist? local,
  SyncedPlaylist? remote,
) {
  final left = local ?? remote;
  if (local == null || remote == null) {
    // Deleted on one device, unless the other has added to it since.
    if (old != null && left!.songs.keys.every(old.songs.containsKey)) {
      return null;
    }
    if (old == null) return left;
  }
  return (
    name: left!.name,
    art: remote?.art ?? local?.art,
    songs: _mergeSongs(
      old?.songs ?? const {},
      (local ?? old!).songs,
      (remote ?? old!).songs,
    ),
  );
}

/// [local] with the names [remote] uses for the same uploads, as two devices
/// may have saved one upload under different titles.
SyncData aligned(SyncData local, SyncData remote) {
  Songs align(Songs songs, Songs? other) {
    if (other == null) return songs;
    Object? upload(Map<String, Object?> song) => (song['track'] as Map?)?['id'];
    final names = {
      for (final MapEntry(:key, :value) in other.entries) ?upload(value): key,
    };
    final result = <String, Map<String, Object?>>{};
    for (final MapEntry(:key, :value) in songs.entries) {
      final name = names[upload(value)];
      if (name == null ||
          other.containsKey(key) ||
          songs.containsKey(name) ||
          result.containsKey(name)) {
        result[key] = value;
      } else {
        result[name] = {
          ...value,
          'title': other[name]!['title'],
          'artist': other[name]!['artist'],
        };
      }
    }
    return result;
  }

  return SyncData(
    playlists: {
      for (final MapEntry(:key, value: p) in local.playlists.entries)
        key: (
          name: p.name,
          art: p.art,
          songs: align(p.songs, remote.playlists[key]?.songs),
        ),
    },
    liked: align(local.liked, remote.liked),
    played: align(local.played, remote.played),
    found: local.found,
    blockedSongs: local.blockedSongs,
    blockedArtists: local.blockedArtists,
    theme: local.theme,
    accent: local.accent,
  );
}
