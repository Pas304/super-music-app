import 'dart:async';
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../core/app_controller.dart';
import '../core/models.dart';
import '../lyrics/lyrics.dart';
import '../providers/artist_catalog.dart';
import '../providers/cover_art.dart' show sizedCover;
import '../providers/music_info.dart';
import '../providers/playlist_import.dart' show artistNames, firstArtist;
import 'artist_page.dart';
import 'player_bar.dart';
import 'queue.dart';
import 'shell.dart';
import 'track_list.dart';

/// Everything about the song on one page: the player, its lyrics, its artist and
/// who made it.
class NowPlaying extends StatefulWidget {
  const NowPlaying({super.key});

  @override
  State<NowPlaying> createState() => _NowPlayingState();
}

class _NowPlayingState extends State<NowPlaying> {
  final _scroll = ScrollController();
  final _player = GlobalKey();

  /// Whether the player is scrolled away, so that the header stands in for it.
  final _away = ValueNotifier(false);
  final _artists = <String, Future<CatalogArtist?>>{};

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      final height = _player.currentContext?.size?.height;
      _away.value = height == null || _scroll.offset > height - 48;
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    _away.dispose();
    super.dispose();
  }

  Future<CatalogArtist?> _artist(String name) =>
      _artists[name] ??= findArtist(AppScope.of(context).covers, name);

  Widget _header(Track track) {
    final text = Theme.of(context).textTheme;
    final from = AppScope.of(context).player.from ?? track.album;
    return ValueListenableBuilder(
      valueListenable: _away,
      builder: (context, away, _) => Row(
        children: [
          IconButton(
            tooltip: 'Close player',
            icon: const Icon(Icons.keyboard_arrow_down),
            onPressed: () => Navigator.pop(context),
          ),
          if (away) ...[
            Artwork(track: track, size: 40),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    track.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.titleSmall,
                  ),
                  ArtistLine(track),
                ],
              ),
            ),
            const PlayButton(size: 40),
          ] else
            Expanded(
              child: Column(
                children: [
                  Text('Playing from', style: text.labelSmall),
                  Text(
                    from,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.titleSmall,
                  ),
                ],
              ),
            ),
          TrackMenu(track),
        ],
      ),
    );
  }

  /// The cover, as large as the controls below it leave room for.
  Widget _song(Track track, double height) => LayoutBuilder(
    key: _player,
    builder: (context, box) {
      final text = Theme.of(context).textTheme;
      final size = min(
        box.maxWidth,
        height - 200 - MediaQuery.textScalerOf(context).scale(96),
      ).clamp(120.0, 520.0);
      return Column(
        children: [
          const SizedBox(height: 8),
          DecoratedBox(
            decoration: const BoxDecoration(
              boxShadow: [
                BoxShadow(
                  color: Colors.black45,
                  blurRadius: 40,
                  offset: Offset(0, 16),
                ),
              ],
            ),
            child: Artwork(track: track, size: size, full: true),
          ),
          const SizedBox(height: 24),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      track.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: text.headlineSmall?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    DefaultTextStyle.merge(
                      style: text.titleMedium,
                      child: ArtistLine(track),
                    ),
                  ],
                ),
              ),
              LikeButton(track, plus: true),
            ],
          ),
          const SizedBox(height: 8),
          const SeekBar(),
          const TransportControls(size: 56),
          Row(
            children: [
              const EffectsButton(),
              const Spacer(),
              IconButton(
                tooltip: 'Share',
                icon: const Icon(Icons.share),
                onPressed: () => shareTrack(context, track),
              ),
              const QueueButton(),
            ],
          ),
          const SizedBox(height: 8),
        ],
      );
    },
  );

  @override
  Widget build(BuildContext context) => TrackBuilder(
    builder: (context, track) {
      if (track == null) return const Center(child: Text('Nothing playing'));
      final artist = firstArtist(track.artist);
      return Stack(
        children: [
          Positioned.fill(child: CoverWash(track)),
          // Its own messenger: the page's messages would be behind this.
          ScaffoldMessenger(
            child: Scaffold(
              backgroundColor: Colors.transparent,
              body: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.all(8),
                    child: _header(track),
                  ),
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, box) => ListView(
                        controller: _scroll,
                        padding: EdgeInsets.fromLTRB(
                          max(16, (box.maxWidth - 560) / 2),
                          0,
                          max(16, (box.maxWidth - 560) / 2),
                          16 + MediaQuery.paddingOf(context).bottom,
                        ),
                        children: [
                          _song(track, box.maxHeight),
                          _LyricsCard(track, key: ValueKey(track.id)),
                          _AboutCard(
                            artist,
                            _artist,
                            key: ValueKey('about $artist'),
                          ),
                          _CreditsCard(
                            track,
                            key: ValueKey('credits ${track.id}'),
                          ),
                          _ExploreCard(
                            artist,
                            _artist,
                            key: ValueKey('explore $artist'),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      );
    },
  );
}

class _SectionCard extends StatelessWidget {
  const _SectionCard({required this.title, required this.child, this.onTap});

  final String title;
  final Widget child;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Card(
    margin: const EdgeInsets.only(top: 16),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Text(
              title,
              style: Theme.of(context).textTheme.titleMedium
                  ?.copyWith(fontWeight: FontWeight.bold),
            ),
          ),
          child,
        ],
      ),
    ),
  );
}

class _LyricsCard extends StatelessWidget {
  const _LyricsCard(this.track, {super.key});

  final Track track;

  @override
  Widget build(BuildContext context) => _SectionCard(
    title: 'Lyrics',
    onTap: () => openKaraoke(context),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // The page scrolls under a finger, the lyrics only with the song.
        SizedBox(
          height: 260,
          width: double.infinity,
          child: IgnorePointer(child: LyricsView(track: track)),
        ),
        Padding(
          padding: const EdgeInsets.all(16),
          child: FilledButton.tonal(
            onPressed: () => openKaraoke(context),
            child: const Text('Show lyrics'),
          ),
        ),
      ],
    ),
  );
}

/// Loads once it scrolls into view, and keeps that while it is out of view.
class _Late<T> extends StatefulWidget {
  const _Late({required this.load, required this.builder});

  final Future<T> Function() load;
  final Widget Function(BuildContext context, AsyncSnapshot<T> snapshot)
  builder;

  @override
  State<_Late<T>> createState() => _LateState();
}

class _LateState<T> extends State<_Late<T>> with AutomaticKeepAliveClientMixin {
  late final _loaded = widget.load();

  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return FutureBuilder(future: _loaded, builder: widget.builder);
  }
}

typedef _FindArtist = Future<CatalogArtist?> Function(String name);

class _AboutCard extends StatefulWidget {
  const _AboutCard(this.name, this.find, {super.key});

  final String name;
  final _FindArtist find;

  @override
  State<_AboutCard> createState() => _AboutCardState();
}

class _AboutCardState extends State<_AboutCard> {
  bool _whole = false;

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final text = Theme.of(context).textTheme;
    return _Late(
      load: () => (
        widget
            .find(widget.name)
            .then<CatalogArtist?>((a) => a, onError: (_) => null),
        app.info
            .about(widget.name)
            .then<ArtistAbout?>((a) => a, onError: (_) => null),
      ).wait,
      builder: (context, snapshot) {
        final (artist, about) = snapshot.data ?? (null, null);
        final photo = artist?.photo;
        return _SectionCard(
          title: 'About the artist',
          onTap: () {
            Navigator.of(context).popUntil((route) => route.isFirst);
            app.openArtist(widget.name);
          },
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (photo != null)
                Image.network(
                  sizedCover(photo, 1000),
                  fit: BoxFit.cover,
                  // Faces are rarely at the bottom.
                  alignment: const Alignment(0, -0.5),
                  excludeFromSemantics: true,
                  // In here, a photo that fails leaves no empty space.
                  frameBuilder: (_, image, _, _) =>
                      AspectRatio(aspectRatio: 16 / 10, child: image),
                  errorBuilder: (_, _, _) => const SizedBox.shrink(),
                ),
              Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                widget.name,
                                style: text.titleLarge?.copyWith(
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              if (about?.audience case final audience?)
                                Text(audience),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        FollowButton(widget.name, photo),
                      ],
                    ),
                    if (about?.bio case final bio?) ...[
                      const SizedBox(height: 12),
                      Text(
                        bio,
                        maxLines: _whole ? null : 4,
                        overflow: _whole ? null : TextOverflow.ellipsis,
                      ),
                      TextButton(
                        onPressed: () => setState(() => _whole = !_whole),
                        child: Text(_whole ? 'Show less' : 'Show more'),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _CreditsCard extends StatelessWidget {
  const _CreditsCard(this.track, {super.key});

  final Track track;

  @override
  Widget build(BuildContext context) => _Late(
    load: () => AppScope.of(context).credits(track),
    builder: (context, snapshot) {
      final artists = artistNames(track.artist);
      final guests = {...artists.skip(1), ...featured(track.title)};
      final credits = snapshot.data ?? const {};
      Widget line(String role, Widget names) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(role, style: Theme.of(context).textTheme.labelMedium),
            names,
          ],
        ),
      );
      final made = [
        for (final role in ['Written by', 'Produced by'])
          if (credits[role] case final names? when names.isNotEmpty)
            line(role, Text(names.join(', '))),
      ];
      return _SectionCard(
        title: 'Credits',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            line(
              'Main artist',
              ArtistNames(artists.firstOrNull ?? 'Unknown artist', wrap: true),
            ),
            if (guests.isNotEmpty)
              line(
                'Featured artists',
                ArtistNames(guests.join(', '), wrap: true),
              ),
            ...made,
            if (made.isEmpty)
              line(
                'Written and produced by',
                Text(switch (snapshot) {
                  AsyncSnapshot(connectionState: != ConnectionState.done) =>
                    'Looking it up…',
                  AsyncSnapshot(hasError: true) => 'Unavailable right now',
                  _ => 'Nobody has listed them for this song',
                }),
              ),
          ],
        ),
      );
    },
  );
}

/// The guests that a title names, as in "Song (feat. A & B)".
List<String> featured(String title) =>
    RegExp(
      r'\b(?:feat|ft|featuring)\b\.?\s+([^)\]]+)',
      caseSensitive: false,
    ).firstMatch(title)?[1]?.split(RegExp(r'\s*(?:,|&)\s*')).toList() ??
    const [];

class _ExploreCard extends StatelessWidget {
  const _ExploreCard(this.name, this.find, {super.key});

  final String name;
  final _FindArtist find;

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    return _Late(
      load: () async {
        final artist = await find(name);
        return artist == null
            ? app.uploadsBy(name)
            : app.playable(artist.songs);
      },
      builder: (context, snapshot) => _SectionCard(
        title: 'Explore $name',
        child: switch (snapshot) {
          AsyncSnapshot(connectionState: != ConnectionState.done) =>
            const Padding(
              padding: EdgeInsets.all(16),
              child: LinearProgressIndicator(),
            ),
          AsyncSnapshot(data: final songs?) when songs.isNotEmpty => TrackList(
            tracks: songs.take(5).toList(),
            from: name,
            shrinkWrap: true,
          ),
          _ => const Padding(
            padding: EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Text('Nothing playable here'),
          ),
        },
      ),
    );
  }
}

class KaraokeScreen extends StatelessWidget {
  const KaraokeScreen({super.key});

  @override
  Widget build(BuildContext context) => Material(
    child: TrackBuilder(
      builder: (context, track) => Stack(
        fit: StackFit.expand,
        children: [
          if (track != null) BlurredArt(track, blur: 60),
          ColoredBox(
            color: Theme.of(context).colorScheme.surface
                .withValues(alpha: 0.75),
          ),
          SafeArea(
            child: Column(
              children: [
                ListTile(
                  title: Text(
                    track?.title ?? 'Nothing playing',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: ArtistNames(track?.artist ?? ''),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (track != null) LikeButton(track),
                      IconButton(
                        tooltip: 'Close lyrics',
                        icon: const Icon(Icons.close),
                        onPressed: () => Navigator.pop(context),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: track == null
                      ? const SizedBox.shrink()
                      : LyricsView(
                          key: ValueKey(track.id),
                          track: track,
                          large: true,
                        ),
                ),
                const SeekBar(),
                const TransportControls(size: 56),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

class LyricsView extends StatefulWidget {
  const LyricsView({super.key, required this.track, this.large = false});

  final Track track;
  final bool large;

  @override
  State<LyricsView> createState() => _LyricsViewState();
}

class _LyricsViewState extends State<LyricsView> {
  Future<Lyrics?>? _lyrics;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _lyrics ??= _load();
  }

  Future<Lyrics?> _load() => AppScope.of(context).lyrics.forTrack(widget.track);

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _lyrics,
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) {
        return const Center(child: CircularProgressIndicator());
      }
      if (snapshot.hasError) {
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('The lyrics did not load.'),
              TextButton(
                onPressed: () => setState(() {
                  _lyrics = _load();
                }),
                child: const Text('Try again'),
              ),
            ],
          ),
        );
      }
      final lyrics = snapshot.data;
      if (lyrics != null && lyrics.lines.isNotEmpty) {
        return KaraokeView(lyrics, large: widget.large);
      }
      if (lyrics != null && lyrics.plain.isNotEmpty) {
        final text = Theme.of(context).textTheme;
        return SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Center(
            child: Text(
              lyrics.plain,
              textAlign: TextAlign.center,
              style: (widget.large ? text.titleLarge : text.titleMedium)
                  ?.copyWith(height: 1.6),
            ),
          ),
        );
      }
      return const Center(
        child: Text('Nobody has written down the lyrics of this song yet.'),
      );
    },
  );
}

/// Follows the song: scrolls to the current line and fills it word by word.
class KaraokeView extends StatefulWidget {
  const KaraokeView(this.lyrics, {super.key, this.large = false});

  final Lyrics lyrics;
  final bool large;

  @override
  State<KaraokeView> createState() => _KaraokeViewState();
}

class _KaraokeViewState extends State<KaraokeView> {
  late final _keys = [for (final _ in widget.lyrics.lines) GlobalKey()];
  StreamSubscription<Duration>? _subscription;
  Duration _position = Duration.zero;
  int _line = -1;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _subscription ??= AppScope.of(context).player.player
        .createPositionStream(
          minPeriod: const Duration(milliseconds: 33),
          maxPeriod: const Duration(milliseconds: 50),
        )
        .listen(_onPosition);
  }

  @override
  void dispose() {
    _subscription?.cancel();
    super.dispose();
  }

  void _onPosition(Duration position) {
    final line = widget.lyrics.lineAt(position);
    final moved = line != _line;
    // Line-timed lyrics only change when the line does.
    if (moved || (line >= 0 && widget.lyrics.lines[line].words.isNotEmpty)) {
      setState(() {
        _position = position;
        _line = line;
      });
    }
    if (moved && line >= 0) {
      // Only these lyrics: the page around them may be somewhere else.
      if (_keys[line].currentContext case final context?) {
        unawaited(
          Scrollable.of(context).position.ensureVisible(
            context.findRenderObject()!,
            alignment: 0.4,
            duration: const Duration(milliseconds: 300),
            curve: Curves.easeOut,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final player = AppScope.of(context).player;
    final dim = colors.onSurface.withValues(alpha: 0.4);
    final text = Theme.of(context).textTheme;
    final wide = MediaQuery.sizeOf(context).width >= AppShell.desktopWidth;

    // How much of a word has been sung, as a colour.
    Color wordColor(LyricWord word) {
      final length = (word.end - word.start).inMilliseconds;
      final sung = (_position - word.start).inMilliseconds;
      final progress = length <= 0
          ? (sung >= 0 ? 1.0 : 0.0)
          : (sung / length).clamp(0.0, 1.0);
      return Color.lerp(dim, colors.primary, progress)!;
    }

    return SingleChildScrollView(
      // Lets the first and last lines reach the middle too.
      padding: widget.large
          ? EdgeInsets.symmetric(
              vertical: MediaQuery.sizeOf(context).height * 0.3,
            )
          : null,
      child: Column(
        children: [
          for (final (i, line) in widget.lyrics.lines.indexed)
            InkWell(
              key: _keys[i],
              onTap: () => player.seek(line.start),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  vertical: 8,
                  horizontal: 16,
                ),
                child: SizedBox(
                  width: double.infinity,
                  child: Text.rich(
                    TextSpan(
                      children: i == _line && line.words.isNotEmpty
                          ? [
                              for (final word in line.words)
                                TextSpan(
                                  text: word.text,
                                  style: TextStyle(color: wordColor(word)),
                                ),
                            ]
                          : [
                              TextSpan(
                                text: line.text.isEmpty ? '♪' : line.text,
                              ),
                            ],
                    ),
                    textAlign: TextAlign.center,
                    style:
                        (widget.large && wide
                                ? text.displaySmall
                                : text.headlineSmall)
                            ?.copyWith(
                              fontWeight: FontWeight.bold,
                              color: i == _line ? colors.primary : dim,
                            ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
