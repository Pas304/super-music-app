import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:super_music_app/core/models.dart';
import 'package:super_music_app/providers/audius_provider.dart';
import 'package:super_music_app/providers/invidious_piped_provider.dart';
import 'package:super_music_app/providers/music_provider.dart';
import 'package:super_music_app/providers/playlist_import.dart';
import 'package:super_music_app/providers/soundcloud_provider.dart';

// Asks the real services, so it only runs on demand:
//   flutter test test/live_playback_test.dart --dart-define=LIVE=true
// SONGS may name a JSON file with more: [["title", "artist", seconds], …].
const live = bool.fromEnvironment('LIVE');
const songsFile = String.fromEnvironment('SONGS');

/// How long the audio at [uri] really is, from the audio itself.
Future<Duration> measure(http.Client client, Uri uri) async {
  final request = http.Request('GET', uri)
    ..headers.addAll({...agentHeader, 'Range': 'bytes=0-262143'});
  final response = await client
      .send(request)
      .timeout(const Duration(seconds: 20));
  if (response.statusCode >= 300) throw 'status ${response.statusCode}';
  final bytes = <int>[];
  await for (final chunk in response.stream.timeout(
    const Duration(seconds: 20),
  )) {
    bytes.addAll(chunk);
    if (bytes.length >= 262144) break;
  }
  final text = latin1.decode(bytes);
  if (text.startsWith('#EXTM3U')) {
    final seconds = RegExp(r'#EXTINF:([\d.]+)')
        .allMatches(text)
        .fold(0.0, (sum, m) => sum + double.parse(m[1]!));
    return Duration(milliseconds: (seconds * 1000).round());
  }
  final data = ByteData.sublistView(Uint8List.fromList(bytes));
  final header = text.indexOf('mvhd');
  if (header > 0) {
    // Version 0 has 32-bit times; the length is in units of the time scale.
    final long = data.getUint8(header + 4) == 1;
    final scale = data.getUint32(header + (long ? 24 : 16));
    final length = long
        ? data.getUint64(header + 28)
        : data.getUint32(header + 20);
    if (length > 0) return Duration(milliseconds: length * 1000 ~/ scale);
  }
  // YouTube notes it in the address, for formats without it in the header.
  if (double.tryParse(uri.queryParameters['dur'] ?? '') case final seconds?) {
    return Duration(milliseconds: (seconds * 1000).round());
  }
  final total = int.tryParse(
    response.headers['content-range']?.split('/').last ?? '',
  );
  if (total == null) throw 'unknown format';
  // An MP3 file: SoundCloud's have 128 kbps.
  return Duration(milliseconds: total * 8 ~/ 128);
}

void main() {
  test(
    'songs resolve to full-length audio, never to a clip',
    () async {
      final client = http.Client();
      final providers = ProviderRegistry()
        ..register(SoundCloudProvider(client: client))
        ..register(AudiusProvider(client: client))
        ..register(InvidiousPipedProvider(client: client));
      final songs = <ImportedSong>[
        for (final [title as String, artist as String, seconds as int] in [
          ["Freakin' Out", 'Dexter and The Moonrocks', 218],
          ['Bad State of Mind', 'Treaty Oak Revival', 262],
          ['The Boat I Row', 'Tame Impala', 239],
          ['Luxury', 'Azealia Banks', 169],
          if (songsFile.isNotEmpty)
            ...(jsonDecode(File(songsFile).readAsStringSync()) as List)
                .cast<List<dynamic>>(),
        ])
          (title: title, artist: artist, duration: Duration(seconds: seconds)),
      ];
      final clips = <String>[];
      final unmatched = <String>[];
      Future<String?> play(Track track) async {
        try {
          final uri = await providers[track.providerId]
              .resolve(track)
              .timeout(const Duration(seconds: 20));
          final length = await measure(
            client,
            uri,
          ).timeout(const Duration(seconds: 20));
          final short =
              isPreview(track.duration, length) ||
              (track.duration! - length).inSeconds.abs() > 5;
          if (short) clips.add('${track.title}: $length from ${track.id}');
          return '${track.providerId} $length';
        } catch (error) {
          // ignore: avoid_print
          print('  ${track.id}: $error');
          return null;
        }
      }

      // A browser plays the match, else another source, else YouTube's player.
      final withoutYouTube = ProviderRegistry()
        ..register(providers['soundcloud'])
        ..register(providers['audius']);
      Future<List<Track?>> match(ProviderRegistry sources) => matchSongs(
        sources,
        songs,
        onProgress: (_, _) {},
        cancelled: () => false,
      );
      final [first, other] = await Future.wait([
        match(providers),
        match(withoutYouTube),
      ]);
      Future<void> check(int i, ImportedSong song) async {
        final found = first[i];
        if (found == null) {
          unmatched.add(song.title);
          return;
        }
        final audio =
            await play(found) ??
            (other[i] == null ? null : await play(other[i]!));
        // ignore: avoid_print
        print(
          '${song.title} – ${song.artist} (${song.duration}): '
          '${audio ?? "YouTube's own player, video ${found.uri} of ${found.duration}"}',
        );
        expect(isPreview(song.duration, found.duration), isFalse);
        if (audio == null) expect(found.providerId, 'invidious_piped');
      }

      await Future.wait([
        for (final (i, song) in songs.indexed) check(i, song),
      ]);
      expect(clips, isEmpty);
      expect(unmatched, isEmpty);
    },
    skip: !live,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
