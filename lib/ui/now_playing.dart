import 'dart:async';
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../core/app_controller.dart';
import '../core/models.dart';
import '../lyrics/lyrics.dart';
import 'player_bar.dart';
import 'queue.dart';
import 'shell.dart';
import 'track_list.dart';

/// The cover over a wash of its own colours, with lyrics at hand.
class NowPlaying extends StatefulWidget {
  const NowPlaying({super.key});

  @override
  State<NowPlaying> createState() => _NowPlayingState();
}

class _NowPlayingState extends State<NowPlaying> {
  bool _lyrics = false;

  /// The cover, as large as fits, over the title row.
  Widget _song(Track track) => LayoutBuilder(
    builder: (context, box) {
      final text = Theme.of(context).textTheme;
      final size = min(
        box.maxWidth,
        box.maxHeight - 24 - MediaQuery.textScalerOf(context).scale(96),
      ).clamp(120.0, 520.0);
      return Center(
        child: SingleChildScrollView(
          child: Column(
            children: [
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
              SizedBox(
                width: max(size, 280),
                child: Row(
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
              ),
            ],
          ),
        ),
      );
    },
  );

  @override
  Widget build(BuildContext context) => TrackBuilder(
    builder: (context, track) {
      if (track == null) return const Center(child: Text('Nothing playing'));
      final wide = MediaQuery.sizeOf(context).width >= AppShell.desktopWidth;
      final lyrics = LyricsView(key: ValueKey(track.id), track: track);
      return Stack(
        children: [
          Positioned.fill(child: CoverWash(track)),
          // Its own messenger: the page's messages would be behind this.
          ScaffoldMessenger(
            child: Scaffold(
              backgroundColor: Colors.transparent,
              body: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                child: Column(
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        IconButton(
                          tooltip: 'Close player',
                          icon: const Icon(Icons.keyboard_arrow_down),
                          onPressed: () => Navigator.pop(context),
                        ),
                        TrackMenu(track),
                      ],
                    ),
                    Expanded(
                      child: !_lyrics
                          ? _song(track)
                          : wide
                          ? Row(
                              children: [
                                Expanded(child: _song(track)),
                                const SizedBox(width: 24),
                                Expanded(child: lyrics),
                              ],
                            )
                          : lyrics,
                    ),
                    const SizedBox(height: 8),
                    const SeekBar(),
                    const TransportControls(size: 56),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        IconButton(
                          tooltip: _lyrics ? 'Hide lyrics' : 'Show lyrics',
                          isSelected: _lyrics,
                          icon: const Icon(Icons.lyrics_outlined),
                          selectedIcon: const Icon(Icons.lyrics),
                          onPressed: () => setState(() => _lyrics = !_lyrics),
                        ),
                        const EffectsButton(),
                        const QueueButton(),
                        IconButton(
                          tooltip: 'Full-screen lyrics',
                          icon: const Icon(Icons.fullscreen),
                          onPressed: () => openKaraoke(context),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      );
    },
  );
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
      if (_keys[line].currentContext case final context?) {
        unawaited(
          Scrollable.ensureVisible(
            context,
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
