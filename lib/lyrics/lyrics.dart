import 'dart:convert';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:http/http.dart' as http;
import 'package:yaml/yaml.dart';

import '../core/database.dart';
import '../core/models.dart';
import '../providers/music_provider.dart';
import '../providers/playlist_import.dart';

typedef LyricWord = ({Duration start, Duration end, String text});

class LyricLine {
  const LyricLine(this.start, this.text, [this.words = const []]);

  final Duration start;
  final String text;

  /// Empty when the source only has line timing.
  final List<LyricWord> words;
}

class Lyrics {
  const Lyrics({this.lines = const [], this.plain = ''});

  final List<LyricLine> lines;
  final String plain;

  /// The line being sung at [position], or -1 before the first.
  int lineAt(Duration position) =>
      lines.lastIndexWhere((line) => line.start <= position);
}

final _stamp = RegExp(r'\[(\d+):(\d{1,2}(?:\.\d+)?)\]');

List<LyricLine> parseLrc(String lrc) {
  final lines = <LyricLine>[];
  for (final raw in const LineSplitter().convert(lrc)) {
    final text = raw.replaceAll(_stamp, '').trim();
    // A repeated line may carry several timestamps.
    for (final m in _stamp.allMatches(raw)) {
      final ms =
          int.parse(m[1]!) * 60000 + (double.parse(m[2]!) * 1000).round();
      lines.add(LyricLine(Duration(milliseconds: ms), text));
    }
  }
  return lines..sort((a, b) => a.start.compareTo(b.start));
}

/// Parses LRCLIB's `lyricsfile` YAML, which has per-word timing.
List<LyricLine> parseLyricsFile(String source) {
  Duration ms(Object? value) => Duration(milliseconds: (value as num).round());
  final yaml = loadYaml(source) as YamlMap;
  return [
    for (final line in (yaml['lines'] as YamlList? ?? const []).cast<YamlMap>())
      LyricLine(ms(line['start_ms']), '${line['text']}'.trim(), [
        for (final word
            in (line['words'] as YamlList? ?? const []).cast<YamlMap>())
          (
            start: ms(word['start_ms']),
            end: ms(word['end_ms']),
            text: '${word['text']}',
          ),
      ]),
  ];
}

class LyricsService {
  LyricsService(this._db, {http.Client? client})
    : _client = client ?? http.Client();

  final MusicDatabase _db;
  final http.Client _client;

  /// Null when nobody has any. Throws if they may exist but a source did not
  /// answer. What is found is saved, so it then works offline.
  Future<Lyrics?> forTrack(Track track) async {
    final saved = await _db.lyrics(track.id);
    if (saved != null) return _decode(saved);

    Object? problem;
    Future<T?> attempt<T>(Future<T?> Function() ask) async {
      try {
        return await ask();
      } catch (error) {
        problem = error;
        return null;
      }
    }

    final names = lyricsNames(track);
    var row = await attempt(() => _exact(track));
    if (row == null || !_synced(row)) {
      final rows = await Future.wait([
        for (final song in names) attempt(() => _search(song, track.duration)),
      ]);
      final found = [?row, ...rows.nonNulls];
      row = found.where(_synced).firstOrNull ?? found.firstOrNull;
    }
    if (row == null || !_synced(row)) {
      final other = await attempt(() => _netEase(names.last, track.duration));
      if (other != null && (_synced(other) || row == null)) row = other;
    }
    // LRCLIB calls a song instrumental if one person said so.
    if (row == null || row['plain'] == _instrumental) {
      row = await attempt(() => _plain(names.last)) ?? row;
    }
    if (row == null) {
      if (problem case final problem?) throw problem;
      return null;
    }
    // A source that was down may have timed ones, so ask again next time.
    if (_synced(row) || problem == null) await _db.saveLyrics(track.id, row);
    return _decode(row);
  }

  static const _instrumental = '♪ Instrumental ♪';

  bool _synced(Map<String, Object?> row) =>
      row['words'] != null || row['synced'] != null;

  Lyrics _decode(Map<String, Object?> row) {
    var lines = const <LyricLine>[];
    if (row['words'] case final String words) {
      try {
        lines = parseLyricsFile(words);
      } catch (_) {
        // Newer or malformed file: line timing below is still good.
      }
    }
    if (lines.isEmpty) lines = parseLrc(row['synced'] as String? ?? '');
    return Lyrics(lines: lines, plain: row['plain'] as String? ?? '');
  }

  Future<Map<String, Object?>?> _exact(Track track) async {
    final duration = track.duration;
    if (duration == null) return null;
    final found = await _get('lrclib/get', {
      'track_name': track.title,
      'artist_name': track.artist,
      'duration': '${duration.inSeconds}',
    });
    return found == null ? null : _row(found as Map);
  }

  /// Null if [found] has neither words nor says that there are none.
  Map<String, Object?>? _row(Map found, {bool timed = true}) {
    String? text(String key) => switch (found[key]) {
      final String text when text.trim().isNotEmpty => text,
      _ => null,
    };
    final row = {
      'words': timed && text('syncedLyrics') != null
          ? text('lyricsfile')
          : null,
      'synced': timed ? text('syncedLyrics') : null,
      'plain':
          text('plainLyrics') ??
          (found['instrumental'] == true ? _instrumental : null),
    };
    return row.values.nonNulls.isEmpty ? null : row;
  }

  Future<Map<String, Object?>?> _search(
    ImportedSong song,
    Duration? length,
  ) async {
    final results =
        await _get('lrclib/search', {
          'track_name': song.title,
          'artist_name': song.artist,
        }) as List? ??
        const [];
    final same = [
      for (final r in results.cast<Map>())
        if (_isSong(song, r['trackName'], r['artistName'])) r,
    ];
    final rows = [
      for (final r in same)
        ?_row(r, timed: _sameLength(length, r['duration'], 1)),
    ];
    return rows.where(_synced).firstOrNull ??
        rows.where((r) => r['plain'] != _instrumental).firstOrNull ??
        rows.firstOrNull;
  }

  /// Timed lyrics from NetEase Cloud Music's website, which has no official API.
  Future<Map<String, Object?>?> _netEase(
    ImportedSong song,
    Duration? length,
  ) async {
    Map answer(Object? json) {
      if (json case {'code': 200}) return json as Map;
      throw http.ClientException('NetEase refused');
    }

    final json = answer(
      await _get('netease/search/get', {
        's': '${song.artist} ${song.title}',
        'type': '1',
        'limit': '10',
      }),
    );
    final result = json['result'];
    final songs = result is Map ? result['songs'] as List? : null;
    final same = [
      for (final s in (songs ?? const []).cast<Map>())
        if (_isSong(
          song,
          s['name'],
          (s['artists'] as List).map((a) => (a as Map)['name']).join(', '),
        ))
          s,
    ];
    bool fits(Map s) => _sameLength(length, s['duration'], 1000);
    final match = same.where(fits).firstOrNull ?? same.firstOrNull;
    if (match == null) return null;
    final lyric = answer(
      await _get('netease/song/lyric', {'id': '${match['id']}', 'lv': '1'}),
    )['lrc'];
    final lrc = withoutCredits((lyric as Map?)?['lyric'] as String? ?? '');
    final lines = parseLrc(lrc);
    if (lines.where((line) => line.text.isNotEmpty).length < 3) return null;
    return {
      'words': null,
      'synced': fits(match) ? lrc : null,
      'plain': lines.map((line) => line.text).join('\n').trim(),
    };
  }

  Future<Map<String, Object?>?> _plain(ImportedSong song) async {
    final found = await _get('ovh', {
      'artist': song.artist,
      'title': song.title,
    });
    if (found case {'lyrics': final String text} when text.trim().isNotEmpty) {
      return {'words': null, 'synced': null, 'plain': text.trim()};
    }
    return null;
  }

  static bool _isSong(ImportedSong song, Object? title, Object? artist) =>
      matchScore(
        song,
        Track(
          id: '',
          providerId: '',
          title: '$title',
          artist: '$artist',
          uri: '',
        ),
      ) !=
      null;

  /// Another recording's timing would drift, so the length has to match.
  static bool _sameLength(Duration? wanted, Object? length, int perSecond) =>
      wanted == null ||
      length is num &&
          (length / perSecond - wanted.inMilliseconds / 1000).abs() <= 3.5;

  /// Null if the source does not have it.
  Future<Object?> _get(String source, Map<String, String> query) async {
    final path = source.substring(source.indexOf('/') + 1);
    final uri = kIsWeb
        ? relay({...query, 'lyrics': source})
        : switch (source.split('/').first) {
            'lrclib' => Uri.https('lrclib.net', '/api/$path', query),
            'netease' => Uri.https('music.163.com', '/api/$path', query),
            _ => Uri(
              scheme: 'https',
              host: 'api.lyrics.ovh',
              pathSegments: ['v1', query['artist']!, query['title']!],
            ),
          };
    try {
      return await getJson(_client, uri, timeout: const Duration(seconds: 15));
    } on ProviderException catch (error) {
      if (error.statusCode == 404) return null;
      rethrow;
    }
  }
}

/// What to look [track] up as: its own names first, then the bare ones. The last
/// is the barest.
List<ImportedSong> lyricsNames(Track track) {
  ImportedSong song(String title, String artist) =>
      (title: title, artist: artist, duration: null);
  final lead = firstArtist(track.artist)
      .split(RegExp(r'\s+(?:&|x|feat\.?|ft\.?)\s+', caseSensitive: false))
      .first;
  // Uploads are often called "Artist - Song".
  final dash = track.title.indexOf(' - ');
  return {
    song(track.title, track.artist),
    if (dash > 0)
      song(
        coreTitle(track.title.substring(dash + 3)),
        track.title.substring(0, dash),
      ),
    song(coreTitle(track.title), lead),
  }.toList();
}

/// NetEase starts its lyrics with who wrote and produced the song.
String withoutCredits(String lrc) {
  final credit = RegExp(
    r'^(?:[\p{Script=Han}\s/]{2,}|(?:lyrics|written|composed|produced|arranged|mixed|mastered)\b[^:：]*)\s*[:：]',
    unicode: true,
    caseSensitive: false,
  );
  return const LineSplitter()
      .convert(lrc)
      .where((line) => !credit.hasMatch(line.replaceAll(_stamp, '').trim()))
      .join('\n');
}
