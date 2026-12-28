import 'dart:async';
import 'dart:convert';

import '../core/database.dart';
import '../core/models.dart';

/// What it takes to play a song: [track], which may be another upload of it, and
/// its address.
typedef FoundStream = ({Track track, Uri uri, DateTime until});

/// Remembers how songs were found, over restarts too.
class StreamCache {
  StreamCache(this._db);

  static const _setting = 'streams';
  static const _limit = 500;

  final MusicDatabase _db;
  final _known = <String, FoundStream>{};
  Timer? _save;

  Future<void> load() async {
    final saved = await _db.setting(_setting);
    if (saved == null) return;
    for (final MapEntry(:key, :value) in (jsonDecode(saved) as Map).entries) {
      final {'track': track, 'uri': uri, 'until': until} = value as Map;
      // Older versions noted here that only YouTube has a song.
      if (track == null || uri == null) continue;
      _known.putIfAbsent(
        key as String,
        () => (
          track: Track.fromRow((track as Map).cast()),
          uri: Uri.parse(uri as String),
          until: DateTime.fromMillisecondsSinceEpoch(until as int),
        ),
      );
    }
  }

  FoundStream? operator [](String id) {
    final found = _known[id];
    return found != null && found.until.isAfter(DateTime.now()) ? found : null;
  }

  /// The other upload that played in place of the song [id]. Its address may be
  /// outdated, but asking for that takes far less time than searching again.
  Track? replacement(String id) {
    final track = _known[id]?.track;
    return track?.id == id ? null : track;
  }

  void operator []=(String id, FoundStream found) {
    _known
      ..remove(id)
      ..[id] = found;
    if (_known.length > _limit) _known.remove(_known.keys.first);
    _changed();
  }

  void remove(String id) {
    if (_known.remove(id) != null) _changed();
  }

  void clear() {
    _known.clear();
    _changed();
  }

  void _changed() => _save ??= Timer(const Duration(seconds: 1), () {
    _save = null;
    _db
        .saveSetting(
          _setting,
          jsonEncode({
            for (final MapEntry(key: id, value: found) in _known.entries)
              id: {
                'track': found.track.toRow(),
                'uri': found.uri.toString(),
                'until': found.until.millisecondsSinceEpoch,
              },
          }),
        )
        .ignore();
  });
}
