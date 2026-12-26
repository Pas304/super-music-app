// ignore_for_file: avoid_print
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:super_music_app/audio/player_handler.dart';
import 'package:super_music_app/core/app_controller.dart';
import 'package:super_music_app/core/database.dart';
import 'package:super_music_app/core/models.dart';
import 'package:super_music_app/lyrics/lyrics.dart';
import 'package:super_music_app/providers/audius_provider.dart';
import 'package:super_music_app/providers/cover_art.dart';
import 'package:super_music_app/providers/invidious_piped_provider.dart';
import 'package:super_music_app/providers/local_provider.dart';
import 'package:super_music_app/providers/music_provider.dart';
import 'package:super_music_app/providers/playlist_import.dart';
import 'package:super_music_app/providers/soundcloud_provider.dart';
import 'package:super_music_app/theme/app_theme.dart';

// Asks the real services, so it only runs on demand:
//   flutter test test/live_library_test.dart --dart-define=LIVE=true
// DB may name a COPY of a library, whose songs are then checked and fixed too. A
// run that was stopped goes on where it was.
const live = bool.fromEnvironment('LIVE');
const library = String.fromEnvironment('DB');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // Undoes the test binding's fake network, which answers 400 to everything.
  setUp(() => HttpOverrides.global = null);

  test(
    'every song is the right one and has lyrics',
    () async {
      final db = await MusicDatabase.open(
        databaseFactoryFfiNoIsolate,
        library.isEmpty ? inMemoryDatabasePath : library,
      );
      final client = http.Client();
      final providers = ProviderRegistry()
        ..register(SoundCloudProvider(client: client))
        ..register(AudiusProvider(client: client))
        ..register(InvidiousPipedProvider(client: client));
      final service = LyricsService(db, client: client);
      final app = AppController(
        db: db,
        providers: providers,
        local: LocalProvider(db, root: '', artDir: ''),
        player: PlayerHandler(
          providers,
          db,
          cacheDir: Directory.systemTemp.path,
          artUri: (_) => null,
        ),
        lyrics: service,
        covers: CoverArt(db, client: client),
        builtInThemes: [
          AppTheme.parse(File('themes/midnight.json').readAsStringSync()),
        ],
      );
      final songs = <ImportedSong>[
        for (final (title, artist, seconds) in const [
          ('Teeth (Interlude)', 'XXXTENTACION', 143),
          ("Freakin' Out", 'Dexter and The Moonrocks', 218),
          ('Bad State of Mind', 'Treaty Oak Revival', 261),
          ('Rather Be (feat. Jess Glynne)', 'Clean Bandit, Jess Glynne', 228),
          ('Molly', 'mikeeysmind', 157),
          ('Not Allowed', 'TV Girl', 168),
        ])
          (title: title, artist: artist, duration: Duration(seconds: seconds)),
      ];
      final found = await matchSongs(
        providers,
        songs,
        onProgress: (_, _) {},
        cancelled: () => false,
      );
      final tracks = <Track>[];
      for (final (i, song) in songs.indexed) {
        final track = found[i];
        print('${song.title}: ${track?.id} ${track?.duration}');
        expect(track, isNotNull, reason: song.title);
        expect(
          (track!.duration! - song.duration!).inSeconds.abs(),
          lessThanOrEqualTo(15),
        );
        tracks.add(track);
      }
      final before = library.isEmpty ? const <Track>[] : await db.tasteTracks();
      tracks.addAll(before);
      Future<void> fix() async {
        final watch = Stopwatch()..start();
        final result = await app.reverify();
        final after = {for (final t in await db.tasteTracks()) t.id};
        for (final track in before) {
          if (after.contains(track.id)) continue;
          print('REPLACED ${track.title} – ${track.artist}: ${track.id}');
        }
        print('LIBRARY $result in ${watch.elapsed}');
      }

      var (timed, plain, next) = (0, 0, 0);
      final without = <String>[];
      Future<void> work() async {
        while (next < tracks.length) {
          final track = tracks[next++];
          Object? problem;
          final lyrics = await service.forTrack(track).catchError((Object e) {
            problem = e;
            return null;
          });
          if (lyrics?.lines.isNotEmpty ?? false) {
            timed++;
          } else if (lyrics?.plain.isNotEmpty ?? false) {
            plain++;
          } else {
            without.add('${track.title} – ${track.artist} ${problem ?? ''}');
          }
        }
      }

      // Different services, so both can go at once.
      await Future.wait([
        if (library.isNotEmpty) fix(),
        for (var i = 0; i < 6; i++) work(),
      ]);
      print('LYRICS timed: $timed, plain: $plain, none: ${without.length}');
      without.forEach(print);
      final named = [
        for (final track in tracks.take(songs.length))
          await service.forTrack(track),
      ];
      expect(named.every((l) => l != null && l.lines.isNotEmpty), isTrue);
    },
    skip: !live,
    timeout: const Timeout(Duration(minutes: 20)),
  );
}
