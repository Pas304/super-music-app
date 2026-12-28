import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart'
    show JustAudioPlatform;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:sqflite_common_ffi_web/sqflite_ffi_web.dart';

import 'audio/player_handler.dart';
import 'audio/web_player_stub.dart'
    if (dart.library.js_interop) 'audio/web_player.dart';
import 'core/app_controller.dart';
import 'core/database.dart';
import 'lyrics/lyrics.dart';
import 'providers/audius_provider.dart';
import 'providers/cover_art.dart';
import 'providers/invidious_piped_provider.dart';
import 'providers/local_provider.dart';
import 'providers/music_provider.dart';
import 'providers/soundcloud_provider.dart';
import 'theme/app_theme.dart';
import 'ui/shell.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  fixWebPlayer();

  if (!kIsWeb) await _startEngine();
  await (await AudioSession.instance).configure(
    const AudioSessionConfiguration.music(),
  );

  final (:artDir, :cacheDir, :documents, :database) = kIsWeb
      ? (artDir: '', cacheDir: '', documents: '', database: 'music.db')
      : await _folders();

  final db = await MusicDatabase.open(
    kIsWeb
        ? databaseFactoryFfiWeb
        : Platform.isIOS
        ? databaseFactorySqflitePlugin
        : databaseFactoryFfi,
    database,
  );
  final local = LocalProvider(db, root: documents, artDir: artDir);
  // Searched and matched in this order.
  final providers = ProviderRegistry();
  if (kIsWeb) {
    // Browsers have no music folder.
    providers
      ..register(SoundCloudProvider(playsHls: playsHls()))
      ..register(AudiusProvider())
      ..register(InvidiousPipedProvider());
  } else {
    providers
      ..register(local)
      ..register(SoundCloudProvider())
      ..register(AudiusProvider())
      ..register(InvidiousPipedProvider());
  }

  final covers = CoverArt(db);
  final player = await AudioService.init(
    builder: () => PlayerHandler(
      providers,
      db,
      cacheDir: cacheDir,
      artUri: (track) => switch (covers.of(track)) {
        null => null,
        final art when art.startsWith('http') => Uri.parse(
          sizedCover(art, 600),
        ),
        final art => Uri.file(p.join(artDir, art)),
      },
    ),
  );

  final controller = AppController(
    db: db,
    providers: providers,
    local: local,
    player: player,
    lyrics: LyricsService(db),
    covers: covers,
    builtInThemes: [
      for (final name in [
        'midnight', 'obsidian', 'amoled', 'crimson', 'cobalt', 'amber', //
        'daylight', 'terminal',
      ])
        AppTheme.parse(await rootBundle.loadString('themes/$name.json')),
    ],
  );
  await controller.load();
  if (kIsWeb) await controller.restoreSession();
  runApp(MusicApp(controller: controller));
  player.prepareSongs(controller.recent);
  // A phone keeps the app open for days, so launching is not enough.
  AppLifecycleListener(
    onResume: () {
      player.refresh();
      controller.cloud.sync();
    },
    onHide: () {
      player.lookAhead();
      controller.cloud.flush();
      if (kIsWeb) unawaited(controller.saveSession());
    },
  );
  // First, so that both devices do not look for the same songs.
  await controller.cloud.sync();
  // Whoever switches YouTube on wants to keep it.
  if (!kIsWeb && providers.disabled.contains(AppController.youTube)) {
    await controller.leaveYouTube();
  }
  // Songs saved before matching was strict.
  unawaited(controller.reverify());
}

/// One engine on both platforms, so gapless and the equalizer behave the same.
Future<void> _startEngine() async {
  JustAudioMediaKit.title = 'Super Music App';
  JustAudioMediaKit.prefetchPlaylist = true;
  // Pitch control rewrites mpv's filter chain and would erase the equalizer.
  JustAudioMediaKit.pitch = false;
  JustAudioMediaKit.ensureInitialized(iOS: true);
  // The default gives up after 5 seconds, too soon for free servers.
  await (JustAudioPlatform.instance as JustAudioMediaKit).setMpvProperty(
    'network-timeout',
    '30',
  );
}

Future<({String artDir, String cacheDir, String documents, String database})>
_folders() async {
  final support = (await getApplicationSupportDirectory()).path;
  final documents = (await getApplicationDocumentsDirectory()).path;
  final artDir = p.join(support, 'art');
  final cacheDir = p.join(support, 'cache');
  for (final dir in [artDir, cacheDir]) {
    await Directory(dir).create(recursive: true);
  }
  // Downloads cut off by a crash or a forced quit.
  await for (final file in Directory(cacheDir).list()) {
    if (file.path.endsWith('.part')) await file.delete();
  }
  return (
    artDir: artDir,
    cacheDir: cacheDir,
    documents: documents,
    database: p.join(support, 'music.db'),
  );
}

class MusicApp extends StatelessWidget {
  const MusicApp({super.key, required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) => AppScope(
    controller: controller,
    child: Builder(
      builder: (context) => MaterialApp(
        title: 'Super Music App',
        debugShowCheckedModeBanner: false,
        theme: AppScope.of(context).theme.toThemeData(),
        home: const AppShell(),
      ),
    ),
  );
}
