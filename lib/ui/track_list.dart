import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app_controller.dart';
import '../core/models.dart';
import '../core/radio.dart';
import '../providers/playlist_import.dart';
import 'player_bar.dart';
import 'shell.dart';

String formatDuration(Duration d) {
  final seconds = (d.inSeconds % 60).toString().padLeft(2, '0');
  final minutes = d.inMinutes % 60;
  return d.inHours > 0
      ? '${d.inHours}:${minutes.toString().padLeft(2, '0')}:$seconds'
      : '$minutes:$seconds';
}

/// Leaves room below a page's list for the player floating over it.
EdgeInsets listPadding(BuildContext context, {double vertical = 0}) =>
    EdgeInsets.fromLTRB(
      8,
      vertical,
      8,
      vertical + MediaQuery.paddingOf(context).bottom,
    );

class PageHeader extends StatelessWidget {
  const PageHeader(this.title, {super.key, this.actions = const []});

  final String title;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(24, 24, 16, 12),
    child: Row(
      children: [
        Expanded(
          child: Text(
            title,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.headlineMedium
                ?.copyWith(fontWeight: FontWeight.bold),
          ),
        ),
        ...actions,
      ],
    ),
  );
}

class Artwork extends StatelessWidget {
  const Artwork({
    super.key,
    required this.track,
    required this.size,
    this.full = false,
  });

  final Track track;
  final double size;

  /// Fetches the largest cover there is, unless Data Saver is on.
  final bool full;

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final placeholder = ColoredBox(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: Icon(Icons.music_note, size: size / 2),
    );
    final pixels = (size * MediaQuery.devicePixelRatioOf(context)).round();
    return ClipRRect(
      borderRadius: BorderRadius.circular(app.theme.radius.clamp(0, size / 4)),
      child: SizedBox.square(
        dimension: size,
        child: ListenableBuilder(
          listenable: app.covers,
          builder: (_, _) => switch (app.artOf(
            track,
            full && !app.dataSaver ? 1000 : pixels,
          )) {
            null => placeholder,
            final art => Image(
              // Decoded at display size: covers are often several megapixels.
              // By height, as a wide picture would end up too low and blurry.
              image: ResizeImage(art, height: pixels),
              fit: BoxFit.cover,
              gaplessPlayback: true,
              errorBuilder: (_, _, _) => placeholder,
            ),
          },
        ),
      ),
    );
  }
}

class TrackTile extends StatelessWidget {
  const TrackTile({
    super.key,
    required this.track,
    required this.onTap,
    this.trailing,
    this.selected = false,
    this.glow = false,
  });

  final Track track;
  final VoidCallback onTap;
  final Widget? trailing;
  final bool selected;

  /// Lets the cover light up what is around it.
  final bool glow;

  @override
  Widget build(BuildContext context) => ListTile(
    leading: Stack(
      clipBehavior: Clip.none,
      children: [
        if (glow)
          Positioned.fill(
            left: -10,
            top: -10,
            right: -10,
            bottom: -10,
            child: BlurredArt(track, blur: 10),
          ),
        Artwork(track: track, size: 44),
      ],
    ),
    title: Text(track.title, maxLines: 1, overflow: TextOverflow.ellipsis),
    subtitle: ArtistLine(track),
    selected: selected,
    trailing: trailing,
    onTap: onTap,
  );
}

/// Names as in "A, B", each of which opens that artist's page.
class ArtistNames extends StatelessWidget {
  const ArtistNames(this.artists, {super.key, this.wrap = false});

  final String artists;

  /// Takes as many lines as it needs instead of cutting names off.
  final bool wrap;

  @override
  Widget build(BuildContext context) {
    final names = artistNames(artists);
    Widget link(String name, String separator) => InkWell(
      onTap: name == 'Unknown artist'
          ? null
          : () {
              // The page is below Now Playing, the queue and the like.
              Navigator.of(context).popUntil((route) => route.isFirst);
              AppScope.of(context).openArtist(name);
            },
      child: Text(
        '$name$separator',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
    final links = [
      for (final (i, name) in names.indexed)
        link(name, i < names.length - 1 ? ', ' : ''),
    ];
    if (wrap) return Wrap(children: links);
    if (links.length == 1) {
      // Not wider than the name, so that the rest of a row still plays it.
      return Align(
        alignment: Alignment.centerLeft,
        heightFactor: 1,
        child: links.single,
      );
    }
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      physics: const NeverScrollableScrollPhysics(),
      child: Row(children: links),
    );
  }
}

/// The artist's name, after an "E" if the song is explicit.
class ArtistLine extends StatelessWidget {
  const ArtistLine(this.track, {super.key});

  final Track track;

  @override
  Widget build(BuildContext context) {
    final covers = AppScope.of(context).covers;
    final colors = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: covers,
      builder: (_, _) => Row(
        children: [
          if (covers.release(track)?.explicit ?? false)
            Container(
              margin: const EdgeInsets.only(right: 6),
              padding: const EdgeInsets.symmetric(horizontal: 4),
              decoration: BoxDecoration(
                color: colors.onSurface.withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(3),
              ),
              child: Text(
                'E',
                semanticsLabel: 'Explicit',
                style: TextStyle(
                  color: colors.surface,
                  fontSize: 10,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          Expanded(child: ArtistNames(track.artist)),
        ],
      ),
    );
  }
}

/// A playable list; tapping a track queues the whole list from there.
class TrackList extends StatefulWidget {
  const TrackList({
    super.key,
    required this.tracks,
    this.queue,
    this.from,
    this.header,
    this.removeLabel = '',
    this.onRemove,
    this.onReorder,
    this.canDrag = true,
    this.shrinkWrap = false,
    this.sliver = false,
  });

  final List<Track> tracks;

  /// What to play from, if [tracks] is only a part of it.
  final List<Track>? queue;

  /// What the player says it plays from.
  final String? from;

  /// Scrolls with the songs.
  final Widget? header;
  final String removeLabel;
  final void Function(Track track)? onRemove;

  /// Lets the user drag songs, by a long press or by the handle on wide screens.
  final void Function(int from, int to)? onReorder;

  /// Whether [onReorder] is possible right now.
  final bool canDrag;

  /// For a short list inside another scroll view.
  final bool shrinkWrap;

  /// For a [CustomScrollView], which only builds the songs on screen.
  final bool sliver;

  @override
  State<TrackList> createState() => _TrackListState();
}

class _TrackListState extends State<TrackList> {
  Timer? _prepare;

  /// Not at once: results change while the user types.
  void _prepareSongs() {
    _prepare?.cancel();
    _prepare = Timer(const Duration(milliseconds: 300), () {
      if (mounted) AppScope.of(context).player.prepareSongs(widget.tracks);
    });
  }

  @override
  void initState() {
    super.initState();
    _prepareSongs();
  }

  @override
  void didUpdateWidget(TrackList old) {
    super.didUpdateWidget(old);
    if (widget.tracks.firstOrNull?.id != old.tracks.firstOrNull?.id ||
        widget.tracks.length != old.tracks.length) {
      _prepareSongs();
    }
  }

  @override
  void dispose() {
    _prepare?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final TrackList(
      :tracks,
      :from,
      :header,
      :removeLabel,
      :onRemove,
      :onReorder,
      :canDrag,
      :shrinkWrap,
      :sliver,
    ) = widget;
    final app = AppScope.of(context);
    final above = header == null ? 0 : 1;
    final wide = MediaQuery.sizeOf(context).width >= AppShell.desktopWidth;
    return TrackBuilder(
      builder: (context, current) {
        Widget? row(BuildContext context, int i) {
          if (i < above) return header;
          final track = tracks[i - above];
          final queue = widget.queue ?? tracks;
          return TrackTile(
            track: track,
            selected: track.id == current?.id,
            onTap: () => app.player.playTracks(
              queue,
              index: queue.indexOf(track),
              from: from,
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                OfflineMark(track),
                if (track.duration != null)
                  Text(formatDuration(track.duration!)),
                if (onRemove case final remove?)
                  IconButton(
                    tooltip: removeLabel,
                    icon: const Icon(Icons.close, size: 20),
                    onPressed: () => remove(track),
                  ),
                TrackMenu(track),
                if (onReorder != null && canDrag && wide)
                  ReorderableDragStartListener(
                    index: i - above,
                    child: Tooltip(
                      message: 'Drag to reorder',
                      child: MouseRegion(
                        cursor: SystemMouseCursors.grab,
                        child: Icon(
                          Icons.drag_handle,
                          size: 20,
                          color: Theme.of(context).colorScheme.outline,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          );
        }

        if (onReorder case final reorder?) {
          return ReorderableListView.builder(
            buildDefaultDragHandles: false,
            padding: listPadding(context),
            header: header,
            itemCount: tracks.length,
            onReorderItem: (from, to) {
              if (canDrag) reorder(from, to);
            },
            proxyDecorator: (child, _, animation) => AnimatedBuilder(
              animation: animation,
              builder: (context, child) => Material(
                elevation: 12 * animation.value,
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(12),
                child: child,
              ),
              child: child,
            ),
            itemBuilder: (context, i) => ReorderableDelayedDragStartListener(
              key: ValueKey(tracks[i].id),
              index: i,
              enabled: canDrag,
              child: row(context, i + above)!,
            ),
          );
        }
        final count = tracks.length + above;
        if (sliver) {
          return SliverList.builder(itemCount: count, itemBuilder: row);
        }
        return ListView.builder(
          shrinkWrap: shrinkWrap,
          physics: shrinkWrap ? const NeverScrollableScrollPhysics() : null,
          padding: shrinkWrap
              ? const EdgeInsets.symmetric(horizontal: 8)
              : listPadding(context),
          itemCount: count,
          itemBuilder: row,
        );
      },
    );
  }
}

Future<void> shareTrack(BuildContext context, Track track) async {
  final link = AppScope.of(context).covers.release(track)?.link;
  final messenger = ScaffoldMessenger.of(context);
  await Clipboard.setData(
    ClipboardData(text: ['${track.title} – ${track.artist}', ?link].join('\n')),
  );
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(const SnackBar(content: Text('Copied, ready to paste')));
}

/// The ⋮ menu of a song.
class TrackMenu extends StatelessWidget {
  const TrackMenu(this.track, {super.key});

  final Track track;

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    PopupMenuItem<VoidCallback> item(
      IconData icon,
      String label,
      VoidCallback? action,
    ) => PopupMenuItem(
      value: action,
      enabled: action != null,
      child: ListTile(
        enabled: action != null,
        contentPadding: EdgeInsets.zero,
        leading: Icon(icon),
        title: Text(label),
      ),
    );
    final messenger = ScaffoldMessenger.of(context);
    void say(String message) => messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
    return PopupMenuButton<VoidCallback>(
      tooltip: 'More options',
      onSelected: (action) => action(),
      itemBuilder: (_) {
        final liked = app.likedIds.contains(track.id);
        final blocked = app.blockedSongs.contains(songKey(track));
        final artist = firstArtist(track.artist);
        final artistBlocked = app.blockedArtists.contains(artist.toLowerCase());
        return [
          item(Icons.sensors, 'Start station', () async {
            say('Finding songs like ${track.title}…');
            try {
              await app.startStation(track);
            } catch (error) {
              say('Could not start a station: $error');
            }
          }),
          item(Icons.playlist_play, 'Play next', () {
            unawaited(app.player.addToQueue([track], next: true));
            say('Plays next: ${track.title}');
          }),
          item(Icons.queue_music, 'Add to queue', () {
            unawaited(app.player.addToQueue([track]));
            say('Added to queue: ${track.title}');
          }),
          item(
            liked ? Icons.favorite : Icons.favorite_border,
            liked ? 'Unlike' : 'Like',
            () => app.toggleLike(track),
          ),
          item(
            Icons.playlist_add,
            'Add to playlist',
            () => addToPlaylist(context, () => [track]),
          ),
          item(Icons.share, 'Share', () => shareTrack(context, track)),
          item(
            blocked ? Icons.thumb_up_outlined : Icons.thumb_down_outlined,
            blocked ? 'Recommend again' : "Don't recommend",
            () {
              unawaited(app.toggleBlockedSong(track));
              say(
                blocked
                    ? 'May be recommended again: ${track.title}'
                    : 'No longer recommended: ${track.title}',
              );
            },
          ),
          item(
            artistBlocked ? Icons.person_outline : Icons.person_off_outlined,
            artistBlocked
                ? 'Recommend this artist again'
                : "Don't recommend this artist",
            () {
              unawaited(app.toggleBlockedArtist(track));
              say(
                artistBlocked
                    ? 'May be recommended again: $artist'
                    : 'No longer recommended: $artist',
              );
            },
          ),
          if (track.providerId == 'local')
            item(Icons.download_done, 'Stored on this device', null)
          else if (app.isOffline(track))
            item(
              Icons.delete_outline,
              'Remove from cache',
              () => app.player.removeDownload(track),
            )
          else
            item(
              Icons.download,
              'Download offline',
              kIsWeb ? null : () => app.player.download(track),
            ),
        ];
      },
    );
  }
}

class LikeButton extends StatelessWidget {
  const LikeButton(this.track, {super.key, this.plus = false});

  final Track track;

  /// Shows + and a check mark instead of a heart.
  final bool plus;

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final liked = app.likedIds.contains(track.id);
    return IconButton(
      tooltip: liked ? 'Remove from liked songs' : 'Save to liked songs',
      isSelected: liked,
      iconSize: plus ? 32 : null,
      icon: Icon(plus ? Icons.add_circle_outline : Icons.favorite_border),
      selectedIcon: Icon(plus ? Icons.check_circle : Icons.favorite),
      onPressed: () => app.toggleLike(track),
    );
  }
}

/// Shows that an online song is saved on this device, or being saved.
class OfflineMark extends StatelessWidget {
  const OfflineMark(this.track, {super.key});

  final Track track;

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    if (track.providerId == 'local') return const SizedBox.shrink();
    return ValueListenableBuilder(
      valueListenable: app.player.downloading,
      builder: (context, downloading, _) {
        final mark = app.isOffline(track)
            ? const Tooltip(
                message: 'Available offline',
                child: Icon(Icons.download_done, size: 16),
              )
            : downloading.contains(track.id)
            ? const Tooltip(
                message: 'Downloading',
                child: SizedBox.square(
                  dimension: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            : null;
        return mark == null
            ? const SizedBox.shrink()
            : Padding(padding: const EdgeInsets.only(right: 8), child: mark);
      },
    );
  }
}

/// Shuffles the queue itself: the audio engine ignores just_audio's shuffle order
/// and would report the wrong current track.
class ShuffleButton extends StatelessWidget {
  const ShuffleButton(this.tracks, {super.key, this.from});

  final List<Track> tracks;
  final String? from;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: 'Shuffle play',
    icon: const Icon(Icons.shuffle),
    onPressed: tracks.isEmpty
        ? null
        : () =>
              AppScope.of(context).player
                  .playTracks([...tracks]..shuffle(), from: from),
  );
}

/// Asks for a playlist, then adds [tracks], which may still have to load.
Future<void> addToPlaylist(
  BuildContext context,
  FutureOr<List<Track>> Function() tracks,
) async {
  final app = AppScope.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final id = await showDialog<int>(
    context: context,
    builder: (context) => SimpleDialog(
      title: const Text('Add to playlist'),
      children: [
        for (final playlist in app.playlists)
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, playlist.id),
            child: Text(playlist.name),
          ),
        SimpleDialogOption(
          onPressed: () async {
            final created = await createPlaylist(context, app);
            if (created != null && context.mounted) {
              Navigator.pop(context, created);
            }
          },
          child: const Text('New playlist…'),
        ),
      ],
    ),
  );
  if (id == null) return;
  try {
    final added = await tracks();
    await app.db.addToPlaylist(id, added);
    await app.refreshPlaylists();
    messenger.showSnackBar(
      SnackBar(content: Text('Songs added: ${added.length}')),
    );
  } catch (error) {
    messenger.showSnackBar(
      SnackBar(content: Text('Could not add them: $error')),
    );
  }
}

/// Asks for a name; returns the new playlist's id, or null if cancelled.
Future<int?> createPlaylist(BuildContext context, AppController app) async {
  var name = '';
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('New playlist'),
      content: TextField(
        autofocus: true,
        decoration: const InputDecoration(labelText: 'Name'),
        onChanged: (value) => name = value.trim(),
        onSubmitted: (_) => Navigator.pop(context, true),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Create'),
        ),
      ],
    ),
  );
  if (confirmed != true || name.isEmpty) return null;
  final id = await app.db.createPlaylist(name);
  await app.refreshPlaylists();
  return id;
}
