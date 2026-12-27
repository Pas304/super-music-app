import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';

import '../core/app_controller.dart';
import '../core/models.dart';
import 'collection_view.dart';
import 'import_dialog.dart';
import 'missing_songs.dart';
import 'track_list.dart';

class PlaylistsPage extends StatefulWidget {
  const PlaylistsPage({super.key});

  @override
  State<PlaylistsPage> createState() => _PlaylistsPageState();
}

/// Not a stored playlist: whatever has a heart.
const _liked = Playlist(id: 0, name: 'Liked songs');

class _PlaylistsPageState extends State<PlaylistsPage> {
  Playlist? _open;

  /// How far looking for missing songs again is.
  ({int done, int total})? _retry;

  Future<void> _retryMissing(AppController app, Playlist playlist) async {
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _retry = (done: 0, total: playlist.missingCount));
    try {
      var found = await app.retryMissing(
        playlist.id,
        onProgress: (done, total) {
          if (mounted) setState(() => _retry = (done: done, total: total));
        },
      );
      found += await app.leaveYouTube(again: true);
      messenger.showSnackBar(SnackBar(content: Text('Songs found: $found')));
    } finally {
      if (mounted) setState(() => _retry = null);
    }
  }

  Future<void> _reverify(AppController app) async {
    final messenger = ScaffoldMessenger.of(context);
    final result = await app.reverify(again: true);
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          'Songs checked: ${result.checked}. Replaced: ${result.fixed}. '
          'Not confirmed, left as they are: ${result.unsure}',
        ),
      ),
    );
  }

  Future<void> _delete(AppController app, Playlist playlist) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Delete "${playlist.name}"?'),
        content: const Text('The songs stay in your library.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await app.db.deletePlaylist(playlist.id);
    await app.refreshPlaylists();
  }

  Future<void> _findMissing(Playlist playlist) => showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Songs not found'),
      content: SizedBox(width: 460, child: MissingSongs(playlist.id)),
      actions: [
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Done'),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    // Looked up again, so its count of missing songs is current.
    final open =
        app.playlists.where((p) => p.id == _open?.id).firstOrNull ?? _open;
    if (open != null) {
      return FutureBuilder(
        future: open == _liked
            ? app.db.likedTracks()
            : app.db.playlistTracks(open.id),
        builder: (context, snapshot) {
          final tracks = snapshot.data ?? const <Track>[];
          final youTube = tracks
              .where((t) => t.providerId == AppController.youTube)
              .length;
          // Looking for YouTube songs elsewhere comes after the missing ones.
          final progress = app.migration ?? _retry;
          return CollectionView(
            key: ValueKey(open.id),
            title: open.name,
            cover: open.art == null
                ? null
                : PlaylistCover(open.art, size: coverSize),
            tracks: tracks,
            backLabel: 'All playlists',
            onBack: () => setState(() => _open = null),
            menu: PopupMenuButton<void>(
              tooltip: 'More for ${open.name}',
              itemBuilder: (_) => [
                PopupMenuItem(
                  enabled: app.checking == null && app.migration == null,
                  onTap: () => _reverify(app),
                  child: const Text('Re-verify & Fix All Playlist Tracks'),
                ),
              ],
            ),
            notice: app.checking != null
                ? ListTile(
                    leading: const Icon(Icons.fact_check_outlined),
                    title: const Text(
                      'Checking that every song is the right one',
                    ),
                    subtitle: Text(
                      '${app.checking!.done} of ${app.checking!.total}',
                    ),
                  )
                : open.missingCount + youTube == 0
                ? null
                : ListTile(
                    leading: const Icon(Icons.search_off),
                    title: Text(
                      [
                        if (open.missingCount > 0)
                          'Songs not found yet: ${open.missingCount}',
                        if (youTube > 0)
                          kIsWeb
                              ? 'Only on YouTube: $youTube'
                              : 'Only on YouTube, may not play: $youTube',
                      ].join('\n'),
                    ),
                    subtitle: progress != null
                        ? Text(
                            'Searching: ${progress.done} of ${progress.total}',
                          )
                        : Wrap(
                            spacing: 8,
                            children: [
                              FilledButton.tonal(
                                onPressed: () => _retryMissing(app, open),
                                child: const Text('Retry Missing Tracks'),
                              ),
                              if (open.missingCount > 0)
                                TextButton(
                                  onPressed: () => _findMissing(open),
                                  child: const Text('Find them'),
                                ),
                            ],
                          ),
                  ),
            removeLabel: open == _liked ? 'Unlike' : 'Remove from playlist',
            onRemove: (track) async {
              if (open == _liked) return app.toggleLike(track);
              await app.db.removeFromPlaylist(open.id, track.id);
              await app.refreshPlaylists();
            },
            // Liked songs go by when they were liked.
            onReorder: open == _liked
                ? null
                : (tracks) async {
                    await app.db.reorderPlaylist(open.id, [
                      for (final track in tracks) track.id,
                    ]);
                    await app.refreshPlaylists();
                  },
          );
        },
      );
    }
    return Column(
      children: [
        const PageHeader('Playlists'),
        Container(
          alignment: Alignment.centerLeft,
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: () => showDialog<void>(
                  context: context,
                  barrierDismissible: false,
                  builder: (_) => const ImportDialog(),
                ),
                icon: const Icon(Icons.playlist_add),
                label: const Text('Import playlist'),
              ),
              OutlinedButton.icon(
                onPressed: () => createPlaylist(context, app),
                icon: const Icon(Icons.add),
                label: const Text('New playlist'),
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView(
            padding: listPadding(context),
            children: [
              ListTile(
                leading: const SizedBox.square(
                  dimension: 44,
                  child: Icon(Icons.favorite),
                ),
                title: Text(_liked.name),
                subtitle: Text('Tracks: ${app.likedIds.length}'),
                onTap: () => setState(() => _open = _liked),
              ),
              for (final playlist in app.playlists)
                ListTile(
                  leading: PlaylistCover(playlist.art, size: 44),
                  title: Text(playlist.name),
                  subtitle: Text(
                    playlist.missingCount == 0
                        ? 'Tracks: ${playlist.trackCount}'
                        : 'Tracks: ${playlist.trackCount} '
                              '(not found: ${playlist.missingCount})',
                  ),
                  onTap: () => setState(() => _open = playlist),
                  trailing: IconButton(
                    tooltip: 'Delete playlist',
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () => _delete(app, playlist),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
