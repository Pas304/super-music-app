import 'dart:convert';

import 'package:http/http.dart' as http;

import '../providers/music_provider.dart';

/// An HLS stream presented as the one file its pieces add up to, because the
/// bundled mpv cannot read HLS.
class SegmentedAudio {
  SegmentedAudio._(this._client, this._parts, this._sizes);

  final http.Client _client;
  final List<Uri> _parts;
  final List<int> _sizes;

  int get length => _sizes.fold(0, (sum, size) => sum + size);

  static Future<SegmentedAudio> open(
    http.Client client,
    Uri base,
    String playlist,
  ) async {
    final parts = segments(base, playlist);
    final sizes = await Future.wait([
      for (final part in parts)
        client
            .head(part, headers: {'User-Agent': userAgent})
            .timeout(const Duration(seconds: 15))
            .then((r) {
              final size = int.tryParse(r.headers['content-length'] ?? '');
              if (r.statusCode != 200 || size == null) throw _broken;
              return size;
            }),
    ]);
    return SegmentedAudio._(client, parts, sizes);
  }

  static const _broken = ProviderException('the stream has a missing piece');

  /// The addresses of the pieces, in order.
  static List<Uri> segments(Uri base, String playlist) {
    if (playlist.contains(RegExp('#EXT-X-(KEY|STREAM-INF|BYTERANGE)'))) {
      throw const ProviderException('this kind of stream is not supported');
    }
    return [
      if (RegExp('#EXT-X-MAP:URI="([^"]+)"').firstMatch(playlist)
          case final map?)
        base.resolve(map[1]!),
      for (final line in const LineSplitter().convert(playlist))
        if (line.trim().isNotEmpty && !line.startsWith('#'))
          base.resolve(line.trim()),
    ];
  }

  /// The bytes from [start] up to [end]. Asks for the first piece right away,
  /// so an expired link fails here and not halfway through the stream.
  Future<Stream<List<int>>> read(int start, int end) async {
    final wanted = <http.Request>[];
    var offset = 0;
    for (final (i, part) in _parts.indexed) {
      final from = (start - offset).clamp(0, _sizes[i]);
      final to = (end - offset).clamp(0, _sizes[i]);
      offset += _sizes[i];
      if (from >= to) continue;
      final request = http.Request('GET', part)
        ..headers['User-Agent'] = userAgent;
      if (from > 0 || to < _sizes[i]) {
        request.headers['Range'] = 'bytes=$from-${to - 1}';
      }
      wanted.add(request);
    }
    if (wanted.isEmpty) return const Stream.empty();
    final first = await _send(wanted.first);
    return () async* {
      yield* first;
      for (final request in wanted.skip(1)) {
        yield* await _send(request);
      }
    }();
  }

  Future<Stream<List<int>>> _send(http.Request request) async {
    final response = await _client
        .send(request)
        .timeout(const Duration(seconds: 15));
    final expected = request.headers.containsKey('Range') ? 206 : 200;
    if (response.statusCode != expected) throw _broken;
    return response.stream;
  }
}
