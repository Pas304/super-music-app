import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:super_music_app/audio/player_handler.dart';
import 'package:super_music_app/core/app_controller.dart';
import 'package:super_music_app/core/database.dart';
import 'package:super_music_app/core/models.dart';
import 'package:super_music_app/lyrics/lyrics.dart';
import 'package:super_music_app/main.dart';
import 'package:super_music_app/providers/cover_art.dart';
import 'package:super_music_app/providers/local_provider.dart';
import 'package:super_music_app/providers/music_provider.dart';
import 'package:super_music_app/theme/app_theme.dart';
import 'package:super_music_app/ui/home_page.dart';
import 'package:super_music_app/ui/now_playing.dart';
import 'package:super_music_app/ui/player_bar.dart';
import 'package:super_music_app/ui/queue.dart';
import 'package:super_music_app/ui/recognize_page.dart';
import 'package:super_music_app/ui/track_list.dart';

class FakeOnline
    implements MusicProvider, DiscoveryProvider, CollectionProvider {
  Track _track(String title) => Track(
    id: 'online:$title',
    providerId: id,
    title: title,
    artist: 'An artist with a name that is far too long for a phone',
    duration: const Duration(hours: 1),
    uri: title,
  );

  @override
  String get id => 'online';
  @override
  String get name => 'Online';
  @override
  Future<List<Track>> discover() async => [_track('Popular song')];
  @override
  Future<List<Track>> search(String query) async => [_track('Found $query')];
  @override
  Future<List<Collection>> searchCollections(String query) async => [
    Collection(
      id: 'a',
      providerId: id,
      title: 'An album $query',
      kind: CollectionKind.album,
    ),
  ];
  @override
  Future<List<Track>> tracksIn(Collection collection) async => [
    _track('Album song'),
  ];
  @override
  Future<Uri> resolve(Track track) => track.uri == 'slow'
      ? Completer<Uri>().future
      : throw UnimplementedError();
}

const liked = Track(
  id: 'online:l',
  providerId: 'online',
  title: 'A song with a heart',
  uri: 'l',
);

void main() {
  for (final (name, size) in [
    ('iPhone', const Size(375, 667)),
    ('desktop', const Size(1280, 720)),
  ]) {
    testWidgets('$name layout: every page renders', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final controller = (await tester.runAsync(() async {
        final db = await MusicDatabase.open(
          databaseFactoryFfiNoIsolate,
          inMemoryDatabasePath,
        );
        final local = LocalProvider(db, root: '', artDir: '');
        final providers = ProviderRegistry()
          ..register(local)
          ..register(FakeOnline());
        return AppController(
          db: db,
          providers: providers,
          local: local,
          player: PlayerHandler(
            providers,
            db,
            cacheDir: '',
            artUri: (_) => null,
          ),
          lyrics: LyricsService(
            db,
            client: MockClient((_) async => http.Response('', 404)),
          ),
          covers: CoverArt(
            db,
            client: MockClient((_) async => http.Response('{}', 200)),
          ),
          builtInThemes: [
            AppTheme.parse(File('themes/midnight.json').readAsStringSync()),
          ],
        );
      }))!;
      await tester.pumpWidget(MusicApp(controller: controller));

      final phone = size.width < 720;
      expect(find.byType(NavigationBar), phone ? findsOneWidget : findsNothing);
      expect(find.byType(PlayerBar), phone ? findsNothing : findsOneWidget);
      expect(find.byTooltip('Queue'), phone ? findsNothing : findsOneWidget);
      expect(find.text('My Wave'), findsOneWidget);
      for (final page in [
        'Search',
        'Playlists',
        'Equalizer',
        'Settings',
        'Library',
        'Home',
      ]) {
        await tester.tap(find.text(page).last);
        await tester.pump(const Duration(seconds: 1));
        expect(tester.takeException(), isNull, reason: page);
      }

      await tester.tap(find.text('Settings').last);
      await tester.pump(const Duration(seconds: 1));
      await tester.tap(find.text('Sign in or create account'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.tap(find.text('I need an account'));
      await tester.pump();
      await tester.tap(find.text('Create account'));
      await tester.pump();
      expect(find.text('Enter your email and password'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pageBack();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      await tester.tap(find.text('Search').last);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Popular song'), findsOneWidget);
      expect(find.byTooltip('More options'), findsWidgets);
      // Results come while typing, without Enter.
      await tester.enterText(find.byType(TextFormField).first, 'typed');
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Found typed'), findsNothing);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump();
      expect(find.text('Found typed'), findsOneWidget);
      await tester.enterText(find.byType(TextFormField).first, 'x');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await tester.pump();
      await tester.pump();
      expect(find.text('Found x'), findsOneWidget);

      await tester.tap(find.textContaining('far too long').last);
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await tester.pump();
      await tester.pump();
      expect(find.text('Play Artist Mix'), findsOneWidget);
      expect(find.text('Top tracks'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Back'));
      await tester.pump();
      expect(find.text('Play Artist Mix'), findsNothing);

      await tester.tap(find.text('An album x'));
      await tester.pump();
      await tester.pump();
      expect(find.text('Album song'), findsOneWidget);
      expect(tester.takeException(), isNull);

      const big = '0000000000000000000001';
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async => call.method == 'Clipboard.getData'
            ? {'text': 'https://open.spotify.com/track/$big'}
            : null,
      );
      final spotify = MockClient(
        (request) async => http.Response(
          request.url.path.startsWith('/playlist/')
              ? '<meta name="music:song_count" content="175"/>'
              : '<script id="__NEXT_DATA__" type="application/json">'
                    '${jsonEncode({
                      'props': {
                        'pageProps': {
                          'state': {
                            'data': {
                              'entity': {
                                'name': 'A playlist with quite a long name to fit',
                                'title': 'Copied song',
                                'artists': [
                                  {'name': 'Someone'},
                                ],
                                'trackList': [
                                  if (request.url.path.endsWith(big))
                                    for (var i = 0; i < 98; i++) {'title': 'Song $i', 'subtitle': 'X'},
                                  {'title': 'Found', 'subtitle': ''},
                                  {
                                    'title': 'Nowhere', 'subtitle': 'Nobody',
                                    // Too short to be the only song the fake source has.
                                    'duration': 1000,
                                  },
                                ],
                              },
                            },
                          },
                        },
                      },
                    })}</script>',
          200,
        ),
      );
      Future<void> tap(String text) async {
        await tester.ensureVisible(find.text(text).last);
        await tester.pump();
        await tester.tap(find.text(text).last);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 200)),
        );
        for (var i = 0; i < 5; i++) {
          await tester.pump(const Duration(milliseconds: 200));
        }
        expect(tester.takeException(), isNull, reason: text);
      }

      await http.runWithClient(() async {
        await tap('Playlists');
        await tap('Import playlist');
        await tap('CSV / JSON file');
        expect(find.text('Choose file'), findsOneWidget);
        await tap('Playlist link');
        await tap('Find playlist');
        expect(find.textContaining('Paste a link to a public'), findsOneWidget);
        await tester.enterText(
          find.byType(TextField).last,
          'https://open.spotify.com/playlist/$big',
        );
        await tap('Find playlist');
        expect(find.text('Songs: 100 of 175'), findsOneWidget);
        await tap('Add copied songs');
        expect(find.text('Songs: 101 of 175'), findsOneWidget);
        await tap('Back');
        await tester.enterText(
          find.byType(TextField).last,
          'https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M',
        );
        await tap('Find playlist');
        expect(find.text('Songs: 2'), findsOneWidget);
        await tap('Import');
        expect(find.textContaining('with 1 of 2 songs'), findsOneWidget);
        expect(find.text('Nowhere'), findsOneWidget);
        await tap('Done');
        expect(find.text('Tracks: 1 (not found: 1)'), findsOneWidget);
        await tap('A playlist with quite a long name to fit');
        await tap('Find them');
        await tap('Find');
        await tap('Found Nobody Nowhere');
        expect(find.text('Every song has a match.'), findsOneWidget);
        await tap('Done');

        List<String> rows() => [
          for (final tile in tester.widgetList<TrackTile>(
            find.byType(TrackTile).hitTestable(),
          ))
            tile.track.title,
        ];
        Future<void> drag(Finder what, Duration hold) async {
          await tester.ensureVisible(what);
          await tester.pump();
          final gesture = await tester.startGesture(tester.getCenter(what));
          await tester.pump(hold);
          for (var i = 0; i < 10; i++) {
            await gesture.moveBy(const Offset(0, 10));
            await tester.pump(const Duration(milliseconds: 50));
          }
          await gesture.up();
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 200)),
          );
          for (var i = 0; i < 5; i++) {
            await tester.pump(const Duration(milliseconds: 200));
          }
          expect(tester.takeException(), isNull);
        }

        final id = controller.playlists.single.id;
        Future<List<String>> saved() async => [
          for (final track in (await tester.runAsync(
            () => controller.db.playlistTracks(id),
          ))!)
            track.title,
        ];
        await tester.ensureVisible(find.byType(TrackTile).last);
        await tester.pump();
        final before = await saved();
        await drag(
          find.byType(TrackTile).hitTestable().first,
          const Duration(seconds: 1),
        );
        expect(await saved(), [...before.reversed]);
        expect(rows(), [...before.reversed]);
        final handle = find.byTooltip('Drag to reorder').hitTestable();
        expect(handle, phone ? findsNothing : findsNWidgets(2));
        if (!phone) {
          await drag(handle.first, Duration.zero);
          expect(await saved(), before);
        }
        await tester.ensureVisible(find.text('All playlists'));
        await tap('All playlists');
      }, () => spotify);
      expect(find.text('Tracks: 2'), findsOneWidget);

      await tester.runAsync(
        () => controller.toggleLike(controller.library.firstOrNull ?? liked),
      );
      await tap('Liked songs');
      expect(find.text(liked.title), findsOneWidget);
      await tester.tap(find.byTooltip('More options').hitTestable().first);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(
        find.byWidgetPredicate((w) => w is PopupMenuItem),
        findsNWidgets(9),
      );
      expect(find.text('Unlike'), findsOneWidget);
      await tap("Don't recommend");
      expect(controller.recommends(liked), isFalse);
      await tester.tap(find.byTooltip('More options').hitTestable().first);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      await tap('Recommend again');
      expect(controller.recommends(liked), isTrue);

      expect(find.text('1 song • 0 min'), findsOneWidget);
      await tester.enterText(find.byType(TextField).hitTestable(), 'zzz');
      await tester.pump();
      expect(find.text('No song here matches'), findsOneWidget);
      expect(find.byType(TrackTile).hitTestable(), findsNothing);
      await tester.enterText(find.byType(TextField).hitTestable(), 'HEART');
      await tester.pump();
      expect(find.byType(TrackTile).hitTestable(), findsOneWidget);
      await tap('All playlists');
      await tap('Home');
      final feed = find.descendant(
        of: find.byType(HomePage),
        matching: find.byWidgetPredicate(
          (w) => w is ListView && w.scrollDirection == Axis.vertical,
        ),
      );
      Future<void> reach(String text) async {
        await tester.dragUntilVisible(
          find.text(text),
          feed.first,
          const Offset(0, -80),
        );
        await tester.pump();
        expect(tester.takeException(), isNull, reason: text);
      }

      expect(find.text('Liked Songs'), findsOneWidget);
      await reach('Made for you');
      await reach('Daily Mix 1');
      await reach('Trending');
      await tester.dragUntilVisible(
        find.text('Mixes'),
        feed.first,
        const Offset(0, 300),
      );
      await tester.pump(const Duration(seconds: 1));
      await tap('Mixes');
      expect(find.text('Liked Songs'), findsNothing);
      expect(find.text('My Wave'), findsOneWidget);
      await tap('All');

      final own = controller.theme.primary;
      await tester.runAsync(() => controller.commitAccent('#ff8a3d'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(
        Theme.of(tester.element(find.text('My Wave'))).colorScheme.primary,
        const Color(0xFFFF8A3D),
      );
      await tester.runAsync(() => controller.commitAccent(''));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(controller.theme.primary, own);

      openQueue(tester.element(find.text('My Wave')));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Up next'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byTooltip('Close queue'));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));

      openKaraoke(tester.element(find.text('My Wave')));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(KaraokeScreen), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(KaraokeScreen), findsNothing);

      unawaited(
        controller.player.playTracks([
          const Track(
            id: 'online:slow',
            providerId: 'online',
            title: 'A long title for a song that takes its time (feat. Guest)',
            artist: 'Main, Second',
            uri: 'slow',
          ),
        ], from: 'Some playlist'),
      );
      await tester.pump();
      openNowPlaying(tester.element(find.text('My Wave')));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(tester.takeException(), isNull);
      expect(find.text('Some playlist'), findsOneWidget);
      final page = find.descendant(
        of: find.byType(NowPlaying),
        matching: find.byType(ListView),
      );
      expect(find.byTooltip('Repeat: off').hitTestable(), findsWidgets);
      for (final section in [
        'Show lyrics',
        'About the artist',
        'Credits',
        'Explore Main',
      ]) {
        await tester.dragUntilVisible(
          find.text(section),
          page.first,
          const Offset(0, -100),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump();
        expect(tester.takeException(), isNull, reason: section);
        if (section == 'About the artist') {
          await tester.ensureVisible(find.text('Follow'));
          await tester.pump();
          await tester.tap(find.text('Follow'));
          await tester.pump();
          expect(find.text('Following'), findsOneWidget);
          expect(controller.followedArtists.keys, ['Main']);
        }
      }
      // The header has taken the player's place.
      expect(find.text('Some playlist'), findsNothing);
      await tester.tap(find.byTooltip('Close player'));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));

      await tester.runAsync(
        () => controller.addFound((
          title: 'Heard',
          artist: 'Someone',
          duration: null,
          art: null,
        )),
      );
      openRecognizer(tester.element(find.text('My Wave')));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(find.byTooltip('Tap to identify'), findsOneWidget);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump();
      await tap('Heard');
      expect(find.text('None of your sources has this song'), findsOneWidget);
      expect(tester.takeException(), isNull);
      // The next layout would otherwise share this in-memory database.
      await tester.runAsync(controller.db.close);
    });
  }
}
