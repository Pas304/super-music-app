import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart' show PlatformException;
import 'package:material_ui/material_ui.dart';
import 'package:record/record.dart';

import '../core/app_controller.dart';
import '../core/models.dart';
import '../providers/music_provider.dart' show ProviderException;
import '../providers/recognizer.dart';
import 'import_dialog.dart';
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

enum _Step { idle, listening, asking }

/// Listens for a few seconds and names the song that plays nearby.
class RecognizePage extends StatefulWidget {
  const RecognizePage({super.key});

  @override
  State<RecognizePage> createState() => _RecognizePageState();
}

class _RecognizePageState extends State<RecognizePage> {
  static const _setting = 'found_songs';
  static const _listenFor = Duration(seconds: 8);

  AudioRecorder? _recorder;
  var _step = _Step.idle;

  /// Goes up when what was started before no longer matters.
  int _run = 0;
  String? _message;

  /// The lyrics field, for when the microphone is of no use.
  bool _typing = false;
  Future<List<Track>>? _byLyrics;
  FoundSong? _song;
  Future<Track?>? _track;
  List<FoundSong>? _history;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_history == null) unawaited(_loadHistory());
  }

  @override
  void dispose() {
    unawaited(_recorder?.dispose());
    super.dispose();
  }

  Future<void> _loadHistory() async {
    _history = const [];
    final saved = await AppScope.of(context).db.setting(_setting);
    if (saved == null || !mounted) return;
    setState(() {
      _history = [
        for (final row in (jsonDecode(saved) as List).cast<Map>())
          (
            title: row['title'] as String,
            artist: row['artist'] as String,
            duration: switch (row['ms']) {
              final int ms => Duration(milliseconds: ms),
              _ => null,
            },
            art: row['art'] as String?,
          ),
      ];
    });
  }

  void _show(FoundSong song, {Track? track}) {
    final app = AppScope.of(context);
    setState(() {
      _message = null;
      _song = song;
      _track = track == null ? app.playableSong(song) : Future.value(track);
      _history = [
        song,
        for (final old in _history!)
          if ((old.title, old.artist) != (song.title, song.artist)) old,
      ].take(50).toList();
    });
    unawaited(
      app.db.saveSetting(
        _setting,
        jsonEncode([
          for (final s in _history!)
            {
              'title': s.title,
              'artist': s.artist,
              'ms': s.duration?.inMilliseconds,
              'art': s.art,
            },
        ]),
      ),
    );
  }

  Future<void> _tap() async {
    if (_step != _Step.idle) {
      _run++;
      setState(() => _step = _Step.idle);
      await _recorder?.stop();
      return;
    }
    final run = ++_run;
    bool over() => !mounted || run != _run;
    final app = AppScope.of(context);
    setState(() {
      _step = _Step.listening;
      _message = null;
      _song = null;
    });
    try {
      // It would hear this app rather than the room.
      await app.player.pause();
      final sound = await _record(over);
      if (over()) return;
      if (isSilent(sound)) {
        throw const ProviderException('it heard nothing, is the sound on?');
      }
      setState(() => _step = _Step.asking);
      final song = await recognize(sound);
      if (over()) return;
      if (song == null) {
        throw const ProviderException(
          'no match, try again closer to the music or at another part of it',
        );
      }
      _show(song);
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
      if (!over()) setState(() => _step = _Step.idle);
    }
  }

  Future<Uint8List> _record(bool Function() over) async {
    final recorder = _recorder ??= AudioRecorder();
    // Browsers ask when the recording starts, and would ask twice.
    if (!kIsWeb && !await recorder.hasPermission()) {
      throw PlatformException(code: 'denied');
    }
    if (over()) return Uint8List(0);
    final stream = await recorder.startStream(
      const RecordConfig(
        encoder: AudioEncoder.pcm16bits,
        sampleRate: recordingRate,
        numChannels: 1,
      ),
    );
    final sound = BytesBuilder();
    final subscription = stream.listen(sound.add, onError: (_) {});
    // Closed or cancelled while the browser asked.
    if (!over()) await Future<void>.delayed(_listenFor);
    if (!over()) await recorder.stop();
    unawaited(subscription.cancel());
    return sound.takeBytes();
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
            padding: listPadding(context, vertical: 16),
            children: [
              Center(
                child: _Pulse(
                  size: 240,
                  fast: _step != _Step.idle,
                  child: IconButton.filled(
                    tooltip: _step == _Step.idle ? 'Tap to identify' : 'Cancel',
                    iconSize: 64,
                    padding: const EdgeInsets.all(32),
                    icon: const Icon(Icons.graphic_eq),
                    onPressed: _tap,
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Semantics(
                liveRegion: true,
                child: Text(
                  switch (_step) {
                    _Step.idle => 'Tap to identify',
                    _Step.listening => 'Listening…',
                    _Step.asking => 'Looking it up…',
                  },
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              if (_message case final message?)
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(message, textAlign: TextAlign.center),
                ),
              if (_song case final song?) _result(song),
              if (_typing)
                ..._lyricsSearch()
              else
                TextButton(
                  onPressed: () => setState(() => _typing = true),
                  child: const Text('Type some of the lyrics instead'),
                ),
              if (_history?.isNotEmpty ?? false) ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 24, 16, 8),
                  child: Text(
                    'Recently found',
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                for (final song in _history!)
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

  List<Widget> _lyricsSearch() => [
    Padding(
      padding: const EdgeInsets.all(16),
      child: TextField(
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
    final text = Theme.of(context).textTheme;
    return Card(
      margin: const EdgeInsets.all(16),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            Row(
              children: [
                PlaylistCover(song.art, size: 96),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        song.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: text.titleLarge?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      ArtistNames(song.artist, wrap: true),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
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
                        label: const Text('Play now'),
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
          ],
        ),
      ),
    );
  }
}
