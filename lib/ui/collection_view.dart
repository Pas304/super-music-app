import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/app_controller.dart';
import '../core/models.dart';
import '../providers/playlist_import.dart';
import 'player_bar.dart';
import 'track_list.dart';

const coverSize = 160.0;

/// "A, B, C, D": who a list is by, most frequent first.
String contributors(List<Track> tracks) {
  final counts = <String, int>{};
  for (final track in tracks) {
    counts.update(firstArtist(track.artist), (n) => n + 1, ifAbsent: () => 1);
  }
  final artists = counts.keys.toList()
    ..sort((a, b) => counts[b]!.compareTo(counts[a]!));
  return artists.take(4).join(', ');
}

/// "12 songs • 1 h 3 min"
String summary(List<Track> tracks) {
  final total = tracks.fold(
    Duration.zero,
    (sum, track) => sum + (track.duration ?? Duration.zero),
  );
  final songs = tracks.length == 1 ? '1 song' : '${tracks.length} songs';
  final minutes = '${total.inMinutes % 60} min';
  return '$songs • '
      '${total.inHours > 0 ? '${total.inHours} h $minutes' : minutes}';
}

/// A playlist, mix or album: a banner in its cover's colours over its songs.
class CollectionView extends StatefulWidget {
  const CollectionView({
    super.key,
    required this.title,
    required this.tracks,
    required this.backLabel,
    required this.onBack,
    this.cover,
    this.notice,
    this.removeLabel = '',
    this.onRemove,
    this.onReorder,
    this.menu,
  });

  final String title;
  final List<Track> tracks;
  final String backLabel;
  final VoidCallback onBack;

  /// [coverSize] wide; the first song's cover if null.
  final Widget? cover;

  /// Shown between the banner and the songs.
  final Widget? notice;
  final String removeLabel;
  final void Function(Track track)? onRemove;

  /// Saves a new order of [tracks]. Songs cannot be moved if null.
  final void Function(List<Track> tracks)? onReorder;

  /// The ⋮ button next to the others.
  final Widget? menu;

  @override
  State<CollectionView> createState() => _CollectionViewState();
}

class _CollectionViewState extends State<CollectionView> {
  String _filter = '';

  /// [CollectionView.tracks] as the user left them, until the saved order is in.
  List<Track>? _moved;

  @override
  void didUpdateWidget(CollectionView old) {
    super.didUpdateWidget(old);
    if (!identical(old.tracks, widget.tracks)) _moved = null;
  }

  void _move(int from, int to) {
    final tracks = [..._moved ?? widget.tracks];
    tracks.insert(to, tracks.removeAt(from));
    setState(() => _moved = tracks);
    widget.onReorder!(tracks);
  }

  @override
  Widget build(BuildContext context) {
    final tracks = _moved ?? widget.tracks;
    final shown = _filter.isEmpty
        ? tracks
        : [
            for (final track in tracks)
              if ('${track.title} ${track.artist}'.toLowerCase().contains(
                _filter,
              ))
                track,
          ];
    return TrackList(
      tracks: shown,
      queue: tracks,
      from: widget.title,
      removeLabel: widget.removeLabel,
      onRemove: widget.onRemove,
      onReorder: widget.onReorder == null ? null : _move,
      canDrag: _filter.isEmpty,
      header: Column(
        children: [
          _banner(context),
          ?widget.notice,
          if (shown.isEmpty && tracks.isNotEmpty)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Text('No song here matches'),
            ),
        ],
      ),
    );
  }

  Widget _banner(BuildContext context) {
    final app = AppScope.of(context);
    final theme = Theme.of(context);
    final tracks = _moved ?? widget.tracks;
    final first = tracks.firstOrNull;
    final cover =
        widget.cover ??
        (first == null
            ? const Icon(Icons.queue_music, size: coverSize)
            : Artwork(track: first, size: coverSize));
    final about = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          widget.title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.headlineLarge?.copyWith(
            fontWeight: FontWeight.w900,
          ),
        ),
        const SizedBox(height: 4),
        DefaultTextStyle.merge(
          style: theme.textTheme.titleMedium,
          child: ArtistNames(contributors(tracks), wrap: true),
        ),
        const SizedBox(height: 4),
        Text(summary(tracks)),
      ],
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: Stack(
        children: [
          if (first != null) Positioned.fill(child: CoverWash(first)),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextButton.icon(
                  onPressed: widget.onBack,
                  icon: const Icon(Icons.arrow_back),
                  label: Text(widget.backLabel),
                ),
                const SizedBox(height: 8),
                LayoutBuilder(
                  builder: (context, box) => Row(
                    children: [
                      SizedBox.square(
                        // Leaves room for songs below it on a phone.
                        dimension: box.maxWidth < 480 ? 112 : coverSize,
                        child: FittedBox(child: cover),
                      ),
                      const SizedBox(width: 16),
                      Expanded(child: about),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    IconButton.filled(
                      tooltip: 'Play ${widget.title}',
                      iconSize: 40,
                      icon: const Icon(Icons.play_arrow),
                      onPressed: tracks.isEmpty
                          ? null
                          : () => app.player.playTracks(
                              tracks,
                              from: widget.title,
                            ),
                    ),
                    OutlinedButton.icon(
                      onPressed: tracks.isEmpty
                          ? null
                          : () {
                              unawaited(app.player.addToQueue(tracks));
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    'Added to queue: ${widget.title}',
                                  ),
                                ),
                              );
                            },
                      icon: const Icon(Icons.add),
                      label: const Text('Add to queue'),
                    ),
                    ShuffleButton(tracks, from: widget.title),
                    ?widget.menu,
                  ],
                ),
                const SizedBox(height: 16),
                TextField(
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search),
                    hintText: 'Search in playlist',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  onChanged: (text) =>
                      setState(() => _filter = text.trim().toLowerCase()),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
