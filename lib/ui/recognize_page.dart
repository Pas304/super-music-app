import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart' show PlatformException;
import 'package:material_ui/material_ui.dart';

import '../core/app_controller.dart';
import '../core/models.dart';
import '../providers/music_provider.dart' show ProviderException;
import '../providers/recognizer.dart';
import 'import_dialog.dart';
import 'microphone_native.dart'
    if (dart.library.js_interop) 'microphone_web.dart';
import 'search_page.dart' show describeError;
import 'track_list.dart';

void openRecognizer(BuildContext context) => unawaited(
  Navigator.of(context).push(
    MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => const RecognizePage(),
    ),
  ),
);

/// Opens [RecognizePage]; a soundwave that beats softly.
class RecognizeButton extends StatelessWidget {
  const RecognizeButton({super.key});

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: 'Identify a song',
    onPressed: () => openRecognizer(context),
    icon: const _Pulse(size: 32, child: Icon(Icons.graphic_eq, size: 20)),
  );
}

/// Rings in the theme's colour that spread from behind [child].
class _Pulse extends StatefulWidget {
  const _Pulse({required this.size, required this.child, this.fast = false});

  final double size;
  final bool fast;
  final Widget child;

  @override
  State<_Pulse> createState() => _PulseState();
}

class _PulseState extends State<_Pulse> with SingleTickerProviderStateMixin {
  late final _time = AnimationController(vsync: this);

  void _run() {
    _time.duration = Duration(milliseconds: widget.fast ? 1200 : 3000);
    MediaQuery.disableAnimationsOf(context) ? _time.stop() : _time.repeat();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _run();
  }

  @override
  void didUpdateWidget(_Pulse old) {
    super.didUpdateWidget(old);
    if (old.fast != widget.fast) _run();
  }

  @override
  void dispose() {
    _time.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: CustomPaint(
      painter: _RingsPainter(_time, Theme.of(context).colorScheme.primary),
      child: SizedBox.square(
        dimension: widget.size,
        child: Center(child: widget.child),
      ),
    ),
  );
}

class _RingsPainter extends CustomPainter {
  _RingsPainter(this.time, this.color) : super(repaint: time);

  final Animation<double> time;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    for (var ring = 0; ring < 3; ring++) {
      final age = (time.value + ring / 3) % 1;
      canvas.drawCircle(
        size.center(Offset.zero),
        size.width / 2 * (0.55 + 0.45 * age),
        Paint()..color = color.withValues(alpha: 0.35 * (1 - age)),
      );
    }
  }

  @override
  bool shouldRepaint(_RingsPainter old) => old.color != color;
}

/// How loud each pitch in the room is, as bars that move with it.
class _Spectrum extends StatefulWidget {
  const _Spectrum(this.microphone);

  final Microphone microphone;

  @override
  State<_Spectrum> createState() => _SpectrumState();
}

class _SpectrumState extends State<_Spectrum>
    with SingleTickerProviderStateMixin {
  static const _bars = 24;

  final _levels = ValueNotifier(List.filled(_bars, 0.0));
  final _decibels = ValueNotifier(-100);
  late final _ticker = createTicker((_) {
    final microphone = widget.microphone;
    final now = loudness(microphone.latest, microphone.rate, _bars);
    _decibels.value = microphone.level.round();
    _levels.value = [
      // Falls slower than it rises, or it would flicker.
      for (var i = 0; i < _bars; i++) max(now[i], _levels.value[i] * 0.88),
    ];
  });

  @override
  void initState() {
    super.initState();
    _ticker.start();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _levels.dispose();
    _decibels.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: Column(
      children: [
        CustomPaint(
          size: const Size(240, 48),
          painter: _BarsPainter(_levels, Theme.of(context).colorScheme.primary),
        ),
        const SizedBox(height: 8),
        ValueListenableBuilder(
          valueListenable: _decibels,
          builder: (context, decibels, _) => SizedBox(
            width: 240,
            child: Column(
              children: [
                LinearProgressIndicator(
                  value: (1 + decibels / 70).clamp(0, 1),
                  semanticsLabel: 'Microphone level',
                ),
                const SizedBox(height: 4),
                Text(
                  decibels <= -70
                      ? 'The microphone hears nothing'
                      : 'Microphone: $decibels dB',
                ),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}

class _BarsPainter extends CustomPainter {
  _BarsPainter(this.levels, this.color) : super(repaint: levels);

  final ValueNotifier<List<double>> levels;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final gap = size.width / levels.value.length;
    final paint = Paint()
      ..color = color
      ..strokeCap = StrokeCap.round
      ..strokeWidth = gap / 2;
    for (final (i, level) in levels.value.indexed) {
      final reach = Offset(0, (size.height - gap) / 2 * level);
      final middle = Offset((i + 0.5) * gap, size.height / 2);
      canvas.drawLine(middle - reach, middle + reach, paint);
    }
  }

  @override
  bool shouldRepaint(_BarsPainter old) => old.color != color;
}

/// Listens until it can name the song that plays nearby.
class RecognizePage extends StatefulWidget {
  const RecognizePage({super.key, this.open = openMicrophone});

  final Future<Microphone> Function() open;

  @override
  State<RecognizePage> createState() => _RecognizePageState();
}

class _RecognizePageState extends State<RecognizePage> {
  Microphone? _microphone;

  /// What it is doing, or null if it does nothing.
  String? _status;

  /// Goes up when what was started before no longer matters.
  int _run = 0;
  String? _message;

  /// The lyrics field, for when the sound is of no use.
  bool _typing = false;
  final _lyrics = TextEditingController();
  Future<List<Track>>? _byLyrics;
  FoundSong? _song;
  Future<Track?>? _track;

  /// Whether the user left while a phone's browser listened.
  bool _left = false;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onHide: () {
        // Browsers on a computer go on listening.
        if (kIsWeb &&
            _microphone != null &&
            defaultTargetPlatform != TargetPlatform.windows &&
            defaultTargetPlatform != TargetPlatform.macOS &&
            defaultTargetPlatform != TargetPlatform.linux) {
          setState(() => _left = true);
        }
      },
    );
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _microphone?.stop();
    _lyrics.dispose();
    super.dispose();
  }

  void _show(FoundSong song, {Track? track}) {
    final app = AppScope.of(context);
    setState(() {
      _message = null;
      _song = song;
      _track = track == null ? app.playableSong(song) : Future.value(track);
    });
    unawaited(app.addFound(song));
  }

  Future<void> _tap() async {
    final run = ++_run;
    if (_status != null) {
      _microphone?.stop();
      setState(() => _status = _microphone = null);
      return;
    }
    bool over() => !mounted || run != _run;
    setState(() {
      _status = 'Listening…';
      _left = false;
      _message = null;
      _song = null;
      _byLyrics = null;
    });
    try {
      // It would hear this app rather than the room.
      unawaited(AppScope.of(context).player.pause());
      final microphone = await widget.open();
      // Closed or cancelled while the browser asked.
      if (over()) return microphone.stop();
      setState(() => _microphone = microphone);
      final answer = await identify(
        microphone,
        cancelled: over,
        onLookUp: (count) => setState(
          () => _status = count < 3
              ? 'Matching acoustic fingerprint…'
              : 'Expanding search…',
        ),
        onAnswer: (why) => setState(() => _message = why),
      );
      if (over()) return;
      if (answer.song case final song?) return _show(song);
      final why = answer.tried.join(' · ');
      final words = microphone.words().trim();
      if (words.split(' ').length < 4) {
        throw ProviderException(
          '$why. ${microphone.loudest < -45 ? 'The sound was quiet '
                    '(${microphone.loudest.round()} dB at most), go closer to the '
                    'music' : 'Try again at another part of the song'}.',
        );
      }
      _lyrics.text = words;
      _searchLyrics(words);
      setState(() {
        _typing = true;
        _message = '$why. These songs may have the words it heard:';
      });
    } on PlatformException {
      if (over()) return;
      setState(() {
        _typing = true;
        _message =
            'The app cannot use the microphone. Allow it in the settings of '
            'your ${kIsWeb ? 'browser' : 'device'}, or type some of the lyrics.';
      });
    } catch (error) {
      if (over()) return;
      setState(() => _message = 'Not identified: ${describeError(error)}');
    } finally {
      if (!over()) setState(() => _status = _microphone = null);
    }
  }

  Future<void> _pick() async {
    final run = ++_run;
    bool over() => !mounted || run != _run;
    try {
      final parts = await pickSound(
        onPicked: () {
          if (over()) return;
          setState(() {
            _status = 'Reading the sound…';
            _message = _byLyrics = null;
            _left = false;
          });
        },
      );
      if (over() || parts == null) return;
      setState(() => _status = 'Matching acoustic fingerprint…');
      final answer = await identifyParts(parts);
      if (over()) return;
      if (answer.song case final song?) return _show(song);
      throw ProviderException(answer.tried.join(' · '));
    } catch (error) {
      if (over()) return;
      setState(() => _message = 'Not identified: ${describeError(error)}');
    } finally {
      if (!over()) setState(() => _status = null);
    }
  }

  void _searchLyrics(String text) {
    if (text.trim().isEmpty) return;
    final app = AppScope.of(context);
    setState(() {
      _song = null;
      _message = null;
      // Its search knows the words of songs, the others only titles.
      _byLyrics = app.providers[AppController.youTube].search(text.trim());
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final found = [
      for (final row in AppScope.of(context).foundSongs.values)
        (
          title: row['title'] as String,
          artist: row['artist'] as String,
          duration: switch (row['duration_ms']) {
            final int ms => Duration(milliseconds: ms),
            _ => null,
          },
          art: row['art'] as String?,
        ),
    ];
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: 'Close',
          icon: const Icon(Icons.keyboard_arrow_down),
          onPressed: () => Navigator.pop(context),
        ),
        title: const Text('Identify a song'),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 600),
          child: ListView(
            // From the top again for another song.
            key: ValueKey(_song),
            padding: listPadding(context, vertical: 16),
            children: [
              if (_song case final song?) _result(song) else ..._listener(),
              if (found.isNotEmpty) ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 24, 16, 8),
                  child: Text(
                    'Recently found',
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                for (final song in found)
                  ListTile(
                    leading: PlaylistCover(song.art, size: 44),
                    title: Text(
                      song.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      song.artist,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onTap: () => _show(song),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _listener() => [
    Center(
      child: _Pulse(
        size: 240,
        fast: _status != null,
        child: IconButton.filled(
          tooltip: _status == null ? 'Tap to identify' : 'Cancel',
          iconSize: 64,
          padding: const EdgeInsets.all(32),
          icon: const Icon(Icons.graphic_eq),
          onPressed: _tap,
        ),
      ),
    ),
    SizedBox(
      height: 96,
      child: switch (_microphone) {
        final microphone? => Center(child: _Spectrum(microphone)),
        _
            when _status == null &&
                (kIsWeb || defaultTargetPlatform == TargetPlatform.windows) =>
          Center(
            child: OutlinedButton.icon(
              icon: const Icon(Icons.video_library_outlined),
              label: const Text('Identify from Video / Audio'),
              onPressed: _pick,
            ),
          ),
        _ => null,
      },
    ),
    Semantics(
      liveRegion: true,
      child: Text(
        _status ?? 'Tap to identify',
        textAlign: TextAlign.center,
        style: Theme.of(context).textTheme.titleLarge
            ?.copyWith(fontWeight: FontWeight.bold),
      ),
    ),
    if (_left)
      const Padding(
        padding: EdgeInsets.fromLTRB(16, 16, 16, 0),
        child: Text(
          'You left the app while it listened, and phones switch the microphone '
          'off then. Keep it open, or save the video and pick it here.',
          textAlign: TextAlign.center,
        ),
      ),
    if (_message case final message?)
      Padding(
        padding: const EdgeInsets.all(16),
        child: Text(message, textAlign: TextAlign.center),
      ),
    if (_typing)
      ..._lyricsSearch()
    else
      TextButton(
        onPressed: () => setState(() => _typing = true),
        child: const Text('Type some of the lyrics instead'),
      ),
  ];

  List<Widget> _lyricsSearch() => [
    Padding(
      padding: const EdgeInsets.all(16),
      child: TextField(
        controller: _lyrics,
        textInputAction: TextInputAction.search,
        decoration: const InputDecoration(
          prefixIcon: Icon(Icons.lyrics_outlined),
          labelText: 'Some of the lyrics',
          border: OutlineInputBorder(),
        ),
        onSubmitted: _searchLyrics,
      ),
    ),
    if (_byLyrics case final search?)
      FutureBuilder(
        future: search,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const LinearProgressIndicator();
          }
          final tracks = snapshot.data ?? const [];
          if (tracks.isEmpty) {
            return ListTile(
              title: Text(
                snapshot.hasError
                    ? 'Unavailable: ${describeError(snapshot.error)}'
                    : 'No song with these words',
              ),
            );
          }
          return Column(
            children: [
              for (final track in tracks.take(5))
                TrackTile(
                  track: track,
                  onTap: () => _show((
                    title: track.title,
                    artist: track.artist,
                    duration: track.duration,
                    art: track.art,
                  ), track: track),
                ),
            ],
          );
        },
      ),
  ];

  Widget _result(FoundSong song) {
    final app = AppScope.of(context);
    final size = MediaQuery.sizeOf(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Column(
        children: [
          PlaylistCover(
            song.art,
            size: min(min(size.width, 600) - 48, size.height * 0.45),
          ),
          const SizedBox(height: 24),
          Text(
            song.title,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.headlineMedium
                ?.copyWith(fontWeight: FontWeight.bold),
          ),
          ArtistNames(song.artist, wrap: true),
          const SizedBox(height: 24),
          FutureBuilder(
            future: _track,
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const LinearProgressIndicator();
              }
              final track = snapshot.data;
              if (track == null) {
                return const Text('None of your sources has this song');
              }
              return Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      icon: const Icon(Icons.play_arrow),
                      label: const Text('Play Full Song Now'),
                      onPressed: () {
                        Navigator.pop(context);
                        unawaited(app.player.playTracks([track]));
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  LikeButton(track),
                  IconButton(
                    tooltip: 'Add to playlist',
                    icon: const Icon(Icons.playlist_add),
                    onPressed: () => addToPlaylist(context, () => [track]),
                  ),
                ],
              );
            },
          ),
          TextButton.icon(
            icon: const Icon(Icons.graphic_eq),
            label: const Text('Identify another song'),
            onPressed: _tap,
          ),
        ],
      ),
    );
  }
}
