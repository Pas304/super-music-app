import 'dart:async';
import 'dart:ui' show ImageFilter;

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import 'package:material_ui/material_ui.dart';

import '../audio/equalizer.dart';
import '../core/app_controller.dart';
import '../core/models.dart';
import 'now_playing.dart';
import 'queue.dart';
import 'track_list.dart';

/// Not over YouTube's video, which has to stay visible, and gone once one opens.
void openNowPlaying(BuildContext context) {
  final video = AppScope.of(context).player.video;
  if (video.value != null) return;
  final navigator = Navigator.of(context);
  void close() {
    if (video.value != null) navigator.popUntil((route) => route.isFirst);
  }

  video.addListener(close);
  unawaited(
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      clipBehavior: Clip.antiAlias,
      constraints: const BoxConstraints(maxWidth: double.infinity),
      builder: (_) =>
          const FractionallySizedBox(heightFactor: 1, child: NowPlaying()),
    ).whenComplete(() => video.removeListener(close)),
  );
}

/// Rebuilds [builder] with the current track.
class TrackBuilder extends StatelessWidget {
  const TrackBuilder({super.key, required this.builder});

  final Widget Function(BuildContext context, Track? track) builder;

  @override
  Widget build(BuildContext context) {
    final player = AppScope.of(context).player;
    return StreamBuilder(
      stream: player.trackStream,
      initialData: player.track,
      builder: (context, snapshot) => builder(context, snapshot.data),
    );
  }
}

/// Lyrics over the whole window; Escape closes it.
void openKaraoke(BuildContext context) => unawaited(
  showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Close lyrics',
    pageBuilder: (_, _, _) => const KaraokeScreen(),
  ),
);

/// The cover, blurred and stretched into a wash of its own colours.
class BlurredArt extends StatelessWidget {
  const BlurredArt(this.track, {super.key, required this.blur});

  final Track track;
  final double blur;

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    return ListenableBuilder(
      listenable: app.covers,
      builder: (context, _) => switch (app.artOf(track, 64)) {
        null => ColoredBox(color: Theme.of(context).colorScheme.primary),
        final art => _blurred(art),
      },
    );
  }

  Widget _blurred(ImageProvider art) {
    return RepaintBoundary(
      child: ImageFiltered(
        imageFilter: ImageFilter.blur(
          sigmaX: blur,
          sigmaY: blur,
          tileMode: TileMode.decal,
        ),
        child: Image(
          image: ResizeImage(art, width: 64),
          fit: BoxFit.cover,
          gaplessPlayback: true,
          excludeFromSemantics: true,
          errorBuilder: (_, _, _) => const SizedBox.shrink(),
        ),
      ),
    );
  }
}

/// Fills a page or banner with the colours of the cover of [track], fading into
/// the page. Dark enough for text even if the cover is white.
class CoverWash extends StatelessWidget {
  const CoverWash(this.track, {super.key});

  final Track track;

  @override
  Widget build(BuildContext context) {
    final surface = Theme.of(context).colorScheme.surface;
    return Stack(
      children: [
        // Past the edges, where a blur fades out.
        Positioned.fill(
          left: -120,
          top: -120,
          right: -120,
          bottom: -120,
          child: ColorFiltered(
            colorFilter: ColorFilter.saturation(2),
            child: BlurredArt(track, blur: 50),
          ),
        ),
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [surface.withValues(alpha: 0.6), surface],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Frosted glass, tinted by the cover of [track].
class _Glass extends StatelessWidget {
  const _Glass({
    required this.track,
    required this.radius,
    required this.child,
  });

  final Track? track;
  final double radius;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final color = AppScope.of(context).theme.playerBar;
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: BackdropFilter(
        // Browsers would blur the page anew in every frame of scrolling.
        enabled: !kIsWeb,
        filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
        child: Stack(
          children: [
            if (kIsWeb) Positioned.fill(child: ColoredBox(color: color)),
            if (track case final track?)
              Positioned.fill(
                child: Opacity(
                  opacity: 0.35,
                  child: BlurredArt(track, blur: 40),
                ),
              ),
            Material(
              color: color.withValues(alpha: kIsWeb ? 0.8 : 0.7),
              child: child,
            ),
          ],
        ),
      ),
    );
  }
}

/// Sound presets at hand; the Equalizer page has the bands.
class EffectsButton extends StatelessWidget {
  const EffectsButton({super.key});

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    return PopupMenuButton<List<double>>(
      tooltip: 'Sound effects',
      icon: Icon(
        Icons.graphic_eq,
        color: app.eqGains.every((g) => g == 0)
            ? null
            : Theme.of(context).colorScheme.primary,
      ),
      onSelected: app.commitEqualizer,
      itemBuilder: (_) => [
        for (final MapEntry(key: name, value: preset) in eqPresets.entries)
          CheckedPopupMenuItem(
            value: preset,
            checked: listEquals(preset, app.eqGains),
            child: Text(name == 'Flat' ? 'Off' : name),
          ),
      ],
    );
  }
}

/// Desktop player, floating over the page.
class PlayerBar extends StatelessWidget {
  const PlayerBar({super.key});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
    child: TrackBuilder(
      builder: (context, track) => _Glass(
        track: track,
        radius: 20,
        child: SizedBox(
          height: 92,
          child: Row(
            children: [
              Expanded(
                flex: 3,
                child: track == null
                    ? const Padding(
                        padding: EdgeInsets.only(left: 24),
                        child: Text('Nothing playing'),
                      )
                    : TrackTile(
                        track: track,
                        glow: true,
                        onTap: () => openNowPlaying(context),
                        trailing: LikeButton(track),
                      ),
              ),
              const Expanded(
                flex: 4,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [TransportControls(), SeekBar()],
                ),
              ),
              Expanded(
                flex: 3,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    const EffectsButton(),
                    const QueueButton(),
                    IconButton(
                      tooltip: 'Full-screen lyrics',
                      icon: const Icon(Icons.lyrics_outlined),
                      onPressed: track == null
                          ? null
                          : () => openKaraoke(context),
                    ),
                    const Flexible(child: _VolumeSlider()),
                    const SizedBox(width: 12),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// Phone bar above the navigation; swipe up or tap to expand.
class MiniPlayer extends StatelessWidget {
  const MiniPlayer({super.key});

  @override
  Widget build(BuildContext context) => TrackBuilder(
    builder: (context, track) => track == null
        ? const SizedBox.shrink()
        : GestureDetector(
            onVerticalDragEnd: (details) {
              if ((details.primaryVelocity ?? 0) < 0) openNowPlaying(context);
            },
            child: _Glass(
              track: track,
              radius: 0,
              child: TrackTile(
                track: track,
                onTap: () => openNowPlaying(context),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [LikeButton(track), const PlayButton()],
                ),
              ),
            ),
          ),
  );
}

class PlayButton extends StatelessWidget {
  const PlayButton({super.key, this.size = 32});

  final double size;

  @override
  Widget build(BuildContext context) {
    final handler = AppScope.of(context).player;
    return ListenableBuilder(
      listenable: Listenable.merge([
        handler.starting,
        handler.wanted,
        handler.video,
        handler.videoPlaying,
      ]),
      builder: (context, _) => StreamBuilder(
        stream: handler.player.playerStateStream,
        initialData: handler.player.playerState,
        builder: (context, snapshot) {
          final state = handler.player.playerState;
          final starting = handler.starting.value;
          final done =
              handler.isLoaded &&
              state.processingState == ProcessingState.completed;
          final playing = starting
              ? handler.wanted.value
              : handler.video.value != null
              ? handler.videoPlaying.value
              : state.playing && !done;
          final icon = Icon(
            playing ? Icons.pause_circle_filled : Icons.play_circle_fill,
          );
          return IconButton(
            iconSize: size,
            tooltip: playing ? 'Pause' : 'Play',
            icon: starting && playing
                ? Stack(
                    children: [
                      icon,
                      const Positioned.fill(child: CircularProgressIndicator()),
                    ],
                  )
                : icon,
            onPressed: handler.track == null
                ? null
                : () async {
                    if (playing) return handler.pause();
                    if (done) {
                      await handler.player.seek(Duration.zero, index: 0);
                    }
                    await handler.play();
                  },
          );
        },
      ),
    );
  }
}

class TransportControls extends StatelessWidget {
  const TransportControls({super.key, this.size = 32});

  final double size;

  @override
  Widget build(BuildContext context) {
    final handler = AppScope.of(context).player;
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        IconButton(
          tooltip: 'Shuffle what is next',
          icon: const Icon(Icons.shuffle),
          onPressed: () async {
            final messenger = ScaffoldMessenger.of(context);
            await handler.shuffleNext();
            messenger
              ..hideCurrentSnackBar()
              ..showSnackBar(
                const SnackBar(content: Text('Shuffled what is next')),
              );
          },
        ),
        IconButton(
          tooltip: 'Previous',
          icon: const Icon(Icons.skip_previous),
          onPressed: handler.skipToPrevious,
        ),
        PlayButton(size: size),
        IconButton(
          tooltip: 'Next',
          icon: const Icon(Icons.skip_next),
          onPressed: handler.skipToNext,
        ),
        StreamBuilder(
          stream: handler.player.loopModeStream,
          initialData: handler.player.loopMode,
          builder: (context, snapshot) {
            final mode = snapshot.requireData;
            return IconButton(
              tooltip: 'Repeat: ${mode.name}',
              isSelected: mode != LoopMode.off,
              icon: Icon(
                mode == LoopMode.one ? Icons.repeat_one : Icons.repeat,
              ),
              onPressed: () => handler.player.setLoopMode(
                LoopMode.values[(mode.index + 1) % LoopMode.values.length],
              ),
            );
          },
        ),
      ],
    );
  }
}

class SeekBar extends StatefulWidget {
  const SeekBar({super.key});

  @override
  State<SeekBar> createState() => _SeekBarState();
}

class _SeekBarState extends State<SeekBar> {
  double? _dragging;

  @override
  Widget build(BuildContext context) {
    final handler = AppScope.of(context).player;
    // Alone, as it repaints several times per second.
    return RepaintBoundary(
      child: TrackBuilder(
        builder: (context, _) => ListenableBuilder(
          listenable: handler.starting,
          builder: (context, _) => StreamBuilder(
            stream: handler.player.positionStream,
            builder: (context, _) {
              final length = handler.duration ?? Duration.zero;
              final total = length.inMilliseconds.toDouble();
              final value =
                  (_dragging ?? handler.position.inMilliseconds.toDouble())
                      .clamp(0.0, total);
              return Row(
                children: [
                  const SizedBox(width: 8),
                  Text(formatDuration(Duration(milliseconds: value.round()))),
                  Expanded(
                    child: SizedBox(
                      height: 28,
                      child: Slider(
                        value: value,
                        max: total == 0 ? 1 : total,
                        label: 'Position',
                        onChanged: total == 0 || !handler.isLoaded
                            ? null
                            : (v) => setState(() => _dragging = v),
                        onChangeEnd: (v) async {
                          await handler.seek(Duration(milliseconds: v.round()));
                          if (mounted) setState(() => _dragging = null);
                        },
                      ),
                    ),
                  ),
                  Text(
                    '-${formatDuration(length - Duration(milliseconds: value.round()))}',
                  ),
                  const SizedBox(width: 8),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class _VolumeSlider extends StatelessWidget {
  const _VolumeSlider();

  @override
  Widget build(BuildContext context) {
    final player = AppScope.of(context).player.player;
    return StreamBuilder(
      stream: player.volumeStream,
      initialData: player.volume,
      builder: (context, snapshot) => ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 160),
        child: Row(
          children: [
            const Icon(Icons.volume_up, size: 20),
            Expanded(
              child: Slider(
                value: snapshot.requireData.clamp(0, 1),
                onChanged: player.setVolume,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
