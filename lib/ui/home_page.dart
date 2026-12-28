import 'dart:math';
import 'dart:ui';

import 'package:material_ui/material_ui.dart';

import '../core/app_controller.dart';
import '../core/models.dart';
import '../core/radio.dart';
import '../providers/artist_catalog.dart';
import '../providers/music_provider.dart';
import '../providers/playlist_import.dart' show firstArtist;
import 'cloud_sync.dart';
import 'collection_view.dart';
import 'home_cards.dart';
import 'import_dialog.dart';
import 'recognize_page.dart';
import 'search_page.dart';
import 'track_list.dart';

const _cover = 150.0;

enum _Shown {
  all('All'),
  music('Music'),
  mixes('Mixes');

  const _Shown(this.label);

  final String label;
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  int? _sourcesVersion;
  late Future<List<Collection>> _albums;
  late Future<List<Track>> _trending;
  var _shown = _Shown.all;

  /// The songs that [_likedAlbums] was looked up for.
  String? _seeds;
  Future<List<LikedAlbum>>? _likedAlbums;
  ({String title, Widget cover, Future<List<Track>> tracks, String? empty})?
  _open;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final app = AppScope.of(context);
    final songs = app.albumSeeds;
    final seeds = [for (final song in songs) song.id].join(' ');
    if (seeds != _seeds) {
      _seeds = seeds;
      _likedAlbums = app.albumsWith(songs);
    }
    if (app.sourcesVersion == _sourcesVersion) return;
    _sourcesVersion = app.sourcesVersion;
    _albums = topAlbums(app.providers);
    _trending = popular(app.providers);
  }

  void _show(
    String title,
    Widget cover,
    Future<List<Track>> tracks, {
    String? empty,
  }) => setState(
    () => _open = (title: title, cover: cover, tracks: tracks, empty: empty),
  );

  Future<List<Track>> _mixTracks(AppController app, Mix mix) =>
      loadMix(app.providers, mix, allows: app.recommends);

  Future<void> _play(Future<List<Track>> loading) =>
      _run(_start(AppScope.of(context), loading));

  Future<void> _start(AppController app, Future<List<Track>> loading) async {
    final tracks = await loading;
    if (tracks.isEmpty) {
      throw const ProviderException('nothing playable here');
    }
    await app.player.playTracks(tracks);
  }

  Future<void> _run(Future<void> playing) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await playing;
    } catch (error) {
      messenger.showSnackBar(
        SnackBar(content: Text('Could not play it: ${describeError(error)}')),
      );
    }
  }

  Future<List<Track>> _albumTracks(AppController app, Collection album) =>
      (app.providers[album.providerId] as CollectionProvider)
          .tracksIn(album)
          .timeout(const Duration(seconds: 20));

  @override
  Widget build(BuildContext context) {
    if (_open case final open?) {
      return OpenedTracks(
        title: open.title,
        cover: open.cover,
        tracks: open.tracks,
        empty: open.empty ?? 'Nothing playable here',
        backLabel: 'Home',
        onBack: () => setState(() => _open = null),
      );
    }
    final app = AppScope.of(context);
    Widget songCard(List<Track> tracks, int i) => CoverCard(
      art: Artwork(track: tracks[i], size: _cover),
      title: tracks[i].title,
      subtitle: tracks[i].artist,
      onOpen: () => app.player.playTracks(tracks, index: i),
      onPlay: () => app.player.playTracks(tracks, index: i),
      onAdd: () => addToPlaylist(context, () => [tracks[i]]),
    );
    final names = _names(app);
    final music = _shown != _Shown.mixes;
    final mixes = _shown != _Shown.music;
    return ListView(
      padding: listPadding(context, vertical: 12),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Wrap(
            spacing: 8,
            children: [
              for (final shown in _Shown.values)
                ChoiceChip(
                  label: Text(shown.label),
                  selected: shown == _shown,
                  showCheckmark: false,
                  shape: const StadiumBorder(),
                  selectedColor: app.theme.primary,
                  labelStyle: shown == _shown
                      ? TextStyle(
                          color: Theme.of(context).colorScheme.onPrimary,
                          fontWeight: FontWeight.bold,
                        )
                      : null,
                  onSelected: (_) => setState(() => _shown = shown),
                ),
            ],
          ),
        ),
        const SyncBanner(),
        if (music) _quickGrid(app, names),
        if (mixes)
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 16, 16, 0),
            child: _WaveCard(),
          ),
        if (_shown == _Shown.all)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Card(
              margin: EdgeInsets.zero,
              clipBehavior: Clip.antiAlias,
              child: ListTile(
                leading: const RecognizeButton(),
                title: const Text('What song is this?'),
                subtitle: const Text('Let the app listen and name it'),
                onTap: () => openRecognizer(context),
              ),
            ),
          ),
        if (music && app.artists.isNotEmpty)
          _loading('Albums featuring songs you like', _likedAlbums, (found, i) {
            final (:album, :artist) = found[i];
            final cover = PlaylistCover(album.art, size: _cover);
            Future<List<Track>> songs() async =>
                app.playable(await albumSongs(app.covers, album));
            return CoverCard(
              art: cover,
              title: album.title,
              subtitle: artist,
              onOpen: () => _show(album.title, cover, songs()),
              onPlay: () => _play(songs()),
              onAdd: () => addToPlaylist(context, songs),
            );
          }),
        if (mixes && app.artistMix.isNotEmpty)
          CardRow('Your top mixes', [
            for (final mix in app.artistMix)
              CoverCard(
                key: ValueKey(mix.label),
                art: ArtistMixCover(mix, size: _cover),
                title: mix.label,
                subtitle: 'Your songs and more like them',
                byArtists: false,
                onOpen: () => _run(app.playArtistMix(mix)),
                onPlay: () => _run(app.playArtistMix(mix)),
                onAdd: () =>
                    addToPlaylist(context, () => app.artistMixSongs(mix)),
              ),
          ]),
        if (music && (app.recent.isNotEmpty || app.playlists.isNotEmpty))
          CardRow('Recents', [
            for (final i in Iterable<int>.generate(app.recent.length))
              songCard(app.recent, i),
            for (final playlist in app.playlists)
              CoverCard(
                art: PlaylistCover(playlist.art, size: _cover),
                title: playlist.name,
                subtitle: 'Playlist',
                byArtists: false,
                onOpen: () => _openPlaylist(app, playlist),
                onPlay: () => _play(app.db.playlistTracks(playlist.id)),
              ),
          ]),
        if (music && names.isNotEmpty)
          CardRow('Your favorite artists', [
            for (final name in names.take(20)) ArtistCircle(name),
          ], height: ArtistCircle.height(context)),
        if (mixes)
          CardRow('Made for you', [
            for (final mix in app.mixes)
              FeatureCard(
                art: _MixCover(mix),
                title: 'Daily Mix ${mix.number}',
                subtitle: mix.genre == null
                    ? 'With ${mix.label} and more like them'
                    : 'Popular in ${mix.label}',
                songs: [for (final t in mix.tracks.take(4)) t.title].join(', '),
                onOpen: () => _show(
                  'Daily Mix ${mix.number}',
                  _MixCover(mix),
                  _mixTracks(app, mix),
                ),
                onSave: () =>
                    addToPlaylist(context, () => _mixTracks(app, mix)),
                onPlay: () => _play(_mixTracks(app, mix)),
              ),
          ], height: FeatureCard.height(context)),
        if (music) ...[
          _loading(
            'Top albums',
            _albums,
            (albums, i) => CoverCard(
              art: PlaylistCover(albums[i].art, size: _cover),
              title: albums[i].title,
              subtitle: albums[i].artist,
              onOpen: () => _show(
                albums[i].title,
                PlaylistCover(albums[i].art, size: _cover),
                _albumTracks(app, albums[i]),
              ),
              onPlay: () => _play(_albumTracks(app, albums[i])),
              onAdd: () =>
                  addToPlaylist(context, () => _albumTracks(app, albums[i])),
            ),
          ),
          _loading('Trending', _trending, songCard),
        ],
      ],
    );
  }

  /// Followed artists first, then those of the user's songs.
  static List<String> _names(AppController app) {
    final seen = <String>{};
    return [
      for (final name in [
        ...app.followedArtists.keys,
        for (final artist in app.artists) artist.name,
      ])
        if (seen.add(name.toLowerCase())) name,
    ];
  }

  void _openPlaylist(AppController app, Playlist playlist) => _show(
    playlist.name,
    PlaylistCover(playlist.art, size: coverSize),
    app.db.playlistTracks(playlist.id),
  );

  /// The liked songs, up to four playlists, and the artists heard last.
  Widget _quickGrid(AppController app, List<String> names) {
    final size = QuickTile.height(context);
    final playlists = app.playlists.take(4);
    final artists = {
      for (final track in app.recent)
        if (track.artist != 'Unknown artist') firstArtist(track.artist),
      ...names,
    }.take(7 - playlists.length);
    final tiles = [
      QuickTile(
        art: const LikedCover(),
        title: 'Liked Songs',
        onTap: () => _show(
          'Liked Songs',
          const LikedCover(),
          app.db.likedTracks(),
          empty: 'Songs that you give a heart show up here',
        ),
      ),
      for (final playlist in playlists)
        QuickTile(
          art: PlaylistCover(playlist.art, size: size),
          title: playlist.name,
          onTap: () => _openPlaylist(app, playlist),
        ),
      for (final name in artists)
        QuickTile(
          key: ValueKey(name),
          art: ArtistPhoto(name, size: size),
          title: name,
          onTap: () => app.openArtist(name),
        ),
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        spacing: 8,
        children: [
          for (var i = 0; i < tiles.length; i += 2)
            Row(
              spacing: 8,
              children: [
                Expanded(child: tiles[i]),
                Expanded(
                  child: i + 1 < tiles.length ? tiles[i + 1] : const SizedBox(),
                ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _loading<T>(
    String title,
    Future<List<T>>? items,
    Widget Function(List<T> items, int index) card,
  ) => FutureBuilder(
    future: items,
    builder: (context, snapshot) {
      if (!snapshot.hasData && !snapshot.hasError) {
        return CardRow(title, const [], message: 'Loading…');
      }
      final items = snapshot.data;
      if (items == null) {
        return CardRow(
          title,
          const [],
          message: 'Unavailable: ${describeError(snapshot.error)}',
        );
      }
      if (items.isEmpty) return const SizedBox.shrink();
      return CardRow(title, [
        for (var i = 0; i < items.length; i++) card(items, i),
      ]);
    },
  );
}

/// A heading over cards that scroll sideways, by drag, trackpad or arrows.
class CardRow extends StatefulWidget {
  const CardRow(this.title, this.cards, {super.key, this.message, this.height});

  final String title;
  final List<Widget> cards;
  final String? message;

  /// That of a [CoverCard] if null.
  final double? height;

  @override
  State<CardRow> createState() => _CardRowState();
}

class _CardRowState extends State<CardRow> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _move(int direction) => _scroll.animateTo(
    (_scroll.offset + direction * _scroll.position.viewportDimension * 0.8)
        .clamp(0, _scroll.position.maxScrollExtent),
    duration: const Duration(milliseconds: 300),
    curve: Curves.easeOut,
  );

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 24, 8, 8),
        child: Row(
          children: [
            Expanded(
              child: Text(
                widget.title,
                style: Theme.of(context).textTheme.titleLarge
                    ?.copyWith(fontWeight: FontWeight.bold),
              ),
            ),
            if (widget.cards.isNotEmpty) ...[
              IconButton(
                tooltip: 'Back',
                icon: const Icon(Icons.chevron_left),
                onPressed: () => _move(-1),
              ),
              IconButton(
                tooltip: 'More',
                icon: const Icon(Icons.chevron_right),
                onPressed: () => _move(1),
              ),
            ],
          ],
        ),
      ),
      if (widget.message case final message?)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Text(message),
        )
      else
        SizedBox(
          height:
              widget.height ??
              _cover + 24 + MediaQuery.textScalerOf(context).scale(44),
          child: ScrollConfiguration(
            // By default a mouse cannot drag a list.
            behavior: ScrollConfiguration.of(context)
                .copyWith(dragDevices: PointerDeviceKind.values.toSet()),
            child: ListView.builder(
              controller: _scroll,
              scrollDirection: Axis.horizontal,
              itemCount: widget.cards.length,
              itemBuilder: (_, i) => widget.cards[i],
            ),
          ),
        ),
    ],
  );
}

/// A cover over a title and who it is by.
class CoverCard extends StatefulWidget {
  const CoverCard({
    super.key,
    required this.art,
    required this.title,
    required this.subtitle,
    required this.onOpen,
    required this.onPlay,
    this.onAdd,
    this.byArtists = true,
  });

  final Widget art;
  final String title;
  final String subtitle;
  final VoidCallback onOpen;
  final VoidCallback onPlay;
  final VoidCallback? onAdd;

  /// Whether [subtitle] lists artists, whose pages it then opens.
  final bool byArtists;

  @override
  State<CoverCard> createState() => _CoverCardState();
}

class _CoverCardState extends State<CoverCard> {
  bool _hovered = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final touch = theme.platform == TargetPlatform.iOS;
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onFocusChange: (focused) => setState(() => _focused = focused),
        child: InkWell(
          onTap: widget.onOpen,
          borderRadius: BorderRadius.circular(
            AppScope.of(context).theme.radius,
          ),
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: SizedBox(
              width: _cover,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Stack(
                    children: [
                      SizedBox.square(dimension: _cover, child: widget.art),
                      Positioned(
                        right: 4,
                        bottom: 4,
                        child: AnimatedOpacity(
                          opacity: touch || _hovered || _focused ? 1 : 0,
                          duration: const Duration(milliseconds: 150),
                          child: Row(
                            children: [
                              if (widget.onAdd case final add?)
                                IconButton.filledTonal(
                                  tooltip: 'Add ${widget.title} to a playlist',
                                  icon: const Icon(Icons.playlist_add),
                                  onPressed: add,
                                ),
                              IconButton.filled(
                                tooltip: 'Play ${widget.title}',
                                icon: const Icon(Icons.play_arrow),
                                onPressed: widget.onPlay,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    widget.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall,
                  ),
                  DefaultTextStyle.merge(
                    style: theme.textTheme.bodySmall,
                    child: widget.byArtists
                        ? ArtistNames(widget.subtitle)
                        : Text(
                            widget.subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A gradient with a halftone wave of dots, different for every mix.
class _MixCover extends StatelessWidget {
  const _MixCover(this.mix);

  final Mix mix;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(
      AppScope.of(context).theme.radius.clamp(0, 40),
    ),
    child: Stack(
      children: [
        Positioned.fill(
          child: switch (mix.tracks.firstOrNull) {
            null => CustomPaint(painter: _DotsPainter(mix.number)),
            final track => Artwork(track: track, size: _cover),
          },
        ),
        if (mix.tracks.isNotEmpty)
          const Positioned.fill(
            // Keeps the name readable on a bright cover.
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.center,
                  colors: [Colors.black87, Colors.transparent],
                ),
              ),
            ),
          ),
        Padding(
          padding: const EdgeInsets.all(12),
          child: Text(
            'Mix ${mix.number}',
            textScaler: TextScaler.noScaling,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 26,
              fontWeight: FontWeight.w900,
            ),
          ),
        ),
      ],
    ),
  );
}

class _DotsPainter extends CustomPainter {
  const _DotsPainter(this.seed);

  final int seed;

  @override
  void paint(Canvas canvas, Size size) {
    final hue = 250.0 + seed * 67;
    Color color(double shift, double lightness) =>
        HSLColor.fromAHSL(1, (hue + shift) % 360, 0.75, lightness).toColor();
    final area = Offset.zero & size;
    canvas.drawRect(
      area,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [color(0, 0.32), color(50, 0.5)],
        ).createShader(area),
    );
    const count = 14;
    final step = size.width / count;
    final dot = Paint()..color = Colors.white.withValues(alpha: 0.75);
    for (var y = 4; y < count; y++) {
      for (var x = 0; x < count; x++) {
        final wave =
            sin(x * 0.5 + seed * 1.7) + cos(y * 0.6 - x * 0.25 * (seed % 3));
        final radius = step * 0.45 * ((wave + 2) / 4) * (y / count);
        canvas.drawCircle(
          Offset((x + 0.5) * step, (y + 0.5) * step),
          radius,
          dot,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_DotsPainter old) => old.seed != seed;
}

/// "My Wave": moves by itself and swells under the pointer.
class _WaveCard extends StatefulWidget {
  const _WaveCard();

  @override
  State<_WaveCard> createState() => _WaveCardState();
}

class _WaveCardState extends State<_WaveCard>
    with SingleTickerProviderStateMixin {
  late final _time = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 12),
  );
  final _pointer = ValueNotifier<Offset?>(null);
  bool _starting = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _time.stop();
    } else if (!_time.isAnimating) {
      _time.repeat();
    }
  }

  @override
  void dispose() {
    _time.dispose();
    _pointer.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    final app = AppScope.of(context);
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _starting = true);
    try {
      await app.playWave();
    } catch (error) {
      messenger.showSnackBar(SnackBar(content: Text(describeError(error))));
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final player = app.player;
    return MouseRegion(
      onHover: (event) => _pointer.value = event.localPosition,
      onExit: (_) => _pointer.value = null,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(20),
        child: Stack(
          children: [
            Positioned.fill(
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: _WavePainter(_time, _pointer, app.theme.primary),
                ),
              ),
            ),
            Container(
              constraints: const BoxConstraints(minHeight: 128),
              padding: const EdgeInsets.all(20),
              child: DefaultTextStyle.merge(
                style: const TextStyle(color: Colors.white),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'My Wave',
                            style: Theme.of(context).textTheme.headlineMedium
                                ?.copyWith(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w900,
                                ),
                          ),
                          const SizedBox(height: 8),
                          const Text(
                            'Endless radio from your playlists, liked songs '
                            'and similar artists',
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 16),
                    StreamBuilder(
                      stream: player.player.playingStream,
                      builder: (context, _) {
                        final active = player.isRadio && !_starting;
                        final playing = active && player.player.playing;
                        return IconButton.filled(
                          tooltip: playing ? 'Pause My Wave' : 'Play My Wave',
                          iconSize: 40,
                          style: IconButton.styleFrom(
                            backgroundColor: Colors.white,
                            foregroundColor: Colors.black,
                          ),
                          icon: _starting
                              ? const SizedBox.square(
                                  dimension: 40,
                                  child: CircularProgressIndicator(),
                                )
                              : Icon(playing ? Icons.pause : Icons.play_arrow),
                          onPressed: _starting
                              ? null
                              : playing
                              ? player.pause
                              : active
                              ? player.play
                              : _start,
                        );
                      },
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _WavePainter extends CustomPainter {
  _WavePainter(this.time, this.pointer, this.color)
    : super(repaint: Listenable.merge([time, pointer]));

  final Animation<double> time;
  final ValueNotifier<Offset?> pointer;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final base = HSLColor.fromColor(color);
    // Dark enough for white text whatever the theme's colour is.
    Color shade(double shift, double lightness) => base
        .withHue((base.hue + shift) % 360)
        .withSaturation(max(base.saturation, 0.5))
        .withLightness(lightness)
        .toColor();
    final area = Offset.zero & size;
    canvas.drawRect(
      area,
      Paint()
        ..shader = LinearGradient(colors: [shade(0, 0.14), shade(70, 0.24)])
            .createShader(area),
    );
    final at = pointer.value;
    for (var layer = 0; layer < 4; layer++) {
      // Whole turns per loop, so the animation has no seam.
      final phase = time.value * 2 * pi * (layer + 1);
      final path = Path()..moveTo(0, size.height);
      for (var x = 0.0; x <= size.width + 8; x += 8) {
        final near = at == null
            ? 0.0
            : exp(-pow((x - at.dx) / 120, 2).toDouble());
        final swell = 18 + 26 * near;
        final y =
            size.height * (0.55 + layer * 0.1) +
            sin(x / (110 - layer * 14) + phase) * swell -
            near * 24;
        path.lineTo(x, y);
      }
      path
        ..lineTo(size.width, size.height)
        ..close();
      canvas.drawPath(
        path,
        Paint()..color = shade(layer * 28, 0.36).withValues(alpha: 0.4),
      );
    }
  }

  @override
  bool shouldRepaint(_WavePainter old) => old.color != color;
}
