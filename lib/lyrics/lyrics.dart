import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:yaml/yaml.dart';

import '../core/database.dart';
import '../core/models.dart';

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

  /// Null when LRCLIB has nothing. Throws if offline and not saved before.
  Future<Lyrics?> forTrack(Track track) async {
    final saved = await _db.lyrics(track.id);
    if (saved != null) return _decode(saved);

    final found = await _exact(track) ?? await _closest(track);
    if (found == null) return null;
    final row = {
      'words': found['lyricsfile'],
      'synced': found['syncedLyrics'],
      'plain': found['plainLyrics'],
    };
    await _db.saveLyrics(track.id, row);
    return _decode(row);
  }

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

  Future<Map<String, dynamic>?> _exact(Track track) async {
    final duration = track.duration;
    if (duration == null) return null;
    return await _get('get', {
      'track_name': track.title,
      'artist_name': track.artist,
      'album_name': track.album,
      'duration': '${duration.inSeconds}',
    }) as Map<String, dynamic>?;
  }

  Future<Map<String, dynamic>?> _closest(Track track) async {
    final results =
        await _get('search', {
          'track_name': track.title,
          'artist_name': track.artist,
        }) as List? ??
        const [];
    // Another recording's timing would drift, so the length has to match.
    return results
        .cast<Map<String, dynamic>>()
        .where((r) => r['syncedLyrics'] != null)
        .where((r) {
          final length = r['duration'];
          return track.duration == null ||
              length is num && (length - track.duration!.inSeconds).abs() <= 3;
        })
        .firstOrNull;
  }

  Future<Object?> _get(String path, Map<String, String> query) async {
    final response = await _client
        .get(
          Uri.https('lrclib.net', '/api/$path', query),
          headers: {'User-Agent': 'FlutterMusicPlayer/0.1'},
        )
        .timeout(const Duration(seconds: 15));
    if (response.statusCode == 404) return null;
    if (response.statusCode != 200) {
      throw http.ClientException('LRCLIB returned ${response.statusCode}');
    }
    return jsonDecode(utf8.decode(response.bodyBytes));
  }
}
