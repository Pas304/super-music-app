// ignore_for_file: experimental_member_use
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:just_audio/just_audio.dart';

import '../providers/music_provider.dart' show userAgent;
import 'segmented_audio.dart';

/// An online track whose address is looked up when the player first opens it.
class LazyAudioSource extends StreamAudioSource {
  LazyAudioSource(this._resolve, {this._uri, this._saved, super.tag});

  final Future<Uri> Function() _resolve;
  Uri? _uri;

  /// Asked once, before the first look-up, for a copy on disk.
  Future<File?> Function()? _saved;
  File? _file;
  SegmentedAudio? _pieces;

  /// Lists of pieces that were opened ahead. The pieces last two hours, longer
  /// than the address of their list.
  static final _opened = <Uri, SegmentedAudio>{};

  /// Opens the list of pieces at [uri] ahead; false if it is a single file.
  static Future<bool> open(Uri uri) async {
    final client = http.Client();
    final response = await client
        .send(http.Request('GET', uri)..headers['User-Agent'] = userAgent)
        .timeout(const Duration(seconds: 15));
    if (response.statusCode != 200 ||
        !(response.headers['content-type'] ?? '').contains('mpegurl')) {
      client.close();
      return false;
    }
    final list = await response.stream.bytesToString();
    if (_opened.length >= 100) _opened.remove(_opened.keys.first);
    _opened[uri] = await SegmentedAudio.open(client, uri, list);
    return true;
  }

  @override
  Future<StreamAudioResponse> request([int? start, int? end]) async {
    try {
      return await _open(start, end);
    } catch (_) {
      // The link may have expired or the server hiccuped: look it up once more.
      _opened.remove(_uri);
      _uri = _file = _pieces = null;
      await Future<void>.delayed(const Duration(seconds: 1));
      return _open(start, end);
    }
  }

  Future<StreamAudioResponse> _open(int? start, int? end) async {
    if (_uri == null) {
      final saved = _saved;
      // Never switches later: the copy may have other bytes than the stream.
      _saved = null;
      if (saved != null) _file = await saved();
    }
    if (_file case final file?) {
      final length = await file.length();
      return StreamAudioResponse(
        sourceLength: length,
        contentLength: (end ?? length) - (start ?? 0),
        offset: start ?? 0,
        contentType: 'application/octet-stream',
        stream: file.openRead(start, end),
      );
    }
    _uri ??= await _resolve();
    _pieces ??= _opened[_uri];
    if (_pieces case final pieces?) return _segmented(pieces, start, end);
    final request = http.Request('GET', _uri!)
      ..headers['User-Agent'] = userAgent;
    if (start != null) {
      // just_audio's end is exclusive, HTTP's is inclusive.
      request.headers['Range'] = 'bytes=$start-${end == null ? '' : end - 1}';
    }
    final client = http.Client();
    try {
      final response = await client
          .send(request)
          .timeout(const Duration(seconds: 15));
      if (response.statusCode != 200 && response.statusCode != 206) {
        throw http.ClientException('Stream returned ${response.statusCode}');
      }
      if ((response.headers['content-type'] ?? '').toLowerCase().contains(
        'mpegurl',
      )) {
        final pieces = _pieces = await SegmentedAudio.open(
          client,
          _uri!,
          await response.stream.bytesToString(),
        );
        return await _segmented(pieces, start, end);
      }
      final partial = response.statusCode == 206;
      final total = response.headers['content-range']?.split('/').last;
      return StreamAudioResponse(
        rangeRequestsSupported:
            partial || response.headers['accept-ranges'] == 'bytes',
        sourceLength: partial ? int.tryParse(total ?? '') : null,
        contentLength: response.contentLength,
        offset: partial ? start : null,
        contentType: response.headers['content-type'] ?? 'audio/mpeg',
        stream: response.stream,
      );
    } catch (_) {
      client.close();
      rethrow;
    }
  }

  Future<StreamAudioResponse> _segmented(
    SegmentedAudio pieces,
    int? start,
    int? end,
  ) async {
    final from = start ?? 0;
    final to = end ?? pieces.length;
    return StreamAudioResponse(
      sourceLength: pieces.length,
      contentLength: to - from,
      offset: from,
      contentType: 'audio/mp4',
      stream: await pieces.read(from, to),
    );
  }
}
